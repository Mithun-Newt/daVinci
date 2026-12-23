//! The only Zig wrapper around libghostty-vt. A terminal and its callbacks
//! are used on one thread. Owners serialize write, resize, and reset.
const std = @import("std");
const c = @import("engine_c");
const EngineAllocator = @import("engine-allocator.zig").EngineAllocator;
const effect_callbacks = @import("effect-callbacks.zig");

pub const module_name = "terminal";

/// Authority-only effect staging. A Mirror has no queue, no drain and no
/// effect constructor, so it cannot reply or perform a side effect.
pub const Effects = @import("effects.zig");

const engine_result = @import("engine-result.zig");
const snapshot = @import("snapshot.zig");
const theme = @import("theme.zig");
pub const Error = engine_result.Error;
pub const ThemeColor = theme.Rgb;
pub const ColorScheme = theme.Scheme;
pub const Theme = theme.Theme;
pub const Snapshot = struct {
    pub const chunk_bytes = snapshot.chunk_bytes;
    pub const Encoded = snapshot.Encoded;
    pub const Step = snapshot.Step;

    pub const RestoreOptions = struct {
        grid: GridSize,
        limits: Limits,
        max_encoded_bytes: usize,
        /// Maximum outstanding bytes requested through the engine allocator
        /// during restore.
        max_working_bytes: usize,
    };
};

pub const Memory = @import("memory.zig");
pub const MemoryUsage = Memory.Usage;
pub const CompressionMode = Memory.Mode;
pub const CompressionResult = Memory.Result;

const input = @import("input.zig");
/// Input event types and validation. Encoding methods live on Authority.
pub const Input = struct {
    pub const KeyEvent = input.KeyEvent;
    pub const MouseEvent = input.MouseEvent;
    pub const Geometry = input.Geometry;
    pub const keyCapacity = input.keyCapacity;
    pub const paste_overhead = input.paste_overhead;
};

const text = @import("text.zig");
pub const TextFormat = text.Format;
pub const TextRange = text.Range;
pub const TextOptions = text.Options;

const render = @import("render.zig");
/// An immutable frame copied from a render state. `RenderFrame.deinit` frees it.
pub const RenderFrame = render.Frame;
pub const RenderCell = render.Cell;
pub const RenderRowId = render.RowId;
pub const RenderGrapheme = render.Grapheme;
pub const RenderImage = render.Image;
pub const render_color_default = render.color_default;

const check = engine_result.check;

pub const GridSize = struct {
    columns: u16,
    rows: u16,

    fn validate(self: GridSize) Error!void {
        if (self.columns == 0 or self.rows == 0) return error.InvalidValue;
    }
};

pub const Size = struct {
    grid: GridSize,
    cell_width_px: u32 = 0,
    cell_height_px: u32 = 0,

    fn validate(self: Size) Error!void {
        try self.grid.validate();
        // The engine stores each full pixel dimension in a uint32_t.
        if (self.cell_width_px > std.math.maxInt(u32) / @as(u32, self.grid.columns) or
            self.cell_height_px > std.math.maxInt(u32) / @as(u32, self.grid.rows))
            return error.InvalidValue;
    }
};

/// Clients and the daemon supply the same policy limits.
/// image_bytes bounds retained image data across both screens.
pub const Limits = struct {
    continuation_bytes: usize,
    scrollback_bytes: usize,
    image_bytes: u64,
};

pub const Cursor = struct {
    column: u16,
    row: u16,
};

pub const Effect = enum { bell };

/// Sinks run synchronously during mutation. Copy the reply bytes into an
/// owned, bounded queue before returning. Never block or destroy a terminal
/// inside a sink. The context must outlive the authority.
pub const Callbacks = struct {
    context: *anyopaque,
    reply: *const fn (*anyopaque, []const u8) void,
    effect: *const fn (*anyopaque, Effect) void,
};

pub const Authority = opaque {
    pub fn init(allocator: std.mem.Allocator, size: Size, limits: Limits, callbacks: Callbacks) Error!*Authority {
        const core = try Core.init(allocator, size, limits, true);
        errdefer core.deinit();
        core.callbacks = callbacks;
        try core.set(c.GHOSTTY_TERMINAL_OPT_USERDATA, core);
        try core.set(c.GHOSTTY_TERMINAL_OPT_WRITE_PTY, @ptrCast(&forwardReply));
        try core.set(c.GHOSTTY_TERMINAL_OPT_BELL, @ptrCast(&forwardBell));
        try core.set(c.GHOSTTY_TERMINAL_OPT_COLOR_SCHEME, @ptrCast(&forwardColorScheme));
        return @ptrCast(core);
    }

    /// Queue every engine effect instead of forwarding it synchronously.
    /// Callbacks only copy bytes into `queue`; the owner drains it after
    /// `write` returns and never from inside the engine.
    pub fn initQueued(allocator: std.mem.Allocator, size: Size, limits: Limits, queue: *Effects.Queue) Error!*Authority {
        const core = try Core.init(allocator, size, limits, true);
        errdefer core.deinit();
        core.queue = queue;
        try check(effect_callbacks.install(core.terminal, queue));
        try core.set(c.GHOSTTY_TERMINAL_OPT_COLOR_SCHEME, @ptrCast(&queuedColorScheme));
        if (core.allocator.allocation_failed) return error.OutOfMemory;
        return @ptrCast(core);
    }

    /// Address later clipboard writes to the active live view.
    pub fn setActiveView(handle: *Authority, view: ?Effects.ViewToken) void {
        if (coreFromHandle(handle).queue) |queue| queue.setActiveView(view);
    }

    /// Apply the viewer's declared theme. The engine answers foreground,
    /// background, cursor and palette queries from these defaults. When the
    /// program enabled mode 2031 and the light/dark scheme actually changed,
    /// it receives exactly one report. Setting the same scheme again is a
    /// no-op for the child.
    pub fn setTheme(handle: *Authority, value: Theme) Error!void {
        const core = coreFromHandle(handle);
        try core.beginMutation();
        defer core.mutating = false;

        const previous = core.scheme;
        try core.checkMutation(applyTheme(core, value));
        core.storeScheme(value.scheme);
        if (previous == value.scheme) return;
        if (!try core.colorSchemeReportEnabled()) return;
        const report = theme.reportSequence(value.scheme);
        try core.stageReply(&report);
    }

    /// Deliver staged replies and effects in engine order. Sinks run after
    /// the engine returns, and this call rejects re-entry from a sink.
    pub fn drain(handle: *Authority, sinks: Effects.Sinks) Error!Effects.Drain {
        const core = coreFromHandle(handle);
        if (core.mutating) return error.ReentrantCall;
        const queue = core.queue orelse return .{
            .reply_overflow = false,
            .dropped_effects = 0,
            .render_held = false,
        };
        core.mutating = true;
        defer core.mutating = false;
        return queue.drain(sinks);
    }

    /// Encode a key with the terminal's authoritative modes as they are now.
    /// The caller sizes `out` with Input.keyCapacity(event.text.len).
    pub fn encodeKey(handle: *Authority, event: Input.KeyEvent, out: []u8) Error![]const u8 {
        const core = coreFromHandle(handle);
        try core.beginMutation();
        defer core.mutating = false;
        return core.finishInput(input.encodeKey(core.terminal, core.key_encoder, core.key_event, event, out));
    }

    /// Encode a mouse event with the terminal's authoritative tracking mode,
    /// output format and cell geometry.
    pub fn encodeMouse(handle: *Authority, event: Input.MouseEvent, out: []u8) Error![]const u8 {
        const core = coreFromHandle(handle);
        try core.beginMutation();
        defer core.mutating = false;
        const geometry: Input.Geometry = .{
            .columns = core.size.grid.columns,
            .rows = core.size.grid.rows,
            .cell_width_px = core.size.cell_width_px,
            .cell_height_px = core.size.cell_height_px,
        };
        return core.finishInput(input.encodeMouse(core.terminal, core.mouse_encoder, core.mouse_event, event, geometry, out));
    }

    /// Encode a focus report only when mode 1004 is on.
    pub fn encodeFocus(handle: *Authority, focused: bool, out: []u8) Error![]const u8 {
        const core = coreFromHandle(handle);
        try core.beginMutation();
        defer core.mutating = false;
        return core.finishInput(input.encodeFocus(core.terminal, focused, out));
    }

    /// Encode reassembled paste bytes with the terminal's bracketed-paste
    /// mode. `data` is modified in place by the engine.
    pub fn encodePaste(handle: *Authority, data: []u8, out: []u8) Error![]const u8 {
        const core = coreFromHandle(handle);
        try core.beginMutation();
        defer core.mutating = false;
        return core.finishInput(input.encodePaste(core.terminal, data, out));
    }

    /// Capture one immutable snapshot while the owner has exclusive access
    /// to the terminal. The caller owns the returned chunks.
    pub fn encodeSnapshot(handle: *Authority, allocator: std.mem.Allocator, max_bytes: usize) Error!Snapshot.Encoded {
        return captureSnapshot(handle, allocator, max_bytes);
    }

    /// Capture only the renderable prefix through READY. A windowed client
    /// that fell behind can draw the current screen without waiting for the
    /// full history; it asks for a normal attach later to recover history.
    pub fn encodeReadySnapshot(handle: *Authority, allocator: std.mem.Allocator, max_bytes: usize) Error!Snapshot.Encoded {
        const core = coreFromHandle(handle);
        try core.beginMutation();
        defer core.mutating = false;
        var encoded = try snapshot.encode(core.terminal, allocator, max_bytes);
        errdefer encoded.deinit();

        const bytes = try encoded.flatten(allocator);
        defer allocator.free(bytes);
        const length = try snapshot.readyLength(
            &core.allocator.interface,
            bytes,
            try core.get(usize, c.GHOSTTY_TERMINAL_DATA_CONTINUATION_MAX_BYTES),
            try core.get(u64, c.GHOSTTY_TERMINAL_DATA_KITTY_IMAGE_STORAGE_LIMIT),
        );
        encoded.keepPrefix(length);
        if (core.allocator.allocation_failed) return error.OutOfMemory;
        return encoded;
    }

    const operations = Operations(Authority);
    pub const deinit = operations.deinit;
    pub const write = operations.write;
    pub const resize = operations.resize;
    pub const reset = operations.reset;
    pub const cursor = operations.cursor;
    pub const formatText = operations.formatText;
    pub const memoryUsage = operations.memoryUsage;
    pub const compress = operations.compress;
    pub const compressionActivity = operations.compressionActivity;
    pub const scrollbackBytes = operations.scrollbackBytes;
    pub const scrollbackRows = operations.scrollbackRows;
    pub const setScrollbackBytes = operations.setScrollbackBytes;
};

