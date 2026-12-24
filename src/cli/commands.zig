//! Command execution against the documented control API.

const std = @import("std");
const protocol = @import("protocol");
const args = @import("args.zig");
const connection = @import("connection.zig");
const help = @import("help.zig");
const attach_mod = @import("attach.zig");
const unix = @import("unix.zig");
const client = @import("client");
const key_mod = @import("key.zig");
const scripting = @import("scripting.zig");
const run_local = @import("run-local.zig");
const agent_commands = @import("agent-commands.zig");
const mcp = @import("mcp.zig");
const agents = @import("agents.zig");
const worktree = @import("worktree.zig");
const setup = @import("setup.zig");

pub const exit_ok: u8 = 0;
pub const exit_error: u8 = 1;
pub const exit_usage: u8 = 2;
pub const exit_not_found: u8 = 3;
pub const exit_timeout: u8 = 4;

const IdText = [32]u8;

pub const AttachRunner = struct {
    context: ?*anyopaque = null,
    run: *const fn (?*anyopaque, std.mem.Allocator, u128) u8,
};

const Resolved = struct {
    id: IdText,
    revision: u64,
};

pub const Runner = struct {
    allocator: std.mem.Allocator,
    client: *connection.Client,
    out: *std.Io.Writer,
    err: *std.Io.Writer,
    json: bool,
    exit: u8 = exit_ok,
    attach_runner: ?AttachRunner = null,
    open_pane: ?[]const u8 = null,

    pub fn execute(self: *Runner, command: args.Command) u8 {
        switch (command) {
            .help => help.write(self.out) catch {},
            .help_agents => help.writeAgents(self.out) catch {},
            .state, .actions, .action, .config, .mcp, .agent, .worktree, .setup, .machine => return runStub(self.allocator, command, self.out, self.err, std.Io.Threaded.global_single_threaded.io()),
            .new => |options| return self.createWindow(options, null),
            .ls => return self.list(),
            .attach => |value| return self.attach(value.pane),
            .split => |value| return self.split(value.pane, value.direction),
            .close => |value| return self.close(value.id, value.target),
            .undo => |value| return self.undo(value.closed_id),
            .open => |value| return self.open(value.url, value.title),
            .send => |value| return self.send(value),
            .read => |value| return self.read(value),
            .wait => |value| return self.wait(value),
            .status => return self.status(),
            .stop => return self.stop(),
            .run => |value| return self.runHere(value),
            // `run` answers doctor and version before connecting; neither has
            // a daemon method.
            .doctor => return exit_ok,
            .version => return exit_ok,
        }
        return exit_ok;
    }

    /// A browser pane belongs beside the terminal the command runs in, not in
    /// a new window. `DAVINCI_PANE` names that pane. An explicit window title
    /// still asks for a separate window, so the previous form keeps working.
    fn open(self: *Runner, url: []const u8, title: ?[]const u8) u8 {
        if (title == null) {
            if (self.open_pane) |pane| {
                if (isFullId(pane)) return self.openBeside(pane, url);
            }
        }
        return self.createWindow(.{ .title = title }, url);
    }

    fn openBeside(self: *Runner, pane: []const u8, url: []const u8) u8 {
        const Params = struct {
            pane_id: []const u8,
            direction: []const u8,
            new_pane: struct {
                kind: []const u8,
                url: []const u8,
            },
        };
        const params = std.json.Stringify.valueAlloc(self.allocator, Params{
            .pane_id = pane,
            .direction = "right",
            .new_pane = .{ .kind = "browser", .url = url },
        }, .{}) catch return self.internal();
        defer self.allocator.free(params);

        var response = self.request(.@"pane.split", params) orelse return self.exit;
        defer response.deinit();
        const result = resultObject(response) orelse return self.internal();

        if (self.json) {
            self.emitResultJson(result);
        } else {
            const pane_id = readString(result, "pane_id") orelse return self.internal();
            self.emitf("new pane {s}\n", .{pane_id});
        }
        return exit_ok;
    }

    fn createWindow(self: *Runner, options: args.NewOptions, url: ?[]const u8) u8 {
        const params = self.newParams(options, url) orelse return self.exit;
        defer self.allocator.free(params);

        var response = self.request(.@"window.create", params) orelse return self.exit;
        defer response.deinit();
        const result = resultObject(response) orelse return self.internal();

        if (self.json) {
            self.emitResultJson(result);
            return exit_ok;
        }

        const window_id = readString(result, "window_id") orelse return self.internal();
        const tab_id = readString(result, "tab_id") orelse return self.internal();
        const pane_id = readString(result, "pane_id") orelse return self.internal();
        self.emitf("window {s} tab {s} pane {s}\n", .{ window_id, tab_id, pane_id });
        return exit_ok;
    }

    fn list(self: *Runner) u8 {
        var serialized: std.ArrayList(u8) = .empty;
        defer serialized.deinit(self.allocator);

        var offset: u32 = 0;
        var revision: u64 = 0;
        var first = true;
        while (true) {
            const params = self.offsetParams(offset) orelse return self.exit;
            defer self.allocator.free(params);

            var response = self.request(.@"window.list", params) orelse return self.exit;
            defer response.deinit();
            const result = resultObject(response) orelse return self.internal();
            if (offset == 0) revision = readU64(result, "revision") orelse return self.internal();

            const windows = arrayFieldObject(result, "windows") orelse return self.internal();
            for (windows) |window| {
                if (self.json) {
                    const text = std.json.Stringify.valueAlloc(self.allocator, window, .{}) catch return self.internal();
                    defer self.allocator.free(text);
                    if (!first) serialized.append(self.allocator, ',') catch return self.internal();
                    serialized.appendSlice(self.allocator, text) catch return self.internal();
                    first = false;
                } else {
                    self.writeWindow(window) catch return self.writeFailed();
                }
            }

            const next = result.get("next_offset") orelse break;
            offset = readU32(next) orelse break;
        }

        if (self.json) {
            self.emitf("{{\"revision\":{d},\"windows\":[", .{revision});
            self.emit(serialized.items);
            self.emit("]}\n");
        }
        return exit_ok;
    }

    fn attach(self: *Runner, prefix: []const u8) u8 {
        const target = self.resolve(prefix, .pane) orelse return self.exit;
        const pane_id = client.machine.parseHexId(&target.id) orelse return self.internal();
        if (self.attach_runner) |runner| return runner.run(runner.context, self.allocator, pane_id);

        const socket_path = unix.socketPath(self.allocator) catch return self.internal();
        defer self.allocator.free(socket_path);
        return attach_mod.run(self.allocator, .{
            .pane_id = pane_id,
            .socket_path = socket_path,
        }).code;
    }

    fn split(self: *Runner, prefix: []const u8, direction: args.Direction) u8 {
        const target = self.resolve(prefix, .pane) orelse return self.exit;
        const params = std.fmt.allocPrint(
            self.allocator,
            "{{\"pane_id\":\"{s}\",\"direction\":\"{s}\"}}",
            .{ target.id, @tagName(direction) },
        ) catch return self.internal();
        defer self.allocator.free(params);

        var response = self.request(.@"pane.split", params) orelse return self.exit;
        defer response.deinit();
        const result = resultObject(response) orelse return self.internal();

        if (self.json) {
            self.emitResultJson(result);
        } else {
            const pane_id = readString(result, "pane_id") orelse return self.internal();
            self.emitf("new pane {s}\n", .{pane_id});
        }
        return exit_ok;
    }

    fn close(self: *Runner, prefix: []const u8, target: args.Target) u8 {
        const kind: Kind = switch (target) {
            .pane => .pane,
            .tab => .tab,
            .window => .window,
        };
        const resolved = self.resolve(prefix, kind) orelse return self.exit;
        const method: protocol.control.Method = switch (target) {
            .pane => .@"pane.close",
            .tab => .@"tab.close",
            .window => .@"window.close",
        };
        const field = switch (target) {
            .pane => "pane_id",
            .tab => "tab_id",
            .window => "window_id",
        };
        const params = std.fmt.allocPrint(
            self.allocator,
            "{{\"{s}\":\"{s}\",\"expected_revision\":{d}}}",
            .{ field, resolved.id, resolved.revision },
        ) catch return self.internal();
        defer self.allocator.free(params);

        var response = self.request(method, params) orelse return self.exit;
        defer response.deinit();
        const result = resultObject(response) orelse return self.internal();

        if (self.json) {
            self.emitResultJson(result);
        } else {
            self.emitf("closed {s} {s}\n", .{ @tagName(target), resolved.id });
        }
        return exit_ok;
    }

    fn undo(self: *Runner, closed_id: ?[]const u8) u8 {
        const params = if (closed_id) |id|
            std.fmt.allocPrint(self.allocator, "{{\"closed_id\":\"{s}\"}}", .{id}) catch return self.internal()
        else
            self.allocator.dupe(u8, "{}") catch return self.internal();
        defer self.allocator.free(params);

        var response = self.request(.@"pane.undo", params) orelse return self.exit;
        defer response.deinit();
        const result = resultObject(response) orelse return self.internal();

        if (self.json) {
            self.emitResultJson(result);
        } else {
            const restored = readString(result, "restored_id") orelse return self.internal();
            const kind = readString(result, "kind") orelse return self.internal();
            self.emitf("restored {s} {s}\n", .{ kind, restored });
        }
        return exit_ok;
    }

    fn status(self: *Runner) u8 {
        var response = self.request(.@"server.status", "{}") orelse return self.exit;
        defer response.deinit();
        const result = resultObject(response) orelse return self.internal();

        if (self.json) {
            self.emitResultJson(result);
        } else {
            const daemon_id = readString(result, "daemon_id") orelse return self.internal();
            const revision = readU64(result, "revision") orelse return self.internal();
            self.emitf("daemon {s} revision {d}\n", .{ daemon_id, revision });
        }
        return exit_ok;
    }

    fn stop(self: *Runner) u8 {
        var status_reply = self.request(.@"server.status", "{}") orelse return self.exit;
        const result = resultObject(status_reply) orelse {
            status_reply.deinit();
            return self.internal();
        };
        const daemon_id = readString(result, "daemon_id") orelse {
            status_reply.deinit();
            return self.internal();
        };
        const revision = readU64(result, "revision") orelse {
            status_reply.deinit();
            return self.internal();
        };
        const owned = self.allocator.dupe(u8, daemon_id) catch {
            status_reply.deinit();
            return self.internal();
        };
        defer self.allocator.free(owned);
        status_reply.deinit();

        const params = std.fmt.allocPrint(
            self.allocator,
            "{{\"daemon_id\":\"{s}\",\"expected_revision\":{d}}}",
            .{ owned, revision },
        ) catch return self.internal();
        defer self.allocator.free(params);

        var response = self.request(.@"server.stop", params) orelse return self.exit;
        defer response.deinit();
        const stop_result = resultObject(response) orelse return self.internal();
        if (self.json) {
            self.emitResultJson(stop_result);
        } else {
            self.emitf("stopped daemon {s}\n", .{owned});
        }
        return exit_ok;
    }

    fn send(self: *Runner, options: args.SendOptions) u8 {
        const target = self.resolve(options.pane, .pane) orelse return self.exit;

        const value: scripting.Send = if (options.key) |spec| blk: {
            const event = key_mod.parse(spec) catch {
                self.exit = exit_usage;
                self.emitError("invalid key spelling");
                return self.exit;
            };
            break :blk .{ .key = event };
        } else .{ .text = options.text.? };

        const params = scripting.sendParams(self.allocator, &target.id, value) catch return self.internal();
        defer self.allocator.free(params);

        var response = self.request(.@"pane.send", params) orelse return self.exit;
        defer response.deinit();
        const result = resultObject(response) orelse return self.internal();
        if (self.json) self.emitResultJson(result);
        return exit_ok;
    }

    fn read(self: *Runner, options: args.ReadOptions) u8 {
        const target = self.resolve(options.pane, .pane) orelse return self.exit;
        const params = scripting.readParams(self.allocator, &target.id, .{
            .source = options.source,
            .limit_bytes = options.limit_bytes,
        }) catch return self.internal();
        defer self.allocator.free(params);

        var response = self.request(.@"pane.read", params) orelse return self.exit;
        defer response.deinit();
        const result = resultObject(response) orelse return self.internal();
        const decoded = scripting.readResult(result) orelse return self.internal();

        if (self.json) {
            self.emitResultJson(result);
        } else {
            self.emit(decoded.text);
            if (decoded.truncated) self.emitError("the requested text was truncated");
        }
        return exit_ok;
    }

    fn wait(self: *Runner, options: args.WaitOptions) u8 {
        const target = self.resolve(options.pane, .pane) orelse return self.exit;
        const params = scripting.waitParams(self.allocator, &target.id, .{
            .kind = options.kind,
            .text = options.text,
            .timeout_ms = options.timeout_ms,
        }) catch return self.internal();
        defer self.allocator.free(params);

        var response = self.request(.@"pane.wait", params) orelse return self.exit;
        defer response.deinit();
        const result = resultObject(response) orelse return self.internal();
        const decoded = scripting.waitResult(result, options.kind) orelse return self.internal();

        if (self.json) self.emitResultJson(result);
        if (!decoded.matched) {
            self.exit = exit_timeout;
            if (!self.json) self.emitError("wait timed out");
            return self.exit;
        }

        if (!self.json) {
            switch (options.kind) {
                .exit => {
                    const exit_status = decoded.exit orelse return self.internal();
                    self.emitf("{s} {d}\n", .{ @tagName(exit_status.kind), exit_status.code });
                },
                .text => self.emit("matched\n"),
                .prompt => self.emit("prompt\n"),
            }
        }
        return exit_ok;
    }

    fn runHere(self: *Runner, options: args.RunOptions) u8 {
        var outcome = run_local.execute(
            self.allocator,
            self.client,
            options.command,
            options.timeout_ms,
        ) catch |failure| {
            self.reportTransport(failure);
            return self.exit;
        };
        defer outcome.deinit(self.allocator);

        if (self.json) {
            const Payload = struct {
                output: []const u8,
                diagnostic: ?[]const u8 = null,
                exit_code: u8,
                truncated: bool,
                timed_out: bool,
            };
            const text = std.json.Stringify.valueAlloc(self.allocator, Payload{
                .output = outcome.output,
                .diagnostic = outcome.diagnostic,
                .exit_code = outcome.exit_code,
                .truncated = outcome.truncated,
                .timed_out = outcome.timed_out,
            }, .{ .emit_null_optional_fields = false }) catch return self.internal();
            defer self.allocator.free(text);
            self.emit(text);
            self.emit("\n");
        } else {
            self.emit(outcome.output);
            if (outcome.output.len != 0 and outcome.output[outcome.output.len - 1] != '\n') {
                self.emit("\n");
            }
            if (outcome.truncated) self.emitError("output was truncated");
        }
        if (outcome.diagnostic) |text| {
            self.err.print("davinci: {s}\n", .{text}) catch {};
        }
        self.exit = outcome.exit_code;
        return self.exit;
    }

    const Kind = enum { pane, tab, window };

    fn resolve(self: *Runner, prefix: []const u8, kind: Kind) ?Resolved {
        var lower: [32]u8 = undefined;
        for (prefix, 0..) |byte, index| lower[index] = std.ascii.toLower(byte);
        const needle = lower[0..prefix.len];

        var offset: u32 = 0;
        var found: ?IdText = null;
        var ambiguous = false;
        var revision: u64 = 0;

        while (true) {
            const params = self.offsetParams(offset) orelse return null;
            defer self.allocator.free(params);

            var response = self.request(.@"window.list", params) orelse return null;
            defer response.deinit();
            const result = resultObject(response) orelse return null;
            if (offset == 0) revision = readU64(result, "revision") orelse 0;

            const windows = arrayFieldObject(result, "windows") orelse return null;
            for (windows) |window| {
                const window_object = objectOf(window) orelse continue;
                if (kind == .window) {
                    self.matchId(readString(window_object, "window_id"), needle, &found, &ambiguous);
                }
                for (arrayField(window, "tabs") orelse &.{}) |tab| {
                    const tab_object = objectOf(tab) orelse continue;
                    if (kind == .tab) {
                        self.matchId(readString(tab_object, "tab_id"), needle, &found, &ambiguous);
                    }
                    for (arrayField(tab, "panes") orelse &.{}) |pane| {
                        if (kind == .pane) {
                            const pane_object = objectOf(pane) orelse continue;
                            self.matchId(readString(pane_object, "pane_id"), needle, &found, &ambiguous);
                        }
                    }
                }
            }

            const next = result.get("next_offset") orelse break;
            offset = readU32(next) orelse break;
        }

        if (ambiguous) {
            self.exit = exit_usage;
            self.emitError("the ID prefix matches more than one target");
            return null;
        }
        const id = found orelse {
            self.exit = exit_not_found;
            self.emitError("no matching target");
            return null;
        };
        return .{ .id = id, .revision = revision };
    }

    fn matchId(self: *Runner, candidate: ?[]const u8, needle: []const u8, found: *?IdText, ambiguous: *bool) void {
        _ = self;
        const text = candidate orelse return;
        if (text.len != 32 or needle.len > text.len) return;
        for (needle, text[0..needle.len]) |want, have| {
            if (std.ascii.toLower(have) != want) return;
        }
        if (found.*) |existing| {
            if (!std.mem.eql(u8, &existing, text)) ambiguous.* = true;
        } else {
            var id: IdText = undefined;
            @memcpy(&id, text[0..32]);
            found.* = id;
        }
    }

    fn newParams(self: *Runner, options: args.NewOptions, url: ?[]const u8) ?[]u8 {
        const Params = struct {
            title: ?[]const u8 = null,
            tab_title: ?[]const u8 = null,
            pane: ?Pane = null,

            const Pane = struct {
                kind: ?[]const u8 = null,
                cwd: ?[]const u8 = null,
                url: ?[]const u8 = null,
            };
        };

        const pane: ?Params.Pane = if (url) |value|
            .{ .kind = "browser", .url = value }
        else if (options.cwd) |cwd|
            .{ .cwd = cwd }
        else
            null;

        return std.json.Stringify.valueAlloc(self.allocator, Params{
            .title = options.title,
            .tab_title = if (url == null) options.tab_title else null,
            .pane = pane,
        }, .{ .emit_null_optional_fields = false }) catch {
            self.exit = exit_error;
            self.emitError("out of memory");
            return null;
        };
    }

    fn offsetParams(self: *Runner, offset: u32) ?[]u8 {
        if (offset == 0) return self.allocator.dupe(u8, "{}") catch {
            self.exit = exit_error;
            self.emitError("out of memory");
            return null;
        };
        return std.fmt.allocPrint(self.allocator, "{{\"offset\":{d}}}", .{offset}) catch {
            self.exit = exit_error;
            self.emitError("out of memory");
            return null;
        };
    }

    fn request(self: *Runner, method: protocol.control.Method, params: []const u8) ?protocol.control.Response {
        var response = self.client.call(method, params) catch |failure| {
            self.reportTransport(failure);
            return null;
        };
        switch (response.outcome) {
            .result => return response,
            .failure => |failure| {
                const code = failure.code;
                const message = failure.message;
                self.exit = exitForCode(code);
                if (message.len == 0) {
                    self.emitError(@tagName(code orelse .internal));
                } else {
                    self.err.print("davinci: {s}: {s}\n", .{ @tagName(code orelse .internal), message }) catch {};
                }
                response.deinit();
                return null;
            },
        }
    }

    fn reportTransport(self: *Runner, failure: connection.Error) void {
        self.exit = transportExit(failure);
        self.err.print("davinci: {s}\n", .{transportMessage(failure)}) catch {};
    }

    fn internal(self: *Runner) u8 {
        self.exit = exit_error;
        self.emitError("the daemon returned an incomplete result");
        return exit_error;
    }

    fn writeFailed(self: *Runner) u8 {
        self.exit = exit_error;
        return exit_error;
    }

    fn emit(self: *Runner, bytes: []const u8) void {
        self.out.writeAll(bytes) catch {};
    }

    fn emitf(self: *Runner, comptime format: []const u8, values: anytype) void {
        self.out.print(format, values) catch {};
    }

    fn emitError(self: *Runner, text: []const u8) void {
        self.err.print("davinci: {s}\n", .{text}) catch {};
    }

    fn emitResultJson(self: *Runner, result: std.json.ObjectMap) void {
        const text = std.json.Stringify.valueAlloc(self.allocator, std.json.Value{ .object = result }, .{}) catch return;
        defer self.allocator.free(text);
        self.emit(text);
        self.emit("\n");
    }

    fn writeWindow(self: *Runner, window: std.json.Value) !void {
        const window_object = objectOf(window) orelse return error.Incomplete;
        const window_id = readString(window_object, "window_id") orelse return error.Incomplete;
        const title = readString(window_object, "title") orelse "";
        try self.out.print("{s} {s}\n", .{ short(window_id), title });
        for (arrayField(window, "tabs") orelse &.{}) |tab| {
            const tab_object = objectOf(tab) orelse return error.Incomplete;
            const tab_id = readString(tab_object, "tab_id") orelse return error.Incomplete;
            try self.out.print("  {s}\n", .{short(tab_id)});
            for (arrayField(tab, "panes") orelse &.{}) |pane| {
                const pane_object = objectOf(pane) orelse return error.Incomplete;
                const pane_id = readString(pane_object, "pane_id") orelse return error.Incomplete;
                const kind = readString(pane_object, "kind") orelse "terminal";
                try self.out.print("    {s} {s}\n", .{ short(pane_id), kind });
            }
        }
    }
};

