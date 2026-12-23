const std = @import("std");
const control = @import("control.zig");
const fixtures = @import("control-fixtures.zig");
const frame = @import("frame.zig");
const decoder = @import("decoder.zig");
const encoder = @import("encoder.zig");
const limits = @import("limits.zig");
const control_schema = @import("control-schema.zig");

const testing = std.testing;
const gpa = testing.allocator;
const pane_id = "\"00000000000000000000000000000004\"";
const pending_status: control.PendingRequest = .{ .request_id = 0, .method = .@"server.status" };

fn payloadFrame(message_type: frame.MessageType, payload: []const u8) decoder.Frame {
    return .{
        .header = .{ .message_type = message_type, .payload_len = @intCast(payload.len) },
        .payload = payload,
    };
}

fn transmit(message_type: frame.MessageType, payload: []const u8) !decoder.Frame {
    const buffer = try gpa.alloc(u8, try encoder.encodedLen(payload.len));
    defer gpa.free(buffer);
    const bytes = try encoder.encode(buffer, .{ .message_type = message_type, .payload = payload });

    var reader: decoder.Decoder = .init(limits.frame_payload_max);
    defer reader.deinit(gpa);
    var first: []const u8 = bytes[0 .. frame.header_len - 1];
    try testing.expectEqual(null, try reader.next(gpa, &first));
    var rest: []const u8 = bytes[frame.header_len - 1 ..];
    const received = (try reader.next(gpa, &rest)) orelse return error.MissingFrame;
    errdefer received.deinit(gpa);
    try testing.expectEqual(0, rest.len);
    try testing.expectEqualSlices(u8, payload, received.payload);
    return received;
}

test "all control methods have client request and daemon success and failure fixtures" {
    var seen: std.EnumSet(control.Method) = .empty;
    for (fixtures.methods) |fixture| {
        try testing.expect(!seen.contains(fixture.method));
        seen.insert(fixture.method);

        const request_frame = try transmit(.request, fixture.request);
        defer request_frame.deinit(gpa);
        const request = try control.decodeRequest(gpa, control.v0, request_frame);
        defer request.deinit();
        try testing.expectEqual(fixture.request_id, request.request_id);
        try testing.expect(request.outcome == .call);
        try testing.expectEqual(fixture.method, request.outcome.call.method);
        const pending = request.pendingResponse() orelse return error.MissingPendingRequest;

        const success_frame = try transmit(.response, fixture.success);
        defer success_frame.deinit(gpa);
        const success = try control.decodeResponse(gpa, control.v0, success_frame, pending);
        defer success.deinit();
        try testing.expectEqual(fixture.request_id, success.request_id);
        try testing.expect(success.outcome == .result);

        const error_frame = try transmit(.response, fixture.failure);
        defer error_frame.deinit(gpa);
        const failed = try control.decodeResponse(gpa, control.v0, error_frame, pending);
        defer failed.deinit();
        try testing.expectEqual(fixture.request_id, failed.request_id);
        try testing.expect(failed.outcome == .failure);
        const reply = failed.outcome.failure;
        try testing.expectEqual(fixture.code, reply.code);
        try testing.expectEqualStrings(@tagName(fixture.code), reply.wire_code);
        try testing.expectEqualStrings(fixture.message, reply.message);
        try testing.expectEqual(fixture.retryable, reply.retryable);
    }
    try testing.expectEqual(@typeInfo(control.Method).@"enum".field_values.len, seen.count());
}

test "wait results retain the outgoing call's condition" {
    for (fixtures.waits) |fixture| {
        const pending = pending: {
            const outgoing = try transmit(.request, fixture.request);
            defer outgoing.deinit(gpa);
            const request = try control.decodeRequest(gpa, control.v0, outgoing);
            defer request.deinit();
            break :pending request.pendingResponse() orelse return error.MissingPendingRequest;
        };
        try testing.expectEqual(control.Method.@"pane.wait", pending.method);
        try testing.expectEqual(fixture.kind, pending.wait_kind);

        const success = try transmit(.response, fixture.success);
        defer success.deinit(gpa);
        const response = try control.decodeResponse(gpa, control.v0, success, pending);
        defer response.deinit();
        try testing.expect(response.outcome == .result);

        const invalid = try transmit(.response, fixture.invalid);
        defer invalid.deinit(gpa);
        try testing.expectError(error.InvalidResult, control.decodeResponse(gpa, control.v0, invalid, pending));
    }
    const response = payloadFrame(.response, fixtures.waits[0].success);
    try testing.expectError(error.InvalidPendingRequest, control.decodeResponse(gpa, control.v0, response, .{
        .request_id = 15,
        .method = .@"pane.wait",
    }));
}

