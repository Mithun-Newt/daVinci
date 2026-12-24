//! Command-line parsing for `davinci`. Pure: no I/O and no daemon access.

const std = @import("std");
const protocol = @import("protocol");
const key = @import("key.zig");
const scripting = @import("scripting.zig");

pub const Direction = enum {
    left,
    right,
    up,
    down,

    pub fn fromText(text: []const u8) ?Direction {
        return std.meta.stringToEnum(Direction, text);
    }
};

pub const Target = enum { pane, tab, window };

pub const NewOptions = struct {
    title: ?[]const u8 = null,
    tab_title: ?[]const u8 = null,
    cwd: ?[]const u8 = null,
};

pub const SendOptions = struct {
    pane: []const u8,
    text: ?[]const u8 = null,
    key: ?[]const u8 = null,
};

pub const ReadOptions = struct {
    pane: []const u8,
    source: scripting.Source = .screen,
    limit_bytes: ?u32 = null,
};

pub const WaitOptions = struct {
    pane: []const u8,
    kind: scripting.WaitKind,
    text: ?[]const u8 = null,
    timeout_ms: u32 = scripting.default_wait_timeout_ms,
};

pub const DoctorOptions = struct {
    /// App bundle to inspect. `--app` replaced the old overloading of
    /// `--bundle`, which now names the diagnostic archive.
    app: ?[]const u8 = null,
    diagnostic_bundle: bool = false,
    /// Null means the default `davinci-diagnostics-<seconds>.tar` in the
    /// working directory.
    bundle_path: ?[]const u8 = null,
};

pub const run_default_jobs: u8 = 4;
pub const run_max_targets: u8 = 64;
pub const run_default_timeout_ms: u32 = 10 * 60 * 1000;
pub const run_max_command_bytes: usize = 32 * 1024;

pub const RunOptions = struct {
    /// Comma-separated hosts after `--on`, or the one host from a leading
    /// `--on`. Null with `here` set means this Mac.
    hosts: ?[]const u8 = null,
    command: []const []const u8,
    here: bool = false,
    jobs: u8 = run_default_jobs,
    timeout_ms: u32 = run_default_timeout_ms,
};

pub const Command = union(enum) {
    help,
    help_agents,
    state: []const []const u8,
    actions: []const []const u8,
    action: []const []const u8,
    config: []const []const u8,
    mcp: []const []const u8,
    agent: []const []const u8,
    worktree: []const []const u8,
    setup: []const []const u8,
    machine: []const []const u8,
    new: NewOptions,
    ls,
    attach: struct { pane: []const u8 },
    split: struct { pane: []const u8, direction: Direction },
    close: struct { id: []const u8, target: Target },
    undo: struct { closed_id: ?[]const u8 },
    open: struct { url: []const u8, title: ?[]const u8 = null },
    send: SendOptions,
    read: ReadOptions,
    wait: WaitOptions,
    status,
    stop,
    run: RunOptions,
    doctor: DoctorOptions,
    version,
};

pub const Parsed = struct {
    command: Command,
    json: bool = false,
    /// `--on <host>` runs the same command on a remote machine through the
    /// system SSH client. Nil means this Mac.
    on: ?[]const u8 = null,
};

pub const ParseError = error{
    UnknownCommand,
    UnknownOption,
    MissingValue,
    MissingArgument,
    UnexpectedArgument,
    InvalidDirection,
    InvalidId,
    InvalidUrl,
    InvalidValue,
    MissingWaitCondition,
    MissingTargets,
    MissingCommand,
    InvalidHost,
};

pub fn message(err: ParseError) []const u8 {
    return switch (err) {
        error.UnknownCommand => "unknown command",
        error.UnknownOption => "unknown option",
        error.MissingValue => "option needs a value",
        error.MissingArgument => "missing argument",
        error.UnexpectedArgument => "unexpected argument",
        error.InvalidDirection => "direction must be left, right, up or down",
        error.InvalidId => "an ID is 1 to 32 hexadecimal digits",
        error.InvalidUrl => "invalid URL",
        error.InvalidValue => "value is invalid for this option",
        error.MissingWaitCondition => "wait needs --exit, --text or --prompt",
        error.MissingTargets => "run needs --on <hosts> or --here",
        error.MissingCommand => "run needs -- followed by a command",
        error.InvalidHost => "host must be user@host without options, spaces or control characters",
    };
}

