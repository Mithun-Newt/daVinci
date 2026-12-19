const std = @import("std");
const core = @import("client.zig");
const abi = @import("abi.zig");
const attach = @import("attach.zig");
const test_support = @import("test-support.zig");

const testing = std.testing;
const view: attach.ViewSize = .{ .cols = 16, .rows = 2, .cell_w = 8, .cell_h = 16 };
const stream_id: u64 = 3;
const epoch: u32 = 7;

fn buildScript(allocator: std.mem.Allocator) ![]u8 {
    var list: std.ArrayList(u8) = .empty;
    errdefer list.deinit(allocator);
    try test_support.appendWelcome(&list, allocator);
    try test_support.appendAttachResponse(&list, allocator, 0, stream_id, epoch);
    const snapshot = try test_support.makeSnapshot(allocator, view, "hello");
    defer allocator.free(snapshot);
    try test_support.appendSnapshot(&list, allocator, view, stream_id, 0, epoch, snapshot);
    try test_support.appendOutput(&list, allocator, stream_id, 1, " world");
    return list.toOwnedSlice(allocator);
}

fn buildHyperlinkScript(allocator: std.mem.Allocator) ![]u8 {
    var list: std.ArrayList(u8) = .empty;
    errdefer list.deinit(allocator);
    try test_support.appendWelcome(&list, allocator);
    try test_support.appendAttachResponse(&list, allocator, 0, stream_id, epoch);
    const snapshot = try test_support.makeSnapshot(allocator, view, "hello");
    defer allocator.free(snapshot);
    try test_support.appendSnapshot(&list, allocator, view, stream_id, 0, epoch, snapshot);
    try test_support.appendOutput(
        &list,
        allocator,
        stream_id,
        1,
        "\r\x1b[2K\x1b]8;;https://true.example/path\x1b\\spoof\x1b]8;;\x1b\\",
    );
    return list.toOwnedSlice(allocator);
}

fn buildRestoredHyperlinkScript(allocator: std.mem.Allocator) ![]u8 {
    var list: std.ArrayList(u8) = .empty;
    errdefer list.deinit(allocator);
    try test_support.appendWelcome(&list, allocator);
    try test_support.appendAttachResponse(&list, allocator, 0, stream_id, epoch);
    const snapshot = try test_support.makeSnapshot(
        allocator,
        view,
        "\x1b]8;;https://restored.example/\x1b\\spoof\x1b]8;;\x1b\\",
    );
    defer allocator.free(snapshot);
    try test_support.appendSnapshot(&list, allocator, view, stream_id, 0, epoch, snapshot);
    return list.toOwnedSlice(allocator);
}

fn pane(id: u8) [16]u8 {
    var value: [16]u8 = @splat(0);
    value[15] = id;
    return value;
}

fn requested() abi.ViewSize {
    return .{
        .size = @sizeOf(abi.ViewSize),
        .cols = view.cols,
        .rows = view.rows,
        .cell_width = view.cell_w,
        .cell_height = view.cell_h,
    };
}

fn resizedRequest() abi.ViewSize {
    return .{
        .size = @sizeOf(abi.ViewSize),
        .cols = 20,
        .rows = 4,
        .cell_width = view.cell_w,
        .cell_height = view.cell_h,
    };
}

fn releaseFrame(frame: *core.Frame, allocator: std.mem.Allocator) void {
    frame.deinit();
    allocator.destroy(frame);
}

fn waitForMirror(client: *core.Client) !void {
    for (0..200) |_| {
        try client.app.step(0);
        if (client.connection.?.mirror() != null) return;
    }
    return error.MirrorTimeout;
}