test "control JSON caps all five frame types before buffering or writing" {
    const cap = limits.control_json_max;
    const payload = try gpa.alloc(u8, cap + 1);
    defer gpa.free(payload);
    @memset(payload, ' ');
    @memcpy(payload[0..2], "{}");

    for ([_]frame.MessageType{ .hello, .welcome, .request, .response, .event }) |kind| {
        const sequence: u64 = if (kind == .event) 42 else 0;
        for ([_]u32{ cap - 1, cap }) |len| {
            const header = try encoder.encodeHeader(.{ .message_type = kind, .sequence = sequence, .payload = payload[0..len] });
            const decoded = try frame.decodeHeader(&header, limits.frame_payload_max);
            try testing.expectEqual(len, decoded.payload_len);
            try testing.expectEqual(sequence, decoded.sequence);
            _ = try frame.decodeHeader(&header, len);
            try testing.expectError(error.PayloadTooLarge, frame.decodeHeader(&header, len - 1));

            var reader: decoder.Decoder = .init(limits.frame_payload_max);
            defer reader.deinit(gpa);
            var header_input: []const u8 = &header;
            try testing.expectEqual(null, try reader.next(gpa, &header_input));
            var first: []const u8 = payload[0 .. len - 1];
            try testing.expectEqual(null, try reader.next(gpa, &first));
            var last: []const u8 = payload[len - 1 .. len];
            const received = (try reader.next(gpa, &last)) orelse return error.MissingFrame;
            defer received.deinit(gpa);
            try testing.expectEqual(decoded, received.header);
            try testing.expectEqualSlices(u8, payload[0..len], received.payload);
        }

        var wire: [frame.header_len + 1]u8 = @splat('x');
        frame.encodeHeader(.{ .message_type = kind, .payload_len = cap + 1 }, wire[0..frame.header_len]);
        var failing = testing.FailingAllocator.init(gpa, .{ .fail_index = 0 });
        const allocator = failing.allocator();
        var reader: decoder.Decoder = .init(limits.frame_payload_max);
        defer reader.deinit(allocator);
        var initial: []const u8 = wire[0 .. frame.header_len - 1];
        try testing.expectEqual(null, try reader.next(allocator, &initial));
        var remainder: []const u8 = wire[frame.header_len - 1 ..];
        try testing.expectError(error.PayloadTooLarge, reader.next(allocator, &remainder));
        try testing.expectEqualStrings("x", remainder);
        try testing.expect(!failing.has_induced_failure);
        try testing.expectError(error.PayloadTooLarge, reader.next(allocator, &remainder));
        try testing.expectEqualStrings("x", remainder);

        try expectEncodeError(error.PayloadTooLarge, .{ .message_type = kind, .payload = payload });
    }
}

fn expectEncodeError(expected: encoder.Error, outgoing: encoder.Outgoing) !void {
    try testing.expectError(expected, encoder.encodeHeader(outgoing));
    var destination: [frame.header_len + 2]u8 = @splat('x');
    try testing.expectError(expected, encoder.encode(&destination, outgoing));
    var writer: std.Io.Writer = .fixed(&destination);
    try testing.expectError(expected, encoder.write(&writer, outgoing));
    try testing.expectEqual(0, writer.buffered().len);
    try testing.expectEqualSlices(u8, &@as([destination.len]u8, @splat('x')), &destination);
}

test "request and response headers reject stream and sequence before allocation or writes" {
    for ([_]frame.MessageType{ .request, .response }) |kind| {
        for ([_]struct { stream_id: u64, sequence: u64, expected: frame.ControlHeaderError }{
            .{ .stream_id = 1, .sequence = 0, .expected = error.InvalidStreamId },
            .{ .stream_id = 0, .sequence = 1, .expected = error.InvalidSequence },
        }) |example| {
            const payload = "{}";
            var wire: [frame.header_len + payload.len]u8 = undefined;
            frame.encodeHeader(.{
                .message_type = kind,
                .payload_len = payload.len,
                .stream_id = example.stream_id,
                .sequence = example.sequence,
            }, wire[0..frame.header_len]);
            @memcpy(wire[frame.header_len..], payload);
            try testing.expectError(example.expected, frame.decodeHeader(wire[0..frame.header_len], limits.frame_payload_max));

            var failing = testing.FailingAllocator.init(gpa, .{ .fail_index = 0 });
            const allocator = failing.allocator();
            var reader: decoder.Decoder = .init(limits.frame_payload_max);
            defer reader.deinit(allocator);
            var first: []const u8 = wire[0 .. frame.header_len - 1];
            try testing.expectEqual(null, try reader.next(allocator, &first));
            var rest: []const u8 = wire[frame.header_len - 1 ..];
            try testing.expectError(example.expected, reader.next(allocator, &rest));
            try testing.expectEqualStrings(payload, rest);
            try testing.expect(!failing.has_induced_failure);
            try testing.expectError(example.expected, reader.next(allocator, &rest));

            try expectEncodeError(example.expected, .{
                .message_type = kind,
                .stream_id = example.stream_id,
                .sequence = example.sequence,
                .payload = payload,
            });
        }
    }
}

