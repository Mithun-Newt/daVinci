//! C ABI client: one P6.1 connection driven by one I/O thread, plus the
//! immutable frame copy the app draws. The connection owns the mirror. A
//! frame copy holds the connection's mirror lock only for the engine's
//! begin-update phase and finishes unlocked.
const std = @import("std");
const terminal = @import("terminal");
const protocol = @import("protocol");
const abi = @import("abi.zig");
const app_mod = @import("app.zig");
const control_mod = @import("control.zig");
const attach_mod = @import("attach.zig");
const connection_mod = @import("connection.zig");
const transport_mod = @import("transport.zig");
const ssh = @import("ssh.zig");
const Mutex = @import("mutex.zig").Mutex;

pub const Wake = struct {
    context: ?*anyopaque,
    callback: *const fn (?*anyopaque) callconv(.c) void,
};

pub const Error = error{
    AlreadyConnected,
    NotConnected,
    NotFound,
    InvalidArgument,
    Unavailable,
    OutOfMemory,
    OutOfSpace,
    LimitExceeded,
    TerminalFailed,
    ProcessingFailed,
} || terminal.Error || std.Thread.SpawnError;

pub const Frame = struct {
    abi: abi.Frame,
    source: terminal.RenderFrame,

    pub fn deinit(self: *Frame) void {
        self.source.deinit();
        self.* = undefined;
    }
};

const PathContext = struct {
    path: []const u8,
};

pub const max_remote_diagnostic_bytes: usize = 1024;

pub const DiagnosticCapture = struct {
    kind: abi.RemoteDiagnosticKind = .none,
    len: usize = 0,
    text: [max_remote_diagnostic_bytes]u8 = undefined,

    fn clear(self: *DiagnosticCapture) void {
        self.kind = .none;
        self.len = 0;
    }

    fn copyFrom(self: *DiagnosticCapture, other: *const DiagnosticCapture) void {
        self.kind = other.kind;
        self.len = other.len;
        if (other.len != 0) @memcpy(self.text[0..other.len], other.text[0..other.len]);
    }

    pub fn record(self: *DiagnosticCapture, raw_kind: ssh.DiagnosticKind, raw_text: []const u8) void {
        const kind = diagnosticKindFromSsh(raw_kind);
        if (diagnosticPriority(kind) <= diagnosticPriority(self.kind)) return;
        var sanitized: [max_remote_diagnostic_bytes]u8 = undefined;
        const clean = sanitizeDiagnosticLine(raw_text, &sanitized);
        if (clean.len == 0) return;
        self.kind = kind;
        self.len = clean.len;
        @memcpy(self.text[0..clean.len], clean);
    }
};

const ControlCapture = struct {
    diagnostic: DiagnosticCapture = .{},
    upstream: ?ssh.DiagnosticSink = null,
};

/// Owns the borrowed SSH options for one remote connection. The destination is
/// duplicated because the C caller's string does not outlive the call; every
/// other option points at the same static defaults the transport already uses.
const RemoteContext = struct {
    allocator: std.mem.Allocator,
    client: *Client,
    destination: [:0]u8,
    upstream_diagnostics: ?ssh.DiagnosticSink,
    connector: ssh.Connector,

    fn deinit(self: *RemoteContext) void {
        self.allocator.free(self.destination);
        self.allocator.destroy(self);
    }
};

const PendingInput = struct {
    message_type: protocol.MessageType,
    bytes: []u8,
};

