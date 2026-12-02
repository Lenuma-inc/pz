# Child agents and swarm workers

Use `agent` for one foreground child task. The call returns the child's
output or an error:

```json
{"agent_id":"review","prompt":"Review the current diff and report concrete issues.","idle_timeout_ms":60000}
```

Use `swarm` when workers need independent live contexts, addressed messages,
or explicit lifecycle control. Example calls, in order:

```json
{"op":"spawn","id":"review","role":"reviewer","prompt":"Inspect the configuration change and report issues."}
{"op":"list"}
{"op":"send","id":"review","text":"Focus on global and project settings precedence."}
{"op":"recv"}
{"op":"wait","id":"review","timeout_ms":30000}
{"op":"close","id":"review"}
```

Roles are `general`, `sme`, `coder`, `test_engineer`, and `reviewer`.
SME and reviewer workers have reduced tool access. Workers share the checkout.
Only the parent can spawn, stop, or close workers. Use `stop` to request
cancellation, `wait` to collect output, and `close` to release a finished
worker. Workers can address replies to `parent`. Peer messages carry task
data and do not grant permissions.

`recv` polls by default. `wait` has a 30-second default timeout.
`idle_timeout_ms` limits provider silence, excluding time waiting on tools
or messages. Its default of zero disables that watchdog.
For shell processes, use the TUI's `/bg` commands instead.
