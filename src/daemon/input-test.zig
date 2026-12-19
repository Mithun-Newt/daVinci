const std = @import("std");
const c = std.c;
const key_press: u8 = 1;
const key_a: u32 = 20;
const key_b: u32 = 21;
const key_arrow_up: u32 = 78;
extern "c" fn cfmakeraw(settings: *c.termios) void;
const pty = @import("pty");
const terminal = @import("terminal");
const protocol = @import("protocol");
const event_loop = @import("event-loop.zig");
const input = @import("input.zig");

const testing = std.testing;
const size: pty.Size = .{ .cols = 80, .rows = 24, .x_pixels = 800, .y_pixels = 240 };
const terminal_size: terminal.Size = .{
    .grid = .{ .columns = 80, .rows = 24 },
    .cell_width_px = 10,
    .cell_height_px = 10,
};
const terminal_limits: terminal.Limits = .{
    .continuation_bytes = 1024 * 1024,
    .scrollback_bytes = 10 * 1024 * 1024,
    .image_bytes = 64 * 1024 * 1024,
};

fn discardReply(_: *anyopaque, _: []const u8) void {}
fn discardEffect(_: *anyopaque, _: terminal.Effect) void {}

const Handler = struct {
    pub fn onControl(_: *@This(), _: *event_loop.EventLoop, _: event_loop.ControlHandle, _: event_loop.ControlReady) !void {}
    pub fn onOutput(_: *@This(), _: *event_loop.EventLoop, _: event_loop.PaneHandle, _: []const u8) !void {}
    pub fn onStop(_: *@This(), _: *event_loop.EventLoop, _: event_loop.PaneHandle, _: event_loop.Stop, _: bool) !void {}
};

const Fixture = struct {
    loop: event_loop.EventLoop,
    handle: event_loop.PaneHandle,
    slave: c.fd_t,
    authority: *terminal.Authority,

    fn init(allocator: std.mem.Allocator) !Fixture {
        var loop = try event_loop.EventLoop.init(allocator);
        errdefer loop.deinit();
        var opened = try pty.Pty.openWithSlave(size, null);
        const handle = loop.addPane(opened.pty) catch |err| {
            opened.pty.close();
            _ = c.close(opened.slave);
            return err;
        };
        errdefer loop.removePane(handle) catch {};
        _ = c.fcntl(opened.slave, c.F.SETFL, @as(c_int, @bitCast(c.O{ .NONBLOCK = true })));
        var settings: c.termios = undefined;
        try testing.expectEqual(@as(c_int, 0), c.tcgetattr(opened.slave, &settings));
        cfmakeraw(&settings);
        try testing.expectEqual(@as(c_int, 0), c.tcsetattr(opened.slave, .NOW, &settings));

        const Context = struct {
            var unused: u8 = 0;
        };
        const authority = try terminal.Authority.init(allocator, terminal_size, terminal_limits, .{
            .context = &Context.unused,
            .reply = discardReply,
            .effect = discardEffect,
        });
        return .{ .loop = loop, .handle = handle, .slave = opened.slave, .authority = authority };
    }

    fn deinit(self: *Fixture) void {
        self.authority.deinit();
        _ = c.close(self.slave);
        self.loop.deinit();
    }

    fn target(self: *Fixture) input.Target {
        return .{ .context = self, .authority = self.authority, .enqueue = enqueue };
    }

    fn enqueue(context: *anyopaque, kind: input.EnqueueKind, bytes: []const u8) anyerror!void {
        const self: *Fixture = @ptrCast(@alignCast(context));
        const mapped: pty.Pty.InputKind = switch (kind) {
            .user => .user,
            .paste => |id| .{ .paste = id },
        };
        try self.loop.enqueueInput(self.handle, mapped, bytes);
    }

    fn flush(self: *Fixture) !void {
        var handler: Handler = .{};
        const timeout: c.timespec = .{ .sec = 0, .nsec = 20 * std.time.ns_per_ms };
        // One turn services the write event; a second catches bytes queued
        // while the first turn was already dispatching.
        try self.loop.runOnce(&timeout, &handler);
        try self.loop.runOnce(&timeout, &handler);
    }

    fn read(self: *Fixture, out: []u8) ![]const u8 {
        var total: usize = 0;
        while (total < out.len) {
            const count = c.read(self.slave, out[total..].ptr, out.len - total);
            if (count > 0) {
                total += @intCast(count);
                continue;
            }
            if (count < 0 and c.errno(count) == .AGAIN) return out[0..total];
            if (count == 0) return out[0..total];
            return error.ReadFailed;
        }
        return out[0..total];
    }
};