pub const Client = struct {
    allocator: std.mem.Allocator,
    mutex: Mutex = .{},
    wake: ?Wake = null,
    app: app_mod.App,
    thread: ?std.Thread = null,
    running: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    failed: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),

    connection: ?*connection_mod.Connection = null,
    path_context: ?*PathContext = null,
    remote_context: ?*RemoteContext = null,
    pane_id: u128 = 0,
    view_size: attach_mod.ViewSize = .{ .cols = 80, .rows = 24 },
    attached: bool = false,
    handle: u64 = 0,
    pending_attach: ?connection_mod.AttachOptions = null,
    pending_detach: bool = false,
    pending_history: bool = false,
    pending_input: std.ArrayList(PendingInput) = .empty,
    pending_input_bytes: usize = 0,
    control_response: std.ArrayList(u8) = .empty,
    control_mutex: Mutex = .{},
    remote_diagnostic: DiagnosticCapture = .{},
    streaming_diagnostic: DiagnosticCapture = .{},
    connection_state: std.atomic.Value(u8) = std.atomic.Value(u8).init(0),
    frame_sequence: u64 = 0,
    frame_mutex: Mutex = .{},
    /// Pipe that wakes the I/O thread's poll; see `App.wake_fd`.
    wake_pipe: ?[2]std.posix.fd_t = null,
    render: *terminal.RenderState,
    selection: abi.Selection = .{
        .size = @sizeOf(abi.Selection),
        .start_col = 0,
        .start_row = 0,
        .end_col = 0,
        .end_row = 0,
        .kind = 0,
    },

    pub fn init(allocator: std.mem.Allocator, wake: ?Wake) Error!*Client {
        // A daemon can close a socket while this process is still writing to
        // it. The default SIGPIPE action would kill the whole app, so the
        // client ignores it and reports the write as EndOfStream instead.
        // The daemon does the same for its own sockets.
        ignoreSigpipe();
        const self = try allocator.create(Client);
        errdefer allocator.destroy(self);
        const render = try terminal.RenderState.init(allocator);
        self.* = .{
            .allocator = allocator,
            .wake = wake,
            .app = app_mod.App.init(allocator, .{}),
            .render = render,
        };
        return self;
    }

    pub fn deinit(self: *Client) void {
        self.stop();
        for (self.pending_input.items) |item| self.allocator.free(item.bytes);
        self.pending_input.deinit(self.allocator);
        self.control_response.deinit(self.allocator);
        self.render.deinit();
        self.app.deinit();
        if (self.path_context) |context| {
            self.allocator.free(context.path);
            self.allocator.destroy(context);
        }
        if (self.remote_context) |context| context.deinit();
        self.allocator.destroy(self);
    }

    /// Cuts the I/O thread's poll short so queued input, resizes and attach
    /// changes go out now instead of on the next tick.
    fn kick(self: *Client) void {
        const pipe = self.wake_pipe orelse return;
        const byte = [1]u8{1};
        // A full pipe already guarantees a wakeup, so a short write is fine.
        _ = std.c.write(pipe[1], &byte, 1);
    }

    pub fn setWake(self: *Client, wake: ?Wake) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        self.wake = wake;
    }

    fn notify(self: *Client) void {
        self.mutex.lock();
        const wake = self.wake;
        self.mutex.unlock();
        if (wake) |value| value.callback(value.context);
    }

    pub fn connect(self: *Client, socket_path: []const u8) !void {
        if (self.connection != null) return error.AlreadyConnected;
        if (socket_path.len == 0) return error.InvalidArgument;

        const path = try self.allocator.dupe(u8, socket_path);
        errdefer self.allocator.free(path);
        const context = try self.allocator.create(PathContext);
        errdefer self.allocator.destroy(context);
        context.* = .{ .path = path };

        var bytes: [16]u8 = undefined;
        std.c.arc4random_buf(&bytes, bytes.len);
        var machine = std.mem.readInt(u128, &bytes, .little);
        if (machine == 0) machine = 1;
        const connection = self.app.add(.{
            .machine = machine,
            .connector = .{ .context = context, .connect = connectUnix },
        }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.InvalidArgument,
        };
        self.connection = connection;
        self.path_context = context;
        try self.start();
    }

    /// Connects to a remote daemon through the system SSH client and the
    /// `davincid bridge` command. `destination` is `user@host`; the port, when
    /// present, becomes SSH's `-p` so a colon is never parsed as part of the
    /// host name. Control requests use their own short-lived SSH transport,
    /// exactly as the local path opens a fresh Unix socket per request.
    pub fn connectRemote(
        self: *Client,
        destination: []const u8,
        port: ?u16,
    ) !void {
        try self.connectRemoteOptions(.{ .destination = destination, .port = port });
    }

    /// The test seam: the caller may replace the SSH executable or command.
    /// Every slice in `options` is borrowed for the life of this client.
    pub fn connectRemoteOptions(self: *Client, options: ssh.Options) !void {
        if (self.connection != null) return error.AlreadyConnected;
        if (options.destination.len == 0) return error.InvalidArgument;
        ssh.validate(options) catch return error.InvalidArgument;

        const destination = try self.allocator.dupeSentinel(u8, options.destination, 0);
        const context = self.allocator.create(RemoteContext) catch |err| {
            self.allocator.free(destination);
            return err;
        };
        var effective = options;
        effective.destination = destination;
        effective.diagnostics = .{
            .context = context,
            .onDiagnostic = onStreamingDiagnostic,
        };
        context.* = .{
            .allocator = self.allocator,
            .client = self,
            .destination = destination,
            .upstream_diagnostics = options.diagnostics,
            .connector = ssh.Connector.init(effective),
        };

        const machine = randomMachine();
        const connection = self.app.add(.{
            .machine = machine,
            .connector = .{ .context = context, .connect = connectRemoteStream },
        }) catch |err| {
            context.deinit();
            return switch (err) {
                error.OutOfMemory => error.OutOfMemory,
                else => error.InvalidArgument,
            };
        };
        self.connection = connection;
        self.remote_context = context;
        self.clearAllRemoteDiagnostics();
        self.start() catch |err| {
            // A failed thread spawn must not leave a connection pointing at
            // the freed connector.
            self.connection = null;
            self.remote_context = null;
            _ = self.app.remove(machine);
            context.deinit();
            return err;
        };
    }

    fn start(self: *Client) Error!void {
        if (self.thread != null) return;
        self.failed.store(false, .release);
        self.running.store(true, .release);
        errdefer self.running.store(false, .release);
        self.openWakePipe();
        errdefer self.closeWakePipe();
        self.thread = try std.Thread.spawn(.{}, runThread, .{self});
    }

    fn stop(self: *Client) void {
        if (self.thread) |thread| {
            self.running.store(false, .release);
            self.kick();
            thread.join();
            self.thread = null;
        }
        self.closeWakePipe();
    }

    /// A pipe that cannot be created leaves the thread on its poll tick,
    /// which is slower but still correct.
    fn openWakePipe(self: *Client) void {
        if (self.wake_pipe != null) return;
        var fds: [2]std.c.fd_t = undefined;
        if (std.c.pipe(&fds) != 0) return;
        for (fds) |fd| {
            const flags = std.c.fcntl(fd, std.c.F.GETFL);
            const nonblock: c_int = @bitCast(@as(u32, @bitCast(std.c.O{ .NONBLOCK = true })));
            _ = std.c.fcntl(fd, std.c.F.SETFL, flags | nonblock);
            _ = std.c.fcntl(fd, std.c.F.SETFD, @as(c_int, std.c.FD_CLOEXEC));
        }
        self.wake_pipe = fds;
        self.app.wake_fd = fds[0];
    }

    fn closeWakePipe(self: *Client) void {
        const pipe = self.wake_pipe orelse return;
        self.app.wake_fd = null;
        _ = std.c.close(pipe[0]);
        _ = std.c.close(pipe[1]);
        self.wake_pipe = null;
    }

    fn runThread(self: *Client) void {
        while (self.running.load(.acquire)) {
            self.applyPending();
            const before = if (self.connection) |connection| connection.generation() else 0;
            self.app.step(50) catch {
                self.failed.store(true, .release);
                break;
            };
            self.publishState();
            self.flushInput();
            const after = if (self.connection) |connection| connection.generation() else before;
            if (after != before) self.notify();
        }
        self.connection_state.store(3, .release);
    }

    fn publishState(self: *Client) void {
        var state: u8 = 0;
        if (self.failed.load(.acquire)) {
            state = 3;
        } else if (self.connection) |connection| {
            if (connection.state == .ready) state = if (connection.engine_matches) 1 else 2;
        }
        const previous = self.connection_state.load(.monotonic);
        if ((state == 1 or state == 2) and previous != 1 and previous != 2) {
            self.clearAllRemoteDiagnostics();
        }
        self.connection_state.store(state, .release);
    }

    fn clearRemoteDiagnostic(self: *Client) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        self.remote_diagnostic.clear();
    }

    fn clearAllRemoteDiagnostics(self: *Client) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        self.remote_diagnostic.clear();
        self.streaming_diagnostic.clear();
    }

    fn resetStreamingDiagnostic(self: *Client) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        self.streaming_diagnostic.clear();
    }

    fn replaceRemoteDiagnostic(self: *Client, capture: *const DiagnosticCapture) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        self.remote_diagnostic.copyFrom(capture);
    }

    fn recordStreamingDiagnostic(self: *Client, diagnostic: ssh.Diagnostic) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        const before_kind = self.streaming_diagnostic.kind;
        const before_len = self.streaming_diagnostic.len;
        self.streaming_diagnostic.record(diagnostic.kind, diagnostic.text);
        if (self.streaming_diagnostic.kind != before_kind or
            self.streaming_diagnostic.len != before_len)
        {
            self.remote_diagnostic.copyFrom(&self.streaming_diagnostic);
        }
    }

    /// Reads the latest sanitized remote SSH stderr diagnostic. Passing a null
    /// buffer queries the kind and required byte length without copying.
    pub fn remoteDiagnostic(
        self: *Client,
        out_info: *abi.RemoteDiagnostic,
        buffer: ?[*]u8,
        capacity: usize,
    ) Error!void {
        if (out_info.size < @sizeOf(abi.RemoteDiagnostic)) return error.InvalidArgument;
        self.mutex.lock();
        defer self.mutex.unlock();
        out_info.reserved = 0;
        const kind = self.remote_diagnostic.kind;
        const needed = self.remote_diagnostic.len;
        if (kind == .none or needed == 0) {
            out_info.kind = @intFromEnum(abi.RemoteDiagnosticKind.none);
            out_info.text_len = 0;
            return;
        }
        out_info.kind = @intFromEnum(kind);
        out_info.text_len = needed;
        if (buffer == null) return;
        if (capacity < needed) return error.LimitExceeded;
        @memcpy(buffer.?[0..needed], self.remote_diagnostic.text[0..needed]);
    }

    pub fn attach(self: *Client, pane_id: u128, size: abi.ViewSize) !u64 {
        const connection = self.connection orelse return error.NotConnected;
        const view = try viewSize(size);
        const options = connection_mod.AttachOptions{ .pane_id = pane_id, .view_size = view };
        if (self.thread == null) {
            try connection.setAttach(options, connection_mod.monotonicMs());
        } else {
            self.mutex.lock();
            self.pending_attach = options;
            self.pending_detach = false;
            self.mutex.unlock();
            self.kick();
        }
        self.pane_id = pane_id;
        self.view_size = view;
        self.attached = true;
        self.handle +%= 1;
        if (self.handle == 0) self.handle = 1;
        self.notify();
        return self.handle;
    }

    pub fn detach(self: *Client, stream_id: u64) !void {
        if (!self.attached or stream_id != self.handle) return error.NotFound;
        const connection = self.connection orelse return error.NotConnected;
        if (self.thread == null) {
            try connection.setAttach(null, connection_mod.monotonicMs());
        } else {
            self.mutex.lock();
            self.pending_attach = null;
            self.pending_detach = true;
            self.mutex.unlock();
            self.kick();
        }
        self.attached = false;
        self.notify();
    }

    /// Fetch the full-history snapshot after a READY-only catch-up.
    pub fn requestHistory(self: *Client, stream_id: u64) !void {
        if (!self.attached or stream_id != self.handle) return error.NotFound;
        const connection = self.connection orelse return error.NotConnected;
        if (self.thread == null) {
            try connection.requestHistory();
        } else {
            self.mutex.lock();
            self.pending_history = true;
            self.mutex.unlock();
            self.kick();
        }
        self.notify();
    }

    pub fn setViewSize(self: *Client, stream_id: u64, size: abi.ViewSize) !void {
        if (!self.attached or stream_id != self.handle) return error.NotFound;
        const connection = self.connection orelse return error.NotConnected;
        const view = try viewSize(size);
        const options = connection_mod.AttachOptions{ .pane_id = self.pane_id, .view_size = view };
        if (self.thread == null) {
            try connection.setAttach(options, connection_mod.monotonicMs());
        } else {
            self.mutex.lock();
            self.pending_attach = options;
            self.pending_detach = false;
            self.mutex.unlock();
        }
        self.view_size = view;
        self.kick();
        self.notify();
    }

    pub fn sendText(self: *Client, stream_id: u64, bytes: []const u8) !void {
        if (!self.attached or stream_id != self.handle) return error.NotFound;
        const connection = self.connection orelse return error.NotConnected;
        if (bytes.len == 0) return;
        if (self.thread == null) {
            try connection.sendInputPayload(.input, bytes);
            return;
        }
        try self.queueInput(.input, bytes);
    }

    pub fn sendKey(self: *Client, stream_id: u64, event: abi.Key) !void {
        if (!self.attached or stream_id != self.handle) return error.NotFound;
        const connection = self.connection orelse return error.NotConnected;
        if (event.size < @sizeOf(abi.Key)) return error.InvalidArgument;
        if (event.text == null and event.text_len != 0) return error.InvalidArgument;
        const text: []const u8 = if (event.text_len == 0) &.{} else event.text[0..event.text_len];
        if (text.len > protocol.binary.Key.text_max) return error.LimitExceeded;
        const key = protocol.binary.Key{
            .action = event.action,
            .flags = event.flags,
            .mods = event.mods,
            .consumed_mods = event.consumed_mods,
            .key = event.key,
            .unshifted = event.unshifted,
            .text = text,
        };
        const length = try protocol.binary.encodedLen(.{ .key = key });
        const payload = try self.allocator.alloc(u8, length);
        defer self.allocator.free(payload);
        _ = try protocol.binary.encode(payload, .{ .key = key });
        if (self.thread == null) {
            try connection.sendInputPayload(.key, payload);
            return;
        }
        try self.queueInput(.key, payload);
    }

    pub fn sendPaste(
        self: *Client,
        stream_id: u64,
        paste_id: u32,
        last: bool,
        bytes: []const u8,
    ) !void {
        if (!self.attached or stream_id != self.handle) return error.NotFound;
        const connection = self.connection orelse return error.NotConnected;
        if (bytes.len > protocol.binary.Paste.bytes_max) return error.LimitExceeded;
        const paste = protocol.binary.Paste{ .paste_id = paste_id, .last = last, .bytes = bytes };
        const length = try protocol.binary.encodedLen(.{ .paste = paste });
        const payload = try self.allocator.alloc(u8, length);
        defer self.allocator.free(payload);
        _ = try protocol.binary.encode(payload, .{ .paste = paste });
        if (self.thread == null) {
            try connection.sendInputPayload(.paste, payload);
            return;
        }
        try self.queueInput(.paste, payload);
    }

    fn queueInput(self: *Client, message_type: protocol.MessageType, bytes: []const u8) !void {
        const copy = try self.allocator.dupe(u8, bytes);
        errdefer self.allocator.free(copy);
        self.mutex.lock();
        defer self.mutex.unlock();
        if (copy.len > protocol.limits.pending_input_per_pane_max -| self.pending_input_bytes)
            return error.LimitExceeded;
        try self.pending_input.append(self.allocator, .{ .message_type = message_type, .bytes = copy });
        self.pending_input_bytes += copy.len;
        self.kick();
    }

    /// Opens a short-lived synchronous control connection and stores the raw
    /// RESPONSE payload for the app wrapper. It never shares the streaming
    /// connection's request IDs or state.
    pub fn controlRequest(
        self: *Client,
        request_id: u64,
        method: []const u8,
        params: []const u8,
    ) !void {
        self.control_mutex.lock();
        defer self.control_mutex.unlock();
        var response: std.ArrayList(u8) = .empty;
        defer response.deinit(self.allocator);
        if (self.remote_context) |context| {
            var capture: ControlCapture = .{
                .upstream = context.upstream_diagnostics,
            };
            var options = context.connector.options;
            options.diagnostics = .{
                .context = &capture,
                .onDiagnostic = onControlDiagnostic,
            };
            const outcome: anyerror!void = blk: {
                var transport = ssh.open(self.allocator, options) catch |err| switch (err) {
                    error.OutOfMemory => break :blk error.OutOfMemory,
                    else => break :blk error.NotConnected,
                };
                defer transport.close();
                break :blk control_mod.requestTransport(
                    self.allocator,
                    transport,
                    request_id,
                    method,
                    params,
                    &response,
                );
            };
            outcome catch |err| {
                // Publish only after close() has drained remaining stderr. If
                // this control attempt produced no stderr, preserve any prior
                // diagnostic from the streaming session or earlier failure.
                if (capture.diagnostic.kind != .none) {
                    self.replaceRemoteDiagnostic(&capture.diagnostic);
                }
                return err;
            };
            self.clearRemoteDiagnostic();
        } else {
            const path = if (self.path_context) |context| context.path else return error.NotConnected;
            try control_mod.request(self.allocator, path, request_id, method, params, &response);
        }

        self.mutex.lock();
        self.control_response.clearRetainingCapacity();
        const appended = self.control_response.appendSlice(self.allocator, response.items);
        self.mutex.unlock();
        try appended;
        self.notify();
    }

    pub fn responseBytes(self: *Client, buffer: ?[*]u8, capacity: usize, out_len: *usize) !void {
        self.mutex.lock();
        defer self.mutex.unlock();
        out_len.* = self.control_response.items.len;
        if (buffer == null) return;
        if (capacity < self.control_response.items.len) return error.LimitExceeded;
        @memcpy(buffer.?[0..self.control_response.items.len], self.control_response.items);
    }

    fn applyPending(self: *Client) void {
        self.mutex.lock();
        const attach_request = self.pending_attach;
        const detach_request = self.pending_detach;
        const history_request = self.pending_history;
        self.pending_attach = null;
        self.pending_detach = false;
        self.pending_history = false;
        self.mutex.unlock();

        const connection = self.connection orelse return;
        if (detach_request) {
            connection.setAttach(null, connection_mod.monotonicMs()) catch {};
        } else if (attach_request) |options| {
            connection.setAttach(options, connection_mod.monotonicMs()) catch {};
        } else if (history_request) {
            connection.requestHistory() catch {};
        }
    }

    fn flushInput(self: *Client) void {
        self.mutex.lock();
        defer self.mutex.unlock();

        const connection = self.connection orelse {
            // No transport means these events can never be delivered. Keep the
            // documented rule: input from a disconnected client is dropped,
            // never replayed on the next connection.
            for (self.pending_input.items) |item| self.allocator.free(item.bytes);
            self.pending_input.clearRetainingCapacity();
            self.pending_input_bytes = 0;
            return;
        };

        var sent: usize = 0;
        while (sent < self.pending_input.items.len) {
            const item = self.pending_input.items[sent];
            connection.sendInputPayload(item.message_type, item.bytes) catch |err| switch (err) {
                // The socket queue is full. Leave this and every later event
                // in place and retry after the next flush; dropping here would
                // lose characters typed faster than the link drains.
                error.QueueFull => break,
                else => {
                    // The connection refused this event. Drop only this one so
                    // a later, still-deliverable event keeps its place.
                    self.allocator.free(item.bytes);
                    _ = self.pending_input.orderedRemove(sent);
                    self.pending_input_bytes -= item.bytes.len;
                    continue;
                },
            };
            sent += 1;
        }

        if (sent != 0) {
            for (self.pending_input.items[0..sent]) |item| {
                self.pending_input_bytes -= item.bytes.len;
                self.allocator.free(item.bytes);
            }
            const remaining = self.pending_input.items.len - sent;
            std.mem.copyForwards(
                PendingInput,
                self.pending_input.items[0..remaining],
                self.pending_input.items[sent..],
            );
            self.pending_input.shrinkRetainingCapacity(remaining);
        }
    }

    pub fn acquireFrame(self: *Client, stream_id: u64, allocator: std.mem.Allocator) !*Frame {
        if (!self.attached or stream_id != self.handle) return error.NotFound;
        const connection = self.connection orelse return error.NotConnected;

        self.frame_mutex.lock();
        defer self.frame_mutex.unlock();
        if (!try connection.beginFrame(self.render)) return error.NotFound;
        try self.render.end();
        var source = try self.render.copy(allocator);
        errdefer source.deinit();
        try self.render.clean();

        const frame = try allocator.create(Frame);
        errdefer allocator.destroy(frame);
        self.frame_sequence +%= 1;
        frame.* = .{
            .source = source,
            .abi = makeAbiFrame(source, self.frame_sequence),
        };
        return frame;
    }

    pub fn setSelection(self: *Client, stream_id: u64, selection: abi.Selection) !void {
        if (!self.attached or stream_id != self.handle) return error.NotFound;
        if (selection.size < @sizeOf(abi.Selection)) return error.InvalidArgument;
        if (selection.kind > 4) return error.InvalidArgument;
        self.selection = selection;
        self.notify();
    }

    pub fn selectionText(self: *Client, stream_id: u64, allocator: std.mem.Allocator) ![]u8 {
        if (!self.attached or stream_id != self.handle) return error.NotFound;
        if (self.selection.kind == 0) return allocator.alloc(u8, 0);
        if (self.selection.start_col < 0 or self.selection.start_row < 0 or
            self.selection.end_col < 0 or self.selection.end_row < 0)
            return error.InvalidArgument;
        if (self.selection.start_col > std.math.maxInt(u16) or
            self.selection.end_col > std.math.maxInt(u16) or
            self.selection.start_row > std.math.maxInt(u16) or
            self.selection.end_row > std.math.maxInt(u16))
            return error.InvalidArgument;

        const connection = self.connection orelse return error.NotConnected;
        const start_col: u16 = @intCast(self.selection.start_col);
        const start_row: u16 = @intCast(self.selection.start_row);
        const end_col: u16 = @intCast(self.selection.end_col);
        const end_row: u16 = @intCast(self.selection.end_row);
        const range = terminal.TextRange{
            .start = .{ .column = @min(start_col, end_col), .row = @min(start_row, end_row) },
            .end = .{ .column = @max(start_col, end_col), .row = @max(start_row, end_row) },
            .rectangle = self.selection.kind == 4,
        };
        return (try connection.formatText(allocator, .{
            .format = .plain,
            .max_bytes = protocol.limits.frame_payload_max,
            .range = range,
        })) orelse error.NotFound;
    }

    /// Read the explicit OSC 8 URI at one viewport cell. A cell with no link
    /// returns null; the app never guesses a target from displayed text.
    pub fn hyperlinkUri(
        self: *Client,
        stream_id: u64,
        allocator: std.mem.Allocator,
        column: u16,
        row: u32,
    ) !?[]u8 {
        if (!self.attached or stream_id != self.handle) return error.NotFound;
        const connection = self.connection orelse return error.NotConnected;
        return try connection.hyperlinkUri(allocator, column, row);
    }

    /// Copy the attached view's latest program title, bounded by `out`.
    pub fn title(self: *Client, stream_id: u64, out: []u8) ![]u8 {
        if (!self.attached or stream_id != self.handle) return error.NotFound;
        const connection = self.connection orelse return error.NotConnected;
        return try connection.title(out);
    }

    pub fn search(
        self: *Client,
        stream_id: u64,
        allocator: std.mem.Allocator,
        needle: []const u8,
        flags: u32,
    ) !abi.SearchResult {
        if (!self.attached or stream_id != self.handle) return error.NotFound;
        if (needle.len == 0) return error.InvalidArgument;
        const connection = self.connection orelse return error.NotConnected;
        const text = (try connection.formatText(allocator, .{
            .format = .plain,
            .max_bytes = protocol.limits.scrollback_per_pane_max,
            .range = null,
        })) orelse return error.NotFound;
        defer allocator.free(text);

        var matches: u32 = 0;
        var first: u32 = 0;
        var selected: u32 = 0;
        const case_sensitive = flags & 1 != 0;
        var offset: usize = 0;
        while (offset <= text.len) {
            const found = if (case_sensitive)
                std.mem.indexOf(u8, text[offset..], needle)
            else
                indexOfIgnoreCase(text[offset..], needle);
            const relative = found orelse break;
            const absolute = offset + relative;
            if (matches == 0) first = @intCast(absolute);
            selected = @intCast(absolute);
            matches +|= 1;
            offset = absolute + 1;
        }
        if (flags & 2 != 0 and matches != 0) selected = first;
        return .{
            .size = @sizeOf(abi.SearchResult),
            .matches = matches,
            .first_offset = first,
            .selected_offset = selected,
        };
    }

    pub fn scroll(self: *Client, stream_id: u64, kind: u32, value: i32) !void {
        if (!self.attached or stream_id != self.handle) return error.NotFound;
        const connection = self.connection orelse return error.NotConnected;
        if (!try connection.scroll(kind, value)) return error.NotFound;
        self.notify();
    }
};

