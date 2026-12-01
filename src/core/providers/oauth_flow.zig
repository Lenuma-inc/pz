//! OAuth protocol: begin/complete flows, PKCE, token exchange, refresh.
const sys = @import("pz_io");
const std = @import("std");
const builtin = @import("builtin");
const oauth_callback = @import("oauth_callback.zig");
const audit = @import("../audit.zig");
const core_time = @import("../time.zig");
const core_tls = @import("../tls.zig");
const url_codec = @import("../url.zig");
const auth = @import("auth.zig");
const auth_load = @import("auth_load.zig");

const Auth = auth.Auth;
const OAuth = auth.OAuth;
const Provider = auth.Provider;
const Hooks = auth.Hooks;
const OAuthStart = auth.OAuthStart;
const OAuthCodeInput = auth.OAuthCodeInput;

const OAuthTokenBody = auth.OAuthTokenBody;
const OAuthParam = auth.OAuthParam;
const OAuthSpec = auth.OAuthSpec;

const providerName = auth.providerName;
const emitAuthAudit = auth_load.emitAuthAudit;
const resolveHome = auth_load.resolveHome;
const saveOAuthForProviderWithHooks = auth_load.saveOAuthForProviderWithHooks;

fn deinitOAuth(alloc: std.mem.Allocator, oauth: OAuth) void {
    alloc.free(oauth.access);
    alloc.free(oauth.refresh);
    if (oauth.client_id.len > 0) alloc.free(@constCast(oauth.client_id));
    if (oauth.id_token.len > 0) alloc.free(@constCast(oauth.id_token));
    if (oauth.subject.len > 0) alloc.free(@constCast(oauth.subject));
    if (oauth.scopes.len > 0) alloc.free(@constCast(oauth.scopes));
}

fn hasEnvVar(name: [*:0]const u8) bool {
    return std.c.getenv(name) != null;
}

// ── Spec constants ─────────────────────────────────────────────────────

pub const openai_spec = OAuthSpec{
    .provider = .openai,
    .client_id = "dynamic_agent_client",
    .authorize_url = "https://auth.openai.com/api/accounts/authorize",
    .token_host = "auth.openai.com",
    .token_path = "/api/accounts/oauth/token",
    .default_redirect_uri = "http://127.0.0.1:1455/auth/callback",
    .scopes = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct",
    .local_callback_path = "/auth/callback",
    .local_redirect_host = "127.0.0.1",
    .start_action = "start openai oauth",
    .complete_action = "complete openai oauth",
    .api_key_prefix = "sk-",
    .token_body = .form_no_state,
    .resource = "https://api.openai.com/v1",
    .dynamic_client = true,
};

pub const openrouter_spec = OAuthSpec{
    .provider = .openrouter,
    .client_id = "",
    .authorize_url = "https://openrouter.ai/auth",
    .token_host = "openrouter.ai",
    .token_path = "/api/v1/auth/keys",
    .default_redirect_uri = "http://127.0.0.1/openrouter/callback",
    .scopes = "",
    .local_callback_path = "/openrouter/callback",
    .local_redirect_host = "127.0.0.1",
    .start_action = "start openrouter login",
    .complete_action = "complete openrouter login",
    .api_key_prefix = "sk-or-",
    .token_body = .json_with_state,
};

pub fn oauthSpec(provider: Provider) ?*const OAuthSpec {
    return switch (provider) {
        .openai => &openai_spec,
        .openrouter => &openrouter_spec,
    };
}

// ── Public helpers ─────────────────────────────────────────────────────

pub fn oauthLoginInfo(provider: Provider) ?auth.OAuthLoginInfo {
    const spec = oauthSpec(provider) orelse return null;
    return .{
        .callback_path = spec.local_callback_path,
        .redirect_host = spec.local_redirect_host,
        .success_redirect_url = spec.success_redirect_url,
        .start_action = spec.start_action,
        .complete_action = spec.complete_action,
    };
}

pub fn oauthCapable(provider: Provider) bool {
    return oauthSpec(provider) != null;
}

pub fn looksLikeApiKey(provider: Provider, key: []const u8) bool {
    const spec = oauthSpec(provider) orelse return false;
    return if (spec.api_key_prefix) |prefix| std.mem.startsWith(u8, key, prefix) else false;
}

// ── Begin OAuth ────────────────────────────────────────────────────────

pub fn beginOAuth(alloc: std.mem.Allocator, provider: Provider) !OAuthStart {
    const spec = oauthSpec(provider) orelse return error.UnsupportedOAuthProvider;
    return beginOAuthWithSpec(alloc, spec, spec.default_redirect_uri);
}

pub fn beginOAuthWithRedirect(
    alloc: std.mem.Allocator,
    provider: Provider,
    oauth_redirect_uri: []const u8,
) !OAuthStart {
    const spec = oauthSpec(provider) orelse return error.UnsupportedOAuthProvider;
    return beginOAuthWithSpec(alloc, spec, oauth_redirect_uri);
}

fn beginOAuthWithSpec(
    alloc: std.mem.Allocator,
    spec: *const OAuthSpec,
    oauth_redirect_uri: []const u8,
) !OAuthStart {
    const verifier = try pkceVerifier(alloc);
    errdefer alloc.free(verifier);

    const state = if (spec.provider == .openrouter) try alloc.dupe(u8, try openrouterCallbackToken(oauth_redirect_uri)) else try csrfToken(alloc);
    errdefer alloc.free(state);
    const nonce: []u8 = if (spec.provider == .openai) try csrfToken(alloc) else @constCast("");
    errdefer if (spec.provider == .openai) alloc.free(nonce);
    const client_id = if (spec.provider != .openai) "" else if (builtin.is_test)
        try alloc.dupe(u8, spec.client_id)
    else
        (try auth_load.getOpenAIClientId(alloc, .{})) orelse try alloc.dupe(u8, "dynamic_agent_client");
    errdefer if (spec.provider == .openai) alloc.free(@constCast(client_id));
    const host_id = if (spec.provider != .openai) "" else if (builtin.is_test)
        "urn:uuid:4bb1e6f4-2c94-47cb-a9d0-0aa9e9bbf77c"
    else
        try auth_load.getOrCreateChatGPTHostId(alloc, .{});
    defer if (spec.provider == .openai and !builtin.is_test) alloc.free(@constCast(host_id));

    const challenge = try pkceChallenge(alloc, verifier);
    defer alloc.free(challenge);

    var query = std.ArrayList(u8).empty;
    defer query.deinit(alloc);

    for (spec.extra_authorize) |extra| {
        try appendQueryParam(alloc, &query, extra.key, extra.value);
    }
    if (spec.provider == .openrouter) {
        try appendQueryParam(alloc, &query, "callback_url", oauth_redirect_uri);
    } else {
        try appendQueryParam(alloc, &query, "client_id", client_id);
        if (std.mem.eql(u8, client_id, "dynamic_agent_client")) try appendQueryParam(alloc, &query, "agent_name_hint", "pz");
        try appendQueryParam(alloc, &query, "response_type", "code");
        try appendQueryParam(alloc, &query, "redirect_uri", oauth_redirect_uri);
        try appendQueryParam(alloc, &query, "scope", spec.scopes);
        if (spec.resource) |resource| try appendQueryParam(alloc, &query, "resource", resource);
        if (spec.provider == .openai) {
            try appendQueryParam(alloc, &query, "nonce", nonce);
            try appendQueryParam(alloc, &query, "ext_agent_host_id", host_id);
        }
    }
    try appendQueryParam(alloc, &query, "code_challenge", challenge);
    try appendQueryParam(alloc, &query, "code_challenge_method", "S256");
    if (spec.provider != .openrouter) try appendQueryParam(alloc, &query, "state", state);

    const url = try std.fmt.allocPrint(alloc, "{s}?{s}", .{ spec.authorize_url, query.items });
    errdefer alloc.free(url);

    return .{
        .url = url,
        .state = state,
        .verifier = verifier,
        .nonce = nonce,
        .client_id = client_id,
    };
}

