//! Field schemas for the negotiated v0 methods in docs/protocol.md.

const std = @import("std");
const limits = @import("limits.zig");

pub const Value = std.json.Value;
pub const Object = std.json.ObjectMap;
pub const WaitKind = enum { exit, text, prompt };

/// Attach-time opt-in. An absent object is a legacy attach: no credit.
pub const SubscriptionOptions = struct {
    initial_window_bytes: u32 = limits.remote_output_window_max,
    screen_only: bool = false,
    /// Snapshot chunks may arrive gzip-compressed. The flag on each
    /// `SNAPSHOT_BEGIN` says whether a particular transfer is compressed.
    compression: bool = false,
};

/// Reads valid subscription options, or null when a field has the wrong type
/// or a window is outside the contract's range.
pub fn readSubscriptionOptions(object: Object) ?SubscriptionOptions {
    if (!fields(object, &.{
        optional("initial_window_bytes", .window_bytes),
        optional("screen_only", .boolean),
        optional("compression", .boolean),
    })) return null;
    return .{
        .initial_window_bytes = if (object.get("initial_window_bytes")) |value|
            readInt(u32, value).?
        else
            limits.remote_output_window_max,
        .screen_only = if (object.get("screen_only")) |value| value.bool else false,
        .compression = if (object.get("compression")) |value| value.bool else false,
    };
}

pub const Method = enum {
    @"server.status",
    @"theme.set",
    @"window.list",
    @"window.create",
    @"window.rename",
    @"window.close",
    @"tab.create",
    @"tab.close",
    @"tab.move",
    @"pane.create",
    @"pane.split",
    @"pane.close",
    @"pane.focus",
    @"pane.undo",
    @"pane.resize",
    @"pane.read",
    @"pane.info",
    @"pane.send",
    @"pane.wait",
    @"pane.attach",
    @"pane.detach",
    @"browser.navigate",
    @"server.stop",
};

pub fn validParams(method: Method, params: Object) bool {
    return switch (method) {
        .@"server.status" => true,
        .@"theme.set" => validThemeParams(params),
        .@"window.list" => fields(params, &.{optional("offset", .uint32)}),
        .@"window.create" => fields(params, &.{ optional("title", .title), optional("tab_title", .title), new_pane }),
        .@"window.rename" => fields(params, &.{ window_id, required("title", .title) }),
        .@"window.close" => fields(params, &.{ window_id, expected_revision }),
        .@"tab.create" => fields(params, &.{ window_id, optional("index", .uint32), optional("title", .title), new_pane }),
        .@"tab.close" => fields(params, &.{ tab_id, expected_revision }),
        .@"tab.move" => fields(params, &.{ tab_id, window_id, required("index", .uint32), expected_revision }),
        .@"pane.create" => fields(params, &.{ window_id, new_pane }),
        .@"pane.split" => fields(params, &.{ pane_id, required("direction", .direction), optional("new_pane", .new_pane) }),
        .@"pane.close" => fields(params, &.{ pane_id, expected_revision }),
        .@"pane.focus" => fields(params, &.{pane_id}),
        .@"pane.undo" => fields(params, &.{optional("closed_id", .id)}),
        .@"pane.resize" => fields(params, &.{ pane_id, required("view_size", .view_size) }),
        .@"pane.attach" => fields(params, &.{ pane_id, required("view_size", .view_size), optional("subscription", .subscription_options) }),
        .@"pane.read" => fields(params, &.{ pane_id, required("source", .read_source), optional("limit_bytes", .uint32) }),
        .@"pane.info" => fields(params, &.{pane_id}),
        .@"pane.send" => fields(params, &.{ pane_id, optional("text", .text), optional("key", .key) }) and
            ((params.get("text") != null) != (params.get("key") != null)),
        .@"pane.wait" => validWaitParams(params),
        .@"pane.detach" => fields(params, &.{stream_id}),
        .@"browser.navigate" => fields(params, &.{ pane_id, required("url", .url) }),
        .@"server.stop" => fields(params, &.{ daemon_id, expected_revision }),
    };
}