test "the C ABI attaches through P6.1 and copies a frame" {
    const allocator = testing.allocator;
    const memory = try test_support.Memory.init(allocator);
    defer memory.deinit();
    const script = try buildScript(allocator);
    defer allocator.free(script);
    try memory.push(script);
    memory.setEof(false);

    const client = try core.Client.init(allocator, null);
    defer client.deinit();
    client.connection = try client.app.add(.{
        .machine = 1,
        .transport = memory.transport(),
    });

    const handle = try client.attach(std.mem.readInt(u128, &pane(1), .big), requested());
    try testing.expect(handle != 0);
    try waitForMirror(client);

    const frame = try client.acquireFrame(handle, allocator);
    defer releaseFrame(frame, allocator);
    try testing.expectEqual(@as(usize, @sizeOf(abi.Frame)), frame.abi.size);
    try testing.expectEqual(@as(u32, 'h'), frame.abi.cells[0].text);
    try testing.expectEqual(@as(u32, 'w'), frame.abi.cells[6].text);
    try testing.expectEqual(@as(u32, view.cols), frame.abi.cols);
    try testing.expect(frame.abi.sequence > 0);

    try client.sendText(handle, "x");
    try client.setViewSize(handle, requested());
    try client.detach(handle);
    try testing.expectError(error.NotFound, client.acquireFrame(handle, allocator));
}

test "a changed view size reattaches so the daemon sees it" {
    const allocator = testing.allocator;
    const memory = try test_support.Memory.init(allocator);
    defer memory.deinit();
    const script = try buildScript(allocator);
    defer allocator.free(script);
    try memory.push(script);
    memory.setEof(false);

    const client = try core.Client.init(allocator, null);
    defer client.deinit();
    client.connection = try client.app.add(.{
        .machine = 1,
        .transport = memory.transport(),
    });

    const handle = try client.attach(std.mem.readInt(u128, &pane(1), .big), requested());
    try waitForMirror(client);
    memory.clearWritten();

    // The live attach is replaced by a fresh pane.attach carrying the new
    // size. The test peer never answers it, so only the request is checked.
    try client.setViewSize(handle, resizedRequest());
    try client.app.step(0);
    const written = memory.written();
    try testing.expect(std.mem.indexOf(u8, written, "\"pane.attach\"") != null);
    try testing.expect(std.mem.indexOf(u8, written, "\"cols\":20") != null);
    try testing.expect(std.mem.indexOf(u8, written, "\"rows\":4") != null);
}

test "hyperlink queries return the OSC 8 target, not the visible text" {
    const allocator = testing.allocator;
    const memory = try test_support.Memory.init(allocator);
    defer memory.deinit();
    const script = try buildHyperlinkScript(allocator);
    defer allocator.free(script);
    try memory.push(script);
    memory.setEof(false);

    const client = try core.Client.init(allocator, null);
    defer client.deinit();
    client.connection = try client.app.add(.{
        .machine = 3,
        .transport = memory.transport(),
    });
    const handle = try client.attach(std.mem.readInt(u128, &pane(1), .big), requested());
    try waitForMirror(client);

    var found: ?[]u8 = null;
    for (0..200) |_| {
        try client.app.step(0);
        const candidate = try client.hyperlinkUri(handle, allocator, 0, 0);
        if (candidate) |bytes| {
            found = bytes;
            break;
        }
    }
    defer if (found) |bytes| allocator.free(bytes);
    try testing.expect(found != null);
    try testing.expectEqualStrings("https://true.example/path", found.?);

    const missing = try client.hyperlinkUri(handle, allocator, view.cols - 1, 0);
    defer if (missing) |bytes| allocator.free(bytes);
    try testing.expect(missing == null);
}

