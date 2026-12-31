//! Local container and VM transport for a machine reached through an installed
//! runtime CLI (`docker`, `podman`, `limactl`, `orbctl`, `tart`).
//!
//! `open` spawns the runtime executable with an explicit argument vector and
//! never builds a shell command. Stdout carries the daemon protocol and nothing
//! else; stderr is drained into a separate bounded line buffer for diagnostics
//! and classified so stopped containers and VMs fail cleanly instead of hanging.

const std = @import("std");
const c = std.c;
const connection_mod = @import("connection.zig");
const transport_mod = @import("transport.zig");

const Allocator = std.mem.Allocator;
const transport = transport_mod.Transport;

pub const max_executable_bytes = 1024;
pub const max_target_bytes = 128;
pub const max_remote_arg_bytes = 1024;
pub const max_diagnostic_line = 4096;
const diagnostic_drain_budget = 64 * 1024;

pub const Runtime = enum {
    docker,
    podman,
    lima,
    orbstack,
    tart,

    pub fn defaultExecutable(self: Runtime) []const u8 {
        return switch (self) {
            .docker => "docker",
            .podman => "podman",
            .lima => "limactl",
            .orbstack => "orbctl",
            .tart => "tart",
        };
    }
};

/// Classified stderr or exit condition from a container or VM transport.
pub const DiagnosticKind = enum {
    stderr,
    stopped,
    not_found,
    exec_failed,
    runtime_unavailable,
};

pub const Diagnostic = struct {
    kind: DiagnosticKind,
    /// Borrowed for the duration of the callback. Copy it to keep it.
    text: []const u8,
};

pub const DiagnosticSink = struct {
    context: *anyopaque,
    /// Called on the client I/O thread. It must not block or re-enter the
    /// connection.
    onDiagnostic: *const fn (context: *anyopaque, diagnostic: Diagnostic) void,
};

pub const Options = struct {
    runtime: Runtime,
    /// Test seam or explicit absolute path. Defaults to the runtime CLI name.
    executable: ?[]const u8 = null,
    /// Container ID/name or local VM name. Validated strictly against flags,
    /// path separators, whitespace, and control bytes.
    target: []const u8,
    /// Command executed inside the container or VM without a shell wrapper.
    remote_command: []const []const u8 = &.{ "davincid", "bridge" },
    diagnostics: ?DiagnosticSink = null,
    /// Test seam. How long `close` waits for the child to exit before killing it.
    terminate_wait_ms: u64 = 200,
};

pub const ValidateError = error{
    InvalidExecutable,
    InvalidTarget,
    InvalidRemoteCommand,
};

pub const OpenError = ValidateError || error{
    Pipe,
    SetFlags,
    SpawnActions,
    SpawnAttributes,
    Spawn,
} || Allocator.Error;

pub fn effectiveExecutable(options: Options) []const u8 {
    return options.executable orelse options.runtime.defaultExecutable();
}

pub fn validate(options: Options) ValidateError!void {
    const exe = effectiveExecutable(options);
    if (exe.len == 0 or exe.len > max_executable_bytes or exe[0] == '-') {
        return error.InvalidExecutable;
    }
    for (exe) |byte| {
        if (byte < 0x20 or byte == 0x7f) return error.InvalidExecutable;
    }

    try validateTarget(options.target);

    if (options.remote_command.len == 0) return error.InvalidRemoteCommand;
    for (options.remote_command) |part| {
        if (part.len == 0 or part.len > max_remote_arg_bytes) return error.InvalidRemoteCommand;
        for (part) |byte| {
            if (byte < 0x20 or byte == 0x7f) return error.InvalidRemoteCommand;
        }
    }
}

pub fn validateTarget(value: []const u8) ValidateError!void {
    if (value.len == 0 or value.len > max_target_bytes) return error.InvalidTarget;
    if (value[0] == '-') return error.InvalidTarget;
    for (value) |byte| {
        if (!isAllowedTargetByte(byte)) return error.InvalidTarget;
    }
}