pub const Mirror = opaque {
    pub fn init(allocator: std.mem.Allocator, size: Size, limits: Limits) Error!*Mirror {
        return @ptrCast(try Core.init(allocator, size, limits, false));
    }

    /// Return a renderable, callback-free mirror at READY. The complete
    /// encoded buffer is borrowed and must stay immutable until FINISH,
    /// cancellation, a decode error, or deinit.
    pub fn restore(allocator: std.mem.Allocator, bytes: []const u8, options: Snapshot.RestoreOptions) Error!*Mirror {
        try options.grid.validate();
        try Core.validateLimits(options.limits);
        if (bytes.len == 0) return error.InvalidValue;
        if (bytes.len > options.max_encoded_bytes or options.max_working_bytes == 0) return error.LimitExceeded;

        const core = try Core.create(allocator);
        errdefer core.deinit();
        core.allocator.bytes_remaining = options.max_working_bytes;
        try core.checkRestoreAllocation(core.restoreReady(bytes, options));
        return @ptrCast(core);
    }

    /// Advance by one history page, one image record, or FINISH. On an
    /// error the decoder is discarded and the caller can request a fresh
    /// snapshot. The mirror still owns its screen and accepted history.
    pub fn restoreNext(handle: *Mirror) Error!Snapshot.Step {
        const core = coreFromHandle(handle);
        const decoder = core.decoder orelse return error.NoValue;
        try core.beginMutation();
        defer core.mutating = false;
        errdefer core.stopRestore();
        const result = decoder.next();
        try core.checkRestoreAllocation({});
        const step = try result;
        if (step == .finished) core.stopRestore();
        return step;
    }

    /// Keep the renderable mirror and release the pending history source.
    /// Cancel before a live resize or reset invalidates the history anchor.
    pub fn cancelRestore(handle: *Mirror) Error!void {
        const core = coreFromHandle(handle);
        if (core.mutating) return error.ReentrantCall;
        core.stopRestore();
    }

    /// Move the viewport by `rows`; up is negative. Scroll state is local to
    /// the mirror and never affects terminal replies.
    pub fn scrollBy(handle: *Mirror, rows: i32) Error!void {
        return handle.scrollViewport(.{
            .tag = c.GHOSTTY_TERMINAL_SCROLL_VIEWPORT_DELTA,
            .value = .{ .delta = rows },
        });
    }

    /// Move the viewport to an absolute row in the scrollable area.
    pub fn scrollTo(handle: *Mirror, row: usize) Error!void {
        return handle.scrollViewport(.{
            .tag = c.GHOSTTY_TERMINAL_SCROLL_VIEWPORT_ROW,
            .value = .{ .row = row },
        });
    }

    pub fn scrollTop(handle: *Mirror) Error!void {
        return handle.scrollViewport(.{
            .tag = c.GHOSTTY_TERMINAL_SCROLL_VIEWPORT_TOP,
            .value = .{ .delta = 0 },
        });
    }

    pub fn scrollBottom(handle: *Mirror) Error!void {
        return handle.scrollViewport(.{
            .tag = c.GHOSTTY_TERMINAL_SCROLL_VIEWPORT_BOTTOM,
            .value = .{ .delta = 0 },
        });
    }

    fn scrollViewport(handle: *Mirror, behavior: c.GhosttyTerminalScrollViewport) Error!void {
        const core = coreFromHandle(handle);
        try core.beginMutation();
        defer core.mutating = false;
        try core.checkMutation(check(c.ghostty_terminal_scroll_viewport(core.terminal, behavior)));
    }

    /// Return the explicit OSC 8 URI for a viewport cell, or null when the
    /// cell has no hyperlink. The caller owns the returned bytes. Grid refs
    /// are only valid until the next terminal mutation, so the owner must
    /// serialize this with `write`, `resize` and `reset`.
    pub fn hyperlinkUri(handle: *Mirror, allocator: std.mem.Allocator, column: u16, row: u32) Error!?[]u8 {
        const core = coreFromHandle(handle);
        try core.checkAccessible();
        return hyperlinkUriAt(core.terminal, allocator, column, row);
    }

    /// Copy the latest OSC 0/2 title into `out` and return the copied
    /// prefix, cut at a UTF-8 boundary when the title is longer. This reads
    /// state with the engine's public getter; the mirror still installs no
    /// callback. The borrowed engine string is valid only until the next
    /// mutation, so the owner serializes this with `write` and `reset`.
    pub fn title(handle: *Mirror, out: []u8) Error![]u8 {
        const core = coreFromHandle(handle);
        try core.checkAccessible();
        const value = try core.get(c.GhosttyString, c.GHOSTTY_TERMINAL_DATA_TITLE);
        if (value.len == 0 or value.ptr == null) return out[0..0];
        const source = value.ptr[0..value.len];
        const len = utf8Prefix(source, out.len);
        @memcpy(out[0..len], source[0..len]);
        return out[0..len];
    }

    const operations = Operations(Mirror);
    pub const deinit = operations.deinit;
    pub const write = operations.write;
    pub const resize = operations.resize;
    pub const reset = operations.reset;
    pub const cursor = operations.cursor;
    pub const formatText = operations.formatText;
    pub const memoryUsage = operations.memoryUsage;
    pub const compress = operations.compress;
    pub const compressionActivity = operations.compressionActivity;
    pub const scrollbackBytes = operations.scrollbackBytes;
    pub const scrollbackRows = operations.scrollbackRows;
    pub const setScrollbackBytes = operations.setScrollbackBytes;
};

/// A render-state copy source bound to one mirror. The owner serializes
/// terminal writes with `begin`; `end` and `copy` do not touch the terminal.
pub const RenderState = opaque {
    pub fn init(allocator: std.mem.Allocator) Error!*RenderState {
        return @ptrCast(try RenderCore.init(allocator));
    }

    pub fn deinit(handle: *RenderState) void {
        renderCoreFromHandle(handle).deinit();
    }

    /// The only phase that reads the attached terminal. The caller must hold
    /// whatever lock serializes `Mirror.write`, `resize` and `reset`.
    pub fn begin(handle: *RenderState, mirror: *const Mirror) Error!void {
        const core = renderCoreFromHandle(handle);
        if (core.running) return error.ReentrantCall;
        const terminal_core = coreFromHandle(@constCast(mirror));
        try terminal_core.beginMutation();
        defer terminal_core.mutating = false;
        try check(c.ghostty_render_state_begin_update(core.state, terminal_core.terminal));
        core.running = true;
        if (core.allocator.allocation_failed) {
            _ = c.ghostty_render_state_end_update(core.state);
            core.running = false;
            return error.OutOfMemory;
        }
    }

    /// Complete the update without touching the terminal.
    pub fn end(handle: *RenderState) Error!void {
        const core = renderCoreFromHandle(handle);
        if (!core.running) return;
        core.running = false;
        try check(c.ghostty_render_state_end_update(core.state));
        if (core.allocator.allocation_failed) return error.OutOfMemory;
    }

    /// Mark the copied frame consumed, so the next begin reports new dirt.
    pub fn clean(handle: *RenderState) Error!void {
        const core = renderCoreFromHandle(handle);
        try check(c.ghostty_render_state_clean(core.state));
    }

    /// Copy after `end`. The returned frame is independent of the mirror.
    pub fn copy(handle: *RenderState, allocator: std.mem.Allocator) Error!RenderFrame {
        const core = renderCoreFromHandle(handle);
        if (core.running) return error.ReentrantCall;
        core.allocator.allocation_failed = false;
        const frame = try render.copy(core.state, core.rows, core.cells, core.images, allocator);
        if (core.allocator.allocation_failed) return error.OutOfMemory;
        return frame;
    }
};

const RenderCore = struct {
    allocator: EngineAllocator,
    state: c.GhosttyRenderState = null,
    rows: c.GhosttyRenderStateRowIterator = null,
    cells: c.GhosttyRenderStateRowCells = null,
    images: c.GhosttyRenderStateImageIterator = null,
    running: bool = false,

    fn init(allocator: std.mem.Allocator) Error!*RenderCore {
        const self = try allocator.create(RenderCore);
        self.* = .{ .allocator = undefined };
        self.allocator.init(allocator);
        errdefer self.deinit();
        try check(c.ghostty_render_state_new(&self.allocator.interface, &self.state));
        if (self.state == null) return error.UnexpectedEngineResult;
        try check(c.ghostty_render_state_row_iterator_new(&self.allocator.interface, &self.rows));
        if (self.rows == null) return error.UnexpectedEngineResult;
        try check(c.ghostty_render_state_row_cells_new(&self.allocator.interface, &self.cells));
        if (self.cells == null) return error.UnexpectedEngineResult;
        try check(c.ghostty_render_state_image_iterator_new(&self.allocator.interface, &self.images));
        if (self.images == null) return error.UnexpectedEngineResult;
        if (self.allocator.allocation_failed) return error.OutOfMemory;
        return self;
    }

    fn deinit(self: *RenderCore) void {
        std.debug.assert(!self.running);
        const backing = self.allocator.backing;
        c.ghostty_render_state_image_iterator_free(self.images);
        c.ghostty_render_state_row_cells_free(self.cells);
        c.ghostty_render_state_row_iterator_free(self.rows);
        c.ghostty_render_state_free(self.state);
        backing.destroy(self);
    }
};

fn renderCoreFromHandle(handle: *RenderState) *RenderCore {
    return @ptrCast(@alignCast(handle));
}

/// Track an attach-time restore while live output and resizes continue.
///
/// The owner renders `mirror` from READY and applies live events through this
/// value. A resize before FINISH drops the pending decoder because its history
/// pages belong to the old grid. The mirror keeps its screen so the owner can
/// keep drawing, then requests a fresh snapshot once no resize has arrived for
/// `settle_ms`. A new snapshot adopts a replacement mirror built at the
/// settled size.
pub const Restore = struct {
    pub const settle_ms: u64 = 200;

    mirror: *Mirror,
    pending: bool,
    interrupted: bool,
    requested: bool = false,
    last_resize_ms: u64,
    settle: u64 = settle_ms,

    pub fn begin(mirror: *Mirror, now_ms: u64) Restore {
        return .{
            .mirror = mirror,
            .pending = true,
            .interrupted = false,
            .last_resize_ms = now_ms,
        };
    }

    /// Apply live output in the daemon's order. Safe before and after FINISH.
    pub fn write(self: *Restore, bytes: []const u8) Error!void {
        try self.mirror.write(bytes);
    }

    /// Apply a resize in the daemon's order. A resize before FINISH drops the
    /// decoder so it cannot silently skip history anchored to the old grid.
    pub fn resize(self: *Restore, size: Size, now_ms: u64) Error!void {
        try size.validate();
        self.last_resize_ms = now_ms;
        self.requested = false;
        if (self.pending) {
            self.pending = false;
            self.interrupted = true;
        }
        try self.mirror.resize(size);
    }

    /// Advance one history page or image record. Returns `error.NoValue` after
    /// FINISH or once a resize dropped the decoder.
    pub fn next(self: *Restore) Error!Snapshot.Step {
        if (!self.pending) return error.NoValue;
        const step = self.mirror.restoreNext() catch |err| {
            self.pending = false;
            return err;
        };
        if (step == .finished) self.pending = false;
        return step;
    }

    /// Return true once, after the settle interval, when the owner must
    /// request a fresh snapshot. A later resize re-arms the request.
    pub fn takeSnapshotRequest(self: *Restore, now_ms: u64) bool {
        if (!self.interrupted or self.requested) return false;
        if (now_ms -| self.last_resize_ms < self.settle) return false;
        self.requested = true;
        return true;
    }

    /// Adopt a mirror already restored from a fresh snapshot at the settled
    /// size. The caller keeps ownership of the old mirror and must release it.
    pub fn adopt(self: *Restore, mirror: *Mirror, now_ms: u64) void {
        self.mirror = mirror;
        self.pending = true;
        self.interrupted = false;
        self.requested = false;
        self.last_resize_ms = now_ms;
    }
};

/// The longest prefix of `bytes` within `limit` that does not split a UTF-8
/// sequence.
fn utf8Prefix(bytes: []const u8, limit: usize) usize {
    if (bytes.len <= limit) return bytes.len;
    var len = limit;
    var stepped: usize = 0;
    while (len > 0 and stepped < 3 and bytes[len] & 0xC0 == 0x80) : (stepped += 1) len -= 1;
    return len;
}

/// Read one cell's explicit hyperlink without copying the whole frame. URIs
/// can be long, so size first and allocate once; a cell with no link reports
/// success with a zero length.
fn hyperlinkUriAt(
    terminal: c.GhosttyTerminal,
    allocator: std.mem.Allocator,
    column: u16,
    row: u32,
) Error!?[]u8 {
    const point: c.GhosttyPoint = .{
        .tag = c.GHOSTTY_POINT_TAG_VIEWPORT,
        .value = .{ .coordinate = .{ .x = column, .y = row } },
    };
    var ref: c.GhosttyGridRef = std.mem.zeroes(c.GhosttyGridRef);
    const resolved = c.ghostty_terminal_grid_ref(terminal, point, &ref);
    switch (resolved) {
        c.GHOSTTY_SUCCESS => {},
        c.GHOSTTY_INVALID_VALUE => return null,
        else => {
            try check(resolved);
            return error.UnexpectedEngineResult;
        },
    }

    var needed: usize = 0;
    const measured = c.ghostty_grid_ref_hyperlink_uri(&ref, null, 0, &needed);
    if (measured == c.GHOSTTY_SUCCESS) {
        if (needed != 0) return error.UnexpectedEngineResult;
        return null;
    }
    if (measured != c.GHOSTTY_OUT_OF_SPACE) {
        try check(measured);
        return error.UnexpectedEngineResult;
    }
    if (needed == 0) return error.UnexpectedEngineResult;

    const bytes = try allocator.alloc(u8, needed);
    errdefer allocator.free(bytes);
    var written: usize = 0;
    try check(c.ghostty_grid_ref_hyperlink_uri(&ref, bytes.ptr, bytes.len, &written));
    if (written != bytes.len) return error.UnexpectedEngineResult;
    return bytes;
}

