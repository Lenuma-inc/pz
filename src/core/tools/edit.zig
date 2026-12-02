//! File edit tool: exact string replacement with path guarding.
const sys = @import("pz_io");
const std = @import("std");
const path_guard = @import("path_guard.zig");
const tools = @import("../tools.zig");
const shared = @import("shared.zig");
const tool_snap = @import("../../test/tool_snap.zig");
const noop = @import("../../test/noop_sink.zig");

pub const Err = error{
    KindMismatch,
    InvalidArgs,
    StaleAnchor,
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
        if (call.kind != .edit) return error.KindMismatch;
        if (std.meta.activeTag(call.args) != .edit) return error.KindMismatch;

        const args = call.args.edit;
        if (args.path.len == 0) return error.InvalidArgs;
        if ((args.old == null) == (args.anchors == null)) return error.InvalidArgs;
        if (args.old) |old| if (old.len == 0) return error.InvalidArgs;
        if (args.anchors != null and args.all) return error.InvalidArgs;

        // Open once so validation and writing target the same inode.
        var file = path_guard.openFileWithGrant(args.path, .{ .mode = .read_write, .lock = .exclusive, .lock_nonblocking = true }, call.config_approved, call.external_write_approved) catch |err| {
            return shared.mapFsErr(err);
        };
        defer file.close(sys.io);
        const full = try readAllAlloc(file, self.alloc, shared.max_file_bytes);
        defer self.alloc.free(full);

        const range = if (args.anchors) |anchors| try anchoredRange(full, anchors) else null;
        const old = if (range) |r| full[r.start..r.end] else args.old.?;
        if (args.require_full_match and (range != null or !std.mem.eql(u8, full, old))) return error.StaleAnchor;
        const updated = if (range) |r|
            try std.mem.concat(self.alloc, u8, &.{ full[0..r.start], args.new, full[r.end..] })
        else if (args.all)
            try replaceAllAlloc(self.alloc, full, old, args.new)
        else
            try replaceFirstAlloc(self.alloc, full, old, args.new);
        defer self.alloc.free(updated);
        if (updated.len > shared.max_file_bytes) return error.TooLarge;

        const diff = if (range) |r|
            try shared.formatDiffAtAlloc(self.alloc, args.path, r.line, old, args.new)
        else
            try shared.formatDiffAlloc(self.alloc, args.path, full, old, args.new);
        defer self.alloc.free(diff);
        const result = try shared.buildSlicedResult(self.alloc, call.id, self.now_ms, tools.truncate.apply(diff, @min(self.max_bytes, shared.max_diff_bytes)));
        errdefer shared.deinitResult(self.alloc, result);

        try truncateFile(file);
        try seekStart(file);
        file.writeStreamingAll(sys.io, updated) catch |write_err| {
            return shared.mapFsErr(write_err);
        };
        return result;
    }
};

const AnchoredRange = struct { start: usize, end: usize, line: usize };

fn anchoredRange(full: []const u8, anchors: []const u8) Err!AnchoredRange {
    var tokens = std.mem.tokenizeAny(u8, anchors, " \t\r\n");
    var pos: usize = 0;
    var line: usize = 1;
    var range: ?AnchoredRange = null;
    while (tokens.next()) |token| {
        const colon = std.mem.indexOfScalar(u8, token, ':') orelse return error.InvalidArgs;
        const wanted = std.fmt.parseInt(u32, token[0..colon], 10) catch return error.InvalidArgs;
        const hash = token[colon + 1 ..];
        if (wanted == 0 or hash.len != 12) return error.InvalidArgs;
        if (range == null) {
            while (line < wanted and pos < full.len) : (line += 1) pos = shared.lineEnd(full, pos);
            range = .{ .start = pos, .end = pos, .line = wanted };
        }
        if (wanted != line or pos == full.len) return error.StaleAnchor;
        const end = shared.lineEnd(full, pos);
        const actual = shared.lineHash(full[pos..end]);
        if (!std.mem.eql(u8, &actual, hash)) return error.StaleAnchor;
        range.?.end = end;
        pos = end;
        line += 1;
    }
    return range orelse error.InvalidArgs;
}