// ── Complete OAuth ─────────────────────────────────────────────────────

pub fn completeOAuth(alloc: std.mem.Allocator, provider: Provider, input: []const u8, verifier: []const u8, nonce: []const u8, expected_client_id: []const u8) !void {
    return completeOAuthWithHooks(alloc, provider, input, verifier, nonce, expected_client_id, .{});
}

pub fn completeOAuthWithHooks(alloc: std.mem.Allocator, provider: Provider, input: []const u8, verifier: []const u8, nonce: []const u8, expected_client_id: []const u8, hooks: Hooks) !void {
    const spec = oauthSpec(provider) orelse return error.UnsupportedOAuthProvider;
    if (verifier.len == 0) return error.MissingOAuthVerifier;
    emitAuthAudit(alloc, hooks, 1, provider, "login", "oauth", .ok, .info, .{ .text = "oauth login start", .vis = .@"pub" }) catch |err| {
        if (provider == .openai) std.debug.print("[pz auth] OAuth start audit failed: {s}\n", .{@errorName(err)});
        return err;
    };

    var parsed = try parseOAuthInputWithState(alloc, input, provider != .openrouter);
    defer parsed.deinit(alloc);

    const state = parsed.state orelse if (provider == .openrouter) "" else return error.MissingOAuthState;
    if (state.len == 0 and provider != .openrouter) return error.MissingOAuthState;
    const oauth_redirect_uri = parsed.redirect_uri orelse spec.default_redirect_uri;

    // Verifier must be the separately-stored PKCE verifier, never derived from state.
    const client_id = parsed.client_id orelse if (provider == .openai and expected_client_id.len > 0 and !std.mem.eql(u8, expected_client_id, "dynamic_agent_client")) expected_client_id else if (provider == .openai) return error.MissingOAuthClientId else spec.client_id;
    if (provider == .openai and expected_client_id.len > 0 and !std.mem.eql(u8, expected_client_id, "dynamic_agent_client") and !std.mem.eql(u8, client_id, expected_client_id)) return error.OAuthClientIdMismatch;
    var oauth = hooks.exchange_code(alloc, spec, parsed.code, state, oauth_redirect_uri, verifier, client_id, nonce, hooks) catch |err| {
        if (provider == .openai) std.debug.print("[pz auth] OAuth token exchange failed: {s}\n", .{@errorName(err)});
        try emitAuthAudit(alloc, hooks, 2, provider, "login", "oauth", .fail, .err, .{ .text = @errorName(err), .vis = .mask });
        return err;
    };
    oauth.client_id = alloc.dupe(u8, client_id) catch |err| {
        deinitOAuth(alloc, oauth);
        return err;
    };
    defer deinitOAuth(alloc, oauth);
    persistLogin(alloc, provider, oauth, hooks) catch |err| {
        if (provider == .openai) std.debug.print("[pz auth] OAuth credential persistence failed: {s}\n", .{@errorName(err)});
        try emitAuthAudit(alloc, hooks, 2, provider, "login", "oauth", .fail, .err, .{ .text = @errorName(err), .vis = .mask });
        return err;
    };
    try emitAuthAudit(alloc, hooks, 2, provider, "login", "oauth", .ok, .notice, .{ .text = "oauth login complete", .vis = .@"pub" });
}

pub fn completeOAuthFromLocalCallback(
    alloc: std.mem.Allocator,
    provider: Provider,
    callback: oauth_callback.CodeState,
    oauth_redirect_uri: []const u8,
    expected_state: []const u8,
    verifier: []const u8,
    nonce: []const u8,
    expected_client_id: []const u8,
) !void {
    return completeOAuthFromLocalCallbackWithHooks(alloc, provider, callback, oauth_redirect_uri, expected_state, verifier, nonce, expected_client_id, .{});
}

pub fn completeOAuthFromLocalCallbackWithHooks(
    alloc: std.mem.Allocator,
    provider: Provider,
    callback: oauth_callback.CodeState,
    oauth_redirect_uri: []const u8,
    expected_state: []const u8,
    verifier: []const u8,
    nonce: []const u8,
    expected_client_id: []const u8,
    hooks: Hooks,
) !void {
    const spec = oauthSpec(provider) orelse return error.UnsupportedOAuthProvider;
    if (verifier.len == 0) return error.MissingOAuthVerifier;
    if (provider == .openrouter and !std.mem.eql(u8, try openrouterCallbackToken(oauth_redirect_uri), expected_state)) return error.OAuthStateMismatch;
    if (!std.mem.eql(u8, callback.state, expected_state)) return error.OAuthStateMismatch;
    if (provider == .openai and callback.client_id == null and (expected_client_id.len == 0 or std.mem.eql(u8, expected_client_id, "dynamic_agent_client"))) return error.MissingOAuthClientId;
    const client_id = callback.client_id orelse expected_client_id;
    if (provider == .openai and callback.client_id != null and expected_client_id.len > 0 and !std.mem.eql(u8, expected_client_id, "dynamic_agent_client") and !std.mem.eql(u8, client_id, expected_client_id)) return error.OAuthClientIdMismatch;
    emitAuthAudit(alloc, hooks, 1, provider, "login", "oauth", .ok, .info, .{ .text = "oauth login start", .vis = .@"pub" }) catch |err| {
        if (provider == .openai) std.debug.print("[pz auth] OAuth start audit failed: {s}\n", .{@errorName(err)});
        return err;
    };

    var oauth = hooks.exchange_code(
        alloc,
        spec,
        callback.code,
        callback.state,
        oauth_redirect_uri,
        verifier,
        if (provider == .openai) client_id else spec.client_id,
        nonce,
        hooks,
    ) catch |err| {
        if (provider == .openai) std.debug.print("[pz auth] OAuth token exchange failed: {s}\n", .{@errorName(err)});
        try emitAuthAudit(alloc, hooks, 2, provider, "login", "oauth", .fail, .err, .{ .text = @errorName(err), .vis = .mask });
        return err;
    };
    oauth.client_id = alloc.dupe(u8, if (provider == .openai) client_id else spec.client_id) catch |err| {
        if (provider == .openai) std.debug.print("[pz auth] OAuth metadata allocation failed: {s}\n", .{@errorName(err)});
        deinitOAuth(alloc, oauth);
        return err;
    };
    defer deinitOAuth(alloc, oauth);
    persistLogin(alloc, provider, oauth, hooks) catch |err| {
        if (provider == .openai) std.debug.print("[pz auth] OAuth credential persistence failed: {s}\n", .{@errorName(err)});
        try emitAuthAudit(alloc, hooks, 2, provider, "login", "oauth", .fail, .err, .{ .text = @errorName(err), .vis = .mask });
        return err;
    };
    emitAuthAudit(alloc, hooks, 2, provider, "login", "oauth", .ok, .notice, .{ .text = "oauth login complete", .vis = .@"pub" }) catch |err| {
        if (provider == .openai) std.debug.print("[pz auth] OAuth completion audit failed: {s}\n", .{@errorName(err)});
        return err;
    };
}