/// Encode a snapshot from either role. Encoding observes state and performs no
/// replies or effects, so the differential suite can inspect a mirror's images.
pub fn captureSnapshot(handle: anytype, allocator: std.mem.Allocator, max_bytes: usize) Error!Snapshot.Encoded {
    const core = coreFromHandle(handle);
    try core.beginMutation();
    defer core.mutating = false;
    var encoded = try snapshot.encode(core.terminal, allocator, max_bytes);
    errdefer encoded.deinit();
    if (core.allocator.allocation_failed) return error.OutOfMemory;
    return encoded;
}

fn Operations(comptime Handle: type) type {
    return struct {
        fn deinit(handle: *Handle) void {
            coreFromHandle(handle).deinit();
        }

        /// A processing failure may leave input partially applied. Dispose
        /// of the terminal rather than retrying an uncertain byte stream.
        fn write(handle: *Handle, bytes: []const u8) Error!void {
            const core = coreFromHandle(handle);
            try core.beginMutation();
            defer core.mutating = false;
            c.ghostty_terminal_vt_write(core.terminal, bytes.ptr, bytes.len);
            try core.checkMutation({});
        }

        fn resize(handle: *Handle, size: Size) Error!void {
            return coreFromHandle(handle).resize(size);
        }

        fn reset(handle: *Handle) Error!void {
            const core = coreFromHandle(handle);
            try core.beginMutation();
            defer core.mutating = false;
            c.ghostty_terminal_reset(core.terminal);
            try core.checkMutation({});
        }

        fn cursor(handle: *const Handle) Error!Cursor {
            const core = coreFromHandle(handle);
            try core.checkAccessible();
            return .{
                .column = try core.get(u16, c.GHOSTTY_TERMINAL_DATA_CURSOR_X),
                .row = try core.get(u16, c.GHOSTTY_TERMINAL_DATA_CURSOR_Y),
            };
        }

        /// Return caller-owned text from the current screen. The terminal remains usable
        /// after formatting errors. Serialize this call with terminal mutations.
        fn formatText(handle: *const Handle, allocator: std.mem.Allocator, options: TextOptions) Error![]u8 {
            const core = coreFromHandle(handle);
            try core.checkAccessible();
            return text.format(core.terminal, allocator, options, check);
        }

        /// Physical memory held by this terminal. The engine types stay private.
        fn memoryUsage(handle: *const Handle) Error!MemoryUsage {
            const core = coreFromHandle(handle);
            try core.checkAccessible();
            var usage: c.GhosttyTerminalMemoryUsage = std.mem.zeroes(c.GhosttyTerminalMemoryUsage);
            usage.size = @sizeOf(c.GhosttyTerminalMemoryUsage);
            try check(c.ghostty_terminal_get(core.terminal, c.GHOSTTY_TERMINAL_DATA_MEMORY_USAGE, &usage));
            return .{
                .compression_supported = usage.compression_supported,
                .primary_resident_bytes = usage.primary_resident_bytes,
                .alternate_resident_bytes = usage.alternate_resident_bytes,
                .primary_compressed_pages = usage.primary_compressed_pages,
                .alternate_compressed_pages = usage.alternate_compressed_pages,
                .primary_compressed_bytes = usage.primary_compressed_bytes,
                .alternate_compressed_bytes = usage.alternate_compressed_bytes,
                .primary_image_bytes = usage.primary_image_bytes,
                .alternate_image_bytes = usage.alternate_image_bytes,
            };
        }

        /// Compress idle scrollback. Compression is opportunistic: an engine
        /// allocation failure means the page was skipped, not that the terminal
        /// is unusable, so it never poisons later writes.
        fn compress(handle: *Handle, mode: CompressionMode) Error!CompressionResult {
            const core = coreFromHandle(handle);
            try core.beginMutation();
            defer core.mutating = false;
            var result: c.GhosttyTerminalCompressionResult = undefined;
            const engine_mode: c.GhosttyTerminalCompressionMode = switch (mode) {
                .incremental => c.GHOSTTY_TERMINAL_COMPRESSION_MODE_INCREMENTAL,
                .full => c.GHOSTTY_TERMINAL_COMPRESSION_MODE_FULL,
            };
            try check(c.ghostty_terminal_compress(core.terminal, engine_mode, &result));
            core.allocator.allocation_failed = false;
            core.allocator.limit_hit = false;
            return switch (result) {
                c.GHOSTTY_TERMINAL_COMPRESSION_RESULT_UNSUPPORTED => .unsupported,
                c.GHOSTTY_TERMINAL_COMPRESSION_RESULT_PENDING => .pending,
                c.GHOSTTY_TERMINAL_COMPRESSION_RESULT_COMPLETE => .complete,
                else => error.UnexpectedEngineResult,
            };
        }

        /// Opaque token that changes on every terminal activity. An idle
        /// scheduler restarts its delay when this value changes.
        fn compressionActivity(handle: *const Handle) Error!u64 {
            const core = coreFromHandle(handle);
            try core.checkAccessible();
            var token: u64 = undefined;
            try check(c.ghostty_terminal_compression_activity(core.terminal, &token));
            return token;
        }

        fn scrollbackBytes(handle: *const Handle) Error!usize {
            const core = coreFromHandle(handle);
            try core.checkAccessible();
            return core.get(usize, c.GHOSTTY_TERMINAL_DATA_SCROLLBACK_MAX_BYTES);
        }

        fn scrollbackRows(handle: *const Handle) Error!usize {
            const core = coreFromHandle(handle);
            try core.checkAccessible();
            return core.get(usize, c.GHOSTTY_TERMINAL_DATA_SCROLLBACK_ROWS);
        }

        /// Lowering the limit prunes the oldest complete historical pages. It
        /// never removes the live screen.
        fn setScrollbackBytes(handle: *Handle, bytes: usize) Error!void {
            const core = coreFromHandle(handle);
            try core.beginMutation();
            defer core.mutating = false;
            try core.checkMutation(core.set(c.GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES, &bytes));
        }
    };
}

const Core = struct {
    allocator: EngineAllocator,
    terminal: c.GhosttyTerminal = null,
    decoder: ?snapshot.Decoder = null,
    callbacks: ?Callbacks = null,
    queue: ?*Effects.Queue = null,
    size: Size = undefined,
    key_encoder: c.GhosttyKeyEncoder = null,
    mouse_encoder: c.GhosttyMouseEncoder = null,
    key_event: c.GhosttyKeyEvent = null,
    mouse_event: c.GhosttyMouseEvent = null,
    mutating: bool = false,
    failed: bool = false,
    /// Effective light/dark scheme. The queued mirror of this value lives on
    /// the queue because that is the callback userdata on that path.
    scheme: theme.Scheme = .light,
    /// Engine's built-in 256-entry default palette captured before the first
    /// theme override, so shrinking from an extended palette back to a shorter
    /// one restores the engine's conventional colours for the omitted tail.
    default_palette: ?[256]c.GhosttyColorRgb = null,

    fn init(allocator: std.mem.Allocator, size: Size, limits: Limits, with_input: bool) Error!*Core {
        try size.validate();
        try validateLimits(limits);
        const self = try create(allocator);
        errdefer self.deinit();

        try check(c.ghostty_terminal_new(&self.allocator.interface, &self.terminal, size.grid.columns, size.grid.rows));
        if (self.terminal == null) return error.UnexpectedEngineResult;
        try self.set(c.GHOSTTY_TERMINAL_OPT_CONTINUATION_MAX_BYTES, &limits.continuation_bytes);
        try self.configureStorage(limits);
        try self.resize(size);
        if (with_input) {
            try check(c.ghostty_key_encoder_new(&self.allocator.interface, &self.key_encoder));
            if (self.key_encoder == null) return error.UnexpectedEngineResult;
            try check(c.ghostty_mouse_encoder_new(&self.allocator.interface, &self.mouse_encoder));
            if (self.mouse_encoder == null) return error.UnexpectedEngineResult;
            try check(c.ghostty_key_event_new(&self.allocator.interface, &self.key_event));
            if (self.key_event == null) return error.UnexpectedEngineResult;
            try check(c.ghostty_mouse_event_new(&self.allocator.interface, &self.mouse_event));
            if (self.mouse_event == null) return error.UnexpectedEngineResult;
            if (self.allocator.allocation_failed) return error.OutOfMemory;
        }
        return self;
    }

    fn create(allocator: std.mem.Allocator) Error!*Core {
        const self = try allocator.create(Core);
        self.* = .{ .allocator = undefined };
        self.allocator.init(allocator);
        return self;
    }

    fn validateLimits(limits: Limits) Error!void {
        if (limits.continuation_bytes == 0 or limits.scrollback_bytes == std.math.maxInt(usize))
            return error.InvalidValue;
    }

    fn configureStorage(self: *Core, limits: Limits) Error!void {
        try self.set(c.GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES, &limits.scrollback_bytes);

        // Each screen owns image storage. Split the pane budget so retaining
        // both screens cannot double it.
        const per_screen_image_bytes = limits.image_bytes / 2;
        try self.set(c.GHOSTTY_TERMINAL_OPT_KITTY_IMAGE_STORAGE_LIMIT, &per_screen_image_bytes);
        try self.set(c.GHOSTTY_TERMINAL_OPT_KITTY_IMAGE_MEDIUM_FILE, null);
        try self.set(c.GHOSTTY_TERMINAL_OPT_KITTY_IMAGE_MEDIUM_TEMP_FILE, null);
        try self.set(c.GHOSTTY_TERMINAL_OPT_KITTY_IMAGE_MEDIUM_SHARED_MEM, null);
    }

    fn restoreReady(self: *Core, bytes: []const u8, options: Snapshot.RestoreOptions) Error!void {
        const limits = options.limits;
        const decoder = try snapshot.Decoder.init(&self.allocator.interface, bytes, limits.continuation_bytes, limits.image_bytes / 2);
        self.decoder = decoder;
        try decoder.ready(&self.terminal);
        const columns = try self.get(u16, c.GHOSTTY_TERMINAL_DATA_COLS);
        const rows = try self.get(u16, c.GHOSTTY_TERMINAL_DATA_ROWS);
        if (columns != options.grid.columns or rows != options.grid.rows) return error.InvalidValue;
        try self.configureStorage(limits);
    }

    fn checkRestoreAllocation(self: *const Core, result: Error!void) Error!void {
        if (self.allocator.limit_hit) return error.LimitExceeded;
        if (self.allocator.allocation_failed) return error.OutOfMemory;
        return result;
    }

    fn stopRestore(self: *Core) void {
        if (self.decoder) |decoder| decoder.deinit();
        self.decoder = null;
        self.allocator.bytes_remaining = null;
    }

    fn deinit(self: *Core) void {
        std.debug.assert(!self.mutating);
        self.stopRestore();
        const backing = self.allocator.backing;
        if (self.key_event != null) c.ghostty_key_event_free(self.key_event);
        if (self.mouse_event != null) c.ghostty_mouse_event_free(self.mouse_event);
        if (self.key_encoder != null) c.ghostty_key_encoder_free(self.key_encoder);
        if (self.mouse_encoder != null) c.ghostty_mouse_encoder_free(self.mouse_encoder);
        c.ghostty_terminal_free(self.terminal);
        backing.destroy(self);
    }

    fn resize(self: *Core, size: Size) Error!void {
        try size.validate();
        try self.beginMutation();
        defer self.mutating = false;
        // A grid change invalidates the history anchor held by an incremental
        // restore. Drop the decoder so it cannot report pages as restored when
        // it skipped them; the owner requests a fresh snapshot after resizing
        // settles.
        self.stopRestore();
        // Mouse encoding reports the authoritative cell geometry.
        self.size = size;
        try self.checkMutation(check(c.ghostty_terminal_resize(
            self.terminal,
            size.grid.columns,
            size.grid.rows,
            size.cell_width_px,
            size.cell_height_px,
        )));
    }

    fn checkAccessible(self: *const Core) Error!void {
        if (self.mutating) return error.ReentrantCall;
        if (self.failed) return error.TerminalFailed;
    }

    fn beginMutation(self: *Core) Error!void {
        try self.checkAccessible();
        self.mutating = true;
        self.allocator.allocation_failed = false;
        self.allocator.limit_hit = false;
    }

    fn checkMutation(self: *Core, result: Error!void) Error!void {
        errdefer self.failed = true;
        try result;
        if (self.allocator.allocation_failed) return error.OutOfMemory;
        if (try self.get(bool, c.GHOSTTY_TERMINAL_DATA_VT_PROCESSING_ERROR)) return error.ProcessingFailed;
    }

    /// Encoders do not process VT, so they never poison the terminal. Treat
    /// only allocation failure as a resource error and leave the pane usable.
    fn finishInput(self: *Core, result: Error![]const u8) Error![]const u8 {
        const bytes = try result;
        if (self.allocator.allocation_failed) return error.OutOfMemory;
        return bytes;
    }

    fn set(self: *Core, option: c.GhosttyTerminalOption, value: ?*const anyopaque) Error!void {
        try check(c.ghostty_terminal_set(self.terminal, option, value));
    }

    fn get(self: *const Core, comptime T: type, data: c.GhosttyTerminalData) Error!T {
        var result: T = undefined;
        try check(c.ghostty_terminal_get(self.terminal, data, @ptrCast(&result)));
        return result;
    }

    fn storeScheme(self: *Core, scheme: theme.Scheme) void {
        self.scheme = scheme;
        if (self.queue) |queue| queue.color_scheme = scheme;
    }

    fn colorSchemeReportEnabled(self: *Core) Error!bool {
        var config = c.GhosttyTerminalModeConfig{
            .mode = c.GHOSTTY_MODE_REPORT_COLOR_SCHEME,
            .value = false,
        };
        try check(c.ghostty_terminal_get(self.terminal, c.GHOSTTY_TERMINAL_DATA_MODE, &config));
        return config.value;
    }

    /// Stage the unsolicited report through the same bounded path as query
    /// replies, so it cannot overtake or bypass one.
    fn stageReply(self: *Core, bytes: []const u8) Error!void {
        if (self.queue) |queue| {
            queue.appendReply(bytes);
            if (queue.reply_overflow) return error.OutOfSpace;
            return;
        }
        const callbacks = self.callbacks orelse return;
        callbacks.reply(callbacks.context, bytes);
    }
};

