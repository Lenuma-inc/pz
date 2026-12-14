# Changelog

All notable changes to this project will be documented in this file.

## [Unreleased]

## [0.13.1] - 2026-12-14

### Added
- Added `gpt-6.3-astra` to the OpenAI model catalog.

## [0.13.0] - 2026-12-09

### Breaking changes
- OpenAI authentication now uses Sign in with ChatGPT and the Codex backend.
- MCP tools are discovered on demand through `mcp` and invoked through `mcp_call` instead of being exposed directly. Use `codemode` to sequence MCP calls with the usual approvals.
- Building pz now requires Zig 0.17.0 or later.

### Added
- Embedded guides via `pz --docs` and live integration reload via `/reload`.
- Structural edits, hashline edits, checkpoints and rewind, persistent evaluation, debugger integration, and optional tool discovery through `xdev`.
- Specialized web handlers for package registries, documentation, forums, and ALT Linux tasks.
- Codex quota in the TUI footer and progress reporting for swarm workers.

### Changed
- Sessions default to `~/.pz/sessions/`, and `pz --continue` selects sessions from the current working directory. To keep older checkout-local sessions in the shared history, close pz and move their `.jsonl` files from `./.pz/sessions/` without overwriting existing files.
- File writes outside the workspace require one-time approval; manual workspace edits are directed through tools that show diffs.
- The TUI caches transcript block heights, displays user prompts as plain text, and wraps Markdown table cells instead of clipping them.

### Fixed
- Build provider request headers after OAuth refresh, reuse existing logins, and handle invalid UTF-8 in provider responses.
- Allow swarm cancellation while workers are waiting for providers.
- Prevent crashes on oversized attachment paths and integer overflow when parsing `env -u`.

## [0.12.2] - 2026-11-20

### Fixed
- Request fresh approval after a denial when the user explicitly asks again.
- Treat requested changes to pz instructions and approval behavior as source edits for future builds.

## [0.12.1] - 2026-11-19

### Added
- GPT-6.2 Sol and GPT-6.2 Astra in the bundled OpenAI model catalog, with reasoning efforts and context windows from the official Codex catalog.

### Changed
- Refresh OpenAI model ordering and the GPT-6.1 Sol context window from the official catalog.

## [0.12.0] - 2026-11-16

### Added
- GitHub issue and pull request discussions in the repository inspection tool.
- cgit and gitoskop backends for repository inspection.

### Fixed
- Use the swarm lifecycle for delegated agents.
- Recover interrupted tool calls without leaving incomplete tool responses.

## [0.11.0] - 2026-11-13

### Added
- Generic HTTP RPC and JSON-RPC 2.0 support in the web tool.

### Fixed
- Interrupt stalled HTTP requests when a new message arrives.
- Avoid full TUI redraws during text selection.

## [0.10.1]

### Fixed
- Retry an HTTP chunk truncation once before any response events are emitted, without replaying partial output or tool calls.

## [0.10.0] - 2026-11-12

### Added
- Native plugin tool rendering API for visual plugin ports.
- Reversible context folding inspired by billion-context.
- Native MCP discovery adapter and proxy API for plugins.
- Multi-step tool extensions and web-access adaptation.
- Plugin `footer_render` event and powerline-footer example.

### Fixed
- Include plugin commands in slash completion.
- Restore Zig 0.17 compatibility for the context snapshot test fixture.

## [0.9.1] - 2026-11-11

### Added
- Experimental cc-safety-net-inspired JavaScript plugin example for lexical command and secret-path checks.

### Fixed
- Include the Tokenator and Dahl quota modules in source distributions, fixing release builds that failed with missing provider imports.

## [0.9.0] - 2026-11-11

### Added
- Embedded JavaScript plugins powered by QuickJS-ng, including extensions to built-in tools.
- OpenRouter account login and named OpenAI-compatible endpoints.
- Configuration switches for Exa, MCP, LSP, and skills.

### Changed
- Keep OpenAI as the sole built-in provider implementation, with other endpoints using the compatibility layer.
- Defer remote model discovery until needed to reduce startup work.
- Hide the LSP startup section when no servers are installed.
- Clarify the approval flow for protected configuration edits.

