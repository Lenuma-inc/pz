//! Shared HTTP client: auth, retry, SSE streaming, utilities.
//!
//! Providers implement a comptime interface and get connection management,
//! retry with backoff, OAuth refresh, SSE line reading, and error handling
//! for free. Only provider-specific header/body/parsing logic lives outside.
const sys = @import("pz_io");
const std = @import("std");
const providers = @import("api.zig");
const auth_mod = @import("auth.zig");
const audit = @import("../audit.zig");

const core_time = @import("../time.zig");
const utf8 = @import("../utf8.zig");
const el_mod = @import("../event_loop.zig");
pub const EventLoop = el_mod.EventLoop;
const ElEvent = el_mod.Event;

const max_retries = 3;
const base_delay_ms: u64 = 2000;
const max_delay_ms: u64 = 60000;

// Abort blocking connection/header I/O too, before a Stream is registered in
// AbortSlot. Always join the task before releasing its request or arguments.
fn runCancelable(cancel: ?*providers.CancelPoll, comptime function: anytype, args: anytype) !void {
    const flag = cancel orelse return @call(.auto, function, args);
    if (flag.isCanceled()) return error.Canceled;
    const Task = struct {
        done: std.atomic.Value(bool) = .init(false),

        fn run(self: *@This(), task_args: @TypeOf(args)) anyerror!void {
            defer self.done.store(true, .release);
            return @call(.auto, function, task_args);
        }
    };
    var task = Task{};
    var future = try sys.io.concurrent(Task.run, .{ &task, args });
    while (!task.done.load(.acquire)) {
        if (flag.isCanceled()) return future.cancel(sys.io);
        std.Io.sleep(sys.io, .fromMilliseconds(10), .awake) catch |err| {
            _ = future.cancel(sys.io) catch {};
            return err;
        };
    }
    return future.await(sys.io);
}

test "canceling provider start interrupts blocking I/O and joins cleanup" {
    const State = struct {
        cancel_poll: providers.CancelPoll = .{ .vt = &providers.CancelPoll.Bind(@This(), isCanceled).vt },
        started: std.atomic.Value(bool) = .init(false),
        cleaned: std.atomic.Value(bool) = .init(false),

        fn isCanceled(self: *@This()) bool {
            return self.started.load(.acquire);
        }

        fn block(self: *@This()) !void {
            defer self.cleaned.store(true, .release);
            self.started.store(true, .release);
            try std.Io.sleep(sys.io, .fromSeconds(60), .awake);
        }
    };
    var state = State{};
    try testing.expectError(error.Canceled, runCancelable(&state.cancel_poll, State.block, .{&state}));
    try testing.expect(state.cleaned.load(.acquire));
}

test "cancelable provider start preserves success and errors" {
    const State = struct {
        cancel_poll: providers.CancelPoll = .{ .vt = &providers.CancelPoll.Bind(@This(), isCanceled).vt },
        canceled: bool = false,
        called: bool = false,

        fn isCanceled(self: *@This()) bool {
            return self.canceled;
        }

        fn run(self: *@This(), fail: bool) !void {
            self.called = true;
            if (fail) return error.TestFailure;
        }
    };
    var state = State{};
    try runCancelable(&state.cancel_poll, State.run, .{ &state, false });
    try testing.expect(state.called);
    try testing.expectError(error.TestFailure, runCancelable(&state.cancel_poll, State.run, .{ &state, true }));
    state.canceled = true;
    state.called = false;
    try testing.expectError(error.Canceled, runCancelable(&state.cancel_poll, State.run, .{ &state, false }));
    try testing.expect(!state.called);
    try runCancelable(null, State.run, .{ &state, false });
    try testing.expect(state.called);
}

// ── Utility functions ──────────────────────────────────────────────────

pub fn objGet(map: std.json.ObjectMap, key: []const u8) ?std.json.ObjectMap {
    const val = map.get(key) orelse return null;
    return switch (val) {
        .object => |obj| obj,
        else => null,
    };
}

pub fn strGet(map: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const val = map.get(key) orelse return null;
    return switch (val) {
        .string => |s| s,
        else => null,
    };
}

pub fn jsonU64(val: ?std.json.Value) u64 {
    const v = val orelse return 0;
    return switch (v) {
        .integer => |i| if (i >= 0) @intCast(i) else 0,
        .float => |f| if (f >= 0) @intFromFloat(f) else 0,
        else => 0,
    };
}

pub fn sanitizeUtf8(alloc: std.mem.Allocator, raw: []const u8) ![]const u8 {
    return utf8.sanitizeMaybeAlloc(alloc, raw);
}

pub fn writeJsonLossy(alloc: std.mem.Allocator, js: *std.json.Stringify, raw: []const u8) !void {
    try js.write(try utf8.sanitizeMaybeAlloc(alloc, raw));
}

