//! Daemon lifecycle: crash detection, status, clocks and bounded clean stop.
//!
//! The daemon's only authoritative thread drives a clean stop through this
//! module. Saving comes before terminating, and terminating comes before the
//! final exit. Every phase has an absolute monotonic deadline; a slow or
//! failing save never prevents pane termination, and a full disk is reported
//! without extending the total budget.
//!
//! The save and terminate steps are supplied by callers because the model,
//! saved history and pane registry are wired by their own tasks. This module
//! owns their order, their deadlines and the observable result. Steps must
//! honor the deadline they receive; the state machine still records and
//! continues when one overruns.

const std = @import("std");
const version_options = @import("version_options");
const c = std.c;

/// Total time from the first stop decision to exit. The phase breakdown is
/// deliberately generous: layout and history may use the first five seconds,
/// termination must end one second before the hard deadline, and the last
/// second belongs to the final status write and log flush.
pub const Budget = struct {
    total_ms: u64 = 10_000,
    layout_ms: u64 = 2_000,
    history_ms: u64 = 3_000,
    terminate_ms: u64 = 6_000,
    flush_ms: u64 = 1_000,
    grace_ms: u64 = 2_000,
};

pub const Phase = enum {
    running,
    saving_layout,
    saving_history,
    terminating,
    flushing,
    done,
};

pub const Reason = enum {
    disk_full,
    io,
    timeout,
    internal,
};

pub const Fault = struct {
    phase: Phase,
    reason: Reason,
};

pub const Termination = struct {
    panes: u32 = 0,
    undo_records: u32 = 0,
    bytes_drained: u64 = 0,
};

pub const max_faults = 8;

pub const Outcome = struct {
    phase: Phase = .running,
    completed: bool = false,
    within_budget: bool = true,
    elapsed_ms: u64 = 0,
    termination: Termination = .{},
    faults: [max_faults]?Fault = @splat(null),
    fault_count: usize = 0,

    pub fn faulted(self: *const Outcome, phase: Phase) bool {
        for (self.faults) |entry| {
            if (entry) |fault| if (fault.phase == phase) return true;
        }
        return false;
    }
};

pub const Hooks = struct {
    context: *anyopaque,

    /// Write the current layout to its atomic store. A `NoSpaceLeft` error is
    /// reported as a disk-full fault and the stop continues.
    save_layout: *const fn (context: *anyopaque, deadline_ms: u64) anyerror!void,
    /// Write bounded history for every pane that has changed. A private pane
    /// is responsible for never reaching this hook.
    save_history: *const fn (context: *anyopaque, deadline_ms: u64) anyerror!void,
    /// Send hangup, wait up to `grace_ms`, kill what remains and close PTYs.
    /// Pending undo records are terminated in this step, before their normal
    /// thirty-second expiry. Output that is still arriving must be drained in
    /// bounded turns; the call must return by `deadline_ms`.
    terminate: *const fn (context: *anyopaque, grace_ms: u64, deadline_ms: u64) anyerror!Termination,
    /// Sync logs and any other small final state. Must not allocate unbounded
    /// memory or wait on a client.
    flush: *const fn (context: *anyopaque) void,
};

pub const RealClock = struct {
    pub fn nowMs(_: *const RealClock) u64 {
        return monotonicMs();
    }
};

