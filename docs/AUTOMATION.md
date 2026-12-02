# Headless and RPC modes

Use `print` for a single human-readable response and `json` for a JSON Lines
stream of events. Without a prompt argument, `json` reads a plain text prompt
from each nonempty input line:

```sh
pz print "Summarize this checkout"
pz json "Summarize this checkout"
printf '%s\n' 'Summarize this checkout' | pz json
```

Print and JSON mode use ephemeral sessions by default. Supply `--session`
or `--continue` for durable history, or `--no-session` to explicitly
disable persistence. Use `--max-turns` to bound the model/tool loop and
`--no-tools` for a model-only task.

## RPC over stdin and stdout

Run `pz rpc` and write one JSON request object per line. Set `cmd` and
optionally a string `id`. This protocol uses pz command objects. The
`jsonrpc` envelope belongs to the `web` tool's remote RPC feature.

```json
{"id":"1","cmd":"commands"}
{"id":"2","cmd":"session"}
{"id":"3","cmd":"tools","tools":"read,grep,find,ls"}
{"id":"4","cmd":"prompt","text":"Summarize the repository layout"}
{"id":"5","cmd":"quit"}
```

Requests are processed in order. Read stdout continuously. A prompt emits
streamed events such as `provider`, `tool`, and `session`, then a
`rpc_ack` with its request ID on success. Stream events have `type` and
`event` fields and need not carry a request ID. Control replies carry
`type` and the request ID when supplied. Check for `rpc_error` and
handle process exit. Background completion events can appear separately.

Use `commands` or `help` for the runtime's advertised command list.

| Purpose | Commands |
| --- | --- |
| Inference | `prompt`, `model`, `provider`, `tools` |
| Integrations | `mcp`, `lsp`, `plugins` |
| Authentication and maintenance | `login`, `logout`, `upgrade` |
| Session management | `new`, `resume`, `session`, `tree`, `fork`, `compact` |
| Background work and exit | `bg`, `quit`, `exit` |

For switching or branching, pass `sid` with
`resume` or `fork`. For a shell job, use e.g.
`{"cmd":"bg","arg":"list"}`. For interactive slash commands and hotkeys,
see `pz --docs=sessions`.