/// `args` includes argv[0].
pub fn parse(args: []const []const u8) ParseError!Parsed {
    var json = false;
    var on: ?[]const u8 = null;
    var index: usize = if (args.len == 0) 0 else 1;

    var name: ?[]const u8 = null;
    while (index < args.len) : (index += 1) {
        const token = args[index];
        if (std.mem.eql(u8, token, "--json")) {
            json = true;
            continue;
        }
        if (std.mem.eql(u8, token, "--on")) {
            if (on != null) return error.InvalidValue;
            if (index + 1 >= args.len) return error.MissingValue;
            index += 1;
            on = args[index];
            try validHost(on.?);
            continue;
        }
        if (std.mem.eql(u8, token, "--help") or std.mem.eql(u8, token, "-h") or std.mem.eql(u8, token, "help")) {
            if (std.mem.eql(u8, token, "help") and index + 1 < args.len and
                std.mem.eql(u8, args[index + 1], "agents"))
            {
                return .{ .command = .help_agents, .json = json, .on = on };
            }
            return .{ .command = .help, .json = json, .on = on };
        }
        if (std.mem.startsWith(u8, token, "-")) return error.UnknownOption;
        name = token;
        index += 1;
        break;
    }

    const command = name orelse return .{ .command = .help, .json = json, .on = on };
    var cursor: Cursor = .{ .args = args, .index = index };

    if (std.mem.eql(u8, command, "state")) {
        return .{ .command = .{ .state = cursor.rest() }, .json = json, .on = on };
    }
    if (std.mem.eql(u8, command, "actions")) {
        return .{ .command = .{ .actions = cursor.rest() }, .json = json, .on = on };
    }
    if (std.mem.eql(u8, command, "action")) {
        return .{ .command = .{ .action = cursor.rest() }, .json = json, .on = on };
    }
    if (std.mem.eql(u8, command, "config")) {
        return .{ .command = .{ .config = cursor.rest() }, .json = json, .on = on };
    }
    if (std.mem.eql(u8, command, "mcp")) {
        return .{ .command = .{ .mcp = cursor.rest() }, .json = json, .on = on };
    }
    if (std.mem.eql(u8, command, "agent")) {
        return .{ .command = .{ .agent = cursor.rest() }, .json = json, .on = on };
    }
    if (std.mem.eql(u8, command, "worktree")) {
        return .{ .command = .{ .worktree = cursor.rest() }, .json = json, .on = on };
    }
    if (std.mem.eql(u8, command, "setup")) {
        return .{ .command = .{ .setup = cursor.rest() }, .json = json, .on = on };
    }
    if (std.mem.eql(u8, command, "machine")) {
        return .{ .command = .{ .machine = cursor.rest() }, .json = json, .on = on };
    }

    if (std.mem.eql(u8, command, "new")) {
        var options: NewOptions = .{};
        while (cursor.next()) |token| {
            if (std.mem.eql(u8, token, "--json")) {
                json = true;
            } else if (std.mem.eql(u8, token, "--title")) {
                options.title = try cursor.value();
            } else if (std.mem.eql(u8, token, "--tab-title")) {
                options.tab_title = try cursor.value();
            } else if (std.mem.eql(u8, token, "--cwd")) {
                options.cwd = try cursor.value();
            } else return error.UnknownOption;
        }
        if (options.title) |title| try validText(title, protocol.limits.title_max);
        if (options.tab_title) |title| try validText(title, protocol.limits.title_max);
        if (options.cwd) |cwd| try validText(cwd, protocol.limits.path_max);
        return .{ .command = .{ .new = options }, .json = json, .on = on };
    }

    if (std.mem.eql(u8, command, "ls")) {
        try onlyJson(&cursor, &json);
        return .{ .command = .ls, .json = json, .on = on };
    }

    if (std.mem.eql(u8, command, "status")) {
        try onlyJson(&cursor, &json);
        return .{ .command = .status, .json = json, .on = on };
    }

    if (std.mem.eql(u8, command, "stop")) {
        try onlyJson(&cursor, &json);
        return .{ .command = .stop, .json = json, .on = on };
    }

    if (std.mem.eql(u8, command, "run")) {
        var hosts: ?[]const u8 = null;
        var here = false;
        var jobs: u8 = run_default_jobs;
        var timeout: u32 = run_default_timeout_ms;
        var command_tokens: ?[]const []const u8 = null;
        while (cursor.next()) |token| {
            if (std.mem.eql(u8, token, "--")) {
                command_tokens = cursor.rest();
                break;
            } else if (std.mem.eql(u8, token, "--json")) {
                json = true;
            } else if (std.mem.eql(u8, token, "--here")) {
                if (here) return error.InvalidValue;
                here = true;
            } else if (std.mem.eql(u8, token, "--on")) {
                if (hosts != null) return error.InvalidValue;
                hosts = try cursor.value();
                try validHostList(hosts.?);
            } else if (std.mem.eql(u8, token, "--jobs")) {
                jobs = try parseU8(try cursor.value());
                if (jobs == 0 or jobs > run_max_targets) return error.InvalidValue;
            } else if (std.mem.eql(u8, token, "--timeout")) {
                timeout = try parseU32(try cursor.value());
            } else if (std.mem.startsWith(u8, token, "-")) {
                return error.UnknownOption;
            } else return error.UnknownOption;
        }
        const tokens = command_tokens orelse return error.MissingCommand;
        if (tokens.len == 0) return error.MissingCommand;
        try validCommand(tokens);

        if (here and hosts != null) return error.InvalidValue;
        if (hosts != null and on != null) return error.InvalidValue;
        if (!here and hosts == null) {
            if (on) |global| {
                try validHostList(global);
                hosts = global;
            } else return error.MissingTargets;
        }
        return .{
            .command = .{ .run = .{
                .hosts = hosts,
                .command = tokens,
                .here = here,
                .jobs = jobs,
                .timeout_ms = timeout,
            } },
            .json = json,
            .on = null,
        };
    }

    if (std.mem.eql(u8, command, "doctor")) {
        var options: DoctorOptions = .{};
        while (cursor.next()) |token| {
            if (std.mem.eql(u8, token, "--json")) {
                json = true;
            } else if (std.mem.eql(u8, token, "--app")) {
                options.app = try cursor.value();
            } else if (std.mem.eql(u8, token, "--bundle")) {
                options.diagnostic_bundle = true;
                // The path is optional so `davinci doctor --bundle` alone
                // writes the default file. A following option is not a path.
                if (cursor.peek()) |next| {
                    if (next.len != 0 and next[0] != '-') options.bundle_path = cursor.next().?;
                }
            } else return error.UnknownOption;
        }
        if (options.app) |app| try validText(app, protocol.limits.path_max);
        if (options.bundle_path) |path| try validText(path, protocol.limits.path_max);
        return .{ .command = .{ .doctor = options }, .json = json, .on = on };
    }

    if (std.mem.eql(u8, command, "version")) {
        try onlyJson(&cursor, &json);
        return .{ .command = .version, .json = json, .on = on };
    }

    if (std.mem.eql(u8, command, "attach")) {
        var pane: ?[]const u8 = null;
        while (cursor.next()) |token| {
            if (std.mem.eql(u8, token, "--json")) {
                json = true;
            } else if (std.mem.startsWith(u8, token, "-")) {
                return error.UnknownOption;
            } else if (pane == null) {
                pane = token;
            } else return error.UnexpectedArgument;
        }
        const target = pane orelse return error.MissingArgument;
        try validIdPrefix(target);
        return .{ .command = .{ .attach = .{ .pane = target } }, .json = json, .on = on };
    }

    if (std.mem.eql(u8, command, "split")) {
        var pane: ?[]const u8 = null;
        var direction: Direction = .right;
        var saw_direction = false;
        while (cursor.next()) |token| {
            if (std.mem.eql(u8, token, "--json")) {
                json = true;
            } else if (std.mem.eql(u8, token, "--left")) {
                direction = .left;
                saw_direction = true;
            } else if (std.mem.eql(u8, token, "--right")) {
                direction = .right;
                saw_direction = true;
            } else if (std.mem.eql(u8, token, "--up")) {
                direction = .up;
                saw_direction = true;
            } else if (std.mem.eql(u8, token, "--down")) {
                direction = .down;
                saw_direction = true;
            } else if (std.mem.startsWith(u8, token, "-")) {
                return error.UnknownOption;
            } else if (pane == null) {
                pane = token;
            } else if (!saw_direction) {
                direction = Direction.fromText(token) orelse return error.InvalidDirection;
                saw_direction = true;
            } else return error.UnexpectedArgument;
        }
        const target = pane orelse return error.MissingArgument;
        try validIdPrefix(target);
        return .{ .command = .{ .split = .{ .pane = target, .direction = direction } }, .json = json, .on = on };
    }

    if (std.mem.eql(u8, command, "close")) {
        var id: ?[]const u8 = null;
        var target: Target = .pane;
        var saw_target = false;
        while (cursor.next()) |token| {
            if (std.mem.eql(u8, token, "--json")) {
                json = true;
            } else if (std.mem.eql(u8, token, "--pane") or
                std.mem.eql(u8, token, "--tab") or
                std.mem.eql(u8, token, "--window"))
            {
                const next: Target = if (token[2] == 'p') .pane else if (token[2] == 't') .tab else .window;
                if (saw_target and target != next) return error.InvalidValue;
                target = next;
                saw_target = true;
            } else if (std.mem.startsWith(u8, token, "-")) {
                return error.UnknownOption;
            } else if (id == null) {
                id = token;
            } else return error.UnexpectedArgument;
        }
        const value = id orelse return error.MissingArgument;
        try validIdPrefix(value);
        return .{ .command = .{ .close = .{ .id = value, .target = target } }, .json = json, .on = on };
    }

    if (std.mem.eql(u8, command, "undo")) {
        var closed_id: ?[]const u8 = null;
        while (cursor.next()) |token| {
            if (std.mem.eql(u8, token, "--json")) {
                json = true;
            } else if (std.mem.startsWith(u8, token, "-")) {
                return error.UnknownOption;
            } else if (closed_id == null) {
                closed_id = token;
            } else return error.UnexpectedArgument;
        }
        if (closed_id) |id| {
            if (id.len != 32) return error.InvalidId;
            try validIdPrefix(id);
        }
        return .{ .command = .{ .undo = .{ .closed_id = closed_id } }, .json = json, .on = on };
    }

    if (std.mem.eql(u8, command, "open")) {
        var url: ?[]const u8 = null;
        var title: ?[]const u8 = null;
        while (cursor.next()) |token| {
            if (std.mem.eql(u8, token, "--json")) {
                json = true;
            } else if (std.mem.eql(u8, token, "--title")) {
                title = try cursor.value();
            } else if (std.mem.startsWith(u8, token, "-")) {
                return error.UnknownOption;
            } else if (url == null) {
                url = token;
            } else return error.UnexpectedArgument;
        }
        const value = url orelse return error.MissingArgument;
        try validText(value, protocol.limits.url_max);
        if (value.len == 0 or std.mem.indexOf(u8, value, "://") == null and value[0] != '/')
            return error.InvalidUrl;
        if (title) |text| try validText(text, protocol.limits.title_max);
        return .{ .command = .{ .open = .{ .url = value, .title = title } }, .json = json, .on = on };
    }

    if (std.mem.eql(u8, command, "send")) {
        var pane: ?[]const u8 = null;
        var text: ?[]const u8 = null;
        var key_spec: ?[]const u8 = null;
        while (cursor.next()) |token| {
            if (std.mem.eql(u8, token, "--json")) {
                json = true;
            } else if (std.mem.eql(u8, token, "--key")) {
                key_spec = try cursor.value();
            } else if (std.mem.eql(u8, token, "--text")) {
                text = try cursor.value();
            } else if (std.mem.startsWith(u8, token, "-")) {
                return error.UnknownOption;
            } else if (pane == null) {
                pane = token;
            } else if (text == null and key_spec == null) {
                text = token;
            } else return error.UnexpectedArgument;
        }
        const target = pane orelse return error.MissingArgument;
        try validIdPrefix(target);
        if ((text == null) == (key_spec == null)) return error.InvalidValue;
        if (text) |value| try validText(value, protocol.limits.control_json_max);
        if (key_spec) |value| {
            _ = key.parse(value) catch return error.InvalidValue;
        }
        return .{ .command = .{ .send = .{ .pane = target, .text = text, .key = key_spec } }, .json = json, .on = on };
    }

    if (std.mem.eql(u8, command, "read")) {
        var pane: ?[]const u8 = null;
        var source: scripting.Source = .screen;
        var saw_source = false;
        var limit: ?u32 = null;
        while (cursor.next()) |token| {
            if (std.mem.eql(u8, token, "--json")) {
                json = true;
            } else if (std.mem.eql(u8, token, "--screen") or std.mem.eql(u8, token, "--history")) {
                const next: scripting.Source = if (std.mem.eql(u8, token, "--screen")) .screen else .history;
                if (saw_source and source != next) return error.InvalidValue;
                source = next;
                saw_source = true;
            } else if (std.mem.eql(u8, token, "--limit")) {
                limit = try parseU32(try cursor.value());
            } else if (std.mem.startsWith(u8, token, "-")) {
                return error.UnknownOption;
            } else if (pane == null) {
                pane = token;
            } else return error.UnexpectedArgument;
        }
        const target = pane orelse return error.MissingArgument;
        try validIdPrefix(target);
        return .{ .command = .{ .read = .{
            .pane = target,
            .source = source,
            .limit_bytes = limit,
        } }, .json = json, .on = on };
    }

    if (std.mem.eql(u8, command, "wait")) {
        var pane: ?[]const u8 = null;
        var kind: ?scripting.WaitKind = null;
        var text: ?[]const u8 = null;
        var timeout: u32 = scripting.default_wait_timeout_ms;
        while (cursor.next()) |token| {
            if (std.mem.eql(u8, token, "--json")) {
                json = true;
            } else if (std.mem.eql(u8, token, "--exit") or std.mem.eql(u8, token, "--prompt")) {
                const next: scripting.WaitKind = if (std.mem.eql(u8, token, "--exit")) .exit else .prompt;
                if (kind != null and kind.? != next) return error.InvalidValue;
                kind = next;
            } else if (std.mem.eql(u8, token, "--text")) {
                if (kind != null and kind.? != .text) return error.InvalidValue;
                kind = .text;
                text = try cursor.value();
            } else if (std.mem.eql(u8, token, "--timeout")) {
                timeout = try parseU32(try cursor.value());
            } else if (std.mem.startsWith(u8, token, "-")) {
                return error.UnknownOption;
            } else if (pane == null) {
                pane = token;
            } else return error.UnexpectedArgument;
        }
        const target = pane orelse return error.MissingArgument;
        try validIdPrefix(target);
        const wait_kind = kind orelse return error.MissingWaitCondition;
        if (wait_kind == .text and (text == null or text.?.len == 0)) return error.InvalidValue;
        return .{ .command = .{ .wait = .{
            .pane = target,
            .kind = wait_kind,
            .text = text,
            .timeout_ms = timeout,
        } }, .json = json, .on = on };
    }

    return error.UnknownCommand;
}

