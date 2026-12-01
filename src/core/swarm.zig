//! Session-local workers and addressed live mailboxes.
const std = @import("std");
const sys = @import("pz_io");
const providers = @import("providers/api.zig");
const audit = @import("audit.zig");
const tools = @import("tools.zig");

pub const max_workers = 8;
pub const max_messages = 64;
pub const max_text = 16 * 1024;
pub const max_message = 4096;

pub const Role = enum { general, sme, coder, test_engineer, reviewer };

pub const Args = struct {
    op: enum { spawn, send, recv, wait, stop, close, list },
    id: ?[]const u8 = null,
    prompt: ?[]const u8 = null,
    text: ?[]const u8 = null,
    role: Role = .general,
    timeout_ms: ?u32 = null,
    idle_timeout_ms: ?u32 = null,
    inference: ?providers.Inference = null,
};

fn monotonicMs() i64 {
    return std.Io.Clock.awake.now(sys.io).toMilliseconds();
}

pub const Progress = struct {
    ctx: *anyopaque,
    emit: *const fn (*anyopaque, tools.WorkerProgress) anyerror!void,

    fn report(self: Progress, value: tools.WorkerProgress) !void {
        try self.emit(self.ctx, value);
    }
};

const Message = struct {
    from: []u8,
    text: []u8,
};

pub const Member = struct {
    team: *Team,
    id: []const u8,
    role: Role = .general,
    worker: ?*Worker = null,
    inference: ?providers.Inference = null,
    canceled: std.atomic.Value(bool) = .init(false),
    abort: providers.AbortSlot = .{},
    activity: std.atomic.Value(tools.WorkerProgress.Activity) = .init(.starting),
    last_activity_tick: std.atomic.Value(i64) = .init(0),
    inbox: std.ArrayList(Message) = .empty,

    pub fn isCanceled(self: *const Member) bool {
        return self.canceled.load(.acquire);
    }

    pub fn setActivity(self: *Member, value: tools.WorkerProgress.Activity) void {
        const timer = if (self.worker) |worker| if (worker.idle_timeout_ms != 0) worker else null else null;
        if (timer) |worker| worker.timer_mu.lockUncancelable(sys.io);
        defer if (timer) |worker| worker.timer_mu.unlock(sys.io);
        self.last_activity_tick.store(monotonicMs(), .release);
        self.activity.store(value, .release);
    }

    fn clear(self: *Member) void {
        for (self.inbox.items) |msg| {
            self.team.alloc.free(msg.from);
            self.team.alloc.free(msg.text);
        }
        self.inbox.deinit(self.team.alloc);
    }

    /// Compatibility interface for a single agent, using the same worker lifecycle
    /// and cancellable wait as swarm. Never joins a running worker on cancellation.
    pub fn runAgent(self: *Member, alloc: std.mem.Allocator, id: []const u8, prompt: []const u8, inference: ?providers.Inference, cancel: ?*tools.CancelSrc) ![]u8 {
        return self.runAgentWithProgress(alloc, id, prompt, inference, cancel, null, 0);
    }

    pub fn runAgentWithProgress(self: *Member, alloc: std.mem.Allocator, id: []const u8, prompt: []const u8, inference: ?providers.Inference, cancel: ?*tools.CancelSrc, progress: ?Progress, idle_timeout_ms: u32) ![]u8 {
        if (self.worker != null) return error.PolicyDenied;
        try self.team.spawn(id, prompt, inference, .general, true, idle_timeout_ms);
        const text = self.team.wait(self, alloc, id, 300000, cancel, progress) catch |err| {
            self.team.stop(id) catch {};
            if (progress) |report| {
                self.team.mu.lockUncancelable(sys.io);
                const status = if (self.team.find(id)) |worker| worker.progress(id) else null;
                self.team.mu.unlock(sys.io);
                if (status) |value| {
                    var terminal = value;
                    terminal.state = if (err == error.Canceled) .canceled else .failed;
                    report.report(terminal) catch {};
                }
            }
            return err;
        };
        errdefer alloc.free(text);
        defer self.team.close(id) catch {};
        self.team.mu.lockUncancelable(sys.io);
        const w = self.team.find(id).?;
        const failure = w.err;
        const canceled = w.state == .canceled;
        self.team.mu.unlock(sys.io);
        if (failure) |err| return err;
        if (canceled) return error.Canceled;
        return text;
    }

    pub fn run(self: *Member, alloc: std.mem.Allocator, args: Args, cancel: ?*tools.CancelSrc) ![]u8 {
        return self.runWithProgress(alloc, args, cancel, null);
    }

    pub fn runWithProgress(self: *Member, alloc: std.mem.Allocator, args: Args, cancel: ?*tools.CancelSrc, progress: ?Progress) ![]u8 {
        if ((args.timeout_ms orelse 0) > 300000 or (args.idle_timeout_ms != null and args.op != .spawn)) return error.InvalidArgs;
        return switch (args.op) {
            .spawn => blk: {
                if (self.worker != null) return error.PolicyDenied;
                try self.team.spawn(args.id orelse return error.InvalidArgs, args.prompt orelse return error.InvalidArgs, args.inference, args.role, false, args.idle_timeout_ms orelse 0);
                break :blk std.json.Stringify.valueAlloc(alloc, .{ .id = args.id.?, .state = "running" }, .{});
            },
            .send => blk: {
                try self.team.send(self, args.id orelse return error.InvalidArgs, args.text orelse return error.InvalidArgs);
                break :blk alloc.dupe(u8, "{\"sent\":true}");
            },
            .recv => blk: {
                if ((args.timeout_ms orelse 0) != 0) self.setActivity(.waiting_mail);
                defer self.setActivity(.running_tool);
                break :blk try self.team.recv(self, alloc, args.timeout_ms orelse 0, cancel);
            },
            .wait => self.team.wait(self, alloc, args.id orelse return error.InvalidArgs, args.timeout_ms orelse 30000, cancel, progress),
            .list => self.team.list(alloc),
            .stop => blk: {
                if (self.worker != null) return error.PolicyDenied;
                try self.team.stop(args.id orelse return error.InvalidArgs);
                break :blk alloc.dupe(u8, "{\"stop_requested\":true}");
            },
            .close => blk: {
                if (self.worker != null) return error.PolicyDenied;
                try self.team.close(args.id orelse return error.InvalidArgs);
                break :blk alloc.dupe(u8, "{\"closed\":true}");
            },
        };
    }
};