fn isAllowedTargetByte(byte: u8) bool {
    if (std.ascii.isAlphanumeric(byte)) return true;
    return switch (byte) {
        '.', '-', '_' => true,
        else => false,
    };
}

/// Classifies one line of runtime stderr.
pub fn classify(text: []const u8) DiagnosticKind {
    if (containsIgnoreCase(text, "no such container") or
        containsIgnoreCase(text, "container not found") or
        containsIgnoreCase(text, "instance not found") or
        containsIgnoreCase(text, "machine not found") or
        containsIgnoreCase(text, "does not exist") or
        containsIgnoreCase(text, "vm not found"))
        return .not_found;
    if (containsIgnoreCase(text, "cannot connect to the docker daemon") or
        containsIgnoreCase(text, "docker daemon is not running") or
        containsIgnoreCase(text, "connection refused") or
        containsIgnoreCase(text, "unable to connect to podman") or
        containsIgnoreCase(text, "runtime unavailable") or
        containsIgnoreCase(text, "no such file or directory"))
        return .runtime_unavailable;
    if (containsIgnoreCase(text, "is not running") or
        containsIgnoreCase(text, "not running") or
        containsIgnoreCase(text, "is stopped") or
        containsIgnoreCase(text, "has stopped") or
        containsIgnoreCase(text, "powered off") or
        containsIgnoreCase(text, "is paused") or
        containsIgnoreCase(text, "exited"))
        return .stopped;
    if (containsIgnoreCase(text, "executable file not found") or
        containsIgnoreCase(text, "command not found") or
        containsIgnoreCase(text, "permission denied"))
        return .exec_failed;
    return .stderr;
}

/// Maps child exit status and previously seen diagnostic kind to a final state.
pub fn classifyExit(exit_code: ?i32, seen: DiagnosticKind) DiagnosticKind {
    if (seen != .stderr) return seen;
    if (exit_code) |code| {
        if (code == 126 or code == 127) return .exec_failed;
        if (code == 137 or code == 143) return .stopped;
        if (code != 0) return .stopped;
    }
    return .stopped;
}

/// Opens one container or local VM runtime CLI process as a protocol transport.
pub fn open(allocator: Allocator, options: Options) OpenError!transport {
    try validate(options);

    const self = try allocator.create(Session);
    errdefer allocator.destroy(self);
    self.* = .{
        .allocator = allocator,
        .options = options,
        .arena = std.heap.ArenaAllocator.init(allocator),
        .pid = 0,
        .stdin_fd = -1,
        .stdout_fd = -1,
        .stderr_fd = -1,
        .executable = undefined,
        .argv = undefined,
        .envp = undefined,
    };
    errdefer self.arena.deinit();

    const arena = self.arena.allocator();
    const exe = effectiveExecutable(options);
    self.executable = try arena.dupeSentinel(u8, exe, 0);
    self.argv = @ptrCast((try buildArgv(arena, exe, options)).ptr);
    self.envp = @ptrCast((try buildEnv(arena)).ptr);

    var stdin_pipe = try Pipe.create();
    defer stdin_pipe.deinit();
    var stdout_pipe = try Pipe.create();
    defer stdout_pipe.deinit();
    var stderr_pipe = try Pipe.create();
    defer stderr_pipe.deinit();

    try setNonblocking(stdin_pipe.fds[1]);
    try setNonblocking(stdout_pipe.fds[0]);
    try setNonblocking(stderr_pipe.fds[0]);

    try spawn(self, exe, stdin_pipe.fds, stdout_pipe.fds, stderr_pipe.fds);
    errdefer terminateChild(self);

    self.stdin_fd = stdin_pipe.take(1);
    self.stdout_fd = stdout_pipe.take(0);
    self.stderr_fd = stderr_pipe.take(0);

    return .{ .context = self, .vtable = &vtable };
}

/// Factory for the client core's connector interface.
pub const Connector = struct {
    options: Options,

    pub fn init(options: Options) Connector {
        return .{ .options = options };
    }

    pub fn connection(self: *Connector) connection_mod.Connector {
        return .{ .context = self, .connect = connectThunk };
    }

    fn connectThunk(context: *anyopaque, allocator: Allocator) transport_mod.ConnectError!transport {
        const self: *Connector = @ptrCast(@alignCast(context));
        return open(allocator, self.options) catch |err| switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            else => error.Connect,
        };
    }
};