const Cursor = struct {
    args: []const []const u8,
    index: usize,

    fn peek(self: *Cursor) ?[]const u8 {
        if (self.index >= self.args.len) return null;
        return self.args[self.index];
    }

    fn next(self: *Cursor) ?[]const u8 {
        if (self.index >= self.args.len) return null;
        defer self.index += 1;
        return self.args[self.index];
    }

    fn value(self: *Cursor) ParseError![]const u8 {
        return self.next() orelse error.MissingValue;
    }

    /// Take every remaining token, leaving the cursor at the end.
    fn rest(self: *Cursor) []const []const u8 {
        const remaining = self.args[self.index..];
        self.index = self.args.len;
        return remaining;
    }
};

fn onlyJson(cursor: *Cursor, json: *bool) ParseError!void {
    while (cursor.next()) |token| {
        if (std.mem.eql(u8, token, "--json")) {
            json.* = true;
        } else if (std.mem.startsWith(u8, token, "-")) {
            return error.UnknownOption;
        } else return error.UnexpectedArgument;
    }
}

fn validHost(text: []const u8) ParseError!void {
    if (text.len == 0 or text.len > 255) return error.InvalidHost;
    if (text[0] == '-') return error.InvalidHost;
    if (std.mem.indexOfScalar(u8, text, '/') != null) return error.InvalidHost;
    for (text) |byte| {
        if (byte <= 0x20 or byte == 0x7f) return error.InvalidHost;
    }
    const at = std.mem.lastIndexOfScalar(u8, text, '@');
    const address = if (at) |index| text[index + 1 ..] else text;
    if (address.len == 0) return error.InvalidHost;
    if (at) |index| {
        if (index == 0 or index + 1 == text.len) return error.InvalidHost;
    }
}