// ── Auth management ────────────────────────────────────────────────────

/// Refresh OAuth token for a provider. Tries refresh endpoint first, then
/// falls back to reloading from disk (another process may have refreshed).
pub fn refreshAuth(
    alloc: std.mem.Allocator,
    auth: *auth_mod.Result,
    tag: auth_mod.Provider,
    ca_file: ?[]const u8,
    ar: std.mem.Allocator,
) !void {
    const old = auth.auth.oauth;

    if (auth_mod.refreshOAuthForProviderWithHooks(ar, tag, old, .{ .ca_file = ca_file })) |new_oauth| {
        errdefer {
            ar.free(new_oauth.access);
            ar.free(new_oauth.refresh);
            if (new_oauth.client_id.len > 0) ar.free(@constCast(new_oauth.client_id));
            if (new_oauth.id_token.len > 0) ar.free(@constCast(new_oauth.id_token));
            if (new_oauth.subject.len > 0) ar.free(@constCast(new_oauth.subject));
            if (new_oauth.scopes.len > 0) ar.free(@constCast(new_oauth.scopes));
        }
        const auth_ar = auth.arena.allocator();
        const new_access = try auth_ar.dupe(u8, new_oauth.access);
        const new_refresh = try auth_ar.dupe(u8, new_oauth.refresh);
        const client_id = if (new_oauth.client_id.len > 0) try auth_ar.dupe(u8, new_oauth.client_id) else "";
        const id_token = if (new_oauth.id_token.len > 0) try auth_ar.dupe(u8, new_oauth.id_token) else "";
        const subject = if (new_oauth.subject.len > 0) try auth_ar.dupe(u8, new_oauth.subject) else "";
        const scopes = if (new_oauth.scopes.len > 0) try auth_ar.dupe(u8, new_oauth.scopes) else "";
        ar.free(new_oauth.access);
        ar.free(new_oauth.refresh);
        if (new_oauth.client_id.len > 0) ar.free(@constCast(new_oauth.client_id));
        if (new_oauth.id_token.len > 0) ar.free(@constCast(new_oauth.id_token));
        if (new_oauth.subject.len > 0) ar.free(@constCast(new_oauth.subject));
        if (new_oauth.scopes.len > 0) ar.free(@constCast(new_oauth.scopes));
        auth.auth = .{ .oauth = .{
            .access = new_access,
            .refresh = new_refresh,
            .expires = new_oauth.expires,
            .client_id = client_id,
            .id_token = id_token,
            .subject = subject,
            .scopes = scopes,
        } };
        return;
    } else |_| {}

    // Refresh failed — reload from disk (another instance may have refreshed)
    var reloaded = auth_mod.loadForProvider(alloc, tag) catch return error.RefreshFailed;
    switch (reloaded.auth) {
        .oauth => |oauth| {
            const now = core_time.milliTimestamp();
            if (now < oauth.expires) {
                auth.deinit();
                auth.* = reloaded;
                return;
            }
        },
        else => {}, // .api_key: no expiry to check, reload cannot help
    }
    reloaded.deinit();
    return error.RefreshFailed;
}

/// Proactive pre-request refresh: if token looks expired, try refreshing.
/// When refresh fails AND the token is expired, propagates the error
/// (sending an expired token is pointless). When the token might still
/// be valid, logs and continues.
pub fn tryProactiveRefresh(
    alloc: std.mem.Allocator,
    auth: *auth_mod.Result,
    tag: auth_mod.Provider,
    ca_file: ?[]const u8,
    ar: std.mem.Allocator,
) !void {
    if (auth.auth != .oauth) return;
    const now = core_time.milliTimestamp();
    if (now < auth.auth.oauth.expires) return;
    refreshAuth(alloc, auth, tag, ca_file, ar) catch |err| {
        // Token is expired and refresh failed — no point sending it
        if (now >= auth.auth.oauth.expires) return err;
        // Proactive refresh failed but token not yet expired — continue with current token.
    };
}

// ── Retry loop ─────────────────────────────────────────────────────────

