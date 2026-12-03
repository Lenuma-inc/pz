//! CLI entry: parse args, load config, select mode.
const std = @import("std");
const Args = @import("args.zig");
const config = @import("config.zig");
const build_options = @import("build_options");

pub const version = build_options.version;
pub const git_hash = build_options.git_hash;
pub const build_id = build_options.build_id;
pub const changelog = build_options.changelog;

pub const ParseError = Args.ParseError || config.Err;

pub const Run = struct {
    pub const ConfigSource = struct {
        parsed: Args.Parsed,
        env: config.Env,
    };

    io: std.Io,
    mode: Args.Mode,
    prompt: ?[]const u8,
    cfg: config.Config,
    config_source: ?ConfigSource = null,
    runtime_provider: ?[]const u8 = null,
    runtime_model: ?[]const u8 = null,
    home: ?[]const u8 = null,
    tmp_dir: []const u8 = config.Env.tmp_dir_default,
    state_dir: ?[]const u8 = null,
    xdg_state_home: ?[]const u8 = null,
    session: Args.SessionSel = .auto,
    no_session: bool = false,
    tool_mask: u16 = @import("../core.zig").tools.builtin.mask_all,
    thinking: Args.ThinkingLevel = .off,
    thinking_note: ?[]const u8 = null,
    verbose: bool = false,
    yolo: bool = false,
    system_prompt: ?[]const u8 = null,
    append_system_prompt: ?[]const u8 = null,
    max_turns: u16 = 0,
};

pub const Command = union(enum) {
    help: []const u8,
    version: []const u8,
    changelog: []const u8,
    docs: []const u8,
    upgrade,
    run: Run,

    pub fn deinit(self: *Command, alloc: std.mem.Allocator) void {
        switch (self.*) {
            .run => |*run| run.cfg.deinit(alloc),
            else => {},
        }
        self.* = undefined;
    }
};

pub fn parse(
    alloc: std.mem.Allocator,
    io: std.Io,
    dir: std.Io.Dir,
    argv: []const []const u8,
    env: config.Env,
) ParseError!Command {
    const parsed = try Args.parse(argv);

    if (parsed.show_help) return .{ .help = help_text };
    if (parsed.show_version) return .{ .version = version_text };
    if (parsed.show_changelog) return .{ .changelog = changelog_text };
    if (parsed.docs) |topic| return .{ .docs = switch (topic) {
        .guide => build_options.user_guide,
        .config => build_options.config_guide,
        .sessions => build_options.sessions_guide,
        .automation => build_options.automation_guide,
        .workers => build_options.workers_guide,
        .web => build_options.web_guide,
        .lsp => build_options.lsp_guide,
        .mcp => build_options.mcp_guide,
        .tools => build_options.tools_guide,
        .codemode => build_options.codemode_guide,
        .git => build_options.git_guide,
        .ffmpeg => build_options.ffmpeg_guide,
        .hashline => build_options.hashline_guide,
        .plugins => build_options.plugin_guide,
        .examples => build_options.plugin_examples,
    } };
    if (parsed.show_upgrade) return .upgrade;

    var cfg = try config.discover(alloc, io, dir, parsed, env);
    errdefer cfg.deinit(alloc);
    const mode = selectMode(parsed, cfg);
    if (mode == .print and parsed.prompt == null) return error.MissingPrintPrompt;

    return .{
        .run = .{
            .io = io,
            .mode = mode,
            .prompt = parsed.prompt,
            .cfg = cfg,
            .config_source = .{ .parsed = parsed, .env = env },
            .home = env.home,
            .tmp_dir = env.tmpDir(),
            .state_dir = env.state_dir,
            .xdg_state_home = env.xdg_state_home,
            .session = parsed.session,
            .no_session = parsed.no_session,
            .tool_mask = parsed.tool_mask,
            .thinking = parsed.thinking,
            .verbose = parsed.verbose,
            .yolo = parsed.yolo,
            .system_prompt = parsed.system_prompt,
            .append_system_prompt = parsed.append_system_prompt,
            .max_turns = parsed.max_turns,
        },
    };
}

pub fn selectMode(parsed: Args.Parsed, cfg: config.Config) Args.Mode {
    if (parsed.mode_set) return parsed.mode;
    return cfg.mode;
}

