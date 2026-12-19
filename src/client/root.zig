//! Client core: daemon connections and pane mirrors, plus the C ABI in
//! include/. One `App` owns the I/O thread for the connection layer; the C
//! ABI adds immutable frame acquisition on top.

const std = @import("std");

const terminal = @import("terminal");
const protocol = @import("protocol");
const version_options = @import("version_options");

pub const abi = @import("abi.zig");
pub const core = @import("client.zig");
pub const Client = core.Client;

pub const version = version_options.version;
pub const build = version_options.build;
pub const machine = @import("id.zig");
pub const transport = @import("transport.zig");
pub const backoff = @import("backoff.zig");
pub const session = @import("session.zig");
pub const attach = @import("attach.zig");
pub const connection = @import("connection.zig");
pub const app = @import("app.zig");
pub const ssh = @import("ssh.zig");

pub const MachineId = machine.MachineId;
pub const ScopedId = machine.ScopedId;
pub const App = app.App;
pub const Connection = connection.Connection;

/// The first C ABI symbol, so the app shell (P0.3) can prove it links.
export fn davinci_client_version() [*:0]const u8 {
    return version;
}

export fn davinci_client_abi_version() u32 {
    return abi.abi_version;
}

export fn davinci_client_new(
    wake: ?*const fn (?*anyopaque) callconv(.c) void,
    context: ?*anyopaque,
) ?*Client {
    const callback: ?core.Wake = if (wake) |value| .{
        .context = context,
        .callback = value,
    } else null;
    return Client.init(std.heap.c_allocator, callback) catch null;
}

export fn davinci_client_free(client: ?*Client) void {
    const value = client orelse return;
    value.deinit();
}

export fn davinci_client_connect(client: ?*Client, socket_path: ?[*:0]const u8) abi.Status {
    const value = client orelse return .invalid_argument;
    const path = socket_path orelse return .invalid_argument;
    value.connect(std.mem.span(path)) catch |err| return statusFor(err);
    return .ok;
}

/// App-local remote entry point. The destination is one SSH argument and the
/// transport never builds a shell command. A zero port means the user's SSH
/// config decides.
export fn davinci_client_connect_remote(
    client: ?*Client,
    destination: ?[*:0]const u8,
    port: u16,
) abi.Status {
    const value = client orelse return .invalid_argument;
    const host = destination orelse return .invalid_argument;
    const text = std.mem.span(host);
    if (text.len == 0) return .invalid_argument;
    value.connectRemote(text, if (port == 0) null else port) catch |err| return statusFor(err);
    return .ok;
}

export fn davinci_client_request(
    client: ?*Client,
    request_id: u64,
    method: ?[*:0]const u8,
    json: ?[*]const u8,
    json_len: usize,
) abi.Status {
    const value = client orelse return .invalid_argument;
    const name = method orelse return .invalid_argument;
    if (std.mem.span(name).len == 0) return .invalid_argument;
    if (json == null and json_len != 0) return .invalid_argument;
    const params: []const u8 = if (json_len == 0) &.{} else json.?[0..json_len];
    value.controlRequest(request_id, std.mem.span(name), params) catch |err| return statusFor(err);
    return .ok;
}

export fn davinci_client_response(
    client: ?*Client,
    buffer: ?[*]u8,
    capacity: usize,
    out_len: ?*usize,
) abi.Status {
    const value = client orelse return .invalid_argument;
    const length = out_len orelse return .invalid_argument;
    value.responseBytes(buffer, capacity, length) catch |err| return statusFor(err);
    return .ok;
}

export fn davinci_client_connection_state(client: ?*Client) u8 {
    const value = client orelse return 3;
    return value.connection_state.load(.acquire);
}

export fn davinci_client_attach(
    client: ?*Client,
    pane_id: ?[*]const u8,
    size: ?*const abi.ViewSize,
    out_stream_id: ?*u64,
) abi.Status {
    const value = client orelse return .invalid_argument;
    const id = pane_id orelse return .invalid_argument;
    const requested = size orelse return .invalid_argument;
    const out = out_stream_id orelse return .invalid_argument;
    if (requested.size < @sizeOf(abi.ViewSize)) return .invalid_argument;

    const pane = std.mem.readInt(u128, id[0..16], .big);
    if (pane == 0) return .invalid_argument;
    out.* = value.attach(pane, requested.*) catch |err| return statusFor(err);
    return .ok;
}