/// Interruptible sleeper backed by EventLoop.
/// Registers a cancel pipe fd and uses EventLoop.wait with timeout
/// for both backoff delays and cancel responsiveness.
pub const RealSleeper = struct {
    cancel_fd: std.posix.fd_t = -1,
    el: ?*EventLoop = null,

    /// Wait using EventLoop with timeout. The cancel fd (if set) is
    /// already registered with the event loop, so a cancel signal
    /// will interrupt the wait immediately.
    /// Falls back to poll on cancel_fd when no event loop is available.
    pub fn sleep(self: *RealSleeper, ms: u64) void {
        const timeout: i32 = if (ms > std.math.maxInt(i32))
            std.math.maxInt(i32)
        else
            @intCast(ms);

        if (self.el) |el| {
            var buf: [el_mod.max_events]ElEvent = undefined;
            _ = el.wait(timeout, &buf) catch return;
            return;
        }

        // Always poll on cancel_fd — never use Thread.sleep.
        // If cancel_fd is not set, use a self-pipe to get a
        // pollable fd that simply times out.
        var fds = [1]std.posix.pollfd{.{
            .fd = if (self.cancel_fd >= 0) self.cancel_fd else selfPipeFd(),
            .events = std.posix.POLL.IN,
            .revents = 0,
        }};
        _ = std.posix.poll(&fds, timeout) catch return;
    }

    /// Return the read end of a process-wide self-pipe used as a
    /// pollable fd when no cancel_fd or event loop is available.
    /// The write end is never written to, so poll simply times out.
    fn selfPipeFd() std.posix.fd_t {
        const S = struct {
            var fd: std.posix.fd_t = -1;
            var mu: std.Io.Mutex = .init;
        };
        const io = sys.io;
        // Fast path: already initialized.
        if (@atomicLoad(std.posix.fd_t, &S.fd, .acquire) >= 0) return S.fd;
        S.mu.lock(io) catch return -1;
        defer S.mu.unlock(io);
        // Double-check after acquiring lock.
        if (S.fd >= 0) return S.fd;
        const fds = el_mod.makePipe() catch return -1;
        @atomicStore(std.posix.fd_t, &S.fd, fds[0], .release);
        // Write end intentionally leaked — never written.
        return fds[0];
    }
};

/// Execute the retry loop: connect, send, receive head, handle 401/429/5xx.
///
/// On 401 with OAuth, refreshes the token and calls `rebuildHdrs` to get
/// new provider-specific headers before retrying. On 401 without OAuth,
/// propagates immediately (no retry).
pub fn retryLoop(
    stream: anytype,
    http: *std.http.Client,
    uri: std.Uri,
    body: []const u8,
    hdrs: *std.ArrayListUnmanaged(std.http.Header),
    auth: *auth_mod.Result,
    alloc: std.mem.Allocator,
    tag: auth_mod.Provider,
    ca_file: ?[]const u8,
    ar: std.mem.Allocator,
    sleeper: anytype,
    rebuildHdrs: *const fn (*auth_mod.Result, std.mem.Allocator) anyerror!std.ArrayListUnmanaged(std.http.Header),
    session_id: ?[]const u8,
    cancel: ?*providers.CancelPoll,
    redirect_behavior: std.http.Client.Request.RedirectBehavior,
) !void {
    // Proactive refresh: check token expiry before first attempt
    try tryProactiveRefresh(alloc, auth, tag, ca_file, ar);
    try appendSessionAffinityHeaders(ar, hdrs, tag, auth, session_id);

    var attempt: u32 = 0;
    var did_refresh = false;
    var request_live = false;
    errdefer if (request_live) stream.req.deinit();
    while (true) : (attempt += 1) {
        if (cancel) |c| if (c.isCanceled()) return error.Canceled;

        stream.req = try http.request(.POST, uri, .{
            .redirect_behavior = redirect_behavior,
            .extra_headers = hdrs.items,
            .keep_alive = false,
            // SSE streams must not be compressed: we read lines incrementally
            // and gzip content-encoding destroys the SSE framing.
            .headers = .{ .accept_encoding = .omit },
        });

        request_live = true;
        stream.req.transfer_encoding = .{ .content_length = body.len };
        var bw = try stream.req.sendBodyUnflushed(&stream.send_buf);
        try bw.writer.writeAll(body);
        try bw.end();
        try stream.req.connection.?.flush();

        stream.response = try stream.req.receiveHead(&stream.redir_buf);
        const status_int: u16 = @intFromEnum(stream.response.?.head.status);

        // On 401 without OAuth: no refresh possible, propagate immediately
        if (status_int == 401 and auth.auth != .oauth) break;

        // On 401 with OAuth, try refreshing token once
        if (status_int == 401 and auth.auth == .oauth and !did_refresh) {
            did_refresh = true;
            if (refreshAuth(alloc, auth, tag, ca_file, ar)) {
                try drainResponse(stream, ar);
                stream.req.deinit();
                request_live = false;
                hdrs.* = try rebuildHdrs(auth, ar);
                try appendSessionAffinityHeaders(ar, hdrs, tag, auth, session_id);
                continue;
            } else |_| {
                return error.RefreshFailed;
            }
        }

        // ChatGPT plan-sharing 429s carry a non-retryable app/plan usage limit.
        // Retrying them can consume the configured app allowance without helping.
        const chatgpt_oauth = tag == .openai and auth.auth == .oauth;
        const retryable = (status_int == 429 and !chatgpt_oauth) or (status_int >= 500 and status_int < 600);
        if (!retryable or attempt >= max_retries) break;

        try drainResponse(stream, ar);
        stream.req.deinit();
        request_live = false;

        // Backoff: min(base * 2^attempt, max)
        const delay: u64 = @min(max_delay_ms, base_delay_ms * (@as(u64, 1) << @intCast(attempt)));
        if (cancel) |c| if (c.isCanceled()) return error.Canceled;
        sleeper.sleep(delay);
        if (cancel) |c| if (c.isCanceled()) return error.Canceled;
    }
}