fn openrouterCallbackToken(uri: []const u8) ![]const u8 {
    const parsed = try std.Uri.parse(uri);
    if (!std.mem.eql(u8, parsed.scheme, "http") or parsed.host == null or
        !std.mem.eql(u8, parsed.host.?.percent_encoded, "127.0.0.1")) return error.InvalidOAuthRedirect;
    const path = parsed.path.percent_encoded;
    const prefix = "/openrouter/callback/";
    if (!std.mem.startsWith(u8, path, prefix) or path.len != prefix.len + 64) return error.InvalidOAuthRedirect;
    for (path[prefix.len..]) |c| if (!std.ascii.isHex(c)) return error.InvalidOAuthRedirect;
    return path[prefix.len..];
}

fn persistLogin(alloc: std.mem.Allocator, provider: Provider, oauth: OAuth, hooks: Hooks) !void {
    if (provider == .openrouter) return auth_load.saveApiKeyWithHooks(alloc, provider, oauth.access, hooks);
    return saveOAuthForProviderWithHooks(alloc, provider, oauth, hooks);
}

pub fn parseOAuthInput(alloc: std.mem.Allocator, input: []const u8) !OAuthCodeInput {
    return parseOAuthInputWithState(alloc, input, true);
}

fn parseOAuthInputWithState(alloc: std.mem.Allocator, input: []const u8, require_state: bool) !OAuthCodeInput {
    const trimmed = std.mem.trim(u8, input, " \t\r\n");
    if (trimmed.len == 0) return error.InvalidOAuthInput;

    if (std.mem.indexOf(u8, trimmed, "code=") != null) {
        const q_start = std.mem.indexOfScalar(u8, trimmed, '?');
        const query = if (q_start) |i| blk: {
            const hash_start = std.mem.indexOfScalarPos(u8, trimmed, i + 1, '#') orelse trimmed.len;
            break :blk trimmed[i + 1 .. hash_start];
        } else trimmed;

        var parsed = try oauth_callback.parseCodeQuery(alloc, query, require_state);
        errdefer parsed.deinit(alloc);

        const redirect_out = if (q_start) |i| blk: {
            const redirect_source = trimmed[0..i];
            if (std.mem.startsWith(u8, redirect_source, "http://") or std.mem.startsWith(u8, redirect_source, "https://")) {
                break :blk try alloc.dupe(u8, redirect_source);
            }
            break :blk null;
        } else null;
        errdefer if (redirect_out) |u| alloc.free(u);

        return .{
            .code = parsed.code,
            .state = parsed.state,
            .redirect_uri = redirect_out,
            .client_id = parsed.client_id,
        };
    }

    if (std.mem.indexOfScalar(u8, trimmed, '#')) |i| {
        const code_in = std.mem.trim(u8, trimmed[0..i], " \t");
        const state_in = std.mem.trim(u8, trimmed[i + 1 ..], " \t");
        if (code_in.len == 0 or state_in.len == 0) return error.InvalidOAuthInput;
        return .{
            .code = try decodeQueryValue(alloc, code_in),
            .state = try decodeQueryValue(alloc, state_in),
            .redirect_uri = null,
            .client_id = null,
        };
    }

    return .{
        .code = try decodeQueryValue(alloc, trimmed),
        .state = null,
        .redirect_uri = null,
        .client_id = null,
    };
}

// ── Browser launch ─────────────────────────────────────────────────────

/// Launch URL in the user's default browser.
/// Uses absolute paths to avoid PATH-resolved shellout attacks.
pub fn openBrowser(alloc: std.mem.Allocator, url: []const u8) !void {
    _ = alloc;
    if (builtin.is_test) return error.UnsupportedPlatform;
    if (hasEnvVar("PZ_DISABLE_BROWSER_OPEN")) return error.UnsupportedPlatform;

    const argv: []const []const u8 = switch (builtin.os.tag) {
        .macos => &.{ "/usr/bin/open", url },
        .linux => blk: {
            const candidates = [_][]const u8{
                "/usr/bin/xdg-open",
                "/usr/local/bin/xdg-open",
            };
            const io = sys.io;
            for (candidates) |path| {
                if (std.Io.Dir.cwd().access(io, path, .{})) |_| {
                    break :blk @as([]const []const u8, &.{ path, url });
                } else |_| {}
            }
            return error.BrowserOpenFailed;
        },
        else => return error.UnsupportedPlatform,
    };

    var child = std.process.spawn(sys.io, .{
        .argv = argv,
        .stdin = .ignore,
        .stdout = .ignore,
        .stderr = .ignore,
    }) catch return error.BrowserOpenFailed;

    switch (child.wait(sys.io) catch return error.BrowserOpenFailed) {
        .exited => |code| {
            if (code != 0) return error.BrowserOpenFailed;
        },
        else => return error.BrowserOpenFailed,
    }
}

// ── Refresh ────────────────────────────────────────────────────────────

/// Refresh an expired OAuth token. Returns new OAuth credentials and saves to disk.
pub fn refreshOAuth(alloc: std.mem.Allocator, old: OAuth) !OAuth {
    return refreshOAuthForProvider(alloc, .openai, old);
}

/// Refresh an expired OAuth token for a specific provider.
pub fn refreshOAuthForProvider(alloc: std.mem.Allocator, provider: Provider, old: OAuth) !OAuth {
    return refreshOAuthForProviderWithHooks(alloc, provider, old, .{});
}