pub fn run(budget: Budget, clock: anytype, hooks: Hooks) Outcome {
    const start = clock.nowMs();
    const hard_deadline = start +| budget.total_ms;
    var outcome: Outcome = .{};

    const now_layout = clock.nowMs();
    outcome.phase = .saving_layout;
    const layout_deadline = @min(hard_deadline, now_layout +| budget.layout_ms);
    hooks.save_layout(hooks.context, layout_deadline) catch |err| {
        record(&outcome, .saving_layout, err);
    };
    noteTimeout(&outcome, .saving_layout, clock.nowMs(), layout_deadline);

    const now_history = clock.nowMs();
    outcome.phase = .saving_history;
    const history_deadline = @min(hard_deadline, now_history +| budget.history_ms);
    hooks.save_history(hooks.context, history_deadline) catch |err| {
        record(&outcome, .saving_history, err);
    };
    noteTimeout(&outcome, .saving_history, clock.nowMs(), history_deadline);

    outcome.phase = .terminating;
    const now_terminate = clock.nowMs();
    const flush_reserve = @min(budget.flush_ms, budget.total_ms / 4);
    const terminate_deadline = @max(now_terminate, hard_deadline -| flush_reserve);
    const terminate_budget = @min(budget.terminate_ms, terminate_deadline -| now_terminate);
    const grace = @min(budget.grace_ms, terminate_budget);
    outcome.termination = hooks.terminate(hooks.context, grace, terminate_deadline) catch |err| blk: {
        record(&outcome, .terminating, err);
        break :blk .{};
    };
    noteTimeout(&outcome, .terminating, clock.nowMs(), terminate_deadline);

    outcome.phase = .flushing;
    hooks.flush(hooks.context);

    outcome.phase = .done;
    outcome.completed = true;
    const end = clock.nowMs();
    outcome.elapsed_ms = end -| start;
    outcome.within_budget = outcome.elapsed_ms <= budget.total_ms;
    return outcome;
}

fn noteTimeout(outcome: *Outcome, phase: Phase, now_ms: u64, deadline_ms: u64) void {
    if (now_ms <= deadline_ms) return;
    addFault(outcome, .{ .phase = phase, .reason = .timeout });
}

fn record(outcome: *Outcome, phase: Phase, err: anyerror) void {
    addFault(outcome, .{ .phase = phase, .reason = reasonFor(err) });
}

fn reasonFor(err: anyerror) Reason {
    return switch (err) {
        error.NoSpaceLeft, error.DiskQuota => .disk_full,
        error.Timeout, error.TimedOut => .timeout,
        else => .io,
    };
}

fn addFault(outcome: *Outcome, fault: Fault) void {
    for (outcome.faults) |entry| {
        if (entry) |existing| {
            if (existing.phase == fault.phase and existing.reason == fault.reason) return;
        }
    }
    if (outcome.fault_count == outcome.faults.len) return;
    outcome.faults[outcome.fault_count] = fault;
    outcome.fault_count += 1;
}

pub const ClockChange = enum {
    none,
    wall_forward,
    wall_backward,
    sleep,
};

/// Detects discontinuities between the wall clock and the monotonic clock.
/// Deadlines elsewhere use the monotonic scale, so a manual clock change or a
/// sleep does not slide a timeout. The daemon records one event per change
/// instead of replaying every deadline that elapsed while asleep.
pub const ClockGuard = struct {
    last_wall_ms: ?u64 = null,
    last_mono_ms: ?u64 = null,
    threshold_ms: u64 = 2_000,

    pub fn observe(self: *ClockGuard, wall_ms: u64, mono_ms: u64) ClockChange {
        const previous_wall = self.last_wall_ms;
        const previous_mono = self.last_mono_ms;
        self.last_wall_ms = wall_ms;
        self.last_mono_ms = mono_ms;
        if (previous_wall == null or previous_mono == null) return .none;

        const wall_delta = distance(previous_wall.?, wall_ms);
        const mono_delta = distance(previous_mono.?, mono_ms);
        if (mono_delta > self.threshold_ms and wall_delta > self.threshold_ms) return .sleep;
        if (wall_ms > previous_wall.? and wall_delta > mono_delta +| self.threshold_ms) return .wall_forward;
        if (wall_ms < previous_wall.? and wall_delta > mono_delta +| self.threshold_ms) return .wall_backward;
        return .none;
    }

    fn distance(a: u64, b: u64) u64 {
        return if (a >= b) a - b else b - a;
    }
};