fn appendSessionAffinityHeaders(
    alloc: std.mem.Allocator,
    headers: *std.ArrayListUnmanaged(std.http.Header),
    tag: auth_mod.Provider,
    auth: *const auth_mod.Result,
    session_id: ?[]const u8,
) !void {
    if (tag != .openai or auth.auth != .oauth) return;
    const id = session_id orelse return;
    try headers.append(alloc, .{ .name = "session-id", .value = id });
    try headers.append(alloc, .{ .name = "x-client-request-id", .value = id });
}

pub fn drainResponse(stream: anytype, ar: std.mem.Allocator) error{OutOfMemory}!void {
    const rdr = stream.response.?.reader(&stream.transfer_buf);
    _ = rdr.allocRemaining(ar, .limited(16384)) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {}, // I/O errors acceptable: response body being discarded before retry
    };
}

// ── Error body handling ────────────────────────────────────────────────

/// Read and format error body from non-200 response. Provider-specific
/// `extractMsg` extracts a human-readable message from the raw body;
/// pass `null` to use the full body.
pub fn formatErrBody(
    stream: anytype,
    ar: std.mem.Allocator,
    extractMsg: ?*const fn ([]const u8) ?[]const u8,
) !void {
    stream.err_mode = true;
    const request_id = blk: {
        var headers = std.http.HeaderIterator.init(stream.response.?.head.bytes);
        while (headers.next()) |header| {
            if (!std.ascii.eqlIgnoreCase(header.name, "x-request-id")) continue;
            if (header.value.len == 0 or header.value.len > 128) break;
            for (header.value) |byte| {
                if (!std.ascii.isAlphanumeric(byte) and byte != '_' and byte != '-') break :blk null;
            }
            break :blk try ar.dupe(u8, header.value);
        }
        break :blk null;
    };
    var decomp: std.http.Decompress = undefined;
    var decomp_buf: [std.compress.flate.max_window_len]u8 = undefined;
    const rdr = stream.response.?.readerDecompressing(
        &stream.transfer_buf,
        &decomp,
        &decomp_buf,
    );
    const err_body = rdr.allocRemaining(ar, .limited(16384)) catch
        try ar.dupe(u8, "unknown error");
    const status_int: u16 = @intFromEnum(stream.response.?.head.status);
    const safe_body = sanitizeUtf8(ar, err_body) catch "unknown error";
    const msg = if (extractMsg) |f| (f(safe_body) orelse safe_body) else safe_body;
    const redacted = audit.redactTextAlloc(ar, msg, .@"pub") catch "unknown error";
    stream.err_text = if (request_id) |id|
        try std.fmt.allocPrint(ar, "{d} {s}\nRequest ID: {s}", .{ status_int, redacted, id })
    else
        try std.fmt.allocPrint(ar, "{d} {s}", .{ status_int, redacted });
}

// ── SSE next() implementation ──────────────────────────────────────────

/// Shared `next()` implementation for SSE streams. Handles pending events,
/// error mode, arena reset, and SSE line reading. Delegates actual data
/// parsing to the provider-specific `parseSseData` method.
///
/// Ownership contract: event data (text, thinking, tool_call slices) points
/// into the stream's arena. The arena resets on each `next()` call, so callers
/// MUST consume or dupe event data before calling `next()` again.
pub fn sseNext(self: anytype) anyerror!?providers.Event {
    if (self.pending) |ev| {
        self.pending = null;
        return ev;
    }

    if (self.done) return null;

    if (self.err_mode) {
        self.err_mode = false;
        self.done = true;
        self.pending = .{ .stop = .{ .reason = .err } };
        return .{ .err = self.err_text orelse "unknown error" };
    }

    // Reset per-frame arena: previous event strings already consumed by caller.
    _ = self.arena.reset(.retain_capacity);

    while (true) {
        const rdr = self.body_rdr orelse {
            self.done = true;
            return error.MissingStop;
        };

        // Avoid takeDelimiter's failing-writer probe, which can consume an HTTP chunk header.
        const buffered = rdr.buffered();
        const raw_line = if (std.mem.indexOfScalar(u8, buffered, '\n')) |nl| line: {
            rdr.toss(nl + 1);
            break :line buffered[0..nl];
        } else line: {
            var out = std.Io.Writer.Allocating.init(self.arena.allocator());
            _ = rdr.streamDelimiter(&out.writer, '\n') catch |err| {
                self.done = true;
                return switch (err) {
                    error.EndOfStream => error.MissingStop,
                    error.ReadFailed => self.readError(),
                    error.WriteFailed => error.OutOfMemory,
                };
            };
            rdr.toss(1);
            break :line try out.toOwnedSlice();
        };

        const raw = std.mem.trimEnd(u8, raw_line, "\r");
        if (try processSseLine(self, raw)) |ev| return ev;
    }
}

