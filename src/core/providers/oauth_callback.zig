//! Local HTTP server for OAuth redirect callback.
const sys = @import("pz_io");
const std = @import("std");
const net = std.Io.net;

pub const Opts = struct {
    bind_ip: []const u8 = "127.0.0.1",
    redirect_host: []const u8 = "127.0.0.1",
    path: []const u8 = "/callback",
    success_redirect_url: ?[]const u8 = null,
    /// Per-connection read deadline in milliseconds.
    read_deadline_ms: u32 = 5_000,
};

pub const CodeState = struct {
    code: []u8,
    state: []u8,
    client_id: ?[]u8 = null,

    pub fn deinit(self: *CodeState, alloc: std.mem.Allocator) void {
        alloc.free(self.code);
        alloc.free(self.state);
        if (self.client_id) |v| alloc.free(v);
        self.* = undefined;
    }
};

pub const Listener = struct {
    alloc: std.mem.Allocator,
    server: net.Server,
    redirect_uri: []u8,
    path: []u8,
    success_redirect_url: ?[]u8,
    read_deadline_ms: u32,

    pub fn init(alloc: std.mem.Allocator, opts: Opts) !Listener {
        const addr = try net.IpAddress.parse(opts.bind_ip, 0);
        var server = try addr.listen(sys.io, .{ .reuse_address = true });
        errdefer server.deinit(sys.io);

        var random_path_buf: [128]u8 = undefined;
        var callback_path = opts.path;
        if (std.mem.eql(u8, opts.path, "/openrouter/callback")) {
            var random: [32]u8 = undefined;
            try sys.io.randomSecure(&random);
            const hex = std.fmt.bytesToHex(random, .lower);
            callback_path = try std.fmt.bufPrint(&random_path_buf, "/openrouter/callback/{s}", .{hex});
        }
        const listen_port = server.socket.address.getPort();
        const redirect_uri = try std.fmt.allocPrint(alloc, "http://{s}:{d}{s}", .{
            opts.redirect_host,
            listen_port,
            callback_path,
        });
        errdefer alloc.free(redirect_uri);

        const path = try alloc.dupe(u8, callback_path);
        errdefer alloc.free(path);
        const success_redirect_url = if (opts.success_redirect_url) |url|
            try alloc.dupe(u8, url)
        else
            null;
        errdefer if (success_redirect_url) |url| alloc.free(url);

        return .{
            .alloc = alloc,
            .server = server,
            .redirect_uri = redirect_uri,
            .path = path,
            .success_redirect_url = success_redirect_url,
            .read_deadline_ms = opts.read_deadline_ms,
        };
    }

    pub fn deinit(self: *Listener) void {
        self.server.deinit(sys.io);
        self.alloc.free(self.redirect_uri);
        self.alloc.free(self.path);
        if (self.success_redirect_url) |url| self.alloc.free(url);
        self.* = undefined;
    }

    pub fn port(self: *const Listener) u16 {
        return self.server.socket.address.getPort();
    }

    pub fn waitForCodeState(
        self: *Listener,
        alloc: std.mem.Allocator,
        timeout_ms: i32,
    ) !CodeState {
        const start_ns = std.Io.Clock.awake.now(sys.io).nanoseconds;
        const deadline_ns: i96 = if (timeout_ms > 0)
            @as(i96, @intCast(timeout_ms)) * std.time.ns_per_ms
        else
            0;

        while (true) {
            // Compute remaining poll timeout from overall deadline.
            const remaining_ms: i32 = if (timeout_ms <= 0)
                timeout_ms // 0 = immediate, negative = infinite
            else blk: {
                const now_ns = std.Io.Clock.awake.now(sys.io).nanoseconds;
                const elapsed_ns = now_ns - start_ns;
                if (elapsed_ns >= deadline_ns) return error.OAuthCallbackTimeout;
                const left_ns = deadline_ns - elapsed_ns;
                const left_ms = @divTrunc(left_ns, std.time.ns_per_ms);
                break :blk if (left_ms > std.math.maxInt(i32))
                    std.math.maxInt(i32)
                else
                    @intCast(left_ms);
            };

            var fds = [_]std.posix.pollfd{.{
                .fd = self.server.socket.handle,
                .events = std.posix.POLL.IN,
                .revents = 0,
            }};
            const ready = std.posix.poll(&fds, remaining_ms) catch |err| {
                std.debug.print("[pz auth callback] poll failed: {s}\n", .{@errorName(err)});
                return err;
            };
            if (ready == 0) return error.OAuthCallbackTimeout;

            if (self.tryAcceptOne(alloc)) |out| {
                return out;
            } else |err| switch (err) {
                // Retryable: bad request, wrong path, missing params, non-loopback,
                // stalled client. Loop back and wait for next connection.
                error.InvalidOAuthCallbackRequest,
                error.NonLoopbackPeer,
                error.OAuthReadTimeout,
                => continue,
                else => return err,
            }
        }
    }

    /// Accept a single connection and try to extract code+state from it.
    fn tryAcceptOne(self: *Listener, alloc: std.mem.Allocator) !CodeState {
        const conn = self.server.accept(sys.io) catch |err| {
            std.debug.print("[pz auth callback] accept failed: {s}\n", .{@errorName(err)});
            return err;
        };
        defer conn.close(sys.io);

        // Reject non-loopback peers.
        if (!isLoopback(conn.socket.address)) return error.NonLoopbackPeer;

        // Set per-connection read deadline to abort trickle/stalled clients.
        setRecvTimeout(conn.socket.handle, self.read_deadline_ms) catch |err| {
            std.debug.print("[pz auth callback] socket timeout setup failed: {s}\n", .{@errorName(err)});
            return err;
        };

        var req_buf: [8192]u8 = undefined;
        var req_len: usize = 0;
        while (req_len < req_buf.len) {
            const n = fdRead(conn.socket.handle, req_buf[req_len..]) catch |err| switch (err) {
                error.WouldBlock => return error.OAuthReadTimeout,
                else => {
                    std.debug.print("[pz auth callback] request read failed: {s}\n", .{@errorName(err)});
                    return err;
                },
            };
            if (n == 0) break;
            req_len += n;
            if (std.mem.indexOf(u8, req_buf[0..req_len], "\r\n\r\n") != null) break;
        }
        if (req_len == 0) {
            try writeHtml(conn.socket.handle, "400 Bad Request", callback_error_body);
            return error.InvalidOAuthCallbackRequest;
        }

        const query = parseQueryFromHttpRequest(req_buf[0..req_len], self.path) catch {
            try writeHtml(conn.socket.handle, "400 Bad Request", callback_error_body);
            return error.InvalidOAuthCallbackRequest;
        };
        const bound_query = if (std.mem.startsWith(u8, self.path, "/openrouter/callback/") and self.path.len == "/openrouter/callback/".len + 64)
            try std.fmt.allocPrint(alloc, "{s}&state={s}", .{ query, self.path["/openrouter/callback/".len..] })
        else
            try alloc.dupe(u8, query);
        defer alloc.free(bound_query);
        var out = parseCodeStateQuery(alloc, bound_query) catch {
            try writeHtml(conn.socket.handle, "400 Bad Request", callback_error_body);
            return error.InvalidOAuthCallbackRequest;
        };
        errdefer out.deinit(alloc);

        if (out.code.len == 0 or out.state.len == 0) {
            try writeHtml(conn.socket.handle, "400 Bad Request", callback_error_body);
            return error.InvalidOAuthCallbackRequest;
        }

        if (self.success_redirect_url) |url| {
            writeRedirect(conn.socket.handle, url) catch |err| {
                std.debug.print("[pz auth callback] browser redirect failed: {s}\n", .{@errorName(err)});
                return err;
            };
        } else {
            writeHtml(conn.socket.handle, "200 OK", callback_ok_body) catch |err| {
                std.debug.print("[pz auth callback] browser response failed: {s}\n", .{@errorName(err)});
                return err;
            };
        }
        return out;
    }
};