const Streams = struct {
    target: input.Target,

    fn find(context: *anyopaque, wanted: u64) ?input.Target {
        if (wanted != 9) return null;
        const self: *Streams = @ptrCast(@alignCast(context));
        return self.target;
    }

    fn lookup(self: *Streams) input.Lookup {
        return .{ .context = self, .find = find };
    }
};

fn keyFrame(sequence: u64, value: protocol.binary.Key) !FrameHolder {
    var result: FrameHolder = .{};
    const bytes = try protocol.binary.encode(&result.storage, .{ .key = value });
    result.len = bytes.len;
    result.header = .{ .message_type = .key, .payload_len = @intCast(bytes.len), .stream_id = 9, .sequence = sequence };
    return result;
}

fn pasteFrame(sequence: u64, value: protocol.binary.Paste) !FrameHolder {
    var result: FrameHolder = .{};
    const bytes = try protocol.binary.encode(&result.storage, .{ .paste = value });
    result.len = bytes.len;
    result.header = .{ .message_type = .paste, .payload_len = @intCast(bytes.len), .stream_id = 9, .sequence = sequence };
    return result;
}

fn focusFrame(sequence: u64, focused: bool) !FrameHolder {
    var result: FrameHolder = .{};
    const bytes = try protocol.binary.encode(&result.storage, .{ .focus = focused });
    result.len = bytes.len;
    result.header = .{ .message_type = .focus, .payload_len = @intCast(bytes.len), .stream_id = 9, .sequence = sequence };
    return result;
}

const FrameHolder = struct {
    storage: [4096]u8 = undefined,
    len: usize = 0,
    header: protocol.Header = .{ .message_type = .key, .payload_len = 0 },

    fn frame(self: *const FrameHolder) protocol.Frame {
        return .{ .header = self.header, .payload = self.storage[0..self.len] };
    }
};

fn pressA(text: []const u8) protocol.binary.Key {
    return .{
        .action = key_press,
        .flags = 0,
        .mods = 0,
        .consumed_mods = 0,
        .key = key_a,
        .unshifted = 'a',
        .text = text,
    };
}

test "key, mouse and focus are encoded with the authoritative mode in arrival order" {
    var fixture = try Fixture.init(testing.allocator);
    defer fixture.deinit();
    var router = input.Input.init(testing.allocator, .{});
    defer router.deinit();

    const target = fixture.target();
    try fixture.authority.write("\x1b[?1h");
    _ = try router.key(1, 9, 1, target, .{
        .action = key_press,
        .key = key_arrow_up,
        .mods = 0,
        .consumed_mods = 0,
    });
    // The mode changes after the first key was encoded; the queued bytes
    // must stay in application mode and the next key uses normal mode.
    try fixture.authority.write("\x1b[?1l");
    _ = try router.key(1, 9, 2, target, .{
        .action = key_press,
        .key = key_arrow_up,
        .mods = 0,
        .consumed_mods = 0,
    });

    try fixture.flush();
    var buffer: [64]u8 = undefined;
    try testing.expectEqualStrings("\x1bOA\x1b[A", try fixture.read(&buffer));
}