pub const CrashMarker = struct {
    dir: c.fd_t,
    previous_crash: bool = false,
    active: bool = false,

    const name = "davincid.alive";
    const temp_name = "davincid.alive.tmp";

    /// Detects a marker left by an earlier process, then replaces it with one
    /// naming this PID. Failures are non-fatal: the daemon still runs, and the
    /// next start simply cannot claim a clean previous exit.
    pub fn begin(dir: c.fd_t) CrashMarker {
        var marker = CrashMarker{ .dir = dir };
        if (dir < 0) return marker;

        if (std.posix.openat(dir, name, .{
            .ACCMODE = .RDONLY,
            .CLOEXEC = true,
            .NOFOLLOW = true,
            .NONBLOCK = true,
        }, 0)) |fd| {
            _ = c.close(fd);
            marker.previous_crash = true;
        } else |err| switch (err) {
            error.FileNotFound => {},
            else => marker.previous_crash = true,
        }

        _ = c.unlinkat(dir, temp_name, 0);
        const fd = std.posix.openat(dir, temp_name, .{
            .ACCMODE = .WRONLY,
            .CREAT = true,
            .EXCL = true,
            .CLOEXEC = true,
            .NOFOLLOW = true,
        }, 0o600) catch return marker;
        var closed = false;
        defer if (!closed) {
            _ = c.close(fd);
        };

        var buffer: [128]u8 = undefined;
        const body = std.fmt.bufPrint(&buffer, "{{\"pid\":{d},\"wall_ms\":{d}}}\n", .{ c.getpid(), wallMs() }) catch return marker;
        if (!writeAll(fd, body)) return marker;
        if (c.fsync(fd) != 0) return marker;
        _ = c.close(fd);
        closed = true;

        if (c.renameat(dir, temp_name, dir, name) != 0) return marker;
        _ = c.fsync(dir);
        marker.active = true;
        return marker;
    }

    /// Removes the marker only after the daemon has finished exiting its
    /// resources. An interrupted stop leaves it for the next start to report.
    pub fn clean(self: *CrashMarker) void {
        if (!self.active) return;
        const result = c.unlinkat(self.dir, name, 0);
        if (result != 0) switch (c.errno(result)) {
            .NOENT => {},
            else => return,
        };
        _ = c.fsync(self.dir);
        self.active = false;
    }
};

pub const Status = struct {
    daemon_id: [16]u8,
    pid: c.pid_t,
    started_wall_ms: u64,
    started_mono_ms: u64,
    crash_recovered: bool = false,
    phase: Phase = .running,
    clients: u32 = 0,
    panes: u32 = 0,
    log_failures: u64 = 0,

    const name = "davincid.status.json";
    const temp_name = "davincid.status.tmp";

    /// Atomically replaces the status file. It is diagnostic only: an I/O
    /// failure leaves the previous file in place and never blocks the daemon.
    pub fn write(self: *const Status, dir: c.fd_t) void {
        if (dir < 0) return;
        _ = c.unlinkat(dir, temp_name, 0);
        const fd = std.posix.openat(dir, temp_name, .{
            .ACCMODE = .WRONLY,
            .CREAT = true,
            .EXCL = true,
            .CLOEXEC = true,
            .NOFOLLOW = true,
        }, 0o600) catch return;
        var closed = false;
        defer if (!closed) {
            _ = c.close(fd);
        };

        var id: [32]u8 = undefined;
        writeId(&self.daemon_id, &id);
        var buffer: [512]u8 = undefined;
        const body = std.fmt.bufPrint(&buffer, "{{\"daemon_id\":\"{s}\",\"pid\":{d},\"started_wall_ms\":{d},\"started_mono_ms\":{d}," ++
            "\"crash_recovered\":{s},\"phase\":\"{s}\",\"clients\":{d},\"panes\":{d},\"log_failures\":{d},\"version\":\"{s}\"}}\n", .{
            &id,
            self.pid,
            self.started_wall_ms,
            self.started_mono_ms,
            if (self.crash_recovered) "true" else "false",
            @tagName(self.phase),
            self.clients,
            self.panes,
            self.log_failures,
            version_options.version,
        }) catch return;
        if (!writeAll(fd, body)) return;
        if (c.fsync(fd) != 0) return;
        _ = c.close(fd);
        closed = true;
        if (c.renameat(dir, temp_name, dir, name) != 0) return;
        _ = c.fsync(dir);
    }
};

pub fn monotonicMs() u64 {
    return readClock(.MONOTONIC);
}

