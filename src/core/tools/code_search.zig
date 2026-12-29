//! Local code retrieval using lexical and repository co-occurrence vectors.
const std = @import("std");
const sys = @import("pz_io");
const tools = @import("../tools.zig");
const guard = @import("path_guard.zig");
const shared = @import("shared.zig");

pub const schema =
    \\{"type":"object","properties":{"query":{"type":"string","minLength":1,"maxLength":512},"glob":{"type":"string","description":"Optional fd glob to scope the search, e.g. *.zig"},"limit":{"type":"integer","minimum":1,"maximum":20}},"required":["query"],"additionalProperties":false}
;
const dims = 2048;
const max_files = 512;
const max_chunks = 2048;
const chunk_lines = 24;
const Terms = std.StaticBitSet(dims);
const Vector = [dims]f32;
const Chunk = struct {
    path: []const u8,
    first: usize,
    last: usize,
    terms: Terms,
    lexical: f32 = 0,
    score: f32 = 0,
};

pub fn run(alloc: std.mem.Allocator, call: tools.Call, max_output: usize) !tools.Result {
    const parsed = try std.json.parseFromSlice(struct {
        query: []const u8,
        glob: []const u8 = "*",
        limit: usize = 6,
    }, alloc, call.args.mcp.arguments, .{});
    defer parsed.deinit();
    const args = parsed.value;
    if (args.query.len > 512 or args.glob.len == 0 or args.glob.len > 512 or
        std.mem.indexOfScalar(u8, args.glob, 0) != null or args.limit == 0 or args.limit > 20) return error.InvalidToolArgs;
    const query = termsFor(args.query);
    if (query.count() == 0) return error.InvalidToolArgs;
    try checkCanceled(call);
    var root = try guard.openDir(".", .{});
    defer root.close(sys.io);
    const paths = try std.process.run(alloc, sys.io, .{
        .argv = &.{ "fd", "--type", "f", "--print0", "--strip-cwd-prefix", "--max-results", std.fmt.comptimePrint("{d}", .{max_files + 1}), if (std.mem.indexOfScalar(u8, args.glob, '/') != null) "--full-path" else "--case-sensitive", "--glob", "--", args.glob },
        .expand_arg0 = .expand,
        .cwd = .{ .dir = root },
        .stdout_limit = .limited(8 * 1024 * 1024),
        .stderr_limit = .limited(4096),
    });
    defer alloc.free(paths.stdout);
    defer alloc.free(paths.stderr);
    switch (paths.term) {
        .exited => |code| if (code != 0) return error.CodeSearchFileEnumerationFailed,
        else => return error.CodeSearchFileEnumerationFailed,
    }

    var chunks: std.ArrayList(Chunk) = .empty;
    defer chunks.deinit(alloc);
    var files: usize = 0;
    var partial = false;
    var filenames = std.mem.splitScalar(u8, paths.stdout, 0);
    while (filenames.next()) |path| {
        if (path.len == 0) continue;
        if (files == max_files or chunks.items.len == max_chunks) {
            partial = true;
            break;
        }
        try checkCanceled(call);
        files += 1;
        var file = guard.openFile(path, .{ .mode = .read_only }) catch |err| switch (err) {
            error.AccessDenied, error.FileNotFound, error.SymLinkLoop, error.NotDir => continue,
            else => return err,
        };
        defer file.close(sys.io);
        var buffer: [4096]u8 = undefined;
        var reader = file.readerStreaming(sys.io, &buffer);
        const text = reader.interface.allocRemaining(alloc, .limited(64 * 1024)) catch |err| switch (err) {
            error.StreamTooLong => {
                partial = true;
                continue;
            },
            else => return err,
        };
        defer alloc.free(text);
        if (std.mem.indexOfScalar(u8, text, 0) != null or !std.unicode.utf8ValidateSlice(text)) continue;
        var pos: usize = 0;
        var line: usize = 1;
        while (pos < text.len and chunks.items.len < max_chunks) {
            const start = pos;
            const first = line;
            while (line - first < chunk_lines and pos < text.len) : (line += 1) pos = shared.lineEnd(text, pos);
            const terms = termsFor(text[start..pos]);
            if (terms.count() != 0) try chunks.append(alloc, .{ .path = path, .first = first, .last = line - 1, .terms = terms });
        }
        if (pos < text.len) partial = true;
    }
    try checkCanceled(call);
    rank(chunks.items, query);
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    if (partial) try out.writer.writeAll("Partial index (file, size, or chunk limit); narrow glob if needed.\n");
    var shown: usize = 0;
    for (chunks.items) |chunk| {
        if (shown == args.limit or chunk.score <= 0) break;
        try out.writer.print("{s}:{d}-{d}\n", .{ chunk.path, chunk.first, chunk.last });
        shown += 1;
    }
    if (shown == 0) try out.writer.writeAll("No related code found. Try a domain term or scoped grep.\n");
    return shared.buildSlicedResult(alloc, call.id, call.at_ms, tools.truncate.apply(out.written(), max_output));
}