fn validHostList(text: []const u8) ParseError!void {
    var count: usize = 0;
    var start: usize = 0;
    while (true) {
        const comma = std.mem.indexOfScalarPos(u8, text, start, ',');
        const end = comma orelse text.len;
        const host = text[start..end];
        if (host.len == 0) return error.InvalidHost;
        try validHost(host);
        count += 1;
        if (count > run_max_targets) return error.InvalidValue;
        if (comma) |index| {
            start = index + 1;
        } else break;
    }
}

fn validCommand(tokens: []const []const u8) ParseError!void {
    var total: usize = 0;
    for (tokens) |token| {
        if (std.mem.indexOfScalar(u8, token, 0) != null) return error.InvalidValue;
        total += token.len;
        if (total > run_max_command_bytes) return error.InvalidValue;
    }
}

fn parseU8(text: []const u8) ParseError!u8 {
    if (text.len == 0) return error.InvalidValue;
    return std.fmt.parseInt(u8, text, 10) catch error.InvalidValue;
}

fn validText(text: []const u8, max: usize) ParseError!void {
    if (text.len > max or std.mem.indexOfScalar(u8, text, 0) != null) return error.InvalidValue;
}

fn parseU32(text: []const u8) ParseError!u32 {
    if (text.len == 0) return error.InvalidValue;
    return std.fmt.parseInt(u32, text, 10) catch error.InvalidValue;
}