pub fn validResult(method: Method, result: Object, wait_kind: ?WaitKind) bool {
    return switch (method) {
        .@"server.status" => fields(result, &.{ daemon_id, revision }),
        .@"theme.set" => true,
        .@"window.list" => validWindowPage(result),
        .@"window.create" => fields(result, &.{ window_id, tab_id, pane_id, revision }),
        .@"window.rename", .@"window.close", .@"tab.close", .@"tab.move", .@"pane.close", .@"pane.focus", .@"browser.navigate" => fields(result, &.{revision}),
        .@"tab.create", .@"pane.create" => fields(result, &.{ tab_id, pane_id, revision }),
        .@"pane.split" => fields(result, &.{ pane_id, revision }),
        .@"pane.undo" => fields(result, &.{ required("restored_id", .id), required("kind", .close_kind), revision }),
        .@"pane.resize", .@"pane.send", .@"pane.detach", .@"server.stop" => true,
        .@"pane.read" => fields(result, &.{ required("text", .text), required("truncated", .boolean) }),
        .@"pane.info" => fields(result, &.{ optional("name", .title), optional("executable", .path), optional("cwd", .path), optional("title", .title), optional("bell_count", .uint64), optional("exit", .exit_status) }),
        .@"pane.wait" => validWaitResult(result, wait_kind orelse return false),
        .@"pane.attach" => fields(result, &.{ stream_id, required("epoch", .uint32), optional("output_window_bytes", .window_bytes) }),
    };
}

pub fn readWaitKind(value: Value) ?WaitKind {
    if (value != .string) return null;
    return std.meta.stringToEnum(WaitKind, value.string);
}

pub fn readInt(comptime T: type, value: Value) ?T {
    if (value != .number_string) return null;
    const token = value.number_string;
    if (token.len == 0) return null;
    if (@typeInfo(T).int.signedness == .unsigned and !std.ascii.isDigit(token[0])) return null;
    return std.fmt.parseInt(T, token, 10) catch null;
}

fn validWaitParams(params: Object) bool {
    if (!fields(params, &.{ pane_id, required("kind", .wait_kind), required("timeout_ms", .uint32), optional("text", .text) })) return false;
    const text = params.get("text");
    if (readWaitKind(params.get("kind").?) == .text) {
        return if (text) |value| value.string.len != 0 else false;
    }
    return text == null;
}

fn validThemeParams(params: Object) bool {
    return fields(params, &.{
        required("foreground", .rgb),
        required("background", .rgb),
        required("cursor", .rgb),
        required("palette", .palette),
        required("scheme", .color_scheme),
    });
}

fn validWaitResult(result: Object, kind: WaitKind) bool {
    if (!fields(result, &.{ required("matched", .boolean), optional("exit", .exit_status) })) return false;
    const matched_exit = result.get("matched").?.bool and kind == .exit;
    return matched_exit == (result.get("exit") != null);
}

fn validWindowPage(result: Object) bool {
    if (!fields(result, &.{ revision, required("windows", .array), optional("next_offset", .uint32) })) return false;

    const windows = result.get("windows").?.array.items;
    if (windows.len > limits.windows_max) return false;
    if (windows.len == 0) return result.get("next_offset") == null;

    var tab_count: usize = 0;
    var pane_count: usize = 0;
    for (windows) |window| {
        if (window != .object or !fields(window.object, &.{ window_id, required("title", .title), required("tabs", .array) }))
            return false;
        const tabs = window.object.get("tabs").?.array.items;
        if (tabs.len == 0 or tabs.len > limits.tabs_max - tab_count) return false;
        tab_count += tabs.len;
        for (tabs) |tab| {
            if (tab != .object or !fields(tab.object, &.{ tab_id, required("panes", .array) })) return false;
            const panes = tab.object.get("panes").?.array.items;
            if (panes.len == 0 or panes.len > limits.panes_max - pane_count) return false;
            pane_count += panes.len;
            for (panes) |pane| {
                if (pane != .object or !fields(pane.object, &.{ pane_id, required("kind", .pane_kind) })) return false;
            }
        }
    }
    return true;
}

fn validNewPane(value: Value) bool {
    if (value != .object) return false;
    const object = value.object;
    if (!fields(object, &.{ optional("kind", .pane_kind), optional("cwd", .path), optional("url", .url) })) return false;
    const browser = if (object.get("kind")) |kind| std.mem.eql(u8, kind.string, "browser") else false;
    return browser == (object.get("url") != null);
}

fn validViewSize(value: Value) bool {
    if (value != .object) return false;
    const object = value.object;
    if (!fields(object, &.{ required("cols", .uint16), required("rows", .uint16), required("cell_w", .uint16), required("cell_h", .uint16) })) return false;
    const cols = readInt(u16, object.get("cols").?).?;
    const rows = readInt(u16, object.get("rows").?).?;
    return cols >= limits.columns_min and cols <= limits.columns_max and
        rows >= limits.rows_min and rows <= limits.rows_max;
}

fn validKey(value: Value) bool {
    return value == .object and fields(value.object, &.{
        required("action", .uint8),
        required("flags", .uint8),
        required("mods", .uint16),
        required("consumed_mods", .uint16),
        required("key", .uint32),
        required("unshifted", .uint32),
        optional("text", .key_text),
    });
}

