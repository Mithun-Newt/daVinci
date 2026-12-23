//! Local Unix-socket transport and daemon autostart for the CLI.

const std = @import("std");
const c = std.c;
const connection = @import("connection.zig");

pub const Options = struct {
    /// Absolute socket path. The daemon creates the account default's parent
    /// directories; a `DAVINCI_SOCKET` directory must already exist.
    socket_path: [:0]const u8,
    /// Absolute daemon image, or a bare name to search on `PATH`.
    daemon_path: ?[:0]const u8 = null,
    autostart: bool = true,
};

pub const Daemon = struct {
    options: Options,
};

pub fn connector(daemon: *Daemon) connection.Connector {
    return .{ .ctx = daemon, .connectFn = connect };
}

/// `DAVINCI_SOCKET` when it is set and not empty, otherwise the account
/// runtime socket. The caller owns the returned bytes.
pub fn socketPath(allocator: std.mem.Allocator) ![:0]u8 {
    return socketPathFrom(allocator, environmentValue("DAVINCI_SOCKET"), environmentValue("HOME"));
}

fn socketPathFrom(allocator: std.mem.Allocator, custom: ?[]const u8, home: ?[]const u8) ![:0]u8 {
    if (custom) |path| {
        if (path.len != 0) return allocator.dupeSentinel(u8, path, 0);
    }
    return std.fmt.allocPrintSentinel(
        allocator,
        "{s}/Library/Application Support/daVinci/run/davincid.sock",
        .{home orelse return error.NoHome},
        0,
    );
}

fn environmentValue(name: [*:0]const u8) ?[]const u8 {
    return if (std.c.getenv(name)) |value| std.mem.span(value) else null;
}

/// The sibling `davincid` when argv[0] has a directory, otherwise the name for
/// a `PATH` search. The caller owns the returned bytes.
pub fn daemonPath(allocator: std.mem.Allocator, argv0: []const u8) ![:0]u8 {
    const dir = std.fs.path.dirname(argv0) orelse return allocator.dupeSentinel(u8, "davincid", 0);
    return std.fmt.allocPrintSentinel(allocator, "{s}/davincid", .{dir}, 0);
}

fn connect(context: *anyopaque, allocator: std.mem.Allocator, timeout_ms: u64) connection.Error!connection.Stream {
    const daemon: *Daemon = @ptrCast(@alignCast(context));
    const deadline = nowMs() + timeout_ms;
    var started = false;

    while (true) {
        if (try openSocket(allocator, daemon.options.socket_path)) |stream| return stream;
        if (daemon.options.autostart and !started) {
            started = true;
            try spawnDaemon(allocator, daemon.options.daemon_path orelse "davincid", daemon.options.socket_path);
        }
        if (nowMs() >= deadline) return error.Timeout;
        sleepMs(20);
    }
}

const Sock = struct {
    allocator: std.mem.Allocator,
    fd: c.fd_t,

    fn stream(self: *Sock) connection.Stream {
        return .{
            .ctx = self,
            .readFn = read,
            .writeAllFn = writeAll,
            .closeFn = close,
        };
    }

    fn read(context: *anyopaque, buffer: []u8, timeout_ms: u64) connection.Error!usize {
        const self: *Sock = @ptrCast(@alignCast(context));
        if (buffer.len == 0) return 0;
        const deadline = nowMs() + timeout_ms;
        while (true) {
            const remaining = remainingMs(deadline);
            if (remaining == 0) return error.Timeout;
            var fds = [_]c.pollfd{.{ .fd = self.fd, .events = c.POLL.IN, .revents = 0 }};
            if (c.poll(&fds, fds.len, @intCast(remaining)) < 0) return error.Read;
            const count = c.read(self.fd, buffer.ptr, buffer.len);
            if (count > 0) return @intCast(count);
            if (count == 0) return error.EndOfStream;
            switch (c.errno(count)) {
                .AGAIN, .INTR => continue,
                else => return error.Read,
            }
        }
    }

    fn writeAll(context: *anyopaque, bytes: []const u8, timeout_ms: u64) connection.Error!void {
        const self: *Sock = @ptrCast(@alignCast(context));
        const deadline = nowMs() + timeout_ms;
        var offset: usize = 0;
        while (offset < bytes.len) {
            const remaining = remainingMs(deadline);
            if (remaining == 0) return error.Timeout;
            var fds = [_]c.pollfd{.{ .fd = self.fd, .events = c.POLL.OUT, .revents = 0 }};
            if (c.poll(&fds, fds.len, @intCast(remaining)) < 0) return error.Write;
            const count = c.write(self.fd, bytes[offset..].ptr, bytes.len - offset);
            if (count > 0) {
                offset += @intCast(count);
                continue;
            }
            if (count == 0) return error.Write;
            switch (c.errno(count)) {
                .AGAIN, .INTR => continue,
                else => return error.Write,
            }
        }
    }

    fn close(context: *anyopaque) void {
        const self: *Sock = @ptrCast(@alignCast(context));
        _ = c.close(self.fd);
        self.allocator.destroy(self);
    }
};

