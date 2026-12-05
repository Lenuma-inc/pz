//! Structured reads for public package and documentation pages using web's egress policy.
const std = @import("std");
const web = @import("web.zig");
const web_text = @import("web_text.zig");

const Site = enum { npm, pypi, mdn, crates, hex, hackage, nuget, maven, rubygems, packagist, pubdev, go, hn, stackoverflow, reddit, altrepo, alt_task };
const Target = struct { site: Site, package: []const u8, branch: []const u8 = "" };

fn validName(name: []const u8, npm: bool) bool {
    if (name.len == 0 or !std.ascii.isAlphanumeric(name[0])) return false;
    for (name) |c| if (!std.ascii.isAlphanumeric(c) and c != '-' and c != '_' and c != '.' and !(npm and c == '~')) return false;
    return true;
}

fn match(req: web.Request) ?Target {
    if (req.method != .GET or req.format != .auto or req.headers.len != 0 or req.body != null or req.json_path != null) return null;
    const url = web.parseUrl(req.url) catch return null;
    if (url.scheme != .https or url.port != 443) return null;
    if (std.ascii.eqlIgnoreCase(url.host, "news.ycombinator.com") and std.mem.eql(u8, url.path, "/item")) {
        const query = url.query orelse return null;
        if (!std.mem.startsWith(u8, query, "id=") or !itemId(query[3..], false)) return null;
        return .{ .site = .hn, .package = query[3..] };
    }
    if (url.query != null) return null;
    const path = if (std.mem.endsWith(u8, url.path, "/")) url.path[0 .. url.path.len - 1] else url.path;
    if ((std.ascii.eqlIgnoreCase(url.host, "www.npmjs.com") or std.ascii.eqlIgnoreCase(url.host, "npmjs.com")) and std.mem.startsWith(u8, path, "/package/")) {
        const name = path[9..];
        if (std.mem.startsWith(u8, name, "@")) {
            const slash = std.mem.indexOfScalar(u8, name, '/') orelse return null;
            if (!validName(name[1..slash], true) or !validName(name[slash + 1 ..], true)) return null;
        } else if (!validName(name, true)) return null;
        return .{ .site = .npm, .package = name };
    }
    if (std.ascii.eqlIgnoreCase(url.host, "pypi.org") and std.mem.startsWith(u8, path, "/project/")) {
        const name = path[9..];
        if (validName(name, false)) return .{ .site = .pypi, .package = name };
    }
    if (std.ascii.eqlIgnoreCase(url.host, "developer.mozilla.org")) {
        var segments = std.mem.splitScalar(u8, path, '/');
        if ((segments.next() orelse return null).len != 0) return null;
        if (!validName(segments.next() orelse return null, false)) return null;
        if (!std.mem.eql(u8, segments.next() orelse return null, "docs")) return null;
        if (!validName(segments.next() orelse return null, false)) return null;
        while (segments.next()) |segment| if (!validName(segment, false)) return null;
        return .{ .site = .mdn, .package = path };
    }
    if (std.ascii.eqlIgnoreCase(url.host, "git.altlinux.org") and std.mem.startsWith(u8, path, "/tasks/")) {
        const rest = path["/tasks/".len..];
        const prefix = "api/tasks/";
        const id = if (std.mem.startsWith(u8, rest, prefix)) rest[prefix.len..] else rest;
        if (itemId(id, false)) return .{ .site = .alt_task, .package = id };
    }
    if (std.ascii.eqlIgnoreCase(url.host, "packages.altlinux.org")) {
        for ([_][]const u8{ "/en/tasks/", "/ru/tasks/" }) |prefix| {
            if (std.mem.startsWith(u8, path, prefix) and itemId(path[prefix.len..], false)) {
                return .{ .site = .alt_task, .package = path[prefix.len..] };
            }
        }
        var segments = std.mem.splitScalar(u8, path, '/');
        if ((segments.next() orelse return null).len != 0) return null;
        const locale = segments.next() orelse return null;
        const branch = segments.next() orelse return null;
        const kind = segments.next() orelse return null;
        const name = segments.next() orelse return null;
        if (!std.mem.eql(u8, locale, "en") and !std.mem.eql(u8, locale, "ru")) return null;
        if (!std.mem.eql(u8, kind, "srpms") or segments.next() != null) return null;
        if (!validName(branch, false) or !validName(name, false)) return null;
        return .{ .site = .altrepo, .package = name, .branch = branch };
    }
    const routes = [_]struct { host: []const u8, prefix: []const u8, site: Site }{
        .{ .host = "crates.io", .prefix = "/crates/", .site = .crates },
        .{ .host = "hex.pm", .prefix = "/packages/", .site = .hex },
        .{ .host = "hackage.haskell.org", .prefix = "/package/", .site = .hackage },
        .{ .host = "www.nuget.org", .prefix = "/packages/", .site = .nuget },
        .{ .host = "central.sonatype.com", .prefix = "/artifact/", .site = .maven },
        .{ .host = "mvnrepository.com", .prefix = "/artifact/", .site = .maven },
        .{ .host = "rubygems.org", .prefix = "/gems/", .site = .rubygems },
        .{ .host = "packagist.org", .prefix = "/packages/", .site = .packagist },
        .{ .host = "pub.dev", .prefix = "/packages/", .site = .pubdev },
        .{ .host = "pkg.go.dev", .prefix = "/", .site = .go },
        .{ .host = "stackoverflow.com", .prefix = "/questions/", .site = .stackoverflow },
        .{ .host = "www.reddit.com", .prefix = "/", .site = .reddit },
        .{ .host = "old.reddit.com", .prefix = "/", .site = .reddit },
        .{ .host = "reddit.com", .prefix = "/", .site = .reddit },
    };
    for (routes) |route| {
        if (!std.ascii.eqlIgnoreCase(url.host, route.host) or !std.mem.startsWith(u8, path, route.prefix)) continue;
        var name = path[route.prefix.len..];
        switch (route.site) {
            .stackoverflow => {
                name = name[0 .. std.mem.indexOfScalar(u8, name, '/') orelse name.len];
                if (!itemId(name, false)) return null;
            },
            .reddit => {
                const marker = "/comments/";
                const start = (std.mem.indexOf(u8, path, marker) orelse return null) + marker.len;
                name = path[start..];
                name = name[0 .. std.mem.indexOfScalar(u8, name, '/') orelse name.len];
                if (!itemId(name, true)) return null;
            },
            .maven, .packagist => {
                const slash = std.mem.indexOfScalar(u8, name, '/') orelse return null;
                if (!validName(name[0..slash], false) or !validName(name[slash + 1 ..], false)) return null;
            },
            .go => {
                var parts = std.mem.splitScalar(u8, name, '/');
                const host = parts.next() orelse return null;
                if (std.mem.indexOfScalar(u8, host, '.') == null) return null;
                if (!validName(host, false)) return null;
                while (parts.next()) |part| if (!validName(part, false)) return null;
            },
            else => if (!validName(name, false)) return null,
        }
        return .{ .site = route.site, .package = name };
    }
    return null;
}

