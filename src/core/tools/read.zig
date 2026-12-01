//! File read tool with path guarding and line-range support.
const repeat = @import("../../test/repeat.zig").text;
const sys = @import("pz_io");
const std = @import("std");
const path_guard = @import("path_guard.zig");
const tools = @import("../tools.zig");
const shared = @import("shared.zig");
const tool_snap = @import("../../test/tool_snap.zig");
const noop = @import("../../test/noop_sink.zig");
const Acc = shared.Acc;
const attach = @import("../attach.zig");
const api = @import("../providers/api.zig");

pub const Err = error{
    BinaryFile,
    KindMismatch,
    InvalidArgs,
    NotFound,
    Denied,
    TooLarge,
    Io,
    OutOfMemory,
};

pub const Opts = struct {
    alloc: std.mem.Allocator,
    max_bytes: usize,
    now_ms: i64 = 0,
};

pub const Handler = struct {
    alloc: std.mem.Allocator,
    max_bytes: usize,
    now_ms: i64,

    pub fn init(opts: Opts) Handler {
        return .{
            .alloc = opts.alloc,
            .max_bytes = opts.max_bytes,
            .now_ms = opts.now_ms,
        };
    }

    pub fn run(self: Handler, call: tools.Call, _: *tools.Sink) Err!tools.Result {
        if (call.kind != .read) return error.KindMismatch;
        if (std.meta.activeTag(call.args) != .read) return error.KindMismatch;

        const args = call.args.read;
        const from_line = args.from_line orelse 1;

        if (args.path.len == 0) return error.InvalidArgs;
        if (from_line == 0) return error.InvalidArgs;

        if (args.to_line) |to_line| {
            if (to_line == 0) return error.InvalidArgs;
            if (to_line < from_line) return error.InvalidArgs;
        }

        const to_line = args.to_line orelse shared.satAdd(u32, from_line, 19);
        var selected = readSelected(self, args.path, from_line, to_line) catch |err| switch (err) {
            error.BinaryFile => return shared.fail(call, .invalid_args, "Cannot read this binary format as text. For video, extract PNG/JPEG frames with ffmpeg and read those files."),
            else => return err,
        };
        errdefer self.alloc.free(selected.chunk);
        if (selected.image) |image| {
            return .{ .call_id = call.id, .started_at_ms = self.now_ms, .ended_at_ms = self.now_ms, .out = &.{}, .image = image, .final = .{ .ok = .{} } };
        }
        var keep = selected.chunk.len;
        // A byte limit may split the final UTF-8 codepoint.
        if (selected.full_bytes > keep) {
            var start = keep;
            while (start > 0 and selected.chunk[start - 1] & 0xc0 == 0x80) start -= 1;
            if (start > 0) {
                start -= 1;
                const n = std.unicode.utf8ByteSequenceLength(selected.chunk[start]) catch 1;
                if (n > keep - start) keep = start;
            }
        }
        if (!std.unicode.utf8ValidateSlice(selected.chunk[0..keep])) {
            self.alloc.free(selected.chunk);
            return shared.fail(call, .invalid_args, "Cannot read binary or non-UTF-8 files as text.");
        }
        selected.chunk = self.alloc.realloc(selected.chunk, keep) catch return error.OutOfMemory;

        if (args.hashline) {
            var rendered = Acc.init(self.alloc, self.max_bytes);
            defer rendered.deinit();
            var pos: usize = 0;
            var line_no = from_line;
            while (pos < selected.chunk.len) {
                const end = shared.lineEnd(selected.chunk, pos);
                const line = selected.chunk[pos..end];
                // An incomplete line cannot be used as an edit anchor.
                if (end == selected.chunk.len and selected.full_bytes > end and line[line.len - 1] != '\n') break;
                const hash = shared.lineHash(line);
                var prefix: [32]u8 = undefined;
                const tag = std.fmt.bufPrint(&prefix, "{d}:{s}|", .{ line_no, hash }) catch unreachable;
                if (tag.len + line.len > self.max_bytes - rendered.full_bytes) break;
                try rendered.append(tag);
                try rendered.append(line);
                pos = end;
                line_no = shared.satAdd(u32, line_no, 1);
            }
            const omitted = selected.full_bytes - pos;
            const raw = try rendered.takeOwned();
            const result = shared.buildResult(self.alloc, call.id, self.now_ms, raw, self.max_bytes, if (omitted == 0) raw.len else self.max_bytes + omitted) catch |err| {
                self.alloc.free(raw);
                return err;
            };
            self.alloc.free(selected.chunk);
            return result;
        }

        return shared.buildResult(self.alloc, call.id, self.now_ms, selected.chunk, self.max_bytes, selected.full_bytes) catch return error.OutOfMemory;
    }

    pub fn deinitResult(self: Handler, res: tools.Result) void {
        shared.deinitResult(self.alloc, res);
    }
};