const Worker = struct {
    member: Member,
    prompt: []u8,
    thread: ?std.Thread = null,
    state: tools.WorkerProgress.State = .running,
    ephemeral: bool,
    idle_timeout_ms: u32,
    timer_mu: std.Io.Mutex = .init,
    timer_done: bool = false,
    idle_expired: bool = false,
    output: ?[]u8 = null,
    truncated: bool = false,
    err: ?anyerror = null,
    started_ms: i64,
    started_tick: i64,
    ended_ms: ?i64 = null,
    ended_tick: ?i64 = null,

    fn progress(self: *const Worker, id: []const u8) tools.WorkerProgress {
        const now = self.ended_tick orelse monotonicMs();
        const last_activity = @max(self.started_tick, self.member.last_activity_tick.load(.acquire));
        return .{
            .id = id,
            .state = self.state,
            .activity = self.member.activity.load(.acquire),
            .elapsed_ms = @max(0, now - self.started_tick),
            .idle_ms = @max(0, now - last_activity),
        };
    }

    fn watchIdle(self: *Worker) void {
        while (true) {
            self.timer_mu.lockUncancelable(sys.io);
            if (self.timer_done or self.member.isCanceled()) {
                self.timer_mu.unlock(sys.io);
                return;
            }
            const activity = self.member.activity.load(.acquire);
            const last = self.member.last_activity_tick.load(.acquire);
            const expired = (activity == .waiting_provider or activity == .responding) and
                monotonicMs() - last >= self.idle_timeout_ms;
            if (expired) {
                self.idle_expired = true;
                self.member.canceled.store(true, .release);
            }
            self.timer_mu.unlock(sys.io);
            if (expired) {
                self.member.abort.abort();
                return;
            }
            std.Io.sleep(sys.io, .fromMilliseconds(@min(self.idle_timeout_ms, 25)), .awake) catch return;
        }
    }

    fn execute(self: *Worker, alloc: std.mem.Allocator, out: *std.Io.Writer) !void {
        const timer: ?std.Thread = if (self.idle_timeout_ms == 0) null else try std.Thread.spawn(.{}, watchIdle, .{self});
        defer if (timer) |thread| {
            self.timer_mu.lockUncancelable(sys.io);
            self.timer_done = true;
            self.timer_mu.unlock(sys.io);
            thread.join();
        };
        const team = self.member.team;
        try team.exec(team.ctx, alloc, &self.member, self.prompt, out);
    }

    fn run(self: *Worker) void {
        const team = self.member.team;
        var arena = std.heap.ArenaAllocator.init(team.alloc);
        defer arena.deinit();
        var out = std.Io.Writer.Allocating.init(arena.allocator());
        defer out.deinit();
        var failure: ?anyerror = null;
        self.execute(arena.allocator(), &out.writer) catch |err| {
            failure = err;
        };
        team.mu.lockUncancelable(sys.io);
        defer team.mu.unlock(sys.io);
        defer self.ended_tick = monotonicMs();
        const safe = audit.redactTextAlloc(team.alloc, out.written(), .@"pub") catch |err| {
            self.err = err;
            self.state = .failed;
            self.ended_ms = sys.nowMs();
            return;
        };
        defer team.alloc.free(safe);
        const kept = tools.truncate.apply(safe, 8192);
        self.truncated = kept.truncated;
        self.output = team.alloc.dupe(u8, kept.chunk) catch |err| {
            self.err = err;
            self.state = .failed;
            self.ended_ms = sys.nowMs();
            return;
        };
        self.err = if (self.idle_expired) error.ProviderIdleTimeout else failure;
        self.state = if (self.idle_expired) .failed else if (self.member.isCanceled()) .canceled else if (failure != null) .failed else .done;
        self.ended_ms = sys.nowMs();
    }
};