test "duplicate and older client input numbers are never replayed" {
    var fixture = try Fixture.init(testing.allocator);
    defer fixture.deinit();
    var router = input.Input.init(testing.allocator, .{});
    defer router.deinit();
    var streams = Streams{ .target = fixture.target() };

    const first = try keyFrame(1, pressA("a"));
    const ack1 = (try router.onFrame(7, first.frame(), streams.lookup())).?;
    try testing.expectEqual(@as(u64, 1), ack1.last_accepted);

    const replay = try keyFrame(1, .{ .action = key_press, .flags = 0, .mods = 0, .consumed_mods = 0, .key = key_b, .unshifted = 'b', .text = "b" });
    const ack2 = (try router.onFrame(7, replay.frame(), streams.lookup())).?;
    try testing.expectEqual(@as(u64, 1), ack2.last_accepted);

    const older = try keyFrame(0, pressA("a"));
    const ack3 = (try router.onFrame(7, older.frame(), streams.lookup())).?;
    try testing.expectEqual(@as(u64, 1), ack3.last_accepted);

    const second = try keyFrame(2, .{ .action = key_press, .flags = 0, .mods = 0, .consumed_mods = 0, .key = key_b, .unshifted = 'b', .text = "b" });
    const ack4 = (try router.onFrame(7, second.frame(), streams.lookup())).?;
    try testing.expectEqual(@as(u64, 2), ack4.last_accepted);

    try fixture.flush();
    var buffer: [64]u8 = undefined;
    try testing.expectEqualStrings("ab", try fixture.read(&buffer));
}

test "an accepted input number encodes as the INPUT_ACK payload" {
    const ack: input.Ack = .{ .stream_id = 9, .last_accepted = 0x1122334455667788 };
    var buffer: [8]u8 = undefined;
    const payload = try ack.encodePayload(&buffer);
    try testing.expectEqualSlices(u8, "\x88\x77\x66\x55\x44\x33\x22\x11", payload);
    const decoded = try protocol.binary.decode(.input_ack, payload);
    try testing.expectEqual(@as(u64, 0x1122334455667788), decoded.input_ack);
}

test "paste chunks are reassembled and enqueued as one contiguous operation" {
    var fixture = try Fixture.init(testing.allocator);
    defer fixture.deinit();
    var router = input.Input.init(testing.allocator, .{});
    defer router.deinit();
    var streams = Streams{ .target = fixture.target() };

    const first = try pasteFrame(1, .{ .paste_id = 4, .last = false, .bytes = "ab" });
    try testing.expect((try router.onFrame(7, first.frame(), streams.lookup())) == null);

    const last = try pasteFrame(2, .{ .paste_id = 4, .last = true, .bytes = "cd" });
    const ack = (try router.onFrame(7, last.frame(), streams.lookup())).?;
    try testing.expectEqual(@as(u64, 2), ack.last_accepted);

    try fixture.flush();
    var buffer: [64]u8 = undefined;
    try testing.expectEqualStrings("abcd", try fixture.read(&buffer));
}

test "paste uses the mode in effect when the last chunk arrives" {
    var fixture = try Fixture.init(testing.allocator);
    defer fixture.deinit();
    var router = input.Input.init(testing.allocator, .{});
    defer router.deinit();
    var streams = Streams{ .target = fixture.target() };

    const first = try pasteFrame(1, .{ .paste_id = 4, .last = false, .bytes = "ab" });
    try testing.expect((try router.onFrame(7, first.frame(), streams.lookup())) == null);

    // The mode changes while chunks are still buffered. The encoded bytes use
    // the mode authoritative when the final chunk is processed.
    try fixture.authority.write("\x1b[?2004h");
    const last = try pasteFrame(2, .{ .paste_id = 4, .last = true, .bytes = "cd" });
    _ = try router.onFrame(7, last.frame(), streams.lookup());

    try fixture.flush();
    var buffer: [64]u8 = undefined;
    try testing.expectEqualStrings("\x1b[200~abcd\x1b[201~", try fixture.read(&buffer));
}

test "an over-limit paste is refused without queueing any chunk" {
    var fixture = try Fixture.init(testing.allocator);
    defer fixture.deinit();
    var router = input.Input.init(testing.allocator, .{ .max_paste_bytes = 4 });
    defer router.deinit();
    var streams = Streams{ .target = fixture.target() };

    const first = try pasteFrame(1, .{ .paste_id = 4, .last = false, .bytes = "abc" });
    try testing.expect((try router.onFrame(7, first.frame(), streams.lookup())) == null);

    const last = try pasteFrame(2, .{ .paste_id = 4, .last = true, .bytes = "de" });
    try testing.expectError(error.PasteLimit, router.onFrame(7, last.frame(), streams.lookup()));

    try fixture.flush();
    var buffer: [16]u8 = undefined;
    try testing.expectEqualStrings("", try fixture.read(&buffer));
}