pub fn parseCodeStateQuery(alloc: std.mem.Allocator, query: []const u8) !CodeState {
    return parseCodeQuery(alloc, query, true);
}

pub fn parseCodeQuery(alloc: std.mem.Allocator, query: []const u8, require_state: bool) !CodeState {
    var code: ?[]u8 = null;
    errdefer if (code) |v| alloc.free(v);
    var state: ?[]u8 = null;
    errdefer if (state) |v| alloc.free(v);
    var client_id: ?[]u8 = null;
    errdefer if (client_id) |v| alloc.free(v);

    var it = std.mem.splitScalar(u8, query, '&');
    while (it.next()) |pair| {
        if (pair.len == 0) continue;
        const eq = std.mem.indexOfScalar(u8, pair, '=') orelse continue;
        const name = pair[0..eq];
        const value = pair[eq + 1 ..];

        if (std.mem.eql(u8, name, "code")) {
            if (code != null) return error.InvalidOAuthInput;
            code = try decodeQueryValue(alloc, value);
            continue;
        }
        if (std.mem.eql(u8, name, "state")) {
            if (state != null) return error.InvalidOAuthInput;
            state = try decodeQueryValue(alloc, value);
            continue;
        }
        if (std.mem.eql(u8, name, "client_id")) {
            if (client_id != null) return error.InvalidOAuthInput;
            client_id = try decodeQueryValue(alloc, value);
            continue;
        }
    }

    return .{
        .code = code orelse return error.InvalidOAuthInput,
        .state = state orelse if (require_state) return error.InvalidOAuthInput else try alloc.dupe(u8, ""),
        .client_id = client_id,
    };
}

