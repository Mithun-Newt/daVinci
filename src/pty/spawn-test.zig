//! Tests against real PTYs and real child processes. Every test reaps every
//! child it starts and checks that it left no descriptors or zombies.

const std = @import("std");
const c = std.c;
const testing = std.testing;

const pty_mod = @import("pty.zig");
const spawn_mod = @import("spawn.zig");
const fd_limit = @import("fd-limit.zig");
const sys = @import("sys.zig");

const Pty = pty_mod.Pty;
const Size = pty_mod.Size;
const Diagnostic = pty_mod.Diagnostic;
const launcher_path: [:0]const u8 = @import("pty_test_options").launcher_path ++ "";

fn spawn(gpa: std.mem.Allocator, options: spawn_mod.Options, diag: ?*Diagnostic) spawn_mod.Error!spawn_mod.Child {
    return spawn_mod.spawnWithLauncher(gpa, launcher_path, options, diag);
}

extern "c" fn tcgetpgrp(fd: c.fd_t) c.pid_t;

const test_env = [_][:0]const u8{ "PATH=/usr/bin:/bin", "LANG=C" };
const default_size: Size = .{ .cols = 80, .rows = 24 };
const poll_slice_ms = 100;
const max_wait_ms = 10_000;

// ---------------------------------------------------------------- helpers

/// Counts open descriptors among the lowest 1,024; tests open far fewer.
fn openFdCount() usize {
    var count: usize = 0;
    var fd: c.fd_t = 0;
    while (fd < 1024) : (fd += 1) {
        if (c.fcntl(fd, c.F.GETFD) != -1) count += 1;
    }
    return count;
}

fn sleepMs(ms: c_int) void {
    _ = c.poll(&[0]c.pollfd{}, 0, ms);
}

/// Cleans up a child that the test could not wait for normally.
fn killAndReap(pid: c.pid_t) void {
    _ = c.kill(pid, .KILL);
    var status: c_int = 0;
    while (true) {
        const rc = c.waitpid(pid, &status, 0);
        if (rc == pid) return;
        if (rc == -1 and c.errno(rc) == .INTR) continue;
        @panic("waitpid failed on a child this test owns");
    }
}

/// Waits up to `max_wait_ms` for `pid` to exit. On timeout, kills and reaps
/// it so a failing test still leaves no zombie, then returns null.
pub fn reapWithin(pid: c.pid_t) ?u32 {
    var waited: c_int = 0;
    while (waited < max_wait_ms) : (waited += 10) {
        var status: c_int = 0;
        const rc = c.waitpid(pid, &status, c.W.NOHANG);
        if (rc == pid) return @bitCast(status);
        if (rc == -1 and c.errno(rc) != .INTR)
            @panic("waitpid failed on a child this test owns");
        sleepMs(10);
    }
    killAndReap(pid);
    return null;
}

/// Reads the master until the child side closes (EOF or EIO), keeping `\r`
/// out so expectations read like the program's own output.
pub fn readAll(master: c.fd_t, buf: []u8) ![]u8 {
    var len: usize = 0;
    var waited: c_int = 0;
    while (waited < max_wait_ms) {
        var fds = [1]c.pollfd{.{ .fd = master, .events = c.POLL.IN, .revents = 0 }};
        const ready = c.poll(&fds, 1, poll_slice_ms);
        if (ready == 0) {
            waited += poll_slice_ms;
            continue;
        }
        if (ready == -1) {
            if (c.errno(ready) == .INTR) continue;
            return error.Poll;
        }
        var chunk: [1024]u8 = undefined;
        const n = c.read(master, &chunk, chunk.len);
        if (n == 0) return buf[0..len];
        if (n < 0) switch (c.errno(n)) {
            .AGAIN, .INTR => continue,
            // macOS reports EIO on the master once every slave is closed.
            .IO => return buf[0..len],
            else => return error.Read,
        };
        for (chunk[0..@intCast(n)]) |byte| {
            if (byte == '\r') continue;
            if (len == buf.len) return error.OutputTooLong;
            buf[len] = byte;
            len += 1;
        }
    }
    return error.Timeout;
}

const Run = struct {
    status: u32,
    output: []u8,
};

