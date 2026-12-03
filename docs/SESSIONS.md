# Interactive sessions

Start `pz` for the TUI. Type `/` to browse commands, use `/help` for
command help, and use `/hotkeys` for key bindings.

| Task | Commands |
| --- | --- |
| Start or inspect a conversation | `/new`, `/session`, `/name <name>`, `/tree` |
| Resume or branch | `/resume [id]`, `/fork [id]` |
| Summarize context | `/compact` |
| Copy, export, or publish | `/copy`, `/export [path]`, `/share` |
| Model, provider, and tools | `/model [id]`, `/provider [id]`, `/tools [all\|none\|names]` |
| Authentication | `/login`, `/logout` |
| Usage and configuration | `/cost`, `/usage`, `/settings` |
| Integrations | `/mcp list`, `/lsp list`, `/plugins list`, `/reload` |
| Display and exit | `/clear`, `/quit`, `/exit` |
| Release information | `/changelog`, `/upgrade` |

`/clear` clears the displayed transcript. Use `/new` for a new conversation.
`/fork` starts a separate conversation from saved history. `/export` writes
Markdown locally. `/share` publishes to GitHub Gists and requires `gh`.

From a shell, use `pz resume` for the picker, `pz resume --last` for the
latest session, or `pz resume <id>` for a specific session. Use
`--session <id-or-jsonl-path>` to select one on launch. `pz -c` (`--continue`)
picks the most recently updated session for the current working directory.
By default, each working directory has its own subdirectory under
`~/.pz/sessions/`. Override the store with `--session-dir` or `PZ_SESSION_DIR`.
Older sessions in the shared store can still be opened with an explicit JSONL
path or `--session-dir ~/.pz/sessions`.
Use `--no-session` to disable persistence.

## Shell and background jobs

Enter `!git status --short` to run a shell command and include the result in
conversation context. Use `!!git status --short` to display output locally.
For long-running shell commands, use `/bg run <command>`, `/bg list`,
`/bg show <id>`, and `/bg stop <id>`. The job record includes the log path.
For model-driven child agents, see `pz --docs=workers`.

While a response streams, Alt+Enter queues a follow-up. Alt+Up brings queued
messages back to the editor. Shift+Tab cycles thinking and Ctrl+L opens the
model picker. Ctrl+V pastes an image and Ctrl+G opens the external editor.