fn itemId(value: []const u8, alphanumeric: bool) bool {
    if (value.len == 0 or value.len > 24) return false;
    for (value) |c| if (!(if (alphanumeric) std.ascii.isAlphanumeric(c) else std.ascii.isDigit(c))) return false;
    return true;
}

fn field(value: std.json.Value, key: []const u8) ?std.json.Value {
    return if (value == .object) value.object.get(key) else null;
}

fn text(value: std.json.Value, key: []const u8) ?[]const u8 {
    const v = field(value, key) orelse return null;
    return if (v == .string and v.string.len != 0) v.string else null;
}

fn renderMdn(alloc: std.mem.Allocator, doc: std.json.Value, page: []const u8) !?[]u8 {
    const title = text(doc, "title") orelse return null;
    const sections = field(doc, "body") orelse return null;
    if (sections != .array) return null;
    var html = std.Io.Writer.Allocating.init(alloc);
    defer html.deinit();
    try html.writer.writeAll("<article>");
    var found = false;
    for (sections.array.items) |section| {
        const kind = text(section, "type") orelse continue;
        if (!std.mem.eql(u8, kind, "prose")) continue;
        const value = field(section, "value") orelse continue;
        const prose = text(value, "content") orelse continue;
        try html.writer.print("<section>{s}</section>", .{prose});
        found = true;
    }
    if (!found) return null;
    try html.writer.writeAll("</article>");
    const markdown = web_text.extractAlloc(alloc, html.written(), .{ .url = page }) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return null,
    };
    defer alloc.free(markdown);
    if (std.mem.trim(u8, markdown, " \r\n\t").len == 0) return null;
    return try std.fmt.allocPrint(alloc, "# {s}\n\n- Source: <{s}>\n\n{s}", .{ title, page, markdown });
}