fn connectUnix(context: *anyopaque, allocator: std.mem.Allocator) transport_mod.ConnectError!transport_mod.Transport {
    const path: *PathContext = @ptrCast(@alignCast(context));
    return transport_mod.connectUnix(allocator, path.path);
}

fn connectRemoteStream(
    raw_context: *anyopaque,
    allocator: std.mem.Allocator,
) transport_mod.ConnectError!transport_mod.Transport {
    const context: *RemoteContext = @ptrCast(@alignCast(raw_context));
    context.client.resetStreamingDiagnostic();
    return ssh.open(allocator, context.connector.options) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.Connect,
    };
}

fn onStreamingDiagnostic(raw_context: *anyopaque, diagnostic: ssh.Diagnostic) void {
    const context: *RemoteContext = @ptrCast(@alignCast(raw_context));
    context.client.recordStreamingDiagnostic(diagnostic);
    if (context.upstream_diagnostics) |sink| {
        sink.onDiagnostic(sink.context, diagnostic);
    }
}

fn onControlDiagnostic(raw_context: *anyopaque, diagnostic: ssh.Diagnostic) void {
    const capture: *ControlCapture = @ptrCast(@alignCast(raw_context));
    capture.diagnostic.record(diagnostic.kind, diagnostic.text);
    if (capture.upstream) |sink| {
        sink.onDiagnostic(sink.context, diagnostic);
    }
}

