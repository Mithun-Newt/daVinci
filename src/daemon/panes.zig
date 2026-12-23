//! One pane's authoritative pipeline: PTY output is applied to the authority,
//! query replies join the pane input FIFO, and one sequenced event reaches
//! every attached view. Only the daemon runs this; mirrors never reply.

const std = @import("std");
const model = @import("model");
const pty = @import("pty");
const terminal = @import("terminal");
const limits = @import("protocol").limits;
const event_loop = @import("event-loop.zig");
const EventLoop = event_loop.EventLoop;
const PaneHandle = event_loop.PaneHandle;
const Allocator = std.mem.Allocator;

/// Bound on one mutation so a single PTY read cannot stage more replies than
/// the authority queue holds. A split may land inside UTF-8 or a control
/// sequence; the engine's continuation tracking carries it to the next slice.
/// Slices also end after this many ESC bytes, which bounds staged replies
/// without penalizing ordinary output.
pub const feed_slice_max = 16 * 1024;
pub const feed_queries_per_slice = 64;

pub const terminal_limits: terminal.Limits = .{
    .continuation_bytes = limits.parser_continuation_max,
    .scrollback_bytes = limits.scrollback_per_pane_max,
    .image_bytes = limits.image_data_per_pane_max,
};

/// A live event. `output` borrows the caller's bytes for the duration of the
/// callback; a subscriber must copy what it needs before returning.
pub const Event = union(enum) {
    output: []const u8,
    resize: terminal.Size,
};

/// Return false to end the subscription. The callback runs on the daemon
/// thread and must not re-enter this pane.
pub const Subscriber = struct {
    context: *anyopaque,
    send: *const fn (context: *anyopaque, sequence: u64, event: Event) bool,
};

const SubscriberSlot = struct {
    id: u64,
    subscriber: Subscriber,
};

pub const FeedError = terminal.Error || error{
    PaneClosed,
    ReplyOverflow,
    ReplyInputUnavailable,
    ReplyQueueFull,
    ReplyWriteClosed,
    ReplyRegister,
    SequenceExhausted,
};

/// The title and progress a program reported, with the PTY foreground
/// process group that owned the terminal when the daemon applied it. One
/// slot each: a burst of reports overwrites rather than allocates.
pub const ProgramInfo = struct {
    pub const Progress = struct {
        state: terminal.Effects.Progress.State,
        percent: ?u8,
        pgid: ?c.pid_t,
    };

    title_bytes: [terminal.Effects.Queue.title_limit]u8 = undefined,
    title_len: usize = 0,
    title_pgid: ?c.pid_t = null,
    progress: ?Progress = null,

    pub fn recordTitle(self: *ProgramInfo, value: []const u8, foreground: ?c.pid_t) void {
        const len = @min(value.len, self.title_bytes.len);
        @memcpy(self.title_bytes[0..len], value[0..len]);
        self.title_len = len;
        self.title_pgid = foreground;
    }

    pub fn title(self: *const ProgramInfo, foreground: ?c.pid_t) ?[]const u8 {
        if (self.title_len == 0) return null;
        const owner = self.title_pgid orelse return null;
        const current = foreground orelse return null;
        if (owner != current) return null;
        return self.title_bytes[0..self.title_len];
    }

    pub fn recordProgress(
        self: *ProgramInfo,
        report: terminal.Effects.Progress,
        foreground: ?c.pid_t,
    ) void {
        if (report.state == .remove) {
            self.progress = null;
            return;
        }
        self.progress = .{
            .state = report.state,
            .percent = report.percent,
            .pgid = foreground,
        };
    }

    /// Returns the progress only while the group that set it still owns the
    /// terminal. A different foreground group clears the stale slot, so a
    /// reused group id can never inherit it.
    /// A full reset clears the terminal's title and progress. The daemon
    /// clears its copies in the same loop turn as the reset.
    pub fn reset(self: *ProgramInfo) void {
        self.title_len = 0;
        self.title_pgid = null;
        self.progress = null;
    }

    pub fn reportedProgress(self: *ProgramInfo, foreground: ?c.pid_t) ?Progress {
        const value = self.progress orelse return null;
        const current = foreground orelse {
            self.progress = null;
            return null;
        };
        const owner = value.pgid orelse {
            self.progress = null;
            return null;
        };
        if (owner != current) {
            self.progress = null;
            return null;
        }
        return value;
    }
};