const Session = struct {
    allocator: Allocator,
    options: Options,
    arena: std.heap.ArenaAllocator,
    pid: c.pid_t,
    stdin_fd: c.fd_t,
    stdout_fd: c.fd_t,
    stderr_fd: c.fd_t,
    executable: [:0]const u8,
    argv: [*:null]const ?[*:0]const u8,
    envp: [*:null]const ?[*:0]const u8,
    line: [max_diagnostic_line]u8 = undefined,
    line_len: usize = 0,
    last_kind: DiagnosticKind = .stderr,
    exit_code: ?i32 = null,
    reported_final: bool = false,
    reaped: bool = false,
    closed: bool = false,
};

const vtable: transport_mod.VTable = .{
    .read = read,
    .write = write,
    .close = closeContext,
    .read_fd = readFd,
    .write_fd = writeFd,
};

fn read(context: *anyopaque, buffer: []u8) transport_mod.Error!usize {
    const self: *Session = @ptrCast(@alignCast(context));
    if (self.closed) return transport_mod.Error.EndOfStream;

    drainDiagnostics(self);
    if (buffer.len == 0) return 0;

    while (true) {
        const count = c.read(self.stdout_fd, buffer.ptr, buffer.len);
        if (count > 0) return @intCast(count);
        if (count == 0) {
            finishStream(self);
            return transport_mod.Error.EndOfStream;
        }
        switch (c.errno(count)) {
            .AGAIN => return transport_mod.Error.WouldBlock,
            .INTR => continue,
            .CONNRESET, .NOTCONN => {
                finishStream(self);
                return transport_mod.Error.EndOfStream;
            },
            else => {
                finishStream(self);
                return transport_mod.Error.Failed;
            },
        }
    }
}

fn write(context: *anyopaque, bytes: []const u8) transport_mod.Error!usize {
    const self: *Session = @ptrCast(@alignCast(context));
    if (self.closed) return transport_mod.Error.EndOfStream;
    if (bytes.len == 0) return 0;

    drainDiagnostics(self);
    while (true) {
        const count = c.write(self.stdin_fd, bytes.ptr, bytes.len);
        if (count > 0) return @intCast(count);
        if (count == 0) return transport_mod.Error.WouldBlock;
        switch (c.errno(count)) {
            .AGAIN => return transport_mod.Error.WouldBlock,
            .INTR => continue,
            .PIPE, .CONNRESET, .NOTCONN => {
                finishStream(self);
                return transport_mod.Error.EndOfStream;
            },
            else => {
                finishStream(self);
                return transport_mod.Error.Failed;
            },
        }
    }
}

fn finishStream(self: *Session) void {
    drainDiagnostics(self);
    flushLine(self);
    reapNoWait(self);
    if (!self.reported_final and self.options.diagnostics != null and (self.stderr_fd < 0 or self.reaped)) {
        self.reported_final = true;
        const kind = classifyExit(self.exit_code, self.last_kind);
        if (self.last_kind == .stderr) {
            const text: []const u8 = switch (kind) {
                .stopped => "container or VM stopped",
                .not_found => "container or VM not found",
                .exec_failed => "runtime command failed",
                .runtime_unavailable => "runtime unavailable",
                .stderr => "container or VM stopped",
            };
            emit(self, kind, text);
        }
    }
}