### Fixed
- Skip invalid session replays when listing sessions and reject appends to torn JSONL records.
- Prevent TUI crashes on trailing escapes in unterminated strings.
- Restore Zig 0.17 compatibility for plugin C bindings and null-terminated string allocation.

## [0.8.0] - 2026-11-09

### Added
- Attach images to video clips and join clips with FFmpeg.
- Call OpenAPI operations through the web tool.

### Changed
- Use Zig 0.16.0 for release builds.

### Fixed
- Allow regex filtering of raw web responses.
- Handle TUI shortcuts with non-Latin keyboard layouts and Shift+Backspace.
- Show a toast when selected text is copied.
- Prevent fragmented mouse reports from leaking into TUI input.

## [0.7.0] - 2026-11-08

### Added
- Built-in LSP diagnostics, definitions, references, hover, symbols and call hierarchy with compact output.
- LSP server configuration, startup status and explicit downloads through a server picker with runtime requirements.
- Exa search through the web tool, with optional API key.
- Role-aware swarm workflows.

### Changed
- Remove What's New from the startup screen.
- Reuse OpenAI prompt caches by session and improve cache affinity diagnostics.
- Reduce redundant context and compact before continued model calls.
- Use Zig 0.17.0 for release builds.

### Fixed
- Use model metadata for context windows instead of a hardcoded fallback.

## [0.6.0] - 2026-11-06

### Added
- Arch Linux PKGBUILD for building tagged releases on x86_64 and aarch64.

### Fixed
- Preserve user prompts when referenced attachments are missing, unreadable, unsupported or exceed attachment limits; keep successfully loaded attachments.
- Ignore quoted Zig builtin names in compiler diagnostics instead of treating them as attachment paths.
- Replace removed Zig APIs in runtime helpers and test fixtures to restore build and test compatibility.

## [0.5.4] - 2026-11-04

### Fixed
- Treat existing absolute file and directory paths as prompts rather than slash commands, including directory names containing spaces.
- Avoid slash-command completion for existing filesystem paths without automatically quoting dropped paths.
- Distinguish protected-path access and command parsing failures from sandbox denial, avoiding misleading requests for repeated approval.

## [0.5.3] - 2026-11-04

### Fixed
- Allow `find -name AGENTS.md` without granting access to protected files.
- Sanitize invalid UTF-8 in collapsed tool output before rendering to prevent TUI crashes.
- Fix agent harness module boundaries and test compilation errors.
- Prevent audit spool and escalation approval tests from looping indefinitely.

## [0.5.2] - 2026-11-03

### Added
- Bounded extraction of Next.js/RSC content when server-rendered HTML contains little text, with explicit notices for JavaScript app shells.
- Image support in the read tool, with binary files rejected from text reads.

### Fixed
- Preserve article titles, feed cards, landing-page sections, ordered list counters and inline code during Markdown extraction.
- Redact sensitive lines instead of hiding an entire web article; keep multiline private-key material hidden.
- Download raw web responses up to 4 MiB independently of the output budget, with line selection and exact continuation.
- Expand tool output with Ctrl+O.
- Avoid repeating the MCP startup block when resuming a session.
- Ignore Zig builtins in pasted logs instead of treating them as file attachments.

## [0.5.1] - 2026-11-03

### Fixed
- Preserve HTML table columns as Markdown, promote the first nonempty row to the header, and keep list markers with their text.
- Prefer explicit article bodies over recommendation cards and surrounding page content.
- Apply web output limits during pagination, defer tables to a fresh page when needed, and report the last complete line and exact continuation, including byte offsets for oversized lines.

## [0.5.0] - 2026-11-03

### Added
- Readable Markdown output for web pages, article JSON and RSS/Atom feeds, with numbered line ranges, JSON field selection and regex search for values such as application versions.
- Raw web response mode for callers that need the original body; browser verification pages are explicitly reported as blocked content.

### Changed
- Bound default web output to 80 lines and 8 KiB, with up to 4 MiB downloaded for extraction. Auto extraction requires Python 3; regex search reuses ripgrep.

### Fixed
- Preserve clickable Markdown links through TUI rendering, wrapping and redraws.
- Prefer UTF-8 clipboard text on Wayland and exclude the scrollbar from copied selections.
- Ignore file paths embedded in pasted code instead of opening them as attachments.
- Honor approved writes to pz configuration while retaining ordinary path confinement; limit special configuration approval handling to `.pz`.
- Render context review as Markdown and support mouse-wheel scrolling.