/// Spawns, collects all output, closes the PTY and reaps the child.
pub fn runToExit(options: spawn_mod.Options, buf: []u8) !Run {
    // A launcher failure only maps to ControllingTty, Exec or LaunchChannel,
    // so keep the step and errno for the log. SUCCESS means nothing was
    // recorded, because some failures return before any step runs.
    var diag: Diagnostic = .{ .step = .launch_channel, .errno = .SUCCESS };
    var child = spawn(testing.allocator, options, &diag) catch |err| {
        printSpawnFailure(err, diag);
        return err;
    };
    defer child.pty.close();
    const output = readAll(child.pty.master, buf) catch |err| {
        killAndReap(child.pid);
        return err;
    };
    const status = reapWithin(child.pid) orelse return error.Timeout;
    return .{ .status = status, .output = output };
}

/// Errno is printed by number too, since the enum is non-exhaustive.
fn printSpawnFailure(err: anyerror, diag: Diagnostic) void {
    if (diag.errno == .SUCCESS) {
        std.debug.print("spawn: {s} with no step recorded\n", .{@errorName(err)});
        return;
    }
    std.debug.print("spawn: {s} at {t}, errno {s} ({d})\n", .{
        @errorName(err),
        diag.step,
        std.enums.tagName(c.E, diag.errno) orelse "unknown",
        @backingInt(diag.errno),
    });
}

pub fn expectExitedZero(status: u32) !void {
    try testing.expect(c.W.IFEXITED(status));
    try testing.expectEqual(@as(u8, 0), c.W.EXITSTATUS(status));
}

/// No child of this process is left unreaped.
fn expectNoChildren() !void {
    const rc = c.waitpid(-1, null, c.W.NOHANG);
    try testing.expectEqual(@as(c.pid_t, -1), rc);
    try testing.expectEqual(c.E.CHILD, c.errno(rc));
}

fn trimmed(s: []const u8) []const u8 {
    return std.mem.trim(u8, s, " \n\t");
}

// ------------------------------------------------------------------ open

test "open: master is nonblocking and close-on-exec with the requested size" {
    const fds_before = openFdCount();
    var pty = try Pty.open(.{ .cols = 132, .rows = 43 }, null);
    errdefer if (pty.master >= 0) pty.close();

    const fd_flags = c.fcntl(pty.master, c.F.GETFD);
    try testing.expect(fd_flags >= 0);
    try testing.expect(fd_flags & c.FD_CLOEXEC != 0);
    const status_flags = c.fcntl(pty.master, c.F.GETFL);
    try testing.expect(status_flags >= 0);
    const nonblock: c_int = @bitCast(c.O{ .NONBLOCK = true });
    try testing.expect(status_flags & nonblock != 0);

    var ws: c.winsize = undefined;
    try testing.expectEqual(@as(c_int, 0), sys.ioctl(pty.master, c.T.IOCGWINSZ, &ws));
    try testing.expectEqual(@as(u16, 132), ws.col);
    try testing.expectEqual(@as(u16, 43), ws.row);

    try testing.expect(std.mem.startsWith(u8, pty.slavePath(), "/dev/ttys"));
    try testing.expectEqual(@as(usize, 0), pty.slavePath().ptr[pty.slavePath().len]);

    pty.close();
    try testing.expectEqual(fds_before, openFdCount());
}

test "open: zero rows or columns is rejected before any descriptor opens" {
    const fds_before = openFdCount();
    try testing.expectError(error.InvalidSize, Pty.open(.{ .cols = 0, .rows = 24 }, null));
    try testing.expectError(error.InvalidSize, Pty.open(.{ .cols = 80, .rows = 0 }, null));
    try testing.expectEqual(fds_before, openFdCount());
}

test "open: two PTYs get distinct slave paths" {
    var a = try Pty.open(default_size, null);
    defer a.close();
    var b = try Pty.open(default_size, null);
    defer b.close();
    try testing.expect(!std.mem.eql(u8, a.slavePath(), b.slavePath()));
}

// ----------------------------------------------------------------- spawn

test "spawn: direct child has the PTY as its controlling terminal" {
    const fds_before = openFdCount();
    var buf: [256]u8 = undefined;
    // Some shells acquire the terminal during startup. A direct executable
    // verifies that the controlling terminal is available from the start.
    const run = try runToExit(.{
        .argv = &.{ "/bin/stty", "-f", "/dev/tty", "size" },
        .env = &test_env,
        .size = default_size,
    }, &buf);
    try expectExitedZero(run.status);
    try testing.expectEqualStrings("24 80", trimmed(run.output));
    try testing.expectEqual(fds_before, openFdCount());
    try expectNoChildren();
}

