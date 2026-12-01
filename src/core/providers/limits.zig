//! Subscription quotas reported by the selected provider, never inferred from tokens.
const std = @import("std");

pub const CodexQuota = struct {
    pub const Window = struct {
        usedPercent: f64,
        windowDurationMins: ?u32 = null,
        resetsAt: ?i64 = null,
    };
    primary: ?@This().Window = null,
    secondary: ?@This().Window = null,
};

pub fn formatCodexLeft(value: CodexQuota, buf: []u8) ![]const u8 {
    var writer: std.Io.Writer = .fixed(buf);
    try writer.writeAll("Codex left");
    for ([_]?CodexQuota.Window{ value.primary, value.secondary }, [_][]const u8{ "primary", "secondary" }) |maybe, label| {
        const window = maybe orelse continue;
        try writer.writeByte(' ');
        if (window.windowDurationMins) |minutes| {
            if (minutes >= 1440 and minutes % 1440 == 0)
                try writer.print("{d}d", .{minutes / 1440})
            else if (minutes >= 60 and minutes % 60 == 0)
                try writer.print("{d}h", .{minutes / 60})
            else
                try writer.print("{d}m", .{minutes});
        } else try writer.writeAll(label);
        try writer.print(":{d:.0}%", .{100 - window.usedPercent});
    }
    return writer.buffered();
}

pub const Window = struct {
    used: f64,
    minutes: ?u32 = null,
};

pub const FreeRequests = struct {
    used: u64,
    limit: u64,
    remaining: u64,
};

pub const KeyCreditLimit = struct {
    limit: f64,
    remaining: f64,
};

pub const Limits = struct {
    unavailable: ?[]const u8 = null,
    token_billing: bool = false,
    available_tokens: ?u64 = null,
    token_balance: ?FreeRequests = null,
    free_tokens: ?FreeRequests = null,
    key_credit_limit: ?KeyCreditLimit = null,
    free_requests: ?FreeRequests = null,
    windows: [2]?Window = .{ null, null },
};

pub const CodexWindow = struct {
    used_percent: f64,
    window_minutes: ?u32 = null,
};

pub const CodexLimits = struct {
    primary: ?CodexWindow = null,
    secondary: ?CodexWindow = null,
};

pub fn fromCodex(value: CodexLimits) !?Limits {
    var out: Limits = .{};
    for ([_]?CodexWindow{ value.primary, value.secondary }, 0..) |entry, i| {
        const window = entry orelse continue;
        if (!std.math.isFinite(window.used_percent) or window.used_percent < 0 or window.used_percent > 100 or window.window_minutes == 0) return error.InvalidQuota;
        out.windows[i] = .{ .used = window.used_percent, .minutes = window.window_minutes };
    }
    return if (out.windows[0] == null and out.windows[1] == null) null else out;
}

fn header(bytes: []const u8, name: []const u8) ?[]const u8 {
    var it = std.http.HeaderIterator.init(bytes);
    while (it.next()) |h| {
        if (std.ascii.eqlIgnoreCase(h.name, name)) return h.value;
    }
    return null;
}

fn percent(raw: []const u8, scale: f64) !f64 {
    const n = std.fmt.parseFloat(f64, raw) catch return error.InvalidQuota;
    if (!std.math.isFinite(n) or n < 0 or n > 100 / scale) return error.InvalidQuota;
    return n * scale;
}

pub fn parse(comptime provider: anytype, bytes: []const u8) !?Limits {
    if (comptime provider == .openrouter) return null;
    var out: Limits = .{};
    const fields = switch (provider) {
        .openrouter => unreachable,
        .openai => .{
            .{ "x-codex-primary-used-percent", "x-codex-primary-window-minutes" },
            .{ "x-codex-secondary-used-percent", "x-codex-secondary-window-minutes" },
        },
    };
    inline for (fields, 0..) |pair, i| {
        if (header(bytes, pair[0])) |raw| {
            const minutes: ?u32 = if (header(bytes, pair[1])) |v|
                std.fmt.parseUnsigned(u32, v, 10) catch return error.InvalidQuota
            else
                null;
            if (minutes == 0) return error.InvalidQuota;
            out.windows[i] = .{
                .used = try percent(raw, 1),
                .minutes = minutes,
            };
        }
    }
    return if (out.windows[0] == null and out.windows[1] == null) null else out;
}