fn readAllAlloc(file: std.Io.File, alloc: std.mem.Allocator, max_bytes: usize) Err![]u8 {
    var file_buf: [4096]u8 = undefined;
    var reader = file.readerStreaming(sys.io, &file_buf);
    return reader.interface.allocRemaining(alloc, .limited(max_bytes)) catch |read_err| switch (read_err) {
        error.StreamTooLong => error.TooLarge,
        error.OutOfMemory => error.OutOfMemory,
        else => shared.mapFsErr(read_err),
    };
}

fn truncateFile(file: std.Io.File) Err!void {
    switch (std.posix.errno(std.c.ftruncate(file.handle, 0))) {
        .SUCCESS => {},
        else => |err| return shared.mapFsErr(std.posix.unexpectedErrno(err)),
    }
}

fn seekStart(file: std.Io.File) Err!void {
    const rc = std.c.lseek(file.handle, 0, std.c.SEEK.SET);
    switch (std.posix.errno(rc)) {
        .SUCCESS => {},
        else => |err| return shared.mapFsErr(std.posix.unexpectedErrno(err)),
    }
}

fn replaceFirstAlloc(
    alloc: std.mem.Allocator,
    full: []const u8,
    old: []const u8,
    new: []const u8,
) Err![]u8 {
    const idx = std.mem.indexOf(u8, full, old) orelse return error.NotFound;

    const out_len = full.len - old.len + new.len;
    const out = alloc.alloc(u8, out_len) catch {
        return error.OutOfMemory;
    };

    const pre = full[0..idx];
    const post = full[idx + old.len ..];
    std.mem.copyForwards(u8, out[0..pre.len], pre);
    std.mem.copyForwards(u8, out[pre.len .. pre.len + new.len], new);
    std.mem.copyForwards(u8, out[pre.len + new.len ..], post);
    return out;
}

fn replaceAllAlloc(
    alloc: std.mem.Allocator,
    full: []const u8,
    old: []const u8,
    new: []const u8,
) Err![]u8 {
    if (std.mem.count(u8, full, old) == 0) return error.NotFound;
    return std.mem.replaceOwned(u8, alloc, full, old, new) catch {
        return error.OutOfMemory;
    };
}

test "edit handler replaces first match with deterministic timestamps" {
    const OhSnap = @import("ohsnap");
    const oh = OhSnap.default;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var cwd = try path_guard.CwdGuard.enter(tmp.dir);
    defer cwd.deinit();

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "in.txt", .data = "a x a x" });
    const path = try tmp.dir.realPathFileAlloc(std.testing.io, "in.txt", std.testing.allocator);
    defer std.testing.allocator.free(path);

    const sink = noop.sink();

    const handler = Handler.init(.{
        .alloc = std.testing.allocator,
        .max_bytes = 1024,
        .now_ms = 123,
    });
    const call: tools.Call = .{
        .id = "e1",
        .kind = .edit,
        .args = .{
            .edit = .{
                .path = path,
                .old = "x",
                .new = "y",
                .all = false,
            },
        },
        .src = .model,
        .at_ms = 0,
    };

    const res = try handler.run(call, sink);
    defer shared.deinitResult(std.testing.allocator, res);
    const snap = try tool_snap.resultAlloc(std.testing.allocator, res);
    defer std.testing.allocator.free(snap);
    try oh.snap(@src(),
        \\[]u8
        \\  "call=e1
        \\start=123
        \\end=123
        \\out=1
        \\0=e1|123|stdout|false|• Edited in.txt (+1 -1)
        \\@@ -1,1 +1,1 @@
        \\-x
        \\+y
        \\
        \\final=ok|0
        \\"
    ).expectEqual(snap);

    const got = try tmp.dir.readFileAlloc(std.testing.io, "in.txt", std.testing.allocator, .limited(64));
    defer std.testing.allocator.free(got);
    try std.testing.expectEqualStrings("a y a x", got);
}