fn openSocket(allocator: std.mem.Allocator, path: [:0]const u8) connection.Error!?connection.Stream {
    const fd = c.socket(c.AF.UNIX, c.SOCK.STREAM, 0);
    if (fd < 0) return null;
    var owned = false;
    defer {
        if (!owned) _ = c.close(fd);
    }

    var address: c.sockaddr.un = .{ .path = @splat(0) };
    const written = std.fmt.bufPrintSentinel(&address.path, "{s}", .{path}, 0) catch return null;
    address.len = @intCast(@offsetOf(c.sockaddr.un, "path") + written.len);
    if (c.connect(fd, @ptrCast(&address), address.len) != 0) return null;

    if (c.fcntl(fd, c.F.SETFD, @as(c_int, c.FD_CLOEXEC)) != 0) return null;
    const nonblock: c_int = @bitCast(c.O{ .NONBLOCK = true });
    if (c.fcntl(fd, c.F.SETFL, nonblock) != 0) return null;

    const sock = try allocator.create(Sock);
    sock.* = .{ .allocator = allocator, .fd = fd };
    owned = true;
    return sock.stream();
}

fn spawnDaemon(allocator: std.mem.Allocator, image: [:0]const u8, socket_path: [:0]const u8) connection.Error!void {
    var argv = [_:null]?[*:0]const u8{ image.ptr, null };

    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const env = try daemonEnvironment(arena.allocator(), @ptrCast(c.environ), socket_path);

    var actions: c.posix_spawn_file_actions_t = undefined;
    if (c.posix_spawn_file_actions_init(&actions) != 0) return error.Spawn;
    defer _ = c.posix_spawn_file_actions_destroy(&actions);

    const null_path = "/dev/null";
    if (c.posix_spawn_file_actions_addopen(&actions, 0, null_path, @bitCast(c.O{ .ACCMODE = .RDONLY }), 0) != 0 or
        c.posix_spawn_file_actions_addopen(&actions, 1, null_path, @bitCast(c.O{ .ACCMODE = .WRONLY }), 0) != 0 or
        c.posix_spawn_file_actions_addopen(&actions, 2, null_path, @bitCast(c.O{ .ACCMODE = .WRONLY }), 0) != 0)
        return error.Spawn;

    var attr: c.posix_spawnattr_t = undefined;
    if (c.posix_spawnattr_init(&attr) != 0) return error.Spawn;
    defer _ = c.posix_spawnattr_destroy(&attr);
    if (c.posix_spawnattr_setflags(&attr, .{ .SETSID = true }) != 0) return error.Spawn;

    var pid: c.pid_t = undefined;
    const rc = if (std.mem.indexOfScalar(u8, image, '/') != null)
        c.posix_spawn(&pid, image.ptr, &actions, &attr, &argv, env.ptr)
    else
        c.posix_spawnp(&pid, image.ptr, &actions, &attr, &argv, env.ptr);
    if (rc != 0) return error.Spawn;
}

/// The CLI's environment for a daemon it starts. When `DAVINCI_SOCKET` is set
/// and not empty, it becomes the path the CLI connects to, so the daemon binds
/// the socket the CLI waits for. Otherwise it is dropped: the daemon then binds
/// the account default and creates that directory, which `openPath` does not.
fn daemonEnvironment(
    allocator: std.mem.Allocator,
    inherited: [*:null]const ?[*:0]const u8,
    socket_path: [:0]const u8,
) std.mem.Allocator.Error![:null]?[*:0]const u8 {
    const prefix = "DAVINCI_SOCKET=";
    var env: std.ArrayList(?[*:0]const u8) = .empty;
    var custom: ?bool = null;
    var index: usize = 0;
    while (inherited[index]) |entry| : (index += 1) {
        const bytes = std.mem.span(entry);
        if (std.mem.startsWith(u8, bytes, prefix)) {
            if (custom == null) custom = bytes.len > prefix.len;
            continue;
        }
        try env.append(allocator, entry);
    }
    if (custom orelse false) {
        const socket = try std.fmt.allocPrintSentinel(allocator, prefix ++ "{s}", .{socket_path}, 0);
        try env.append(allocator, socket.ptr);
    }
    return env.toOwnedSliceSentinel(allocator, null);
}

fn nowMs() u64 {
    var time: c.timespec = undefined;
    if (c.clock_gettime(.MONOTONIC, &time) != 0) return 0;
    return @as(u64, @intCast(time.sec)) * 1000 + @as(u64, @intCast(time.nsec)) / std.time.ns_per_ms;
}

fn remainingMs(deadline: u64) u64 {
    const now = nowMs();
    return if (deadline > now) deadline - now else 0;
}

fn sleepMs(ms: u64) void {
    var fds = [_]c.pollfd{};
    _ = c.poll(&fds, 0, @intCast(ms));
}

