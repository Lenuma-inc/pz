# Tools

| Task | Guide | In the terminal |
| --- | --- | --- |
| Search, fetch, or call a remote API | [Web](WEB.md) | `pz --docs=web` |
| Inspect Git history or a remote repository | [Git](GIT.md) | `pz --docs=git` |
| Replace, insert, or delete lines by anchor | [Hashline](HASHLINE.md) | `pz --docs=hashline` |
| Inspect, edit, or convert media | [FFmpeg](FFMPEG.md) | `pz --docs=ffmpeg` |
| Configure language servers or query code | [LSP](LSP.md) | `pz --docs=lsp` |
| Configure a server or discover and call its tools | [MCP](MCP.md) | `pz --docs=mcp` |
| Sequence MCP calls in a script | [Codemode](CODEMODE.md) | `pz --docs=codemode` |
| Delegate work to another agent | [Workers](WORKERS.md) | `pz --docs=workers` |

## Tool selection

The model receives the names and schemas of tools available to its current
turn. Use those schemas when calling tools. In the TUI, `/tools` shows the
active built-in selection. Use `/tools read,grep,find,ls` to select a subset
and `/tools all` to restore the full selection. At startup, use
`--tools read,grep,find,ls` or `--no-tools`.

Selectable names are `read`, `write`, `bash`, `edit`, `grep`, `find`,
`ls`, `agent`, `ask`, `skill`, `web`, `patch`, `todo`, `github`,
`swarm`, and `ffmpeg`. Integrations and optional tools such as `lsp` and
`xdev` derive their availability from settings, policy, and these selections.

| Task | Tools |
| --- | --- |
| Read or find workspace files | `read`, `grep` (requires `rg`), `find` (requires `fd`), `ls` |
| Edit workspace files | `write`, `edit`, `patch` |
| Run commands or ask for a decision | `bash`, `ask` |
| Read a web page or search | `web` |
| Locate skills or track tasks | `skill`, `todo` |
| Delegate work | `agent`, `swarm` |
| Discover and call MCP tools | `mcp`, `mcp_call`, `codemode` |
| Discover optional tools | `xdev` |

Examples of common direct tool calls (each row of JSON is a separate call,
in the order `read`, `grep`, `find`, `ls`, `edit`, `patch`, `todo`, `skill`):

```json
{"path":"src/main.zig","from_line":1,"to_line":15}
{"pattern":"pub fn parse","glob":"*.zig","path":"src","max_results":10}
{"pattern":"**/*config*.zig","path":"src"}
{"path":".","all":true}
{"path":"notes.txt","old":"draft","new":"ready"}
{"path":"notes.txt","patch":"@@ -1,1 +1,1 @@\n-draft\n+ready\n"}
{"items":[{"content":"Verify the settings change","status":"in_progress"}]}
{}
```

`todo` with no arguments reads the task list. `skill` with no arguments
lists available skills, and `{"name":"<directory name>"}` loads one.
The `ask` tool presents choices in an interactive session when available.
Use `write` with `path` and `text` for new files or complete replacements.

## On-demand tools

`xdev` exposes optional tools such as `github`, `ffmpeg`, `lsp`, and
plugins available in the turn. List the catalog with `{"op":"list"}`.
Use `{"op":"describe","name":"lsp"}` to read one schema. Then call
`xdev` with the target arguments under `args`. For example:

```json
{"op":"call","name":"lsp","args":{"operation":"diagnostics","filePath":"src/main.zig"}}
```

The target's normal policy and approval checks apply.

For anchored edits, read with `hashline: true`, pass every consecutive
`line:hash` in `edit.anchors`, and put the complete replacement in `edit.new`.
If an anchor is stale, reread the range before retrying.

### Structural edits, execution, and context

| Tool | Workflow |
| --- | --- |
| `code_search` | Find candidate file ranges by domain terms and related identifiers, without an external model. |
| `ast_grep` | Search one file for a syntactic match with `ast-grep` on PATH. |
| `ast_edit` | Preview a replacement, review its diff, then repeat the arguments with the returned `preview_id` to apply. |
| `eval` | Run a persistent JavaScript or isolated Python cell. Use `reset: true` to clear that kernel. Python uses `python3` and `bubblewrap`. |
| `debug` | Start a workspace Python file or native executable, wait for a stop, set breakpoints or step, inspect frames and variables, then stop the worker. Requires `debugpy` or `lldb-dap` as appropriate. |
| `checkpoint`, `rewind` | Mark exploration with a `goal`, then pass a concise `report` to replace that exploration in model context during the same turn. Session history and file changes are retained. |

Read the live schema using `xdev describe` before calling these tools.

For point navigation, start with `grep` when you know the spelling. When you
know only the behavior, query the local code index first:

```json
{"op":"call","name":"code_search","args":{"query":"verify session credentials","glob":"*.zig","limit":6}}
```

`code_search` uses the same `fd` dependency as `find`. It ranks short line
ranges by identifier matches and term co-occurrence within the repository.
It does not install Semble, download models, or send code outside the machine.
An index is built per query and bounded to 512 files, 2,048 ranges and 64 KiB
per file; narrow with `glob` if the tool reports a partial index. Related
ranges are candidates, not confirmed callers. Verify them with scoped `grep`
or a short `read`, then use LSP definitions, references, or call hierarchy to
follow the actual symbols. `grep` with `column: true` returns 1-based byte
columns; LSP positions use 1-based UTF-16 columns.

To define a new tool, use the [plugin API](../PLUGINS.md) or
`pz --docs=plugins`.