pub const Pane = struct {
    gpa: Allocator,
    loop: *EventLoop,
    id: model.Id,
    handle: ?PaneHandle,
    size: terminal.Size,
    authority: *terminal.Authority,
    effects: *terminal.Effects.Queue,
    last_sequence: u64 = 0,
    next_subscriber: u64 = 1,
    subscribers: [limits.clients_max]?SubscriberSlot = @splat(null),
    reply_error: ?FeedError = null,
    closed: bool = false,
    /// Set once the direct child is reaped. The pane stays readable so a
    /// script can still collect its final screen and exit status.
    exit_status: ?pty.ExitStatus = null,
    /// Monotonic count of prompt starts seen in the authoritative terminal.
    prompt_count: u64 = 0,
    /// The program facts `pane.info` reports: the last title and progress,
    /// each with the foreground process group that owned the terminal when
    /// the daemon applied it. Untrusted bytes, never logged.
    program: ProgramInfo = .{},

    /// The foreground title only while the group that set it still owns the
    /// terminal; a program's title never sticks to a later prompt.
    pub fn title(self: *const Pane, foreground: ?c.pid_t) ?[]const u8 {
        return self.program.title(foreground);
    }

    /// The progress only while the group that set it still owns the terminal.
    pub fn progress(self: *Pane, foreground: ?c.pid_t) ?ProgramInfo.Progress {
        return self.program.reportedProgress(foreground);
    }

    /// The PTY's foreground process group for the effect being applied.
    fn sampledForeground(self: *const Pane) ?c.pid_t {
        const handle = self.handle orelse return null;
        return self.loop.foregroundGroup(handle);
    }

    /// Allocates the authority and its bounded effect queue. The pane joins
    /// the event loop through `attachHandle` once it owns a PaneHandle.
    pub fn create(gpa: Allocator, loop: *EventLoop, id: model.Id, size: pty.Size, theme: ?terminal.Theme) !*Pane {
        const effects = try terminal.Effects.Queue.init(gpa);
        errdefer effects.deinit(gpa);
        const authority = try terminal.Authority.initQueued(gpa, terminalSize(size), terminal_limits, effects);
        errdefer authority.deinit();
        // The viewer's theme is applied before the child can write its first
        // query. A pane created with no theme yet keeps the engine defaults.
        if (theme) |value| try authority.setTheme(value);

        const self = try gpa.create(Pane);
        self.* = .{
            .gpa = gpa,
            .loop = loop,
            .id = id,
            .handle = null,
            .size = terminalSize(size),
            .authority = authority,
            .effects = effects,
        };
        return self;
    }

    pub fn init(gpa: Allocator, loop: *EventLoop, handle: PaneHandle, id: model.Id, size: pty.Size, theme: ?terminal.Theme) !*Pane {
        const self = try create(gpa, loop, id, size, theme);
        self.attachHandle(handle);
        return self;
    }

    pub fn attachHandle(self: *Pane, handle: PaneHandle) void {
        self.handle = handle;
    }

    pub fn deinit(self: *Pane) void {
        self.closed = true;
        const gpa = self.gpa;
        self.authority.deinit();
        self.effects.deinit(gpa);
        gpa.destroy(self);
    }

    /// The last sequence assigned to an event. A later attach starts at this
    /// value and receives the next event as `last_sequence + 1`.
    pub fn sequence(self: *const Pane) u64 {
        return self.last_sequence;
    }

    /// Applies PTY output to the authority, writes every resulting terminal
    /// reply into the shared input FIFO, then publishes one sequenced output
    /// event per bounded slice. Replies never depend on subscribers.
    pub fn processOutput(self: *Pane, bytes: []const u8) FeedError!void {
        if (self.closed) return error.PaneClosed;
        if (self.handle == null) return error.PaneClosed;

        var offset: usize = 0;
        while (offset < bytes.len) {
            const end = feedSliceEnd(bytes, offset);
            const slice = bytes[offset..end];

            try self.authority.write(slice);
            self.reply_error = null;
            const drained = try self.authority.drain(.{
                .context = self,
                .reply = stageReply,
                .effect = countEffect,
                .clipboard_write = dropClipboard,
            });
            if (drained.reply_overflow) return error.ReplyOverflow;
            if (drained.reset) self.program.reset();
            if (self.reply_error) |err| return err;

            try self.publish(.{ .output = slice });
            offset = end;
        }
    }

    /// Apply the viewer's theme to this pane. A changed scheme stages the
    /// mode-2031 report through the same bounded reply queue as query answers,
    /// then drains it into the pane's shared input FIFO. A pane whose child is
    /// gone keeps the new defaults but has no program to notify.
    pub fn setTheme(self: *Pane, value: terminal.Theme) FeedError!void {
        if (self.closed) return error.PaneClosed;
        try self.authority.setTheme(value);
        if (self.handle == null) return;
        self.reply_error = null;
        const drained = try self.authority.drain(.{
            .context = self,
            .reply = stageReply,
            .effect = countEffect,
            .clipboard_write = dropClipboard,
        });
        if (drained.reply_overflow) return error.ReplyOverflow;
        if (drained.reset) self.program.reset();
        if (self.reply_error) |err| return err;
    }

    /// Broadcast a resize on the pane's ordered event stream after the
    /// authoritative terminal and PTY have accepted the new size.
    pub fn publishResize(self: *Pane, size: terminal.Size) FeedError!void {
        if (self.closed) return error.PaneClosed;
        try self.publish(.{ .resize = size });
    }

    /// Queue committed user bytes through the same per-pane FIFO as replies.
    pub fn sendUser(self: *Pane, bytes: []const u8) FeedError!void {
        if (self.closed) return error.PaneClosed;
        const handle = self.handle orelse return error.PaneClosed;
        self.loop.enqueueInput(handle, .user, bytes) catch |err| return translate(err);
    }

    /// Record the direct child's normalized status. Pending exit waits read
    /// this through their target after the loop has already drained output.
    pub fn recordExit(self: *Pane, status: pty.ExitStatus) void {
        self.exit_status = status;
    }

    pub fn promptCount(self: *const Pane) u64 {
        return self.prompt_count;
    }

    /// Registers a view. The pane assigns a never-reused connection-local ID
    /// so the caller can detach it later.
    pub fn subscribe(self: *Pane, context: *anyopaque, send: *const fn (*anyopaque, u64, Event) bool) error{SubscriberLimit}!u64 {
        for (&self.subscribers) |*slot| {
            if (slot.* != null) continue;
            if (self.next_subscriber == 0 or self.next_subscriber == std.math.maxInt(u64))
                return error.SubscriberLimit;
            const id = self.next_subscriber;
            self.next_subscriber += 1;
            slot.* = .{ .id = id, .subscriber = .{ .context = context, .send = send } };
            return id;
        }
        return error.SubscriberLimit;
    }

    pub fn unsubscribe(self: *Pane, id: u64) void {
        for (&self.subscribers) |*slot| {
            if (slot.*) |entry| {
                if (entry.id == id) slot.* = null;
            }
        }
    }

    fn publish(self: *Pane, event: Event) FeedError!void {
        if (self.last_sequence == std.math.maxInt(u64)) return error.SequenceExhausted;
        self.last_sequence += 1;
        const assigned = self.last_sequence;
        for (&self.subscribers) |*slot| {
            const entry = slot.* orelse continue;
            if (!entry.subscriber.send(entry.subscriber.context, assigned, event)) slot.* = null;
        }
    }

    fn stageReply(context: *anyopaque, bytes: []const u8) void {
        const self: *Pane = @ptrCast(@alignCast(context));
        if (self.reply_error != null) return;
        const handle = self.handle orelse {
            self.reply_error = error.ReplyInputUnavailable;
            return;
        };
        self.loop.enqueueInput(handle, .reply, bytes) catch |err| {
            self.reply_error = translate(err);
        };
    }
};