pub const help_text =
    \\Usage: pz [OPTIONS] [tui|interactive|print|json|rpc]
    \\       pz resume [--last | ID] [OPTIONS]
    \\
    \\Commands:
    \\  resume [ID]                 Resume a session (picker by default)
    \\      --last                  Continue the most recent session
    \\
    \\Modes:
    \\  tui                         Interactive terminal mode (default)
    \\  interactive                 Alias for tui
    \\  print <PROMPT>              Headless print mode
    \\  json [PROMPT]               JSONL events; reads plain text lines when PROMPT is omitted
    \\  rpc                         pz command objects over JSONL stdin/stdout
    \\
    \\Options:
    \\  -m, --mode <tui|interactive|print|json|rpc>
    \\                             Select mode
    \\  -p, --prompt <TEXT>         Prompt text (required for print; optional seed for json)
    \\  -C, --config <PATH>         Config file path
    \\      --no-config             Disable config file loading
    \\  -c, --continue              Continue most recent session for this directory
    \\  -r, --resume                Select a session to resume for this directory
    \\      --session <ID|PATH>     Use a specific session ID or .jsonl path
    \\      --no-session            Disable session persistence
    \\      --model <MODEL>         Override model id
    \\      --models <LIST>         Comma-separated model list for cycling
    \\      --provider <PROVIDER>   Override provider id
    \\      --session-dir <PATH>    Override session directory
    \\      --provider-cmd <CMD>    Override provider transport command
    \\      --tools <LIST>          Enable comma-separated built-in tool names
    \\                             See --docs=tools for the supported selection
    \\      --no-tools              Disable all built-in tools
    \\      --thinking <LEVEL>      Thinking level (off,minimal,low,medium,high,xhigh,max; default: off when supported)
    \\      --max-turns <N>          Limit agent loop turns (0=unlimited)
    \\      --verbose               Show metadata in print mode
    \\      --yolo                  No approval prompts; bash runs without sandbox (blocked by signed policy)
    \\      --system-prompt <TEXT>   Override system prompt
    \\      --append-system-prompt <TEXT>
    \\                             Append to system prompt
    \\      --changelog             Show changelog
    \\      --docs[=TOPIC]          Show bundled docs (default: guide)
    \\                             Topics: guide, config, sessions, automation, tools,
    \\                             workers, web, lsp, mcp, codemode, git, ffmpeg,
    \\                             hashline, plugins, examples
    \\      --upgrade               Self-update to latest release
    \\  -h, --help                  Show help
    \\  -V, --version               Show version
;

pub const version_text = "pz " ++ version ++ " (" ++ git_hash ++ ")\n";
pub const changelog_text = changelog ++ "\n";

test "cli returns help and version commands" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var help_cmd = try parse(std.testing.allocator, std.testing.io, tmp.dir, &.{"--help"}, .{});
    defer help_cmd.deinit(std.testing.allocator);
    switch (help_cmd) {
        .help => |txt| try std.testing.expect(std.mem.indexOf(u8, txt, "Usage: pz") != null),
        else => return error.TestUnexpectedResult,
    }

    var ver_cmd = try parse(std.testing.allocator, std.testing.io, tmp.dir, &.{"--version"}, .{});
    defer ver_cmd.deinit(std.testing.allocator);
    switch (ver_cmd) {
        .version => |txt| try std.testing.expectEqualStrings(version_text, txt),
        else => return error.TestUnexpectedResult,
    }
}

test "cli returns upgrade command" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var cmd = try parse(std.testing.allocator, std.testing.io, tmp.dir, &.{"--upgrade"}, .{});
    defer cmd.deinit(std.testing.allocator);
    try std.testing.expect(cmd == .upgrade);
}

test "cli serves bundled documentation without loading settings" {
    const alloc = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    for ([_]struct { flag: []const u8, expected: []const u8 }{
        .{ .flag = "--docs", .expected = build_options.user_guide },
        .{ .flag = "--docs=config", .expected = build_options.config_guide },
        .{ .flag = "--docs=sessions", .expected = build_options.sessions_guide },
        .{ .flag = "--docs=automation", .expected = build_options.automation_guide },
        .{ .flag = "--docs=workers", .expected = build_options.workers_guide },
        .{ .flag = "--docs=web", .expected = build_options.web_guide },
        .{ .flag = "--docs=lsp", .expected = build_options.lsp_guide },
        .{ .flag = "--docs=mcp", .expected = build_options.mcp_guide },
        .{ .flag = "--docs=tools", .expected = build_options.tools_guide },
        .{ .flag = "--docs=codemode", .expected = build_options.codemode_guide },
        .{ .flag = "--docs=git", .expected = build_options.git_guide },
        .{ .flag = "--docs=ffmpeg", .expected = build_options.ffmpeg_guide },
        .{ .flag = "--docs=hashline", .expected = build_options.hashline_guide },
        .{ .flag = "--docs=plugins", .expected = build_options.plugin_guide },
        .{ .flag = "--docs=examples", .expected = build_options.plugin_examples },
    }) |example| {
        var cmd = try parse(alloc, std.testing.io, tmp.dir, &.{ "--config", "missing.json", example.flag }, .{});
        defer cmd.deinit(alloc);
        switch (cmd) {
            .docs => |text| try std.testing.expectEqualStrings(example.expected, text),
            else => return error.TestUnexpectedResult,
        }
    }
}