fn applyTheme(core: *Core, value: Theme) Error!void {
    if (core.default_palette == null) {
        var initial: [256]c.GhosttyColorRgb = undefined;
        try check(c.ghostty_terminal_get(
            core.terminal,
            c.GHOSTTY_TERMINAL_DATA_COLOR_PALETTE_DEFAULT,
            &initial,
        ));
        core.default_palette = initial;
    }
    var palette = core.default_palette.?;
    for (value.paletteSlice(), 0..) |color, index| {
        palette[index] = .{ .r = color.r, .g = color.g, .b = color.b };
    }
    const foreground = c.GhosttyColorRgb{ .r = value.foreground.r, .g = value.foreground.g, .b = value.foreground.b };
    const background = c.GhosttyColorRgb{ .r = value.background.r, .g = value.background.g, .b = value.background.b };
    const cursor = c.GhosttyColorRgb{ .r = value.cursor.r, .g = value.cursor.g, .b = value.cursor.b };

    // The palette goes first so an index a program has not overridden already
    // follows the new theme when the foreground and background land.
    try core.set(c.GHOSTTY_TERMINAL_OPT_COLOR_PALETTE, &palette);
    try core.set(c.GHOSTTY_TERMINAL_OPT_COLOR_FOREGROUND, &foreground);
    try core.set(c.GHOSTTY_TERMINAL_OPT_COLOR_BACKGROUND, &background);
    try core.set(c.GHOSTTY_TERMINAL_OPT_COLOR_CURSOR, &cursor);
}

fn engineScheme(scheme: theme.Scheme) c.GhosttyColorScheme {
    return switch (scheme) {
        .light => c.GHOSTTY_COLOR_SCHEME_LIGHT,
        .dark => c.GHOSTTY_COLOR_SCHEME_DARK,
    };
}

fn coreFromHandle(handle: anytype) if (@typeInfo(@TypeOf(handle)).pointer.attrs.@"const") *const Core else *Core {
    return @ptrCast(@alignCast(handle));
}

fn forwardReply(_: c.GhosttyTerminal, ctx: ?*anyopaque, bytes: [*c]const u8, len: usize) callconv(.c) void {
    const core: *Core = @ptrCast(@alignCast(ctx orelse return));
    const callbacks = core.callbacks orelse return;
    if (len != 0 and bytes != null) callbacks.reply(callbacks.context, bytes[0..len]);
}

fn forwardBell(_: c.GhosttyTerminal, ctx: ?*anyopaque) callconv(.c) void {
    const core: *Core = @ptrCast(@alignCast(ctx orelse return));
    const callbacks = core.callbacks orelse return;
    callbacks.effect(callbacks.context, .bell);
}

fn forwardColorScheme(_: c.GhosttyTerminal, ctx: ?*anyopaque, out: [*c]c.GhosttyColorScheme) callconv(.c) bool {
    const core: *Core = @ptrCast(@alignCast(ctx orelse return false));
    const destination = out orelse return false;
    destination.* = engineScheme(core.scheme);
    return true;
}

fn queuedColorScheme(_: c.GhosttyTerminal, ctx: ?*anyopaque, out: [*c]c.GhosttyColorScheme) callconv(.c) bool {
    const queue: *Effects.Queue = @ptrCast(@alignCast(ctx orelse return false));
    const destination = out orelse return false;
    destination.* = engineScheme(queue.color_scheme);
    return true;
}

test {
    _ = @import("engine-allocator.zig");
    _ = @import("effects.zig");
    _ = @import("effect-callbacks.zig");
    _ = @import("snapshot-tests.zig");
    _ = @import("memory-test.zig");
    _ = @import("input.zig");
    _ = @import("input-tests.zig");
    _ = @import("render-test.zig");
    _ = @import("theme.zig");
}

const testing = std.testing;
const test_size: Size = .{ .grid = .{ .columns = 80, .rows = 24 } };
const test_limits: Limits = .{
    .continuation_bytes = 1024 * 1024,
    .scrollback_bytes = 10 * 1024 * 1024,
    .image_bytes = 64 * 1024 * 1024,
};

const RecordedCallbacks = struct {
    reply_bytes: [32]u8 = undefined,
    reply_len: usize = 0,
    reply_count: usize = 0,
    bell_count: usize = 0,

    fn sinks(self: *RecordedCallbacks) Callbacks {
        return .{ .context = self, .reply = recordReply, .effect = recordEffect };
    }

    fn recordReply(context: *anyopaque, bytes: []const u8) void {
        const self: *RecordedCallbacks = @ptrCast(@alignCast(context));
        self.reply_count += 1;
        self.reply_len = @min(bytes.len, self.reply_bytes.len);
        @memcpy(self.reply_bytes[0..self.reply_len], bytes[0..self.reply_len]);
    }

    fn recordEffect(context: *anyopaque, effect: Effect) void {
        const self: *RecordedCallbacks = @ptrCast(@alignCast(context));
        switch (effect) {
            .bell => self.bell_count += 1,
        }
    }
};

test "a bounded title never ends inside a UTF-8 sequence" {
    try testing.expectEqual(@as(usize, 3), utf8Prefix("€€", 4));
    try testing.expectEqual(@as(usize, 6), utf8Prefix("€€", 6));
    try testing.expectEqual(@as(usize, 2), utf8Prefix("ab€", 2));
}

test "mirror constructor cannot accept or install callbacks" {
    comptime {
        const MirrorInit = fn (std.mem.Allocator, Size, Limits) Error!*Mirror;
        if (@TypeOf(Mirror.init) != MirrorInit or @hasDecl(Mirror, "setCallbacks")) {
            @compileError("Mirror cannot accept authority callbacks");
        }
        if (@TypeOf(Mirror.write) != fn (*Mirror, []const u8) Error!void) {
            @compileError("Mirror writes accept only terminal output");
        }
        if (@TypeOf(Mirror.formatText) != fn (*const Mirror, std.mem.Allocator, TextOptions) Error![]u8) {
            @compileError("Mirror formatting cannot accept callbacks or require mutable access");
        }
        for (std.meta.declarations(Mirror)) |decl| {
            const allowed = [_][]const u8{
                "init",                "deinit",          "write",          "resize",
                "reset",               "cursor",          "restore",        "restoreNext",
                "cancelRestore",       "formatText",      "memoryUsage",    "compress",
                "compressionActivity", "scrollbackBytes", "scrollbackRows", "setScrollbackBytes",
                "scrollBy",            "scrollTo",        "scrollViewport", "scrollTop",
                "scrollBottom",        "hyperlinkUri",    "title",
            };
            for (allowed) |name| {
                if (std.mem.eql(u8, decl, name)) break;
            } else @compileError("Review new Mirror capabilities for reply and effect isolation");
        }
    }
}

test "only authority emits callbacks and mirror state agrees at every stream split" {
    var recorded: RecordedCallbacks = .{};
    const authority = try Authority.init(testing.allocator, test_size, test_limits, recorded.sinks());
    defer authority.deinit();
    const mirror = try Mirror.init(testing.allocator, test_size, test_limits);
    defer mirror.deinit();

    const stream = "hello\r\nabcé\x07\x1b[6n";
    try authority.write(stream);
    try testing.expectEqual(@as(usize, 1), recorded.reply_count);
    try testing.expectEqualStrings("\x1b[2;5R", recorded.reply_bytes[0..recorded.reply_len]);
    try testing.expectEqual(@as(usize, 1), recorded.bell_count);
    const expected = try authority.cursor();
    try testing.expectEqual(Cursor{ .column = 4, .row = 1 }, expected);
    for (0..stream.len + 1) |split| {
        try mirror.reset();
        try mirror.write(stream[0..split]);
        try mirror.write(stream[split..]);
        try testing.expectEqual(expected, try mirror.cursor());
    }
    try testing.expect(coreFromHandle(mirror).callbacks == null);
}

fn expectEngineLimits(core: *const Core) !void {
    try testing.expectEqual(test_limits.continuation_bytes, try core.get(usize, c.GHOSTTY_TERMINAL_DATA_CONTINUATION_MAX_BYTES));
    try testing.expectEqual(test_limits.scrollback_bytes, try core.get(usize, c.GHOSTTY_TERMINAL_DATA_SCROLLBACK_MAX_BYTES));
    try testing.expectEqual(test_limits.image_bytes / 2, try core.get(u64, c.GHOSTTY_TERMINAL_DATA_KITTY_IMAGE_STORAGE_LIMIT));
    try testing.expect(!try core.get(bool, c.GHOSTTY_TERMINAL_DATA_KITTY_IMAGE_MEDIUM_FILE));
    try testing.expect(!try core.get(bool, c.GHOSTTY_TERMINAL_DATA_KITTY_IMAGE_MEDIUM_SHARED_MEM));
    const directory = try core.get(c.GhosttyString, c.GHOSTTY_TERMINAL_DATA_KITTY_IMAGE_MEDIUM_TEMP_FILE);
    try testing.expectEqual(@as(usize, 0), directory.len);
}

fn exerciseLimits(terminal: anytype) !void {
    const core = coreFromHandle(terminal);
    try expectEngineLimits(core);

    try terminal.write("\x1b[");
    var continuation: [16]u8 = undefined;
    var len: usize = undefined;
    try check(c.ghostty_terminal_continuation_buf(core.terminal, &continuation, continuation.len, &len));
    try testing.expectEqualStrings("\x1b[", continuation[0..len]);
    try terminal.write("?1049h");
    try expectEngineLimits(core);
    try terminal.resize(.{ .grid = .{ .columns = 120, .rows = 32 }, .cell_width_px = 9, .cell_height_px = 16 });
    try testing.expectEqual(@as(u32, 1080), try core.get(u32, c.GHOSTTY_TERMINAL_DATA_WIDTH_PX));
    try terminal.reset();
    try expectEngineLimits(core);
}