pub fn refreshOAuthForProviderWithHooks(alloc: std.mem.Allocator, provider: Provider, old: OAuth, hooks: Hooks) !OAuth {
    try emitAuthAudit(alloc, hooks, 1, provider, "refresh", "oauth", .ok, .info, .{ .text = "oauth refresh start", .vis = .@"pub" });
    const new_oauth = hooks.refresh_fetch(alloc, provider, old, hooks) catch |err| {
        try emitAuthAudit(alloc, hooks, 2, provider, "refresh", "oauth", .fail, .err, .{ .text = @errorName(err), .vis = .mask });
        return err;
    };
    errdefer {
        deinitOAuth(alloc, new_oauth);
    }
    saveOAuthForProviderWithHooks(alloc, provider, new_oauth, hooks) catch |err| {
        try emitAuthAudit(alloc, hooks, 2, provider, "refresh", "oauth", .fail, .err, .{ .text = @errorName(err), .vis = .mask });
        return err;
    };
    try emitAuthAudit(alloc, hooks, 2, provider, "refresh", "oauth", .ok, .notice, .{ .text = "oauth refresh complete", .vis = .@"pub" });
    return new_oauth;
}

pub fn fetchRefreshedOAuthForProvider(alloc: std.mem.Allocator, provider: Provider, old: OAuth, hooks: Hooks) !OAuth {
    const spec = oauthSpec(provider) orelse return error.UnsupportedOAuthProvider;
    if (provider == .openai and old.client_id.len == 0) return error.OpenAIReauthenticationRequired;

    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const ar = arena.allocator();

    const req_body = try buildRefreshReqBody(ar, spec, old.refresh, old.client_id);

    var http = try initHttpClient(ar, hooks.ca_file);
    defer http.deinit();

    const uri = std.Uri{
        .scheme = "https",
        .host = .{ .raw = spec.token_host },
        .path = .{ .raw = spec.token_path },
    };

    var headers: [2]std.http.Header = undefined;
    var header_len: usize = 0;
    headers[header_len] = .{ .name = "Content-Type", .value = req_body.content_type };
    header_len += 1;
    if (spec.token_accept) |accept| {
        headers[header_len] = .{ .name = "Accept", .value = accept };
        header_len += 1;
    }

    var send_buf: [1024]u8 = undefined;
    var req = try http.request(.POST, uri, .{
        .extra_headers = headers[0..header_len],
        .keep_alive = false,
    });
    defer req.deinit();

    if (req.connection) |conn| try setSocketDeadlines(conn);

    req.transfer_encoding = .{ .content_length = req_body.body.len };
    var bw = try req.sendBodyUnflushed(&send_buf);
    try bw.writer.writeAll(req_body.body);
    try bw.end();
    try req.connection.?.flush();

    var redir_buf: [0]u8 = .{};
    var resp = try req.receiveHead(&redir_buf);

    var transfer_buf: [16384]u8 = undefined;
    var decomp: std.http.Decompress = undefined;
    var decomp_buf: [std.compress.flate.max_window_len]u8 = undefined;
    const rdr = resp.readerDecompressing(&transfer_buf, &decomp, &decomp_buf);
    const resp_body = try rdr.allocRemaining(ar, .limited(65536));

    if (resp.head.status != .ok) {
        if (isInvalidGrant(resp_body)) return error.RefreshInvalidGrant;
        return error.RefreshFailed;
    }

    var new_oauth = try parseOAuthTokenResponse(alloc, ar, resp_body, error.RefreshFailed);
    errdefer deinitOAuth(alloc, new_oauth);
    if (new_oauth.id_token.len == 0) {
        alloc.free(new_oauth.id_token);
        new_oauth.id_token = try alloc.dupe(u8, old.id_token);
    }
    if (new_oauth.scopes.len == 0) {
        alloc.free(new_oauth.scopes);
        new_oauth.scopes = try alloc.dupe(u8, old.scopes);
    }
    if (provider == .openai and !hasScope(new_oauth.scopes, "chatgpt.tokens.use.direct")) {
        return error.ChatGPTPlanPermissionMissing;
    }
    new_oauth.client_id = try alloc.dupe(u8, old.client_id);
    new_oauth.subject = try alloc.dupe(u8, old.subject);
    return new_oauth;
}

// ── PKCE helpers ───────────────────────────────────────────────────────

fn pkceVerifier(alloc: std.mem.Allocator) ![]u8 {
    var raw: [32]u8 = undefined;
    try sys.io.randomSecure(&raw);
    const enc_len = std.base64.url_safe_no_pad.Encoder.calcSize(raw.len);
    const out = try alloc.alloc(u8, enc_len);
    _ = std.base64.url_safe_no_pad.Encoder.encode(out, &raw);
    return out;
}

/// Independent CSRF token for OAuth state parameter (not reusing PKCE verifier).
fn csrfToken(alloc: std.mem.Allocator) ![]u8 {
    var raw: [32]u8 = undefined;
    try sys.io.randomSecure(&raw);
    const enc_len = std.base64.url_safe_no_pad.Encoder.calcSize(raw.len);
    const out = try alloc.alloc(u8, enc_len);
    _ = std.base64.url_safe_no_pad.Encoder.encode(out, &raw);
    return out;
}

fn pkceChallenge(alloc: std.mem.Allocator, verifier: []const u8) ![]u8 {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(verifier, &digest, .{});
    const enc_len = std.base64.url_safe_no_pad.Encoder.calcSize(digest.len);
    const out = try alloc.alloc(u8, enc_len);
    _ = std.base64.url_safe_no_pad.Encoder.encode(out, &digest);
    return out;
}

// ── URL encoding helpers ───────────────────────────────────────────────

fn encodeQueryComponentAlloc(alloc: std.mem.Allocator, raw: []const u8) ![]u8 {
    return url_codec.encodeComponentAlloc(alloc, raw, true);
}

fn appendQueryParam(alloc: std.mem.Allocator, out: *std.ArrayList(u8), key: []const u8, value: []const u8) !void {
    if (out.items.len > 0) try out.append(alloc, '&');
    try out.appendSlice(alloc, key);
    try out.append(alloc, '=');
    const enc = try encodeQueryComponentAlloc(alloc, value);
    defer alloc.free(enc);
    try out.appendSlice(alloc, enc);
}

fn encodeFormComponentAlloc(alloc: std.mem.Allocator, raw: []const u8) ![]u8 {
    return url_codec.encodeComponentAlloc(alloc, raw, true);
}

const decodeQueryValue = url_codec.decodeQueryValue;

// ── Token request building ─────────────────────────────────────────────

const TokenReq = struct {
    content_type: []const u8,
    body: []const u8,
};