fn diagnosticKindFromSsh(kind: ssh.DiagnosticKind) abi.RemoteDiagnosticKind {
    return switch (kind) {
        .stderr => .stderr,
        .host_key_changed => .host_key_changed,
        .host_key_unknown => .host_key_unknown,
        .authentication_failed => .authentication_failed,
    };
}

fn diagnosticPriority(kind: abi.RemoteDiagnosticKind) u8 {
    return switch (kind) {
        .none => 0,
        .stderr => 1,
        .authentication_failed => 2,
        .host_key_unknown => 3,
        .host_key_changed => 4,
    };
}

/// Strips ASCII control characters, collapses/trims whitespace, cuts at a
/// valid UTF-8 boundary when truncated, and drops empty or decoration-only
/// lines such as `@@@@...`.
pub fn sanitizeDiagnosticLine(
    raw: []const u8,
    out: *[max_remote_diagnostic_bytes]u8,
) []const u8 {
    var len: usize = 0;
    var pending_space = false;
    var truncated = false;
    for (raw) |byte| {
        if (byte == ' ' or byte == '\t') {
            if (len > 0) pending_space = true;
            continue;
        }
        if (byte < 0x20 or byte == 0x7F) continue;
        if (pending_space) {
            if (len + 1 >= out.len) {
                truncated = true;
                break;
            }
            out[len] = ' ';
            len += 1;
            pending_space = false;
        }
        if (len >= out.len) {
            truncated = true;
            break;
        }
        out[len] = byte;
        len += 1;
    }
    const slice = if (truncated) trimUtf8Tail(out[0..len]) else out[0..len];
    var has_content = false;
    for (slice) |byte| {
        if (std.ascii.isAlphanumeric(byte) or byte >= 0x80) {
            has_content = true;
            break;
        }
    }
    return if (has_content) slice else slice[0..0];
}

