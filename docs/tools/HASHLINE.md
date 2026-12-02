# Hashline edits

Use hashline when editing specific lines, especially when matching text occurs
more than once. Read the target range with `hashline: true`:

```json
{"path":"notes.txt","from_line":1,"to_line":3,"hashline":true}
```

For a file containing `alpha`, `beta`, and `gamma` on separate
newline-terminated lines, the output starts with:

```text
1:b6a98d9ce9a2|alpha
2:f2c82decdd71|beta
3:ae9a6306a205|gamma
```

Copy the `line:hash` before the separator. Each example below starts from
the original read above. To replace line 2, call `edit`:

```json
{"path":"notes.txt","anchors":"2:f2c82decdd71","new":"BETA\n"}
```

Replace consecutive lines by passing every anchor in order. Include original
lines in `new` when inserting next to them, or use an empty string to delete
the selected line:

```json
{"path":"notes.txt","anchors":"2:f2c82decdd71 3:ae9a6306a205","new":"BETA\nGAMMA\n"}
{"path":"notes.txt","anchors":"1:b6a98d9ce9a2","new":"heading\nalpha\n"}
{"path":"notes.txt","anchors":"2:f2c82decdd71","new":""}
```

Anchors replace whole lines, including existing newline characters. Keep a
trailing newline in the replacement when separating it from the next line.
Use a separate edit for a disjoint range and reread after intervening edits
that change line numbers or contents. On `StaleAnchor`, read the current
range again and copy fresh anchors. Use `old` with `new` for substring edits.
