// Hindsight renderer.
//
// This script is part of the app bundle and is the only script that runs in the
// conversation view. Transcript text is untrusted: Markdown becomes HTML with
// marked, raw HTML inside it is shown as text, and the result is cleaned with
// DOMPurify (no scripts, event handlers, frames, forms or styles survive). The
// page's Content-Security-Policy refuses inline and foreign scripts as a second
// line of defence. Nothing reaches the network: remote images become a label,
// and stored images are shown only when asked for, as data: URLs.
(function () {
  'use strict';

  const root = document.getElementById('conversation');
  const registry = new Map(); // item id -> { item, el, container }
  const containers = new Map(); // container id -> grouping state
  let live = false;

  function post(message) {
    try {
      window.webkit.messageHandlers.hindsight.postMessage(message);
    } catch (_) {
      /* not running inside Hindsight */
    }
  }

  hljs.configure({ ignoreUnescapedHTML: true });

  function escapeHtml(text) {
    return String(text)
      .replace(/&/g, '&amp;')
      .replace(/</g, '&lt;')
      .replace(/>/g, '&gt;')
      .replace(/"/g, '&quot;');
  }

  // Raw HTML in a transcript is shown as text, never rendered.
  marked.use({
    gfm: true,
    breaks: false,
    renderer: {
      html(token) {
        return escapeHtml(token && typeof token === 'object' ? (token.text || token.raw || '') : token);
      },
    },
  });

  const PURIFY_CONFIG = {
    USE_PROFILES: { html: true },
    FORBID_TAGS: [
      'style', 'form', 'button', 'textarea', 'select', 'option', 'iframe', 'frame',
      'frameset', 'object', 'embed', 'link', 'meta', 'base', 'audio', 'video',
      'source', 'track', 'dialog', 'portal', 'template', 'input', 'svg', 'math',
    ],
    FORBID_ATTR: ['style', 'srcset', 'action', 'formaction', 'autofocus', 'ping', 'target'],
    ALLOW_DATA_ATTR: false,
    RETURN_DOM_FRAGMENT: true,
  };

  const SAFE_LINK = /^(https?|mailto):/i;
  const HIGHLIGHT_LIMIT = 60000;

  function element(tag, className, text) {
    const node = document.createElement(tag);
    if (className) node.className = className;
    if (text !== undefined && text !== null) node.textContent = text;
    return node;
  }

  function formatTime(seconds) {
    if (!seconds) return '';
    const date = new Date(seconds * 1000);
    return date.toLocaleString(undefined, { month: 'short', day: 'numeric', hour: '2-digit', minute: '2-digit' });
  }

  function formatBytes(bytes) {
    if (bytes > 1e6) return (bytes / 1e6).toFixed(1) + ' MB';
    if (bytes > 1e3) return Math.round(bytes / 1e3) + ' KB';
    return bytes + ' bytes';
  }

  // ------------------------------------------------------------- markdown

  function renderMarkdown(text) {
    const html = marked.parse(String(text || ''), { async: false });
    const fragment = DOMPurify.sanitize(html, PURIFY_CONFIG);
    fragment.querySelectorAll('img').forEach((img) => {
      const src = img.getAttribute('src') || '';
      if (src.startsWith('data:image/') && !src.startsWith('data:image/svg')) return;
      const label = element('span', 'hs-remote-image', img.getAttribute('alt') || 'Image');
      label.title = 'Image not loaded: ' + src;
      img.replaceWith(label);
    });
    fragment.querySelectorAll('a[href]').forEach((link) => {
      const href = link.getAttribute('href') || '';
      if (!SAFE_LINK.test(href)) link.removeAttribute('href');
      else link.title = link.title || href;
    });
    fragment.querySelectorAll('pre > code').forEach((code) => highlight(code));
    return fragment;
  }

  function highlight(code) {
    const match = /(?:^|\s)language-([\w+#.-]+)/.exec(code.className);
    const language = match ? match[1].toLowerCase() : null;
    if (language && hljs.getLanguage(language) && code.textContent.length < HIGHLIGHT_LIMIT) {
      try {
        hljs.highlightElement(code);
      } catch (_) {
        /* leave it plain */
      }
    }
  }

  // Messages show as plain text until they come near the screen, then as
  // Markdown. Plain text keeps every message searchable with Find.
  const observer = new IntersectionObserver((entries) => {
    for (const entry of entries) {
      if (!entry.isIntersecting) continue;
      upgrade(entry.target);
    }
  }, { rootMargin: '1600px 0px' });

  function upgrade(body) {
    if (!body.classList.contains('hs-plain')) return;
    observer.unobserve(body);
    const text = body._markdown;
    body.classList.remove('hs-plain');
    try {
      body.replaceChildren(renderMarkdown(text));
    } catch (_) {
      body.textContent = text;
    }
    delete body._markdown;
  }

  function markdownBody(text) {
    const body = element('div', 'markdown-body hs-plain', text);
    body._markdown = text;
    observer.observe(body);
    return body;
  }

  // ------------------------------------------------------------ containers

  function containerState(id) {
    if (id && containers.has(id)) return containers.get(id);
    return containers.get('root');
  }

  function resetContainer(id, el) {
    containers.set(id, { id, el, block: null, blockBody: null, role: null, side: null, sideBody: null });
  }

  function targetFor(state, item) {
    // Sidechain entries are grouped and folded.
    if (item.side) {
      if (!state.side) {
        state.side = element('details', 'hs-fold hs-side');
        const summary = element('summary', null);
        summary.appendChild(element('span', 'hs-fold-title', 'Side conversation'));
        state.side.appendChild(summary);
        state.sideBody = element('div', 'hs-side-body');
        state.side.appendChild(state.sideBody);
        state.el.appendChild(state.side);
        state.block = null;
        state.role = null;
      }
      return state.sideBody;
    }
    if (state.side) {
      state.side = null;
      state.sideBody = null;
      state.block = null;
      state.role = null;
    }
    return state.el;
  }

  function place(state, item, node) {
    const parent = targetFor(state, item);
    if (item.role === 'meta') {
      const breaks = item.kind === 'compact' || item.kind === 'summary';
      if (!breaks && state.blockBody && state.block && state.block.parentElement === parent) {
        state.blockBody.appendChild(node);
      } else {
        parent.appendChild(node);
        state.block = null;
        state.role = null;
      }
      return;
    }
    const startsBlock = item.role !== state.role || !state.block || state.block.parentElement !== parent ||
      item.kind === 'user' || item.kind === 'command';
    if (startsBlock) {
      const block = element('section', 'hs-turn hs-turn-' + item.role);
      const header = element('header', 'hs-turn-header');
      const inAgent = state.id !== 'root';
      const label = item.role === 'user' ? (inAgent ? 'Task' : 'You') : (inAgent ? 'Subagent' : 'Assistant');
      header.appendChild(element('span', 'hs-role', label));
      if (item.model) header.appendChild(element('span', 'hs-model', item.model));
      if (item.time) header.appendChild(element('time', 'hs-time', formatTime(item.time)));
      block.appendChild(header);
      const body = element('div', 'hs-turn-body');
      block.appendChild(body);
      parent.appendChild(block);
      state.block = block;
      state.blockBody = body;
      state.role = item.role;
    } else if (item.model && !state.block.querySelector('.hs-model')) {
      const header = state.block.querySelector('.hs-turn-header');
      header.insertBefore(element('span', 'hs-model', item.model), header.querySelector('.hs-time'));
    }
    state.blockBody.appendChild(node);
  }

  // ----------------------------------------------------------------- items

  function build(item) {
    switch (item.kind) {
      case 'user':
      case 'assistant':
        return buildMessage(item);
      case 'thinking':
        return buildFold(item, 'hs-thinking', 'Thinking', firstLine(item.text), () => [markdownBody(item.text)]);
      case 'tool':
        return buildTool(item);
      case 'command': {
        const node = element('div', 'hs-command');
        node.appendChild(element('code', null, item.text));
        return node;
      }
      case 'notice':
        return buildFold(item, 'hs-notice', item.title || 'Notice', item.summary || '', () => [preBlock(item.text || '', '')]);
      case 'summary':
        return buildFold(item, 'hs-summary', item.title || 'Summary', 'written when the conversation was compacted', () => [markdownBody(item.text)]);
      case 'compact': {
        const node = element('div', 'hs-divider');
        node.appendChild(element('span', null, item.text + (item.summary ? ' · ' + item.summary : '')));
        return node;
      }
      case 'error':
        return element('div', 'hs-row hs-error-row', item.text || 'Error');
      default:
        return element('div', 'hs-row hs-unsupported', 'Unsupported entry: ' + (item.text || 'unknown'));
    }
  }

  function firstLine(text) {
    const line = String(text || '').trim().split('\n').find((part) => part.trim()) || '';
    return line.length > 140 ? line.slice(0, 140) + '…' : line;
  }

  function buildMessage(item) {
    const node = element('article', 'hs-msg hs-msg-' + item.kind);
    if (item.text) node.appendChild(markdownBody(item.text));
    if (item.images && item.images.length) node.appendChild(imageButtons(item, 'images', item.images));
    if (item.text) {
      const copy = element('button', 'hs-copy', 'Copy');
      copy.type = 'button';
      copy.dataset.action = 'copy';
      node.appendChild(copy);
    }
    return node;
  }

  function buildFold(item, className, title, summary, bodyBuilder) {
    const node = element('details', 'hs-fold ' + className);
    const head = element('summary', null);
    head.appendChild(element('span', 'hs-fold-title', title));
    if (summary) head.appendChild(element('span', 'hs-fold-summary', summary));
    node.appendChild(head);
    node._fill = () => {
      const body = element('div', 'hs-fold-body');
      for (const part of bodyBuilder()) body.appendChild(part);
      node.appendChild(body);
      body.querySelectorAll('.hs-plain').forEach(upgrade);
    };
    return node;
  }

  function buildTool(item) {
    let className = 'hs-tool';
    if (item.isError) className += ' hs-tool-error';
    if (item.pending) className += ' hs-tool-pending';
    if (item.agent) className += ' hs-tool-agent';
    const node = buildFold(item, className, item.name || 'Tool', '', () => toolBody(item));
    const head = node.querySelector('summary');
    const summary = element('span', 'hs-fold-summary hs-mono', item.summary || '');
    head.appendChild(summary);
    if (item.isError) head.appendChild(element('span', 'hs-badge hs-badge-error', 'error'));
    else if (item.pending) head.appendChild(element('span', 'hs-badge', 'no result yet'));
    return node;
  }

  function toolBody(item) {
    const parts = [];
    if (item.agent && item.agent.hasTranscript) {
      const section = element('div', 'hs-agent');
      const button = element('button', 'hs-button', 'Show the subagent’s conversation');
      button.type = 'button';
      button.dataset.action = 'agent';
      section.appendChild(button);
      const body = element('div', 'hs-agent-body');
      body.id = 'agent-' + item.id;
      section.appendChild(body);
      parts.push(section);
    }
    if (item.input) {
      parts.push(element('div', 'hs-label', item.agent ? 'Prompt' : (item.inputLang === 'diff' ? 'Change' : 'Input')));
      parts.push(preBlock(item.input, item.inputLang, item.inputMore ? 'input' : null));
    }
    if (item.result !== undefined && item.result !== null) {
      parts.push(element('div', 'hs-label', item.isError ? 'Error' : 'Result'));
      if (item.result) parts.push(preBlock(item.result, '', item.resultMore ? 'result' : null));
      else parts.push(element('div', 'hs-empty', 'No output'));
    } else if (item.pending) {
      parts.push(element('div', 'hs-empty', 'No result yet'));
    }
    if (item.resultImages && item.resultImages.length) {
      parts.push(imageButtons(item, 'resultImages', item.resultImages));
    }
    return parts;
  }

  function preBlock(text, lang, moreField) {
    const wrap = element('div', 'hs-pre');
    const pre = element('pre', null);
    const code = element('code', lang ? 'language-' + lang : null, text);
    pre.appendChild(code);
    wrap.appendChild(pre);
    highlight(code);
    if (moreField) {
      const more = element('button', 'hs-button hs-more', 'Show all');
      more.type = 'button';
      more.dataset.action = 'more';
      more.dataset.field = moreField;
      wrap.appendChild(more);
    }
    return wrap;
  }

  function imageButtons(item, field, images) {
    const row = element('div', 'hs-images');
    images.forEach((image, index) => {
      const kind = (image.mediaType || 'image').replace('image/', '').toUpperCase();
      const button = element('button', 'hs-button hs-image-button', 'Show image (' + kind + ', ' + formatBytes(image.bytes) + ')');
      button.type = 'button';
      button.dataset.action = 'image';
      button.dataset.field = field;
      button.dataset.index = String(index);
      row.appendChild(button);
    });
    return row;
  }

  // ------------------------------------------------------------ commands

  function append(json, containerId) {
    const items = JSON.parse(json);
    const state = containerState(containerId);
    const atBottom = live && (window.innerHeight + window.scrollY >= document.body.scrollHeight - 120);
    for (const item of items) {
      const node = build(item);
      node.dataset.id = item.id;
      node.classList.add('hs-item');
      registry.set(item.id, { item, el: node, container: state.id });
      place(state, item, node);
    }
    if (atBottom) window.scrollTo(0, document.body.scrollHeight);
    return items.length;
  }

  function update(json) {
    const items = JSON.parse(json);
    for (const item of items) {
      const entry = registry.get(item.id);
      if (!entry) continue;
      const wasOpen = entry.el.tagName === 'DETAILS' && entry.el.open;
      const node = build(item);
      node.dataset.id = item.id;
      node.classList.add('hs-item');
      entry.el.replaceWith(node);
      entry.el = node;
      entry.item = item;
      if (wasOpen) openFold(node);
    }
  }

  function openFold(node) {
    if (node.tagName !== 'DETAILS') return;
    if (node._fill) {
      const fill = node._fill;
      node._fill = null;
      fill();
    }
    node.open = true;
  }

  function reset() {
    registry.clear();
    containers.clear();
    root.replaceChildren();
    resetContainer('root', root);
    live = false;
    window.scrollTo(0, 0);
  }

  function setLive(value) {
    live = !!value;
  }

  function fill(id, field, text) {
    const entry = registry.get(id);
    if (!entry) return;
    entry.item[field] = text;
    entry.item[field + 'More'] = false;
    const button = entry.el.querySelector('.hs-more[data-field="' + field + '"]');
    if (!button) return;
    const wrap = button.parentElement;
    const code = wrap.querySelector('code');
    code.textContent = text;
    code.removeAttribute('data-highlighted');
    highlight(code);
    button.remove();
  }

  function showImage(id, field, index, dataURL) {
    const entry = registry.get(id);
    if (!entry || !/^data:image\/(png|jpeg|gif|webp);base64,/.test(dataURL)) return;
    const button = entry.el.querySelector('.hs-image-button[data-field="' + field + '"][data-index="' + index + '"]');
    if (!button) return;
    const img = element('img', 'hs-image');
    img.alt = 'Image from the transcript';
    img.src = dataURL;
    button.replaceWith(img);
  }

  function prepareAgent(id) {
    const host = document.getElementById('agent-' + id);
    if (!host) return null;
    host.replaceChildren();
    resetContainer('agent:' + id, host);
    return 'agent:' + id;
  }

  function scrollToItem(id) {
    const entry = registry.get(id);
    if (!entry) return false;
    let parent = entry.el.parentElement;
    while (parent) {
      if (parent.tagName === 'DETAILS' && !parent.open) openFold(parent);
      parent = parent.parentElement;
    }
    openFold(entry.el);
    entry.el.scrollIntoView({ block: 'center' });
    entry.el.classList.remove('hs-flash');
    void entry.el.offsetWidth;
    entry.el.classList.add('hs-flash');
    return true;
  }

  function scrollToBottom() {
    window.scrollTo(0, document.body.scrollHeight);
  }

  function setFolds(open, kinds) {
    const wanted = kinds ? kinds.split(',') : null;
    registry.forEach((entry) => {
      if (entry.el.tagName !== 'DETAILS') return;
      if (wanted && !wanted.includes(entry.item.kind)) return;
      if (open) openFold(entry.el);
      else entry.el.open = false;
    });
  }

  function count() {
    return registry.size;
  }

  // -------------------------------------------------------------- events

  document.addEventListener('toggle', (event) => {
    const node = event.target;
    if (node.tagName === 'DETAILS' && node.open && node._fill) {
      const fillBody = node._fill;
      node._fill = null;
      fillBody();
    }
  }, true);

  document.addEventListener('click', (event) => {
    const button = event.target.closest('button[data-action]');
    if (button) {
      event.preventDefault();
      const host = button.closest('.hs-item');
      const id = host && host.dataset.id;
      if (!id) return;
      const entry = registry.get(id);
      switch (button.dataset.action) {
        case 'copy':
          post({ type: 'copy', id });
          button.textContent = 'Copied';
          setTimeout(() => { button.textContent = 'Copy'; }, 1200);
          break;
        case 'more':
          button.disabled = true;
          button.textContent = 'Loading…';
          post({ type: 'expand', id, field: button.dataset.field });
          break;
        case 'image':
          button.disabled = true;
          post({ type: 'image', id, field: button.dataset.field, index: Number(button.dataset.index) });
          break;
        case 'agent':
          button.disabled = true;
          button.textContent = 'Loading…';
          if (entry) post({ type: 'agent', id, container: prepareAgent(id) });
          button.remove();
          break;
        default:
          break;
      }
      return;
    }

    const link = event.target.closest('a[href]');
    if (!link) return;
    event.preventDefault();
    const href = (link.getAttribute('href') || '').trim();
    if (SAFE_LINK.test(href)) post({ type: 'external', url: href });
  }, true);

  // Dragging a link or image out of the page is not useful here.
  document.addEventListener('dragstart', (event) => event.preventDefault());

  resetContainer('root', root);
  window.HindsightRenderer = Object.freeze({
    append, update, reset, setLive, fill, showImage, scrollToItem, scrollToBottom, setFolds, count,
  });
  post({ type: 'ready' });
})();