fn trimUtf8Tail(slice: []const u8) []const u8 {
    var end = slice.len;
    if (end == 0) return slice;
    var start = end - 1;
    var steps: usize = 0;
    while (start > 0 and steps < 3 and (slice[start] & 0xC0) == 0x80) {
        start -= 1;
        steps += 1;
    }
    const lead = slice[start];
    const expected: usize = if (lead < 0x80)
        1
    else if ((lead & 0xE0) == 0xC0)
        2
    else if ((lead & 0xF0) == 0xE0)
        3
    else if ((lead & 0xF8) == 0xF0)
        4
    else
        return slice[0..start];
    if (end - start < expected) end = start;
    return slice[0..end];
}

fn randomMachine() u128 {
    var bytes: [16]u8 = undefined;
    std.c.arc4random_buf(&bytes, bytes.len);
    var machine = std.mem.readInt(u128, &bytes, .little);
    if (machine == 0) machine = 1;
    return machine;
}

pub fn viewSize(size: abi.ViewSize) Error!attach_mod.ViewSize {
    if (size.size < @sizeOf(abi.ViewSize)) return error.InvalidArgument;
    const value = attach_mod.ViewSize{
        .cols = size.cols,
        .rows = size.rows,
        .cell_w = size.cell_width,
        .cell_h = size.cell_height,
    };
    value.validate() catch return error.InvalidArgument;
    return value;
}

