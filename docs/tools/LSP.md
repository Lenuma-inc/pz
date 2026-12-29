# Language servers

Use `/lsp list` to see server names, availability, and status. pz starts an
installed server on the first explicit LSP query for a matching workspace file.
The model can discover the `lsp` tool using `xdev` with
`{"op":"describe","name":"lsp"}`.

## Settings

Set `lsp` in `~/.pz/settings.json` or project `.pz/settings.json`. Use
`true` for built-in defaults or `false` to disable the integration.
An object adds custom servers and overrides built-in servers by name:

```json
{
  "lsp": {
    "clangd": {
      "command": ["clangd", "--background-index"],
      "extensions": [".c", ".h", ".cc", ".cpp", ".hpp"]
    }
  }
}
```

A custom server requires a command array (executable followed by arguments)
and a list of dot-prefixed extensions. Optional `env` maps names to strings.
Optional `initialization` supplies an object as the server's initialization
options. Use `/reload` between responses to apply edits, then `/lsp list`
to confirm the settings. Install missing servers separately or use
`/lsp download [server]` for supported installers.

## Queries

```json
{"operation":"diagnostics","filePath":"src/main.zig"}
{"operation":"goToDefinition","filePath":"src/main.zig","line":12,"character":8}
{"operation":"symbolReferences","filePath":"src/client.zig","query":"Client/connect"}
```

Use one-based lines and UTF-16 character positions. Operations include hover,
definitions, references, implementations, symbols, highlights, code action
titles, and call hierarchy. Edits report new diagnostics from running servers.
Query `diagnostics` for the full list.

`symbolReferences` finds references from a declaration name rather than a
coordinate. Use a case-sensitive name if it is unique in the declaration
file, or a full slash-separated path from the document symbol tree to
resolve ambiguity. The server must provide the symbol's `selectionRange`;
if it only lists flat symbols, use `findReferences` with explicit coordinates.