/// Process a single SSE line. Returns an event if one was parsed, null to continue.
fn processSseLine(self: anytype, raw: []const u8) anyerror!?providers.Event {
    const data = if (std.mem.startsWith(u8, raw, "data: "))
        raw["data: ".len..]
    else if (std.mem.startsWith(u8, raw, "data:"))
        std.mem.trimStart(u8, raw["data:".len..], " ")
    else
        return null;

    if (std.mem.eql(u8, data, "[DONE]")) return null;

    const ar = self.arena.allocator();
    const data_copy = try ar.dupe(u8, data);

    const ev = self.parseSseData(data_copy) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidQuota => return error.InvalidQuota,
        else => return null,
    };
    return ev;
}

// ── Shared JSON error extraction ───────────────────────────────────────

/// Extract "message" from OpenAI JSON error bodies (`{"error":{"message":"..."}}`).
///
/// Handles escaped quotes in the message value by scanning for the
/// closing unescaped `"`.
pub fn extractJsonErrMsg(body: []const u8) ?[]const u8 {
    const code_needle = "\"code\":\"";
    const message_needle = "\"message\":\"";
    const needle = if (std.mem.indexOf(u8, body, code_needle) != null) code_needle else message_needle;
    const start = (std.mem.indexOf(u8, body, needle) orelse return null) + needle.len;
    // Scan for unescaped closing quote
    var i: usize = start;
    while (i < body.len) : (i += 1) {
        if (body[i] == '\\') {
            i += 1; // skip escaped char
            continue;
        }
        if (body[i] == '"') {
            const msg = body[start..i];
            return if (msg.len > 0) msg else null;
        }
    }
    return null;
}

// ── SseClient generic ─────────────────────────────────────────────────