test "request and response validate header fields and negotiated version" {
    const request = payloadFrame(.request, fixtures.methods[0].request);
    const response = payloadFrame(.response, fixtures.methods[0].success);
    var invalid_request = request;
    var invalid_response = response;
    invalid_request.header.stream_id = 1;
    invalid_response.header.stream_id = 1;
    try testing.expectError(error.InvalidHeader, control.decodeRequest(gpa, control.v0, invalid_request));
    try testing.expectError(error.InvalidHeader, control.decodeResponse(gpa, control.v0, invalid_response, pending_status));
    invalid_request = request;
    invalid_response = response;
    invalid_request.header.sequence = 1;
    invalid_response.header.sequence = 1;
    try testing.expectError(error.InvalidHeader, control.decodeRequest(gpa, control.v0, invalid_request));
    try testing.expectError(error.InvalidHeader, control.decodeResponse(gpa, control.v0, invalid_response, pending_status));
    invalid_request = request;
    invalid_request.header.payload_len -= 1;
    try testing.expectError(error.InvalidHeader, control.decodeRequest(gpa, control.v0, invalid_request));
    try testing.expectError(error.InvalidHeader, control.decodeRequest(gpa, control.v0, response));
    try testing.expectError(error.InvalidHeader, control.decodeResponse(gpa, control.v0, request, pending_status));
    try testing.expectError(error.UnsupportedVersion, control.decodeRequest(gpa, control.v0 + 1, request));
    try testing.expectError(error.UnsupportedVersion, control.decodeResponse(gpa, control.v0 + 1, response, pending_status));
}

fn expectRequest(method: []const u8, params: []const u8, accepted: bool) !void {
    const payload = try std.fmt.allocPrint(gpa,
        \\{{"request_id":7,"method":"{s}","params":{s}}}
    , .{ method, params });
    defer gpa.free(payload);
    const request = try control.decodeRequest(gpa, control.v0, payloadFrame(.request, payload));
    defer request.deinit();
    try testing.expectEqual(@as(u64, 7), request.request_id);
    if (accepted) {
        try testing.expect(request.outcome == .call);
        try testing.expectEqualStrings(method, @tagName(request.outcome.call.method));
    } else {
        try testing.expect(request.outcome == .rejected);
        try testing.expectEqual(control.ErrorCode.invalid_params, request.outcome.rejected);
    }
}

fn expectResult(method: control.Method, result: []const u8, accepted: bool) !void {
    return expectPendingResult(.{ .request_id = 7, .method = method }, result, accepted);
}

fn expectWaitResult(kind: control.WaitKind, result: []const u8, accepted: bool) !void {
    return expectPendingResult(.{ .request_id = 7, .method = .@"pane.wait", .wait_kind = kind }, result, accepted);
}

fn expectPendingResult(pending: control.PendingRequest, result: []const u8, accepted: bool) !void {
    const payload = try std.fmt.allocPrint(gpa,
        \\{{"request_id":7,"result":{s}}}
    , .{result});
    defer gpa.free(payload);
    const response = control.decodeResponse(gpa, control.v0, payloadFrame(.response, payload), pending);
    if (accepted) {
        const value = try response;
        defer value.deinit();
        try testing.expect(value.outcome == .result);
    } else {
        try testing.expectError(error.InvalidResult, response);
    }
}

test "request envelope distinguishes decoding problems and semantic rejections" {
    for ([_][]const u8{
        "{}",
        "{\"request_id\":0,\"method\":\"server.status\",\"params\":null}",
        "{\"request_id\":0,\"method\":7,\"params\":{}}",
        "{\"request_id\":0,\"method\":\"server.status\"}",
    }) |payload| {
        try testing.expectError(error.InvalidEnvelope, control.decodeRequest(gpa, control.v0, payloadFrame(.request, payload)));
    }
    for ([_][]const u8{ "18446744073709551616", "-0", "-1", "1.0", "1e0", "\"1\"" }) |id| {
        const payload = try std.fmt.allocPrint(gpa,
            \\{{"request_id":{s},"method":"server.status","params":{{}}}}
        , .{id});
        defer gpa.free(payload);
        try testing.expectError(error.InvalidEnvelope, control.decodeRequest(gpa, control.v0, payloadFrame(.request, payload)));
    }

    for ([_]struct { []const u8, control.ErrorCode }{ .{ "", .invalid_request }, .{ "Server.status", .unknown_method } }) |example| {
        const method, const code = example;
        const payload = try std.fmt.allocPrint(gpa,
            \\{{"request_id":0,"method":"{s}","params":{{}}}}
        , .{method});
        defer gpa.free(payload);
        const request = try control.decodeRequest(gpa, control.v0, payloadFrame(.request, payload));
        defer request.deinit();
        try testing.expectEqual(@as(u64, 0), request.request_id);
        try testing.expect(request.outcome == .rejected);
        try testing.expectEqual(code, request.outcome.rejected);
        try testing.expectEqual(null, request.pendingResponse());
    }

    const extra = "{\"request_id\":0,\"method\":\"pane.create\",\"params\":{\"window_id\":" ++ pane_id ++
        ",\"pane\":{\"kind\":\"terminal\",\"extension\":[1]}},\"future\":true}";
    const request = try control.decodeRequest(gpa, control.v0, payloadFrame(.request, extra));
    defer request.deinit();
    try testing.expect(request.outcome == .call);
    const duplicate = "{\"request_id\":0,\"method\":\"server.status\",\"params\":{\"extension\":{\"x\":1,\"\\u0078\":2}}}";
    try testing.expectError(error.DuplicateKey, control.decodeRequest(gpa, control.v0, payloadFrame(.request, duplicate)));
}