test "spawn: Ctrl-C reaches the child even when the daemon ignores and blocks SIGINT" {
    var ignore: c.Sigaction = .{ .handler = .{ .handler = c.SIG.IGN }, .mask = 0, .flags = 0 };
    var old_action: c.Sigaction = undefined;
    try testing.expectEqual(@as(c_int, 0), c.sigaction(.INT, &ignore, &old_action));
    defer _ = c.sigaction(.INT, &old_action, null);

    var block: c.sigset_t = undefined;
    _ = c.sigemptyset(&block);
    _ = c.sigaddset(&block, .INT);
    var old_mask: c.sigset_t = undefined;
    try testing.expectEqual(@as(c_int, 0), c.pthread_sigmask(c.SIG.BLOCK, &block, &old_mask));
    defer _ = c.pthread_sigmask(c.SIG.SETMASK, &old_mask, &block);

    var child = try spawn(testing.allocator, .{
        .argv = &.{ "/bin/sleep", "30" },
        .env = &test_env,
        .size = default_size,
    }, null);
    defer child.pty.close();

    {
        errdefer killAndReap(child.pid);
        try testing.expectEqual(child.pid, tcgetpgrp(child.pty.master));
        const ctrl_c = [1]u8{0x03};
        try testing.expectEqual(@as(isize, 1), c.write(child.pty.master, &ctrl_c, 1));
    }

    const status = reapWithin(child.pid) orelse return error.Timeout;
    try testing.expect(c.W.IFSIGNALED(status));
    try testing.expectEqual(c.SIG.INT, c.W.TERMSIG(status));
    try expectNoChildren();
}

test "spawn: signal mask is empty and dispositions are default" {
    // Each signal is both blocked and ignored in the spawning thread. A
    // child that inherited either would survive kill(2).
    const signals = [_]c.SIG{ .HUP, .INT, .TERM, .USR1, .USR2, .ALRM, .PIPE };

    var block: c.sigset_t = undefined;
    _ = c.sigemptyset(&block);
    var old_actions: [signals.len]c.Sigaction = undefined;
    var ignore: c.Sigaction = .{ .handler = .{ .handler = c.SIG.IGN }, .mask = 0, .flags = 0 };
    var configured: usize = 0;
    defer for (signals[0..configured], old_actions[0..configured]) |sig, *old| {
        _ = c.sigaction(sig, old, null);
    };
    for (signals, &old_actions) |sig, *old| {
        _ = c.sigaddset(&block, sig);
        try testing.expectEqual(@as(c_int, 0), c.sigaction(sig, &ignore, old));
        configured += 1;
    }
    var old_mask: c.sigset_t = undefined;
    try testing.expectEqual(@as(c_int, 0), c.pthread_sigmask(c.SIG.BLOCK, &block, &old_mask));
    defer _ = c.pthread_sigmask(c.SIG.SETMASK, &old_mask, &block);

    for (signals) |sig| {
        var child = try spawn(testing.allocator, .{
            .argv = &.{ "/bin/sleep", "30" },
            .env = &test_env,
            .size = default_size,
        }, null);
        defer child.pty.close();

        const rc = c.kill(child.pid, sig);
        if (rc != 0) killAndReap(child.pid);
        try testing.expectEqual(@as(c_int, 0), rc);
        const status = reapWithin(child.pid) orelse return error.Timeout;
        try testing.expect(c.W.IFSIGNALED(status));
        try testing.expectEqual(sig, c.W.TERMSIG(status));
    }
    try expectNoChildren();
}

test "spawn: stty size reports the requested size" {
    var buf: [256]u8 = undefined;
    const run = try runToExit(.{
        .argv = &.{ "/bin/stty", "size" },
        .env = &test_env,
        .size = .{ .cols = 123, .rows = 37 },
    }, &buf);
    try expectExitedZero(run.status);
    try testing.expectEqualStrings("37 123", trimmed(run.output));
    try expectNoChildren();
}

test "spawn: cwd is applied" {
    var buf: [256]u8 = undefined;
    const run = try runToExit(.{
        .argv = &.{ "./pwd", "-P" },
        .env = &test_env,
        .cwd = "/bin",
        .size = default_size,
    }, &buf);
    try expectExitedZero(run.status);
    try testing.expectEqualStrings("/bin", trimmed(run.output));
    try expectNoChildren();
}

test "spawn: argv[0] may differ from the executable path" {
    var buf: [256]u8 = undefined;
    const run = try runToExit(.{
        .path = "/bin/sh",
        .argv = &.{ "-sh", "-c", "echo \"$0\"" },
        .env = &test_env,
        .size = default_size,
    }, &buf);
    try expectExitedZero(run.status);
    try testing.expectEqualStrings("-sh", trimmed(run.output));
    try expectNoChildren();
}