test "both roles enforce engine limits before input and across screen changes" {
    var recorded: RecordedCallbacks = .{};
    const authority = try Authority.init(testing.allocator, test_size, test_limits, recorded.sinks());
    defer authority.deinit();
    const mirror = try Mirror.init(testing.allocator, test_size, test_limits);
    defer mirror.deinit();
    try exerciseLimits(authority);
    try exerciseLimits(mirror);
}

test "invalid limits and dimensions are rejected before allocation or mutation" {
    var failing = testing.FailingAllocator.init(testing.allocator, .{ .fail_index = 0 });
    var limits = test_limits;
    limits.continuation_bytes = 0;
    try testing.expectError(error.InvalidValue, Mirror.init(failing.allocator(), test_size, limits));
    limits = test_limits;
    limits.scrollback_bytes = std.math.maxInt(usize);
    try testing.expectError(error.InvalidValue, Mirror.init(failing.allocator(), test_size, limits));
    try testing.expectError(error.InvalidValue, Mirror.init(failing.allocator(), .{ .grid = .{ .columns = 0, .rows = 24 } }, test_limits));
    try testing.expect(!failing.has_induced_failure);

    const mirror = try Mirror.init(testing.allocator, test_size, test_limits);
    defer mirror.deinit();
    var oversized = test_size;
    oversized.cell_width_px = std.math.maxInt(u32);
    try testing.expectError(error.InvalidValue, mirror.resize(oversized));
    try mirror.write("a");
    try testing.expectEqual(Cursor{ .column = 1, .row = 0 }, try mirror.cursor());
}

fn exerciseAllocationSites(allocator: std.mem.Allocator, comptime Handle: type) !void {
    var recorded: RecordedCallbacks = .{};
    const terminal = if (Handle == Authority)
        try Authority.init(allocator, test_size, test_limits, recorded.sinks())
    else
        try Mirror.init(allocator, test_size, test_limits);
    defer terminal.deinit();

    try terminal.write("hello\x07\x1b[6n\r\n");
    try terminal.write("\x1b[?1049hhello\x1b[?1049l\x1b[");
    try terminal.write("2J");
    try terminal.write("\x1b_Ga=t,f=24,s=1,v=1,i=1;AQID\x1b\\");
    try terminal.resize(.{ .grid = .{ .columns = 120, .rows = 32 } });
    try terminal.reset();
    _ = try terminal.cursor();
}

test "authority and mirror clean up after allocation failure at every exercised site" {
    try testing.checkAllAllocationFailures(testing.allocator, exerciseAllocationSites, .{Authority});
    try testing.checkAllAllocationFailures(testing.allocator, exerciseAllocationSites, .{Mirror});
}

test {
    _ = @import("text-test.zig");
}

test "continuation overflow recovers at a fresh parser boundary" {
    var limits = test_limits;
    limits.continuation_bytes = 8;
    const mirror = try Mirror.init(testing.allocator, test_size, limits);
    defer mirror.deinit();
    const core = coreFromHandle(mirror);
    var bytes: [16]u8 = undefined;
    var len: usize = undefined;

    try mirror.write("\x1b]2;unfinished");
    try testing.expectError(error.InvalidValue, check(c.ghostty_terminal_continuation_buf(core.terminal, &bytes, bytes.len, &len)));
    try mirror.write("\x07\x1b[");
    try check(c.ghostty_terminal_continuation_buf(core.terminal, &bytes, bytes.len, &len));
    try testing.expectEqualStrings("\x1b[", bytes[0..len]);
}

test "direct image storage evicts the older image at the per-screen limit" {
    var limits = test_limits;
    limits.image_bytes = 6; // Two screens may each store one RGB pixel.
    const mirror = try Mirror.init(testing.allocator, test_size, limits);
    defer mirror.deinit();
    const core = coreFromHandle(mirror);

    try mirror.write("\x1b_Ga=t,f=24,s=1,v=1,i=1;AQID\x1b\\");
    {
        const graphics = try core.get(c.GhosttyKittyGraphics, c.GHOSTTY_TERMINAL_DATA_KITTY_GRAPHICS);
        try testing.expect(c.ghostty_kitty_graphics_image(graphics, 1) != null);
    }
    try mirror.write("\x1b_Ga=t,f=24,s=1,v=1,i=2;BAUG\x1b\\");
    {
        const graphics = try core.get(c.GhosttyKittyGraphics, c.GHOSTTY_TERMINAL_DATA_KITTY_GRAPHICS);
        try testing.expect(c.ghostty_kitty_graphics_image(graphics, 1) == null);
        try testing.expect(c.ghostty_kitty_graphics_image(graphics, 2) != null);
    }
}

test "zero scrollback retains the live screen without history" {
    var limits = test_limits;
    limits.scrollback_bytes = 0;
    const mirror = try Mirror.init(testing.allocator, test_size, limits);
    defer mirror.deinit();
    for (0..100) |_| try mirror.write("line\r\n");
    const core = coreFromHandle(mirror);
    try testing.expectEqual(@as(usize, 0), try core.get(usize, c.GHOSTTY_TERMINAL_DATA_SCROLLBACK_ROWS));
    try mirror.write("a");
    try testing.expectEqual(Cursor{ .column = 1, .row = 23 }, try mirror.cursor());
}

test "reply sinks cannot re-enter the authority while parsing" {
    const Sink = struct {
        terminal: *Authority = undefined,
        result: Error!void = error.TerminalFailed,

        fn reply(context: *anyopaque, _: []const u8) void {
            const self: *@This() = @ptrCast(@alignCast(context));
            self.result = self.terminal.write("nested");
        }

        fn effect(_: *anyopaque, _: Effect) void {}
    };
    var sink: Sink = .{};
    sink.terminal = try Authority.init(testing.allocator, test_size, test_limits, .{
        .context = &sink,
        .reply = Sink.reply,
        .effect = Sink.effect,
    });
    defer sink.terminal.deinit();

    try sink.terminal.write("a\x1b[6n");
    try testing.expectError(error.ReentrantCall, sink.result);
    try testing.expectEqual(Cursor{ .column = 1, .row = 0 }, try sink.terminal.cursor());
}

test "allocation failure during output invalidates the terminal" {
    var failing = testing.FailingAllocator.init(testing.allocator, .{});
    const mirror = try Mirror.init(failing.allocator(), test_size, test_limits);
    defer mirror.deinit();

    failing.fail_index = failing.alloc_index;
    try testing.expectError(error.OutOfMemory, mirror.write("\x1b[?1049h"));
    try testing.expectError(error.TerminalFailed, mirror.write("a"));
    try testing.expectError(error.TerminalFailed, mirror.cursor());
}

const EffectRecorder = struct {
    const Kind = enum { reply, title, cwd, bell, notification, progress, prompt, clipboard, render_hold };
    const Entry = struct {
        kind: Kind,
        a: [64]u8 = undefined,
        a_len: usize = 0,
        b: [64]u8 = undefined,
        b_len: usize = 0,
        value: i32 = 0,
        tag: u8 = 0,
        token: Effects.ViewToken = 0,
        held: bool = false,
    };

    entries: [64]Entry = undefined,
    count: usize = 0,

    fn sinks(self: *EffectRecorder) Effects.Sinks {
        return .{
            .context = self,
            .reply = recordReply,
            .effect = recordEffect,
            .clipboard_write = recordClipboard,
        };
    }

    fn push(self: *EffectRecorder, kind: Kind) *Entry {
        std.debug.assert(self.count < self.entries.len);
        const entry = &self.entries[self.count];
        entry.* = .{ .kind = kind };
        self.count += 1;
        return entry;
    }

    fn copyInto(destination: []u8, source: []const u8) usize {
        const len = @min(destination.len, source.len);
        @memcpy(destination[0..len], source[0..len]);
        return len;
    }

    fn recordReply(context: *anyopaque, bytes: []const u8) void {
        const self: *EffectRecorder = @ptrCast(@alignCast(context));
        const entry = self.push(.reply);
        entry.a_len = copyInto(&entry.a, bytes);
    }

    fn recordEffect(context: *anyopaque, effect: Effects.Effect) void {
        const self: *EffectRecorder = @ptrCast(@alignCast(context));
        switch (effect) {
            .title => |title| {
                const entry = self.push(.title);
                entry.a_len = copyInto(&entry.a, title);
            },
            .cwd => |cwd| {
                const entry = self.push(.cwd);
                entry.a_len = copyInto(&entry.a, cwd);
            },
            .bell => _ = self.push(.bell),
            .notification => |notification| {
                const entry = self.push(.notification);
                entry.a_len = copyInto(&entry.a, notification.title);
                entry.b_len = copyInto(&entry.b, notification.body);
            },
            .progress => |progress| {
                const entry = self.push(.progress);
                entry.tag = @backingInt(progress.state);
                entry.value = if (progress.percent) |percent| percent else -1;
            },
            .semantic_prompt => |prompt| {
                const entry = self.push(.prompt);
                switch (prompt) {
                    .output_start => |command| entry.a_len = copyInto(&entry.a, command),
                    .command_end => |end| {
                        entry.b_len = copyInto(&entry.b, end.description);
                        entry.value = end.exit_code orelse -1;
                    },
                    else => {},
                }
            },
            .render_hold => |held| {
                const entry = self.push(.render_hold);
                entry.held = held;
            },
        }
    }

    fn recordClipboard(context: *anyopaque, token: Effects.ViewToken, write: Effects.ClipboardWrite) void {
        const self: *EffectRecorder = @ptrCast(@alignCast(context));
        const entry = self.push(.clipboard);
        entry.token = token;
        entry.tag = @intCast(write.contents.len);
        entry.value = @backingInt(write.location);
        if (write.contents.len != 0) {
            entry.a_len = copyInto(&entry.a, write.contents[0].data);
            entry.b_len = copyInto(&entry.b, write.contents[0].mime);
        }
    }
};

const Queued = struct {
    queue: *Effects.Queue,
    authority: *Authority,

    fn init(allocator: std.mem.Allocator) !Queued {
        const queue = try Effects.Queue.init(allocator);
        errdefer queue.deinit(allocator);
        const authority = try Authority.initQueued(allocator, test_size, test_limits, queue);
        return .{ .queue = queue, .authority = authority };
    }

    fn deinit(self: *Queued, allocator: std.mem.Allocator) void {
        self.authority.deinit();
        self.queue.deinit(allocator);
    }
};

test "effects are delivered in engine order exactly once" {
    var queued = try Queued.init(testing.allocator);
    defer queued.deinit(testing.allocator);
    var recorder: EffectRecorder = .{};

    try queued.authority.write("\x1b]2;title\x07\x1b[6n\x07");
    const drain = try queued.authority.drain(recorder.sinks());
    try testing.expect(!drain.reply_overflow);
    try testing.expectEqual(@as(usize, 0), drain.dropped_effects);
    try testing.expectEqual(@as(usize, 3), recorder.count);
    try testing.expectEqual(EffectRecorder.Kind.title, recorder.entries[0].kind);
    try testing.expectEqual(EffectRecorder.Kind.reply, recorder.entries[1].kind);
    try testing.expectEqual(EffectRecorder.Kind.bell, recorder.entries[2].kind);
    try testing.expectEqualStrings("title", recorder.entries[0].a[0..recorder.entries[0].a_len]);

    _ = try queued.authority.drain(recorder.sinks());
    try testing.expectEqual(@as(usize, 3), recorder.count);
}

test "reply fires once" {
    var queued = try Queued.init(testing.allocator);
    defer queued.deinit(testing.allocator);
    var recorder: EffectRecorder = .{};

    try queued.authority.write("\x1b[6n");
    const drain = try queued.authority.drain(recorder.sinks());
    try testing.expect(!drain.reply_overflow);
    try testing.expectEqual(@as(usize, 1), recorder.count);
    try testing.expectEqual(EffectRecorder.Kind.reply, recorder.entries[0].kind);
    try testing.expect(recorder.entries[0].a_len != 0);
}