fn indexOfIgnoreCase(haystack: []const u8, needle: []const u8) ?usize {
    if (needle.len == 0) return 0;
    if (haystack.len < needle.len) return null;
    var index: usize = 0;
    while (index + needle.len <= haystack.len) : (index += 1) {
        var matched = true;
        for (needle, 0..) |byte, offset| {
            if (std.ascii.toLower(haystack[index + offset]) != std.ascii.toLower(byte)) {
                matched = false;
                break;
            }
        }
        if (matched) return index;
    }
    return null;
}

fn slicePtr(comptime T: type, slice: []const T) [*c]const T {
    return if (slice.len == 0) null else slice.ptr;
}

pub fn makeAbiFrame(source: terminal.RenderFrame, sequence: u64) abi.Frame {
    return .{
        .size = @sizeOf(abi.Frame),
        .abi_version = abi.abi_version,
        .cols = source.cols,
        .rows = source.rows,
        .cursor_col = source.cursor.column,
        .cursor_row = source.cursor.row,
        .cursor_style = source.cursor.style,
        .cursor_visible = @intFromBool(source.cursor.visible),
        .cursor_blinking = @intFromBool(source.cursor.blinking),
        .default_fg = source.default_fg,
        .default_bg = source.default_bg,
        .cursor_color = source.cursor_color,
        .cursor_color_default = @intFromBool(source.cursor_color_default),
        .dirty_row_count = @intCast(source.dirty_rows.len),
        .row_count = source.rows,
        .sequence = sequence,
        .row_ids = slicePtr(abi.RowId, source.row_ids),
        .dirty_rows = slicePtr(u32, source.dirty_rows),
        .cells = slicePtr(abi.Cell, source.cells),
        .grapheme_count = @intCast(source.graphemes.len),
        .graphemes = slicePtr(abi.Grapheme, source.graphemes),
        .codepoint_count = @intCast(source.codepoints.len),
        .codepoints = slicePtr(u32, source.codepoints),
        .image_count = @intCast(source.images.len),
        .images = slicePtr(abi.Image, source.images),
        .image_bytes = 0,
        .image_data = null,
    };
}