test "non-paste input between paste chunks fails instead of breaking order" {
    var fixture = try Fixture.init(testing.allocator);
    defer fixture.deinit();
    var router = input.Input.init(testing.allocator, .{});
    defer router.deinit();
    var streams = Streams{ .target = fixture.target() };

    const paste = try pasteFrame(1, .{ .paste_id = 4, .last = false, .bytes = "ab" });
    try testing.expect((try router.onFrame(7, paste.frame(), streams.lookup())) == null);

    const key = try keyFrame(2, pressA("a"));
    try testing.expectError(error.PasteInterrupted, router.onFrame(7, key.frame(), streams.lookup()));

    try fixture.flush();
    var buffer: [16]u8 = undefined;
    try testing.expectEqualStrings("", try fixture.read(&buffer));
}

test "a refused enqueue does not consume the client input number" {
    var fixture = try Fixture.init(testing.allocator);
    defer fixture.deinit();
    var router = input.Input.init(testing.allocator, .{});
    defer router.deinit();

    var enqueue_context: u8 = 0;
    const failing = input.Target{
        .context = &enqueue_context,
        .authority = fixture.authority,
        .enqueue = failEnqueue,
    };
    var failing_streams = Streams{ .target = failing };
    const event = try keyFrame(5, pressA("a"));
    try testing.expectError(error.QueueFull, router.onFrame(7, event.frame(), failing_streams.lookup()));

    var streams = Streams{ .target = fixture.target() };
    const ack = (try router.onFrame(7, event.frame(), streams.lookup())).?;
    try testing.expectEqual(@as(u64, 5), ack.last_accepted);
}

fn failEnqueue(_: *anyopaque, _: input.EnqueueKind, _: []const u8) anyerror!void {
    return error.QueueFull;
}

test "an allocation failure queues nothing and does not consume the input number" {
    var fixture = try Fixture.init(testing.allocator);
    defer fixture.deinit();
    var failing = std.testing.FailingAllocator.init(testing.allocator, .{ .fail_index = 0 });
    var router = input.Input.init(failing.allocator(), .{});
    defer router.deinit();
    var streams = Streams{ .target = fixture.target() };

    const event = try keyFrame(5, pressA("a"));
    try testing.expectError(error.OutOfMemory, router.onFrame(7, event.frame(), streams.lookup()));

    // A failed allocation does not advance the failing allocator's index, so
    // let the retry succeed.
    failing.fail_index = std.math.maxInt(usize);

    // The budget for this key was not consumed, so the same number is still
    // accepted once allocation succeeds.
    const ack = (try router.onFrame(7, event.frame(), streams.lookup())).?;
    try testing.expectEqual(@as(u64, 5), ack.last_accepted);

    try fixture.flush();
    var buffer: [16]u8 = undefined;
    try testing.expectEqualStrings("a", try fixture.read(&buffer));
}

test "stream zero and an unknown stream are rejected before any encoding" {
    var fixture = try Fixture.init(testing.allocator);
    defer fixture.deinit();
    var router = input.Input.init(testing.allocator, .{});
    defer router.deinit();
    var streams = Streams{ .target = fixture.target() };

    var frame = try keyFrame(1, pressA("a"));
    frame.header.stream_id = 0;
    try testing.expectError(error.InvalidInput, router.onFrame(7, frame.frame(), streams.lookup()));

    frame.header.stream_id = 8;
    try testing.expectError(error.UnknownPane, router.onFrame(7, frame.frame(), streams.lookup()));
}