fn closeContext(context: *anyopaque) void {
    const self: *Session = @ptrCast(@alignCast(context));
    if (self.closed) return;
    self.closed = true;

    if (self.stdin_fd >= 0) {
        _ = c.close(self.stdin_fd);
        self.stdin_fd = -1;
    }
    if (self.stdout_fd >= 0) {
        _ = c.close(self.stdout_fd);
        self.stdout_fd = -1;
    }
    drainDiagnostics(self);
    terminateChild(self);
    drainDiagnostics(self);
    flushLine(self);
    if (!self.reported_final and self.options.diagnostics != null and self.last_kind == .stderr) {
        self.reported_final = true;
        const kind = classifyExit(self.exit_code, self.last_kind);
        const text: []const u8 = switch (kind) {
            .stopped => "container or VM stopped",
            .not_found => "container or VM not found",
            .exec_failed => "runtime command failed",
            .runtime_unavailable => "runtime unavailable",
            .stderr => "container or VM stopped",
        };
        emit(self, kind, text);
    }
    closeStderr(self);
    self.arena.deinit();
    const allocator = self.allocator;
    allocator.destroy(self);
}

fn readFd(context: *anyopaque) ?c.fd_t {
    const self: *Session = @ptrCast(@alignCast(context));
    return if (self.closed) null else self.stdout_fd;
}

fn writeFd(context: *anyopaque) ?c.fd_t {
    const self: *Session = @ptrCast(@alignCast(context));
    return if (self.closed) null else self.stdin_fd;
}

fn drainDiagnostics(self: *Session) void {
    if (self.stderr_fd < 0) return;
    var scratch: [4096]u8 = undefined;
    var total: usize = 0;
    while (total < diagnostic_drain_budget) {
        const count = c.read(self.stderr_fd, &scratch, scratch.len);
        if (count > 0) {
            feedDiagnostics(self, scratch[0..@intCast(count)]);
            total += @intCast(count);
            continue;
        }
        if (count == 0) {
            closeStderr(self);
            flushLine(self);
            return;
        }
        switch (c.errno(count)) {
            .AGAIN => return,
            .INTR => continue,
            else => {
                closeStderr(self);
                flushLine(self);
                return;
            },
        }
    }
}

fn closeStderr(self: *Session) void {
    if (self.stderr_fd < 0) return;
    _ = c.close(self.stderr_fd);
    self.stderr_fd = -1;
}

fn feedDiagnostics(self: *Session, bytes: []const u8) void {
    for (bytes) |byte| {
        if (byte == '\n') {
            flushLine(self);
            continue;
        }
        if (self.line_len == self.line.len) flushLine(self);
        self.line[self.line_len] = byte;
        self.line_len += 1;
    }
}

fn flushLine(self: *Session) void {
    if (self.line_len == 0) return;
    const text = self.line[0..self.line_len];
    self.line_len = 0;
    const kind = classify(text);
    if (kind != .stderr) self.last_kind = kind;
    emit(self, kind, text);
}

fn emit(self: *Session, kind: DiagnosticKind, text: []const u8) void {
    if (self.options.diagnostics) |sink| {
        sink.onDiagnostic(sink.context, .{ .kind = kind, .text = text });
    }
}

fn containsIgnoreCase(haystack: []const u8, needle: []const u8) bool {
    if (needle.len == 0) return true;
    if (haystack.len < needle.len) return false;
    var index: usize = 0;
    while (index + needle.len <= haystack.len) : (index += 1) {
        var offset: usize = 0;
        while (offset < needle.len) : (offset += 1) {
            if (std.ascii.toLower(haystack[index + offset]) != std.ascii.toLower(needle[offset]))
                break;
        }
        if (offset == needle.len) return true;
    }
    return false;
}

fn recordWaitStatus(self: *Session, status: c_int) void {
    self.reaped = true;
    if ((status & 0x7f) == 0) {
        self.exit_code = @intCast((status >> 8) & 0xff);
    } else {
        self.exit_code = 128 + (status & 0x7f);
    }
}

fn reapNoWait(self: *Session) void {
    if (self.reaped or self.pid <= 0) return;
    var status: c_int = 0;
    if (c.waitpid(self.pid, &status, wno_hang) > 0) {
        recordWaitStatus(self, status);
    }
}