test "spawn: environment is exactly the one given" {
    var buf: [256]u8 = undefined;
    const run = try runToExit(.{
        .argv = &.{"/usr/bin/env"},
        .env = &.{"DAVINCI_TEST=1"},
        .size = default_size,
    }, &buf);
    try expectExitedZero(run.status);
    try testing.expectEqualStrings("DAVINCI_TEST=1", trimmed(run.output));
    try expectNoChildren();
}

test "spawn: environment larger than a socket buffer reaches the target" {
    const value_len = 96 * 1024;
    const entry = try testing.allocator.allocSentinel(u8, "DAVINCI_TEST=".len + value_len, 0);
    defer testing.allocator.free(entry);
    @memcpy(entry[0.."DAVINCI_TEST=".len], "DAVINCI_TEST=");
    @memset(entry["DAVINCI_TEST=".len..], 'x');
    var buf: [64]u8 = undefined;
    const run = try runToExit(.{
        .argv = &.{ "/bin/sh", "-c", "test \"${#DAVINCI_TEST}\" = 98304" },
        .env = &.{entry},
        .size = default_size,
    }, &buf);
    try expectExitedZero(run.status);
    try expectNoChildren();
}

test "spawn: a launcher that exits without reporting readiness is reaped" {
    const fds_before = openFdCount();
    var diag: Diagnostic = undefined;
    try testing.expectError(error.LaunchChannel, spawn_mod.spawnWithLauncher(
        testing.allocator,
        "/usr/bin/true",
        .{ .argv = &.{"/usr/bin/true"}, .env = &.{}, .size = default_size },
        &diag,
    ));
    try testing.expectEqual(pty_mod.Step.launch_channel, diag.step);
    try testing.expectEqual(fds_before, openFdCount());
    try expectNoChildren();
}

test "spawn: child has only descriptors 0, 1 and 2" {
    // Bait: a pipe without close-on-exec, which plain exec would leak.
    var bait: [2]c.fd_t = undefined;
    try testing.expectEqual(@as(c_int, 0), c.pipe(&bait));
    defer for (bait) |fd| {
        _ = c.close(fd);
    };

    const fds_before = openFdCount();
    var buf: [256]u8 = undefined;
    const run = try runToExit(.{
        .argv = &.{ "/bin/ls", "-1", "/dev/fd" },
        .env = &test_env,
        .size = default_size,
    }, &buf);
    try expectExitedZero(run.status);
    // macOS ls opens two descriptors while traversing /dev/fd: one for its
    // starting directory and one for the directory being listed.
    try testing.expectEqualStrings("0\n1\n2\n3\n4", trimmed(run.output));
    try testing.expectEqual(fds_before, openFdCount());
    try expectNoChildren();
}

test "spawn: missing cwd fails at the spawn step and leaks nothing" {
    const fds_before = openFdCount();
    var diag: Diagnostic = undefined;
    try testing.expectError(error.Spawn, spawn(testing.allocator, .{
        .argv = &.{"/bin/pwd"},
        .env = &test_env,
        .cwd = "/nonexistent/davinci-p1.1-test",
        .size = default_size,
    }, &diag));
    try testing.expectEqual(pty_mod.Step.spawn, diag.step);
    try testing.expectEqual(c.E.NOENT, diag.errno);
    try testing.expectEqual(fds_before, openFdCount());
    try expectNoChildren();
}

test "spawn: missing executable fails at the exec step and leaks nothing" {
    const fds_before = openFdCount();
    var diag: Diagnostic = undefined;
    try testing.expectError(error.Exec, spawn(testing.allocator, .{
        .argv = &.{"/nonexistent/davinci-p1.1-test"},
        .env = &test_env,
        .size = default_size,
    }, &diag));
    try testing.expectEqual(pty_mod.Step.exec, diag.step);
    try testing.expectEqual(c.E.NOENT, diag.errno);
    try testing.expectEqual(fds_before, openFdCount());
    try expectNoChildren();
}

test "spawn: invalid options are rejected before any descriptor opens" {
    const fds_before = openFdCount();
    try testing.expectError(error.InvalidArgument, spawn_mod.spawn(testing.allocator, .{
        .argv = &.{},
        .env = &test_env,
        .size = default_size,
    }, null));
    try testing.expectError(error.InvalidSize, spawn(testing.allocator, .{
        .argv = &.{"/usr/bin/true"},
        .env = &test_env,
        .size = .{ .cols = 0, .rows = 0 },
    }, null));
    try testing.expectEqual(fds_before, openFdCount());
}

