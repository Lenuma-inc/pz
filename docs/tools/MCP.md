# Model Context Protocol

Configure servers in `mcpServers` in `~/.pz/settings.json` or project
`.pz/settings.json`. Each server uses either a local stdio command or a
Streamable HTTP URL:

```json
{
  "mcpServers": {
    "local_docs": {
      "command": "/path/to/docs-mcp",
      "args": ["--stdio"],
      "timeout_ms": 30000
    },
    "remote_docs": {
      "url": "https://mcp.example.org/mcp"
    }
  }
}
```

Local entries can supply an `env` object. HTTP entries can supply a `headers`
object. `timeout_ms` defaults to 30000 and accepts 1 through 300000.
Set top-level `"mcp": false` to disable the integration. To remove one
server, remove its entry from the settings file that defines it or override
the entire `mcpServers` object at a higher-precedence configuration layer.
Use `/reload` between responses to apply changes and `/mcp list` to inspect
configured servers. A disconnected server before the first query is normal.

## Discover and call tools

1. Use `mcp` with `{"op":"list"}` to find server names.
2. Use `mcp` with `{"op":"search","server":"local_docs","query":""}` to
   connect on demand and discover tools. A nonempty query filters the results.
3. Use `mcp` with `{"op":"describe","name":"<discovered name>"}` for the schema.
4. Use `mcp_call` with `{"name":"<discovered name>","args":{}}`, supplying
   the arguments required by that schema. Calls use normal tool approval.

`codemode` can perform multiple sequential MCP operations within one script
through the same approval path. See `pz --docs=codemode` for script examples.