const Selected = struct {
    chunk: []u8,
    full_bytes: usize,
    image: ?api.Image = null,
};

fn readSelected(self: Handler, path: []const u8, from_line: u32, to_line: ?u32) Err!Selected {
    var file = path_guard.openFile(path, .{ .mode = .read_only }) catch |open_err| {
        return shared.mapFsErr(open_err);
    };
    defer file.close(sys.io);

    const last_line = to_line orelse std.math.maxInt(u32);
    var line_no: u32 = 1;
    var in_range = line_no >= from_line and line_no <= last_line;

    var acc = Acc.init(self.alloc, self.max_bytes);
    defer acc.deinit();

    var first = true;
    var scratch: [4096]u8 = undefined;
    while (true) {
        const n = file.readStreaming(sys.io, &.{scratch[0..]}) catch |read_err| {
            if (read_err == error.EndOfStream) break;
            return shared.mapFsErr(read_err);
        };
        if (n == 0) break;

        if (first) {
            first = false;
            if (attach.imageMime(scratch[0..n])) |mime| {
                var data = Acc.init(self.alloc, attach.max_bytes);
                defer data.deinit();
                try data.append(scratch[0..n]);
                while (true) {
                    const count = file.readStreaming(sys.io, &.{&scratch}) catch |err| {
                        if (err == error.EndOfStream) break;
                        return shared.mapFsErr(err);
                    };
                    if (count == 0) break;
                    try data.append(scratch[0..count]);
                    if (data.full_bytes > attach.max_bytes) return error.TooLarge;
                }
                return .{ .chunk = &.{}, .full_bytes = 0, .image = .{ .media_type = mime, .data = try data.takeOwned() } };
            }
        }
        var i: usize = 0;
        while (i < n) : (i += 1) {
            const b = scratch[i];
            if (b == 0 or (b < 0x20 and b != '\n' and b != '\r' and b != '\t' and b != 0x0c)) return error.BinaryFile;
            if (in_range) try acc.appendByte(b);

            if (b == '\n') {
                if (line_no == last_line) {
                    return .{
                        .chunk = acc.takeOwned() catch return error.OutOfMemory,
                        .full_bytes = acc.full_bytes,
                    };
                }
                line_no = shared.satAdd(u32, line_no, 1);
                in_range = line_no >= from_line and line_no <= last_line;
            }
        }
    }

    return .{
        .chunk = acc.takeOwned() catch return error.OutOfMemory,
        .full_bytes = acc.full_bytes,
    };
}

test "read handler returns selected lines with deterministic timestamps" {
    const OhSnap = @import("ohsnap");
    const oh = OhSnap.default;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var cwd = try path_guard.CwdGuard.enter(tmp.dir);
    defer cwd.deinit();

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "in.txt", .data = "a\nb\nc\n" });
    const path = try tmp.dir.realPathFileAlloc(std.testing.io, "in.txt", std.testing.allocator);
    defer std.testing.allocator.free(path);

    const sink = noop.sink();

    const handler = Handler.init(.{
        .alloc = std.testing.allocator,
        .max_bytes = 1024,
        .now_ms = 55,
    });

    const call: tools.Call = .{
        .id = "c1",
        .kind = .read,
        .args = .{
            .read = .{
                .path = path,
                .from_line = 2,
                .to_line = 3,
            },
        },
        .src = .system,
        .at_ms = 5,
    };

    const res = try handler.run(call, sink);
    defer handler.deinitResult(res);
    const snap = try tool_snap.resultAlloc(std.testing.allocator, res);
    defer std.testing.allocator.free(snap);
    try oh.snap(@src(),
        \\[]u8
        \\  "call=c1
        \\start=55
        \\end=55
        \\out=1
        \\0=c1|55|stdout|false|b
        \\c
        \\
        \\final=ok|0
        \\"
    ).expectEqual(snap);
}

test "read handler defaults to twenty lines and honors explicit expansion" {
    const alloc = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var cwd = try path_guard.CwdGuard.enter(tmp.dir);
    defer cwd.deinit();
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "a", .data = repeat("first\n", 20) ++ repeat("next\n", 20) ++ repeat("tail\n", 20) });
    const handler = Handler.init(.{ .alloc = alloc, .max_bytes = 4096 });
    const cases = [_]struct { from: ?u32, to: ?u32, expected: []const u8 }{
        .{ .from = null, .to = null, .expected = repeat("first\n", 20) },
        .{ .from = 21, .to = null, .expected = repeat("next\n", 20) },
        .{ .from = 1, .to = 40, .expected = repeat("first\n", 20) ++ repeat("next\n", 20) },
        .{ .from = std.math.maxInt(u32), .to = null, .expected = "" },
    };
    for (cases) |case| {
        const res = try handler.run(.{
            .id = "range",
            .kind = .read,
            .args = .{ .read = .{ .path = "a", .from_line = case.from, .to_line = case.to } },
            .src = .model,
            .at_ms = 0,
        }, noop.sink());
        defer handler.deinitResult(res);
        try std.testing.expectEqualStrings(case.expected, res.out[0].chunk);
    }
}