fn ignoreSigpipe() void {
    const action: std.c.Sigaction = .{
        .handler = .{ .handler = std.c.SIG.IGN },
        .mask = 0,
        .flags = 0,
    };
    _ = std.c.sigaction(.PIPE, &action, null);
}

test "the client ignores SIGPIPE before it opens a transport" {
    const testing = std.testing;
    const client = try Client.init(testing.allocator, null);
    defer client.deinit();
    var action: std.c.Sigaction = undefined;
    try testing.expectEqual(@as(c_int, 0), std.c.sigaction(.PIPE, null, &action));
    try testing.expect(action.handler.handler == std.c.SIG.IGN);
}

test "queued input survives a full outgoing queue" {
    const testing = std.testing;
    const ts = @import("test-support.zig");

    const allocator = testing.allocator;
    const memory = try ts.Memory.init(allocator);
    defer memory.deinit();

    const view: attach_mod.ViewSize = .{ .cols = 16, .rows = 2, .cell_w = 8, .cell_h = 16 };
    const stream_id: u64 = 3;
    const epoch: u32 = 7;
    var script: std.ArrayList(u8) = .empty;
    defer script.deinit(allocator);
    try ts.appendWelcome(&script, allocator);
    try ts.appendAttachResponse(&script, allocator, 0, stream_id, epoch);
    const snapshot = try ts.makeSnapshot(allocator, view, "hello");
    defer allocator.free(snapshot);
    try ts.appendSnapshot(&script, allocator, view, stream_id, 0, epoch, snapshot);
    try memory.push(script.items);
    memory.setEof(false);

    const client = try Client.init(allocator, null);
    defer client.deinit();
    client.connection = try client.app.add(.{ .machine = 9, .transport = memory.transport() });

    const requested_view = abi.ViewSize{
        .size = @sizeOf(abi.ViewSize),
        .cols = view.cols,
        .rows = view.rows,
        .cell_width = view.cell_w,
        .cell_height = view.cell_h,
    };
    var pane_id: [16]u8 = @splat(0);
    pane_id[15] = 1;
    const handle = try client.attach(std.mem.readInt(u128, &pane_id, .big), requested_view);
    for (0..200) |_| {
        try client.app.step(0);
        if (client.connection.?.mirror() != null) break;
    }
    try testing.expect(client.connection.?.mirror() != null);

    try client.queueInput(.input, "abc");
    client.connection.?.options.max_outgoing_bytes = 0;
    client.flushInput();
    try testing.expectEqual(@as(usize, 1), client.pending_input.items.len);
    try testing.expectEqual(@as(usize, 3), client.pending_input_bytes);

    client.connection.?.options.max_outgoing_bytes = 4096;
    client.flushInput();
    try testing.expectEqual(@as(usize, 0), client.pending_input.items.len);
    try testing.expectEqual(@as(usize, 0), client.pending_input_bytes);
    try testing.expectEqual(@as(usize, 1), client.connection.?.outgoing.items.len);
    _ = handle;
}

test {
    _ = @import("abi.zig");
    _ = @import("c-api-test.zig");
}