test "spawn: allocation failure leaks nothing" {
    const fds_before = openFdCount();
    var failing = std.testing.FailingAllocator.init(testing.allocator, .{ .fail_index = 1 });
    try testing.expectError(error.OutOfMemory, spawn(failing.allocator(), .{
        .argv = &.{"/usr/bin/true"},
        .env = &test_env,
        .size = default_size,
    }, null));
    try testing.expectEqual(fds_before, openFdCount());
    try expectNoChildren();
}

test "spawn: many spawns leave no descriptors or zombies" {
    const fds_before = openFdCount();
    var buf: [64]u8 = undefined;
    for (0..100) |_| {
        const run = try runToExit(.{
            .argv = &.{"/usr/bin/true"},
            .env = &test_env,
            .size = default_size,
        }, &buf);
        try expectExitedZero(run.status);
    }
    try testing.expectEqual(fds_before, openFdCount());
    try expectNoChildren();
}

// -------------------------------------------------------------- fd limit

test "raiseFdLimit lifts a launchd-style soft limit and never lowers it" {
    var original: c.rlimit = undefined;
    try testing.expectEqual(@as(c_int, 0), c.getrlimit(.NOFILE, &original));
    defer _ = c.setrlimit(.NOFILE, &original);
    if (original.max < 512) return error.SkipZigTest;

    var low = original;
    low.cur = 256;
    try testing.expectEqual(@as(c_int, 0), c.setrlimit(.NOFILE, &low));

    const raised = try fd_limit.raiseFdLimit();
    try testing.expectEqual(@as(c.rlim_t, 256), raised.before);
    try testing.expect(raised.after > 256);

    var now: c.rlimit = undefined;
    try testing.expectEqual(@as(c_int, 0), c.getrlimit(.NOFILE, &now));
    try testing.expectEqual(raised.after, now.cur);

    // Already raised: a second call changes nothing.
    const again = try fd_limit.raiseFdLimit();
    try testing.expectEqual(raised.after, again.before);
    try testing.expectEqual(raised.after, again.after);

    // A soft limit already above the target is kept.
    if (original.cur > raised.after) {
        try testing.expectEqual(@as(c_int, 0), c.setrlimit(.NOFILE, &original));
        const kept = try fd_limit.raiseFdLimit();
        try testing.expectEqual(original.cur, kept.after);
    }
}

extern "c" fn fork() c.pid_t;

test "spawn: descriptor exhaustion is reported without leaking a child or descriptor" {
    const pid = fork();
    if (pid == 0) {
        var lim: c.rlimit = undefined;
        if (c.getrlimit(.NOFILE, &lim) != 0) c._exit(1);
        const original = lim.cur;
        lim.cur = @min(original, 64);
        if (c.setrlimit(.NOFILE, &lim) != 0) c._exit(2);

        var held: [256]c.fd_t = undefined;
        var count: usize = 0;
        while (count < held.len) {
            const fd = c.open("/dev/null", .{ .ACCMODE = .RDONLY, .CLOEXEC = true });
            if (fd < 0) break;
            held[count] = fd;
            count += 1;
        }
        if (count == 0) c._exit(3);

        const before = openFdCount();
        var diag: Diagnostic = undefined;
        const result = spawn(testing.allocator, .{
            .argv = &.{"/usr/bin/true"},
            .env = &test_env,
            .size = default_size,
        }, &diag);
        if (result) |child| {
            _ = c.kill(child.pid, .KILL);
            _ = c.waitpid(child.pid, null, 0);
            c._exit(4);
        } else |_| {}
        if (openFdCount() != before) c._exit(5);
        if (c.waitpid(-1, null, c.W.NOHANG) != -1) c._exit(6);

        for (held[0..count]) |fd| _ = c.close(fd);
        lim.cur = original;
        if (c.setrlimit(.NOFILE, &lim) != 0) c._exit(7);

        var buf: [64]u8 = undefined;
        const run = runToExit(.{
            .argv = &.{"/usr/bin/true"},
            .env = &test_env,
            .size = default_size,
        }, &buf) catch c._exit(8);
        if (!c.W.IFEXITED(run.status) or c.W.EXITSTATUS(run.status) != 0) c._exit(9);
        c._exit(0);
    }
    if (pid < 0) return error.ForkFailed;
    var status: c_int = 0;
    if (c.waitpid(pid, &status, 0) != pid) return error.WaitFailed;
    try testing.expectEqual(@as(c_int, 0), status);
}
