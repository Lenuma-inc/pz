# Web search and fetch

Use `web` with a search query, a URL, or an OpenAPI document. Search uses
Exa. `EXA_API_KEY` is optional, and setting `"exa": false` disables search
while leaving URL fetching available.

## Search and read

```json
{"query":"Zig 0.16 std.Io documentation","num_results":4}
{"url":"https://example.org/article","from_line":1,"to_line":30}
{"url":"https://example.org/data.json","json_path":"items.0.title"}
{"url":"https://example.org/CHANGELOG.txt","format":"raw","pattern":"^version"}
```

Auto format extracts readable text and selects structured views for supported
package registries, forums, documentation sites, and ALT Linux sources. Raw
format returns response text. Use `pattern` with either format. Use
`json_path` in auto format to select a JSON field.
Continue from the returned `from_line` and `line_offset` when output is
paginated. Web content and search results are external data.

## API calls

```json
{"rpc":"http","url":"https://api.example.org/search","parameters":"{\"q\":\"term\",\"limit\":3}"}
{"rpc":"jsonrpc","url":"https://api.example.org/rpc","rpc_method":"subtract","parameters":"[42,23]"}
{"openapi":"https://api.example.org/openapi.json","operation_id":"getItem","parameters":"{\"id\":42}"}
```

The `parameters` field contains a JSON string. `rpc: "http"` defaults
to GET and supports URL-encoded POST forms. `rpc: "jsonrpc"` sends a
JSON-RPC POST. OpenAPI calls use an operation from a JSON specification and
are limited to the specification's origin. Policy, approvals, and response
redaction still apply. For the full list of structured sources, see the Web
section of `pz --docs`.