test "response envelope binds the pending request and decodes stable and future errors" {
    const status_frame = payloadFrame(.response, fixtures.methods[0].success);
    try testing.expectError(error.UnexpectedRequestId, control.decodeResponse(gpa, control.v0, status_frame, .{
        .request_id = 1,
        .method = .@"server.status",
    }));
    try testing.expectError(error.InvalidResult, control.decodeResponse(gpa, control.v0, status_frame, .{
        .request_id = 0,
        .method = .@"pane.attach",
    }));

    const close_pending: control.PendingRequest = .{ .request_id = 4, .method = .@"window.close" };
    const close_response = try control.decodeResponse(gpa, control.v0, payloadFrame(.response, fixtures.methods[4].success), close_pending);
    defer close_response.deinit();
    const first_response = try control.decodeResponse(gpa, control.v0, status_frame, pending_status);
    defer first_response.deinit();
    try testing.expectEqual(@as(u64, 4), close_response.request_id);
    try testing.expectEqual(@as(u64, 0), first_response.request_id);

    for ([_][]const u8{
        "{\"request_id\":0}",
        "{\"request_id\":0,\"result\":null}",
        "{\"request_id\":0,\"result\":{},\"error\":null}",
        "{\"request_id\":0,\"error\":{\"code\":\"\",\"message\":\"Sample\"}}",
        "{\"request_id\":0,\"error\":{\"code\":\"internal\"}}",
        "{\"request_id\":0,\"error\":{\"code\":\"internal\",\"message\":\"Sample\",\"retryable\":null}}",
    }) |payload| {
        try testing.expectError(error.InvalidEnvelope, control.decodeResponse(gpa, control.v0, payloadFrame(.response, payload), pending_status));
    }

    inline for (@typeInfo(control.ErrorCode).@"enum".field_names) |code| {
        const payload = "{\"request_id\":0,\"error\":{\"code\":\"" ++ code ++ "\",\"message\":\"Sample\"}}";
        const response = try control.decodeResponse(gpa, control.v0, payloadFrame(.response, payload), pending_status);
        defer response.deinit();
        try testing.expectEqual(@field(control.ErrorCode, code), response.outcome.failure.code);
        try testing.expect(!response.outcome.failure.retryable);
    }
    const future = "{\"request_id\":0,\"error\":{\"code\":\"future_code\",\"message\":\"Sample\",\"extension\":true}}";
    const response = try control.decodeResponse(gpa, control.v0, payloadFrame(.response, future), pending_status);
    defer response.deinit();
    try testing.expect(response.outcome == .failure);
    try testing.expectEqual(null, response.outcome.failure.code);
    try testing.expectEqualStrings("future_code", response.outcome.failure.wire_code);
}

test "all destructive methods require a full model revision" {
    const guarded = [_]struct { []const u8, []const u8 }{
        .{ "window.close", "\"window_id\":" ++ pane_id },
        .{ "tab.close", "\"tab_id\":" ++ pane_id },
        .{ "tab.move", "\"window_id\":" ++ pane_id ++ ",\"tab_id\":" ++ pane_id ++ ",\"index\":0" },
        .{ "pane.close", "\"pane_id\":" ++ pane_id },
        .{ "server.stop", "\"daemon_id\":" ++ pane_id },
    };
    inline for (guarded) |example| {
        const method, const fields = example;
        try expectRequest(method, "{" ++ fields ++ "}", false);
        try expectRequest(method, "{" ++ fields ++ ",\"expected_revision\":0}", true);
        try expectRequest(method, "{" ++ fields ++ ",\"expected_revision\":18446744073709551615}", true);
        try expectRequest(method, "{" ++ fields ++ ",\"expected_revision\":18446744073709551616}", false);
        try expectRequest(method, "{" ++ fields ++ ",\"expected_revision\":\"5\"}", false);
    }
}