fn tokenReqContentType(spec: *const OAuthSpec) []const u8 {
    return switch (spec.token_body) {
        .json_with_state => "application/json",
        .form_no_state, .form_with_state => "application/x-www-form-urlencoded",
    };
}

fn buildTokenReqBody(
    ar: std.mem.Allocator,
    spec: *const OAuthSpec,
    code: []const u8,
    state: []const u8,
    oauth_redirect_uri: []const u8,
    verifier: []const u8,
    client_id: []const u8,
) !TokenReq {
    if (spec.provider == .openrouter) return .{
        .content_type = "application/json",
        .body = try std.json.Stringify.valueAlloc(ar, .{ .code = code, .code_verifier = verifier, .code_challenge_method = "S256" }, .{}),
    };
    return switch (spec.token_body) {
        .json_with_state => blk: {
            const Body = struct {
                grant_type: []const u8,
                code: []const u8,
                redirect_uri: []const u8,
                client_id: []const u8,
                code_verifier: []const u8,
                state: []const u8,
            };
            break :blk .{
                .content_type = tokenReqContentType(spec),
            .body = try std.json.Stringify.valueAlloc(ar, Body{
                    .grant_type = "authorization_code",
                    .code = code,
                    .redirect_uri = oauth_redirect_uri,
                    .client_id = client_id,
                    .code_verifier = verifier,
                    .state = state,
                }, .{}),
            };
        },
        .form_no_state => blk: {
            const code_enc = try encodeFormComponentAlloc(ar, code);
            const verifier_enc = try encodeFormComponentAlloc(ar, verifier);
            const redirect_enc = try encodeFormComponentAlloc(ar, oauth_redirect_uri);
            const client_enc = try encodeFormComponentAlloc(ar, client_id);
            const resource_part = if (spec.resource) |resource| try std.fmt.allocPrint(ar, "&resource={s}", .{resource}) else "";
            break :blk .{
                .content_type = tokenReqContentType(spec),
                .body = try std.fmt.allocPrint(
                    ar,
                    "grant_type=authorization_code&client_id={s}&code={s}&code_verifier={s}&redirect_uri={s}{s}",
                    .{ client_enc, code_enc, verifier_enc, redirect_enc, resource_part },
                ),
            };
        },
        .form_with_state => blk: {
            const code_enc = try encodeFormComponentAlloc(ar, code);
            const state_enc = try encodeFormComponentAlloc(ar, state);
            const verifier_enc = try encodeFormComponentAlloc(ar, verifier);
            const redirect_enc = try encodeFormComponentAlloc(ar, oauth_redirect_uri);
            break :blk .{
                .content_type = tokenReqContentType(spec),
                .body = try std.fmt.allocPrint(
                    ar,
                    "grant_type=authorization_code&client_id={s}&code={s}&state={s}&code_verifier={s}&redirect_uri={s}",
                    .{ client_id, code_enc, state_enc, verifier_enc, redirect_enc },
                ),
            };
        },
    };
}

fn buildRefreshReqBody(
    ar: std.mem.Allocator,
    spec: *const OAuthSpec,
    refresh_token: []const u8,
    client_id: []const u8,
) !TokenReq {
    return switch (spec.token_body) {
        .json_with_state => blk: {
            if (spec.refresh_scope) |scope| {
                const Body = struct {
                    grant_type: []const u8,
                    refresh_token: []const u8,
                    client_id: []const u8,
                    scope: []const u8,
                };
                break :blk .{
                    .content_type = tokenReqContentType(spec),
                    .body = try std.json.Stringify.valueAlloc(ar, Body{
                        .grant_type = "refresh_token",
                        .refresh_token = refresh_token,
                        .client_id = if (client_id.len > 0) client_id else spec.client_id,
                        .scope = scope,
                    }, .{}),
                };
            }
            const Body = struct {
                grant_type: []const u8,
                refresh_token: []const u8,
                client_id: []const u8,
            };
            break :blk .{
                .content_type = tokenReqContentType(spec),
                .body = try std.json.Stringify.valueAlloc(ar, Body{
                    .grant_type = "refresh_token",
                    .refresh_token = refresh_token,
                    .client_id = if (client_id.len > 0) client_id else spec.client_id,
                }, .{}),
            };
        },
        .form_no_state, .form_with_state => blk: {
            const refresh_enc = try encodeFormComponentAlloc(ar, refresh_token);
            const client_enc = try encodeFormComponentAlloc(ar, if (client_id.len > 0) client_id else spec.client_id);
            const resource_part = if (spec.resource) |resource| try std.fmt.allocPrint(ar, "&resource={s}", .{resource}) else "";
            break :blk .{
                .content_type = tokenReqContentType(spec),
                .body = try std.fmt.allocPrint(
                    ar,
                    "grant_type=refresh_token&client_id={s}&refresh_token={s}{s}",
                    .{ client_enc, refresh_enc, resource_part },
                ),
            };
        },
    };
}

fn parseOAuthTokenResponse(
    alloc: std.mem.Allocator,
    ar: std.mem.Allocator,
    resp_body: []const u8,
    parse_err: anyerror,
) !OAuth {
    const parsed = std.json.parseFromSlice(struct {
        access_token: []const u8,
        refresh_token: []const u8,
        expires_in: i64,
        id_token: ?[]const u8 = null,
        scope: ?[]const u8 = null,
        token_type: []const u8,
    }, ar, resp_body, .{
        .allocate = .alloc_always,
        .ignore_unknown_fields = true,
    }) catch return parse_err;
    if (!std.ascii.eqlIgnoreCase(parsed.value.token_type, "Bearer")) return parse_err;
    if (parsed.value.access_token.len == 0 or parsed.value.refresh_token.len == 0 or parsed.value.expires_in <= 0) return parse_err;

    const now_ms = core_time.milliTimestamp();
    const expires = now_ms + parsed.value.expires_in * 1000 - 5 * 60 * 1000;

    const access = try alloc.dupe(u8, parsed.value.access_token);
    errdefer alloc.free(access);
    const refresh = try alloc.dupe(u8, parsed.value.refresh_token);
    errdefer alloc.free(refresh);
    const id_token = if (parsed.value.id_token) |v| try alloc.dupe(u8, v) else try alloc.dupe(u8, "");
    errdefer alloc.free(id_token);
    const scopes = if (parsed.value.scope) |v| try alloc.dupe(u8, v) else try alloc.dupe(u8, "");
    errdefer alloc.free(scopes);

    return .{
        .access = access,
        .refresh = refresh,
        .expires = expires,
        .id_token = id_token,
        .scopes = scopes,
    };
}