test "every program title change is readable from the mirror in output order" {
    const allocator = testing.allocator;
    const memory = try test_support.Memory.init(allocator);
    defer memory.deinit();
    var opening: std.ArrayList(u8) = .empty;
    defer opening.deinit(allocator);
    try test_support.appendWelcome(&opening, allocator);
    try test_support.appendAttachResponse(&opening, allocator, 0, stream_id, epoch);
    const snapshot = try test_support.makeSnapshot(allocator, view, "hello");
    defer allocator.free(snapshot);
    try test_support.appendSnapshot(&opening, allocator, view, stream_id, 0, epoch, snapshot);
    try memory.push(opening.items);
    memory.setEof(false);

    const client = try core.Client.init(allocator, null);
    defer client.deinit();
    client.connection = try client.app.add(.{
        .machine = 5,
        .transport = memory.transport(),
    });
    const handle = try client.attach(std.mem.readInt(u128, &pane(1), .big), requested());
    try waitForMirror(client);

    var out: [1024]u8 = undefined;
    try testing.expectEqual(@as(usize, 0), (try client.title(handle, &out)).len);

    // A program animating its title changes it on every tick. Each change,
    // delivered one output frame at a time, must be readable before the next.
    const frames = [_][]const u8{ "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" };
    var sequence: u64 = 1;
    for (frames) |frame| {
        var expected_buf: [64]u8 = undefined;
        const expected = try std.fmt.bufPrint(&expected_buf, "{s} Working", .{frame});
        var output_buf: [80]u8 = undefined;
        const output = try std.fmt.bufPrint(&output_buf, "\x1b]2;{s}\x07", .{expected});
        var list: std.ArrayList(u8) = .empty;
        defer list.deinit(allocator);
        try test_support.appendOutput(&list, allocator, stream_id, sequence, output);
        sequence += 1;
        try memory.push(list.items);
        try expectTitle(client, handle, expected);
    }

    // A hostile title is bounded and never split inside a character, whether
    // the engine keeps it or drops the overlong sequence.
    var long: std.ArrayList(u8) = .empty;
    defer long.deinit(allocator);
    try long.appendSlice(allocator, "\x1b]2;");
    for (0..1000) |_| try long.appendSlice(allocator, "€");
    try long.appendSlice(allocator, "\x07");
    var long_frame: std.ArrayList(u8) = .empty;
    defer long_frame.deinit(allocator);
    try test_support.appendOutput(&long_frame, allocator, stream_id, sequence, long.items);
    sequence += 1;
    try memory.push(long_frame.items);
    for (0..200) |_| {
        try client.app.step(0);
        const bounded = try client.title(handle, &out);
        try testing.expect(bounded.len <= out.len);
        try testing.expect(std.unicode.utf8ValidateSlice(bounded));
    }

    // A full reset clears the title with the rest of the terminal.
    var reset: std.ArrayList(u8) = .empty;
    defer reset.deinit(allocator);
    try test_support.appendOutput(&reset, allocator, stream_id, sequence, "\x1bc");
    try memory.push(reset.items);
    try expectTitle(client, handle, "");
}

fn expectTitle(client: *core.Client, handle: u64, expected: []const u8) !void {
    var out: [1024]u8 = undefined;
    for (0..200) |_| {
        try client.app.step(0);
        if (std.mem.eql(u8, try client.title(handle, &out), expected)) return;
    }
    try testing.expectEqualStrings(expected, try client.title(handle, &out));
}

test "restoring a snapshot keeps an explicit hyperlink target" {
    const allocator = testing.allocator;
    const memory = try test_support.Memory.init(allocator);
    defer memory.deinit();
    const script = try buildRestoredHyperlinkScript(allocator);
    defer allocator.free(script);
    try memory.push(script);
    memory.setEof(false);

    const client = try core.Client.init(allocator, null);
    defer client.deinit();
    client.connection = try client.app.add(.{
        .machine = 4,
        .transport = memory.transport(),
    });
    const handle = try client.attach(std.mem.readInt(u128, &pane(1), .big), requested());
    try waitForMirror(client);

    const uri = try client.hyperlinkUri(handle, allocator, 0, 0);
    defer if (uri) |bytes| allocator.free(bytes);
    try testing.expect(uri != null);
    try testing.expectEqualStrings("https://restored.example/", uri.?);
}

test "the C ABI reports a missing connection and a bad view size" {
    const client = try core.Client.init(testing.allocator, null);
    defer client.deinit();
    try testing.expectError(
        error.NotConnected,
        client.attach(std.mem.readInt(u128, &pane(1), .big), requested()),
    );

    var invalid = requested();
    invalid.cols = 1;
    try testing.expectError(
        error.InvalidArgument,
        core.viewSize(invalid),
    );
}

const Stepper = struct {
    app: *@import("app.zig").App,
    running: *std.atomic.Value(bool),
    failed: *std.atomic.Value(bool),

    fn run(self: Stepper) void {
        while (self.running.load(.acquire)) {
            self.app.step(0) catch {
                self.failed.store(true, .release);
                return;
            };
        }
    }
};