test "model IDs and optional creation fields enforce their declared types" {
    inline for ([_][]const u8{
        "\"00000000000000000000000000000000\"",
        "\"0000000000000000000000000000000A\"",
        "\"0000000000000000000000000000000z\"",
        "\"0004\"",
        "4",
    }) |id| try expectRequest("pane.close", "{\"pane_id\":" ++ id ++ ",\"expected_revision\":7}", false);

    try expectRequest("window.create", "{}", true);
    try expectRequest("window.create", "{\"pane\":{\"url\":\"https://example.invalid/\"}}", false);
    try expectRequest("window.create", "{\"pane\":{\"kind\":\"browser\"}}", false);
    try expectRequest("window.create", "{\"pane\":{\"kind\":\"browser\",\"url\":\"\\u0000\"}}", false);
    try expectRequest("window.create", "{\"pane\":{\"cwd\":\"/sample\\u0000\"}}", false);
    try expectRequest("window.create", "{\"pane\":{\"kind\":\"future\"}}", false);
    try expectRequest("window.create", "{\"title\":null}", false);
    try expectRequest("pane.split", "{\"pane_id\":" ++ pane_id ++ ",\"direction\":\"diagonal\"}", false);
    try expectRequest("pane.undo", "{}", true);
    try expectResult(.@"pane.undo", "{\"restored_id\":" ++ pane_id ++ ",\"kind\":\"window\",\"revision\":0}", true);
    try expectResult(.@"pane.undo", "{\"restored_id\":" ++ pane_id ++ ",\"kind\":\"future\",\"revision\":0}", false);
}

test "page summaries require nonempty nested groups and obey page limits" {
    try expectRequest("window.list", "{}", true);
    try expectResult(.@"window.list", "{\"revision\":0,\"windows\":[]}", true);
    try expectResult(.@"window.list", "{\"revision\":0,\"windows\":[],\"next_offset\":1}", false);
    const pane = "{\"pane_id\":" ++ pane_id ++ ",\"kind\":\"terminal\"}";
    const window_start = "{\"window_id\":" ++ pane_id ++ ",\"title\":\"Sample\",\"tabs\":[";
    const tab_start = "{\"tab_id\":" ++ pane_id ++ ",\"panes\":[";
    const prefix = "{\"revision\":0,\"windows\":[";
    try expectResult(.@"window.list", prefix ++ window_start ++ "]}]}", false);
    try expectResult(.@"window.list", prefix ++ window_start ++ tab_start ++ "]}]}]}", false);
    try expectResult(.@"window.list", prefix ++ window_start ++ tab_start ++ pane ++ "]}]}]}", true);

    const windows = try repeat(window_start ++ tab_start ++ pane ++ "]}]}", ",", limits.windows_max + 1);
    defer gpa.free(windows);
    const too_many_windows = try std.fmt.allocPrint(gpa, "{s}{s}]}}", .{ prefix, windows });
    defer gpa.free(too_many_windows);
    try expectResult(.@"window.list", too_many_windows, false);

    const panes = try repeat(pane, ",", limits.panes_max);
    defer gpa.free(panes);
    const at_limit = try std.fmt.allocPrint(gpa, "{s}{s}{s}{s}]}}]}}]}}", .{ prefix, window_start, tab_start, panes });
    defer gpa.free(at_limit);
    try expectResult(.@"window.list", at_limit, true);
    const over_limit = try std.fmt.allocPrint(gpa, "{s}{s}{s}{s}]}},{s}{s}]}}]}}]}}", .{ prefix, window_start, tab_start, panes, tab_start, pane });
    defer gpa.free(over_limit);
    try expectResult(.@"window.list", over_limit, false);
}