### Tests
- Added web extraction coverage for HTML, article JSON, RSS/Atom, verification pages, JSON paths and version searches.
- Added regressions for clickable links, clipboard MIME selection, scrollbar selection, pasted-code attachments, configuration approval and context review.

## [0.4.0] - 2026-11-01

### Added
- MCP clients over stdio and Streamable HTTP, including JSON/SSE responses, session handling and custom HTTP headers.
- MCP server configuration through `mcpServers`, automatic tool discovery and invocation alongside built-in tools.
- MCP startup status in the TUI and the `/mcp` command for server status and tool inventories.

### Fixed
- Select the lowest supported thinking level for session compaction instead of forcing unsupported thinking-off requests.
- Remove compaction debug output that overwrote the TUI during file-operation extraction.
- Keep the compaction spinner visible without blinking and stop it immediately when compaction finishes.

### Changed
- Animate the compaction indicator while waiting for summaries and report context size, percentage reduction and record counts after compaction.

### Tests
- Added MCP integration coverage for tool calls, HTTP authentication failures, redirects, disabled and failed servers, and large tool inventories.
- Added compaction regressions for supported thinking levels, reduction reporting, progress cleanup and spinner rendering.

## [0.3.0] - 2026-10-31

### Added
- Explicit `--yolo` execution without approval prompts or bash sandboxing; enforced signed policy rejects this mode, and project-context trust remains temporary.

### Fixed
- Preserve opaque OpenAI reasoning items across tool calls and session replay.
- Pass the active model, provider and thinking level to child agents and newly spawned swarm workers, including settings changed in the TUI.
- Allow sandbox startup when `.codex` or another protected configuration path is a regular file; keep that file read-only.
- Enable interactive approval requests for tasks supplied at TUI startup with `-p`.
- Paginate GitHub directory and tree output instead of discarding oversized listings.

### Changed
- Strengthen research persistence and recovery instructions, including inspecting embedded data and scripts when HTML lacks the requested content.
- Clarify tool failures and bound remote repository research.

## [0.2.0] - 2026-10-31

### Added
- Native OpenAI streaming provider (`/v1/responses`) with text, reasoning, tool-call, usage, and stop/error event mapping.
- Interactive session resume with `pz resume` and `-r`, plus immediate continuation with `pz resume --last`, `-c`, or a session ID.
- Local text, image, document, archive, audio and video attachments; clipboard image support on Wayland, X11 and macOS.
- Public repository inspection through the `github` tool for GitHub, GitLab, Gitea, Forgejo and Codeberg, including bounded file reads, trees, history, branches and tags.
- Typed FFmpeg operations for inspection, thumbnails, trimming, resizing, rotation, mirroring, playback speed and muting.
- Explicit trust review for new or changed AGENTS.md context at startup and on `/reload`.
- Working child-agent execution, discovered skill loading, single-file patching and session task lists.

### Changed
- Require Zig 0.16.0; update the release workflow toolchain accordingly.
- Runtime native-provider selection is now provider-aware (`anthropic` and `openai`) instead of Anthropic-only.
- OAuth token refresh is now provider-scoped in shared auth code (`refreshOAuthForProvider`), with Anthropic and OpenAI using the same typed flow.
- Missing-provider diagnostics are now provider-specific for native providers and explicit for unsupported native labels.
- Removed Pi-parity-specific snapshot/doc naming from runtime/TUI tests and docs in favor of pz-owned behavior coverage.
- Align thinking controls with supported model efforts, preserve distinct high/xhigh requests, and accept Kitty Shift+Tab.
- Bound routine search output and long-line previews; shorten agent instructions while preserving authorization and verification rules.
- Render repository metadata and patches as compact text with explicit pagination and truncation notices.