/// Comptime generic that provides a shared Client + SseStream for any
/// provider. Config must supply:
///   - `provider_tag: auth_mod.Provider` — .openai
///   - `api_host: []const u8`, `api_path: []const u8`
///   - `ExtFields: type` — provider-specific SseStream fields
///   - `ext_init: fn() ExtFields` — initializer for ext fields
///   - `ext_deinit: fn(*Self, std.mem.Allocator) void` — cleanup
///   - `ext_reset: fn(*Self) void` — reset for test reuse
///   - `buildAuthHeaders: fn(*auth_mod.Result, std.mem.Allocator) anyerror!HdrList`
///   - `buildBody: fn(std.mem.Allocator, providers.Request) ![]u8`
///   - `parseSseData: fn(*Self, []const u8) anyerror!?providers.Event`
pub fn SseClient(comptime Cfg: type) type {
    return struct {
        const Self = @This();

        pub const Stream = SseStream(Cfg);

        alloc: std.mem.Allocator,
        auth: auth_mod.Result,
        endpoint: ?[]const u8 = null,
        compatible_name: ?[]const u8 = null,
        http: std.http.Client,
        ca_file: ?[]u8,
        el: ?*EventLoop = null,
        cancel: ?*providers.CancelPoll = null,
        provider: providers.Provider = .{ .vt = &provider_vt },

        pub fn init(alloc: std.mem.Allocator, hooks: auth_mod.Hooks) !Self {
            var auth_res = try auth_mod.loadForProviderWithHooks(alloc, Cfg.provider_tag, hooks);
            errdefer auth_res.deinit();
            const ca_dup = if (hooks.ca_file) |path| try alloc.dupe(u8, path) else null;
            errdefer if (ca_dup) |path| alloc.free(path);
            return .{
                .alloc = alloc,
                .auth = auth_res,
                .http = .{ .allocator = alloc, .io = sys.io },
                .ca_file = ca_dup,
            };
        }

        /// Initialize an account-configured Responses endpoint without OpenAI credentials.
        pub fn initCompatible(alloc: std.mem.Allocator, hooks: auth_mod.Hooks, name: []const u8, base_url: []const u8, key: []const u8) !Self {
            if (hooks.lock.auth) return error.AuthStoreLocked;
            var arena = std.heap.ArenaAllocator.init(alloc);
            errdefer arena.deinit();
            const ar = arena.allocator();
            const access = try ar.dupe(u8, key);
            const endpoint = try std.fmt.allocPrint(ar, "{s}/responses", .{std.mem.trimEnd(u8, base_url, "/")});
            const owned_name = try ar.dupe(u8, name);
            const ca_file = if (hooks.ca_file) |path| try alloc.dupe(u8, path) else null;
            return .{
                .alloc = alloc,
                .auth = .{ .arena = arena, .auth = .{ .api_key = access } },
                .endpoint = endpoint,
                .compatible_name = owned_name,
                .http = .{ .allocator = alloc, .io = sys.io },
                .ca_file = ca_file,
            };
        }

        pub fn deinit(self: *Self) void {
            self.http.deinit();
            self.auth.deinit();
            if (self.ca_file) |path| self.alloc.free(path);
        }

        pub fn isSub(self: *const Self) bool {
            return self.auth.auth == .oauth;
        }

        const provider_vt = providers.Provider.Vt{
            .start = providerStart,
        };

        fn providerStart(p: *providers.Provider, req: providers.Request) anyerror!*providers.Stream {
            const self: *Self = @alignCast(@fieldParentPtr("provider", p));
            const stream = try self.alloc.create(Stream);
            stream.* = Stream.initFields(self.alloc);
            stream.io = self.http.io;
            errdefer {
                if (stream.quota_key) |key| self.alloc.free(key);
                if (stream.quota_ca_file) |path| self.alloc.free(path);
                if (stream.tokenator_model) |model| self.alloc.free(model);
                stream.arena.deinit();
                self.alloc.destroy(stream);
            }

            const ar = stream.arena.allocator();

            if (comptime Cfg.provider_tag == .openrouter) {
                const key = switch (self.auth.auth) {
                    .api_key => |key| key,
                    .oauth => |oauth| oauth.access,
                };
                try stream.initQuotaAuth(key, self.ca_file);
            }
            const is_oauth = self.auth.auth == .oauth;
            var wire_req = req;
            if (self.compatible_name) |name| {
                const prefix = try std.fmt.allocPrint(ar, "{s}::", .{name});
                if (!std.mem.startsWith(u8, req.model, prefix)) return error.CompatibleModelProviderMismatch;
                wire_req.model = req.model[prefix.len..];
                if (wire_req.model.len == 0) return error.InvalidCompatibleModel;
            }
            if (self.endpoint) |endpoint| {
                if (@import("tokenator.zig").isEndpoint(endpoint)) {
                    const key = self.auth.auth.api_key;
                    try stream.initQuotaAuth(key, self.ca_file);
                    stream.tokenator_model = try self.alloc.dupe(u8, wire_req.model);
                } else if (@import("dahl.zig").isEndpoint(endpoint)) {
                    try stream.initQuotaAuth(self.auth.auth.api_key, self.ca_file);
                    stream.dahl_quota = true;
                }
            }
            const body = try Cfg.buildBody(ar, wire_req, is_oauth);
            const uri = if (self.endpoint) |endpoint| try std.Uri.parse(endpoint) else Cfg.apiUri(is_oauth);
            if (comptime Cfg.provider_tag == auth_mod.Provider.openai) {
                const debug = std.c.getenv("PZ_OPENAI_DEBUG") orelse null;
                if (debug) |value| {
                    if (std.mem.eql(u8, std.mem.span(value), "1")) {
                        std.debug.print("[pz openai request] auth={s} endpoint=https://{s}{s} prompt_cache_key={s}\n", .{
                            if (is_oauth) "oauth" else "api_key",
                            "api.openai.com",
                            "/v1/responses",
                            if (req.prompt_cache_key != null and Cfg.includesPromptCacheKey(req.model)) "present" else "absent",
                        });
                    }
                }
            }
            var hdrs = try Cfg.buildAuthHeaders(&self.auth, ar);

            var slp = RealSleeper{ .el = self.el };
            try runCancelable(self.cancel, retryLoop, .{ stream, &self.http, uri, body, &hdrs, &self.auth, self.alloc, Cfg.provider_tag, self.ca_file, ar, &slp, @as(*const fn (*auth_mod.Result, std.mem.Allocator) anyerror!std.ArrayListUnmanaged(std.http.Header), Cfg.buildAuthHeaders), req.prompt_cache_key, self.cancel, @as(std.http.Client.Request.RedirectBehavior, if (self.endpoint != null) .unhandled else @enumFromInt(3)) });
            errdefer stream.req.deinit();

            stream.limits = if (self.endpoint != null) null else try @import("limits.zig").parse(Cfg.provider_tag, stream.response.?.head.bytes);

            if (stream.response.?.head.status != .ok) {
                try formatErrBody(stream, ar, extractJsonErrMsg);
            } else {
                stream.body_rdr = stream.response.?.reader(&stream.transfer_buf);
            }

            return &stream.stream;
        }
    };
}

