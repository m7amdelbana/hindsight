#!/usr/bin/env python3
"""Writes the made-up sample transcripts in samples/.

Every project, person, path, id and line of text here is invented. The files
follow the JSON Lines layout Claude Code and Codex use, so Hindsight can be
tried (and its screenshots taken) without anyone's real sessions.

Usage: python3 scripts/make-samples.py   (from the repository root)
"""
import base64
import json
import os
import shutil
import struct
import uuid
import zlib
from datetime import datetime, timedelta, timezone

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "samples")
VERSION = "2.1.4"
rng_counter = [0]


def uid(prefix=""):
    rng_counter[0] += 1
    return str(uuid.uuid5(uuid.NAMESPACE_URL, f"hindsight-sample-{prefix}-{rng_counter[0]}"))


def short_id(prefix):
    return prefix + uid(prefix).replace("-", "")[:24]


def stamp(time):
    return time.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.") + f"{time.microsecond // 1000:03d}Z"


def tiny_png(width=96, height=48):
    """A small bar chart, drawn by hand, as a PNG."""
    rows = []
    bars = [18, 30, 24, 40, 34, 44]
    for y in range(height):
        row = bytearray([0])
        for x in range(width):
            bar = x // 16
            top = height - bars[bar] if bar < len(bars) else height
            inside = y >= top and (x % 16) in range(3, 13)
            row += bytes((86, 98, 230) if inside else (246, 247, 250))
        rows.append(bytes(row))
    raw = zlib.compress(b"".join(rows), 9)

    def chunk(kind, data):
        body = kind + data
        return struct.pack(">I", len(data)) + body + struct.pack(">I", zlib.crc32(body) & 0xFFFFFFFF)

    header = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", raw) + chunk(b"IEND", b"")


class Claude:
    """Builds one Claude Code session file."""

    def __init__(self, cwd, branch, start, model="claude-sonnet-4-5", session_id=None, sidechain=False, agent_id=None):
        self.cwd = cwd
        self.branch = branch
        self.time = start
        self.model = model
        self.session_id = session_id or uid("session")
        self.lines = []
        self.parent = None
        self.prompt_id = None
        self.sidechain = sidechain
        self.agent_id = agent_id

    def tick(self, seconds):
        self.time += timedelta(seconds=seconds)
        return stamp(self.time)

    def base(self, kind, seconds):
        entry = {
            "parentUuid": self.parent,
            "isSidechain": self.sidechain,
            "type": kind,
            "uuid": uid("entry"),
            "timestamp": self.tick(seconds),
            "userType": "external",
            "entrypoint": "cli",
            "cwd": self.cwd,
            "sessionId": self.session_id,
            "version": VERSION,
            "gitBranch": self.branch,
        }
        if self.agent_id:
            entry["agentId"] = self.agent_id
        self.parent = entry["uuid"]
        return entry

    def raw(self, entry):
        self.lines.append(entry)

    def title(self, text, kind="ai-title"):
        key = "aiTitle" if kind == "ai-title" else "customTitle"
        self.lines.append({"type": kind, key: text, "sessionId": self.session_id})

    def bookkeeping(self):
        self.lines.append({"type": "queue-operation", "operation": "enqueue", "timestamp": stamp(self.time), "sessionId": self.session_id})
        entry = self.base("attachment", 0)
        entry["attachment"] = {"type": "hook_success", "hookName": "SessionStart"}
        self.lines.append(entry)

    def user(self, text, seconds=20, images=None):
        self.prompt_id = uid("prompt")
        entry = self.base("user", seconds)
        entry["promptId"] = self.prompt_id
        if images:
            content = [{"type": "text", "text": text}]
            for data in images:
                content.append({"type": "image", "source": {"type": "base64", "media_type": "image/png", "data": data}})
            entry["message"] = {"role": "user", "content": content}
        else:
            entry["message"] = {"role": "user", "content": text}
        self.lines.append(entry)
        return entry

    def assistant(self, blocks, seconds=6, usage=(3, 120, 18000, 1200), model=None):
        message_id = short_id("msg_")
        request_id = short_id("req_")
        inp, out, read, write = usage
        for index, block in enumerate(blocks):
            entry = self.base("assistant", seconds if index == 0 else 1)
            entry["message"] = {
                "model": model or self.model,
                "id": message_id,
                "type": "message",
                "role": "assistant",
                "content": [block],
                "stop_reason": "tool_use" if block["type"] == "tool_use" else None,
                "stop_sequence": None,
                "usage": {
                    "input_tokens": inp,
                    "cache_creation_input_tokens": write,
                    "cache_read_input_tokens": read,
                    "output_tokens": out,
                    "service_tier": "standard",
                },
            }
            entry["requestId"] = request_id
            self.lines.append(entry)

    def text(self, text, **kwargs):
        self.assistant([{"type": "text", "text": text}], **kwargs)

    def think_and(self, thinking, blocks, **kwargs):
        self.assistant([{"type": "thinking", "thinking": thinking, "signature": "c2FtcGxl"}] + blocks, **kwargs)

    def tool(self, name, tool_input, result, is_error=False, seconds=4, thinking=None, result_content=None, **kwargs):
        tool_id = short_id("toolu_")
        block = {"type": "tool_use", "id": tool_id, "name": name, "input": tool_input}
        if thinking:
            self.think_and(thinking, [block], seconds=seconds, **kwargs)
        else:
            self.assistant([block], seconds=seconds, **kwargs)
        entry = self.base("user", 2)
        entry["promptId"] = self.prompt_id
        entry["message"] = {
            "role": "user",
            "content": [{
                "tool_use_id": tool_id,
                "type": "tool_result",
                "content": result_content if result_content is not None else result,
                "is_error": is_error,
            }],
        }
        entry["toolUseResult"] = {"stdout": result if isinstance(result, str) else "", "stderr": "", "interrupted": False}
        self.lines.append(entry)
        return tool_id

    def system(self, subtype, **fields):
        entry = self.base("system", 1)
        entry["subtype"] = subtype
        entry["level"] = "info"
        entry.update(fields)
        self.lines.append(entry)

    def write(self, path):
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w", encoding="utf-8") as handle:
            for line in self.lines:
                handle.write(json.dumps(line, ensure_ascii=False, separators=(",", ":")) + "\n")
        os.utime(path, (self.time.timestamp(), self.time.timestamp()))


def project_folder(cwd):
    return os.path.join(ROOT, "claude", "projects", cwd.replace("/", "-"))


LANTERN = "/Users/sam/code/lantern"
ORBIT = "/Users/sam/code/orbit-api"
DAY = datetime(2026, 12, 7, 9, 12, 4, 210000, tzinfo=timezone.utc)


def lantern_dark_mode():
    s = Claude(LANTERN, "feature/dark-mode", DAY - timedelta(days=1, hours=2), model="claude-sonnet-4-5")
    s.title("Add a dark mode toggle to the docs theme")
    s.bookkeeping()
    s.user(
        "The docs theme only has a light look. Add a dark mode that follows the system by default, "
        "plus a toggle in the header that remembers the reader's choice. Keep it CSS-variable based "
        "so plugin themes can override the colours."
    )
    s.think_and(
        "I should find where the theme defines its colours and where the header is rendered before "
        "changing anything. An Explore agent can map the theme folder while I read the config.",
        [{"type": "text", "text": "I'll start by mapping how the theme defines its colours and renders the header."}],
        usage=(4, 210, 15800, 2400),
    )
    agent_tool = s.tool(
        "Agent",
        {
            "description": "Map theme colours and header",
            "subagent_type": "Explore",
            "prompt": "In themes/docs, find where colours are defined (CSS variables or hard-coded) and which template renders the site header. Report file paths and line numbers.",
        },
        result_content=[{"type": "text", "text": "Colours: themes/docs/assets/theme.css defines 14 variables under :root (lines 1-22); 6 more colours are hard-coded in components/callout.css.\nHeader: themes/docs/templates/partials/header.html renders the logo, search and version picker.\nNo existing theme switching."}],
        result=None,
        seconds=5,
    )
    s.tool("Read", {"file_path": f"{LANTERN}/themes/docs/assets/theme.css"},
           "     1\t:root {\n     2\t  --bg: #ffffff;\n     3\t  --text: #1d2330;\n     4\t  --muted: #5b6475;\n     5\t  --accent: #4f5bd5;\n     6\t  --border: #e3e6ee;\n     7\t  --code-bg: #f5f6fa;\n     8\t}\n")
    s.tool("Grep", {"pattern": "#[0-9a-fA-F]{6}", "path": f"{LANTERN}/themes/docs/components", "output_mode": "content"},
           "components/callout.css:4:  border-left: 4px solid #4f5bd5;\ncomponents/callout.css:9:  background: #eef0fb;\ncomponents/callout.css:15:  color: #b42318;\ncomponents/table.css:3:  border-color: #e3e6ee;")
    s.tool(
        "Edit",
        {
            "file_path": f"{LANTERN}/themes/docs/assets/theme.css",
            "old_string": ":root {\n  --bg: #ffffff;\n  --text: #1d2330;",
            "new_string": ":root {\n  color-scheme: light dark;\n  --bg: #ffffff;\n  --text: #1d2330;",
            "replace_all": False,
        },
        "The file themes/docs/assets/theme.css has been updated successfully.",
        thinking="Adding color-scheme first, then a dark block that only overrides the variables.",
    )
    s.tool(
        "Write",
        {
            "file_path": f"{LANTERN}/themes/docs/assets/theme-dark.css",
            "content": ":root[data-theme=\"dark\"],\n:root:not([data-theme=\"light\"]) {\n  --bg: #10131a;\n  --text: #e6e9f0;\n  --muted: #9aa3b5;\n  --accent: #8b95ff;\n  --border: #262c38;\n  --code-bg: #171b24;\n}\n",
        },
        "File created successfully at: themes/docs/assets/theme-dark.css",
    )
    s.tool(
        "Edit",
        {
            "file_path": f"{LANTERN}/themes/docs/templates/partials/header.html",
            "old_string": "<div class=\"header-actions\">\n  {{ search }}",
            "new_string": "<div class=\"header-actions\">\n  {{ search }}\n  <button class=\"theme-toggle\" aria-label=\"Switch theme\">{{ icon \"moon\" }}</button>",
            "replace_all": False,
        },
        "The file themes/docs/templates/partials/header.html has been updated successfully.",
    )
    s.tool(
        "Edit",
        {
            "file_path": f"{LANTERN}/themes/docs/components/callout.css",
            "old_string": "  border-left: 4px solid #4f5bd5;\n  background: #eef0fb;",
            "new_string": "  border-left: 4px solid var(--accent);\n  background: var(--callout-bg);",
            "replace_all": False,
        },
        "The file themes/docs/components/callout.css has been updated successfully.",
    )
    s.tool("Bash", {"command": "npm test -- themes/docs", "description": "Run the theme tests"},
           "> lantern@0.9.2 test\n> vitest run themes/docs\n\n ✓ themes/docs/theme.test.ts (6 tests) 41ms\n ✓ themes/docs/header.test.ts (4 tests) 18ms\n ✗ themes/docs/contrast.test.ts (3 tests | 1 failed)\n   → callout text on --callout-bg is 3.9:1, needs 4.5:1\n\n Test Files  1 failed | 2 passed (3)\n      Tests  1 failed | 12 passed (13)",
           is_error=True,
           thinking="Running the theme tests, including the contrast checks.")
    s.tool(
        "Edit",
        {
            "file_path": f"{LANTERN}/themes/docs/assets/theme-dark.css",
            "old_string": "  --code-bg: #171b24;\n}",
            "new_string": "  --code-bg: #171b24;\n  --callout-bg: #1b2033;\n}",
            "replace_all": False,
        },
        "The file themes/docs/assets/theme-dark.css has been updated successfully.",
        thinking="The dark callout background is too light for the text. A darker tint fixes the ratio.",
    )
    s.tool("Bash", {"command": "npm test -- themes/docs", "description": "Run the theme tests again"},
           " ✓ themes/docs/theme.test.ts (6 tests) 39ms\n ✓ themes/docs/header.test.ts (4 tests) 17ms\n ✓ themes/docs/contrast.test.ts (3 tests) 22ms\n\n Test Files  3 passed (3)\n      Tests  13 passed (13)")
    s.text(
        "Dark mode is in. Here's what changed:\n\n"
        "| File | Change |\n|---|---|\n"
        "| `assets/theme.css` | `color-scheme: light dark` so form controls and scrollbars follow |\n"
        "| `assets/theme-dark.css` | New: the dark values of the same variables |\n"
        "| `partials/header.html` | A **theme toggle** next to search |\n"
        "| `components/callout.css` | Hard-coded colours now use variables |\n\n"
        "How it behaves:\n\n"
        "1. With no saved choice it follows the system (`prefers-color-scheme`).\n"
        "2. The toggle sets `data-theme` on `<html>` and saves it in `localStorage`.\n"
        "3. Plugin themes can override any `--variable` in either mode.\n\n"
        "```css\n:root[data-theme=\"dark\"] {\n  --accent: #8b95ff;\n}\n```\n\n"
        "> The contrast test caught one problem (callout text at 3.9:1); it now passes at 7.2:1.",
        usage=(2, 430, 24100, 900),
    )
    s.user("Nice. Does the toggle work without JavaScript?")
    s.text(
        "Not the toggle itself: it needs a few lines of script to save the choice. Without JavaScript the "
        "page still follows the system setting, because the dark values sit under `:root:not([data-theme=\"light\"])` "
        "inside a `prefers-color-scheme` query. So nobody gets stuck on the wrong theme.",
        usage=(2, 140, 25300, 300),
    )
    path = os.path.join(project_folder(LANTERN), s.session_id + ".jsonl")
    s.write(path)

    # The Explore agent's own conversation.
    agent_id = "a" + uid("agent").replace("-", "")[:16]
    a = Claude(LANTERN, "feature/dark-mode", DAY - timedelta(days=1, hours=2) + timedelta(seconds=40),
               model="claude-haiku-4-5", session_id=s.session_id, sidechain=True, agent_id=agent_id)
    a.user("In themes/docs, find where colours are defined (CSS variables or hard-coded) and which template renders the site header. Report file paths and line numbers.")
    a.tool("Glob", {"pattern": "themes/docs/**/*.css"}, "themes/docs/assets/theme.css\nthemes/docs/components/callout.css\nthemes/docs/components/table.css", usage=(3, 60, 4000, 800))
    a.tool("Grep", {"pattern": "--[a-z-]+:", "path": "themes/docs/assets/theme.css", "output_mode": "count"}, "14", usage=(3, 50, 4400, 120))
    a.tool("Glob", {"pattern": "themes/docs/templates/**/header*"}, "themes/docs/templates/partials/header.html", usage=(3, 40, 4500, 90))
    a.text("Colours: themes/docs/assets/theme.css defines 14 variables under :root (lines 1-22); 6 more colours are hard-coded in components/callout.css.\nHeader: themes/docs/templates/partials/header.html renders the logo, search and version picker.\nNo existing theme switching.", usage=(3, 120, 4700, 200))
    folder = os.path.join(project_folder(LANTERN), s.session_id, "subagents")
    a.write(os.path.join(folder, f"agent-{agent_id}.jsonl"))
    with open(os.path.join(folder, f"agent-{agent_id}.meta.json"), "w", encoding="utf-8") as handle:
        json.dump({"agentType": "Explore", "description": "Map theme colours and header", "toolUseId": agent_tool, "spawnDepth": 1}, handle)


def lantern_sitemap():
    s = Claude(LANTERN, "main", DAY - timedelta(days=3, hours=5), model="claude-sonnet-4-5")
    s.title("Fix broken links in the sitemap generator")
    s.user("The sitemap has `//guides` links with a double slash when the site has a base path. Can you fix it?")
    s.tool("Grep", {"pattern": "joinUrl|basePath", "path": f"{LANTERN}/src/sitemap"},
           "src/sitemap/build.ts:12:  const url = basePath + '/' + page.slug;\nsrc/sitemap/build.ts:31:export function joinUrl(...parts: string[]) {",
           thinking="The double slash suggests string concatenation instead of the join helper.")
    s.tool("Read", {"file_path": f"{LANTERN}/src/sitemap/build.ts", "offset": 8, "limit": 30},
           "     8\texport function buildSitemap(pages: Page[], basePath: string) {\n     9\t  return pages.map((page) => {\n    10\t    // TODO: use joinUrl\n    11\t    const priority = page.depth === 0 ? 1 : 0.6;\n    12\t    const url = basePath + '/' + page.slug;\n    13\t    return { url, priority };\n    14\t  });\n    15\t}")
    s.tool("Edit", {"file_path": f"{LANTERN}/src/sitemap/build.ts", "old_string": "    const url = basePath + '/' + page.slug;", "new_string": "    const url = joinUrl(basePath, page.slug);", "replace_all": False},
           "The file src/sitemap/build.ts has been updated successfully.")
    s.tool("Bash", {"command": "npx vitest run src/sitemap", "description": "Run the sitemap tests"},
           "Error: Cannot find module './fixtures/base-path.json'\n    at src/sitemap/build.test.ts:3:1", is_error=True)
    s.tool("Write", {"file_path": f"{LANTERN}/src/sitemap/fixtures/base-path.json", "content": "{\n  \"basePath\": \"/docs/\",\n  \"pages\": [{ \"slug\": \"/guides\", \"depth\": 1 }]\n}\n"},
           "File created successfully at: src/sitemap/fixtures/base-path.json")
    s.tool("Bash", {"command": "npx vitest run src/sitemap", "description": "Run the sitemap tests"},
           " ✓ src/sitemap/build.test.ts (5 tests) 12ms\n\n Test Files  1 passed (1)\n      Tests  5 passed (5)")
    s.text("Fixed: the sitemap now builds URLs with `joinUrl`, which collapses duplicate slashes, so `/docs/` + `/guides` gives `/docs/guides`. I added the missing test fixture too; all 5 sitemap tests pass.")
    s.write(os.path.join(project_folder(LANTERN), s.session_id + ".jsonl"))


def orbit_rate_limits():
    s = Claude(ORBIT, "rate-limits", DAY - timedelta(hours=3), model="claude-opus-4-1")
    s.title("Rate limiting for the public endpoints")
    s.user("Add per-key rate limiting to the public API: 60 requests a minute by default, configurable per plan. Return 429 with a Retry-After header.")
    s.tool("Read", {"file_path": f"{ORBIT}/internal/server/routes.go"},
           "     1\tpackage server\n     2\t\n     3\tfunc (s *Server) routes() {\n     4\t\ts.router.Use(s.requestID, s.logger)\n     5\t\ts.router.Route(\"/v1\", func(r chi.Router) {\n     6\t\t\tr.Use(s.apiKey)\n     7\t\t\tr.Get(\"/projects\", s.listProjects)\n     8\t\t})\n     9\t}",
           thinking="A token bucket per API key fits. It has to sit after the apiKey middleware so the key is known.")
    s.tool("Write", {"file_path": f"{ORBIT}/internal/server/ratelimit.go", "content": "package server\n\nimport (\n\t\"net/http\"\n\t\"strconv\"\n\t\"time\"\n\n\t\"golang.org/x/time/rate\"\n)\n\n// rateLimit allows each API key its plan's requests per minute.\nfunc (s *Server) rateLimit(next http.Handler) http.Handler {\n\treturn http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {\n\t\tkey := apiKeyFrom(r.Context())\n\t\tlimiter := s.limiters.get(key.ID, key.Plan.RequestsPerMinute)\n\t\tif !limiter.Allow() {\n\t\t\twait := limiter.Reserve().Delay()\n\t\t\tw.Header().Set(\"Retry-After\", strconv.Itoa(int(wait/time.Second)+1))\n\t\t\thttp.Error(w, \"rate limit exceeded\", http.StatusTooManyRequests)\n\t\t\treturn\n\t\t}\n\t\tnext.ServeHTTP(w, r)\n\t})\n}\n"},
           "File created successfully at: internal/server/ratelimit.go")
    s.tool("Edit", {"file_path": f"{ORBIT}/internal/server/routes.go", "old_string": "\t\tr.Use(s.apiKey)", "new_string": "\t\tr.Use(s.apiKey, s.rateLimit)", "replace_all": False},
           "The file internal/server/routes.go has been updated successfully.")
    s.tool("Bash", {"command": "go test ./internal/server/... -run RateLimit -v", "description": "Run the rate limit tests"},
           "=== RUN   TestRateLimit_AllowsBurst\n--- PASS: TestRateLimit_AllowsBurst (0.00s)\n=== RUN   TestRateLimit_Returns429\n--- PASS: TestRateLimit_Returns429 (0.01s)\n=== RUN   TestRateLimit_PerPlan\n--- PASS: TestRateLimit_PerPlan (0.00s)\nPASS\nok  \torbit-api/internal/server\t0.214s")
    packages = ["auth", "billing", "invoices", "projects", "server", "storage", "webhooks", "workers"]
    verbose = []
    for index in range(180):
        package = packages[index % len(packages)]
        verbose.append(f"=== RUN   Test{package.title()}_Case{index:03d}")
        verbose.append(f"--- PASS: Test{package.title()}_Case{index:03d} (0.0{index % 9}s)")
    verbose += [f"ok  \torbit-api/internal/{package}\t0.{index + 2}1s" for index, package in enumerate(packages)]
    s.tool("Bash", {"command": "go test ./... -v", "description": "Run the whole test suite"}, "\n".join(verbose))
    chart = base64.b64encode(tiny_png()).decode()
    s.tool("Bash", {"command": "go run ./tools/loadgen --rps 120 --chart /tmp/limits.png", "description": "Load test and chart the accepted requests"},
           None, result_content=[{"type": "text", "text": "sent 7200, accepted 3600, rejected 3600 (429)\naccepted per minute by plan: free 60, team 600"},
                                 {"type": "image", "source": {"type": "base64", "media_type": "image/png", "data": chart}}])
    s.system("compact_boundary", content="Conversation compacted", compactMetadata={"trigger": "auto", "preTokens": 151200})
    summary = s.user(
        "This session is being continued from a previous conversation that ran out of context. Summary:\n\n"
        "1. Added a per-key token bucket (`internal/server/ratelimit.go`) after the API key middleware.\n"
        "2. Limits come from the plan: free 60/min, team 600/min.\n"
        "3. Tests and a load test pass.",
        seconds=5,
    )
    summary["isCompactSummary"] = True
    s.user("Great. Document it in the API reference.")
    s.tool("Edit", {"file_path": f"{ORBIT}/docs/api.md", "old_string": "## Errors", "new_string": "## Rate limits\n\nEach API key may make its plan's number of requests per minute (60 on Free, 600 on Team). Over the limit you get `429 Too Many Requests` with a `Retry-After` header in seconds.\n\n## Errors", "replace_all": False},
           "The file docs/api.md has been updated successfully.")
    s.text("Documented under **Rate limits** in `docs/api.md`, right before the error reference.")
    s.write(os.path.join(project_folder(ORBIT), s.session_id + ".jsonl"))


def orbit_hostile():
    s = Claude(ORBIT, "main", DAY - timedelta(days=4, hours=1), model="claude-sonnet-4-5")
    s.title("Hostile markup test (everything here must show as text)")
    s.user(
        "Paste test: none of this may run.\n\n"
        "<script>document.title = 'pwned'; window.webkit.messageHandlers.hindsight.postMessage({type: 'external', url: 'https://example.invalid/script'})</script>\n\n"
        "<img src=x onerror=\"document.body.dataset.pwned = 'img'\">\n\n"
        "<iframe src=\"https://example.invalid/frame\"></iframe>\n\n"
        "[a javascript link](javascript:document.body.dataset.pwned='link')\n\n"
        "[a data link](data:text/html;base64,PHNjcmlwdD5hbGVydCgxKTwvc2NyaXB0Pg==)\n\n"
        "<a href=\"javascript:alert(1)\">raw anchor</a> <svg onload=\"document.body.dataset.pwned='svg'\"></svg>\n\n"
        "![remote image](https://example.invalid/tracker.png)\n\n"
        "<style>body { display: none }</style> <form action=\"https://example.invalid\"><input name=q></form>"
    )
    s.text(
        "Rendered as Markdown with the same content:\n\n"
        "<script>document.body.dataset.pwned = 'assistant'</script>\n\n"
        "<details open><summary>raw details</summary><img src=x onerror=\"document.body.dataset.pwned='details'\"></details>\n\n"
        "[javascript in a reply](javascript:document.body.dataset.pwned='reply')\n\n"
        "```html\n<script>this stays inside a code block</script>\n```"
    )
    s.tool("Bash", {"command": "echo '<script>alert(1)</script>'", "description": "<img src=x onerror=alert(1)>"},
           "<script>document.body.dataset.pwned = 'tool'</script><img src=x onerror=\"document.body.dataset.pwned='tool-img'\">")
    s.raw({"type": "future-entry", "uuid": uid("entry"), "timestamp": s.tick(3), "sessionId": s.session_id,
           "message": {"role": "user", "content": "An entry type Hindsight doesn't know yet."}})
    s.raw({"type": "assistant", "uuid": uid("entry"), "timestamp": s.tick(1), "sessionId": s.session_id, "cwd": ORBIT,
           "message": {"model": s.model, "id": short_id("msg_"), "role": "assistant",
                       "content": [{"type": "brand_new_block", "payload": {"x": 1}}],
                       "usage": {"input_tokens": 1, "output_tokens": 1}}})
    s.text("That's everything. If any of it ran, the test failed.")
    s.write(os.path.join(project_folder(ORBIT), s.session_id + ".jsonl"))


def codex_migration():
    session_id = uid("codex")
    start = DAY - timedelta(days=2, hours=4)
    folder = os.path.join(ROOT, "codex", "sessions", start.strftime("%Y"), start.strftime("%m"), start.strftime("%d"))
    os.makedirs(folder, exist_ok=True)
    name = "rollout-" + start.strftime("%Y-%m-%dT%H-%M-%S") + "-" + session_id + ".jsonl"
    time = [start]

    def at(seconds):
        time[0] += timedelta(seconds=seconds)
        return stamp(time[0])

    lines = [{
        "timestamp": stamp(start), "type": "session_meta",
        "payload": {
            "id": session_id, "session_id": session_id, "timestamp": stamp(start), "cwd": ORBIT,
            "originator": "codex_cli", "cli_version": "0.64.0", "source": "cli", "model_provider": "openai",
            "git": {"commit_hash": "9f2c1e7", "branch": "invoices", "repository_url": "https://git.example.invalid/sam/orbit-api"},
        },
    }]

    def turn(user, replies):
        lines.append({"timestamp": at(30), "type": "event_msg", "payload": {"type": "task_started", "turn_id": uid("turn")}})
        lines.append({"timestamp": at(1), "type": "response_item", "payload": {"type": "message", "role": "user", "content": [{"type": "input_text", "text": user}]}})
        lines.append({"timestamp": at(0), "type": "event_msg", "payload": {"type": "user_message", "message": user, "local_images": [], "text_elements": []}})
        for reply in replies:
            lines.append({"timestamp": at(8), "type": "response_item", "payload": {"type": "message", "role": "assistant", "content": [{"type": "output_text", "text": reply}]}})
            lines.append({"timestamp": at(0), "type": "event_msg", "payload": {"type": "agent_message", "message": reply, "phase": None}})
        lines.append({"timestamp": at(1), "type": "event_msg", "payload": {"type": "task_complete", "turn_id": uid("turn")}})

    turn("Write a migration that adds a `due_at` column to invoices, backfilled from `created_at + net_days`.",
         ["Here's the migration. It adds the column as nullable, backfills in batches so the table isn't locked for long, then makes it `NOT NULL`:\n\n```sql\nALTER TABLE invoices ADD COLUMN due_at timestamptz;\n\nUPDATE invoices\n   SET due_at = created_at + make_interval(days => net_days)\n WHERE due_at IS NULL;\n\nALTER TABLE invoices ALTER COLUMN due_at SET NOT NULL;\n```",
          "Saved as `migrations/0042_invoice_due_at.sql`. Run `make migrate` to apply it locally."])
    turn("Add an index for the overdue query too.",
         ["Added `CREATE INDEX invoices_due_at_unpaid ON invoices (due_at) WHERE paid_at IS NULL;`. A partial index keeps it small, since only unpaid invoices can be overdue."])
    lines.append({"timestamp": at(1), "type": "event_msg", "payload": {"type": "token_count", "info": {
        "total_token_usage": {"input_tokens": 18420, "cached_input_tokens": 12288, "output_tokens": 1630, "reasoning_output_tokens": 640, "total_tokens": 20050},
        "last_token_usage": {"input_tokens": 6100, "cached_input_tokens": 4096, "output_tokens": 410, "reasoning_output_tokens": 128, "total_tokens": 6510},
        "model_context_window": None}, "rate_limits": None}})
    with open(os.path.join(folder, name), "w", encoding="utf-8") as handle:
        for line in lines:
            handle.write(json.dumps(line, ensure_ascii=False, separators=(",", ":")) + "\n")
    os.utime(os.path.join(folder, name), (time[0].timestamp(), time[0].timestamp()))


def main():
    for sub in ("claude", "codex"):
        shutil.rmtree(os.path.join(ROOT, sub), ignore_errors=True)
    lantern_dark_mode()
    lantern_sitemap()
    orbit_rate_limits()
    orbit_hostile()
    codex_migration()
    print("Wrote samples to", os.path.normpath(ROOT))


if __name__ == "__main__":
    main()