/// Select the OpenRouter quota relevant to the active model, without inferring spending.
pub fn formatForModel(limits: ?Limits, model: []const u8, buf: []u8) ![]const u8 {
    const value = limits orelse return format(null, buf);
    if (value.token_billing or value.unavailable != null or std.mem.indexOfScalar(u8, model, '/') == null) return format(limits, buf);
    if (std.mem.eql(u8, model, "openrouter/free") or std.mem.endsWith(u8, model, ":free")) {
        if (value.free_requests == null) return "limits: free quota not reported";
        return format(.{ .free_requests = value.free_requests }, buf);
    }
    const credit = value.key_credit_limit orelse return "key: no spending limit";
    var w = std.Io.Writer.fixed(buf);
    try w.print("key: ${d:.2}/${d:.2} left", .{ credit.remaining, credit.limit });
    return w.buffered();
}

pub fn format(limits: ?Limits, buf: []u8) ![]const u8 {
    const value = limits orelse return "limits: n/a";
    var w = std.Io.Writer.fixed(buf);
    if (value.unavailable) |reason| {
        try w.print("limits: {s}", .{reason});
        return w.buffered();
    }
    if (value.available_tokens) |remaining| {
        try w.print("key: {d} tokens left", .{remaining});
        return w.buffered();
    }
    if (value.token_balance) |balance| {
        try w.print("key: {d} used, {d} tokens left", .{ balance.used, balance.remaining });
        if (value.free_tokens) |free| try w.print(" | free: {d} tokens left", .{free.remaining});
        if (value.free_requests) |free| try w.print(" | {d}/{d} requests left (UTC day)", .{ free.remaining, free.limit });
        return w.buffered();
    }
    if (value.free_requests) |daily| {
        try w.print("free: {d}/{d} requests left (UTC day)", .{ daily.remaining, daily.limit });
        return w.buffered();
    }
    if (value.token_billing) return "balance: not reported";
    try w.writeAll("used");
    for (value.windows) |entry| {
        const window = entry orelse continue;
        if (window.minutes) |m| {
            switch (m) {
                300 => try w.writeAll(" 5h"),
                10080 => try w.writeAll(" week"),
                43200 => try w.writeAll(" month"),
                else => try w.print(" {d}m", .{m}),
            }
        } else try w.writeAll(" quota");
        try w.print(":{d:.0}%", .{window.used});
    }
    return w.buffered();
}

test "quota headers preserve actual windows and zero usage" {
    const auth = @import("auth.zig");
    const l = try parse(auth.Provider.openai, "HTTP/1.1 200 OK\r\nX-Codex-Primary-Used-Percent: 0\r\nx-codex-primary-window-minutes: 10080\r\n" ++
        "x-codex-secondary-used-percent: 91.5\r\nx-codex-secondary-window-minutes: 300\r\n\r\n");
    var buf: [128]u8 = undefined;
    try @import("../../test/helpers.zig").expectSnapText(@src(), "used week:0% 5h:92%", try format(l, &buf));
}

test "quota percent property accepts exactly the finite valid range" {
    const zc = @import("zcheck");
    try zc.check(struct {
        fn prop(args: struct { n: i16 }) bool {
            var buf: [32]u8 = undefined;
            const raw = std.fmt.bufPrint(&buf, "{d}", .{args.n}) catch return false;
            const result = percent(raw, 1);
            if (result) |n| return args.n >= 0 and args.n <= 100 and n == @as(f64, @floatFromInt(args.n)) else |err| return err == error.InvalidQuota and (args.n < 0 or args.n > 100);
        }
    }.prop, .{ .iterations = 500 });
}

test "token billing formats paid balance and selected free quotas without currency" {
    var buf: [256]u8 = undefined;
    const limits: Limits = .{
        .token_billing = true,
        .token_balance = .{ .used = 8771, .remaining = 2991229, .limit = 3000000 },
        .free_tokens = .{ .used = 9940, .remaining = 3490060, .limit = 3500000 },
        .free_requests = .{ .used = 3, .remaining = 57, .limit = 60 },
    };
    try std.testing.expectEqualStrings("key: 8771 used, 2991229 tokens left | free: 3490060 tokens left | 57/60 requests left (UTC day)", try formatForModel(limits, "Tokenator::vendor/free-model", &buf));
    try std.testing.expectEqualStrings("key: 0 tokens left", try formatForModel(.{ .token_billing = true, .available_tokens = 0 }, "Dahl::vendor/model", &buf));
    try std.testing.expectEqualStrings("limits: unavailable", try formatForModel(.{ .token_billing = true, .unavailable = "unavailable" }, "Dahl::vendor/model", &buf));
}