test "view, input and wait fields enforce v0 numeric and cross-field rules" {
    const view = "{\"pane_id\":" ++ pane_id ++ ",\"view_size\":";
    try expectRequest("pane.resize", view ++ "{\"cols\":2,\"rows\":1,\"cell_w\":0,\"cell_h\":0}}", true);
    try expectRequest("pane.attach", view ++ "{\"cols\":2000,\"rows\":1000,\"cell_w\":65535,\"cell_h\":65535}}", true);
    inline for ([_][]const u8{
        "{\"cols\":1,\"rows\":1,\"cell_w\":0,\"cell_h\":0}",
        "{\"cols\":2001,\"rows\":1,\"cell_w\":0,\"cell_h\":0}",
        "{\"cols\":2,\"rows\":0,\"cell_w\":0,\"cell_h\":0}",
        "{\"cols\":2,\"rows\":1001,\"cell_w\":0,\"cell_h\":0}",
        "{\"cols\":2,\"rows\":1,\"cell_w\":65536,\"cell_h\":0}",
    }) |size| try expectRequest("pane.resize", view ++ size ++ "}", false);
    try expectRequest("pane.detach", "{\"stream_id\":0}", false);
    try expectResult(.@"pane.attach", "{\"stream_id\":0,\"epoch\":0}", false);
    try expectResult(.@"pane.attach", "{\"stream_id\":1,\"epoch\":4294967295}", true);
    try expectResult(.@"pane.attach", "{\"stream_id\":1,\"epoch\":4294967296}", false);

    const base = "{\"pane_id\":" ++ pane_id;
    const key = ",\"key\":{\"action\":255,\"flags\":255,\"mods\":65535,\"consumed_mods\":65535,\"key\":4294967295,\"unshifted\":4294967295";
    try expectRequest("pane.send", base ++ "}", false);
    try expectRequest("pane.send", base ++ ",\"text\":\"sample\"}", true);
    try expectRequest("pane.send", base ++ key ++ "}}", true);
    try expectRequest("pane.send", base ++ key ++ "},\"text\":\"sample\"}", false);
    try expectRequest("pane.send", base ++ ",\"key\":{\"action\":0}}", false);
    try expectRequest("pane.send", base ++ ",\"key\":{\"action\":256,\"flags\":0,\"mods\":0,\"consumed_mods\":0,\"key\":0,\"unshifted\":0}}", false);
    try expectRequest("pane.send", base ++ ",\"key\":{\"action\":0,\"flags\":0,\"mods\":65536,\"consumed_mods\":0,\"key\":0,\"unshifted\":0}}", false);
    try expectRequest("pane.send", base ++ ",\"key\":{\"action\":0,\"flags\":0,\"mods\":0,\"consumed_mods\":0,\"key\":4294967296,\"unshifted\":0}}", false);

    try expectRequest("pane.read", base ++ ",\"source\":\"screen\",\"limit_bytes\":0}", true);
    try expectRequest("pane.read", base ++ ",\"source\":\"future\"}", false);
    try expectResult(.@"pane.read", "{\"text\":\"sample\",\"truncated\":7}", false);
    try expectRequest("pane.info", base ++ "}", true);
    try expectResult(.@"pane.info", "{}", true);
    try expectResult(.@"pane.info", "{\"name\":\"zsh\",\"cwd\":\"/Users\"}", true);
    try expectResult(.@"pane.info", "{\"bell_count\":0}", true);
    try expectResult(.@"pane.info", "{\"bell_count\":18446744073709551615,\"exit\":{\"kind\":\"exit\",\"code\":7}}", true);
    try expectResult(.@"pane.info", "{\"bell_count\":-1}", false);
    try expectResult(.@"pane.info", "{\"bell_count\":18446744073709551616}", false);
    try expectResult(.@"pane.info", "{\"bell_count\":true}", false);
    try expectResult(.@"pane.info", "{\"exit\":{\"kind\":\"signal\",\"code\":15}}", true);
    try expectResult(.@"pane.info", "{\"exit\":{\"kind\":\"unknown\",\"code\":1}}", false);
    try expectResult(.@"pane.info", "{\"exit\":{\"kind\":\"exit\",\"code\":1.5}}", false);
    try expectResult(.@"pane.info", "{\"name\":7}", false);
    try expectRequest("pane.wait", base ++ ",\"kind\":\"prompt\",\"timeout_ms\":0}", true);
    try expectRequest("pane.wait", base ++ ",\"kind\":\"text\",\"timeout_ms\":0,\"text\":\"sample\"}", true);
    try expectRequest("pane.wait", base ++ ",\"kind\":\"text\",\"timeout_ms\":0,\"text\":\"\"}", false);
    try expectRequest("pane.wait", base ++ ",\"kind\":\"text\",\"timeout_ms\":0}", false);
    try expectRequest("pane.wait", base ++ ",\"kind\":\"exit\",\"timeout_ms\":0,\"text\":\"sample\"}", false);
    try expectRequest("pane.wait", base ++ ",\"kind\":\"exit\"}", false);
    try expectWaitResult(.exit, "{\"matched\":false}", true);
    try expectWaitResult(.exit, "{\"matched\":false,\"exit\":{\"kind\":\"exit\",\"code\":0}}", false);
    try expectWaitResult(.exit, "{\"matched\":true,\"exit\":{\"kind\":\"signal\",\"code\":2147483647}}", true);
    try expectWaitResult(.exit, "{\"matched\":true,\"exit\":{\"kind\":\"exit\",\"code\":-2147483648}}", true);
    try expectWaitResult(.exit, "{\"matched\":true,\"exit\":{\"kind\":\"exit\",\"code\":2147483648}}", false);
    try expectWaitResult(.exit, "{\"matched\":true,\"exit\":{\"kind\":\"exit\",\"code\":-2147483649}}", false);
    try expectWaitResult(.exit, "{\"matched\":true,\"exit\":{\"kind\":\"future\",\"code\":0}}", false);
}

fn repeat(text: []const u8, separator: []const u8, count: usize) ![]u8 {
    var output: std.Io.Writer.Allocating = .init(gpa);
    defer output.deinit();
    for (0..count) |index| {
        if (index != 0) try output.writer.writeAll(separator);
        try output.writer.writeAll(text);
    }
    return output.toOwnedSlice();
}