test "thread sanitizer stress: steps and frame copies share a mirror" {
    const allocator = std.heap.c_allocator;
    const memory = try test_support.Memory.init(allocator);
    defer memory.deinit();
    const script = try buildScript(allocator);
    defer allocator.free(script);
    try memory.push(script);
    memory.setEof(false);

    const client = try core.Client.init(allocator, null);
    defer client.deinit();
    client.connection = try client.app.add(.{
        .machine = 2,
        .transport = memory.transport(),
    });
    const handle = try client.attach(std.mem.readInt(u128, &pane(2), .big), requested());
    try waitForMirror(client);

    var running = std.atomic.Value(bool).init(true);
    var failed = std.atomic.Value(bool).init(false);
    const stepper = Stepper{ .app = &client.app, .running = &running, .failed = &failed };
    const step_thread = try std.Thread.spawn(.{}, Stepper.run, .{stepper});

    var readers: [3]std.Thread = undefined;
    for (&readers) |*thread| {
        thread.* = try std.Thread.spawn(.{}, stressReader, .{ client, handle, &failed });
    }
    for (&readers) |thread| thread.join();
    running.store(false, .release);
    step_thread.join();
    try testing.expect(!failed.load(.acquire));
}

fn stressReader(client: *core.Client, handle: u64, failed: *std.atomic.Value(bool)) void {
    for (0..200) |_| {
        const frame = client.acquireFrame(handle, std.heap.c_allocator) catch |err| switch (err) {
            error.NotFound => continue,
            else => {
                failed.store(true, .release);
                return;
            },
        };
        defer releaseFrame(frame, std.heap.c_allocator);
        if (frame.abi.size != @sizeOf(abi.Frame) or
            frame.abi.rows != view.rows or frame.abi.cols != view.cols or
            frame.abi.cells == null)
        {
            failed.store(true, .release);
            return;
        }
    }
}

fn sleepMs(ms: u64) void {
    const request: std.c.timespec = .{
        .sec = @intCast(ms / 1000),
        .nsec = @intCast((ms % 1000) * std.time.ns_per_ms),
    };
    _ = std.c.nanosleep(&request, null);
}

fn writeTestFile(dir: std.Io.Dir, name: []const u8, contents: []const u8, mode: std.c.mode_t) !void {
    var file = try dir.createFile(testing.io, name, .{
        .permissions = .fromMode(mode),
        .truncate = true,
    });
    defer file.close(testing.io);
    try file.writeStreamingAll(testing.io, contents);
}

fn shellQuoteAlloc(allocator: std.mem.Allocator, value: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.append(allocator, '\'');
    for (value) |byte| {
        if (byte == '\'') {
            try out.appendSlice(allocator, "'\\''");
        } else {
            try out.append(allocator, byte);
        }
    }
    try out.append(allocator, '\'');
    return out.toOwnedSlice(allocator);
}

const DiagnosticSnapshot = struct {
    kind: abi.RemoteDiagnosticKind,
    text: []const u8,
};

fn readDiagnosticText(
    client: *core.Client,
    out: *[core.max_remote_diagnostic_bytes]u8,
) !DiagnosticSnapshot {
    var info: abi.RemoteDiagnostic = .{
        .size = @sizeOf(abi.RemoteDiagnostic),
        .kind = 0,
        .reserved = 0,
        .text_len = 0,
    };
    try client.remoteDiagnostic(&info, null, 0);
    const kind: abi.RemoteDiagnosticKind = @fromBackingInt(@intCast(info.kind));
    if (kind == .none or info.text_len == 0) {
        return .{ .kind = .none, .text = out[0..0] };
    }
    try client.remoteDiagnostic(&info, out, out.len);
    return .{ .kind = kind, .text = out[0..info.text_len] };
}

fn waitForDiagnostic(
    client: *core.Client,
    out: *[core.max_remote_diagnostic_bytes]u8,
) !DiagnosticSnapshot {
    var attempts: usize = 0;
    while (attempts < 400) : (attempts += 1) {
        const current = try readDiagnosticText(client, out);
        if (current.kind != .none) return current;
        sleepMs(5);
    }
    return error.DiagnosticTimeout;
}