fn items(value: ?std.json.Value) []const std.json.Value {
    const v = value orelse return &.{};
    return if (v == .array) v.array.items else &.{};
}

fn at(values: []const std.json.Value, index: usize) std.json.Value {
    return if (index < values.len) values[index] else .null;
}

fn get(value: std.json.Value, key: []const u8) std.json.Value {
    return field(value, key) orelse .null;
}

fn renderAltTask(alloc: std.mem.Allocator, root: std.json.Value, source: []const u8, id: []const u8) !?[]u8 {
    const state = text(root, "state") orelse return null;
    var out = std.Io.Writer.Allocating.init(alloc);
    defer out.deinit();
    try out.writer.print("# ALT Linux task #{s}\n\n- State: {s}\n- Source: <{s}>\n", .{ id, state, source });
    if (text(root, "repo")) |repo| try out.writer.print("- Repository: {s}\n", .{repo});
    if (text(root, "owner")) |owner| try out.writer.print("- Owner: {s}\n", .{owner});
    if (text(root, "message")) |message| try out.writer.print("\n{s}\n", .{message});
    const subtasks = get(root, "subtasks");
    if (subtasks == .object and subtasks.object.count() != 0) {
        try out.writer.writeAll("\n## Subtasks\n\n");
        var it = subtasks.object.iterator();
        var count: usize = 0;
        while (it.next()) |entry| {
            if (count == 30) {
                try out.writer.writeAll("- Further subtasks omitted; see source.\n");
                break;
            }
            const sub = entry.value_ptr.*;
            try out.writer.print("- {s}: {s}", .{ entry.key_ptr.*, text(sub, "pkgname") orelse text(sub, "dir") orelse "(unnamed)" });
            if (text(sub, "type")) |kind| try out.writer.print(" ({s})", .{kind});
            try out.writer.writeByte('\n');
            count += 1;
        }
    }
    return try out.toOwnedSlice();
}

fn renderAltRepo(alloc: std.mem.Allocator, root: std.json.Value, source: []const u8, name_hint: []const u8) !?[]u8 {
    for (items(field(root, "packages"))) |pkg| {
        const name = text(pkg, "name") orelse continue;
        if (!std.mem.eql(u8, name, name_hint)) continue;
        const version = text(pkg, "version") orelse continue;
        const release = text(pkg, "release") orelse continue;
        var out = std.Io.Writer.Allocating.init(alloc);
        defer out.deinit();
        try out.writer.print("# {s}\n\n- Version: {s}-{s}\n- Source: <{s}>\n", .{ name, version, release, source });
        if (text(pkg, "license")) |license| try out.writer.print("- Licence: {s}\n", .{license});
        if (text(pkg, "summary")) |summary| try out.writer.print("\n{s}\n", .{summary});
        return try out.toOwnedSlice();
    }
    return null;
}

