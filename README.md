<div align="center">

<img src="docs/icon.png" width="128" alt="Hindsight icon">

# Hindsight

**Read your AI coding sessions like conversations, right on your Mac.**<br>
Browse every Claude Code and Codex session on your machine by project, and read each one with its
Markdown rendered, its tool calls folded and its tokens, files and commands summed up beside it.

[![Latest release](https://img.shields.io/github/v/release/m7amdelbana/hindsight?color=5B5BD6&label=release)](https://github.com/m7amdelbana/hindsight/releases/latest)
[![Build](https://github.com/m7amdelbana/hindsight/actions/workflows/build.yml/badge.svg)](https://github.com/m7amdelbana/hindsight/actions/workflows/build.yml)
[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-131316?logo=apple&logoColor=white)](#install)
[![Swift 5.9](https://img.shields.io/badge/Swift-5.9-F05138?logo=swift&logoColor=white)](Package.swift)
[![Offline](https://img.shields.io/badge/network-none-1FA855)](#security)
[![License: MIT](https://img.shields.io/badge/license-MIT-131316)](LICENSE)

[Download](https://github.com/m7amdelbana/hindsight/releases/latest) · [Quick start](#quick-start) · [Features](#features) · [Shortcuts](#keyboard-shortcuts) · [FAQ](#faq) · [Build from source](#build-from-source) · [Contributing](#contributing)

</div>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshot-dark.png">
  <img src="docs/screenshot-light.png" alt="Hindsight showing a project's sessions, a conversation with an edit's diff opened, and the session's details: times, tokens and files changed">
</picture>

<p align="center"><sub>The screenshot follows your GitHub theme. Both looks: <a href="docs/screenshot-light.png">light</a> · <a href="docs/screenshot-dark.png">dark</a>.</sub></p>

## Why Hindsight

Coding agents keep a full record of every session on your disk: what you asked, what they answered,
every file they read or changed and every command they ran. It's all there, but as JSON Lines files
of thousands of lines each, one JSON object per line, named by ids rather than by what you did.

Hindsight turns those files back into something you can read: find yesterday's session by its first
prompt, see what the agent changed and why, check how many tokens it took, copy the command to pick
it up again, or export it as Markdown for a pull request or a write-up. It only reads, and it never
goes online.

## Quick start

1. **Download** `Hindsight-<version>.zip` from the [latest release](https://github.com/m7amdelbana/hindsight/releases/latest),
   unzip it and drag **Hindsight.app** into Applications.
2. **Open it once with right-click › Open** (see [Install](#install) for why).
3. **That's it.** Hindsight reads Claude Code's sessions from `~/.claude/projects` and Codex's from
   `~/.codex/sessions` by itself. Pick a project, then a session.

> [!TIP]
> No sessions on this Mac? Clone this repo, press ⌘O and choose its [`samples`](samples) folder:
> a few made-up sessions from two made-up projects, *lantern* and *orbit-api*.

## Features

### Find a session

- **Sessions by project.** Projects are named after the folder each session ran in, newest first,
  with **All Sessions** on top.
- **A useful title.** The session's own title when it has one, otherwise its first prompt, with when
  it last changed, how many messages it has and the model.
- **Filter as you type** by title, project, model or session id.
- **Search everything.** Full-text search across every session's prompts and replies, with the
  matching text in context. Click a hit to open the session at that message.

### Read a session

- **A conversation, not a log.** Your prompts and the agent's replies as rendered Markdown, clearly
  told apart, with code highlighted.
- **Tool calls folded to one line**: the tool and what it was for (`Edit src/theme.css`,
  `Bash go test ./...`). Open one for its full input and result; edits show as a diff and failed
  calls are marked.
- **Thinking folded** out of the way, one click to read.
- **Subagents in their place.** Work a subagent did shows up under the call that started it.
- **Long output trimmed**, with **Show all** to read the rest.
- **Images** pasted into the conversation or returned by tools, loaded when you ask for them.
- **Light and dark.** Follows the system, or choose one in View › Appearance. **Find in page** with ⌘F.

### Understand it

The details panel sums up the open session:

- **When:** started, last activity and duration; prompts, replies, tool calls (and how many failed).
- **Where:** the project's folder, git branch and session id, and **Copy Resume Command**
  (`cd <project> && claude --resume <id>`) to carry on where it stopped.
- **Tokens:** input, output, cache read and cache write, and what subagents used.
- **Files changed**, with how many times each; click one to jump to its first change.
- **Commands run**, in order.

### Stay in sync

- **Live sessions.** A session that's still running updates as the agent writes, without reloading
  what's already on screen; **Jump to Latest** (⌘↓) takes you to the end.
- **New sessions appear** in the sidebar on their own.
- **Export as Markdown** (⇧⌘E), copy a single message, Reveal in Finder or copy the file's path.
- **Other folders.** Choose any folder of session files with ⌘O (a backup, another machine's copy);
  recent folders are one click away, and **Use the Default Locations** goes back.

## Install

1. Download `Hindsight-<version>.zip` from the [latest release](https://github.com/m7amdelbana/hindsight/releases/latest).
2. Unzip it and move **Hindsight.app** to your Applications folder.
3. The first time, **right-click Hindsight.app › Open** and confirm. On recent macOS versions you may
   need **System Settings › Privacy & Security › Open Anyway** instead.

Hindsight is signed ad hoc, not notarized by Apple (that needs a paid developer account), which is why
macOS asks once. If you prefer, [build it yourself](#build-from-source) from the source in this repo.

**Requires** macOS 14 Sonoma or later, on Apple silicon or Intel.

## Keyboard shortcuts

| Shortcut | Action |
|---|---|
| **Sessions** | |
| ⌘O | Choose a folder of sessions |
| ⌘R | Reload the session list |
| ⇧⌘E | Export the session as Markdown |
| ⇧⌘C | Copy the resume command |
| ⌥⌘C | Copy the session file's path |
| ⇧⌘R | Reveal in Finder |
| **Reading** | |
| ⌘↓ | Jump to the latest message |
| ⌥⌘] / ⌥⌘[ | Expand all tool calls / collapse everything |
| ⌘F | Find in page |
| ⌘G / ⇧⌘G | Next / previous match |
| **View** | |
| ⌃⌘S | Show or hide the sidebar |
| ⌥⌘I | Show or hide the session details |
| ⌘= / ⌘- / ⌘0 | Zoom in / out / actual size |

## FAQ

<details>
<summary><b>Does Hindsight change my sessions?</b></summary>

No. It only ever reads: nothing under `~/.claude`, `~/.codex` or a folder you choose is written,
moved or deleted, and it won't export into those folders either.
</details>

<details>
<summary><b>Does it send anything over the internet?</b></summary>

No. Everything is read and shown on your Mac, there are no analytics or update checks, and remote
images in a message are shown as a label instead of being downloaded. See [Security](#security).
</details>

<details>
<summary><b>Is it safe to open a session that contains strange content?</b></summary>

Yes. A session holds whatever went through it: web pages, file contents, command output. Hindsight
treats all of it as untrusted text. Nothing from a session is ever run, raw HTML is shown as text,
and a strict Content-Security-Policy blocks anything that slips through. Details in [Security](#security).
</details>

<details>
<summary><b>How big a session can it open?</b></summary>

Big ones. Files are memory-mapped and parsed in parallel, and the first messages show while the rest
is still loading. On an Apple M5 Pro a 620 MB session shows its first messages in about 0.05 s
and is fully loaded in under 2 s. Messages are drawn as plain text first and rendered as Markdown
when they scroll into view.
</details>

<details>
<summary><b>Why doesn't Find (⌘F) find text inside a folded tool call?</b></summary>

Find in page searches what's on the page: messages, tool summaries and the tool calls you've opened.
Open them all with ⌥⌘] first, or use the sidebar's **Search all sessions**, which searches prompts and
replies in every session at once.
</details>

<details>
<summary><b>Which Codex sessions does it read?</b></summary>

The `rollout-*.jsonl` files in `~/.codex/sessions`: their prompts, replies, folder, branch and token
totals. Codex's format isn't documented, so entries Hindsight doesn't know yet show as a small grey
row rather than being guessed at. The resume command is only offered for Claude Code.
</details>

<details>
<summary><b>Why does macOS warn me the first time?</b></summary>

Because the app isn't notarized by Apple, which needs a paid developer account. Right-click › Open
once and macOS remembers your choice. You can also build it from source.
</details>

<details>
<summary><b>Is this an Anthropic or OpenAI product?</b></summary>

No. Hindsight is an independent open-source project and isn't affiliated with, endorsed by or
sponsored by Anthropic or OpenAI. Claude Code and Codex are their respective owners' products; it
just reads the files they leave on your disk.
</details>

## Build from source

You need macOS 14 or later and the Swift 5.9+ toolchain (Xcode 15+ or the Command Line Tools).
There's no Xcode project: it's a Swift package.

```bash
git clone https://github.com/m7amdelbana/hindsight.git
cd hindsight

# Run it straight from the checkout
swift run Hindsight

# Or build Hindsight.app (universal, ad-hoc signed) and a zip for releases
scripts/build-app.sh
open build/Hindsight.app

# Check the parser on the samples, or time it on a session of your own
swift run -c release hindsight-check selftest samples
swift run -c release hindsight-check bench path/to/session.jsonl
```

`scripts/build-app.sh` reads a few environment variables:

| Variable | Default | Meaning |
|---|---|---|
| `VERSION` | `1.0.0` | Version written into the app and the zip's name |
| `CONFIGURATION` | `release` | `release` or `debug` |
| `ARCHS` | `"arm64 x86_64"` | Architectures to build |
| `OUT` | `build` | Output folder |

### Project layout

```text
Sources/HindsightCore/          reading sessions (no UI)
  JSONLines.swift               memory-mapped files, line splitting, line references
  LineParser.swift              one line of Claude Code or Codex JSON to what Hindsight shows
  TranscriptBuilder.swift       lines to messages and tool calls, tokens, files, commands
  TranscriptSession.swift       parallel loading, live tail, subagents, full text on demand
  Library.swift                 finding sessions and summing them up cheaply for the sidebar
  FullTextSearch.swift          search across every session
  MarkdownExport.swift          a session as Markdown
Sources/Hindsight/              the SwiftUI app
  HindsightApp.swift            app entry, menus and shortcuts
  AppModel.swift                folders, session list, the open session, search, actions
  SidebarView.swift             projects, sessions and search results
  InspectorView.swift           the session details panel
  ConversationController.swift  the WKWebView and the hindsight:// scheme
  FolderWatcher.swift           FSEvents: new sessions and live updates
Sources/HindsightCheck/         hindsight-check: self-test, benchmark, scan, search
Resources/Renderer/             the bundled page: renderer, styles, vendor libraries
Support/Info.plist              bundle info and the folder / .jsonl "Open With" types
scripts/                        build-app.sh, make-icon.swift, make-samples.py
samples/                        made-up sessions to try the app on
```

## How it works

- A SwiftUI app (`NavigationSplitView`, an inspector, SF Symbols) built with Swift Package Manager.
- **The sidebar is cheap.** Each session file is skimmed rather than parsed: messages are counted
  with a quick byte check, and only the first messages and the last few are decoded for the title,
  folder, branch, model and times. A full parse only happens when you open a session.
- **Opening is parallel.** The file is memory-mapped, split into chunks at line ends and parsed on
  every core; the first chunk is sent to the page before the rest is done. Long tool output stays on
  disk: Hindsight keeps where each line is and reads it again when you open it.
- **Live updates read only what's new.** The folders are watched with FSEvents; an open session is
  read from where Hindsight stopped, and a half-written last line waits for the next change.
- **The conversation** is a `WKWebView` that loads a bundled page from a private `hindsight://`
  scheme. Markdown becomes HTML with [marked](https://github.com/markedjs/marked), is cleaned by
  [DOMPurify](https://github.com/cure53/DOMPurify), highlighted by [highlight.js](https://highlightjs.org)
  and styled with [github-markdown-css](https://github.com/sindresorhus/github-markdown-css).
- **Formats are read, never guessed.** Only entries whose shape Hindsight knows are shown as
  messages; anything else becomes a small "unsupported entry" row, so a new version of a tool can't
  break the app.

## Security

Sessions contain whatever went through them, so Hindsight treats every byte as untrusted:

- **Read-only.** Hindsight never writes, moves or deletes anything in the folders it reads, and
  refuses to export into them.
- **Nothing runs.** No command or script from a session is ever executed. Web links open in your
  browser only when you click them, and Copy Resume Command only puts text on the clipboard.
- **Sanitized.** Raw HTML in a message is shown as text. The rendered HTML goes through DOMPurify
  before it's shown: `<script>`, event handlers (`onclick`, `onerror`, …), `javascript:` and `data:`
  links, `<iframe>`, `<object>`, `<embed>`, `<svg>`, forms, `<style>` and `style` attributes are removed.
- **Locked down.** A strict Content-Security-Policy lets only Hindsight's own bundled scripts run, so
  even something that slipped past the sanitizer wouldn't execute. Frames, plugins, forms and network
  connections are blocked, and the page can't navigate anywhere.
- **Offline.** Nothing is fetched from the network. Images are shown only when they're stored in the
  session itself.
- **Not sandboxed.** Like any file viewer, Hindsight can read any folder you choose.

Found a security problem? Please email it to [m7amdelbana@gmail.com](mailto:m7amdelbana@gmail.com)
rather than opening a public issue.

## Contributing

Issues and pull requests are welcome.

- **Found a bug?** [Open an issue](https://github.com/m7amdelbana/hindsight/issues/new) with your macOS
  version and the tool and version that wrote the session. Please **don't attach real sessions**: they
  hold your code and prompts. Describe the entry's shape, or write a small made-up one like those in
  [`samples`](samples).
- **Sending a change?** Keep it focused, run `swift run -c release hindsight-check selftest samples`
  and `scripts/build-app.sh`, and try it on `samples` in both light and dark before opening the pull
  request. CI builds every push and pull request on macOS.
- **New sample sessions** come from [`scripts/make-samples.py`](scripts/make-samples.py), with
  invented content only.
- **Ground rules:** Hindsight stays read-only, stays offline (no network calls, analytics or remote
  assets) and treats every session as untrusted. A new bundled library brings its license into
  [`Resources/Renderer/licenses`](Resources/Renderer/licenses).

## Credits

Hindsight bundles these open-source projects; their licenses are in
[`Resources/Renderer/licenses`](Resources/Renderer/licenses).

| Project | Used for | License |
|---|---|---|
| [marked](https://github.com/markedjs/marked) | Markdown to HTML | MIT |
| [DOMPurify](https://github.com/cure53/DOMPurify) | Sanitizing the HTML | Apache-2.0 or MPL-2.0 |
| [highlight.js](https://github.com/highlightjs/highlight.js) | Syntax highlighting | BSD-3-Clause |
| [github-markdown-css](https://github.com/sindresorhus/github-markdown-css) | GitHub's look | MIT |

Hindsight is not affiliated with Anthropic or OpenAI. Claude and Claude Code are trademarks of
Anthropic; Codex is a trademark of OpenAI.

## Author

<div align="center">

**Mohamed Elbana**<br>
Software Engineer

[![Email](https://img.shields.io/badge/Email-m7amdelbana%40gmail.com-131316?logo=gmail&logoColor=white)](mailto:m7amdelbana@gmail.com)
[![LinkedIn](https://img.shields.io/badge/LinkedIn-m7amdelbana-0A66C2?logo=data:image/svg%2Bxml;base64,PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjAgMCAyNCAyNCI%2BPHBhdGggZmlsbD0iI2ZmZiIgZD0iTTMuNiA4LjZoMy43VjIwLjRIMy42ek01LjQ1IDIuNmEyLjE1IDIuMTUgMCAxIDEgMCA0LjMgMi4xNSAyLjE1IDAgMCAxIDAtNC4zek05LjYgOC42aDMuNTV2MS42MmguMDVjLjUtLjk0IDEuNy0xLjkzIDMuNS0xLjkzIDMuNzUgMCA0LjQ0IDIuNDcgNC40NCA1LjY4djYuNDNoLTMuN3YtNS43YzAtMS4zNi0uMDMtMy4xMS0xLjktMy4xMS0xLjkgMC0yLjE5IDEuNDgtMi4xOSAzLjAxdjUuOEg5LjZ6Ii8%2BPC9zdmc%2BCg%3D%3D)](https://www.linkedin.com/in/m7amdelbana/)
[![GitHub](https://img.shields.io/badge/GitHub-m7amdelbana-181717?logo=github&logoColor=white)](https://github.com/m7amdelbana)
[![Phone](https://img.shields.io/badge/Phone-%2B20%20114%20933%206618-1FA855?logo=data:image/svg%2Bxml;base64,PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjAgMCAyNCAyNCI%2BPHBhdGggZmlsbD0iI2ZmZiIgZmlsbC1ydWxlPSJldmVub2RkIiBkPSJNOC41IDEuNWg3YTIuNSAyLjUgMCAwIDEgMi41IDIuNXYxNmEyLjUgMi41IDAgMCAxLTIuNSAyLjVoLTdBMi41IDIuNSAwIDAgMSA2IDIwVjRhMi41IDIuNSAwIDAgMSAyLjUtMi41ek04IDQuNXYxM2g4di0xM3pNMTAuNSAxOS4yaDN2MS40aC0zeiIvPjwvc3ZnPgo%3D)](tel:+201149336618)

If Hindsight helps you make sense of your sessions, a ⭐ helps others find it.

</div>

## License

[MIT](LICENSE) © 2026 Mohamed Elbana: use it, change it and share it, even commercially, as long as
the copyright notice stays. The bundled libraries keep their own licenses (see [Credits](#credits)).