fn terminateChild(self: *Session) void {
    if (self.reaped or self.pid <= 0) return;
    _ = c.kill(self.pid, .TERM);
    var status: c_int = 0;
    var waited: u64 = 0;
    while (waited < self.options.terminate_wait_ms) : (waited += 5) {
        if (c.waitpid(self.pid, &status, wno_hang) > 0) {
            recordWaitStatus(self, status);
            return;
        }
        sleepMs(5);
    }
    _ = c.kill(self.pid, .KILL);
    if (c.waitpid(self.pid, &status, 0) > 0) {
        recordWaitStatus(self, status);
    } else {
        self.reaped = true;
    }
}

const wno_hang: c_int = 1;

fn sleepMs(ms: u64) void {
    const request: c.timespec = .{
        .sec = @intCast(ms / 1000),
        .nsec = @intCast((ms % 1000) * std.time.ns_per_ms),
    };
    _ = c.nanosleep(&request, null);
}

const Pipe = struct {
    fds: [2]c.fd_t,
    open: bool = true,

    fn create() OpenError!Pipe {
        var fds: [2]c.fd_t = undefined;
        if (c.pipe(&fds) != 0) return error.Pipe;
        for (&fds) |*fd| {
            if (fd.* > 2) continue;
            const moved = c.fcntl(fd.*, c.F.DUPFD_CLOEXEC, @as(c_int, 3));
            if (moved < 0) {
                _ = c.close(fds[0]);
                _ = c.close(fds[1]);
                return error.Pipe;
            }
            _ = c.close(fd.*);
            fd.* = moved;
        }
        return .{ .fds = fds };
    }

    fn deinit(self: *Pipe) void {
        if (!self.open) return;
        self.open = false;
        _ = c.close(self.fds[0]);
        _ = c.close(self.fds[1]);
    }

    fn take(self: *Pipe, keep: usize) c.fd_t {
        const fd = self.fds[keep];
        _ = c.close(self.fds[1 - keep]);
        self.open = false;
        return fd;
    }
};

fn setNonblocking(fd: c.fd_t) OpenError!void {
    if (c.fcntl(fd, c.F.SETFL, @as(c_int, @bitCast(c.O{ .NONBLOCK = true }))) < 0)
        return error.SetFlags;
    if (c.fcntl(fd, c.F.SETFD, @as(c_int, c.FD_CLOEXEC)) < 0)
        return error.SetFlags;
}

extern "c" fn posix_spawnp(
    pid: *c.pid_t,
    file: [*:0]const u8,
    file_actions: ?*const c.posix_spawn_file_actions_t,
    attrp: ?*const c.posix_spawnattr_t,
    argv: [*:null]const ?[*:0]const u8,
    envp: [*:null]const ?[*:0]const u8,
) c_int;
extern "c" fn posix_spawnattr_setsigmask(
    attr: *c.posix_spawnattr_t,
    mask: *const c.sigset_t,
) c_int;
extern "c" fn posix_spawnattr_setsigdefault(
    attr: *c.posix_spawnattr_t,
    set: *const c.sigset_t,
) c_int;