pub const Team = struct {
    /// Must be safe for concurrent worker allocations.
    alloc: std.mem.Allocator,
    ctx: *anyopaque,
    exec: *const fn (*anyopaque, std.mem.Allocator, *Member, []const u8, *std.Io.Writer) anyerror!void,
    check: *const fn (*anyopaque, []const u8) anyerror!void,
    mu: std.Io.Mutex = .init,
    workers: [max_workers]?*Worker = @splat(null),
    root: Member = undefined,

    pub fn parent(self: *Team) *Member {
        self.root = .{ .team = self, .id = "parent" };
        return &self.root;
    }

    pub fn deinit(self: *Team) void {
        for (self.workers) |maybe| if (maybe) |w| {
            w.member.canceled.store(true, .release);
            w.member.abort.abort();
        };
        for (self.workers) |maybe| if (maybe) |w| {
            if (w.thread) |thread| thread.join();
        };
        for (&self.workers) |*slot| if (slot.*) |w| {
            self.free(w);
            slot.* = null;
        };
        self.root.clear();
    }

    fn free(self: *Team, w: *Worker) void {
        w.member.clear();
        self.alloc.free(w.member.id);
        self.alloc.free(w.prompt);
        if (w.member.inference) |inference| {
            self.alloc.free(inference.model);
            if (inference.provider) |provider| self.alloc.free(provider);
        }
        if (w.output) |output| self.alloc.free(output);
        self.alloc.destroy(w);
    }

    fn find(self: *Team, id: []const u8) ?*Worker {
        for (self.workers) |maybe| if (maybe) |w| {
            if (std.mem.eql(u8, id, w.member.id)) return w;
        };
        return null;
    }

    fn spawn(self: *Team, id: []const u8, prompt: []const u8, inference: ?providers.Inference, role: Role, ephemeral: bool, idle_timeout_ms: u32) !void {
        if (idle_timeout_ms > 300000) return error.InvalidArgs;
        if (id.len == 0 or id.len > 64 or std.mem.eql(u8, id, "parent") or prompt.len == 0 or prompt.len > max_text) return error.InvalidArgs;
        for (id) |c| if (!std.ascii.isAlphanumeric(c) and c != '-' and c != '_') return error.InvalidArgs;
        try self.check(self.ctx, id);
        self.mu.lockUncancelable(sys.io);
        defer self.mu.unlock(sys.io);
        // Foreground calls that were canceled leave the terminal status
        // available until the next launch, then release their worker slots.
        for (&self.workers) |*slot| if (slot.*) |old| {
            if (old.ephemeral and old.state != .running) {
                if (old.thread) |thread| thread.join();
                self.free(old);
                slot.* = null;
            }
        };
        if (self.find(id) != null) return error.DuplicateAgent;
        for (&self.workers) |*slot| if (slot.* == null) {
            const w = try self.alloc.create(Worker);
            errdefer self.alloc.destroy(w);
            const name = try self.alloc.dupe(u8, id);
            errdefer self.alloc.free(name);
            const task = try self.alloc.dupe(u8, prompt);
            errdefer self.alloc.free(task);
            w.* = .{ .member = .{ .team = self, .id = name, .role = role }, .prompt = task, .started_ms = sys.nowMs(), .started_tick = monotonicMs(), .ephemeral = ephemeral, .idle_timeout_ms = idle_timeout_ms };
            if (inference) |settings| {
                const model = try self.alloc.dupe(u8, settings.model);
                errdefer self.alloc.free(model);
                const provider = if (settings.provider) |value| try self.alloc.dupe(u8, value) else null;
                w.member.inference = settings;
                w.member.inference.?.model = model;
                w.member.inference.?.provider = provider;
            }
            errdefer if (w.member.inference) |settings| {
                self.alloc.free(settings.model);
                if (settings.provider) |provider| self.alloc.free(provider);
            };
            w.member.worker = w;
            w.thread = try std.Thread.spawn(.{}, Worker.run, .{w});
            slot.* = w;
            return;
        };
        return error.AgentLimit;
    }

    fn send(self: *Team, from: *Member, id: []const u8, text: []const u8) !void {
        if (text.len == 0 or text.len > max_message) return error.InvalidArgs;
        self.mu.lockUncancelable(sys.io);
        defer self.mu.unlock(sys.io);
        const to = if (std.mem.eql(u8, id, "parent")) &self.root else blk: {
            const w = self.find(id) orelse return error.UnknownAgent;
            if (w.state != .running) return error.AgentFinished;
            break :blk &w.member;
        };
        if (to.inbox.items.len >= max_messages) return error.MailboxFull;
        const sender = try self.alloc.dupe(u8, from.id);
        errdefer self.alloc.free(sender);
        const body = try audit.redactTextAlloc(self.alloc, text, .@"pub");
        errdefer self.alloc.free(body);
        try to.inbox.append(self.alloc, .{ .from = sender, .text = body });
    }

    fn pause(member: *Member, deadline: i64, cancel: ?*tools.CancelSrc) !void {
        if (member.isCanceled() or if (cancel) |flag| flag.isCanceled() else false) return error.Canceled;
        if (monotonicMs() >= deadline) return error.Timeout;
        try std.Io.sleep(sys.io, .fromMilliseconds(5), .awake);
    }

    fn recv(self: *Team, member: *Member, alloc: std.mem.Allocator, timeout_ms: u32, cancel: ?*tools.CancelSrc) ![]u8 {
        const deadline = monotonicMs() + timeout_ms;
        while (true) {
            self.mu.lockUncancelable(sys.io);
            if (member.inbox.items.len > 0 or timeout_ms == 0) {
                defer self.mu.unlock(sys.io);
                const count = @min(member.inbox.items.len, 1);
                const json = try std.json.Stringify.valueAlloc(alloc, .{ .messages = member.inbox.items[0..count] }, .{});
                if (count > 0) {
                    const msg = member.inbox.orderedRemove(0);
                    self.alloc.free(msg.from);
                    self.alloc.free(msg.text);
                }
                return json;
            }
            self.mu.unlock(sys.io);
            try pause(member, deadline, cancel);
        }
    }

    fn wait(self: *Team, member: *Member, alloc: std.mem.Allocator, id: []const u8, timeout_ms: u32, cancel: ?*tools.CancelSrc, progress: ?Progress) ![]u8 {
        if (std.mem.eql(u8, member.id, id)) return error.InvalidArgs;
        const deadline = monotonicMs() + timeout_ms;
        var next_report: i64 = 0;
        while (true) {
            self.mu.lockUncancelable(sys.io);
            const w = self.find(id) orelse {
                self.mu.unlock(sys.io);
                return error.UnknownAgent;
            };
            const status = w.progress(id);
            if (w.state != .running) {
                const result = std.json.Stringify.valueAlloc(alloc, .{ .id = w.member.id, .state = w.state, .text = w.output, .truncated = w.truncated, .err = if (w.err) |err| @errorName(err) else null, .started_ms = w.started_ms, .ended_ms = w.ended_ms }, .{});
                self.mu.unlock(sys.io);
                const text = try result;
                errdefer alloc.free(text);
                if (progress) |report| try report.report(status);
                return text;
            }
            self.mu.unlock(sys.io);
            if (progress) |report| {
                const now = monotonicMs();
                if (now >= next_report) {
                    try report.report(status);
                    next_report = now + 5000;
                }
            }
            pause(member, deadline, cancel) catch |err| {
                if (progress) |report| {
                    try report.report(status);
                }
                return err;
            };
        }
    }

    fn list(self: *Team, alloc: std.mem.Allocator) ![]u8 {
        self.mu.lockUncancelable(sys.io);
        defer self.mu.unlock(sys.io);
        var items: [max_workers]tools.WorkerProgress = undefined;
        var len: usize = 0;
        for (self.workers) |maybe| if (maybe) |w| {
            items[len] = w.progress(w.member.id);
            len += 1;
        };
        return std.json.Stringify.valueAlloc(alloc, items[0..len], .{});
    }

    fn stop(self: *Team, id: []const u8) !void {
        self.mu.lockUncancelable(sys.io);
        defer self.mu.unlock(sys.io);
        const w = self.find(id) orelse return error.UnknownAgent;
        w.member.canceled.store(true, .release);
        w.member.abort.abort();
    }

    fn close(self: *Team, id: []const u8) !void {
        self.mu.lockUncancelable(sys.io);
        defer self.mu.unlock(sys.io);
        for (&self.workers) |*slot| if (slot.*) |w| {
            if (!std.mem.eql(u8, id, w.member.id)) continue;
            if (w.state == .running) return error.AgentBusy;
            if (w.thread) |thread| thread.join();
            self.free(w);
            slot.* = null;
            return;
        };
        return error.UnknownAgent;
    }
};