test "title fires once" {
    var queued = try Queued.init(testing.allocator);
    defer queued.deinit(testing.allocator);
    var recorder: EffectRecorder = .{};

    try queued.authority.write("\x1b]2;hello\x07");
    _ = try queued.authority.drain(recorder.sinks());
    try testing.expectEqual(@as(usize, 1), recorder.count);
    try testing.expectEqual(EffectRecorder.Kind.title, recorder.entries[0].kind);
    try testing.expectEqualStrings("hello", recorder.entries[0].a[0..recorder.entries[0].a_len]);
}

test "cwd fires once" {
    var queued = try Queued.init(testing.allocator);
    defer queued.deinit(testing.allocator);
    var recorder: EffectRecorder = .{};

    try queued.authority.write("\x1b]7;file:///tmp\x07");
    _ = try queued.authority.drain(recorder.sinks());
    try testing.expectEqual(@as(usize, 1), recorder.count);
    try testing.expectEqual(EffectRecorder.Kind.cwd, recorder.entries[0].kind);
    try testing.expectEqualStrings("file:///tmp", recorder.entries[0].a[0..recorder.entries[0].a_len]);
}

test "bell fires once" {
    var queued = try Queued.init(testing.allocator);
    defer queued.deinit(testing.allocator);
    var recorder: EffectRecorder = .{};

    try queued.authority.write("\x07");
    _ = try queued.authority.drain(recorder.sinks());
    try testing.expectEqual(@as(usize, 1), recorder.count);
    try testing.expectEqual(EffectRecorder.Kind.bell, recorder.entries[0].kind);
}

test "notification fires once" {
    var queued = try Queued.init(testing.allocator);
    defer queued.deinit(testing.allocator);
    var recorder: EffectRecorder = .{};

    try queued.authority.write("\x1b]9;hello\x07");
    _ = try queued.authority.drain(recorder.sinks());
    try testing.expectEqual(@as(usize, 1), recorder.count);
    try testing.expectEqual(EffectRecorder.Kind.notification, recorder.entries[0].kind);
    try testing.expectEqualStrings("hello", recorder.entries[0].b[0..recorder.entries[0].b_len]);
}

test "progress fires once" {
    var queued = try Queued.init(testing.allocator);
    defer queued.deinit(testing.allocator);
    var recorder: EffectRecorder = .{};

    try queued.authority.write("\x1b]9;4;1;50\x07");
    _ = try queued.authority.drain(recorder.sinks());
    try testing.expectEqual(@as(usize, 1), recorder.count);
    try testing.expectEqual(EffectRecorder.Kind.progress, recorder.entries[0].kind);
    try testing.expectEqual(@backingInt(Effects.Progress.State.set), recorder.entries[0].tag);
    try testing.expectEqual(@as(i32, 50), recorder.entries[0].value);
}

test "semantic prompt fires once" {
    var queued = try Queued.init(testing.allocator);
    defer queued.deinit(testing.allocator);
    var recorder: EffectRecorder = .{};

    try queued.authority.write("\x1b]133;A\x07");
    _ = try queued.authority.drain(recorder.sinks());
    try testing.expectEqual(@as(usize, 1), recorder.count);
    try testing.expectEqual(EffectRecorder.Kind.prompt, recorder.entries[0].kind);
}

test "clipboard write fires once for the active view" {
    var queued = try Queued.init(testing.allocator);
    defer queued.deinit(testing.allocator);
    var recorder: EffectRecorder = .{};
    queued.queue.setActiveView(7);

    try queued.authority.write("\x1b]52;c;SGVsbG8=\x07");
    _ = try queued.authority.drain(recorder.sinks());
    try testing.expectEqual(@as(usize, 1), recorder.count);
    try testing.expectEqual(EffectRecorder.Kind.clipboard, recorder.entries[0].kind);
    try testing.expectEqual(@as(Effects.ViewToken, 7), recorder.entries[0].token);
    try testing.expectEqual(@backingInt(Effects.ClipboardWrite.Location.standard), recorder.entries[0].value);
    try testing.expectEqualStrings("Hello", recorder.entries[0].a[0..recorder.entries[0].a_len]);
}

test "clipboard read is denied" {
    var queued = try Queued.init(testing.allocator);
    defer queued.deinit(testing.allocator);
    var recorder: EffectRecorder = .{};
    queued.queue.setActiveView(7);

    try queued.authority.write("\x1b]52;c;?\x07");
    const drain = try queued.authority.drain(recorder.sinks());
    try testing.expectEqual(@as(usize, 0), recorder.count);
    try testing.expectEqual(@as(usize, 0), drain.dropped_effects);
}

test "clipboard write is dropped when the view changes before drain" {
    var queued = try Queued.init(testing.allocator);
    defer queued.deinit(testing.allocator);
    var recorder: EffectRecorder = .{};
    queued.queue.setActiveView(7);

    try queued.authority.write("\x1b]52;c;SGVsbG8=\x07");
    queued.queue.setActiveView(8);
    const drain = try queued.authority.drain(recorder.sinks());
    try testing.expectEqual(@as(usize, 0), recorder.count);
    try testing.expectEqual(@as(usize, 1), drain.dropped_effects);
}

test "render hold fires once per transition" {
    var queued = try Queued.init(testing.allocator);
    defer queued.deinit(testing.allocator);
    var recorder: EffectRecorder = .{};

    try queued.authority.write("\x1b[?2026h");
    var drain = try queued.authority.drain(recorder.sinks());
    try testing.expectEqual(@as(usize, 1), recorder.count);
    try testing.expectEqual(EffectRecorder.Kind.render_hold, recorder.entries[0].kind);
    try testing.expect(recorder.entries[0].held);
    try testing.expect(drain.render_held);

    try queued.authority.write("\x1b[?2026l");
    drain = try queued.authority.drain(recorder.sinks());
    try testing.expectEqual(@as(usize, 2), recorder.count);
    try testing.expect(!recorder.entries[1].held);
    try testing.expect(!drain.render_held);
}

test "drain rejects re-entry from a sink" {
    var queued = try Queued.init(testing.allocator);
    defer queued.deinit(testing.allocator);

    const Sink = struct {
        authority: *Authority,
        write_result: Error!void = error.TerminalFailed,
        drain_result: Error!Effects.Drain = error.ReentrantCall,

        fn reply(_: *anyopaque, _: []const u8) void {}
        fn effect(context: *anyopaque, _: Effects.Effect) void {
            const self: *@This() = @ptrCast(@alignCast(context));
            self.write_result = self.authority.write("nested");
            self.drain_result = self.authority.drain(.{
                .context = self,
                .reply = reply,
                .effect = effect,
                .clipboard_write = clipboard,
            });
        }
        fn clipboard(_: *anyopaque, _: Effects.ViewToken, _: Effects.ClipboardWrite) void {}
    };
    var sink: Sink = .{ .authority = queued.authority };
    try queued.authority.write("\x07");
    _ = try queued.authority.drain(.{
        .context = &sink,
        .reply = Sink.reply,
        .effect = Sink.effect,
        .clipboard_write = Sink.clipboard,
    });
    try testing.expectError(error.ReentrantCall, sink.write_result);
    try testing.expectError(error.ReentrantCall, sink.drain_result);
    try testing.expectEqual(Cursor{ .column = 0, .row = 0 }, try queued.authority.cursor());
}

test "mirror never installs callbacks or stages effects" {
    const mirror = try Mirror.init(testing.allocator, test_size, test_limits);
    defer mirror.deinit();

    try mirror.write("\x1b]2;title\x07\x07\x1b]52;c;SGVsbG8=\x07\x1b[?2026h\x1b]133;A\x07");
    const core = coreFromHandle(mirror);
    try testing.expect(core.callbacks == null);
    try testing.expect(core.queue == null);
}

test "mirror has no effect capability" {
    comptime {
        for ([_][]const u8{ "initQueued", "drain", "setActiveView" }) |name| {
            if (@hasDecl(Mirror, name)) @compileError("Mirror must not expose effect capabilities");
        }
    }
}

test "invalid effect registration is rejected without touching output" {
    var queued = try Queued.init(testing.allocator);
    defer queued.deinit(testing.allocator);

    try testing.expectError(error.Unsupported, coreFromHandle(queued.authority).set(9999, null));
    try queued.authority.write("a");
    try testing.expectEqual(Cursor{ .column = 1, .row = 0 }, try queued.authority.cursor());
}

fn exerciseQueuedEffects(allocator: std.mem.Allocator) !void {
    var queued = try Queued.init(allocator);
    defer queued.deinit(allocator);
    queued.queue.setActiveView(7);

    try queued.authority.write("hello\x07\x1b]2;title\x07\x1b]7;file:///tmp\x07\x1b[6n\x1b]9;hi\x07\x1b]9;4;1;50\x07\x1b]133;A\x07\x1b]52;c;SGVsbG8=\x07\x1b[?2026h\x1b[?2026l");
    var recorder: EffectRecorder = .{};
    _ = try queued.authority.drain(recorder.sinks());
}

test "queued authority cleans up after allocation failure at every site" {
    try testing.checkAllAllocationFailures(testing.allocator, exerciseQueuedEffects, .{});
}

test "snapshot mirror compresses history and retains terminal policies" {
    var recorded: RecordedCallbacks = .{};
    const authority = try Authority.init(testing.allocator, test_size, test_limits, recorded.sinks());
    defer authority.deinit();
    for (0..850) |_| try authority.write("synthetic history row\r\n");
    var encoded = try authority.encodeSnapshot(testing.allocator, 256 * 1024);
    defer encoded.deinit();
    const bytes = try testing.allocator.alloc(u8, encoded.len);
    defer testing.allocator.free(bytes);
    for (0..encoded.chunkCount()) |index| {
        const chunk = encoded.chunk(index);
        @memcpy(bytes[index * Snapshot.chunk_bytes ..][0..chunk.len], chunk);
    }
    const mirror = try Mirror.restore(testing.allocator, bytes, .{
        .grid = test_size.grid,
        .limits = test_limits,
        .max_encoded_bytes = bytes.len,
        .max_working_bytes = 16 * 1024 * 1024,
    });
    defer mirror.deinit();
    const core = coreFromHandle(mirror);
    try expectEngineLimits(core);
    const before = try core.get(usize, c.GHOSTTY_TERMINAL_DATA_SCROLLBACK_ROWS);
    var restored_rows: usize = 0;
    while (true) switch (try mirror.restoreNext()) {
        .finished => break,
        .history_page => |rows| {
            restored_rows += rows;
            try testing.expectEqual(before + restored_rows, try core.get(usize, c.GHOSTTY_TERMINAL_DATA_SCROLLBACK_ROWS));
        },
        .image_pixels => return error.UnexpectedImage,
    };
    const expected = try coreFromHandle(authority).get(usize, c.GHOSTTY_TERMINAL_DATA_SCROLLBACK_ROWS);
    try testing.expectEqual(expected, before + restored_rows);
    var usage: c.GhosttyTerminalMemoryUsage = std.mem.zeroes(c.GhosttyTerminalMemoryUsage);
    usage.size = @sizeOf(c.GhosttyTerminalMemoryUsage);
    try check(c.ghostty_terminal_get(core.terminal, c.GHOSTTY_TERMINAL_DATA_MEMORY_USAGE, &usage));
    try testing.expect(usage.compression_supported);
    try testing.expect(usage.primary_compressed_pages > 0);
    try testing.expect(core.callbacks == null);
}

fn joinEncoded(encoded: *const Snapshot.Encoded, allocator: std.mem.Allocator) ![]u8 {
    const bytes = try allocator.alloc(u8, encoded.len);
    errdefer allocator.free(bytes);
    var end: usize = 0;
    for (0..encoded.chunkCount()) |index| {
        const chunk = encoded.chunk(index);
        @memcpy(bytes[end..][0..chunk.len], chunk);
        end += chunk.len;
    }
    try testing.expectEqual(bytes.len, end);
    return bytes;
}

fn encodeCanonical(terminal: c.GhosttyTerminal, allocator: std.mem.Allocator) ![]u8 {
    var encoded = try snapshot.encode(terminal, allocator, 64 * 1024 * 1024);
    defer encoded.deinit();
    return joinEncoded(&encoded, allocator);
}

fn restoreSnapshot(bytes: []const u8, grid: GridSize) !*Mirror {
    return Mirror.restore(testing.allocator, bytes, .{
        .grid = grid,
        .limits = test_limits,
        .max_encoded_bytes = bytes.len,
        .max_working_bytes = 64 * 1024 * 1024,
    });
}