fn spawn(
    self: *Session,
    exe: []const u8,
    stdin_pipe: [2]c.fd_t,
    stdout_pipe: [2]c.fd_t,
    stderr_pipe: [2]c.fd_t,
) OpenError!void {
    var actions: c.posix_spawn_file_actions_t = undefined;
    if (c.posix_spawn_file_actions_init(&actions) != 0) return error.SpawnActions;
    defer _ = c.posix_spawn_file_actions_destroy(&actions);

    if (c.posix_spawn_file_actions_adddup2(&actions, stdin_pipe[0], 0) != 0)
        return error.SpawnActions;
    if (c.posix_spawn_file_actions_adddup2(&actions, stdout_pipe[1], 1) != 0)
        return error.SpawnActions;
    if (c.posix_spawn_file_actions_adddup2(&actions, stderr_pipe[1], 2) != 0)
        return error.SpawnActions;
    for ([_]c.fd_t{ stdin_pipe[0], stdin_pipe[1], stdout_pipe[0], stdout_pipe[1], stderr_pipe[0], stderr_pipe[1] }) |fd| {
        if (c.posix_spawn_file_actions_addclose(&actions, fd) != 0) return error.SpawnActions;
    }

    var attributes: c.posix_spawnattr_t = undefined;
    if (c.posix_spawnattr_init(&attributes) != 0) return error.SpawnAttributes;
    defer _ = c.posix_spawnattr_destroy(&attributes);

    const flags: c.POSIX_SPAWN = .{
        .CLOEXEC_DEFAULT = true,
        .SETSIGDEF = true,
        .SETSIGMASK = true,
    };
    if (c.posix_spawnattr_setflags(&attributes, flags) != 0) return error.SpawnAttributes;

    var empty: c.sigset_t = undefined;
    _ = c.sigemptyset(&empty);
    if (posix_spawnattr_setsigmask(&attributes, &empty) != 0) return error.SpawnAttributes;
    var all: c.sigset_t = undefined;
    _ = c.sigfillset(&all);
    if (posix_spawnattr_setsigdefault(&attributes, &all) != 0) return error.SpawnAttributes;

    var pid: c.pid_t = undefined;
    const result = if (std.mem.indexOfScalar(u8, exe, '/') != null)
        c.posix_spawn(&pid, self.executable.ptr, &actions, &attributes, self.argv, self.envp)
    else
        posix_spawnp(&pid, self.executable.ptr, &actions, &attributes, self.argv, self.envp);
    if (result != 0) return error.Spawn;
    self.pid = pid;
}

fn buildEnv(arena: Allocator) Allocator.Error![]const ?[*:0]const u8 {
    var env = std.ArrayList(?[*:0]const u8).empty;
    var index: usize = 0;
    while (c.environ[index]) |entry| : (index += 1) {
        const text = std.mem.span(entry);
        try env.append(arena, (try arena.dupeSentinel(u8, text, 0)).ptr);
    }
    try env.append(arena, null);
    return env.items;
}

fn buildArgv(arena: Allocator, exe: []const u8, options: Options) Allocator.Error![]const ?[*:0]const u8 {
    var args = std.ArrayList(?[*:0]const u8).empty;
    try addArg(&args, arena, exe);
    switch (options.runtime) {
        .docker, .podman, .tart => {
            try addArg(&args, arena, "exec");
            try addArg(&args, arena, "-i");
            try addArg(&args, arena, options.target);
        },
        .lima => {
            try addArg(&args, arena, "shell");
            try addArg(&args, arena, options.target);
            try addArg(&args, arena, "--");
        },
        .orbstack => {
            try addArg(&args, arena, "run");
            try addArg(&args, arena, "-m");
            try addArg(&args, arena, options.target);
            try addArg(&args, arena, "--");
        },
    }
    for (options.remote_command) |part| try addArg(&args, arena, part);
    try args.append(arena, null);
    return args.items;
}

fn addArg(
    list: *std.ArrayList(?[*:0]const u8),
    arena: Allocator,
    text: []const u8,
) Allocator.Error!void {
    const value = try arena.dupeSentinel(u8, text, 0);
    try list.append(arena, value.ptr);
}

const testing = std.testing;

const RecordedDiagnostic = struct {
    kind: DiagnosticKind = .stderr,
    saw_stopped: bool = false,
    saw_not_found: bool = false,
    saw_unavailable: bool = false,
    count: usize = 0,

    fn sink(self: *RecordedDiagnostic) DiagnosticSink {
        return .{ .context = self, .onDiagnostic = onDiagnostic };
    }

    fn onDiagnostic(context: *anyopaque, diagnostic: Diagnostic) void {
        const self: *RecordedDiagnostic = @ptrCast(@alignCast(context));
        self.kind = diagnostic.kind;
        self.count += 1;
        switch (diagnostic.kind) {
            .stopped => self.saw_stopped = true,
            .not_found => self.saw_not_found = true,
            .runtime_unavailable => self.saw_unavailable = true,
            .stderr, .exec_failed => {},
        }
    }
};