fn renderRegistry(alloc: std.mem.Allocator, root: std.json.Value, site: Site, name: []const u8, source: []const u8) !?[]u8 {
    var details = root;
    const version: ?[]const u8 = switch (site) {
        .crates => blk: {
            details = get(root, "crate");
            break :blk text(details, "max_stable_version") orelse text(details, "max_version");
        },
        .hex => blk: {
            details = get(root, "meta");
            break :blk text(root, "latest_stable_version") orelse text(root, "latest_version");
        },
        .hackage => blk: {
            const first = at(items(field(root, "normal-version")), 0);
            break :blk if (first == .string) first.string else null;
        },
        .nuget => blk: {
            const versions = items(field(root, "versions"));
            var i = versions.len;
            while (i > 0) {
                i -= 1;
                const v = versions[i];
                if (v == .string and std.mem.indexOfScalar(u8, v.string, '-') == null) break :blk v.string;
            }
            break :blk null;
        },
        .maven => text(at(items(field(get(root, "response"), "docs")), 0), "latestVersion"),
        .rubygems => text(root, "version"),
        .packagist => blk: {
            details = get(root, "package");
            const versions = get(details, "versions");
            if (versions == .object) {
                for (versions.object.values()) |value| {
                    const normalized = text(value, "version_normalized") orelse continue;
                    if (std.mem.indexOfScalar(u8, normalized, '-') == null) break :blk text(value, "version");
                }
            }
            break :blk null;
        },
        .pubdev => blk: {
            const latest = get(root, "latest");
            details = get(latest, "pubspec");
            break :blk text(latest, "version");
        },
        .go => text(root, "Version"),
        else => unreachable,
    };
    const current = version orelse return null;
    const description = text(details, "description") orelse text(details, "info");
    if (description) |summary| return try std.fmt.allocPrint(alloc, "# {s}\n\n- Version: {s}\n- Source: <{s}>\n\n{s}\n", .{ name, current, source, summary });
    return try std.fmt.allocPrint(alloc, "# {s}\n\n- Version: {s}\n- Source: <{s}>\n", .{ name, current, source });
}

fn renderForum(alloc: std.mem.Allocator, root: std.json.Value, site: Site, page: []const u8, answers: []const std.json.Value) !?[]u8 {
    const post = switch (site) {
        .hn => root,
        .stackoverflow => at(items(field(root, "items")), 0),
        .reddit => get(at(items(field(get(at(items(root), 0), "data"), "children")), 0), "data"),
        else => unreachable,
    };
    const title = text(post, "title") orelse return null;
    const story = text(post, switch (site) {
        .hn => "text",
        .stackoverflow => "body",
        .reddit => "selftext_html",
        else => unreachable,
    });
    const replies = switch (site) {
        .hn => items(field(post, "children")),
        .reddit => items(field(get(at(items(root), 1), "data"), "children")),
        .stackoverflow => answers,
        else => unreachable,
    };
    var html = std.Io.Writer.Allocating.init(alloc);
    defer html.deinit();
    try html.writer.writeAll("<article>");
    if (story) |content| try html.writer.print("<section>{s}</section>", .{content});
    var count: usize = 0;
    for (replies) |reply| {
        if (count == 12) break;
        const comment = if (site == .reddit) get(reply, "data") else reply;
        const content = text(comment, switch (site) {
            .reddit => "body_html",
            .stackoverflow => "body",
            else => "text",
        }) orelse continue;
        const author = if (site == .stackoverflow) text(get(comment, "owner"), "display_name") else text(comment, "author");
        const heading = if (site == .stackoverflow) "Answer" else "Comment";
        try html.writer.print("<section><h3>{s} by {s}</h3>{s}</section>", .{ heading, author orelse "unknown", content });
        count += 1;
    }
    try html.writer.writeAll("</article>");
    if (story == null and count == 0) return null;
    const markdown = web_text.extractAlloc(alloc, html.written(), .{ .url = page }) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return null,
    };
    defer alloc.free(markdown);
    return try std.fmt.allocPrint(alloc, "# {s}\n\n- Source: <{s}>\n\n{s}", .{ title, page, markdown });
}

fn parseJson(alloc: std.mem.Allocator, body: []const u8) !?std.json.Parsed(std.json.Value) {
    return (std.json.parseFromSlice(std.json.Value, alloc, body, .{ .allocate = .alloc_if_needed }) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return null,
    });
}