fn parseQueryFromHttpRequest(request: []const u8, expected_path: []const u8) ![]const u8 {
    const line_end = std.mem.indexOf(u8, request, "\r\n") orelse return error.InvalidOAuthCallbackRequest;
    const line = request[0..line_end];
    if (!std.mem.startsWith(u8, line, "GET ")) return error.InvalidOAuthCallbackRequest;

    const rest = line["GET ".len..];
    const sp = std.mem.indexOfScalar(u8, rest, ' ') orelse return error.InvalidOAuthCallbackRequest;
    const target = rest[0..sp];

    const q = std.mem.indexOfScalar(u8, target, '?') orelse return error.InvalidOAuthCallbackRequest;
    if (q != expected_path.len) return error.InvalidOAuthCallbackRequest;
    if (!std.mem.eql(u8, target[0..q], expected_path)) return error.InvalidOAuthCallbackRequest;
    return target[q + 1 ..];
}

const decodeQueryValue = @import("../url.zig").decodeQueryValue;

/// True if the peer address is IPv4 127.0.0.0/8 or IPv6 ::1.
fn isLoopback(addr: net.IpAddress) bool {
    return switch (addr) {
        .ip4 => |ip4| ip4.bytes[0] == 127,
        .ip6 => |ip6| blk: {
            const loopback = @as([15]u8, @splat(0)) ++ [_]u8{1};
            break :blk std.mem.eql(u8, &ip6.bytes, &loopback);
        },
    };
}

/// Set SO_RCVTIMEO on fd. Best-effort; failure is non-fatal since poll
/// already bounds the overall wait.
fn setRecvTimeout(fd: std.posix.fd_t, ms: u32) !void {
    const tv = std.posix.timeval{
        .sec = @intCast(ms / 1000),
        .usec = @intCast(@as(u32, ms % 1000) * 1000),
    };
    try std.posix.setsockopt(fd, std.posix.SOL.SOCKET, std.posix.SO.RCVTIMEO, std.mem.asBytes(&tv));
}

fn writeHtml(fd: std.posix.fd_t, status: []const u8, body: []const u8) !void {
    // Keep enough room for the security headers below. The previous 256-byte
    // buffer was too small, causing bufPrint to return NoSpaceLeft and the
    // browser's callback connection to close before OAuth could complete.
    var header: [512]u8 = undefined;
    const hdr = try std.fmt.bufPrint(
        &header,
        "HTTP/1.1 {s}\r\nContent-Type: text/html; charset=utf-8\r\nCache-Control: no-store\r\nPragma: no-cache\r\nReferrer-Policy: no-referrer\r\nX-Content-Type-Options: nosniff\r\nContent-Security-Policy: default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n",
        .{ status, body.len },
    );
    try writeAllFd(fd, hdr);
    try writeAllFd(fd, body);
}

fn writeRedirect(fd: std.posix.fd_t, location: []const u8) !void {
    const body = "<!doctype html><html><body><h1>Redirecting…</h1></body></html>";
    var header: [512]u8 = undefined;
    const hdr = try std.fmt.bufPrint(
        &header,
        "HTTP/1.1 302 Found\r\nLocation: {s}\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n",
        .{ location, body.len },
    );
    try writeAllFd(fd, hdr);
    try writeAllFd(fd, body);
}

fn writeAllFd(fd: std.posix.fd_t, bytes: []const u8) !void {
    var written: usize = 0;
    while (written < bytes.len) {
        const n = try fdWrite(fd, bytes[written..]);
        if (n == 0) return error.WriteZero;
        written += n;
    }
}

