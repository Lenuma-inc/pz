# Git and repository tools

Use `bash` for Git operations in a local checkout. These examples inspect the
current worktree, staging area, history, and branches:

```json
{"cmd":"git status --short --branch"}
{"cmd":"git diff -- src/app.zig"}
{"cmd":"git diff --cached --stat"}
{"cmd":"git log -10 --oneline -- src/app.zig"}
{"cmd":"git show HEAD:src/app.zig"}
{"cmd":"git branch --list"}
```

Set `bash.cwd` to select a different checkout when needed.

## Read a remote repository

Use `xdev` with `{"op":"describe","name":"github"}` to get the tool schema.
The following are target arguments. Put one under `args` of an `xdev` call
with `{"op":"call","name":"github"}`:

```json
{"repo":"owner/repo","op":"list","path":"src"}
{"repo":"owner/repo","op":"read","path":"src/main.zig","ref":"main","from_line":1,"to_line":30}
{"repo":"owner/repo","op":"history","path":"src/main.zig","per_page":5}
{"repo":"owner/repo","op":"commit","ref":"abc1234"}
{"repo":"owner/repo","op":"compare","base":"main","ref":"feature"}
{"repo":"owner/repo","op":"comments","number":42,"per_page":10}
{"api":"gitlab","repo":"https://gitlab.com/group/project","op":"issues","state":"open"}
{"api":"forgejo","repo":"https://codeberg.org/owner/repo","op":"tree"}
```

The remote tool reads public repositories without cloning. Use the forge's
explicit API type for non-GitHub hosts. Supported operations vary by backend.
Read ranges and pagination hints keep large changes and histories manageable.