fn render(alloc: std.mem.Allocator, body: []const u8, site: Site, source: []const u8, name_hint: []const u8) !?[]u8 {
    const parsed = (try parseJson(alloc, body)) orelse return null;
    defer parsed.deinit();
    switch (site) {
        .mdn => return renderMdn(alloc, get(parsed.value, "doc"), source),
        .altrepo => return renderAltRepo(alloc, parsed.value, source, name_hint),
        .alt_task => return renderAltTask(alloc, parsed.value, source, name_hint),
        .hn, .reddit => return renderForum(alloc, parsed.value, site, source, &.{}),
        .stackoverflow => unreachable,
        .npm, .pypi => {},
        else => return renderRegistry(alloc, parsed.value, site, name_hint, source),
    }
    const pkg = if (site == .pypi) field(parsed.value, "info") orelse return null else parsed.value;
    const name = text(pkg, "name") orelse return null;
    const version = text(pkg, "version") orelse return null;
    var out = std.Io.Writer.Allocating.init(alloc);
    defer out.deinit();
    try out.writer.print("# {s}\n\n- Version: {s}\n- Source: <{s}>\n", .{ name, version, source });
    if (text(pkg, "license_expression") orelse text(pkg, "license")) |license| {
        if (std.mem.indexOfAny(u8, license, "\r\n") == null) try out.writer.print("- Licence: {s}\n", .{license});
    }
    if (text(pkg, "requires_python")) |python| try out.writer.print("- Requires Python: {s}\n", .{python});
    if (text(pkg, if (site == .npm) "description" else "summary")) |summary| try out.writer.print("\n{s}\n", .{summary});
    return try out.toOwnedSlice();
}

pub fn fetch(alloc: std.mem.Allocator, req: web.Request, policy: web.RedirectPolicy) !?[]u8 {
    const target = match(req) orelse return null;
    // The original origin must also be allowed; derived requests never inherit headers or redirects.
    _ = web.resolveConnectAddrAlloc(alloc, req.url, policy) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return null,
    };
    const name = target.package;
    const api = switch (target.site) {
        .npm => try std.fmt.allocPrint(alloc, "https://registry.npmjs.org/{s}/latest", .{target.package}),
        .pypi => try std.fmt.allocPrint(alloc, "https://pypi.org/pypi/{s}/json", .{target.package}),
        .mdn => try std.fmt.allocPrint(alloc, "https://developer.mozilla.org{s}/index.json", .{name}),
        .altrepo => try std.fmt.allocPrint(alloc, "https://rdb.altlinux.org/api/package/package_info?name={s}&branch={s}&source=true", .{ name, target.branch }),
        .alt_task => try std.fmt.allocPrint(alloc, "https://git.altlinux.org/tasks/api/tasks/{s}", .{name}),
        .crates => try std.fmt.allocPrint(alloc, "https://crates.io/api/v1/crates/{s}", .{name}),
        .hex => try std.fmt.allocPrint(alloc, "https://hex.pm/api/packages/{s}", .{name}),
        .hackage => try std.fmt.allocPrint(alloc, "https://hackage.haskell.org/package/{s}/preferred.json", .{name}),
        .nuget => blk: {
            const lower = try std.ascii.allocLowerString(alloc, name);
            defer alloc.free(lower);
            break :blk try std.fmt.allocPrint(alloc, "https://api.nuget.org/v3-flatcontainer/{s}/index.json", .{lower});
        },
        .maven => blk: {
            const slash = std.mem.indexOfScalar(u8, name, '/').?;
            break :blk try std.fmt.allocPrint(alloc, "https://search.maven.org/solrsearch/select?q=g:%22{s}%22%20AND%20a:%22{s}%22&rows=1&wt=json", .{ name[0..slash], name[slash + 1 ..] });
        },
        .rubygems => try std.fmt.allocPrint(alloc, "https://rubygems.org/api/v1/gems/{s}.json", .{name}),
        .packagist => try std.fmt.allocPrint(alloc, "https://packagist.org/packages/{s}.json", .{name}),
        .pubdev => try std.fmt.allocPrint(alloc, "https://pub.dev/api/packages/{s}", .{name}),
        .go => blk: {
            var escaped = std.Io.Writer.Allocating.init(alloc);
            defer escaped.deinit();
            for (name) |c| {
                if (std.ascii.isUpper(c)) try escaped.writer.writeByte('!');
                try escaped.writer.writeByte(std.ascii.toLower(c));
            }
            break :blk try std.fmt.allocPrint(alloc, "https://proxy.golang.org/{s}/@latest", .{escaped.written()});
        },
        .hn => try std.fmt.allocPrint(alloc, "https://hn.algolia.com/api/v1/items/{s}", .{name}),
        .stackoverflow => try std.fmt.allocPrint(alloc, "https://api.stackexchange.com/2.3/questions/{s}?site=stackoverflow&filter=withbody", .{name}),
        .reddit => try std.fmt.allocPrint(alloc, "https://www.reddit.com/comments/{s}.json?raw_json=1&limit=12&depth=2", .{name}),
    };
    defer alloc.free(api);
    const body = (try fetchApi(alloc, api, policy)) orelse return null;
    defer alloc.free(body);
    if (target.site == .stackoverflow) {
        const question = (try parseJson(alloc, body)) orelse return null;
        defer question.deinit();
        const answers_url = try std.fmt.allocPrint(alloc, "https://api.stackexchange.com/2.3/questions/{s}/answers?site=stackoverflow&filter=withbody&sort=votes&pagesize=12", .{name});
        defer alloc.free(answers_url);
        const answers_body = (try fetchApi(alloc, answers_url, policy)) orelse return null;
        defer alloc.free(answers_body);
        const answers = (try parseJson(alloc, answers_body)) orelse return null;
        defer answers.deinit();
        if (field(answers.value, "items") == null) return null;
        return renderForum(alloc, question.value, .stackoverflow, req.url, items(field(answers.value, "items")));
    }
    const source = switch (target.site) {
        .mdn, .hn, .stackoverflow, .reddit => req.url,
        else => api,
    };
    return render(alloc, body, target.site, source, name);
}

