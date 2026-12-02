# pz

A security-first coding harness rewritten from the ground up in Zig for enterprise environments. `pz` is not a generic extensible agent platform, for now: the goal is peace of mind through built-in security, policy, and auditability.

## Measured footprint

Local Linux x86_64 measurements on 2026-10-30 with Zig 0.16.0 and
`zig build -Doptimize=ReleaseFast` at commit `c43627bf6b51`:

| Measurement | Result | Scope / method |
|---|---:|---|
| Zig source lines | 96,570 | Physical lines in 153 `src/**/*.zig` files, including comments, blank lines and tests |
| Separate test-module lines | 7,074 | `src/test/**/*.zig`; included above, excludes inline tests elsewhere |
| Binary size | 16.7 MiB | `zig-out/bin/pz`, unstripped, with debug info |
| CLI startup | 1.02 ms | Median of 25 `pz --version` runs; includes process creation |
| CLI peak RAM (RSS) | 2.8 MiB | `pz --version`, Linux `/usr/bin/time -f %M` |

Line counts include tests and are not a production-only code count. These are
local ReleaseFast measurements; CLI startup/RAM do not describe an active TUI,
agent turn or provider response. TUI memory was not remeasured successfully in
this run. The Linux binary is dynamically linked to glibc and libm; bash
sandboxing also requires `bwrap`.

For comparison, the same local Debug build measured 62.4 MiB on disk,
26.36 ms startup and 9.2 MiB peak CLI RSS. ReleaseFast is about 3.7× smaller
even with debug info retained.

## Features

### Harness

- **Interactive TUI** — streaming responses, markdown rendering, syntax highlighting
- **Image rendering** — Kitty graphics protocol support in terminal
- **Slash commands** — `/model`, `/fork`, `/export`, `/compact`, `/share`, `/tree`, and more
- **Autocomplete dropdown** — fuzzy-filtered command and file path completion
- **21 built-in tools** — `read`, `write`, `edit`, `bash`, `grep`, `find`, `ls`, `ask`, `web`, `skill`, `agent`, `patch`, `todo`, `github`, `swarm`, `ffmpeg`, `lsp`, `mcp`, `mcp_call`, `codemode`, `xdev`
- **Skills** — discoverable `/skillname` slash commands with frontmatter, registry, and policy gating
- **Session management** — persist, resume, fork, name, export, share as gist
- **OpenAI OAuth + API key auth** — automatic token refresh for Codex/OpenAI authentication
- **Subscription quotas** — the footer shows used percentages from Codex stream events after a completed request. Window labels follow the reported duration (5h, week, month); missing quota data shows `limits: n/a`. API-key responses may not include subscription quotas.
- **Thinking levels** — OpenAI model metadata determines available levels through max. Shift+Tab skips unsupported levels; adjustments are shown explicitly.
- **Prompt caching** — automatic cache_control on system messages
- **Headless modes** — `--print`, `--json`, and `rpc` for scripting and integration
- **Agent tool** — spawn subagents with dedicated RPC fd, progress streaming, process group isolation
- **Swarm tool** — collaborating live workers with addressed messages and explicit wait/stop/close operations
- **File attachments** — local text, images, documents and bounded video-frame extraction; clipboard images enter the outgoing prompt
- **Zero-alloc hot path** — rendering and input handling avoid heap allocations

### Security