### Fixed
- Use Zig's secure entropy API for audit redaction keys so Linux release builds do not depend on glibc 2.36's `arc4random_buf`.
- Read build commit hashes automatically from Git; release builds no longer require `-Dgit-hash`, and Debug build history no longer requires jj.
- Publish TUI cell changes and editor cursor placement in one synchronized update, hiding the cursor during redraws for Backspace, Delete and arrow-key editing.
- Preserve admitted attachment contents in session history so replay does not reopen deleted temporary files; treat ordinary directory references as context.
- Keep UTF-8 tool previews and footer labels intact when clipping text.
- Sort session picker entries by recent activity and hide sessions without user prompts.
- Avoid treating punctuation after quoted traceback paths as part of attachment filenames.
- Correct overwritten FFmpeg start and duration arguments.
- Handle long SSE lines and HTTP chunk boundaries without losing stream data; report incomplete responses explicitly.

### Tests
- Added comprehensive OpenAI provider unit tests for SSE event parsing, tool-call assembly, usage/stop mapping, and request-body conversion.
- Added auth unit tests for provider-specific refresh request encoding and unsupported-provider rejection.
- Added runtime regression for unsupported native provider labels when `--provider-cmd` is not set.
- Added OpenAI parser property coverage for randomized tool-call argument assembly and stop-reason invariants.
- Added auth parser/request-encoding regressions for escaped callback payloads and form token exchange bodies.
- Added stream parser fuzz coverage for malformed frame inputs with typed-error invariants.
- Added mutation and test-impact gate scripts (`tools/ci/mutation_gate.sh`, `tools/ci/test_impact_gate.sh`); the general CI workflow is currently disabled.
- Added mock-terminal and real PTY regressions for editor redraws, session resume, thinking controls and repository tools, plus attachment replay and UTF-8 clipping coverage.
- Release verification remains pending: the latest full test attempt was blocked by the read-only global Zig cache; new TUI regressions have not been run.

## [0.1.8] - 2026-02-23

### Changed
- Compaction status is now shown in the border status line as a transient `compaction` indicator with spinner/blink treatment; the ambiguous footer `(auto)` badge was removed.
- Manual `/compact` now drives the same compaction indicator path as auto-compaction.

### Fixed
- Markdown tables now render with full Pi-style enclosure (`┌┬┐`, `├┼┤`, `└┴┘`) and stable per-column padding so column boundaries stay aligned.
- Markdown table height accounting now includes border/separator rows, preventing scroll/tail math drift around table blocks.
- CI push failures caused by unformatted table-render changes were eliminated by formatting and validating the full CI command set (`fmt/build/check/test/perf`) before release.

### Tests
- Added transcript and e2e fixture regressions verifying table enclosure glyphs, column alignment, and explicit space padding around cell contents.
- Added harness/panels regressions for compaction indicator lifecycle and placement.

## [0.1.7] - 2026-02-23

### Changed
- Footer status line now prioritizes token/accounting data and shows input/output tokens as `R... W...` (matching Pi-style read/write labels).
- Footer no longer shows provider prefix or input-mode/queue counters (`(anthropic)`, `steering`, `qN`) to reduce clutter.

### Fixed
- Markdown table rendering in transcript view now preserves table row structure instead of wrapping pipe rows into broken layouts.
- Markdown scroll-state handling now advances table/header state correctly for skipped rows, preventing bold/header styling bleed during scrollback.
- Tool call/result transcript blocks now recolor post-factum on result (pending -> success/error) and keep grouped tool rows visually contiguous.
- Footer right-side model rendering now respects left-side stats width and no longer overwrites token/cost counters on narrow terminals.

### Tests
- Added transcript regressions for markdown-aware wrapping, table-row preservation, and skipped-row table-state correctness.
- Added footer regressions validating `R/W` token display and absence of mode/queue text.

## [0.1.6] - 2026-02-23

### Changed
- Updater/version HTTP client now initializes proxy settings from standard env vars (`http_proxy`, `https_proxy`, `all_proxy` and uppercase variants).

### Fixed
- Upgrade HTTP errors now extract meaningful HTML message text (`title`/`h1`/`h2`/`p`) instead of printing truncated markup.
- HTTP 400 upgrade failures now report a targeted hint for proxy/header rewriting scenarios.

### Tests
- Added updater regression covering HTML error-message extraction for 400 responses.

## [0.1.5] - 2026-02-23