export fn davinci_client_detach(client: ?*Client, stream_id: u64) abi.Status {
    const value = client orelse return .invalid_argument;
    value.detach(stream_id) catch |err| return statusFor(err);
    return .ok;
}

export fn davinci_client_set_view_size(
    client: ?*Client,
    stream_id: u64,
    size: ?*const abi.ViewSize,
) abi.Status {
    const value = client orelse return .invalid_argument;
    const requested = size orelse return .invalid_argument;
    value.setViewSize(stream_id, requested.*) catch |err| return statusFor(err);
    return .ok;
}

export fn davinci_client_send_key(
    client: ?*Client,
    stream_id: u64,
    key: ?*const abi.Key,
) abi.Status {
    const value = client orelse return .invalid_argument;
    const event = key orelse return .invalid_argument;
    if (event.size < @sizeOf(abi.Key)) return .invalid_argument;
    if (event.text == null and event.text_len != 0) return .invalid_argument;
    value.sendKey(stream_id, event.*) catch |err| return statusFor(err);
    return .ok;
}

export fn davinci_client_send_mouse(
    client: ?*Client,
    stream_id: u64,
    mouse: ?*const abi.Mouse,
) abi.Status {
    const value = client orelse return .invalid_argument;
    _ = value;
    _ = stream_id;
    const event = mouse orelse return .invalid_argument;
    if (event.size < @sizeOf(abi.Mouse)) return .invalid_argument;
    if (!std.math.isFinite(event.x) or !std.math.isFinite(event.y)) return .invalid_argument;
    return .unavailable;
}

export fn davinci_client_send_paste(
    client: ?*Client,
    stream_id: u64,
    paste_id: u32,
    last: u8,
    bytes: ?[*]const u8,
    len: usize,
) abi.Status {
    const value = client orelse return .invalid_argument;
    if (bytes == null and len != 0) return .invalid_argument;
    const payload: []const u8 = if (len == 0) &.{} else bytes.?[0..len];
    value.sendPaste(stream_id, paste_id, last != 0, payload) catch |err| return statusFor(err);
    return .ok;
}

export fn davinci_client_send_text(
    client: ?*Client,
    stream_id: u64,
    bytes: ?[*]const u8,
    len: usize,
) abi.Status {
    const value = client orelse return .invalid_argument;
    if (bytes == null and len != 0) return .invalid_argument;
    value.sendText(stream_id, if (len == 0) &.{} else bytes.?[0..len]) catch |err| return statusFor(err);
    return .ok;
}

export fn davinci_client_send_focus(
    client: ?*Client,
    stream_id: u64,
    focused: u8,
) abi.Status {
    const value = client orelse return .invalid_argument;
    if (stream_id == 0) return .invalid_argument;
    value.sendFocus(stream_id, focused != 0) catch |err| return statusFor(err);
    return .ok;
}

export fn davinci_client_acquire_frame(
    client: ?*Client,
    stream_id: u64,
    out_frame: ?*?*const abi.Frame,
) abi.Status {
    const value = client orelse return .invalid_argument;
    const out = out_frame orelse return .invalid_argument;
    const frame = value.acquireFrame(stream_id, value.allocator) catch |err| return statusFor(err);
    out.* = &frame.abi;
    return .ok;
}

export fn davinci_client_release_frame(client: ?*Client, frame: ?*abi.Frame) void {
    const value = frame orelse return;
    const wrapper: *core.Frame = @fieldParentPtr("abi", value);
    const allocator = if (client) |entry| entry.allocator else std.heap.c_allocator;
    wrapper.deinit();
    allocator.destroy(wrapper);
}

export fn davinci_client_set_selection(
    client: ?*Client,
    stream_id: u64,
    selection: ?*const abi.Selection,
) abi.Status {
    const value = client orelse return .invalid_argument;
    const requested = selection orelse return .invalid_argument;
    value.setSelection(stream_id, requested.*) catch |err| return statusFor(err);
    return .ok;
}