test "remote diagnostic sanitization drops control chars, banners, and splits UTF-8 safely" {
    var out: [core.max_remote_diagnostic_bytes]u8 = undefined;
    try testing.expectEqualStrings("", core.sanitizeDiagnosticLine("", &out));
    try testing.expectEqualStrings("", core.sanitizeDiagnosticLine("  \t\r\n\x07\x1b\x7f  ", &out));
    try testing.expectEqualStrings(
        "",
        core.sanitizeDiagnosticLine("@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@", &out),
    );
    try testing.expectEqualStrings("", core.sanitizeDiagnosticLine("--- === *** ###", &out));
    try testing.expectEqualStrings(
        "ssh: Could not resolve hostname",
        core.sanitizeDiagnosticLine("  \x1bssh:\t  Could not\r resolve\x07 hostname\x7f  ", &out),
    );

    var long_utf8: std.ArrayList(u8) = .empty;
    defer long_utf8.deinit(testing.allocator);
    for (0..500) |_| try long_utf8.appendSlice(testing.allocator, "€");
    const bounded = core.sanitizeDiagnosticLine(long_utf8.items, &out);
    try testing.expect(bounded.len > 0 and bounded.len <= out.len);
    try testing.expect(std.unicode.utf8ValidateSlice(bounded));

    const pure_punct: [core.max_remote_diagnostic_bytes + 32]u8 = @splat('@');
    try testing.expectEqualStrings("", core.sanitizeDiagnosticLine(&pure_punct, &out));
}

test "remote diagnostic preserves higher priority kind over trailing stderr and banners" {
    var capture: core.DiagnosticCapture = .{};
    capture.record(.stderr, "@@@@@@@@@@@@@@@@@@@@@@@@@@@@");
    try testing.expectEqual(abi.RemoteDiagnosticKind.none, capture.kind);

    capture.record(.stderr, "ssh: connect to host a.example port 22: Connection refused");
    try testing.expectEqual(abi.RemoteDiagnosticKind.stderr, capture.kind);
    try testing.expectEqualStrings(
        "ssh: connect to host a.example port 22: Connection refused",
        capture.text[0..capture.len],
    );

    // Trailing generic stderr does not overwrite the first actionable stderr line.
    capture.record(.stderr, "Connection closed by remote host.");
    try testing.expectEqualStrings(
        "ssh: connect to host a.example port 22: Connection refused",
        capture.text[0..capture.len],
    );

    capture.record(.authentication_failed, "Permission denied (publickey).");
    try testing.expectEqual(abi.RemoteDiagnosticKind.authentication_failed, capture.kind);
    capture.record(.stderr, "Connection closed by remote host.");
    try testing.expectEqual(abi.RemoteDiagnosticKind.authentication_failed, capture.kind);

    capture.record(.host_key_unknown, "The authenticity of host 'a.example' can't be established.");
    try testing.expectEqual(abi.RemoteDiagnosticKind.host_key_unknown, capture.kind);
    capture.record(.stderr, "ED25519 key fingerprint is SHA256:test.");
    try testing.expectEqual(abi.RemoteDiagnosticKind.host_key_unknown, capture.kind);

    capture.record(.host_key_changed, "@    WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!     @");
    try testing.expectEqual(abi.RemoteDiagnosticKind.host_key_changed, capture.kind);
    capture.record(.stderr, "@@@@@@@@@@@@@@@@@@@@@@@@@@@@");
    capture.record(.stderr, "Host key verification failed.");
    try testing.expectEqual(abi.RemoteDiagnosticKind.host_key_changed, capture.kind);
    try testing.expectEqualStrings(
        "@ WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED! @",
        capture.text[0..capture.len],
    );
}