fn fetchApi(alloc: std.mem.Allocator, url: []const u8, policy: web.RedirectPolicy) !?[]u8 {
    const response = web.fetchAlloc(alloc, .{
        .url = url,
        .follow_redirects = false,
        .decode_content = true,
        .headers = &.{.{ .name = "User-Agent", .value = "pz web reader" }},
    }, policy, 4 * 1024 * 1024) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return null,
    };
    if (response.status == 200) return response.body;
    alloc.free(response.body);
    return null;
}

test "package handlers match only plain supported package reads" {
    try std.testing.expectEqualStrings("@scope/pkg", match(.{ .url = "https://www.npmjs.com/package/@scope/pkg" }).?.package);
    try std.testing.expectEqual(Site.pypi, match(.{ .url = "https://pypi.org/project/some_pkg/" }).?.site);
    for ([_]web.Request{
        .{ .url = "https://pypi.org.evil.test/project/pkg/" },
        .{ .url = "https://pypi.org/project/pkg/1.2/" },
        .{ .url = "https://www.npmjs.com/package/@scope/pkg%2fother" },
        .{ .url = "https://pypi.org/project/pkg/", .format = .raw },
        .{ .url = "https://pypi.org/project/pkg/", .headers = &.{.{ .name = "Cookie", .value = "private" }} },
        .{ .url = "https://pypi.org/project/pkg/", .json_path = "info" },
    }) |req| try std.testing.expect(match(req) == null);
}

test "site handlers recognize public package and discussion URLs" {
    const cases = [_]struct { url: []const u8, site: Site, key: []const u8 }{
        .{ .url = "https://crates.io/crates/serde", .site = .crates, .key = "serde" },
        .{ .url = "https://hex.pm/packages/ecto", .site = .hex, .key = "ecto" },
        .{ .url = "https://hackage.haskell.org/package/aeson", .site = .hackage, .key = "aeson" },
        .{ .url = "https://www.nuget.org/packages/Newtonsoft.Json", .site = .nuget, .key = "Newtonsoft.Json" },
        .{ .url = "https://central.sonatype.com/artifact/org.slf4j/slf4j-api", .site = .maven, .key = "org.slf4j/slf4j-api" },
        .{ .url = "https://rubygems.org/gems/rake", .site = .rubygems, .key = "rake" },
        .{ .url = "https://packagist.org/packages/symfony/console", .site = .packagist, .key = "symfony/console" },
        .{ .url = "https://pub.dev/packages/http", .site = .pubdev, .key = "http" },
        .{ .url = "https://pkg.go.dev/github.com/google/uuid", .site = .go, .key = "github.com/google/uuid" },
        .{ .url = "https://news.ycombinator.com/item?id=123", .site = .hn, .key = "123" },
        .{ .url = "https://stackoverflow.com/questions/123/example", .site = .stackoverflow, .key = "123" },
        .{ .url = "https://www.reddit.com/r/example/comments/abc123/title/", .site = .reddit, .key = "abc123" },
        .{ .url = "https://developer.mozilla.org/en-US/docs/Web/API", .site = .mdn, .key = "/en-US/docs/Web/API" },
    };
    for (cases) |case| {
        const target = match(.{ .url = case.url }) orelse return error.TestUnexpectedResult;
        try std.testing.expectEqual(case.site, target.site);
        try std.testing.expectEqualStrings(case.key, target.package);
    }
    try std.testing.expect(match(.{ .url = "https://news.ycombinator.com/item?id=123&other=value" }) == null);
    try std.testing.expect(match(.{ .url = "https://pkg.go.dev/github.com/../uuid" }) == null);
}