test "edit handler replaces all matches when all is true" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var cwd = try path_guard.CwdGuard.enter(tmp.dir);
    defer cwd.deinit();

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "in.txt", .data = "ab ab ab" });
    const path = try tmp.dir.realPathFileAlloc(std.testing.io, "in.txt", std.testing.allocator);
    defer std.testing.allocator.free(path);

    const sink = noop.sink();

    const handler = Handler.init(.{
        .alloc = std.testing.allocator,
        .max_bytes = 1024,
    });
    const call: tools.Call = .{
        .id = "e2",
        .kind = .edit,
        .args = .{
            .edit = .{
                .path = path,
                .old = "ab",
                .new = "cd",
                .all = true,
            },
        },
        .src = .model,
        .at_ms = 0,
    };

    const res = try handler.run(call, sink);
    defer shared.deinitResult(std.testing.allocator, res);

    const got = try tmp.dir.readFileAlloc(std.testing.io, "in.txt", std.testing.allocator, .limited(64));
    defer std.testing.allocator.free(got);
    try std.testing.expectEqualStrings("cd cd cd", got);
}

test "edit handler returns not found when old text is absent" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var cwd = try path_guard.CwdGuard.enter(tmp.dir);
    defer cwd.deinit();

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "in.txt", .data = "abc" });
    const path = try tmp.dir.realPathFileAlloc(std.testing.io, "in.txt", std.testing.allocator);
    defer std.testing.allocator.free(path);

    const sink = noop.sink();

    const handler = Handler.init(.{
        .alloc = std.testing.allocator,
        .max_bytes = 128,
    });
    const call: tools.Call = .{
        .id = "e3",
        .kind = .edit,
        .args = .{
            .edit = .{
                .path = path,
                .old = "zzz",
                .new = "x",
            },
        },
        .src = .model,
        .at_ms = 0,
    };

    try std.testing.expectError(error.NotFound, handler.run(call, sink));
}

test "edit handler returns invalid args for empty old pattern" {
    const sink = noop.sink();

    const handler = Handler.init(.{
        .alloc = std.testing.allocator,
        .max_bytes = 128,
    });
    const call: tools.Call = .{
        .id = "e4",
        .kind = .edit,
        .args = .{
            .edit = .{
                .path = "x",
                .old = "",
                .new = "y",
            },
        },
        .src = .model,
        .at_ms = 0,
    };

    try std.testing.expectError(error.InvalidArgs, handler.run(call, sink));
}

test "edit handler returns not found for missing file path" {
    const sink = noop.sink();

    const handler = Handler.init(.{
        .alloc = std.testing.allocator,
        .max_bytes = 128,
    });
    const call: tools.Call = .{
        .id = "e5",
        .kind = .edit,
        .args = .{
            .edit = .{
                .path = "this-file-should-not-exist-c8353af6.txt",
                .old = "a",
                .new = "b",
            },
        },
        .src = .model,
        .at_ms = 0,
    };

    try std.testing.expectError(error.NotFound, handler.run(call, sink));
}

test "edit handler returns kind mismatch for wrong call kind" {
    const sink = noop.sink();

    const handler = Handler.init(.{
        .alloc = std.testing.allocator,
        .max_bytes = 128,
    });
    const call: tools.Call = .{
        .id = "e6",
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

test "edit handler denies hardlinked file" {
    if (@import("builtin").os.tag == .windows or @import("builtin").os.tag == .wasi) return;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var cwd = try path_guard.CwdGuard.enter(tmp.dir);
    defer cwd.deinit();

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "base.txt", .data = "alpha\n" });
    try tmp.dir.hardLink("base.txt", tmp.dir, "alias.txt", std.testing.io, .{});

    const sink = noop.sink();

    const handler = Handler.init(.{
        .alloc = std.testing.allocator,
        .max_bytes = 64,
    });
    try std.testing.expectError(error.Denied, handler.run(.{
        .id = "e-link",
        .kind = .edit,
        .args = .{
            .edit = .{
                .path = "alias.txt",
                .old = "alpha",
                .new = "beta",
            },
        },
        .src = .model,
        .at_ms = 0,
    }, sink));
}