pub fn exchangeAuthorizationCode(
    alloc: std.mem.Allocator,
    spec: *const OAuthSpec,
    code: []const u8,
    state: []const u8,
    oauth_redirect_uri: []const u8,
    verifier: []const u8,
    client_id: []const u8,
    nonce: []const u8,
    hooks: Hooks,
) !OAuth {
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const ar = arena.allocator();

    const token_req = try buildTokenReqBody(ar, spec, code, state, oauth_redirect_uri, verifier, client_id);

    var http = try initHttpClient(ar, hooks.ca_file);
    defer http.deinit();

    const uri = std.Uri{
        .scheme = "https",
        .host = .{ .raw = spec.token_host },
        .path = .{ .raw = spec.token_path },
    };

    var headers: [2]std.http.Header = undefined;
    var header_len: usize = 0;
    headers[header_len] = .{ .name = "Content-Type", .value = token_req.content_type };
    header_len += 1;
    if (spec.token_accept) |accept| {
        headers[header_len] = .{ .name = "Accept", .value = accept };
        header_len += 1;
    }

    var send_buf: [1024]u8 = undefined;
    var req = try http.request(.POST, uri, .{
        .extra_headers = headers[0..header_len],
        .keep_alive = false,
    });
    defer req.deinit();

    if (req.connection) |conn| try setSocketDeadlines(conn);

    req.transfer_encoding = .{ .content_length = token_req.body.len };
    var bw = try req.sendBodyUnflushed(&send_buf);
    try bw.writer.writeAll(token_req.body);
    try bw.end();
    try req.connection.?.flush();

    var redir_buf: [0]u8 = .{};
    var resp = try req.receiveHead(&redir_buf);

    var transfer_buf: [16384]u8 = undefined;
    var decomp: std.http.Decompress = undefined;
    var decomp_buf: [std.compress.flate.max_window_len]u8 = undefined;
    const rdr = resp.readerDecompressing(&transfer_buf, &decomp, &decomp_buf);
    const resp_body = try rdr.allocRemaining(ar, .limited(65536));

    if (resp.head.status != .ok) {
        if (isInvalidGrant(resp_body)) return error.RefreshInvalidGrant;
        return error.TokenExchangeFailed;
    }

    if (spec.provider == .openrouter) {
        const parsed = std.json.parseFromSlice(struct { key: []const u8 }, ar, resp_body, .{ .ignore_unknown_fields = true }) catch return error.TokenExchangeFailed;
        if (parsed.value.key.len == 0) return error.TokenExchangeFailed;
        const access = try alloc.dupe(u8, parsed.value.key);
        errdefer alloc.free(access);
        return .{ .access = access, .refresh = try alloc.dupe(u8, ""), .expires = std.math.maxInt(i64) };
    }
    const oauth = try parseOAuthTokenResponse(alloc, ar, resp_body, error.TokenExchangeFailed);
    if (!hasScope(oauth.scopes, "chatgpt.tokens.use.direct") or oauth.id_token.len == 0 or !jwtHasNonce(ar, oauth.id_token, nonce)) {
        alloc.free(oauth.access);
        alloc.free(oauth.refresh);
        alloc.free(oauth.id_token);
        alloc.free(oauth.scopes);
        return error.ChatGPTPlanPermissionMissing;
    }
    return oauth;
}

/// Parse the OIDC nonce claim before saving credentials. The API server still
/// validates the access token; this check prevents a code/token mix-up locally.
fn jwtHasNonce(ar: std.mem.Allocator, token: []const u8, expected: []const u8) bool {
    if (expected.len == 0) return false;
    var parts = std.mem.splitScalar(u8, token, '.');
    _ = parts.next() orelse return false;
    const payload = parts.next() orelse return false;
    if (parts.next() == null or parts.next() != null) return false;
    const decoder = std.base64.url_safe_no_pad.Decoder;
    const size = decoder.calcSizeForSlice(payload) catch return false;
    const bytes = ar.alloc(u8, size) catch return false;
    decoder.decode(bytes, payload) catch return false;
    const claims = std.json.parseFromSlice(struct { nonce: []const u8 }, ar, bytes, .{ .ignore_unknown_fields = true }) catch return false;
    return std.mem.eql(u8, claims.value.nonce, expected);
}

// ── HTTP helpers ───────────────────────────────────────────────────────

/// Bounded deadline for auth HTTP requests (send + receive), in seconds.
const auth_http_deadline_s = 30;

pub fn initHttpClient(alloc: std.mem.Allocator, ca_file: ?[]const u8) !std.http.Client {
    var http = std.http.Client{
        .allocator = alloc,
        .io = sys.io,
    };
    errdefer http.deinit();
    try core_tls.applyCaFile(&http, alloc, ca_file);
    return http;
}

/// Apply SO_SNDTIMEO and SO_RCVTIMEO to the underlying socket so auth
/// HTTP requests cannot hang indefinitely.
pub fn setSocketDeadlines(conn: *std.http.Client.Connection) !void {
    const fd = conn.stream_writer.stream.socket.handle;
    const tv = std.posix.timeval{ .sec = auth_http_deadline_s, .usec = 0 };
    const tv_bytes: []const u8 = std.mem.asBytes(&tv);
    try std.posix.setsockopt(fd, std.posix.SOL.SOCKET, std.c.SO.SNDTIMEO, tv_bytes);
    try std.posix.setsockopt(fd, std.posix.SOL.SOCKET, std.c.SO.RCVTIMEO, tv_bytes);
}

// ── Error extraction ───────────────────────────────────────────────────

/// Extract human-readable error from refresh response body.
fn extractRefreshErr(ar: std.mem.Allocator, body: []const u8, status: u16) []const u8 {
    // Try JSON parse for "error" or "error_description" field
    if (std.json.parseFromSlice(std.json.Value, ar, body, .{ .allocate = .alloc_always })) |parsed| {
        const obj = switch (parsed.value) {
            .object => |o| o,
            else => return truncBody(body, status, ar),
        };
        // Prefer error_description, fall back to error
        if (strGet(obj, "error_description")) |desc| {
            return std.fmt.allocPrint(ar, "{d} {s}", .{ status, desc }) catch truncBody(body, status, ar);
        }
        if (strGet(obj, "error")) |err_val| {
            return std.fmt.allocPrint(ar, "{d} {s}", .{ status, err_val }) catch truncBody(body, status, ar);
        }
        return truncBody(body, status, ar);
    } else |_| {
        return truncBody(body, status, ar);
    }
}

fn strGet(map: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const val = map.get(key) orelse return null;
    return switch (val) {
        .string => |s| s,
        else => null,
    };
}

/// Truncate body to first 200 bytes and prepend HTTP status.
fn truncBody(body: []const u8, status: u16, ar: std.mem.Allocator) []const u8 {
    const trunc = body[0..@min(body.len, 200)];
    return std.fmt.allocPrint(ar, "{d} {s}", .{ status, trunc }) catch "refresh failed";
}