pub fn wallMs() u64 {
    return readClock(.REALTIME);
}

fn readClock(kind: c.clockid_t) u64 {
    var time: c.timespec = undefined;
    if (c.clock_gettime(kind, &time) != 0) return 0;
    return @as(u64, @intCast(time.sec)) * 1000 + @as(u64, @intCast(time.nsec)) / std.time.ns_per_ms;
}

pub fn writeId(id: *const [16]u8, out: *[32]u8) void {
    const digits = "0123456789abcdef";
    for (id, 0..) |byte, index| {
        out[index * 2] = digits[byte >> 4];
        out[index * 2 + 1] = digits[byte & 0x0f];
    }
}

pub fn parseId(text: []const u8) ?[16]u8 {
    if (text.len != 32) return null;
    var id: [16]u8 = undefined;
    for (0..16) |index| {
        const high = std.fmt.charToDigit(text[index * 2], 16) catch return null;
        const low = std.fmt.charToDigit(text[index * 2 + 1], 16) catch return null;
        id[index] = (@as(u8, high) << 4) | @as(u8, low);
    }
    return id;
}

fn writeAll(fd: c.fd_t, bytes: []const u8) bool {
    var offset: usize = 0;
    while (offset < bytes.len) {
        const result = c.write(fd, bytes[offset..].ptr, bytes.len - offset);
        switch (c.errno(result)) {
            .SUCCESS => {
                const count: usize = @intCast(result);
                if (count == 0) return false;
                offset += count;
            },
            .INTR => continue,
            else => return false,
        }
    }
    return true;
}

const testing = std.testing;

const Fake = struct {
    now: u64 = 1_000,
    layout: bool = false,
    history: bool = false,
    terminated: bool = false,
    flushed: bool = false,
    disk_full: bool = false,
    flood_ms: u64 = 0,
    terminate_ms: u64 = 0,
    undo_records: u32 = 0,
    grace: u64 = 0,
    terminate_deadline: u64 = 0,

    pub fn nowMs(self: *Fake) u64 {
        return self.now;
    }

    fn saveLayout(context: *anyopaque, _: u64) anyerror!void {
        const self: *Fake = @ptrCast(@alignCast(context));
        self.layout = true;
        if (self.disk_full) return error.NoSpaceLeft;
    }

    fn saveHistory(context: *anyopaque, _: u64) anyerror!void {
        const self: *Fake = @ptrCast(@alignCast(context));
        self.history = true;
        self.now += self.flood_ms;
        if (self.disk_full) return error.NoSpaceLeft;
    }

    fn terminate(context: *anyopaque, grace: u64, deadline: u64) anyerror!Termination {
        const self: *Fake = @ptrCast(@alignCast(context));
        self.terminated = true;
        self.grace = grace;
        self.terminate_deadline = deadline;
        self.now += self.terminate_ms;
        return .{ .undo_records = self.undo_records };
    }

    fn flush(context: *anyopaque) void {
        const self: *Fake = @ptrCast(@alignCast(context));
        self.flushed = true;
    }

    fn hooks(self: *Fake) Hooks {
        return .{
            .context = self,
            .save_layout = saveLayout,
            .save_history = saveHistory,
            .terminate = terminate,
            .flush = flush,
        };
    }
};

test "stop during a flood with a full disk and pending undo finishes inside ten seconds" {
    var fake: Fake = .{ .disk_full = true, .flood_ms = 8_000, .undo_records = 2 };
    const outcome = run(.{}, &fake, fake.hooks());

    try testing.expect(outcome.completed);
    try testing.expect(outcome.within_budget);
    try testing.expect(outcome.elapsed_ms <= 10_000);
    try testing.expect(fake.layout);
    try testing.expect(fake.history);
    try testing.expect(fake.terminated);
    try testing.expect(fake.flushed);
    try testing.expectEqual(@as(u32, 2), outcome.termination.undo_records);
    try testing.expect(outcome.faulted(.saving_layout));
    try testing.expect(outcome.faulted(.saving_history));
    try testing.expect(fake.grace > 0);
    try testing.expect(fake.grace <= (Budget{}).grace_ms);
}