fn feedSliceEnd(bytes: []const u8, offset: usize) usize {
    const limit = @min(offset + feed_slice_max, bytes.len);
    var escapes: usize = 0;
    var index = offset;
    while (index < limit) : (index += 1) {
        if (bytes[index] != 0x1b) continue;
        escapes += 1;
        if (escapes == feed_queries_per_slice) return index + 1;
    }
    return limit;
}

fn translate(err: anyerror) FeedError {
    return switch (err) {
        error.InputNotConfigured, error.StalePane => error.ReplyInputUnavailable,
        error.QueueFull => error.ReplyQueueFull,
        error.WriteClosed => error.ReplyWriteClosed,
        error.Register, error.ProcessGone => error.ReplyRegister,
        error.OutOfMemory => error.OutOfMemory,
        else => error.ReplyInputUnavailable,
    };
}

fn countEffect(context: *anyopaque, effect: terminal.Effects.Effect) void {
    const self: *Pane = @ptrCast(@alignCast(context));
    switch (effect) {
        .semantic_prompt => |prompt| switch (prompt) {
            .prompt_start => self.prompt_count +|= 1,
            else => {},
        },
        .title => |value| self.program.recordTitle(value, self.sampledForeground()),
        .progress => |report| self.program.recordProgress(report, self.sampledForeground()),
        else => {},
    }
}