test "ALT task links resolve to a single task and render its subtasks" {
    for ([_][]const u8{
        "https://packages.altlinux.org/ru/tasks/389466/",
        "https://git.altlinux.org/tasks/389466/",
        "https://git.altlinux.org/tasks/api/tasks/389466",
    }) |url| {
        const target = match(.{ .url = url }) orelse return error.TestUnexpectedResult;
        try std.testing.expectEqual(Site.alt_task, target.site);
        try std.testing.expectEqualStrings("389466", target.package);
    }
    try std.testing.expect(match(.{ .url = "https://git.altlinux.org/tasks/389466/logs/" }) == null);
    const a = std.testing.allocator;
    const card = (try render(a, "{\"state\":\"DONE\",\"subtasks\":{\"100\":{\"pkgname\":\"example\",\"type\":\"copy\"}}}", .alt_task, "https://git.altlinux.org/tasks/api/tasks/389466", "389466")).?;
    defer a.free(card);
    try std.testing.expect(std.mem.indexOf(u8, card, "- State: DONE") != null);
    try std.testing.expect(std.mem.indexOf(u8, card, "- 100: example (copy)") != null);
}

test "ALTRepo keeps the branch from source package pages and renders RPM versions" {
    const a = std.testing.allocator;
    const target = match(.{ .url = "https://packages.altlinux.org/ru/p11/srpms/firefox/" }) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(Site.altrepo, target.site);
    try std.testing.expectEqualStrings("p11", target.branch);
    const card = (try render(a, "{\"packages\":[{\"name\":\"firefox\",\"version\":\"145.0\",\"release\":\"alt1\",\"summary\":\"Web browser\"}]}", target.site, "https://rdb.altlinux.org/api/", target.package)).?;
    defer a.free(card);
    try std.testing.expect(std.mem.indexOf(u8, card, "Version: 145.0-alt1") != null);
    try std.testing.expect((try render(a, "{\"packages\":[]}", target.site, "", target.package)) == null);
}

test "package handlers render registry metadata and reject malformed responses" {
    const a = std.testing.allocator;
    const npm = (try render(a, "{\"name\":\"pkg\",\"version\":\"2\",\"description\":\"A package\"}", .npm, "https://registry.npmjs.org/pkg/latest", "pkg")).?;
    defer a.free(npm);
    try std.testing.expectEqualStrings("# pkg\n\n- Version: 2\n- Source: <https://registry.npmjs.org/pkg/latest>\n\nA package\n", npm);
    const pypi = (try render(a, "{\"info\":{\"name\":\"pkg\",\"version\":\"3\",\"requires_python\":\">=3.9\",\"summary\":\"A Python package\"}}", .pypi, "https://pypi.org/pypi/pkg/json", "pkg")).?;
    defer a.free(pypi);
    try std.testing.expect(std.mem.indexOf(u8, pypi, "- Requires Python: >=3.9\n\nA Python package\n") != null);
    try std.testing.expect((try render(a, "{\"info\":[]}", .pypi, "", "")) == null);
    try std.testing.expect((try render(a, "not JSON", .npm, "", "")) == null);
}
