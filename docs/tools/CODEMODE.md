# Codemode

Call `codemode` with a JSON object containing a `code` string. The string
is the body of an async JavaScript function. It can call
`await tools.mcp(args)` and `await tools.mcp_call(args)`; both return parsed
JSON. Use `return`, `text(value)`, or `console.log(value)` to emit a compact
result. The script runtime exposes these MCP calls and no shell, filesystem,
or direct network API.

## Discover servers and tools

```json
{"code":"const result = await tools.mcp({op:'list'}); return result.servers.map(server => server.name);"}
{"code":"const page = await tools.mcp({op:'search',server:'local_docs',query:'search',limit:4}); return {tools:page.tools,nextOffset:page.nextOffset};"}
{"code":"const page = await tools.mcp({op:'search',server:'local_docs',query:'fetch',limit:1}); if (!page.tools.length) return null; return await tools.mcp({op:'describe',name:page.tools[0].name});"}
```

Use a configured server name and copy the returned pz tool name exactly.
Read the schema before supplying arguments. For example, if a discovered
tool expects `query`, call it and keep only the first few content entries:

```json
{"code":"const result = await tools.mcp_call({name:'<name from discovery>',args:{query:'configuration'}}); return (result.content ?? []).slice(0,3);"}
```

## Page through discovery results

```json
{"code":"const names = []; let offset = 0; for (let page = 0; page < 3 && offset !== null; page++) { const result = await tools.mcp({op:'search',server:'local_docs',limit:8,offset}); names.push(...result.tools.map(tool => tool.name)); offset = result.nextOffset; } return {names,nextOffset:offset};"}
```

Use sequential awaits. The script has a limit of 16 MCP operations, a
two-minute deadline, a 16 MiB heap, and an 8 KiB final output budget.
Each MCP call uses normal approvals and policy checks. An MCP tool failure
stops subsequent calls in that script. Use `pz --docs=mcp` to configure
servers or make individual calls.