/// Comptime generic SseStream with shared fields + provider-specific ext.
pub fn SseStream(comptime Cfg: type) type {
    return struct {
        const Self = @This();

        // Embedded stream vtable
        stream: providers.Stream = .{ .vt = &stream_vt },
        aborter: providers.Aborter = .{ .vt = &aborter_vt },

        // Shared fields
        alloc: std.mem.Allocator,
        io: std.Io,
        arena: std.heap.ArenaAllocator,
        req: std.http.Client.Request,
        response: ?std.http.Client.Response,
        limits: ?@import("limits.zig").Limits = null,
        send_buf: [1024]u8,
        transfer_buf: [16384]u8,
        redir_buf: [0]u8,
        body_rdr: ?*std.Io.Reader,

        // Common SSE state
        in_tok: u64,
        out_tok: u64,
        cache_read: u64,
        tool_name: std.ArrayListUnmanaged(u8),
        tool_args: std.ArrayListUnmanaged(u8),
        in_tool: bool,
        done: bool,
        err_mode: bool,
        err_text: ?[]const u8,
        pending: ?providers.Event,

        // Provider-specific fields
        quota_key: ?[]const u8 = null,
        quota_ca_file: ?[]const u8 = null,
        tokenator_model: ?[]const u8 = null,
        dahl_quota: bool = false,
        ext: Cfg.ExtFields,

        const stream_vt = providers.Stream.Vt{
            .next = streamNext,
            .deinit = streamDeinit,
            .aborter = streamAborter,
        };

        const aborter_vt = providers.Aborter.Bind(Self, doAbort).vt;

        fn streamAborter(s: *providers.Stream) *providers.Aborter {
            const self: *Self = @fieldParentPtr("stream", s);
            return &self.aborter;
        }

        fn doAbort(self: *Self) void {
            if (self.req.connection) |conn| {
                var stream = conn.stream_reader.stream;
                stream.shutdown(self.io, .recv) catch {}; // cleanup: propagation impossible
            }
        }

        fn streamNext(s: *providers.Stream) anyerror!?providers.Event {
            const self: *Self = @fieldParentPtr("stream", s);
            return self.next();
        }

        fn streamDeinit(s: *providers.Stream) void {
            const self: *Self = @fieldParentPtr("stream", s);
            const alloc = self.alloc;
            Cfg.ext_deinit(self, alloc);
            if (self.quota_key) |key| alloc.free(key);
            if (self.quota_ca_file) |path| alloc.free(path);
            if (self.tokenator_model) |model| alloc.free(model);
            self.tool_name.deinit(alloc);
            self.tool_args.deinit(alloc);
            self.req.deinit();
            self.arena.deinit();
            alloc.destroy(self);
        }

        pub fn initFields(alloc: std.mem.Allocator) Self {
            return .{
                .alloc = alloc,
                .io = std.Io.failing,
                .arena = std.heap.ArenaAllocator.init(alloc),
                .req = undefined,
                .response = null,
                .send_buf = undefined,
                .transfer_buf = undefined,
                .redir_buf = .{},
                .body_rdr = null,
                .in_tok = 0,
                .out_tok = 0,
                .cache_read = 0,
                .tool_name = .empty,
                .tool_args = .empty,
                .in_tool = false,
                .done = false,
                .err_mode = false,
                .err_text = null,
                .pending = null,
                .ext = Cfg.ext_init(),
            };
        }

        fn readError(self: *Self) anyerror {
            if (self.response) |*response| {
                if (response.bodyErr()) |err| return err;
                if (self.req.connection) |conn| return conn.getReadError() orelse error.ReadFailed;
            }
            return error.ReadFailed;
        }

        /// Copy credentials outside the per-event arena, which resets on every next().
        pub fn initQuotaAuth(self: *Self, key: []const u8, ca_file: ?[]const u8) !void {
            const owned_key = try self.alloc.dupe(u8, key);
            errdefer self.alloc.free(owned_key);
            const owned_ca = if (ca_file) |path| try self.alloc.dupe(u8, path) else null;
            self.quota_key = owned_key;
            self.quota_ca_file = owned_ca;
        }

        pub fn next(self: *Self) anyerror!?providers.Event {
            var ev = (try sseNext(self)) orelse return null;
            if (ev == .usage and ev.usage.limits == null) ev.usage.limits = self.limits;
            return ev;
        }

        pub fn parseSseData(self: *Self, data: []const u8) anyerror!?providers.Event {
            return Cfg.parseSseData(self, data);
        }

        pub fn deinit(self: *Self) void {
            streamDeinit(&self.stream);
        }

        pub fn abort(self: *Self) void {
            doAbort(self);
        }
    };
}

// ── Test helpers ───────────────────────────────────────────────────────