const Kind = enum {
    id,
    uint8,
    uint16,
    uint32,
    uint64,
    window_bytes,
    int32,
    stream_id,
    boolean,
    array,
    text,
    title,
    path,
    url,
    key_text,
    pane_kind,
    close_kind,
    direction,
    read_source,
    wait_kind,
    exit_kind,
    new_pane,
    view_size,
    subscription_options,
    key,
    exit_status,
    rgb,
    palette,
    color_scheme,
};

const Field = struct {
    name: []const u8,
    kind: Kind,
    omitted: bool = false,
};

fn required(name: []const u8, kind: Kind) Field {
    return .{ .name = name, .kind = kind };
}

fn optional(name: []const u8, kind: Kind) Field {
    return .{ .name = name, .kind = kind, .omitted = true };
}

const daemon_id = required("daemon_id", .id);
const window_id = required("window_id", .id);
const tab_id = required("tab_id", .id);
const pane_id = required("pane_id", .id);
const stream_id = required("stream_id", .stream_id);
const revision = required("revision", .uint64);
const expected_revision = required("expected_revision", .uint64);
const new_pane = optional("pane", .new_pane);

fn fields(object: Object, schema: []const Field) bool {
    for (schema) |field| {
        if (object.get(field.name)) |value| {
            if (!matches(value, field.kind)) return false;
        } else if (!field.omitted) {
            return false;
        }
    }
    return true;
}

fn matches(value: Value, kind: Kind) bool {
    return switch (kind) {
        .id => value == .string and validId(value.string),
        .uint8 => readInt(u8, value) != null,
        .uint16 => readInt(u16, value) != null,
        .uint32 => readInt(u32, value) != null,
        .uint64 => readInt(u64, value) != null,
        .window_bytes => validWindowBytes(value),
        .int32 => readInt(i32, value) != null,
        .stream_id => (readInt(u64, value) orelse 0) != 0,
        .boolean => value == .bool,
        .array => value == .array,
        .text => value == .string,
        .title => value == .string and value.string.len <= limits.title_max,
        .path => value == .string and validPathText(value.string, limits.path_max),
        .url => value == .string and validPathText(value.string, limits.url_max),
        .key_text => value == .string and value.string.len <= std.math.maxInt(u16),
        .pane_kind => oneOf(value, &.{ "terminal", "browser" }),
        .close_kind => oneOf(value, &.{ "window", "tab", "pane" }),
        .direction => oneOf(value, &.{ "left", "right", "up", "down" }),
        .read_source => oneOf(value, &.{ "screen", "history" }),
        .wait_kind => readWaitKind(value) != null,
        .exit_kind => oneOf(value, &.{ "exit", "signal" }),
        .new_pane => validNewPane(value),
        .view_size => validViewSize(value),
        .subscription_options => value == .object and readSubscriptionOptions(value.object) != null,
        .key => validKey(value),
        .exit_status => value == .object and fields(value.object, &.{ required("kind", .exit_kind), required("code", .int32) }),
        .rgb => value == .string and validRgb(value.string),
        .palette => value == .array and validPalette(value.array.items),
        .color_scheme => oneOf(value, &.{ "light", "dark" }),
    };
}

fn validWindowBytes(value: Value) bool {
    const bytes = readInt(u32, value) orelse return false;
    return bytes >= limits.remote_output_window_min and bytes <= limits.remote_output_window_max;
}

fn validId(text: []const u8) bool {
    if (text.len != 32) return false;
    var nonzero = false;
    for (text) |byte| {
        switch (byte) {
            '0' => {},
            '1'...'9', 'a'...'f' => nonzero = true,
            else => return false,
        }
    }
    return nonzero;
}

fn validPathText(text: []const u8, max: usize) bool {
    return text.len <= max and std.mem.indexOfScalar(u8, text, 0) == null;
}

fn validRgb(text: []const u8) bool {
    if (text.len != 7 or text[0] != '#') return false;
    for (text[1..]) |byte| {
        if (!std.ascii.isHex(byte)) return false;
    }
    return true;
}

pub const min_palette_len: usize = 16;
pub const max_palette_len: usize = 256;

fn validPalette(entries: []const Value) bool {
    if (entries.len < min_palette_len or entries.len > max_palette_len) return false;
    for (entries) |entry| {
        if (entry != .string or !validRgb(entry.string)) return false;
    }
    return true;
}

fn oneOf(value: Value, choices: []const []const u8) bool {
    if (value != .string) return false;
    for (choices) |choice| {
        if (std.mem.eql(u8, value.string, choice)) return true;
    }
    return false;
}