test "control text limits count decoded UTF-8 bytes" {
    const examples = [_]struct { method: []const u8, prefix: []const u8, suffix: []const u8, cap: usize }{
        .{ .method = "window.create", .prefix = "{\"title\":\"", .suffix = "\"}", .cap = limits.title_max },
        .{ .method = "window.create", .prefix = "{\"pane\":{\"cwd\":\"", .suffix = "\"}}", .cap = limits.path_max },
        .{ .method = "browser.navigate", .prefix = "{\"pane_id\":" ++ pane_id ++ ",\"url\":\"", .suffix = "\"}", .cap = limits.url_max },
        .{
            .method = "pane.send",
            .prefix = "{\"pane_id\":" ++ pane_id ++ ",\"key\":{\"action\":0,\"flags\":0,\"mods\":0,\"consumed_mods\":0,\"key\":0,\"unshifted\":0,\"text\":\"",
            .suffix = "\"}}",
            .cap = std.math.maxInt(u16),
        },
    };
    for (examples) |example| {
        const text = try repeat("é", "", example.cap / 2);
        defer gpa.free(text);
        const pad = if (example.cap % 2 == 0) "" else "a";
        const exact = try std.fmt.allocPrint(gpa, "{s}{s}{s}{s}", .{ example.prefix, text, pad, example.suffix });
        defer gpa.free(exact);
        try expectRequest(example.method, exact, true);
        const oversized = try std.fmt.allocPrint(gpa, "{s}{s}{s}a{s}", .{ example.prefix, text, pad, example.suffix });
        defer gpa.free(oversized);
        try expectRequest(example.method, oversized, false);
    }
}

test "attach subscription options enforce bounds, types and the legacy default" {
    const view = "{\"pane_id\":" ++ pane_id ++ ",\"view_size\":{\"cols\":80,\"rows\":24,\"cell_w\":8,\"cell_h\":16}";
    // No subscription object is legacy attach and stays accepted.
    try expectRequest("pane.attach", view ++ "}", true);
    try expectRequest("pane.attach", view ++ ",\"subscription\":{}}", true);
    try expectRequest("pane.attach", view ++ ",\"subscription\":{\"initial_window_bytes\":65536}}", true);
    try expectRequest("pane.attach", view ++ ",\"subscription\":{\"initial_window_bytes\":4194304}}", true);
    try expectRequest("pane.attach", view ++ ",\"subscription\":{\"initial_window_bytes\":65535}}", false);
    try expectRequest("pane.attach", view ++ ",\"subscription\":{\"initial_window_bytes\":4194305}}", false);
    try expectRequest("pane.attach", view ++ ",\"subscription\":{\"initial_window_bytes\":-1}}", false);
    try expectRequest("pane.attach", view ++ ",\"subscription\":{\"initial_window_bytes\":65536.0}}", false);
    try expectRequest("pane.attach", view ++ ",\"subscription\":{\"initial_window_bytes\":\"65536\"}}", false);
    try expectRequest("pane.attach", view ++ ",\"subscription\":{\"initial_window_bytes\":null}}", false);
    try expectRequest("pane.attach", view ++ ",\"subscription\":{\"screen_only\":true}}", true);
    try expectRequest("pane.attach", view ++ ",\"subscription\":{\"screen_only\":false}}", true);
    try expectRequest("pane.attach", view ++ ",\"subscription\":{\"screen_only\":0}}", false);
    try expectRequest("pane.attach", view ++ ",\"subscription\":{\"screen_only\":null}}", false);
    try expectRequest("pane.attach", view ++ ",\"subscription\":{\"compression\":true}}", true);
    try expectRequest("pane.attach", view ++ ",\"subscription\":{\"compression\":false}}", true);
    try expectRequest("pane.attach", view ++ ",\"subscription\":{\"compression\":0}}", false);
    try expectRequest("pane.attach", view ++ ",\"subscription\":null}", false);
    try expectRequest("pane.attach", view ++ ",\"subscription\":[]}", false);
    // Unknown fields are ignored, as the control JSON contract requires.
    try expectRequest("pane.attach", view ++ ",\"subscription\":{\"initial_window_bytes\":65536,\"future\":true}}", true);
}

test "attach echoes a valid window and omits it for legacy replies" {
    try expectResult(.@"pane.attach", "{\"stream_id\":1,\"epoch\":0}", true);
    try expectResult(.@"pane.attach", "{\"stream_id\":1,\"epoch\":0,\"output_window_bytes\":65536}", true);
    try expectResult(.@"pane.attach", "{\"stream_id\":1,\"epoch\":0,\"output_window_bytes\":4194304}", true);
    try expectResult(.@"pane.attach", "{\"stream_id\":1,\"epoch\":0,\"output_window_bytes\":65535}", false);
    try expectResult(.@"pane.attach", "{\"stream_id\":1,\"epoch\":0,\"output_window_bytes\":4194305}", false);
    try expectResult(.@"pane.attach", "{\"stream_id\":1,\"epoch\":0,\"output_window_bytes\":\"65536\"}", false);
    try expectResult(.@"pane.attach", "{\"stream_id\":1,\"epoch\":0,\"output_window_bytes\":null}", false);
}