fn resultObject(response: protocol.control.Response) ?std.json.ObjectMap {
    return switch (response.outcome) {
        .result => |object| object,
        .failure => null,
    };
}

fn objectOf(value: std.json.Value) ?std.json.ObjectMap {
    return switch (value) {
        .object => |object| object,
        else => null,
    };
}

fn readString(object: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const value = object.get(key) orelse return null;
    if (value != .string) return null;
    return value.string;
}

fn readU64(object: std.json.ObjectMap, key: []const u8) ?u64 {
    return readUnsigned(u64, object.get(key) orelse return null);
}

fn readU32(value: std.json.Value) ?u32 {
    return readUnsigned(u32, value);
}

fn readUnsigned(comptime T: type, value: std.json.Value) ?T {
    if (value != .number_string) return null;
    const token = value.number_string;
    if (token.len == 0) return null;
    for (token) |byte| {
        if (byte < '0' or byte > '9') return null;
    }
    return std.fmt.parseInt(T, token, 10) catch null;
}

fn arrayFieldObject(object: std.json.ObjectMap, key: []const u8) ?[]const std.json.Value {
    const value = object.get(key) orelse return null;
    if (value != .array) return null;
    return value.array.items;
}

fn arrayField(object: std.json.Value, key: []const u8) ?[]const std.json.Value {
    if (object != .object) return null;
    const value = object.object.get(key) orelse return null;
    if (value != .array) return null;
    return value.array.items;
}