fn fdRead(fd: std.posix.fd_t, buf: []u8) !usize {
    while (true) {
        const rc = std.c.read(fd, buf.ptr, buf.len);
        switch (std.posix.errno(rc)) {
            .SUCCESS => return @intCast(rc),
            .INTR => continue,
            .AGAIN => return error.WouldBlock,
            else => |err| return std.posix.unexpectedErrno(err),
        }
    }
}

fn fdWrite(fd: std.posix.fd_t, bytes: []const u8) !usize {
    while (true) {
        const rc = std.c.write(fd, bytes.ptr, bytes.len);
        switch (std.posix.errno(rc)) {
            .SUCCESS => return @intCast(rc),
            .INTR => continue,
            .AGAIN => return error.WouldBlock,
            else => |err| return std.posix.unexpectedErrno(err),
        }
    }
}

const callback_page_style =
    "<style>\n" ++
    "*{box-sizing:border-box}html{min-height:100%;background:#090d16}body{min-height:100vh;margin:0;display:grid;place-items:center;padding:28px;color:#edf2ff;font:16px/1.6 system-ui,-apple-system,BlinkMacSystemFont,'Segoe UI',sans-serif;background:radial-gradient(ellipse at 50% 0%,#172641 0%,#0c1321 42%,#090d16 78%)}\n" ++
    ".shell{width:min(100%,480px)}.brand{display:flex;align-items:center;gap:11px;margin:0 0 18px 4px;color:#aab8d2;font-size:13px;font-weight:650;letter-spacing:.13em;text-transform:uppercase}.brand-mark{display:grid;width:30px;height:30px;place-items:center;border:1px solid #344663;border-radius:10px;background:#17243a;color:#b8d5ff;font-size:15px;letter-spacing:0}\n" ++
    ".card{position:relative;overflow:hidden;padding:40px;border:1px solid #26344a;border-radius:24px;background:linear-gradient(145deg,rgba(23,34,53,.97),rgba(14,21,34,.98));box-shadow:0 28px 90px rgba(0,0,0,.42)}.card:before{position:absolute;top:0;left:40px;right:40px;height:1px;background:linear-gradient(90deg,transparent,#8bb8ff,transparent);content:''}.icon{display:grid;width:58px;height:58px;place-items:center;margin-bottom:25px;border:1px solid #38644f;border-radius:18px;background:#142c27;color:#82e0b0;font-size:27px}.icon.error{border-color:#67434b;background:#321d26;color:#ff9aa5}\n" ++
    ".eyebrow{margin:0 0 8px;color:#8fa6c8;font-size:11px;font-weight:700;letter-spacing:.16em;text-transform:uppercase}h1{margin:0;color:#f4f7ff;font-size:clamp(25px,6vw,32px);line-height:1.2;letter-spacing:-.035em}.copy{margin:15px 0 0;color:#b1bfd5;font-size:15px}.hint{display:flex;align-items:center;gap:10px;margin-top:28px;padding:13px 15px;border:1px solid #293a53;border-radius:13px;background:rgba(9,15,25,.45);color:#c4d0e2;font-size:13px}.hint-dot{flex:none;width:8px;height:8px;border-radius:50%;background:#82e0b0;box-shadow:0 0 12px rgba(130,224,176,.5)}.foot{margin:17px 4px 0;color:#71819b;font-size:12px;text-align:center}\n" ++
    "@media(max-width:520px){body{padding:18px}.card{padding:30px 24px;border-radius:20px}.card:before{left:24px;right:24px}}</style>";

const callback_ok_body =
    "<!doctype html><html lang=\"ru\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\"><meta name=\"theme-color\" content=\"#090d16\"><title>Вернитесь в pz</title>" ++
    callback_page_style ++
    "</head><body><main class=\"shell\"><div class=\"brand\"><span class=\"brand-mark\" aria-hidden=\"true\">p</span><span>pz · sign in</span></div><section class=\"card\" aria-labelledby=\"title\"><div class=\"icon\" aria-hidden=\"true\">✓</div><p class=\"eyebrow\">Ответ получен</p><h1 id=\"title\">Вернитесь в pz</h1><p class=\"copy\">Браузер передал ответ авторизации. Переключитесь обратно в приложение — оно завершит вход.</p><div class=\"hint\"><span class=\"hint-dot\" aria-hidden=\"true\"></span><span>Эту вкладку можно закрыть</span></div></section><p class=\"foot\">Безопасное соединение · данные не отображаются на этой странице</p></main></body></html>";