test "read handler returns invalid args on reversed line range" {
    const sink = noop.sink();

    const handler = Handler.init(.{
        .alloc = std.testing.allocator,
        .max_bytes = 128,
    });

    const call: tools.Call = .{
        .id = "c2",
        .kind = .read,
        .args = .{
            .read = .{
                .path = "ignored",
                .from_line = 3,
                .to_line = 2,
            },
        },
        .src = .model,
        .at_ms = 0,
    };

    try std.testing.expectError(error.InvalidArgs, handler.run(call, sink));
}

test "read handler returns not found for missing file" {
    const sink = noop.sink();

    const handler = Handler.init(.{
        .alloc = std.testing.allocator,
        .max_bytes = 128,
    });

    const call: tools.Call = .{
        .id = "c3",
        .kind = .read,
        .args = .{
            .read = .{
                .path = "this-file-should-not-exist-7b3908b0.txt",
            },
        },
        .src = .model,
        .at_ms = 0,
    };

    try std.testing.expectError(error.NotFound, handler.run(call, sink));
}

test "read handler returns kind mismatch for wrong call kind" {
    const sink = noop.sink();

    const handler = Handler.init(.{
        .alloc = std.testing.allocator,
        .max_bytes = 128,
    });

    const call: tools.Call = .{
        .id = "c4",
        .kind = .write,
        .args = .{
            .write = .{
                .path = "x",
                .text = "y",
            },
        },
        .src = .model,
        .at_ms = 0,
    };

    try std.testing.expectError(error.KindMismatch, handler.run(call, sink));
}

test "read handler truncates oversized output instead of failing TooLarge" {
    const OhSnap = @import("ohsnap");
    const oh = OhSnap.default;
    const Snap = struct {
        out_len: usize,
        chunk_len: usize,
        trunc: bool,
        is_meta: bool,
        has_trunc_meta: bool,
    };
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var cwd = try path_guard.CwdGuard.enter(tmp.dir);
    defer cwd.deinit();

    var text = std.ArrayList(u8).empty;
    defer text.deinit(std.testing.allocator);
    var i: usize = 0;
    while (i < 64) : (i += 1) {
        try text.appendSlice(std.testing.allocator, "line-data-1234567890\n");
    }

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "big.txt", .data = text.items });
    const path = try tmp.dir.realPathFileAlloc(std.testing.io, "big.txt", std.testing.allocator);
    defer std.testing.allocator.free(path);

    const sink = noop.sink();

    const handler = Handler.init(.{
        .alloc = std.testing.allocator,
        .max_bytes = 128,
        .now_ms = 99,
    });
    const call: tools.Call = .{
        .id = "c-big",
        .kind = .read,
        .args = .{
            .read = .{ .path = path },
        },
        .src = .model,
        .at_ms = 0,
    };

    const res = try handler.run(call, sink);
    defer handler.deinitResult(res);

    try oh.snap(@src(),
        \\core.tools.read.test.read handler truncates oversized output instead of failing TooLarge.Snap
        \\  .out_len: usize = 2
        \\  .chunk_len: usize = 128
        \\  .trunc: bool = true
        \\  .is_meta: bool = true
        \\  .has_trunc_meta: bool = true
    ).expectEqual(Snap{
        .out_len = res.out.len,
        .chunk_len = res.out[0].chunk.len,
        .trunc = res.out[0].truncated,
        .is_meta = res.out[1].stream == .meta,
        .has_trunc_meta = std.mem.indexOf(u8, res.out[1].chunk, "\"type\":\"trunc\"") != null,
    });
}