### Fixed
- TUI now decodes SS3 arrow sequences (`ESC O A/B`) so Up/Down navigation works in command preview and overlays on terminals using application-cursor mode.
- Slash-command transcript writes now sanitize invalid UTF-8 instead of crashing, preventing `/upgrade` and other command outputs from aborting the UI on non-UTF-8 bytes.

### Tests
- Added input parser regressions for SS3 Up/Down arrow decoding.
- Added runtime regressions for lossy UTF-8 sanitization and safe transcript insertion of invalid command output.
## [0.1.4] - 2026-02-23

### Added
- Shared user-facing error reporter for CLI, TUI, and RPC command paths with actionable `reason` and `next` guidance.

### Changed
- `--upgrade`/`/upgrade` now return structured outcomes and detailed diagnostics (operation, transport/http cause, response snippet, and recovery guidance) instead of opaque error codes.
- Resume-session overlay flow is now centralized so both startup and interactive `/resume` paths use the same picker behavior.

### Fixed
- Command and RPC failures no longer surface raw internal error names by default in user-facing output.
- Improved tool-value validation hint to show accepted tool names directly in the message.

### Tests
- Added update diagnostics tests for HTTP-failure message formatting and response-sanitization behavior.
- Added session-restore UX tests covering resume overlay listing, ordering, and up/down arrow wrap navigation.
- Added explicit runtime test for `-r` (resume latest session) behavior.

## [0.1.3] - 2026-02-23

### Changed
- Native provider auth now accepts environment credentials, with `ANTHROPIC_OAUTH_TOKEN` taking precedence over `ANTHROPIC_API_KEY`.

### Fixed
- Resolved startup failure on machines configured only with `ANTHROPIC_API_KEY` where native provider init previously fell back to `provider_cmd` error.
- Improved missing-provider diagnostic text to direct users to Anthropic auth env vars, `/login anthropic <key>`, or `--provider-cmd`.
- Removed a non-deterministic runtime test skip guard allocation path that could leak under `zig build test`.

### Tests
- Added auth unit tests for env credential precedence and file auth parsing/missing-file behavior.
- Updated runtime no-provider test expectation for the new provider-unavailable diagnostic.

## [0.1.2] - 2026-02-23

### Added
- Self-upgrade support via `--upgrade`, `--self-upgrade`, `/upgrade`, and RPC `upgrade`.
- Release update notifications in TUI with direct upgrade guidance.
- Background-job spinner animation in the footer while jobs are running.
- Footer status now consistently shows project path and active branch.
- New built-in `ask` tool for structured interactive question flows in TUI.
- Input mode toggle (`Alt+Down`) for `steering` and `queue`, with footer status (`mode ... qN`).
- Queued-message picker (`Alt+Up`) to navigate queued prompts and restore one into the editor for editing.
- Persistent background job journal with startup recovery and stale-job cleanup.
- UX behavior spec covering command, footer, bg, and ask-tool behavior.

### Changed
- Release artifacts remain focused on 3 targets: `x86_64-linux`, `aarch64-linux`, `aarch64-macos`.
- Command preview list now includes `upgrade`.
- Top-level runtime execution now uses a labeled `switch` state machine (`init_provider -> init_store -> dispatch -> done`).
- Tool schema generation supports per-tool schema overrides (used by `ask` for nested question payloads).

### Fixed
- Version update notice no longer depends on a one-time startup poll; it appears when async check completes.
- Branch detection in JJ working-copy states now falls back correctly (including parent bookmark lookup).
- Long project paths no longer hide the branch in narrow footer layouts.

### Tests
- Added updater tests for archive extraction, missing binary edge case, and atomic install replacement.
- Added parser/CLI tests for upgrade flags and command dispatch.
- Added footer tests for branch visibility with long paths and JJ bookmark parsing behavior.
- Added input queue tests for `Alt+Down` mode switching, queue overlay selection/edit restore, and queue footer state.
- Added `ask` tool tests for hook wiring, empty-question validation, and hook-failure surfaces.
- Added bg journal tests for replay, cleanup, malformed lines, and stale-entry recovery.
- Added snapshot coverage for slash command + bg lifecycle flow.
- CI now enforces parser performance budget with an explicit ReleaseFast perf gate.

## [0.1.1] - 2026-02-23

### Changed
- Removed `x86_64-macos` from release builds and artifacts.