/// Check if the response body indicates an invalid_grant error.
fn isInvalidGrant(body: []const u8) bool {
    // Fast substring check — works for both JSON and form error bodies
    return std.mem.indexOf(u8, body, "invalid_grant") != null;
}

fn hasScope(scope_list: []const u8, wanted: []const u8) bool {
    var it = std.mem.tokenizeScalar(u8, scope_list, ' ');
    while (it.next()) |scope| if (std.mem.eql(u8, scope, wanted)) return true;
    return false;
}

// ── Tests ──────────────────────────────────────────────────────────────

const AuditRows = struct {
    emitter: audit.Emitter = .{ .vt = &audit.Emitter.Bind(@This(), emitAudit).vt },
    rows: std.ArrayListUnmanaged([]u8) = .empty,

    fn deinit(self: *@This(), alloc: std.mem.Allocator) void {
        for (self.rows.items) |row| alloc.free(row);
        self.rows.deinit(alloc);
    }

    fn emitAudit(self: *@This(), alloc: std.mem.Allocator, ent: audit.Entry) !void {
        const raw = try audit.encodeAlloc(alloc, ent);
        try self.rows.append(alloc, raw);
    }
};

test "beginOAuthWithRedirect starts Sign in with ChatGPT using PKCE" {
    var flow = try beginOAuthWithRedirect(std.testing.allocator, .openai, "http://127.0.0.1:54321/auth/callback");
    defer flow.deinit(std.testing.allocator);

    try std.testing.expect(std.mem.startsWith(u8, flow.url, "https://auth.openai.com/api/accounts/authorize?"));
    try std.testing.expect(std.mem.indexOf(u8, flow.url, "client_id=dynamic_agent_client") != null);
    try std.testing.expect(std.mem.indexOf(u8, flow.url, "redirect_uri=http%3A%2F%2F127.0.0.1%3A54321%2Fauth%2Fcallback") != null);
    try std.testing.expect(std.mem.indexOf(u8, flow.url, "chatgpt.tokens.use.direct") != null);
    try std.testing.expect(std.mem.indexOf(u8, flow.url, "code_challenge_method=S256") != null);
    try std.testing.expect(std.mem.indexOf(u8, flow.url, "nonce=") != null);
    try std.testing.expect(std.mem.indexOf(u8, flow.url, "ext_agent_host_id=urn%3Auuid%3A") != null);
}

test "parseOAuthInput supports code#state" {
    const OhSnap = @import("ohsnap");
    const oh = OhSnap.default;
    var parsed = try parseOAuthInput(std.testing.allocator, "abc123#state456");
    defer parsed.deinit(std.testing.allocator);

    try oh.snap(@src(),
        \\core.providers.auth.OAuthCodeInput
        \\  .code: []u8
        \\    "abc123"
        \\  .state: ?[]u8
        \\    "state456"
        \\  .redirect_uri: ?[]u8
        \\    null
    ).expectEqual(parsed);
}

test "parseOAuthInput supports callback URL query params" {
    const OhSnap = @import("ohsnap");
    const oh = OhSnap.default;
    const input = "http://localhost:64915/callback?code=abc123&state=state%20456";
    var parsed = try parseOAuthInput(std.testing.allocator, input);
    defer parsed.deinit(std.testing.allocator);

    try oh.snap(@src(),
        \\core.providers.auth.OAuthCodeInput
        \\  .code: []u8
        \\    "abc123"
        \\  .state: ?[]u8
        \\    "state 456"
        \\  .redirect_uri: ?[]u8
        \\    "http://localhost:64915/callback"
    ).expectEqual(parsed);
}

test "parseOAuthInput decodes escaped callback code and state" {
    const OhSnap = @import("ohsnap");
    const oh = OhSnap.default;
    const input = "http://127.0.0.1:1455/auth/callback?code=ab%2Bcd%2Fef&state=st%2B1%2F2";
    var parsed = try parseOAuthInput(std.testing.allocator, input);
    defer parsed.deinit(std.testing.allocator);

    try oh.snap(@src(),
        \\core.providers.auth.OAuthCodeInput
        \\  .code: []u8
        \\    "ab+cd/ef"
        \\  .state: ?[]u8
        \\    "st+1/2"
        \\  .redirect_uri: ?[]u8
        \\    "http://127.0.0.1:1455/auth/callback"
    ).expectEqual(parsed);
}

test "parseOAuthInput supports raw query params" {
    const OhSnap = @import("ohsnap");
    const oh = OhSnap.default;
    var parsed = try parseOAuthInput(std.testing.allocator, "code=abc123&state=state%20456");
    defer parsed.deinit(std.testing.allocator);

    try oh.snap(@src(),
        \\core.providers.auth.OAuthCodeInput
        \\  .code: []u8
        \\    "abc123"
        \\  .state: ?[]u8
        \\    "state 456"
        \\  .redirect_uri: ?[]u8
        \\    null
    ).expectEqual(parsed);
}

test "parseOAuthInput accepts code-only input" {
    const OhSnap = @import("ohsnap");
    const oh = OhSnap.default;
    var parsed = try parseOAuthInput(std.testing.allocator, "abc123");
    defer parsed.deinit(std.testing.allocator);

    try oh.snap(@src(),
        \\core.providers.auth.OAuthCodeInput
        \\  .code: []u8
        \\    "abc123"
        \\  .state: ?[]u8
        \\    null
        \\  .redirect_uri: ?[]u8
        \\    null
    ).expectEqual(parsed);
}

test "parseOAuthInput rejects empty input" {
    try std.testing.expectError(error.InvalidOAuthInput, parseOAuthInput(std.testing.allocator, " \t\r\n"));
}

test "completeOAuthFromLocalCallback rejects mismatched state (openai)" {
    const code = try std.testing.allocator.dupe(u8, "c");
    defer std.testing.allocator.free(code);
    const state = try std.testing.allocator.dupe(u8, "state-a");
    defer std.testing.allocator.free(state);
    const cb = oauth_callback.CodeState{
        .code = code,
        .state = state,
        .client_id = null,
    };
    try std.testing.expectError(
        error.OAuthStateMismatch,
        completeOAuthFromLocalCallback(
            std.testing.allocator,
            .openai,
            cb,
            "http://127.0.0.1:1234/auth/callback",
            "state-b",
            "verifier-x",
            "nonce-x",
            "dynamic_agent_client",
        ),
    );
}

test "buildRefreshReqBody uses provider-specific body shape" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();

    const oa = try buildRefreshReqBody(ar, &openai_spec, "rt 2", "oaiapp_test");
    try std.testing.expectEqualStrings("application/x-www-form-urlencoded", oa.content_type);
    try std.testing.expect(std.mem.indexOf(u8, oa.body, "grant_type=refresh_token") != null);
    try std.testing.expect(std.mem.indexOf(u8, oa.body, "refresh_token=rt+2") != null);
}