const FakeFixture = struct {
    tmp: testing.TmpDir,
    dir_path: []u8,

    fn init() !FakeFixture {
        var tmp = testing.tmpDir(.{});
        errdefer tmp.cleanup();
        var buffer: [c.PATH_MAX]u8 = undefined;
        const len = try tmp.dir.realPath(testing.io, &buffer);
        const dir = try testing.allocator.dupe(u8, buffer[0..len]);
        return .{ .tmp = tmp, .dir_path = dir };
    }

    fn deinit(self: *FakeFixture) void {
        self.tmp.cleanup();
        testing.allocator.free(self.dir_path);
        self.* = undefined;
    }

    fn write(self: *FakeFixture, name: []const u8, contents: []const u8, mode: c.mode_t) !void {
        var file = try self.tmp.dir.createFile(testing.io, name, .{
            .permissions = .fromMode(mode),
            .truncate = true,
        });
        defer file.close(testing.io);
        try file.writeStreamingAll(testing.io, contents);
    }

    fn installCli(self: *FakeFixture) ![]u8 {
        const template =
            \\#!/bin/sh
            \\dir="__DIR__"
            \\log="$dir/log"
            \\: > "$log"
            \\for arg in "$@"; do
            \\  printf '<%s>\n' "$arg" >> "$log"
            \\done
            \\if [ -f "$dir/stdout" ]; then cat "$dir/stdout"; fi
            \\if [ -f "$dir/stderr" ]; then cat "$dir/stderr" >&2; fi
            \\if [ -f "$dir/code" ]; then exit "$(cat "$dir/code")"; fi
            \\
        ;
        const script = try std.mem.replaceOwned(u8, testing.allocator, template, "__DIR__", self.dir_path);
        defer testing.allocator.free(script);
        try self.write("fake-cli", script, 0o755);
        return std.fs.path.join(testing.allocator, &.{ self.dir_path, "fake-cli" });
    }
};

test "validates runtime targets, executables and remote commands before spawning" {
    try testing.expectError(error.InvalidTarget, validate(.{ .runtime = .docker, .target = "" }));
    try testing.expectError(error.InvalidTarget, validate(.{ .runtime = .docker, .target = "-f" }));
    try testing.expectError(error.InvalidTarget, validate(.{ .runtime = .podman, .target = "bad name" }));
    try testing.expectError(error.InvalidTarget, validate(.{ .runtime = .lima, .target = "vm;rm -rf /" }));
    try testing.expectError(error.InvalidTarget, validate(.{ .runtime = .tart, .target = "a/b" }));
    try testing.expectError(error.InvalidTarget, validate(.{ .runtime = .orbstack, .target = "a\x00b" }));
    var long: [max_target_bytes + 1]u8 = @splat('a');
    try testing.expectError(error.InvalidTarget, validate(.{ .runtime = .docker, .target = &long }));

    try testing.expectError(error.InvalidExecutable, validate(.{ .runtime = .docker, .executable = "", .target = "dev" }));
    try testing.expectError(error.InvalidExecutable, validate(.{ .runtime = .docker, .executable = "-bad", .target = "dev" }));
    try testing.expectError(error.InvalidRemoteCommand, validate(.{ .runtime = .docker, .target = "dev", .remote_command = &.{} }));
    try testing.expectError(error.InvalidRemoteCommand, validate(.{ .runtime = .docker, .target = "dev", .remote_command = &.{"a\nb"} }));

    try validate(.{ .runtime = .docker, .target = "dev_box-1.local" });
}

test "classifies stopped, not-found and runtime-unavailable diagnostics" {
    try testing.expectEqual(DiagnosticKind.stopped, classify("Error response from daemon: container abc is not running"));
    try testing.expectEqual(DiagnosticKind.not_found, classify("Error: No such container: missing"));
    try testing.expectEqual(DiagnosticKind.runtime_unavailable, classify("Cannot connect to the Docker daemon at unix:///var/run/docker.sock"));
    try testing.expectEqual(DiagnosticKind.exec_failed, classify("OCI runtime exec failed: executable file not found"));
    try testing.expectEqual(DiagnosticKind.stopped, classifyExit(137, .stderr));
    try testing.expectEqual(DiagnosticKind.exec_failed, classifyExit(127, .stderr));
}