test "cli mode dispatch uses config mode when mode flag absent" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.createDirPath(std.testing.io, ".pz");
    try tmp.dir.writeFile(std.testing.io, .{
        .sub_path = config.auto_cfg_path,
        .data = "{\"mode\":\"print\"}",
    });

    var cmd = try parse(std.testing.allocator, std.testing.io, tmp.dir, &.{ "--prompt", "ship" }, .{});
    defer cmd.deinit(std.testing.allocator);

    switch (cmd) {
        .run => |run| {
            try std.testing.expect(run.mode == .print);
            try std.testing.expect(run.prompt != null);
            try std.testing.expectEqualStrings("ship", run.prompt.?);
        },
        else => return error.TestUnexpectedResult,
    }
}

test "cli config-driven json mode does not require prompt" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.createDirPath(std.testing.io, ".pz");
    try tmp.dir.writeFile(std.testing.io, .{
        .sub_path = config.auto_cfg_path,
        .data = "{\"mode\":\"json\",\"model\":\"cfg-model\",\"provider\":\"cfg-provider\"}",
    });

    var cmd = try parse(std.testing.allocator, std.testing.io, tmp.dir, &.{}, .{});
    defer cmd.deinit(std.testing.allocator);

    switch (cmd) {
        .run => |run| {
            try std.testing.expect(run.mode == .json);
            try std.testing.expect(run.prompt == null);
            try std.testing.expectEqualStrings("cfg-model", run.cfg.model);
            try std.testing.expectEqualStrings("cfg-provider", run.cfg.provider);
        },
        else => return error.TestUnexpectedResult,
    }
}

test "cli mode dispatch applies mode flag over config and env" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.createDirPath(std.testing.io, ".pz");
    try tmp.dir.writeFile(std.testing.io, .{
        .sub_path = config.auto_cfg_path,
        .data = "{\"mode\":\"print\"}",
    });

    var cmd = try parse(std.testing.allocator, std.testing.io, tmp.dir, &.{"--tui"}, .{
        .mode = "print",
    });
    defer cmd.deinit(std.testing.allocator);

    switch (cmd) {
        .run => |run| try std.testing.expect(run.mode == .tui),
        else => return error.TestUnexpectedResult,
    }
}

test "cli propagates session and tool selections to run command" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var cmd = try parse(std.testing.allocator, std.testing.io, tmp.dir, &.{ "--continue", "--tools", "read,bash" }, .{});
    defer cmd.deinit(std.testing.allocator);

    switch (cmd) {
        .run => |run| {
            try std.testing.expect(std.meta.activeTag(run.session) == .cont);
            try std.testing.expect(!run.no_session);
            try std.testing.expectEqual(
                @import("../core.zig").tools.builtin.mask_read |
                    @import("../core.zig").tools.builtin.mask_bash,
                run.tool_mask,
            );
        },
        else => return error.TestUnexpectedResult,
    }
}

test "cli parse carries ca_file from config" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.createDirPath(std.testing.io, ".pz");
    try tmp.dir.writeFile(std.testing.io, .{
        .sub_path = config.auto_cfg_path,
        .data = "{\"ca_file\":\"/etc/pz/cli.pem\"}",
    });

    var cmd = try parse(std.testing.allocator, std.testing.io, tmp.dir, &.{}, .{});
    defer cmd.deinit(std.testing.allocator);

    switch (cmd) {
        .run => |run| {
            try std.testing.expect(run.cfg.ca_file != null);
            try std.testing.expectEqualStrings("/etc/pz/cli.pem", run.cfg.ca_file.?);
        },
        else => return error.TestUnexpectedResult,
    }
}