fn buildThemeParams(allocator: std.mem.Allocator, count: usize, bad_index: ?usize) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.appendSlice(allocator, "{\"foreground\":\"#e6e9ec\",\"background\":\"#12161b\",\"cursor\":\"#7fd1c1\",\"palette\":[");
    for (0..count) |i| {
        if (i != 0) try out.append(allocator, ',');
        if (bad_index != null and i == bad_index.?) {
            try out.appendSlice(allocator, "\"#12345\"");
        } else {
            var color_buf: [10]u8 = undefined;
            const entry = try std.fmt.bufPrint(&color_buf, "\"#{x:0>2}{x:0>2}{x:0>2}\"", .{
                @as(u8, @truncate(i)),
                @as(u8, @truncate(i *% 3 +% 1)),
                @as(u8, @truncate(i *% 5 +% 2)),
            });
            try out.appendSlice(allocator, entry);
        }
    }
    try out.appendSlice(allocator, "],\"scheme\":\"dark\"}");
    return out.toOwnedSlice(allocator);
}

test "theme.set accepts 16 to 256 palette entries and rejects out-of-range or malformed ones" {
    const palette = "[\"#010203\",\"#111213\",\"#212223\",\"#313233\",\"#414243\",\"#515253\",\"#616263\",\"#717273\",\"#818283\",\"#919293\",\"#a1a2a3\",\"#b1b2b3\",\"#c1c2c3\",\"#d1d2d3\",\"#e1e2e3\",\"#f1f2f3\"]";
    const prefix = "{\"foreground\":\"#e6e9ec\",\"background\":\"#12161b\",\"cursor\":\"#7fd1c1\",\"palette\":";
    try expectRequest("theme.set", prefix ++ palette ++ ",\"scheme\":\"dark\"}", true);
    try expectRequest("theme.set", prefix ++ palette ++ ",\"scheme\":\"light\"}", true);
    try expectRequest("theme.set", prefix ++ palette ++ ",\"scheme\":\"system\"}", false);
    try expectRequest("theme.set", prefix ++ palette ++ "}", false);
    try expectRequest("theme.set", "{\"background\":\"#12161b\",\"cursor\":\"#7fd1c1\",\"palette\":" ++ palette ++ ",\"scheme\":\"dark\"}", false);
    for (fixtures.invalid_theme_params) |params| try expectRequest("theme.set", params, false);
    try expectResult(.@"theme.set", "{}", true);
    try expectResult(.@"theme.set", "{\"accepted\":true}", true);

    const fifteen = try buildThemeParams(gpa, 15, null);
    defer gpa.free(fifteen);
    try expectRequest("theme.set", fifteen, false);

    const intermediate = try buildThemeParams(gpa, 32, null);
    defer gpa.free(intermediate);
    try expectRequest("theme.set", intermediate, true);

    const full = try buildThemeParams(gpa, 256, null);
    defer gpa.free(full);
    try expectRequest("theme.set", full, true);

    const bad_extended = try buildThemeParams(gpa, 256, 236);
    defer gpa.free(bad_extended);
    try expectRequest("theme.set", bad_extended, false);

    const too_many = try buildThemeParams(gpa, 257, null);
    defer gpa.free(too_many);
    try expectRequest("theme.set", too_many, false);
}

test "theme.set values stay distinct when the palette has uppercase digits" {
    const palette = "[\"#010203\",\"#111213\",\"#212223\",\"#313233\",\"#414243\",\"#515253\",\"#616263\",\"#717273\",\"#818283\",\"#919293\",\"#A1A2A3\",\"#B1B2B3\",\"#C1C2C3\",\"#D1D2D3\",\"#E1E2E3\",\"#F1F2F3\"]";
    try expectRequest("theme.set", "{\"foreground\":\"#E6E9EC\",\"background\":\"#12161B\",\"cursor\":\"#7FD1C1\",\"palette\":" ++ palette ++ ",\"scheme\":\"dark\"}", true);
}

test "subscription option helper supplies the contract default" {
    const empty = try control.parseObject(gpa, "{}");
    defer empty.deinit();
    const defaults = control_schema.readSubscriptionOptions(empty.value.object).?;
    try testing.expectEqual(limits.remote_output_window_max, defaults.initial_window_bytes);
    try testing.expect(!defaults.screen_only);
    try testing.expect(!defaults.compression);

    const chosen = try control.parseObject(gpa, "{\"initial_window_bytes\":65536,\"screen_only\":true,\"compression\":true}");
    defer chosen.deinit();
    const options = control_schema.readSubscriptionOptions(chosen.value.object).?;
    try testing.expectEqual(@as(u32, 65536), options.initial_window_bytes);
    try testing.expect(options.screen_only);
    try testing.expect(options.compression);
}