test "termination always runs and keeps a final flush reserve" {
    var fake: Fake = .{ .flood_ms = 20_000, .terminate_ms = 200 };
    const outcome = run(.{}, &fake, fake.hooks());

    try testing.expect(outcome.completed);
    try testing.expect(fake.terminated);
    try testing.expect(fake.flushed);
    try testing.expectEqual(@as(u64, 0), fake.grace);
    try testing.expect(fake.terminate_deadline >= fake.now -| (Budget{}).flush_ms);
    try testing.expect(!outcome.within_budget);
}

test "a failing save does not skip termination or flush" {
    var fake: Fake = .{ .disk_full = true };
    const outcome = run(.{}, &fake, fake.hooks());

    try testing.expect(outcome.completed);
    try testing.expect(outcome.within_budget);
    try testing.expect(fake.terminated);
    try testing.expect(fake.flushed);
    try testing.expect(outcome.faulted(.saving_layout));
}

test "clock guard distinguishes clock changes from sleep" {
    var guard: ClockGuard = .{ .threshold_ms = 1_000 };
    try testing.expectEqual(ClockChange.none, guard.observe(1_000, 5_000));
    try testing.expectEqual(ClockChange.none, guard.observe(2_000, 6_000));
    try testing.expectEqual(ClockChange.wall_forward, guard.observe(10_000, 6_100));
    try testing.expectEqual(ClockChange.wall_backward, guard.observe(1_000, 6_200));
    try testing.expectEqual(ClockChange.sleep, guard.observe(9_000, 20_000));
}

test "crash marker reports a previous process and clean removes it" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    var first = CrashMarker.begin(tmp.dir.handle);
    try testing.expect(!first.previous_crash);
    try testing.expect(first.active);
    const stat = try tmp.dir.statFile(testing.io, CrashMarker.name, .{});
    try testing.expectEqual(@as(std.c.mode_t, 0o600), stat.permissions.toMode() & 0o777);

    var second = CrashMarker.begin(tmp.dir.handle);
    try testing.expect(second.previous_crash);
    second.clean();
    try testing.expectError(error.FileNotFound, tmp.dir.statFile(testing.io, CrashMarker.name, .{}));
    first.clean();
}

test "status is an atomic JSON snapshot without content" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const status: Status = .{
        .daemon_id = .{ 0x01, 0x23, 0x45, 0x67, 0x89, 0xab, 0xcd, 0xef, 0xfe, 0xdc, 0xba, 0x98, 0x76, 0x54, 0x32, 0x10 },
        .pid = 42,
        .started_wall_ms = 10,
        .started_mono_ms = 20,
        .crash_recovered = true,
        .phase = .terminating,
        .clients = 2,
        .panes = 3,
    };
    status.write(tmp.dir.handle);

    const bytes = try tmp.dir.readFileAlloc(testing.io, Status.name, testing.allocator, .limited(4096));
    defer testing.allocator.free(bytes);
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, bytes, .{});
    defer parsed.deinit();
    const object = parsed.value.object;
    try testing.expectEqualStrings("0123456789abcdeffedcba9876543210", object.get("daemon_id").?.string);
    try testing.expectEqual(@as(i64, 42), object.get("pid").?.integer);
    try testing.expectEqualStrings("terminating", object.get("phase").?.string);
    try testing.expectEqual(true, object.get("crash_recovered").?.bool);
    try testing.expectEqual(@as(i64, 3), object.get("panes").?.integer);
    try testing.expectEqualStrings(version_options.version, object.get("version").?.string);

    const stat = try tmp.dir.statFile(testing.io, Status.name, .{});
    try testing.expectEqual(@as(std.c.mode_t, 0o600), stat.permissions.toMode() & 0o777);
}

test "ids parse only canonical hex" {
    const text = "0123456789abcdeffedcba9876543210";
    const id = parseId(text).?;
    var out: [32]u8 = undefined;
    writeId(&id, &out);
    try testing.expectEqualStrings(text, &out);
    try testing.expect(parseId("0123") == null);
    try testing.expect(parseId("g123456789abcdeffedcba9876543210") == null);
}