test "buildTokenReqBody form body escapes reserved characters" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();

    const req = try buildTokenReqBody(
        ar,
        &openai_spec,
        "ab+cd/ef",
        "unused",
        "http://127.0.0.1:1455/auth/callback?q=a+b",
        "v+1/2",
        "oaiapp_test",
    );
    try std.testing.expectEqualStrings("application/x-www-form-urlencoded", req.content_type);
    try std.testing.expect(std.mem.indexOf(u8, req.body, "grant_type=authorization_code") != null);
    try std.testing.expect(std.mem.indexOf(u8, req.body, "code=ab%2Bcd%2Fef") != null);
    try std.testing.expect(std.mem.indexOf(u8, req.body, "code_verifier=v%2B1%2F2") != null);
    try std.testing.expect(
        std.mem.indexOf(
            u8,
            req.body,
            "redirect_uri=http%3A%2F%2F127.0.0.1%3A1455%2Fauth%2Fcallback%3Fq%3Da%2Bb",
        ) != null,
    );
}

test "auth audit covers oauth refresh and persistence" {
    const OhSnap = @import("ohsnap");
    const oh = OhSnap.default;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const home = try tmp.dir.realPathFileAlloc(std.testing.io, ".", std.testing.allocator);
    defer std.testing.allocator.free(home);

    var rows = AuditRows{};
    defer rows.deinit(std.testing.allocator);
    const got = try refreshOAuthForProviderWithHooks(std.testing.allocator, .openai, .{
        .access = "old-a",
        .refresh = "old-r",
        .expires = 1,
    }, .{
        .home_override = home,
        .refresh_fetch = struct {
            fn f(alloc: std.mem.Allocator, _: Provider, _: OAuth, _: Hooks) !OAuth {
                return .{
                    .access = try alloc.dupe(u8, "new-a"),
                    .refresh = try alloc.dupe(u8, "new-r"),
                    .expires = 999,
                };
            }
        }.f,
        .audit_emitter = &rows.emitter,
        .now_ms = struct {
            fn f() i64 {
                return 33;
            }
        }.f,
    });
    defer {
        std.testing.allocator.free(got.access);
        std.testing.allocator.free(got.refresh);
    }

    const joined = try std.mem.join(std.testing.allocator, "\n", rows.rows.items);
    defer std.testing.allocator.free(joined);
    try oh.snap(@src(),
        \\[]u8
        \\  "{"v":1,"ts_ms":33,"sid":"auth","seq":1,"kind":"auth","sev":"info","out":"ok","actor":{"kind":"sys"},"res":{"kind":"auth","name":{"text":"openai","vis":"pub"},"op":"refresh"},"msg":{"text":"oauth refresh start","vis":"pub"},"data":{"mech":"oauth","sub":{"text":"openai","vis":"pub"}},"attrs":[]}
        \\{"v":1,"ts_ms":33,"sid":"auth","seq":2,"kind":"auth","sev":"notice","out":"ok","actor":{"kind":"sys"},"res":{"kind":"auth","name":{"text":"openai","vis":"pub"},"op":"refresh"},"msg":{"text":"oauth refresh complete","vis":"pub"},"data":{"mech":"oauth","sub":{"text":"openai","vis":"pub"}},"attrs":[]}"
    ).expectEqual(joined);
}

test "refreshOAuthForProviderWithHooks passes ca_file to refresh_fetch" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const home = try tmp.dir.realPathFileAlloc(std.testing.io, ".", std.testing.allocator);
    defer std.testing.allocator.free(home);

    const got = try refreshOAuthForProviderWithHooks(std.testing.allocator, .openai, .{
        .access = "old-a",
        .refresh = "old-r",
        .expires = 1,
    }, .{
        .home_override = home,
        .ca_file = "/etc/pz/auth.pem",
        .refresh_fetch = struct {
            fn f(alloc: std.mem.Allocator, _: Provider, _: OAuth, hooks: Hooks) !OAuth {
                try std.testing.expectEqualStrings("/etc/pz/auth.pem", hooks.ca_file orelse return error.TestUnexpectedResult);
                return .{
                    .access = try alloc.dupe(u8, "new-a"),
                    .refresh = try alloc.dupe(u8, "new-r"),
                    .expires = 999,
                };
            }
        }.f,
    });
    defer {
        std.testing.allocator.free(got.access);
        std.testing.allocator.free(got.refresh);
    }
}

test "initHttpClient fails closed on invalid ca bundle" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "bad.pem", .data = "-----BEGIN CERTIFICATE-----\nnot-base64\n" });
    const bad = try tmp.dir.realPathFileAlloc(std.testing.io, "bad.pem", std.testing.allocator);
    defer std.testing.allocator.free(bad);

    if (initHttpClient(std.testing.allocator, bad)) |h| {
        var http = h;
        defer http.deinit();
        return error.TestUnexpectedResult;
    } else |err| {
        try std.testing.expectEqual(error.MissingEndCertificateMarker, err);
    }
}

// ── 2a: OAuth login flow tests ──────────────────────────────────────────

test "refreshOAuthForProviderWithHooks propagates network error" {
    const got = refreshOAuthForProviderWithHooks(std.testing.allocator, .openai, .{
        .access = "a",
        .refresh = "r",
        .expires = 0,
    }, .{
        .refresh_fetch = struct {
            fn f(_: std.mem.Allocator, _: Provider, _: OAuth, _: Hooks) !OAuth {
                return error.ConnectionRefused;
            }
        }.f,
    });
    try std.testing.expectError(error.ConnectionRefused, got);
}

test "OpenRouter authorization binds random callback and uses PKCE" {
    const alloc = std.testing.allocator;
    const redirect = "http://127.0.0.1:1234/openrouter/callback/" ++ "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
    var start = try beginOAuthWithRedirect(alloc, .openrouter, redirect);
    defer start.deinit(alloc);
    try std.testing.expect(std.mem.startsWith(u8, start.url, "https://openrouter.ai/auth?callback_url="));
    try std.testing.expect(std.mem.indexOf(u8, start.url, "code_challenge_method=S256") != null);
    try std.testing.expect(std.mem.indexOf(u8, start.url, "&state=") == null);
    try std.testing.expectEqualStrings(try openrouterCallbackToken(redirect), start.state);
    try std.testing.expectError(error.InvalidOAuthRedirect, beginOAuth(alloc, .openrouter));
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const req = try buildTokenReqBody(arena.allocator(), &openrouter_spec, "code", "", redirect, "verifier", "");
    try std.testing.expectEqualStrings("application/json", req.content_type);
    try std.testing.expectEqualStrings("{\"code\":\"code\",\"code_verifier\":\"verifier\",\"code_challenge_method\":\"S256\"}", req.body);
}