test "fake ssh stderr propagates all failure classes through Client" {
    const Case = struct {
        stderr: []const u8,
        expected_kind: abi.RemoteDiagnosticKind,
        expected_text: []const u8,
    };
    const cases = [_]Case{
        .{
            .stderr = "ssh: Could not resolve hostname build.example: nodename nor servname provided, or not known\n",
            .expected_kind = .stderr,
            .expected_text = "ssh: Could not resolve hostname build.example: nodename nor servname provided, or not known",
        },
        .{
            .stderr = "ssh: connect to host build.example port 2222: Connection refused\n",
            .expected_kind = .stderr,
            .expected_text = "ssh: connect to host build.example port 2222: Connection refused",
        },
        .{
            .stderr = "ssh: connect to host build.example port 22: Operation timed out\n",
            .expected_kind = .stderr,
            .expected_text = "ssh: connect to host build.example port 22: Operation timed out",
        },
        .{
            .stderr = "@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@\n" ++
                "@    WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!     @\n" ++
                "@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@\n" ++
                "Host key verification failed.\n",
            .expected_kind = .host_key_changed,
            .expected_text = "@ WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED! @",
        },
        .{
            .stderr = "The authenticity of host 'build.example (192.0.2.1)' can't be established.\n" ++
                "ED25519 key fingerprint is SHA256:example.\n" ++
                "Are you sure you want to continue connecting (yes/no/[fingerprint])?\n",
            .expected_kind = .host_key_unknown,
            .expected_text = "The authenticity of host 'build.example (192.0.2.1)' can't be established.",
        },
        .{
            .stderr = "Permission denied (publickey).\nConnection closed by 192.0.2.1 port 22\n",
            .expected_kind = .authentication_failed,
            .expected_text = "Permission denied (publickey).",
        },
    };

    const allocator = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    var dir_buffer: [std.c.PATH_MAX]u8 = undefined;
    const length = try tmp.dir.realPath(testing.io, &dir_buffer);
    const directory = dir_buffer[0..length];

    var stderr_path_buf: [std.c.PATH_MAX]u8 = undefined;
    const stderr_path = try std.fmt.bufPrint(&stderr_path_buf, "{s}/stderr", .{directory});
    const quoted_stderr = try shellQuoteAlloc(allocator, stderr_path);
    defer allocator.free(quoted_stderr);

    const script_body = try std.fmt.allocPrint(
        allocator,
        "#!/bin/sh\nif [ -f {s} ]; then /bin/cat {s} >&2; fi\nexit 255\n",
        .{ quoted_stderr, quoted_stderr },
    );
    defer allocator.free(script_body);
    try writeTestFile(tmp.dir, "ssh", script_body, 0o755);

    var ssh_path_buf: [std.c.PATH_MAX]u8 = undefined;
    const ssh_path = try std.fmt.bufPrint(&ssh_path_buf, "{s}/ssh", .{directory});

    for (cases) |case| {
        try writeTestFile(tmp.dir, "stderr", case.stderr, 0o644);
        const client = try core.Client.init(allocator, null);
        defer client.deinit();
        try client.connectRemoteOptions(.{
            .executable = ssh_path,
            .destination = "guest@build.example",
        });

        var text_buf: [core.max_remote_diagnostic_bytes]u8 = undefined;
        const diag = try waitForDiagnostic(client, &text_buf);
        try testing.expectEqual(case.expected_kind, diag.kind);
        try testing.expectEqualStrings(case.expected_text, diag.text);
    }

    // Verify controlRequest replaces stale diagnostics when it produces stderr
    // and preserves existing diagnostics when it fails with no stderr.
    try writeTestFile(
        tmp.dir,
        "stderr",
        "@@@@@@@@@@@@@@@@@@@@@@@@@@@\n@    WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!     @\nHost key verification failed.\n",
        0o644,
    );
    const client = try core.Client.init(allocator, null);
    defer client.deinit();
    try client.connectRemoteOptions(.{
        .executable = ssh_path,
        .destination = "guest@build.example",
    });

    var text_buf: [core.max_remote_diagnostic_bytes]u8 = undefined;
    const initial = try waitForDiagnostic(client, &text_buf);
    try testing.expectEqual(abi.RemoteDiagnosticKind.host_key_changed, initial.kind);

    try writeTestFile(
        tmp.dir,
        "stderr",
        "ssh: connect to host build.example port 2222: Connection refused\n",
        0o644,
    );
    try testing.expectError(error.EndOfStream, client.controlRequest(1, "window.list", "{}"));
    const replaced = try readDiagnosticText(client, &text_buf);
    try testing.expectEqual(abi.RemoteDiagnosticKind.stderr, replaced.kind);
    try testing.expectEqualStrings(
        "ssh: connect to host build.example port 2222: Connection refused",
        replaced.text,
    );

    try writeTestFile(tmp.dir, "stderr", "", 0o644);
    try testing.expectError(error.EndOfStream, client.controlRequest(2, "window.list", "{}"));
    const preserved = try readDiagnosticText(client, &text_buf);
    try testing.expectEqual(abi.RemoteDiagnosticKind.stderr, preserved.kind);
    try testing.expectEqualStrings(
        "ssh: connect to host build.example port 2222: Connection refused",
        preserved.text,
    );
}