fn dropClipboard(_: *anyopaque, _: terminal.Effects.ViewToken, _: terminal.Effects.ClipboardWrite) void {}

fn terminalSize(size: pty.Size) terminal.Size {
    return .{
        .grid = .{ .columns = size.cols, .rows = size.rows },
        .cell_width_px = size.x_pixels,
        .cell_height_px = size.y_pixels,
    };
}

const testing = std.testing;
const c = std.c;

extern "c" fn cfmakeraw(settings: *c.termios) void;

const test_size: pty.Size = .{ .cols = 80, .rows = 24 };
const test_id = model.Id.fromInt(1);
const poll: c.timespec = .{ .sec = 0, .nsec = 0 };

test "pane info: a title belongs to the foreground process group" {
    var info: ProgramInfo = .{};
    info.recordTitle("shell-title", 10);
    try testing.expectEqualStrings("shell-title", info.title(10).?);
    try testing.expect(info.title(11) == null);
    try testing.expect(info.title(null) == null);

    // A program's title is not shown after it leaves the foreground.
    info.recordTitle("program-title", 20);
    try testing.expectEqualStrings("program-title", info.title(20).?);
    try testing.expect(info.title(10) == null);

    // The shell sets a new title at its prompt, so it is reported again.
    info.recordTitle("new-shell-title", 10);
    try testing.expectEqualStrings("new-shell-title", info.title(10).?);
    try testing.expect(info.title(20) == null);
}