pub fn testStream(comptime Cfg: type) SseStream(Cfg) {
    return SseStream(Cfg).initFields(testing.allocator);
}

pub fn testParse(comptime Cfg: type, stream: *SseStream(Cfg), data: []const u8) !?providers.Event {
    const ar = stream.arena.allocator();
    const copy = try ar.dupe(u8, data);
    return stream.parseSseData(copy);
}

pub fn resetParserState(comptime Cfg: type, stream: *SseStream(Cfg)) void {
    _ = stream.arena.reset(.retain_capacity);
    stream.in_tok = 0;
    stream.out_tok = 0;
    stream.cache_read = 0;
    stream.in_tool = false;
    stream.done = false;
    stream.err_mode = false;
    stream.err_text = null;
    stream.pending = null;
    stream.tool_name.clearRetainingCapacity();
    stream.tool_args.clearRetainingCapacity();
    Cfg.ext_reset(stream);
}

pub fn expectSnap(comptime src: std.builtin.SourceLocation, got: []u8, comptime want: []const u8) !void {
    const OhSnap = @import("ohsnap");
    const oh = OhSnap.default;
    try oh.snap(src, want).expectEqual(got);
}

pub fn randSafeToken(rnd: std.Random, buf: []u8) []const u8 {
    const alphabet = "abcdefghijklmnopqrstuvwxyz0123456789_-";
    const n = rnd.intRangeAtMost(usize, 1, buf.len);
    var i: usize = 0;
    while (i < n) : (i += 1) {
        const idx = rnd.intRangeLessThan(usize, 0, alphabet.len);
        buf[i] = alphabet[idx];
    }
    return buf[0..n];
}

// ── Tests ──────────────────────────────────────────────────────────────

const testing = std.testing;

test "objGet returns object or null" {
    const ar = testing.allocator;
    var parsed = try std.json.parseFromSlice(std.json.Value, ar, "{\"a\":{\"b\":1},\"c\":\"str\"}", .{});
    defer parsed.deinit();
    const root = parsed.value.object;
    try testing.expect(objGet(root, "a") != null);
    try testing.expect(objGet(root, "c") == null);
    try testing.expect(objGet(root, "missing") == null);
}

test "strGet returns string or null" {
    const ar = testing.allocator;
    var parsed = try std.json.parseFromSlice(std.json.Value, ar, "{\"s\":\"val\",\"n\":42}", .{});
    defer parsed.deinit();
    const root = parsed.value.object;
    try testing.expectEqualStrings("val", strGet(root, "s").?);
    try testing.expect(strGet(root, "n") == null);
    try testing.expect(strGet(root, "nope") == null);
}

test "jsonU64 handles all value types" {
    try testing.expectEqual(@as(u64, 42), jsonU64(.{ .integer = 42 }));
    try testing.expectEqual(@as(u64, 0), jsonU64(.{ .integer = -5 }));
    try testing.expectEqual(@as(u64, 3), jsonU64(.{ .float = 3.7 }));
    try testing.expectEqual(@as(u64, 0), jsonU64(.{ .float = -1.0 }));
    try testing.expectEqual(@as(u64, 0), jsonU64(.{ .bool = true }));
    try testing.expectEqual(@as(u64, 0), jsonU64(null));
}

test "sanitizeUtf8 replaces invalid bytes" {
    const result = try sanitizeUtf8(testing.allocator, "ab\xfe\xffcd");
    defer testing.allocator.free(result);
    try testing.expectEqualStrings("ab??cd", result);
}

test "sanitizeUtf8 passes through valid" {
    const result = try sanitizeUtf8(testing.allocator, "hello");
    try testing.expectEqualStrings("hello", result);
}

test "extractJsonErrMsg extracts message from error JSON" {
    const msg = extractJsonErrMsg(
        \\{"type":"error","error":{"type":"invalid_request","message":"bad input"}}
    );
    try testing.expect(msg != null);
    try testing.expectEqualStrings("bad input", msg.?);
}

test "extractJsonErrMsg handles escaped quotes" {
    const msg = extractJsonErrMsg(
        \\{"error":{"message":"got a \"quoted\" thing"}}
    );
    try testing.expect(msg != null);
    try testing.expectEqualStrings("got a \\\"quoted\\\" thing", msg.?);
}

test "extractJsonErrMsg returns null on non-error JSON" {
    try testing.expect(extractJsonErrMsg("{}") == null);
    try testing.expect(extractJsonErrMsg("plain text") == null);
}

test "extractJsonErrMsg openai format" {
    const msg = extractJsonErrMsg(
        \\{"error":{"message":"rate limit exceeded","type":"rate_limit_error"}}
    );
    try testing.expect(msg != null);
    try testing.expectEqualStrings("rate limit exceeded", msg.?);
}