- **Signed policy bundles** — Ed25519-verified policy with lock mode, generation rollback resistance, and expiry
- **Tool sandbox** — process group isolation, env scrubbing, TERM→KILL escalation
- **Linux workspace sandbox** — read the host filesystem, write only the workspace and `/tmp`, block network access. Python environments keep access to their installed interpreters; temporary files and tool caches use `/tmp`. A bash call with `sandbox_permissions: "require_escalated"` and `justification` asks the user to approve that command outside the sandbox. Denial, missing interactive approval, or a verified policy blocks escalation. Explicit `--yolo` runs bash outside the sandbox without approval prompts; project context still requires explicit trust. The flag is rejected when a signed policy is enforced.
- **Egress policy** — deny-by-default endpoint allowlists, bounded deadlines, policy-bound proxy
- **TOCTOU guards** — fd-pinned tool I/O with `readlinkat`/`O_NOFOLLOW`, hardlink rejection, root confinement
- **Symlink escape prevention** — component-by-component path walk for tool paths and context files
- **Shell tokenizer** — parse `bash -c`, quoting, command substitution for policy-driven command denial
- **Prompt injection boundaries** — untrusted content wrapped with provenance markers, context budgets
- **DNS rebinding protection** — private-range blocking on web tool and redirect hops
- **Secret zeroization** — Ed25519 seed/keypair wiped after use
- **Absolute-path commands** — `/share`, `/copy`, editor, paste use absolute paths, not PATH resolution

### Audit

- **Structured audit log** — typed events with severity, outcome, HMAC-SHA256 chained integrity
- **Syslog shipping** — RFC 5424 UDP/TCP with TLS hooks, hostname resolution, reconnect backoff
- **Durable spool** — file-backed audit spool with ordered resend on collector reconnect
- **Keyed redaction** — HMAC-based per-session pseudonyms, non-correlatable across deployments
- **Privileged action audit** — export, share, copy, model change, subagent, editor launch tracked
- **Pipeline sanitization** — ANSI/control stripping and secret redaction for `--print`/`--json` output

### Enterprise

- **Canonical `.pz/` layout** — settings, auth, policy, sessions, audit under one root
- **Signed self-update** — Ed25519 manifest verification, key ring with rollback/downgrade detection, crash-safe install
- **Context-bound approvals** — tool kind, cwd, repo root, policy hash, session lifetime binding
- **LRU approval cache** — bounded eviction for context-bound approvals
- **Fail-closed policy** — unknown keys rejected, unsigned policies rejected in lock mode
- **Secure local storage** — 0700/0600 perms, atomic writes (temp+fsync+rename), O_NOFOLLOW confinement
- **Event loop** — epoll (Linux) and kqueue (macOS/BSD) backends

### Testing

- **Automated coverage** — unit, integration, snapshot (ohsnap), and property (zcheck) tests
- **PTY harness** — real-process TUI tests with ANSI AST parsing
- **Mock infrastructure** — provider, syslog, HTTP, cancel, time mocks
- **Allocator regression** — test-allocator proofs for UAF and leak safety

## Build