test "pane info: progress belongs to the setting process group" {
    var info: ProgramInfo = .{};
    info.recordProgress(.{ .state = .set, .percent = 50 }, 20);
    const found = info.reportedProgress(20) orelse return error.MissingProgress;
    try testing.expectEqual(terminal.Effects.Progress.State.set, found.state);
    try testing.expectEqual(@as(?u8, 50), found.percent);

    // The group leaves the foreground: one sample clears the slot.
    try testing.expect(info.reportedProgress(10) == null);
    try testing.expect(info.reportedProgress(20) == null);

    // OSC 9;4;0 removes the report for the same group.
    info.recordProgress(.{ .state = .set, .percent = 10 }, 20);
    info.recordProgress(.{ .state = .remove, .percent = null }, 20);
    try testing.expect(info.reportedProgress(20) == null);

    // A report with no known owner is never reported.
    info.recordProgress(.{ .state = .indeterminate, .percent = null }, null);
    try testing.expect(info.reportedProgress(20) == null);

    // The contract states map to the daemon's enum.
    info.recordProgress(.{ .state = .failed, .percent = 90 }, 30);
    const failed = info.reportedProgress(30) orelse return error.MissingProgress;
    try testing.expectEqual(terminal.Effects.Progress.State.failed, failed.state);

    // A burst of reports overwrites one slot; the last report wins.
    for (0..200) |_| info.recordProgress(.{ .state = .set, .percent = 1 }, 30);
    info.recordProgress(.{ .state = .set, .percent = 73 }, 30);
    const latest = info.reportedProgress(30) orelse return error.MissingProgress;
    try testing.expectEqual(@as(?u8, 73), latest.percent);
}

test "pane info: a full terminal reset clears the title and progress" {
    var fixture = try Fixture.init();
    defer fixture.deinit();

    fixture.pane.program.recordTitle("notes", 5);
    fixture.pane.program.recordProgress(.{ .state = .set, .percent = 50 }, 5);
    try testing.expectEqualStrings("notes", fixture.pane.title(5).?);
    try testing.expect(fixture.pane.program.reportedProgress(5) != null);

    try fixture.pane.processOutput("\x1bc");
    try testing.expect(fixture.pane.title(5) == null);
    try testing.expect(fixture.pane.program.reportedProgress(5) == null);
}

const Fixture = struct {
    loop: *EventLoop,
    pane: *Pane,
    handle: PaneHandle,
    slave: c.fd_t,
    slave_path: [128:0]u8 = @splat(0),
    slave_path_len: usize = 0,

    fn init() !Fixture {
        // The pane retains this address, so the loop must outlive the local
        // fixture frame rather than move with the returned struct.
        const loop = try testing.allocator.create(EventLoop);
        errdefer testing.allocator.destroy(loop);
        loop.* = try EventLoop.init(testing.allocator);
        errdefer loop.deinit();

        var opened = try pty.Pty.openWithSlave(test_size, null);
        errdefer _ = c.close(opened.slave);
        // Raw mode keeps replies written to the master from being echoed
        // back as PTY output, matching a program that reads query replies.
        var settings: c.termios = undefined;
        if (c.tcgetattr(opened.slave, &settings) != 0) return error.Termios;
        cfmakeraw(&settings);
        if (c.tcsetattr(opened.slave, .NOW, &settings) != 0) return error.Termios;
        const handle = loop.addPane(opened.pty) catch |err| {
            opened.pty.close();
            return err;
        };
        errdefer loop.removePane(handle) catch {};

        const pane = try Pane.init(testing.allocator, loop, handle, test_id, test_size, null);
        errdefer pane.deinit();

        const flags = c.fcntl(opened.slave, c.F.GETFL);
        if (flags == -1) return error.DescriptorFlags;
        const nonblock: c_int = @bitCast(c.O{ .NONBLOCK = true });
        if (c.fcntl(opened.slave, c.F.SETFL, flags | nonblock) == -1) return error.DescriptorFlags;

        const path = opened.pty.slavePath();
        const len = @min(path.len, 127);
        var fixture: Fixture = .{ .loop = loop, .pane = pane, .handle = handle, .slave = opened.slave };
        @memcpy(fixture.slave_path[0..len], path[0..len]);
        fixture.slave_path_len = len;
        return fixture;
    }

    fn deinit(self: *Fixture) void {
        self.pane.deinit();
        self.loop.removePane(self.handle) catch {};
        _ = c.close(self.slave);
        self.loop.deinit();
        testing.allocator.destroy(self.loop);
    }

    /// Run turns and read everything the PTY wrote back until at least
    /// `minimum` bytes arrive. The final idle turns make a duplicate reply
    /// visible before the assertion checks the exact total.
    fn readReplies(self: *Fixture, out: *std.ArrayList(u8), minimum: usize) !void {
        var idle: usize = 0;
        // A missing reply must fail the test, never spin forever. Each turn
        // can flush the whole pending queue, so this bound is far above the
        // turns a working pane needs even on a loaded machine.
        var turns: usize = 0;
        while (out.items.len < minimum or idle < 8) {
            turns += 1;
            if (turns > 10_000) return error.NoReplies;
            const before = out.items.len;
            var noop: Noop = .{};
            try self.loop.runOnce(&poll, &noop);

            var buffer: [4096]u8 = undefined;
            while (true) {
                const count = c.read(self.slave, &buffer, buffer.len);
                if (count > 0) {
                    try out.appendSlice(testing.allocator, buffer[0..@intCast(count)]);
                    continue;
                }
                if (count < 0 and c.errno(count) == .AGAIN) break;
                if (count == 0) break;
                if (c.errno(count) == .INTR) continue;
                return error.ReadFailed;
            }
            if (out.items.len == before) idle += 1 else idle = 0;
            if (out.items.len > minimum + 8 * 1024) return error.TooManyReplies;
        }
    }
};