fn finishSnapshot(mirror: *Mirror) !void {
    while (true) switch (try mirror.restoreNext()) {
        .finished => return,
        else => {},
    };
}

fn expectMode(core: *const Core, mode: c.GhosttyMode) !bool {
    var config: c.GhosttyTerminalModeConfig = .{ .mode = mode, .value = false };
    try check(c.ghostty_terminal_get(core.terminal, c.GHOSTTY_TERMINAL_DATA_MODE, &config));
    return config.value;
}

/// Compare the state a snapshot is required to preserve. Raw snapshot bytes
/// are never compared: the canonical re-encode below is the format's stable
/// representation of the same state.
fn expectSameState(expected: *const Core, actual: *const Core) !void {
    const cols = c.GHOSTTY_TERMINAL_DATA_COLS;
    const rows = c.GHOSTTY_TERMINAL_DATA_ROWS;
    try testing.expectEqual(try expected.get(u16, cols), try actual.get(u16, cols));
    try testing.expectEqual(try expected.get(u16, rows), try actual.get(u16, rows));
    try testing.expectEqual(
        try expected.get(u16, c.GHOSTTY_TERMINAL_DATA_CURSOR_X),
        try actual.get(u16, c.GHOSTTY_TERMINAL_DATA_CURSOR_X),
    );
    try testing.expectEqual(
        try expected.get(u16, c.GHOSTTY_TERMINAL_DATA_CURSOR_Y),
        try actual.get(u16, c.GHOSTTY_TERMINAL_DATA_CURSOR_Y),
    );
    try testing.expectEqual(
        try expected.get(bool, c.GHOSTTY_TERMINAL_DATA_CURSOR_PENDING_WRAP),
        try actual.get(bool, c.GHOSTTY_TERMINAL_DATA_CURSOR_PENDING_WRAP),
    );
    try testing.expectEqual(
        try expected.get(bool, c.GHOSTTY_TERMINAL_DATA_CURSOR_VISIBLE),
        try actual.get(bool, c.GHOSTTY_TERMINAL_DATA_CURSOR_VISIBLE),
    );
    try testing.expectEqual(
        try expected.get(c.GhosttyTerminalScreen, c.GHOSTTY_TERMINAL_DATA_ACTIVE_SCREEN),
        try actual.get(c.GhosttyTerminalScreen, c.GHOSTTY_TERMINAL_DATA_ACTIVE_SCREEN),
    );
    try testing.expectEqual(
        try expected.get(usize, c.GHOSTTY_TERMINAL_DATA_TOTAL_ROWS),
        try actual.get(usize, c.GHOSTTY_TERMINAL_DATA_TOTAL_ROWS),
    );
    try testing.expectEqual(
        try expected.get(usize, c.GHOSTTY_TERMINAL_DATA_SCROLLBACK_ROWS),
        try actual.get(usize, c.GHOSTTY_TERMINAL_DATA_SCROLLBACK_ROWS),
    );
    try testing.expectEqual(
        try expected.get(bool, c.GHOSTTY_TERMINAL_DATA_MOUSE_TRACKING),
        try actual.get(bool, c.GHOSTTY_TERMINAL_DATA_MOUSE_TRACKING),
    );
    try testing.expectEqual(
        try expected.get(u8, c.GHOSTTY_TERMINAL_DATA_KITTY_KEYBOARD_FLAGS),
        try actual.get(u8, c.GHOSTTY_TERMINAL_DATA_KITTY_KEYBOARD_FLAGS),
    );

    const expected_style = try expected.get(c.GhosttyStyle, c.GHOSTTY_TERMINAL_DATA_CURSOR_SGR_STYLE);
    const actual_style = try actual.get(c.GhosttyStyle, c.GHOSTTY_TERMINAL_DATA_CURSOR_SGR_STYLE);
    try testing.expectEqualSlices(u8, std.mem.asBytes(&expected_style), std.mem.asBytes(&actual_style));

    const dec_modes = [_]u16{ 5, 6, 7, 12, 25, 1006, 1049, 2004 };
    for (dec_modes) |mode| try testing.expectEqual(try expectMode(expected, mode), try expectMode(actual, mode));
    try testing.expectEqual(try expectMode(expected, 0x8000 | 4), try expectMode(actual, 0x8000 | 4));

    const expected_bytes = try encodeCanonical(expected.terminal, testing.allocator);
    defer testing.allocator.free(expected_bytes);
    const actual_bytes = try encodeCanonical(actual.terminal, testing.allocator);
    defer testing.allocator.free(actual_bytes);
    try testing.expectEqualSlices(u8, expected_bytes, actual_bytes);
}

test "snapshot restore reproduces grid, cursor, attributes and modes" {
    var recorded: RecordedCallbacks = .{};
    const authority = try Authority.init(testing.allocator, test_size, test_limits, recorded.sinks());
    defer authority.deinit();
    for (0..120) |row| {
        try authority.write("\x1b[1;31;44mstyled\x1b[0m wide Ａ ");
        try authority.write(if (row % 2 == 0) "even\r\n" else "odd\r\n");
    }
    try authority.write("\x1b[?6h\x1b[?2004h\x1b[?1006h\x1b[?25l\x1b[?12h\x1b[4m");
    try authority.write("\x1b[?1049h\x1b[?5h\x1b[?7l");
    try authority.write("\x1b[3;7H\x1b[1;3;4;38;2;10;20;30;48;5;208mALT\x1b[0m end");

    var encoded = try authority.encodeSnapshot(testing.allocator, 4 * 1024 * 1024);
    defer encoded.deinit();
    const bytes = try joinEncoded(&encoded, testing.allocator);
    defer testing.allocator.free(bytes);

    const mirror = try restoreSnapshot(bytes, test_size.grid);
    defer mirror.deinit();
    try finishSnapshot(mirror);

    const expected = coreFromHandle(authority);
    const actual = coreFromHandle(mirror);
    try expectSameState(expected, actual);
    try testing.expect(actual.callbacks == null);
}

test "snapshot differential matches a stale revision across resize and screens" {
    var recorded: RecordedCallbacks = .{};
    const authority = try Authority.init(testing.allocator, test_size, test_limits, recorded.sinks());
    defer authority.deinit();
    for (0..90) |row| {
        try authority.write("\x1b[32mhistory\x1b[0m ");
        try authority.write(if (row % 3 == 0) "Ａ" else "x");
        try authority.write("\r\n");
    }
    try authority.write("ready");

    var encoded = try authority.encodeSnapshot(testing.allocator, 4 * 1024 * 1024);
    defer encoded.deinit();
    const bytes = try joinEncoded(&encoded, testing.allocator);
    defer testing.allocator.free(bytes);

    // The snapshot is now stale. The mirror restores it, then catches up with
    // the same ordered writes and resize the authority applied afterwards.
    const revision = "\x1b[?1049h\x1b[Hlive revision\r\n\x1b[1;35mstale\x1b[0m";
    const resized: Size = .{ .grid = .{ .columns = 100, .rows = 30 } };
    try authority.write(revision);
    try authority.resize(resized);
    try authority.write("\x1b[5;20Hafter resize Ａ");

    const mirror = try restoreSnapshot(bytes, test_size.grid);
    defer mirror.deinit();
    try finishSnapshot(mirror);
    try mirror.write(revision);
    try mirror.resize(resized);
    try mirror.write("\x1b[5;20Hafter resize Ａ");

    try expectSameState(coreFromHandle(authority), coreFromHandle(mirror));
}

fn restoreTestOptions(grid: GridSize, encoded_bytes: usize) Snapshot.RestoreOptions {
    return .{
        .grid = grid,
        .limits = test_limits,
        .max_encoded_bytes = encoded_bytes,
        .max_working_bytes = 64 * 1024 * 1024,
    };
}

test "resize before FINISH drops the restore and arms a settled snapshot request" {
    var recorded: RecordedCallbacks = .{};
    const authority = try Authority.init(testing.allocator, test_size, test_limits, recorded.sinks());
    defer authority.deinit();
    for (0..2_000) |_| try authority.write("history row\r\n");
    try authority.write("ready");

    var encoded = try authority.encodeSnapshot(testing.allocator, 4 * 1024 * 1024);
    defer encoded.deinit();
    const bytes = try joinEncoded(&encoded, testing.allocator);
    defer testing.allocator.free(bytes);

    var restore = Restore.begin(
        try Mirror.restore(testing.allocator, bytes, restoreTestOptions(test_size.grid, bytes.len)),
        1_000,
    );
    defer restore.mirror.deinit();

    _ = try restore.next();
    try testing.expect(restore.pending);
    try restore.resize(.{ .grid = .{ .columns = 100, .rows = 30 } }, 1_100);
    try testing.expect(!restore.pending);
    try testing.expect(restore.interrupted);
    try testing.expectError(error.NoValue, restore.next());

    try testing.expect(!restore.takeSnapshotRequest(1_299));
    try testing.expect(restore.takeSnapshotRequest(1_300));
    try testing.expect(!restore.takeSnapshotRequest(1_500));

    // Another resize during the settle window re-arms the request.
    try restore.resize(.{ .grid = .{ .columns = 90, .rows = 28 } }, 1_400);
    try testing.expect(!restore.takeSnapshotRequest(1_599));
    try testing.expect(restore.takeSnapshotRequest(1_600));
}

test "resize after FINISH requests no snapshot" {
    var recorded: RecordedCallbacks = .{};
    const authority = try Authority.init(testing.allocator, test_size, test_limits, recorded.sinks());
    defer authority.deinit();
    try authority.write("done");

    var encoded = try authority.encodeSnapshot(testing.allocator, 4 * 1024 * 1024);
    defer encoded.deinit();
    const bytes = try joinEncoded(&encoded, testing.allocator);
    defer testing.allocator.free(bytes);

    var restore = Restore.begin(
        try Mirror.restore(testing.allocator, bytes, restoreTestOptions(test_size.grid, bytes.len)),
        0,
    );
    defer restore.mirror.deinit();
    while (true) if ((try restore.next()) == .finished) break;
    try testing.expect(!restore.pending);
    try testing.expect(!restore.interrupted);

    try restore.resize(.{ .grid = .{ .columns = 100, .rows = 30 } }, 50);
    try testing.expect(!restore.takeSnapshotRequest(1_000));
    try testing.expectError(error.NoValue, restore.next());
}

test "history is complete after a resize storm interrupts attach restore" {
    var recorded: RecordedCallbacks = .{};
    const authority = try Authority.init(testing.allocator, test_size, test_limits, recorded.sinks());
    defer authority.deinit();
    for (0..1_200) |row| {
        try authority.write("\x1b[32mhistory\x1b[0m ");
        try authority.write(if (row % 4 == 0) "Ａ" else "row");
        try authority.write("\r\n");
    }
    try authority.write("ready");

    var first = try authority.encodeSnapshot(testing.allocator, 4 * 1024 * 1024);
    defer first.deinit();
    const first_bytes = try joinEncoded(&first, testing.allocator);
    defer testing.allocator.free(first_bytes);

    var restore = Restore.begin(
        try Mirror.restore(testing.allocator, first_bytes, restoreTestOptions(test_size.grid, first_bytes.len)),
        1_000,
    );
    defer restore.mirror.deinit();
    _ = try restore.next();

    const grids = [_]GridSize{
        .{ .columns = 100, .rows = 30 },
        .{ .columns = 90, .rows = 28 },
        .{ .columns = 120, .rows = 40 },
        .{ .columns = 70, .rows = 22 },
        .{ .columns = 110, .rows = 34 },
        .{ .columns = 80, .rows = 24 },
    };

    var now_ms: u64 = 1_000;
    for (grids, 0..) |grid, index| {
        now_ms += 37;
        var line_buffer: [48]u8 = undefined;
        const line = try std.fmt.bufPrint(&line_buffer, "storm row {d} Ａ\r\n", .{index});
        try authority.resize(.{ .grid = grid });
        try authority.write(line);
        try restore.resize(.{ .grid = grid }, now_ms);
        try restore.write(line);
        try testing.expectError(error.NoValue, restore.next());
        try testing.expect(!restore.takeSnapshotRequest(now_ms + 199));
    }

    try testing.expect(restore.takeSnapshotRequest(now_ms + 200));

    var second = try authority.encodeSnapshot(testing.allocator, 4 * 1024 * 1024);
    defer second.deinit();
    const second_bytes = try joinEncoded(&second, testing.allocator);
    defer testing.allocator.free(second_bytes);

    const fresh = try Mirror.restore(
        testing.allocator,
        second_bytes,
        restoreTestOptions(grids[grids.len - 1], second_bytes.len),
    );
    const old = restore.mirror;
    restore.adopt(fresh, now_ms + 200);
    old.deinit();

    while (true) if ((try restore.next()) == .finished) break;
    try expectSameState(coreFromHandle(authority), coreFromHandle(restore.mirror));
}