fn checkCanceled(call: tools.Call) !void {
    if (call.cancel) |cancel| if (cancel.isCanceled()) return error.Canceled;
}

fn termsFor(text: []const u8) Terms {
    var terms: Terms = .empty;
    var start: usize = 0;
    for (text, 0..) |c, i| {
        if (!std.ascii.isAlphanumeric(c)) {
            addTerm(&terms, text[start..i]);
            start = i + 1;
        } else if (i > start and std.ascii.isUpper(c) and (std.ascii.isLower(text[i - 1]) or
            (i + 1 < text.len and std.ascii.isLower(text[i + 1]))))
        {
            addTerm(&terms, text[start..i]);
            start = i;
        }
    }
    addTerm(&terms, text[start..]);
    return terms;
}

fn addTerm(terms: *Terms, term: []const u8) void {
    if (term.len < 2 or term.len > 64 or std.ascii.isDigit(term[0])) return;
    var lower: [64]u8 = undefined;
    for (term, 0..) |c, i| lower[i] = std.ascii.toLower(c);
    const word = lower[0..term.len];
    for ([_][]const u8{ "the", "and", "for", "are", "where", "how", "does", "with", "from", "return", "const", "pub", "var", "self", "null", "true", "false" }) |stop| {
        if (std.mem.eql(u8, word, stop)) return;
    }
    terms.set(@intCast(std.hash.Wyhash.hash(0, word) % dims));
}

fn rank(chunks: []Chunk, query: Terms) void {
    var df: [dims]usize = @splat(0);
    for (chunks) |chunk| {
        var it = chunk.terms.iterator(.{});
        while (it.next()) |idx| df[idx] += 1;
    }
    var idf: Vector = undefined;
    for (&idf, df) |*weight, count| weight.* = @log(@as(f32, @floatFromInt(chunks.len + 1)) / @as(f32, @floatFromInt(count + 1))) + 1;
    var q: Vector = @splat(0);
    var terms = query.iterator(.{});
    while (terms.next()) |idx| q[idx] = idf[idx];
    for (chunks) |*chunk| chunk.lexical = similarity(chunk.terms, &idf, &q);
    std.mem.sort(Chunk, chunks, {}, lexicalFirst);

    // Project the query through its nearest chunks back into term space.
    // This boosts related identifiers even when the query never names them.
    var expanded: Vector = @splat(0);
    for (chunks[0..@min(chunks.len, 4)]) |chunk| {
        if (chunk.lexical <= 0) break;
        var related = chunk.terms.iterator(.{});
        const scale = chunk.lexical / @sqrt(@as(f32, @floatFromInt(chunk.terms.count())));
        while (related.next()) |idx| if (!query.isSet(idx)) {
            expanded[idx] += idf[idx] * scale;
        };
    }
    var norm: f32 = 0;
    for (expanded) |weight| norm += weight * weight;
    const expansion_weight: f32 = if (norm > 0) 0.35 / @sqrt(norm) else 0;
    for (chunks) |*chunk| chunk.score = chunk.lexical + expansion_weight * similarity(chunk.terms, &idf, &expanded);
    std.mem.sort(Chunk, chunks, {}, scoreFirst);
}

fn similarity(terms: Terms, idf: *const Vector, query: *const Vector) f32 {
    var dot: f32 = 0;
    var norm: f32 = 0;
    var it = terms.iterator(.{});
    while (it.next()) |idx| {
        dot += idf[idx] * query[idx];
        norm += idf[idx] * idf[idx];
    }
    return if (norm > 0) dot / @sqrt(norm) else 0;
}

fn lexicalFirst(_: void, a: Chunk, b: Chunk) bool {
    return if (a.lexical == b.lexical) locationFirst(a, b) else a.lexical > b.lexical;
}

fn scoreFirst(_: void, a: Chunk, b: Chunk) bool {
    return if (a.score == b.score) locationFirst(a, b) else a.score > b.score;
}

fn locationFirst(a: Chunk, b: Chunk) bool {
    return switch (std.mem.order(u8, a.path, b.path)) {
        .lt => true,
        .gt => false,
        .eq => a.first < b.first,
    };
}

test "code search ranks camel-case matches and related chunks before unrelated code" {
    var chunks = [_]Chunk{
        .{ .path = "ui.zig", .first = 1, .last = 12, .terms = termsFor("drawMenu paintBackground") },
        .{ .path = "store.zig", .first = 1, .last = 12, .terms = termsFor("sessionToken database transaction") },
        .{ .path = "auth.zig", .first = 1, .last = 12, .terms = termsFor("verifyCredentials session_token") },
    };
    rank(&chunks, termsFor("verify credentials"));
    try std.testing.expectEqualStrings("auth.zig", chunks[0].path);
    try std.testing.expectEqualStrings("store.zig", chunks[1].path);
    try std.testing.expectEqual(@as(f32, 0), chunks[1].lexical);
    try std.testing.expect(chunks[1].score > chunks[2].score);
    rank(&chunks, termsFor("ornithology"));
    try std.testing.expectEqual(@as(f32, 0), chunks[0].score);
}
