# FFmpeg

The `ffmpeg` tool requires `ffmpeg` and `ffprobe` on PATH. Call
`xdev` with `{"op":"describe","name":"ffmpeg"}` for the schema. Pass
one of the target argument objects below as `args` to
`{"op":"call","name":"ffmpeg"}`.

## Inspect and cut

```json
{"op":"inspect","input":"clip.mp4"}
{"op":"verify","input":"clip.mp4"}
{"op":"thumbnail","input":"clip.mp4","start_seconds":2,"output":"frame.jpg"}
{"op":"trim","input":"clip.mp4","start_seconds":4,"duration_seconds":10,"accurate":true,"output":"cut.mp4"}
```

## Frame and transform

```json
{"op":"fit","input":"clip.mp4","aspect":"portrait","fit_mode":"contain","output":"portrait.mp4"}
{"op":"resize","input":"clip.mp4","width":1280,"height":720,"fit_mode":"crop","output":"720p.mp4"}
{"op":"crop","input":"clip.mp4","width":640,"height":360,"x":20,"y":40,"output":"crop.mp4"}
{"op":"transform","input":"clip.mp4","transform":"clockwise","output":"rotated.mp4"}
{"op":"speed","input":"clip.mp4","speed":1.5,"output":"fast.mp4"}
{"op":"insert","input":"still.jpg","aspect":"landscape","duration_seconds":3,"ken_burns":true,"pan":"right","output":"still.mp4"}
{"op":"join","input":"intro.mp4","input2":"clip.mp4","output":"joined.mp4"}
```

## Export and audio

```json
{"op":"convert","input":"clip.mp4","preset":"webm","output":"clip.webm"}
{"op":"gif","input":"clip.mp4","start_seconds":1,"duration_seconds":3,"output":"preview.gif"}
{"op":"audio","input":"clip.mp4","duration_seconds":8,"audio_format":"wav","output":"audio.wav"}
{"op":"mute","input":"clip.mp4","output":"silent.mp4"}
{"op":"loudness","input":"clip.mp4","output":"normalized.mp4"}
```

Match the output extension to the operation and use a fresh filename.
`trim`, `gif`, `audio`, and `insert` require a duration. Resize and crop
dimensions must be even. Join inputs both need audio. Input files are limited
to 100 MiB and generated outputs to 64 MiB. Rendering inputs are limited to
five minutes. After rendering, inspect metadata and use `verify` to check
decodability when needed.