const Noop = struct {
    pub fn onControl(_: *Noop, _: *EventLoop, _: event_loop.ControlHandle, _: event_loop.ControlReady) !void {
        return error.UnexpectedControl;
    }
    pub fn onOutput(_: *Noop, _: *EventLoop, _: PaneHandle, _: []const u8) !void {
        return error.UnexpectedOutput;
    }
    pub fn onStop(_: *Noop, _: *EventLoop, _: PaneHandle, _: event_loop.Stop, _: bool) !void {
        return error.UnexpectedStop;
    }
};

const Counter = struct {
    count: usize = 0,
    bytes: usize = 0,
    first_sequence: u64 = 0,
    last_sequence: u64 = 0,
    contiguous: bool = true,

    fn send(context: *anyopaque, sequence: u64, event: Event) bool {
        const self: *Counter = @ptrCast(@alignCast(context));
        const len = switch (event) {
            .output => |output| output.len,
            .resize => 0,
        };
        if (self.count == 0) {
            self.first_sequence = sequence;
        } else if (sequence != self.last_sequence + 1) {
            self.contiguous = false;
        }
        self.last_sequence = sequence;
        self.count += 1;
        self.bytes += len;
        return true;
    }
};

fn fillQueries(buffer: []u8) void {
    const query = "\x1b[6n";
    var offset: usize = 0;
    while (offset + query.len <= buffer.len) : (offset += query.len)
        @memcpy(buffer[offset..][0..query.len], query);
}

fn expectReplies(bytes: []const u8, count: usize) !void {
    const expected = "\x1b[1;1R";
    try testing.expectEqual(count * expected.len, bytes.len);
    var offset: usize = 0;
    while (offset < bytes.len) : (offset += expected.len)
        try testing.expectEqualStrings(expected, bytes[offset..][0..expected.len]);
}