export fn davinci_client_selection_text(
    client: ?*Client,
    stream_id: u64,
    buffer: ?[*]u8,
    capacity: usize,
    out_len: ?*usize,
) abi.Status {
    const value = client orelse return .invalid_argument;
    const length = out_len orelse return .invalid_argument;
    const bytes = value.selectionText(stream_id, value.allocator) catch |err| return statusFor(err);
    defer value.allocator.free(bytes);
    length.* = bytes.len;
    if (buffer == null) return .ok;
    if (capacity < bytes.len) return .limit_exceeded;
    @memcpy(buffer.?[0..bytes.len], bytes);
    return .ok;
}

export fn davinci_client_hyperlink_uri(
    client: ?*Client,
    stream_id: u64,
    column: u16,
    row: u32,
    buffer: ?[*]u8,
    capacity: usize,
    out_len: ?*usize,
) abi.Status {
    const value = client orelse return .invalid_argument;
    const length = out_len orelse return .invalid_argument;
    const bytes = value.hyperlinkUri(stream_id, value.allocator, column, row) catch |err| return statusFor(err);
    defer if (bytes) |owned| value.allocator.free(owned);
    const needed = if (bytes) |owned| owned.len else 0;
    length.* = needed;
    if (buffer == null) return .ok;
    if (capacity < needed) return .limit_exceeded;
    if (needed != 0) @memcpy(buffer.?[0..needed], bytes.?);
    return .ok;
}

export fn davinci_client_title(
    client: ?*Client,
    stream_id: u64,
    buffer: ?[*]u8,
    capacity: usize,
    out_len: ?*usize,
) abi.Status {
    const value = client orelse return .invalid_argument;
    const length = out_len orelse return .invalid_argument;
    var scratch: [protocol.limits.title_max]u8 = undefined;
    const bytes = value.title(stream_id, &scratch) catch |err| return statusFor(err);
    length.* = bytes.len;
    if (buffer == null) return .ok;
    if (capacity < bytes.len) return .limit_exceeded;
    if (bytes.len != 0) @memcpy(buffer.?[0..bytes.len], bytes);
    return .ok;
}

export fn davinci_client_search(
    client: ?*Client,
    stream_id: u64,
    needle: ?[*]const u8,
    needle_len: usize,
    flags: u32,
    out_result: ?*abi.SearchResult,
) abi.Status {
    const value = client orelse return .invalid_argument;
    const text = needle orelse return .invalid_argument;
    const out = out_result orelse return .invalid_argument;
    if (needle_len == 0) return .invalid_argument;
    out.* = value.search(stream_id, value.allocator, text[0..needle_len], flags) catch |err| return statusFor(err);
    return .ok;
}

export fn davinci_client_scroll(
    client: ?*Client,
    stream_id: u64,
    kind: u32,
    value: i32,
) abi.Status {
    const client_value = client orelse return .invalid_argument;
    client_value.scroll(stream_id, kind, value) catch |err| return statusFor(err);
    return .ok;
}

fn statusFor(err: anyerror) abi.Status {
    return switch (err) {
        error.InvalidArgument, error.InvalidViewSize, error.InvalidPaneId => .invalid_argument,
        error.OutOfMemory => .out_of_memory,
        error.NotFound, error.NotAttached => .not_found,
        error.NotConnected, error.AlreadyConnected => .not_connected,
        error.Unavailable, error.Unsupported => .unavailable,
        error.LimitExceeded, error.OutOfSpace => .limit_exceeded,
        error.TerminalFailed, error.ProcessingFailed => .protocol_error,
        else => .io_error,
    };
}

test {
    std.testing.refAllDecls(@This());
    _ = transport;
    _ = backoff;
    _ = session;
    _ = attach;
    _ = connection;
    _ = app;
    _ = ssh;
    _ = machine;
    _ = @import("client.zig");
    _ = @import("remote-test.zig");
}

test "version is exported as a C string" {
    try std.testing.expectEqualStrings(version, std.mem.span(davinci_client_version()));
}

test "abi version matches the header" {
    try std.testing.expectEqual(@as(u32, 1), davinci_client_abi_version());
}