fn exitForCode(code: ?protocol.control.ErrorCode) u8 {
    const known = code orelse return exit_error;
    return switch (known) {
        .not_found => exit_not_found,
        .invalid_request, .invalid_params, .unknown_method => exit_usage,
        else => exit_error,
    };
}

/// Run one of the new agent commands before any daemon connection. Each task
/// fills its own file; until then the stub returns `error.NotImplemented` and
/// the command prints a clear message and exits with the error code.
pub fn runStub(
    allocator: std.mem.Allocator,
    command: args.Command,
    out: *std.Io.Writer,
    err: *std.Io.Writer,
    io: std.Io,
) u8 {
    // Process-spawning commands (git, a harness CLI) need the main I/O.
    agent_commands.setRuntimeIo(io);
    agents.setRuntimeIo(io);
    const result: anyerror!void = switch (command) {
        .state => |rest| agent_commands.runState(allocator, rest, out),
        .actions => |rest| agent_commands.runActions(allocator, rest, out),
        .action => |rest| agent_commands.runAction(allocator, rest, out),
        .config => |rest| agent_commands.runConfig(allocator, rest, out),
        .machine => |rest| agent_commands.runMachine(allocator, rest, out),
        .mcp => |rest| mcp.run(allocator, rest, out),
        .agent => |rest| agents.runCommand(allocator, rest, out),
        .worktree => |rest| worktree.runCommand(allocator, rest, out),
        .setup => |rest| setup.run(allocator, rest, out),
        else => return exit_ok,
    };
    const name = switch (command) {
        .state => "state",
        .actions => "actions",
        .action => "action",
        .config => "config",
        .machine => "machine",
        .mcp => "mcp",
        .agent => "agent",
        .worktree => "worktree",
        .setup => "setup",
        else => "command",
    };
    result catch |failure| {
        if (failure == error.CommandFailed) {
            return switch (command) {
                .state, .actions, .action, .config, .machine => agent_commands.lastExitCode(),
                .agent => agents.lastExitCode(),
                .worktree => worktree.lastExitCode(),
                .setup => setup.lastExitCode(),
                else => exit_error,
            };
        }
        switch (failure) {
            error.NotImplemented => err.print("davinci: {s} is not implemented yet\n", .{name}) catch {},
            else => err.print("davinci: {s}: {s}\n", .{ name, @errorName(failure) }) catch {},
        }
        return exit_error;
    };
    return exit_ok;
}

pub fn transportExit(failure: connection.Error) u8 {
    return switch (failure) {
        error.Timeout => exit_timeout,
        else => exit_error,
    };
}

pub fn transportMessage(failure: connection.Error) []const u8 {
    return switch (failure) {
        error.Timeout => "timed out waiting for the daemon",
        error.EndOfStream => "the daemon closed the connection",
        error.Connect => "could not connect to the daemon",
        error.Spawn => "could not start the daemon",
        error.Handshake => "the daemon rejected the handshake",
        error.Protocol => "the daemon sent an invalid reply",
        error.Read => "could not read from the daemon",
        error.Write => "could not write to the daemon",
        error.OutOfMemory => "out of memory",
    };
}

fn short(id: []const u8) []const u8 {
    return id[0..@min(id.len, 8)];
}

fn isFullId(text: []const u8) bool {
    if (text.len != 32) return false;
    for (text) |byte| if (!std.ascii.isHex(byte)) return false;
    return true;
}