const callback_error_body =
    "<!doctype html><html lang=\"ru\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\"><meta name=\"theme-color\" content=\"#090d16\"><title>Не удалось принять ответ</title>" ++
    callback_page_style ++
    "</head><body><main class=\"shell\"><div class=\"brand\"><span class=\"brand-mark\" aria-hidden=\"true\">p</span><span>pz · sign in</span></div><section class=\"card\" aria-labelledby=\"title\"><div class=\"icon error\" aria-hidden=\"true\">!</div><p class=\"eyebrow\">Ответ не принят</p><h1 id=\"title\">Не удалось завершить вход</h1><p class=\"copy\">Ссылка авторизации неполная или устарела. Вернитесь в pz и начните вход заново.</p><div class=\"hint\"><span class=\"hint-dot\" aria-hidden=\"true\"></span><span>Не пересылайте ссылку авторизации</span></div></section><p class=\"foot\">pz · локальная страница авторизации</p></main></body></html>";

fn sendTestCallback(port: u16, req: []const u8) void {
    std.Io.sleep(sys.io, .fromMilliseconds(20), .awake) catch return;
    var stream = connectLoopback(port) catch return;
    defer stream.close(sys.io);
    writeAllFd(stream.socket.handle, req) catch return;
    var sink: [256]u8 = undefined;
    _ = fdRead(stream.socket.handle, &sink) catch return;
}

fn sendTestCallbackReadAlloc(alloc: std.mem.Allocator, port: u16, req: []const u8) ![]u8 {
    const stream = try connectLoopback(port);
    defer stream.close(sys.io);
    try writeAllFd(stream.socket.handle, req);
    var out = std.ArrayList(u8).empty;
    errdefer out.deinit(alloc);
    var buf: [1024]u8 = undefined;
    while (true) {
        const n = try fdRead(stream.socket.handle, &buf);
        if (n == 0) break;
        try out.appendSlice(alloc, buf[0..n]);
    }
    return try out.toOwnedSlice(alloc);
}

fn connectLoopback(port: u16) !net.Stream {
    const addr = try net.IpAddress.parse("127.0.0.1", port);
    return addr.connect(sys.io, .{ .mode = .stream });
}

test "parseCodeStateQuery decodes URL-encoded params" {
    var got = try parseCodeStateQuery(std.testing.allocator, "code=abc123&state=state%20456");
    defer got.deinit(std.testing.allocator);

    try std.testing.expectEqualStrings("abc123", got.code);
    try std.testing.expectEqualStrings("state 456", got.state);
}

test "parseCodeStateQuery rejects missing state" {
    try std.testing.expectError(error.InvalidOAuthInput, parseCodeStateQuery(std.testing.allocator, "code=abc123"));
}

test "listener captures callback code and state" {
    var listener = try Listener.init(std.testing.allocator, .{});
    defer listener.deinit();

    const req = "GET /callback?code=abc&state=def HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n";
    const t = try std.Thread.spawn(.{}, sendTestCallback, .{ listener.port(), req });
    defer t.join();

    var got = try listener.waitForCodeState(std.testing.allocator, 3000);
    defer got.deinit(std.testing.allocator);

    try std.testing.expectEqualStrings("abc", got.code);
    try std.testing.expectEqualStrings("def", got.state);
}

test "listener redirects browser to success url after valid callback" {
    var listener = try Listener.init(std.testing.allocator, .{
        .success_redirect_url = "https://openai.com/",
    });
    defer listener.deinit();

    const req = "GET /callback?code=abc&state=def HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n";

    const t = try std.Thread.spawn(.{}, struct {
        fn run(p: u16) void {
            std.Io.sleep(sys.io, .fromMilliseconds(20), .awake) catch return;
            const resp = sendTestCallbackReadAlloc(std.testing.allocator, p, req) catch return;
            defer std.testing.allocator.free(resp);
            std.testing.expect(std.mem.indexOf(u8, resp, "HTTP/1.1 302 Found") != null) catch return;
            std.testing.expect(std.mem.indexOf(u8, resp, "Location: https://openai.com/") != null) catch return;
        }
    }.run, .{listener.port()});
    defer t.join();

    var got = try listener.waitForCodeState(std.testing.allocator, 3000);
    defer got.deinit(std.testing.allocator);

    try std.testing.expectEqualStrings("abc", got.code);
    try std.testing.expectEqualStrings("def", got.state);
}

test "listener times out when callback is not received" {
    var listener = try Listener.init(std.testing.allocator, .{});
    defer listener.deinit();

    try std.testing.expectError(error.OAuthCallbackTimeout, listener.waitForCodeState(std.testing.allocator, 25));
}