fn validIdPrefix(text: []const u8) ParseError!void {
    if (text.len == 0 or text.len > 32) return error.InvalidId;
    for (text) |byte| {
        if (!std.ascii.isHex(byte)) return error.InvalidId;
    }
}

const testing = std.testing;

fn parseArgs(comptime args: []const []const u8) ParseError!Parsed {
    return parse(args);
}

test "bare invocation and help" {
    try testing.expect((try parseArgs(&.{"davinci"})).command == .help);
    try testing.expect((try parseArgs(&.{ "davinci", "help" })).command == .help);
    try testing.expect((try parseArgs(&.{ "davinci", "--help" })).command == .help);
    try testing.expect((try parseArgs(&.{ "davinci", "-h" })).command == .help);
}

test "json is accepted before and after the command" {
    const before = try parseArgs(&.{ "davinci", "--json", "ls" });
    try testing.expect(before.json);
    const after = try parseArgs(&.{ "davinci", "ls", "--json" });
    try testing.expect(after.json);
    try testing.expect(after.command == .ls);
}

test "new parses optional values" {
    const parsed = try parseArgs(&.{ "davinci", "new", "--title", "work", "--tab-title", "shell", "--cwd", "/tmp", "--json" });
    try testing.expect(parsed.json);
    try testing.expectEqualStrings("work", parsed.command.new.title.?);
    try testing.expectEqualStrings("shell", parsed.command.new.tab_title.?);
    try testing.expectEqualStrings("/tmp", parsed.command.new.cwd.?);
}

