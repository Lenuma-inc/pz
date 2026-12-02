# Configuration and providers

Settings normally load in this order, with later layers overriding earlier
ones: built-in defaults, `~/.pz/settings.json`, project
`.pz/settings.json`, environment, and CLI options. `--config PATH`
replaces the project settings file. `--no-config` skips both settings files.
Signed policy can lock settings, environment overrides, CLI overrides, and
context loading. If a policy blocks an operation, inspect the effective policy.

```json
{
  "provider": "openai",
  "model": "gpt-6.1-sol",
  "mode": "tui",
  "theme": "dark",
  "contextWindows": {
    "example-model": 131072
  }
}
```

Use exact model IDs and positive token counts for `contextWindows`.
Each settings file's map replaces the previous map. Global `enabledModels`
accepts an array of model IDs for cycling. Project settings accept a
comma-separated `models` string. `--models` and `PZ_MODELS` also take
a comma-separated list.

| Setting | Environment or flag |
| --- | --- |
| `model` | `PZ_MODEL`, `--model` |
| `provider` | `PZ_PROVIDER`, `--provider` |
| `mode` | `PZ_MODE`, `--mode` |
| `theme` | `PZ_THEME` |
| `session_dir` | `PZ_SESSION_DIR`, `--session-dir` |
| `provider_cmd` | `PZ_PROVIDER_CMD`, `--provider-cmd` |
| `ca_file` / `caFile` | Custom TLS CA file in settings, subject to policy |

## Providers and context

Use TUI `/login` to select an authentication flow and `/model` to select
an available model. For a named endpoint supporting the OpenAI Responses API,
run `/login openai-compatibility` and supply its HTTPS base URL and API key
through the wizard. Select a saved endpoint with `/provider <name>` and
qualify its model as `<name>::<model-id>`. Use `/logout` to remove
stored credentials.

Context files and skills are discovered separately from settings. Use
`AGENTS.md` for project instructions. The skill roots include
`~/.agents/skills/`, `~/.pz/skills/`, and `.pz/skills/`. A skill lives
in a named directory containing `SKILL.md`. The `skill` tool lists or
loads eligible skills. Set `"skills": false` to disable them.

Use `/reload` in the TUI to apply updates to MCP, LSP, plugins, skills,
Exa settings, and context. Startup selections such as the session directory,
provider transport, and mode are applied on the next launch.
See `pz --docs=mcp`, `pz --docs=lsp`, and `pz --docs=plugins` for
integration-specific settings.

## Audit forwarding

In global settings, set `syslog_host` to enable audit forwarding. Optional
`syslog_port`, `syslog_transport`, and `syslog_buf_cap` default to `514`,
`udp`, and `64`. The transport may be `udp`, `tcp`, or `tls`.
Signed policy can supply the CA file and set audit overflow behavior.