test "listener retries on wrong path then times out" {
    var listener = try Listener.init(std.testing.allocator, .{});
    defer listener.deinit();

    const req = "GET /callbackx?code=abc&state=def HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n";
    const t = try std.Thread.spawn(.{}, sendTestCallback, .{ listener.port(), req });
    defer t.join();

    // Invalid path is retried; with no valid follow-up, overall timeout fires.
    try std.testing.expectError(error.OAuthCallbackTimeout, listener.waitForCodeState(std.testing.allocator, 200));
}

test "listener retries on missing state then times out" {
    var listener = try Listener.init(std.testing.allocator, .{});
    defer listener.deinit();

    const req = "GET /callback?code=abc HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n";
    const t = try std.Thread.spawn(.{}, sendTestCallback, .{ listener.port(), req });
    defer t.join();

    // Missing state is retried; with no valid follow-up, overall timeout fires.
    try std.testing.expectError(error.OAuthCallbackTimeout, listener.waitForCodeState(std.testing.allocator, 200));
}

test "listener retries invalid then accepts valid callback" {
    var listener = try Listener.init(std.testing.allocator, .{});
    defer listener.deinit();

    const bad_req = "GET /wrong?code=abc&state=def HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n";
    const good_req = "GET /callback?code=real&state=csrf HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n";

    // Send bad then good with a small delay between.
    const t = try std.Thread.spawn(.{}, struct {
        fn run(p: u16) void {
            // First: invalid path
            sendTestCallback(p, bad_req);
            // Second: valid callback
            sendTestCallback(p, good_req);
        }
    }.run, .{listener.port()});
    defer t.join();

    var got = try listener.waitForCodeState(std.testing.allocator, 5000);
    defer got.deinit(std.testing.allocator);

    try std.testing.expectEqualStrings("real", got.code);
    try std.testing.expectEqualStrings("csrf", got.state);
}

test "isLoopback accepts 127.x.x.x" {
    const lo = try net.IpAddress.parse("127.0.0.1", 0);
    try std.testing.expect(isLoopback(lo));
    const lo2 = try net.IpAddress.parse("127.255.0.1", 0);
    try std.testing.expect(isLoopback(lo2));
}

test "isLoopback rejects non-loopback IPv4" {
    const ext = try net.IpAddress.parse("192.168.1.1", 0);
    try std.testing.expect(!isLoopback(ext));
}

test "isLoopback accepts ::1" {
    const lo6 = try net.IpAddress.parse("::1", 0);
    try std.testing.expect(isLoopback(lo6));
}

test "isLoopback rejects non-loopback IPv6" {
    const ext6 = try net.IpAddress.parse("::2", 0);
    try std.testing.expect(!isLoopback(ext6));
}

test "listener stalled client retried then times out" {
    var listener = try Listener.init(std.testing.allocator, .{ .read_deadline_ms = 50 });
    defer listener.deinit();

    // Connect but send nothing; read deadline fires, retry loop exhausts overall timeout.
    const t = try std.Thread.spawn(.{}, struct {
        fn run(p: u16) void {
            std.Io.sleep(sys.io, .fromMilliseconds(20), .awake) catch return;
            const stream = connectLoopback(p) catch return;
            // Hold connection open without sending.
            std.Io.sleep(sys.io, .fromSeconds(1), .awake) catch return;
            stream.close(sys.io);
        }
    }.run, .{listener.port()});
    defer t.join();

    const err = listener.waitForCodeState(std.testing.allocator, 300);
    try std.testing.expectError(error.OAuthCallbackTimeout, err);
}

test "OpenRouter listener accepts code without state on random path" {
    const alloc = std.testing.allocator;
    var listener = try Listener.init(alloc, .{ .path = "/openrouter/callback" });
    defer listener.deinit();
    try std.testing.expectEqual(@as(usize, "/openrouter/callback/".len + 64), listener.path.len);
    const req = try std.fmt.allocPrint(alloc, "GET {s}?code=abc HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n", .{listener.path});
    defer alloc.free(req);
    const t = try std.Thread.spawn(.{}, sendTestCallback, .{ listener.port(), req });
    defer t.join();
    var got = try listener.waitForCodeState(alloc, 3000);
    defer got.deinit(alloc);
    try std.testing.expectEqualStrings("abc", got.code);
    try std.testing.expectEqualStrings(listener.path["/openrouter/callback/".len..], got.state);
}