test "split accepts a positional or flag direction" {
    const positional = try parseArgs(&.{ "davinci", "split", "abc", "down" });
    try testing.expectEqual(Direction.down, positional.command.split.direction);
    const flag = try parseArgs(&.{ "davinci", "split", "--up", "abc" });
    try testing.expectEqual(Direction.up, flag.command.split.direction);
    try testing.expectEqualStrings("abc", flag.command.split.pane);
    const default = try parseArgs(&.{ "davinci", "split", "abc" });
    try testing.expectEqual(Direction.right, default.command.split.direction);
}

test "close target defaults to pane and conflict is a usage error" {
    const pane = try parseArgs(&.{ "davinci", "close", "abc" });
    try testing.expectEqual(Target.pane, pane.command.close.target);
    const window = try parseArgs(&.{ "davinci", "close", "--window", "abc" });
    try testing.expectEqual(Target.window, window.command.close.target);
    try testing.expectError(error.InvalidValue, parseArgs(&.{ "davinci", "close", "--tab", "--window", "abc" }));
}

test "undo accepts no id or one full id" {
    const none = try parseArgs(&.{ "davinci", "undo" });
    try testing.expect(none.command.undo.closed_id == null);
    const full = "00000000000000000000000000000001";
    const one = try parseArgs(&.{ "davinci", "undo", full });
    try testing.expectEqualStrings(full, one.command.undo.closed_id.?);
    try testing.expectError(error.InvalidId, parseArgs(&.{ "davinci", "undo", "abc" }));
}

test "doctor selects an app and an optional diagnostic archive" {
    const default = try parseArgs(&.{ "davinci", "doctor" });
    try testing.expect(default.command.doctor.app == null);
    try testing.expect(!default.command.doctor.diagnostic_bundle);

    const app = try parseArgs(&.{ "davinci", "doctor", "--app", "/Applications/daVinci.app", "--json" });
    try testing.expectEqualStrings("/Applications/daVinci.app", app.command.doctor.app.?);
    try testing.expect(app.json);

    const bundle = try parseArgs(&.{ "davinci", "doctor", "--bundle", "--json" });
    try testing.expect(bundle.command.doctor.diagnostic_bundle);
    try testing.expect(bundle.command.doctor.bundle_path == null);
    try testing.expect(bundle.json);

    const path = try parseArgs(&.{ "davinci", "doctor", "--bundle", "/tmp/bundle.tar" });
    try testing.expectEqualStrings("/tmp/bundle.tar", path.command.doctor.bundle_path.?);
    try testing.expect(path.command.doctor.diagnostic_bundle);

    try testing.expectError(error.UnknownOption, parseArgs(&.{ "davinci", "doctor", "--wat" }));
    try testing.expectError(error.MissingValue, parseArgs(&.{ "davinci", "doctor", "--app" }));
}