const test_theme_dark: Theme = Theme.initAnsi(
    .{ .r = 0xE6, .g = 0xE9, .b = 0xEC },
    .{ .r = 0x12, .g = 0x16, .b = 0x1B },
    .{ .r = 0x7F, .g = 0xD1, .b = 0xC1 },
    .{
        .{ .r = 0x8A, .g = 0x96, .b = 0xA3 },
        .{ .r = 0xF0, .g = 0x7A, .b = 0x82 },
        .{ .r = 0x8F, .g = 0xD1, .b = 0x7A },
        .{ .r = 0xE9, .g = 0xC4, .b = 0x6A },
        .{ .r = 0x7A, .g = 0xB8, .b = 0xFF },
        .{ .r = 0xC9, .g = 0x9B, .b = 0xF0 },
        .{ .r = 0x6F, .g = 0xD4, .b = 0xD4 },
        .{ .r = 0xD5, .g = 0xDA, .b = 0xE0 },
        .{ .r = 0x74, .g = 0x81, .b = 0x8E },
        .{ .r = 0xFF, .g = 0x9A, .b = 0xA0 },
        .{ .r = 0xA8, .g = 0xE6, .b = 0x92 },
        .{ .r = 0xF5, .g = 0xD8, .b = 0x8A },
        .{ .r = 0x9A, .g = 0xCC, .b = 0xFF },
        .{ .r = 0xDD, .g = 0xB8, .b = 0xFF },
        .{ .r = 0x8F, .g = 0xE8, .b = 0xE8 },
        .{ .r = 0xFF, .g = 0xFF, .b = 0xFF },
    },
    .dark,
);

const ReplyRecorder = struct {
    bytes: [64]u8 = undefined,
    len: usize = 0,
    count: usize = 0,

    fn sinks(self: *ReplyRecorder) Effects.Sinks {
        return .{
            .context = self,
            .reply = record,
            .effect = ignoreEffect,
            .clipboard_write = ignoreClipboard,
        };
    }

    fn record(context: *anyopaque, bytes: []const u8) void {
        const self: *ReplyRecorder = @ptrCast(@alignCast(context));
        self.count += 1;
        self.len = @min(bytes.len, self.bytes.len);
        @memcpy(self.bytes[0..self.len], bytes[0..self.len]);
    }

    fn ignoreEffect(_: *anyopaque, _: Effects.Effect) void {}
    fn ignoreClipboard(_: *anyopaque, _: Effects.ViewToken, _: Effects.ClipboardWrite) void {}

    fn reset(self: *ReplyRecorder) void {
        self.len = 0;
        self.count = 0;
    }

    fn text(self: *const ReplyRecorder) []const u8 {
        return self.bytes[0..self.len];
    }
};

test "authority answers color scheme queries with the declared theme" {
    const queue = try Effects.Queue.init(testing.allocator);
    defer queue.deinit(testing.allocator);
    const authority = try Authority.initQueued(testing.allocator, test_size, test_limits, queue);
    defer authority.deinit();

    var recorder: ReplyRecorder = .{};
    const sinks = recorder.sinks();

    try authority.write("\x1b[?996n");
    _ = try authority.drain(sinks);
    try testing.expectEqualStrings("\x1b[?997;2n", recorder.text());
    recorder.reset();

    try authority.setTheme(test_theme_dark);
    _ = try authority.drain(sinks);
    try testing.expectEqual(@as(usize, 0), recorder.count);

    try authority.write("\x1b[?996n");
    _ = try authority.drain(sinks);
    try testing.expectEqual(@as(usize, 1), recorder.count);
    try testing.expectEqualStrings("\x1b[?997;1n", recorder.text());
}

test "a scheme change reports once to a program that enabled mode 2031" {
    const queue = try Effects.Queue.init(testing.allocator);
    defer queue.deinit(testing.allocator);
    const authority = try Authority.initQueued(testing.allocator, test_size, test_limits, queue);
    defer authority.deinit();

    var recorder: ReplyRecorder = .{};
    const sinks = recorder.sinks();

    try authority.write("\x1b[?2031h");
    _ = try authority.drain(sinks);
    recorder.reset();

    try authority.setTheme(test_theme_dark);
    _ = try authority.drain(sinks);
    try testing.expectEqual(@as(usize, 1), recorder.count);
    try testing.expectEqualStrings("\x1b[?997;1n", recorder.text());
    recorder.reset();

    // A second application of the same scheme, even with different colors,
    // must not repeat the notification.
    var same_scheme = test_theme_dark;
    same_scheme.background = .{ .r = 0, .g = 0, .b = 0 };
    try authority.setTheme(same_scheme);
    _ = try authority.drain(sinks);
    try testing.expectEqual(@as(usize, 0), recorder.count);

    var light = test_theme_dark;
    light.scheme = .light;
    try authority.setTheme(light);
    _ = try authority.drain(sinks);
    try testing.expectEqual(@as(usize, 1), recorder.count);
    try testing.expectEqualStrings("\x1b[?997;2n", recorder.text());
}

test "the declared theme becomes the engine's default colors" {
    const queue = try Effects.Queue.init(testing.allocator);
    defer queue.deinit(testing.allocator);
    const authority = try Authority.initQueued(testing.allocator, test_size, test_limits, queue);
    defer authority.deinit();
    try authority.setTheme(test_theme_dark);

    const core = coreFromHandle(authority);
    const foreground = try core.get(c.GhosttyColorRgb, c.GHOSTTY_TERMINAL_DATA_COLOR_FOREGROUND);
    const background = try core.get(c.GhosttyColorRgb, c.GHOSTTY_TERMINAL_DATA_COLOR_BACKGROUND);
    const cursor = try core.get(c.GhosttyColorRgb, c.GHOSTTY_TERMINAL_DATA_COLOR_CURSOR);
    try testing.expectEqual(test_theme_dark.foreground.r, foreground.r);
    try testing.expectEqual(test_theme_dark.background.g, background.g);
    try testing.expectEqual(test_theme_dark.cursor.b, cursor.b);

    var palette: [256]c.GhosttyColorRgb = undefined;
    try check(c.ghostty_terminal_get(
        core.terminal,
        c.GHOSTTY_TERMINAL_DATA_COLOR_PALETTE,
        &palette,
    ));
    for (test_theme_dark.paletteSlice(), 0..) |expected, index| {
        try testing.expectEqual(expected.r, palette[index].r);
        try testing.expectEqual(expected.g, palette[index].g);
        try testing.expectEqual(expected.b, palette[index].b);
    }
}

test "authority applies 256-entry palettes for OSC 4 queries and restores omitted defaults" {
    const queue = try Effects.Queue.init(testing.allocator);
    defer queue.deinit(testing.allocator);
    const authority = try Authority.initQueued(testing.allocator, test_size, test_limits, queue);
    defer authority.deinit();

    const core = coreFromHandle(authority);
    var baseline: [256]c.GhosttyColorRgb = undefined;
    try check(c.ghostty_terminal_get(
        core.terminal,
        c.GHOSTTY_TERMINAL_DATA_COLOR_PALETTE_DEFAULT,
        &baseline,
    ));

    var extended = test_theme_dark;
    extended.palette_len = Theme.max_palette_len;
    for (16..Theme.max_palette_len) |i| {
        extended.palette[i] = .{
            .r = @truncate(i),
            .g = @truncate(255 - i),
            .b = @truncate((i * 3) & 0xff),
        };
    }
    extended.palette[16] = .{ .r = 0x12, .g = 0x34, .b = 0x56 };
    extended.palette[232] = .{ .r = 0xDE, .g = 0xAD, .b = 0xBE };
    extended.palette[255] = .{ .r = 0xCA, .g = 0xFE, .b = 0x42 };

    try authority.setTheme(extended);

    var recorder: ReplyRecorder = .{};
    const sinks = recorder.sinks();
    const examples = [_]struct { query: []const u8, reply: []const u8 }{
        .{ .query = "\x1b]4;16;?\x1b\\", .reply = "\x1b]4;16;rgb:1212/3434/5656\x1b\\" },
        .{ .query = "\x1b]4;232;?\x1b\\", .reply = "\x1b]4;232;rgb:dede/adad/bebe\x1b\\" },
        .{ .query = "\x1b]4;255;?\x1b\\", .reply = "\x1b]4;255;rgb:caca/fefe/4242\x1b\\" },
    };
    for (examples) |example| {
        recorder.reset();
        try authority.write(example.query);
        _ = try authority.drain(sinks);
        try testing.expectEqual(@as(usize, 1), recorder.count);
        try testing.expectEqualStrings(example.reply, recorder.text());
    }

    // Switching back to a 16-entry theme restores the engine's conventional
    // defaults for indices 16..255 instead of leaking the prior 256-entry theme.
    try authority.setTheme(test_theme_dark);
    var after: [256]c.GhosttyColorRgb = undefined;
    try check(c.ghostty_terminal_get(
        core.terminal,
        c.GHOSTTY_TERMINAL_DATA_COLOR_PALETTE,
        &after,
    ));
    for ([_]usize{ 16, 232, 255 }) |idx| {
        try testing.expectEqual(baseline[idx].r, after[idx].r);
        try testing.expectEqual(baseline[idx].g, after[idx].g);
        try testing.expectEqual(baseline[idx].b, after[idx].b);
    }
}

test "authority answers foreground, background, cursor and palette queries with the theme" {
    const queue = try Effects.Queue.init(testing.allocator);
    defer queue.deinit(testing.allocator);
    const authority = try Authority.initQueued(testing.allocator, test_size, test_limits, queue);
    defer authority.deinit();
    try authority.setTheme(test_theme_dark);

    var recorder: ReplyRecorder = .{};
    const sinks = recorder.sinks();
    const examples = [_]struct { query: []const u8, reply: []const u8 }{
        .{ .query = "\x1b]10;?\x1b\\", .reply = "\x1b]10;rgb:e6e6/e9e9/ecec\x1b\\" },
        .{ .query = "\x1b]11;?\x1b\\", .reply = "\x1b]11;rgb:1212/1616/1b1b\x1b\\" },
        .{ .query = "\x1b]12;?\x1b\\", .reply = "\x1b]12;rgb:7f7f/d1d1/c1c1\x1b\\" },
        .{ .query = "\x1b]4;1;?\x1b\\", .reply = "\x1b]4;1;rgb:f0f0/7a7a/8282\x1b\\" },
    };
    for (examples) |example| {
        recorder.reset();
        try authority.write(example.query);
        _ = try authority.drain(sinks);
        try testing.expectEqual(@as(usize, 1), recorder.count);
        try testing.expectEqualStrings(example.reply, recorder.text());
    }
}

test "a theme report that cannot be staged fails rather than truncate the child's input" {
    const queue = try Effects.Queue.init(testing.allocator);
    defer queue.deinit(testing.allocator);
    const authority = try Authority.initQueued(testing.allocator, test_size, test_limits, queue);
    defer authority.deinit();

    var recorder: ReplyRecorder = .{};
    try authority.write("\x1b[?2031h");
    _ = try authority.drain(recorder.sinks());

    const filler = try testing.allocator.alloc(u8, Effects.Queue.reply_limit - 1);
    defer testing.allocator.free(filler);
    @memset(filler, 'x');
    queue.appendReply(filler);
    try testing.expect(!queue.reply_overflow);

    try testing.expectError(error.OutOfSpace, authority.setTheme(test_theme_dark));
    try testing.expect(queue.reply_overflow);
}