test "builds explicit argv without a shell and isolates stdout from stderr" {
    var fixture = try FakeFixture.init();
    defer fixture.deinit();
    const exe = try fixture.installCli();
    defer testing.allocator.free(exe);
    try fixture.write("stdout", "PROTO", 0o600);
    try fixture.write("stderr", "Error response from daemon: container dev is not running\n", 0o600);
    try fixture.write("code", "1\n", 0o600);

    var recorded: RecordedDiagnostic = .{};
    var stream = try open(testing.allocator, .{
        .runtime = .docker,
        .executable = exe,
        .target = "dev-box",
        .diagnostics = recorded.sink(),
    });
    var stream_open = true;
    defer if (stream_open) stream.close();

    var out: [64]u8 = undefined;
    var total: usize = 0;
    var saw_eof = false;
    var attempts: usize = 0;
    while (attempts < 400 and !saw_eof) : (attempts += 1) {
        const got = stream.read(out[total..]) catch |err| switch (err) {
            transport_mod.Error.WouldBlock => {
                sleepMs(5);
                continue;
            },
            transport_mod.Error.EndOfStream => {
                saw_eof = true;
                break;
            },
            else => return err,
        };
        total += got;
    }
    stream.close();
    stream_open = false;
    try testing.expect(saw_eof);
    try testing.expectEqualStrings("PROTO", out[0..total]);
    try testing.expect(recorded.saw_stopped);

    const log_path = try std.fs.path.join(testing.allocator, &.{ fixture.dir_path, "log" });
    defer testing.allocator.free(log_path);
    const log = try std.Io.Dir.cwd().readFileAlloc(testing.io, log_path, testing.allocator, .limited(4096));
    defer testing.allocator.free(log);
    try testing.expectEqualStrings("<exec>\n<-i>\n<dev-box>\n<davincid>\n<bridge>\n", log);
}

test "lima and orbstack pass explicit -- separator before remote command" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const lima = try buildArgv(arena, "limactl", .{ .runtime = .lima, .target = "ubuntu-dev" });
    try testing.expectEqualStrings("limactl", std.mem.span(lima[0].?));
    try testing.expectEqualStrings("shell", std.mem.span(lima[1].?));
    try testing.expectEqualStrings("ubuntu-dev", std.mem.span(lima[2].?));
    try testing.expectEqualStrings("--", std.mem.span(lima[3].?));
    try testing.expectEqualStrings("davincid", std.mem.span(lima[4].?));

    const orb = try buildArgv(arena, "orbctl", .{ .runtime = .orbstack, .target = "fedora" });
    try testing.expectEqualStrings("orbctl", std.mem.span(orb[0].?));
    try testing.expectEqualStrings("run", std.mem.span(orb[1].?));
    try testing.expectEqualStrings("-m", std.mem.span(orb[2].?));
    try testing.expectEqualStrings("fedora", std.mem.span(orb[3].?));
    try testing.expectEqualStrings("--", std.mem.span(orb[4].?));
}

test "reports not_found when the runtime reports a missing container" {
    var fixture = try FakeFixture.init();
    defer fixture.deinit();
    const exe = try fixture.installCli();
    defer testing.allocator.free(exe);
    try fixture.write("stderr", "Error: No such container: ghost\n", 0o600);
    try fixture.write("code", "1\n", 0o600);

    var recorded: RecordedDiagnostic = .{};
    var stream = try open(testing.allocator, .{
        .runtime = .podman,
        .executable = exe,
        .target = "ghost",
        .diagnostics = recorded.sink(),
    });
    var stream_open = true;
    defer if (stream_open) stream.close();

    var buffer: [32]u8 = undefined;
    var attempts: usize = 0;
    while (attempts < 400) : (attempts += 1) {
        _ = stream.read(&buffer) catch |err| switch (err) {
            transport_mod.Error.WouldBlock => {
                sleepMs(5);
                continue;
            },
            transport_mod.Error.EndOfStream => break,
            else => return err,
        };
    }
    stream.close();
    stream_open = false;
    try testing.expect(recorded.saw_not_found);
}