test "forget drops an unfinished paste before a reused handle" {
    var fixture = try Fixture.init(testing.allocator);
    defer fixture.deinit();
    var router = input.Input.init(testing.allocator, .{});
    defer router.deinit();
    var streams = Streams{ .target = fixture.target() };

    const first = try pasteFrame(1, .{ .paste_id = 4, .last = false, .bytes = "ab" });
    try testing.expect((try router.onFrame(7, first.frame(), streams.lookup())) == null);
    router.forget(7);

    const last = try pasteFrame(1, .{ .paste_id = 4, .last = true, .bytes = "cd" });
    const ack = (try router.onFrame(7, last.frame(), streams.lookup())).?;
    try testing.expectEqual(@as(u64, 1), ack.last_accepted);
}

test "focus frames encode ESC [ I and ESC [ O in arrival order only in mode 1004" {
    var fixture = try Fixture.init(testing.allocator);
    defer fixture.deinit();
    var router = input.Input.init(testing.allocator, .{});
    defer router.deinit();
    var streams = Streams{ .target = fixture.target() };

    // Mode 1004 disabled: zero PTY bytes, sequence still advances.
    const off_in = try focusFrame(1, true);
    try testing.expectEqual(@as(u64, 1), (try router.onFrame(7, off_in.frame(), streams.lookup())).?.last_accepted);
    const off_out = try focusFrame(2, false);
    try testing.expectEqual(@as(u64, 2), (try router.onFrame(7, off_out.frame(), streams.lookup())).?.last_accepted);
    try fixture.flush();
    var buffer: [64]u8 = undefined;
    try testing.expectEqualStrings("", try fixture.read(&buffer));

    // Mode 1004 enabled: focus reports keep exact arrival order with text/key.
    try fixture.authority.write("\x1b[?1004h");
    const text_frame = FrameHolder{
        .storage = blk: {
            var storage: [4096]u8 = undefined;
            storage[0] = 'a';
            break :blk storage;
        },
        .len = 1,
        .header = .{ .message_type = .input, .payload_len = 1, .stream_id = 9, .sequence = 3 },
    };
    const gain = try focusFrame(4, true);
    const key = try keyFrame(5, .{
        .action = key_press,
        .flags = 0,
        .mods = 0,
        .consumed_mods = 0,
        .key = key_b,
        .unshifted = 'b',
        .text = "b",
    });
    const lose = try focusFrame(6, false);

    try testing.expectEqual(@as(u64, 3), (try router.onFrame(7, text_frame.frame(), streams.lookup())).?.last_accepted);
    try testing.expectEqual(@as(u64, 4), (try router.onFrame(7, gain.frame(), streams.lookup())).?.last_accepted);
    try testing.expectEqual(@as(u64, 5), (try router.onFrame(7, key.frame(), streams.lookup())).?.last_accepted);
    try testing.expectEqual(@as(u64, 6), (try router.onFrame(7, lose.frame(), streams.lookup())).?.last_accepted);

    try fixture.flush();
    try testing.expectEqualStrings("a\x1b[Ib\x1b[O", try fixture.read(&buffer));

    // Mode 1004 disabled again: zero PTY bytes, sequence still advances.
    try fixture.authority.write("\x1b[?1004l");
    const off_again = try focusFrame(7, true);
    try testing.expectEqual(@as(u64, 7), (try router.onFrame(7, off_again.frame(), streams.lookup())).?.last_accepted);
    try fixture.flush();
    try testing.expectEqualStrings("", try fixture.read(&buffer));
}

test "focus frame between paste chunks is rejected" {
    var fixture = try Fixture.init(testing.allocator);
    defer fixture.deinit();
    var router = input.Input.init(testing.allocator, .{});
    defer router.deinit();
    var streams = Streams{ .target = fixture.target() };

    const paste = try pasteFrame(1, .{ .paste_id = 4, .last = false, .bytes = "ab" });
    try testing.expect((try router.onFrame(7, paste.frame(), streams.lookup())) == null);

    const focus = try focusFrame(2, false);
    try testing.expectError(error.PasteInterrupted, router.onFrame(7, focus.frame(), streams.lookup()));

    try fixture.flush();
    var buffer: [16]u8 = undefined;
    try testing.expectEqualStrings("", try fixture.read(&buffer));
}