test "version accepts json and nothing else" {
    try testing.expect((try parseArgs(&.{ "davinci", "version" })).command == .version);
    try testing.expect((try parseArgs(&.{ "davinci", "version", "--json" })).json);
    try testing.expectError(error.UnexpectedArgument, parseArgs(&.{ "davinci", "version", "extra" }));
    try testing.expectError(error.UnknownOption, parseArgs(&.{ "davinci", "version", "--wat" }));
}

test "on selects a remote host before the command" {
    const remote = try parseArgs(&.{ "davinci", "--on", "you@mac.local", "ls", "--json" });
    try testing.expectEqualStrings("you@mac.local", remote.on.?);
    try testing.expect(remote.json);
    try testing.expect(remote.command == .ls);

    const beforeJson = try parseArgs(&.{ "davinci", "--json", "--on", "mac", "status" });
    try testing.expectEqualStrings("mac", beforeJson.on.?);
    try testing.expect(beforeJson.command == .status);

    const local = try parseArgs(&.{ "davinci", "ls" });
    try testing.expect(local.on == null);

    try testing.expectError(error.MissingValue, parseArgs(&.{ "davinci", "--on" }));
    try testing.expectError(error.InvalidHost, parseArgs(&.{ "davinci", "--on", "-oProxyCommand=x", "ls" }));
    try testing.expectError(error.InvalidHost, parseArgs(&.{ "davinci", "--on", "user@host name", "ls" }));
    try testing.expectError(error.InvalidValue, parseArgs(&.{ "davinci", "--on", "a", "--on", "b", "ls" }));
}

test "usage failures" {
    try testing.expectError(error.UnknownCommand, parseArgs(&.{ "davinci", "wat" }));
    try testing.expectError(error.UnknownOption, parseArgs(&.{ "davinci", "ls", "--wat" }));
    try testing.expectError(error.MissingArgument, parseArgs(&.{ "davinci", "attach" }));
    try testing.expectError(error.MissingValue, parseArgs(&.{ "davinci", "new", "--title" }));
    try testing.expectError(error.UnexpectedArgument, parseArgs(&.{ "davinci", "status", "extra" }));
    try testing.expectError(error.InvalidId, parseArgs(&.{ "davinci", "attach", "zz" }));
    try testing.expectError(error.InvalidDirection, parseArgs(&.{ "davinci", "split", "abc", "sideways" }));
    try testing.expectError(error.InvalidUrl, parseArgs(&.{ "davinci", "open", "" }));
    try testing.expectError(error.MissingArgument, parseArgs(&.{ "davinci", "open" }));
}

test "send parses literal text or a key, never both" {
    const text = try parseArgs(&.{ "davinci", "send", "abcd", "echo hi", "--json" });
    try testing.expect(text.json);
    try testing.expectEqualStrings("abcd", text.command.send.pane);
    try testing.expectEqualStrings("echo hi", text.command.send.text.?);
    try testing.expect(text.command.send.key == null);

    const chord = try parseArgs(&.{ "davinci", "send", "--key", "C-c", "abcd" });
    try testing.expectEqualStrings("C-c", chord.command.send.key.?);
    try testing.expect(chord.command.send.text == null);

    const named = try parseArgs(&.{ "davinci", "send", "--text", "x", "abcd" });
    try testing.expectEqualStrings("x", named.command.send.text.?);

    try testing.expectError(error.InvalidValue, parseArgs(&.{ "davinci", "send", "abcd" }));
    try testing.expectError(error.InvalidValue, parseArgs(&.{ "davinci", "send", "abcd", "x", "--key", "Enter" }));
    try testing.expectError(error.InvalidValue, parseArgs(&.{ "davinci", "send", "abcd", "--key", "NotAKey" }));
    try testing.expectError(error.MissingArgument, parseArgs(&.{ "davinci", "send", "--key", "Enter" }));
}