test "socket path uses the account runtime directory" {
    const testing = std.testing;
    const path = try socketPathFrom(testing.allocator, null, "/Users/ada");
    defer testing.allocator.free(path);
    try testing.expectEqualStrings("/Users/ada/Library/Application Support/daVinci/run/davincid.sock", path);
}

test "DAVINCI_SOCKET replaces the account socket" {
    const testing = std.testing;
    const path = try socketPathFrom(testing.allocator, "/tmp/profile/run/davincid.sock", "/Users/ada");
    defer testing.allocator.free(path);
    try testing.expectEqualStrings("/tmp/profile/run/davincid.sock", path);
}

test "DAVINCI_SOCKET needs no home directory" {
    const testing = std.testing;
    const path = try socketPathFrom(testing.allocator, "/tmp/profile/run/davincid.sock", null);
    defer testing.allocator.free(path);
    try testing.expectEqualStrings("/tmp/profile/run/davincid.sock", path);
}

test "an empty DAVINCI_SOCKET falls back to the account socket" {
    const testing = std.testing;
    const path = try socketPathFrom(testing.allocator, "", "/Users/ada");
    defer testing.allocator.free(path);
    try testing.expectEqualStrings("/Users/ada/Library/Application Support/daVinci/run/davincid.sock", path);
}

test "no socket and no home directory is an error" {
    try std.testing.expectError(error.NoHome, socketPathFrom(std.testing.allocator, null, null));
    try std.testing.expectError(error.NoHome, socketPathFrom(std.testing.allocator, "", null));
}

fn expectEnvironment(expected: []const []const u8, env: [:null]const ?[*:0]const u8) !void {
    const testing = std.testing;
    try testing.expectEqual(expected.len, env.len);
    for (expected, env) |want, got| try testing.expectEqualStrings(want, std.mem.span(got.?));
    try testing.expect(env[env.len] == null);
}

test "a started daemon binds the socket the CLI connects to" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    const inherited = [_:null]?[*:0]const u8{
        "HOME=/Users/ada",
        "DAVINCI_SOCKET=/tmp/profile/run/davincid.sock",
        "DAVINCI_SOCKETS=kept",
        "PATH=/usr/bin:/bin",
        "DAVINCI_SOCKET=/tmp/second/run/davincid.sock",
    };
    const path = try socketPathFrom(allocator, "/tmp/profile/run/davincid.sock", "/Users/ada");
    const env = try daemonEnvironment(allocator, &inherited, path);
    try expectEnvironment(&.{
        "HOME=/Users/ada",
        "DAVINCI_SOCKETS=kept",
        "PATH=/usr/bin:/bin",
        "DAVINCI_SOCKET=/tmp/profile/run/davincid.sock",
    }, env);
}

test "a started daemon keeps the account default when DAVINCI_SOCKET is unset" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    const inherited = [_:null]?[*:0]const u8{ "HOME=/Users/ada", "PATH=/usr/bin:/bin" };
    const path = try socketPathFrom(allocator, null, "/Users/ada");
    const env = try daemonEnvironment(allocator, &inherited, path);
    try expectEnvironment(&.{ "HOME=/Users/ada", "PATH=/usr/bin:/bin" }, env);

    const empty = [_:null]?[*:0]const u8{};
    try expectEnvironment(&.{}, try daemonEnvironment(allocator, &empty, path));
}

test "a started daemon drops an empty DAVINCI_SOCKET and keeps the account default" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    const inherited = [_:null]?[*:0]const u8{
        "HOME=/Users/ada",
        "DAVINCI_SOCKET=",
        "DAVINCI_SOCKET=/tmp/ignored/run/davincid.sock",
    };
    const path = try socketPathFrom(allocator, "", "/Users/ada");
    const env = try daemonEnvironment(allocator, &inherited, path);
    try expectEnvironment(&.{"HOME=/Users/ada"}, env);
}

test "daemon environment survives every allocation failure" {
    const inherited = [_:null]?[*:0]const u8{ "HOME=/Users/ada", "DAVINCI_SOCKET=/old/davincid.sock" };
    try std.testing.checkAllAllocationFailures(std.testing.allocator, struct {
        fn build(allocator: std.mem.Allocator, env: [*:null]const ?[*:0]const u8) !void {
            var arena = std.heap.ArenaAllocator.init(allocator);
            defer arena.deinit();
            _ = try daemonEnvironment(arena.allocator(), env, "/tmp/profile/run/davincid.sock");
        }
    }.build, .{@as([*:null]const ?[*:0]const u8, &inherited)});
}

test "daemon path prefers the sibling binary" {
    const testing = std.testing;
    const path = try daemonPath(testing.allocator, "/opt/davinci/bin/davinci");
    defer testing.allocator.free(path);
    try testing.expectEqualStrings("/opt/davinci/bin/davincid", path);

    const bare = try daemonPath(testing.allocator, "davinci");
    defer testing.allocator.free(bare);
    try testing.expectEqualStrings("davincid", bare);
}