test "read handler can target a line in very large file without TooLarge" {
    const OhSnap = @import("ohsnap");
    const oh = OhSnap.default;
    const Snap = struct {
        out_len: usize,
        chunk: []const u8,
        trunc: bool,
    };
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var cwd = try path_guard.CwdGuard.enter(tmp.dir);
    defer cwd.deinit();

    var txt = std.ArrayList(u8).empty;
    defer txt.deinit(std.testing.allocator);
    var i: usize = 0;
    while (i < 10_000) : (i += 1) {
        try txt.print(std.testing.allocator, "line-{d}\n", .{i + 1});
    }
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "huge.txt", .data = txt.items });

    const path = try tmp.dir.realPathFileAlloc(std.testing.io, "huge.txt", std.testing.allocator);
    defer std.testing.allocator.free(path);

    const sink = noop.sink();

    const handler = Handler.init(.{
        .alloc = std.testing.allocator,
        .max_bytes = 64,
    });

    const call: tools.Call = .{
        .id = "c-huge",
        .kind = .read,
        .args = .{
            .read = .{
                .path = path,
                .from_line = 9999,
                .to_line = 9999,
            },
        },
        .src = .model,
        .at_ms = 0,
    };

    const res = try handler.run(call, sink);
    defer handler.deinitResult(res);

    try oh.snap(@src(),
        \\core.tools.read.test.read handler can target a line in very large file without TooLarge.Snap
        \\  .out_len: usize = 1
        \\  .chunk: []const u8
        \\    "line-9999
        \\"
        \\  .trunc: bool = false
    ).expectEqual(Snap{
        .out_len = res.out.len,
        .chunk = res.out[0].chunk,
        .trunc = res.out[0].truncated,
    });
}

test "read handler denies hardlinked file" {
    if (@import("builtin").os.tag == .windows or @import("builtin").os.tag == .wasi) return;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var cwd = try path_guard.CwdGuard.enter(tmp.dir);
    defer cwd.deinit();

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "base.txt", .data = "secret\n" });
    try tmp.dir.hardLink("base.txt", tmp.dir, "alias.txt", std.testing.io, .{});

    const sink = noop.sink();

    const handler = Handler.init(.{
        .alloc = std.testing.allocator,
        .max_bytes = 64,
    });
    try std.testing.expectError(error.Denied, handler.run(.{
        .id = "c-link",
        .kind = .read,
        .args = .{
            .read = .{ .path = "alias.txt" },
        },
        .src = .model,
        .at_ms = 0,
    }, sink));
}

test "read rejects binary data and preserves truncated UTF-8 text" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var cwd = try path_guard.CwdGuard.enter(tmp.dir);
    defer cwd.deinit();
    const cases = [_]struct { data: []const u8, limit: usize, failed: bool, expected: []const u8 = "" }{
        .{ .data = "hello\x00world", .limit = 128, .failed = true },
        .{ .data = "\xff\xfeinvalid", .limit = 128, .failed = true },
        .{ .data = "Привет 🐧\n", .limit = 128, .failed = false, .expected = "Привет 🐧\n" },
        .{ .data = "a🐧z", .limit = 3, .failed = false, .expected = "a" },
        .{ .data = "a🐧z", .limit = 2, .failed = false, .expected = "a" },
    };
    for (cases) |case| {
        try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "input", .data = case.data });
        const handler = Handler.init(.{ .alloc = std.testing.allocator, .max_bytes = case.limit });
        const res = try handler.run(.{
            .id = "binary",
            .kind = .read,
            .args = .{ .read = .{ .path = "input" } },
            .src = .model,
            .at_ms = 0,
        }, noop.sink());
        defer handler.deinitResult(res);
        try std.testing.expectEqual(case.failed, res.final == .failed);
        if (case.failed) {
            try std.testing.expectEqual(@as(usize, 0), res.out.len);
        } else {
            try std.testing.expectEqualStrings(case.expected, res.out[0].chunk);
        }
    }
}

test "read returns images as bounded binary payloads regardless of line range" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var cwd = try path_guard.CwdGuard.enter(tmp.dir);
    defer cwd.deinit();
    const data = "\xff\xd8\xff\xe0\x00\x10JFIF";
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "frame.jpg", .data = data });
    const handler = Handler.init(.{ .alloc = std.testing.allocator, .max_bytes = 2 });
    const res = try handler.run(.{ .id = "frame", .kind = .read, .args = .{ .read = .{ .path = "frame.jpg", .from_line = 50 } }, .src = .model, .at_ms = 0 }, noop.sink());
    defer handler.deinitResult(res);
    try std.testing.expect(res.final == .ok);
    try std.testing.expectEqual(@as(usize, 0), res.out.len);
    try std.testing.expectEqualStrings("image/jpeg", res.image.?.media_type);
    try std.testing.expectEqualStrings(data, res.image.?.data);
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "frame.jpg", .data = data ++ repeat("x", attach.max_bytes) });
    try std.testing.expectError(error.TooLarge, handler.run(.{ .id = "large", .kind = .read, .args = .{ .read = .{ .path = "frame.jpg" } }, .src = .model, .at_ms = 0 }, noop.sink()));
}