test "the remote entry point validates its arguments" {
    try std.testing.expectEqual(
        abi.Status.invalid_argument,
        davinci_client_connect_remote(null, "guest@example.test", 0),
    );

    const client = try Client.init(std.testing.allocator, null);
    defer client.deinit();
    try std.testing.expectEqual(
        abi.Status.invalid_argument,
        davinci_client_connect_remote(client, null, 0),
    );
    try std.testing.expectEqual(
        abi.Status.invalid_argument,
        davinci_client_connect_remote(client, "", 0),
    );
}

test "client sees terminal and protocol" {
    try std.testing.expectEqualStrings("terminal", terminal.module_name);
    try std.testing.expectEqualStrings("protocol", protocol.module_name);
}

test "the client engine build matches the daemon's pinned identifier" {
    try std.testing.expect(protocol.handshake.validEngineId(connection.engine_build_id));
    try std.testing.expectEqualStrings("libghostty-vt-1.0.2", connection.engine_build_id);
}

test "the focus entry point validates arguments and encodes non-zero as gained" {
    const testing = std.testing;
    const ts = @import("test-support.zig");

    try testing.expectEqual(abi.Status.invalid_argument, davinci_client_send_focus(null, 1, 1));

    const memory = try ts.Memory.init(testing.allocator);
    defer memory.deinit();

    const client = try Client.init(testing.allocator, null);
    defer client.deinit();

    try testing.expectEqual(abi.Status.invalid_argument, davinci_client_send_focus(client, 0, 1));
    try testing.expectEqual(abi.Status.not_found, davinci_client_send_focus(client, 1, 1));
    try testing.expectEqual(abi.Status.not_found, davinci_client_send_focus(client, 1, 0));

    const view: attach.ViewSize = .{ .cols = 16, .rows = 2, .cell_w = 8, .cell_h = 16 };
    var script: std.ArrayList(u8) = .empty;
    defer script.deinit(testing.allocator);
    try ts.appendWelcome(&script, testing.allocator);
    try ts.appendAttachResponse(&script, testing.allocator, 0, 3, 7);
    const snapshot = try ts.makeSnapshot(testing.allocator, view, "hi");
    defer testing.allocator.free(snapshot);
    try ts.appendSnapshot(&script, testing.allocator, view, 3, 0, 7, snapshot);
    try memory.push(script.items);
    memory.setEof(false);

    client.connection = try client.app.add(.{ .machine = 11, .transport = memory.transport() });
    const handle = try client.attach(1, .{
        .size = @sizeOf(abi.ViewSize),
        .cols = view.cols,
        .rows = view.rows,
        .cell_width = view.cell_w,
        .cell_height = view.cell_h,
    });
    for (0..200) |_| {
        try client.app.step(0);
        if (client.connection.?.mirror() != null) break;
    }
    try testing.expect(client.connection.?.mirror() != null);
    memory.clearWritten();

    // Non-zero byte values other than 1 still encode canonical wire payload [1,0,0,0].
    try testing.expectEqual(abi.Status.ok, davinci_client_send_focus(client, handle, 2));
    try testing.expectEqual(abi.Status.ok, davinci_client_send_focus(client, handle, 0));
    try client.app.step(0);

    const written = memory.written();
    const frame_len = protocol.header_len + 4;
    try testing.expectEqual(frame_len * 2, written.len);

    const first = try protocol.decodeHeader(written[0..protocol.header_len], protocol.limits.frame_payload_max);
    try testing.expectEqual(protocol.MessageType.focus, first.message_type);
    try testing.expectEqual(@as(u8, 36), @backingInt(first.message_type));
    try testing.expectEqual(@as(u32, 4), first.payload_len);
    try testing.expectEqualSlices(u8, &.{ 1, 0, 0, 0 }, written[protocol.header_len..frame_len]);

    const second = try protocol.decodeHeader(written[frame_len..][0..protocol.header_len], protocol.limits.frame_payload_max);
    try testing.expectEqual(protocol.MessageType.focus, second.message_type);
    try testing.expectEqual(@as(u32, 4), second.payload_len);
    try testing.expectEqualSlices(u8, &.{ 0, 0, 0, 0 }, written[frame_len + protocol.header_len ..]);
}