test "a query flood gets every reply exactly once with 0, 1 and 5 views" {
    for ([_]usize{ 0, 1, 5 }) |view_count| {
        var fixture = try Fixture.init();
        defer fixture.deinit();

        var counters: [5]Counter = @splat(.{});
        for (0..view_count) |index| _ = try fixture.pane.subscribe(&counters[index], Counter.send);

        // 1,200 queries span several bounded feed slices, so subscribers must
        // see contiguous sequences rather than one merged event.
        var queries: [1200 * 4]u8 = undefined;
        fillQueries(&queries);
        try fixture.pane.processOutput(&queries);

        var replies: std.ArrayList(u8) = .empty;
        defer replies.deinit(testing.allocator);
        try fixture.readReplies(&replies, 1200 * 6);
        try expectReplies(replies.items, 1200);

        const slices = (1200 + feed_queries_per_slice - 1) / feed_queries_per_slice;
        for (counters[0..view_count]) |counter| {
            try testing.expectEqual(slices, counter.count);
            try testing.expectEqual(queries.len, counter.bytes);
            try testing.expectEqual(@as(u64, 1), counter.first_sequence);
            try testing.expectEqual(@as(u64, slices), counter.last_sequence);
            try testing.expect(counter.contiguous);
        }
    }
}

test "replies share one FIFO with user input" {
    var fixture = try Fixture.init();
    defer fixture.deinit();

    try fixture.pane.sendUser("A");
    try fixture.pane.processOutput("\x1b[6n\x1b[6n");
    try fixture.pane.sendUser("Z");

    var order: std.ArrayList(u8) = .empty;
    defer order.deinit(testing.allocator);
    try fixture.readReplies(&order, 1 + 2 * 6 + 1);
    try testing.expectEqualStrings("A\x1b[1;1R\x1b[1;1RZ", order.items);
}

test "a subscriber that rejects the event is detached without affecting replies" {
    const Rejecting = struct {
        fn send(_: *anyopaque, _: u64, _: Event) bool {
            return false;
        }
    };
    var fixture = try Fixture.init();
    defer fixture.deinit();

    var marker: u8 = 0;
    _ = try fixture.pane.subscribe(&marker, Rejecting.send);
    try fixture.pane.processOutput("\x1b[6n");
    var replies: std.ArrayList(u8) = .empty;
    defer replies.deinit(testing.allocator);
    try fixture.readReplies(&replies, 6);
    try expectReplies(replies.items, 1);

    // The detached subscriber cannot receive a later event.
    try fixture.pane.processOutput("\x1b[6n");
    replies.clearRetainingCapacity();
    try fixture.readReplies(&replies, 6);
    try expectReplies(replies.items, 1);
}

test "pane creation releases everything after allocation failure" {
    var loop = try EventLoop.init(testing.allocator);
    defer loop.deinit();

    const Run = struct {
        fn create(allocator: Allocator, event_loop_ptr: *EventLoop) !void {
            const pane = try Pane.create(allocator, event_loop_ptr, test_id, test_size, null);
            pane.deinit();
        }
    };
    try testing.checkAllAllocationFailures(testing.allocator, Run.create, .{&loop});
}

const quit_test_theme: terminal.Theme = terminal.Theme.initAnsi(
    .{ .r = 0xE6, .g = 0xE9, .b = 0xEC },
    .{ .r = 0x1C, .g = 0x1C, .b = 0x1C },
    .{ .r = 0x7F, .g = 0xD1, .b = 0xC1 },
    .{
        .{ .r = 0x01, .g = 0x02, .b = 0x03 },
        .{ .r = 0x11, .g = 0x12, .b = 0x13 },
        .{ .r = 0x21, .g = 0x22, .b = 0x23 },
        .{ .r = 0x31, .g = 0x32, .b = 0x33 },
        .{ .r = 0x41, .g = 0x42, .b = 0x43 },
        .{ .r = 0x51, .g = 0x52, .b = 0x53 },
        .{ .r = 0x61, .g = 0x62, .b = 0x63 },
        .{ .r = 0x71, .g = 0x72, .b = 0x73 },
        .{ .r = 0x81, .g = 0x82, .b = 0x83 },
        .{ .r = 0x91, .g = 0x92, .b = 0x93 },
        .{ .r = 0xA1, .g = 0xA2, .b = 0xA3 },
        .{ .r = 0xB1, .g = 0xB2, .b = 0xB3 },
        .{ .r = 0xC1, .g = 0xC2, .b = 0xC3 },
        .{ .r = 0xD1, .g = 0xD2, .b = 0xD3 },
        .{ .r = 0xE1, .g = 0xE2, .b = 0xE3 },
        .{ .r = 0xF1, .g = 0xF2, .b = 0xF3 },
    },
    .dark,
);