The minimum [Zig](https://ziglang.org) version declared in `build.zig.zon` is 0.16.0.

```
zig build
```

The binary lands in `zig-out/bin/pz`.

On Linux, bash execution requires `bubblewrap` (`bwrap`) on `PATH` and permission to create user and network namespaces. A temporary root exposes system directories read-only, mounts the workspace writable, and blocks shell network access.

For an optimized local build:

```sh
zig build -Doptimize=ReleaseFast
```

Builds read the commit hash from Git and require a Git checkout. Release builds embed `CHANGELOG.md`; Debug builds use Git history.

## Run

See the [documentation index](docs/README.md) for configuration, sessions,
automation, and plugin development. Use `pz --docs` to read this guide
from the installed binary and `pz --docs=tools` to browse the
[tool guides](docs/tools/README.md), including their direct CLI topics.
Use `pz --help` for the list of bundled topics.

```
# Canonical state lives under ~/.pz/ and ./.pz/
pz

# Explicit provider and model
pz --provider openai --model gpt-6.1-sol

# Resume a session
pz resume          # picker (also: pz -r)
pz resume --last   # most recent (also: pz -c)
pz resume 123      # specific session ID

# Headless
pz print "explain this codebase"
printf '%s\n' 'hello' | pz json

# Run without approval prompts (bash has your filesystem and network access)
pz print --yolo "Investigate this repository"

# Choose a supported reasoning effort
pz --thinking low
```

### Named OpenAI-compatible endpoints

In the TUI, run `/login openai-compatibility`. The wizard asks for a unique
provider name, an HTTPS API base URL, and an API key (masked). It checks the
`/models` endpoint and saves credentials privately under `~/.pz/`; editing
configuration files is not required. Repeat the command to add another provider
or update an existing name.

The endpoint must support the OpenAI Responses API. Examples of API bases are
`https://inference.dahl.global/v1` and
`https://discovery-api.intern-ai.org.cn/v1` (Atria's website is not its API).
A host-only URL is normalized to `/v1`.

Saved names appear in `/provider` completion. `/model` lists API-discovered models
as `name::model-id`, keeping endpoints with identical model IDs separate. Context
windows are used when the model catalog reports them. For example:

```text
/provider dahl
/model dahl::MiniMaxAI/MiniMax-M2.7
```

## Test

```
zig build test
```

## Changelog

- `CHANGELOG.md` for release-by-release notes
- `pz --changelog` or `/changelog` in TUI for in-app change visibility

## Config

In the TUI, run `/reload` between responses to apply changes to MCP and LSP
settings, plugins, skills, and context files in the active session.

Canonical `pz` state lives under `.pz/`:

- `~/.pz/settings.json` — global defaults
- `./.pz/settings.json` — project-local overrides
- `~/.pz/auth.json` — OAuth / API key credentials
- `~/.pz/state.json` — local machine state
- `~/.pz/sessions/` — persisted sessions shared across working directories. Use `--session-dir`, `PZ_SESSION_DIR`, or the `session_dir` setting to override this location. If `HOME` is unavailable, set a session directory explicitly or use `--no-session`.
- `~/.pz/policy.json` and `./.pz/policy.json` — authoritative signed policy bundles
- `~/.agents/skills/`, `~/.pz/skills/` and `./.pz/skills/` — skill definitions, with later directories overriding earlier ones by directory name
- `AGENTS.md` — policy-controlled context files

To bring sessions from an older checkout into the shared session history, close
any running `pz` instances and move the `*.jsonl` files from
`./.pz/sessions/` into `~/.pz/sessions/`, preserving any existing files there.

For models missing from the built-in context-window registry, set the verified
window size (in tokens) by exact model ID in `settings.json`:

```json
{
  "contextWindows": {
    "your-model-id": 131072
  }
}
```

Values must be positive integers. Explicit values override the built-in registry;
a later configuration file replaces the entire `contextWindows` map. Unknown
models have no assumed window: the UI omits the context percentage and automatic
percentage-based compaction is disabled until a window is configured. Manual
compaction remains available. Use the limit documented by your model provider,
not the illustrative value above.

## Credits and licence

- [Pi](https://github.com/earendil-works/pi) — related coding harness.
- [Oh My Pi](https://github.com/can1357/oh-my-pi) — related coding harness.
- [OpenCode](https://github.com/anomalyco/opencode) — related coding harness.
- [ghgrab](https://github.com/abhixdd/ghgrab) — inspiration for the `github` tool's original repository browsing workflow.
- [ffmpeg-skill](https://github.com/kajisho5/ffmpeg-skill) — inspiration for the `ffmpeg` tool.

`pz` is released under the [MIT licence](LICENSE).

## Attachments and clipboard

Drop local files into the prompt or paste their paths. Quoted paths, escaped
spaces, `file:///` URLs, `~/`, `./`, and multiple files are supported. In multiline
prompts, put each path on its own line or use `@path` / `file:///` explicitly;
paths embedded in pasted code remain text. Ctrl+V
reads images or text from the clipboard using `wl-paste` on Wayland, `xclip`
on X11, or `osascript` on macOS. Pasted images enter the editor as attachments;
press Enter to send them. Their private temporary files remain available for
submission and replay; removing a source file makes replay fail explicitly.

Text is read as UTF-8 regardless of extension. PNG, JPEG, GIF and WebP are
recognized by their contents and sent as image parts. Other supported raster
formats use installed `ffmpeg`. Video containers including MP4, MOV, MKV, WebM
and AVI use `ffprobe` and `ffmpeg` to produce eight chronological frames;
audio is not transcribed. Audio files provide format/stream metadata only.
PDFs use installed `pdftotext` (text only; scans need OCR). DOCX, XLSX, PPTX,
OpenDocument and EPUB text use isolated Python 3; other ZIPs provide a directory
listing without extracting files. Embedded images, macros, spreadsheet display
formatting and document layout are not preserved by text extraction.

Limits: eight files, 4 MiB total extracted content, 100 MiB per source and five
minutes per video. Unknown binaries, missing converters and oversized inputs
fail explicitly. Image input still requires a vision-capable model. Media
generation is a separate provider tool; selecting a Codex model alone does not
expose Codex app tools in pz.

## Repository tools

`grep` uses installed `rg` for regular expressions, including single-file searches;
`find` uses installed `fd` for literal names or glob patterns. Both honor ignore
files. Missing executables fail explicitly. HTTP tools require installed `curl`.

`patch` applies a unified diff to one explicit file, validating all hunks before
writing. It updates or creates files; file deletion and renaming are separate
operations. `todo` keeps a task list for the current runtime session. `skill`
without a name lists the available model-invocable skills.

`github` inspects public GitHub, GitLab, Gitea, Forgejo, cgit and gitoskop repositories
without cloning. It supports directory listings, line-ranged file reads, trees,
history, branches, tags and compact repository metadata. Commit patches and
comparisons are supported on GitHub, cgit and gitoskop. On GitHub/GitLab/Gitea/Forgejo,
`issues` lists one summary line per issue (`state`: `open`, `closed`, `all`),
`issue` reads a body, and `comments` reads paginated discussion; the latter two
require `number` (GitLab IID). Bodies and patches support `from_line`/`to_line`.
Responses omit API noise such as avatars and nested user objects; missing patches
and pagination are reported explicitly.

Examples of model tool arguments:

```json
{"repo":"owner/repo","op":"list","path":"src"}
{"repo":"owner/repo","op":"read","path":"src/main.zig","from_line":1,"to_line":20}
{"api":"forgejo","repo":"https://codeberg.org/owner/repo","op":"tree"}
{"api":"gitea","repo":"https://git.example.org/owner/repo","op":"info"}
{"repo":"doitsujin/dxvk","op":"issue","number":6041}
{"repo":"doitsujin/dxvk","op":"comments","number":6041,"per_page":10}
{"api":"cgit","repo":"https://git.example.org/cgit/project.git","op":"history","offset":0}
{"api":"gitoskop","repo":"https://git.example.org/api/root/project.git","op":"list"}
```

`owner/repo` selects GitHub. There is no host inference or known-host list:
choose the backend with `api` (`github` by default); non-GitHub HTTPS URLs require
an explicit `api` value. cgit and gitoskop `list`/`tree` list one directory, not a
recursive tree. cgit history pages have a server-defined size: keep `page=1` and
continue with `offset` set to the next link's `ofs`, rather than guessing strides.
gitoskop works on any HTTPS host and URL prefix: `repo` is the complete API URL
up to the repository, not the Web UI or the gitoskop project's source URL.
Omit `ref` for the default branch, or specify a branch, tag or commit. Reads are
capped at 2 MiB, other API responses at 8 MiB, and returned output at the normal
tool limit. GitHub directories hitting 1,000 entries and truncated GitHub trees
fail explicitly. Follow page hints to retrieve remaining results. Private
repositories and authenticated API access are not implemented. Requests remain
subject to egress policy.

`ffmpeg` provides fixed local operations: inspect metadata, verify full decoding,
thumbnails, trim, fit to landscape/portrait/square, codec export, GIF creation,
audio extraction and loudness normalization, rotation, mirroring, playback speed
and muting.
Use `op=transform` with `transform=clockwise|counterclockwise|half|horizontal|vertical`,
`op=speed` with a `speed` multiplier from 0.5 to 2 (audio pitch preserved), or
`op=resize` sets exact even pixel dimensions with `width` and `height`, preserving
the full frame with `fit_mode=contain` or filling it with `fit_mode=crop`.
`op=mute` drops audio while copying the video stream into MP4. `op=loudness`
normalizes the first audio stream to -14 LUFS for web playback, re-encoding audio
to AAC while copying video. These operations write `.mp4`; resize, rotation and
speed re-encode H.264/AAC.
`op=insert` creates a silent MP4 from a JPG, PNG or WebP still image; provide
`duration_seconds` and `aspect=landscape|portrait|square`. Set `ken_burns=true`
for a slow zoom and pan; `fit_mode` controls whether the image is padded or cropped.
`op=join` concatenates two clips given by `input` and `input2`; both clips need
audio, and the output is normalized to 1080p H.264/AAC.
For speed, `start_seconds`
is source time and optional `duration_seconds` is output time.
It requires the `ffmpeg` and `ffprobe` executables from [FFmpeg](https://ffmpeg.org/),
checks input/output path policy,
limits inputs to 100 MiB and generated outputs to 64 MiB, and never overwrites
an existing output file. Rendering operations also limit input duration to five
minutes; slowed output without an explicit duration is also capped at five
minutes. Metadata inspection does not impose that duration limit. Each generated
file is checked with ffprobe; use `op=verify` to decode all audio and video streams.
Neither check judges visual quality or whether the edit matches intent.

`agent` runs one child agent. `swarm` coordinates live workers with roles
(`sme`, `coder`, `test_engineer`, `reviewer`), addressed messages, and lifecycle
operations. Its workflow is plan/consult, implement one task at a time, test,
then independently review; SME and reviewer workers have read-only built-in
tools and no MCP servers. Workers share the project checkout, so parallel code
changes are not isolated.

`agent` and `swarm wait` show the worker's last activity and elapsed time.
Use `swarm list` to inspect background workers. `swarm recv` checks the
inbox immediately unless you explicitly give it a timeout.
Set `idle_timeout_ms` on `agent` or `swarm spawn` to stop a worker after
that much provider silence. The default is 0 (off). Provider events reset
the timer, and time spent running tools or waiting for mail is excluded.
This setting is separate from the limit on how long the parent waits.

## Models and keyboard help

The OpenAI picker and thinking controls use a generated catalog from Codex model
metadata. Refresh it with `python3 tools/update-openai-models.py`, then run
`zig build`. This updates the bundled snapshot; pz does not fetch it at startup.
The startup screen shows short hints and skill names; `/hotkeys` lists the full
keyboard help.

## Web

`web` searches the public web with Exa when given a `query`, or fetches a known
URL and extracts readable Markdown when given a `url`.

```json
{"url":"https://example.org/article"}
```

Search works without an API key; set `EXA_API_KEY` to use your own Exa key.
Search results are untrusted; use `web` with a result URL to read a page.

Integrations are enabled by default. Set these fields in `~/.pz/settings.json`
(or project `.pz/settings.json`) to disable them independently:

```json
{"exa": false, "mcp": false, "lsp": false, "skills": false}
```

`skills: false` disables skill discovery, the `skill` tool, and slash skill calls.
`exa: false` disables Exa search while keeping URL fetching available. `mcp: false`
prevents configured MCP servers from starting and hides their tools. `lsp: false`
disables language servers and hides the LSP tool. Existing `mcpServers` settings
can remain in the file; set `mcp` back to `true` to re-enable them. To re-enable
LSP, set `lsp` to `true` for defaults or restore its server settings object.

MCP servers connect on demand. Use `mcp` to list configured servers, search a
named server, and describe one tool's input schema. Use `mcp_call` to run the
discovered tool through the normal approval path. Tool schemas are loaded
only when requested, and call output is capped at 8 KiB.

With MCP servers configured, `codemode` takes a JSON argument with a `code`
string containing an async JavaScript body. For example, after discovering
a tool with `tools.mcp({op: "search", server: "example"})`, call it with
`await tools.mcp_call({name, args})` and return the fields you need.
Scripts run up to 16 sequential MCP operations through normal approval.
Intermediate JSON results stay in the script. The final output is capped
at 8 KiB. The runtime has a two-minute deadline and a 16 MiB heap limit.

Fetching returns readable Markdown: article text, links, tables, numbered lists
and code. Navigation, scripts and sidebar noise are removed. Article JSON becomes
labelled title/body text; other JSON stays compact. RSS/Atom feeds become readable
entries. Next.js/RSC data is used when ordinary HTML has little content.
JavaScript app shells and browser verification pages are reported explicitly;
pz does not execute JavaScript or solve browser challenges.

Auto output defaults to 80 numbered lines and 8 KiB. Use `from_line` and `to_line` for
ranges, or the returned `next from_line=..., line_offset=...` to continue.
Oversized lines split at UTF-8 boundaries. Both modes download at most 4 MiB;
the output budget is applied after line selection. Auto extraction
requires `python3` (standard library only).

For plain HTTPS reads, `web` can use structured sources instead of page HTML:

- **Packages:** npm, PyPI, crates.io, Hex, Hackage, NuGet, Maven Central,
  RubyGems, Packagist, pub.dev, Go modules, and ALT Linux source packages.
  Package cards show the version, registry source link, and a summary or licence
  where available. ALT Linux package pages use the public ALTRepo API; see
  [python3-module-altrepo](https://altlinux.space/fiersik/python3-module-altrepo)
  for the Python client.
- **ALT Linux build tasks:** individual girar task links use the public
  [Taskoteka](https://altlinux.space/rider/taskoteka) API for task state, owner,
  target repository, and subtasks.
- **Forums:** Stack Overflow questions and top-voted answers, Reddit threads,
  and Hacker News items. The API view includes up to 12 answers or top-level
  comments when available.
- **Documentation:** MDN uses prose from the page's `index.json`. Read the Docs
  and docs.rs use site-specific HTML content selection. The Markdown extractor
  resolves relative links against the source page.

If an API cannot be used, `web` reads the original page instead. Requests with
custom headers, `format: "raw"`, or `json_path` bypass API dispatch.

Use `json_path` to select a dot-separated JSON field, including array indices.
Use `pattern` for case-insensitive regex matches in extracted text (requires
`rg`). Use `format: "raw"` for response text without extraction or Python;
it supports the same line ranges, continuation, and `pattern` filtering.
Use `json_path` with auto format. Both modes redact sensitive lines while retaining
surrounding content. A sensitive marker in a minified, single-line response
still hides that entire line.

Call an operation from an OpenAPI JSON document with `openapi`, `operation_id`
and `parameters` (a JSON object string). Put inline path/query/header scalar
values in the object by parameter name; use `body` for a JSON request body.
Calls require approval and are limited to operations served from the
specification's origin. YAML, `$ref`, and server-variable expansion are not
supported yet.

RPC calls use an explicit `url` and `rpc` protocol, without an OpenAPI spec:

```json
{"rpc":"http","url":"https://aur.archlinux.org/rpc/","parameters":"{\"v\":5,\"type\":\"info\",\"arg[]\":[\"yay\",\"paru\"]}"}
{"rpc":"jsonrpc","url":"https://example.org/rpc","rpc_method":"subtract","parameters":"[42,23]"}
```

`rpc: "http"` encodes the `parameters` JSON object into GET query parameters,
keeping any existing query. Set `method: "POST"` to send a URL-encoded form.
Values must be strings, numbers or booleans; arrays repeat the exact key (use
`arg[]` explicitly for APIs such as AUR). Nested objects and null are rejected.
`rpc: "jsonrpc"` sends a JSON-RPC 2.0 POST envelope with `rpc_method`, object or
array `parameters`, and request `id: 1`. Parameters default to `{}` in both modes.
JSON-RPC calls and HTTP POST require approval; HTTP GET uses normal read policy.
Both modes retain egress checks, response redaction, `json_path` and pagination.
Responses, including RPC error envelopes, are returned as received; no batch
calls, notifications, or automatic retries are performed. RPC cannot be combined
with `query`, `openapi`, `operation_id`, or an explicit `body`.


### On-demand tools and anchored edits

`xdev` lists and searches optional tools with `op: "list"`, returns one
schema with `op: "describe"`, and invokes a tool with `op: "call"`. The
catalog keeps optional GitHub, FFmpeg, LSP, and plugin schemas out of routine
model requests. Actual calls still use the target tool's approval path.

Pass `hashline: true` to `read` to get line anchors. Copy the space-separated
`line:hash` anchors for every consecutive line into `edit.anchors`, and place
the full replacement lines, including needed newlines, in `edit.new`. If any
anchor is stale, re-read the range and retry with fresh anchors. Substring
edits still accept `old` and `new`.


### Structural search and exploration checkpoints

Find `ast_grep` and `ast_edit` through `xdev`. Both require `ast-grep` on
PATH and work on one explicit file at a time. Pass the language and an AST
pattern. For an edit, also pass the replacement. Review the before and after
fragments, then repeat the request with its `preview_id` to apply through the
normal approval path. The preview becomes stale if the source or result changes.

Within one user turn, use `checkpoint` with a goal, do the exploration, then
call `rewind` with a concise findings report. Subsequent model requests use
the report in place of that exploration. Original session events and any
workspace changes are retained. A new user message closes the active range.


### Codex subscription quota

The TUI footer shows remaining quota from the local `codex` login and
refreshes it in the background. Run `/usage` for the full quota windows.
The command needs Codex on PATH and uses its App Server. Each window shows
used and remaining percentages and the time until reset when available.
These windows belong to Codex and are separate from the allowance granted
to pz through Sign in with ChatGPT.

### Persistent eval, debugging, and LSP feedback

Through `xdev`, `eval` runs JavaScript in QuickJS or Python in an isolated
Linux worker. Cells keep variables within the running session, and
`reset: true` clears the selected kernel. Python needs `python3` and
`bubblewrap`, and uses the normal approval path.

`debug` starts a workspace Python file through `debugpy` or a compiled
program through `lldb-dap` and stops at its entry point. Use `wait`, `breakpoints`, `threads`, `stack`, `scopes`,
`variables`, and the stepping operations to drive it, then `stop` to
close the worker. The Linux debugger mounts the workspace read-only and
isolates networking. On Arch, install `python-debugpy` for Python or
`lldb` for native executables. Native debugging also needs `python3`
for the isolated DAP transport.

The LSP tool can show type definitions, document highlights, symbol
source by exact name, and code action titles. Language servers start on
the first explicit LSP query for a matching file. Edits report new or
changed diagnostics from running servers. Ask LSP for `diagnostics` to
see the full current list.


## JavaScript plugins

pz embeds QuickJS-ng for explicitly configured JavaScript plugins. No Node,
npm, external interpreter or plugin-host process is required. Without enabled
scripts, no JS runtime is created.

```json
{"plugins": ["./examples/plugins/hello.js"]}
```

Add this to your settings, then use `/plugins` to inspect registrations or
`/hello world` to run the example command. Set `plugins` to `false` or `[]` to
disable them. Paths are relative to the working directory; use absolute paths
in global settings.

API v1 supports synchronous tools, slash/RPC commands, in-memory state and
session/request/tool events. The embedding exposes no filesystem, network or
shell APIs. It does not load TypeScript, npm packages or pi extensions, and does
not yet support custom model providers or compaction implementations. See
[the plugin API and limits](docs/PLUGINS.md) and [examples](examples/plugins/).