test "read selects a source and byte limit" {
    const screen = try parseArgs(&.{ "davinci", "read", "abcd" });
    try testing.expectEqual(scripting.Source.screen, screen.command.read.source);
    try testing.expect(screen.command.read.limit_bytes == null);

    const history = try parseArgs(&.{ "davinci", "read", "abcd", "--history", "--limit", "8" });
    try testing.expectEqual(scripting.Source.history, history.command.read.source);
    try testing.expectEqual(@as(u32, 8), history.command.read.limit_bytes.?);

    try testing.expectError(error.InvalidValue, parseArgs(&.{ "davinci", "read", "abcd", "--screen", "--history" }));
    try testing.expectError(error.InvalidValue, parseArgs(&.{ "davinci", "read", "abcd", "--limit", "x" }));
    try testing.expectError(error.MissingArgument, parseArgs(&.{ "davinci", "read", "--history" }));
}

test "wait needs exactly one condition and parses a timeout" {
    const exit = try parseArgs(&.{ "davinci", "wait", "abcd", "--exit", "--timeout", "250" });
    try testing.expectEqual(scripting.WaitKind.exit, exit.command.wait.kind);
    try testing.expectEqual(@as(u32, 250), exit.command.wait.timeout_ms);
    try testing.expect(exit.command.wait.text == null);

    const text = try parseArgs(&.{ "davinci", "wait", "abcd", "--text", "ready" });
    try testing.expectEqual(scripting.WaitKind.text, text.command.wait.kind);
    try testing.expectEqualStrings("ready", text.command.wait.text.?);

    const prompt = try parseArgs(&.{ "davinci", "wait", "--prompt", "abcd" });
    try testing.expectEqual(scripting.WaitKind.prompt, prompt.command.wait.kind);

    try testing.expectError(error.MissingWaitCondition, parseArgs(&.{ "davinci", "wait", "abcd" }));
    try testing.expectError(error.InvalidValue, parseArgs(&.{ "davinci", "wait", "abcd", "--exit", "--prompt" }));
    try testing.expectError(error.InvalidValue, parseArgs(&.{ "davinci", "wait", "abcd", "--text", "" }));
    try testing.expectError(error.InvalidValue, parseArgs(&.{ "davinci", "wait", "abcd", "--timeout", "x", "--exit" }));
}

test "run needs explicit targets and a command after --" {
    const parsed = try parseArgs(&.{ "davinci", "run", "--on", "a,you@b,c", "--", "make", "test" });
    try testing.expectEqualStrings("a,you@b,c", parsed.command.run.hosts.?);
    try testing.expect(!parsed.command.run.here);
    try testing.expectEqual(@as(usize, 2), parsed.command.run.command.len);
    try testing.expectEqualStrings("make", parsed.command.run.command[0]);
    try testing.expectEqual(@as(u8, run_default_jobs), parsed.command.run.jobs);
    try testing.expectEqual(@as(u32, run_default_timeout_ms), parsed.command.run.timeout_ms);

    const here = try parseArgs(&.{ "davinci", "run", "--here", "--jobs", "2", "--timeout", "500", "--", "echo", "hi" });
    try testing.expect(here.command.run.here);
    try testing.expect(here.command.run.hosts == null);
    try testing.expectEqual(@as(u8, 2), here.command.run.jobs);
    try testing.expectEqual(@as(u32, 500), here.command.run.timeout_ms);

    const leading = try parseArgs(&.{ "davinci", "--on", "a,b", "run", "--", "true" });
    try testing.expectEqualStrings("a,b", leading.command.run.hosts.?);
    try testing.expect(leading.on == null);

    try testing.expectError(error.MissingTargets, parseArgs(&.{ "davinci", "run", "--", "true" }));
    try testing.expectError(error.MissingCommand, parseArgs(&.{ "davinci", "run", "--on", "a" }));
    try testing.expectError(error.MissingCommand, parseArgs(&.{ "davinci", "run", "--on", "a", "--" }));
    try testing.expectError(error.InvalidHost, parseArgs(&.{ "davinci", "run", "--on", "a,,b", "--", "true" }));
    try testing.expectError(error.InvalidValue, parseArgs(&.{ "davinci", "run", "--on", "a", "--here", "--", "true" }));
    try testing.expectError(error.InvalidValue, parseArgs(&.{ "davinci", "--on", "a", "run", "--on", "b", "--", "true" }));
    try testing.expectError(error.InvalidValue, parseArgs(&.{ "davinci", "run", "--on", "a", "--jobs", "0", "--", "true" }));
    try testing.expectError(error.InvalidValue, parseArgs(&.{ "davinci", "run", "--on", "a", "--jobs", "65", "--", "true" }));
    try testing.expectError(error.UnknownOption, parseArgs(&.{ "davinci", "run", "--on", "a", "echo", "hi" }));
}