const pane_sink = struct {
    pane: *Pane,

    pub fn onControl(_: *@This(), _: *EventLoop, _: event_loop.ControlHandle, _: event_loop.ControlReady) !void {
        return error.UnexpectedControl;
    }

    pub fn onOutput(self: *@This(), _: *EventLoop, _: PaneHandle, bytes: []const u8) !void {
        try self.pane.processOutput(bytes);
    }

    pub fn onStop(_: *@This(), _: *EventLoop, _: PaneHandle, _: event_loop.Stop, _: bool) !void {}

    pub fn onChildExit(_: *@This(), _: *EventLoop, _: PaneHandle, _: pty.ExitStatus) !void {}
};

test "a real child reads the OSC 11 reply from its pane within 250 ms" {
    const peer = @import("peer.zig");
    var fixture = try Fixture.init();
    defer fixture.deinit();
    try fixture.pane.setTheme(quit_test_theme);

    var actions: c.posix_spawn_file_actions_t = undefined;
    try testing.expectEqual(@as(c_int, 0), c.posix_spawn_file_actions_init(&actions));
    defer _ = c.posix_spawn_file_actions_destroy(&actions);
    const open_flags: c.O = .{ .ACCMODE = .RDWR, .NOCTTY = true };
    try testing.expectEqual(@as(c_int, 0), c.posix_spawn_file_actions_addopen(
        &actions,
        0,
        @ptrCast(&fixture.slave_path),
        @bitCast(open_flags),
        0,
    ));
    try testing.expectEqual(@as(c_int, 0), c.posix_spawn_file_actions_adddup2(&actions, 0, 1));
    try testing.expectEqual(@as(c_int, 0), c.posix_spawn_file_actions_adddup2(&actions, 0, 2));

    var attr: c.posix_spawnattr_t = undefined;
    try testing.expectEqual(@as(c_int, 0), c.posix_spawnattr_init(&attr));
    defer _ = c.posix_spawnattr_destroy(&attr);

    const script = "printf '\\033]11;?\\033\\\\'; n=$(dd bs=1 count=25 2>/dev/null | wc -c); [ \"$n\" -eq 25 ]";
    const argv = [_:null]?[*:0]const u8{ "/bin/sh", "-c", script, null };
    const env = [_:null]?[*:0]const u8{ "PATH=/usr/bin:/bin", null };
    var pid: c.pid_t = 0;
    const started = peer.monotonicMs();
    try testing.expectEqual(@as(c_int, 0), c.posix_spawn(&pid, "/bin/sh", &actions, &attr, &argv, &env));

    var sink: pane_sink = .{ .pane = fixture.pane };
    var status: c_int = 0;
    var exited = false;
    while (true) {
        try fixture.loop.runOnce(&poll, &sink);
        const rc = c.waitpid(pid, &status, c.W.NOHANG);
        if (rc == pid) {
            exited = true;
            break;
        }
        if (rc == -1 and c.errno(rc) != .INTR) return error.WaitFailed;
        if (peer.monotonicMs() - started >= 250) break;
        _ = c.poll(&[0]c.pollfd{}, 0, 1);
    }
    const elapsed = peer.monotonicMs() - started;
    if (!exited) {
        _ = c.kill(pid, .KILL);
        var ignored: c_int = 0;
        _ = c.waitpid(pid, &ignored, 0);
        return error.ReplyTimedOut;
    }
    try testing.expectEqual(@as(c_int, 0), status & 0x7f);
    try testing.expectEqual(@as(c_int, 0), (status >> 8) & 0xff);
    std.debug.print("OSC 11 reply round trip: {d} ms\n", .{elapsed});
    try testing.expect(elapsed < 250);
}
