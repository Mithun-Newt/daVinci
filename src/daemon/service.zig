//! Local daemon service: accept authenticated peers, run the HELLO/WELCOME
//! bootstrap and bound per-connection state on the one kqueue loop.

const std = @import("std");
const c = std.c;

/// `_NSGetExecutablePath` keeps returning the launch path after the file is
/// removed, so a failed `access` means the program is gone.
fn executableExists() bool {
    var buffer: [c.PATH_MAX]u8 = undefined;
    var size: u32 = buffer.len;
    if (c._NSGetExecutablePath(&buffer, &size) != 0) return true;
    return c.access(@ptrCast(&buffer), c.X_OK) == 0;
}
const limits = @import("protocol").limits;
const protocol = @import("protocol");
const model = @import("model");
const pty = @import("pty");
const event_loop = @import("event-loop.zig");
const panes = @import("panes.zig");
const attach = @import("attach.zig");
const input_mod = @import("input.zig");
const slow_clients = @import("slow-clients.zig");
const socket = @import("socket.zig");
const peer = @import("peer.zig");
const handshake = @import("handshake.zig");
const requests = @import("requests.zig");
const scripting = @import("scripting.zig");
const subscriptions = @import("subscriptions.zig");
const lifecycle = @import("lifecycle.zig");
const signals = @import("signals.zig");
const terminal = @import("terminal");
const persist = @import("persist");

const EventLoop = event_loop.EventLoop;
const ControlHandle = event_loop.ControlHandle;
const PaneHandle = event_loop.PaneHandle;
const ControlReady = event_loop.ControlReady;
const Stop = event_loop.Stop;

pub const Options = struct {
    daemon_id: ?[16]u8 = null,
    engine_build_id: []const u8 = handshake.default_engine_build_id,
    advertised_limits: handshake.Limits = .{},
    handshake_deadline_ms: u64 = limits.handshake_deadline_ms,
    partial_frame_deadline_ms: u64 = limits.partial_frame_deadline_ms,
    /// Environment inherited by the daemon at startup, used only to build a
    /// pane's login shell. Tests that never run a program leave it empty.
    inherited_env: []const [*:0]const u8 = &.{},
    /// Passed to the shell as `DAVINCI_SOCKET`.
    socket_path: []const u8 = "",
    /// Injected by tests so a control request does not start the user's shell.
    spawn: ?Spawn = null,
    default_size: pty.Size = .{ .cols = 80, .rows = 24 },
    /// Borrows the daemon state directory for the last theme record. Null
    /// keeps the theme in memory only, which is what a test without a state
    /// directory asks for.
    theme_store: ?persist.ThemeStore = null,
};

pub const ThemeLoad = enum { missing, loaded, corrupt };

/// A control request may need a terminal. Production spawns a login shell and
/// hands back the child; a test may open a bare PTY with no child process.
pub const Spawn = struct {
    context: ?*anyopaque,
    run: *const fn (context: ?*anyopaque, allocator: std.mem.Allocator, request: SpawnRequest) anyerror!Spawned,
};

pub const SpawnRequest = struct {
    pane: model.Id,
    cwd: ?[:0]const u8,
    size: pty.Size,
};

pub const Spawned = union(enum) {
    child: pty.Child,
    device: pty.Pty,
};

pub const StopReason = union(enum) {
    signal: c_int,
    request,
    /// This daemon's program file was deleted or replaced on disk, so it can
    /// no longer start a pane. With no live pane it stops, and the next client
    /// starts the installed daemon in its place.
    executable_missing,
};

/// A control response must fit `limits.control_json_max`. JSON escaping can
/// expand one byte sixfold, so this leaves room for the envelope with margin.
pub const max_read_text_bytes: u32 = 40 * 1024;

const Attachment = struct {
    pane: *panes.Pane,
    attachment: attach.Attachment,
    pane_subscription: u64,
    peer: *Peer,
    live: *slow_clients.Table,
    allocator: std.mem.Allocator,
    end_sent: bool = false,
    dead: bool = false,
};

/// One asynchronous `pane.wait` owned by a connection. The request stays in
/// that peer's table until it matches, expires or the connection leaves.
const PendingWait = struct {
    request_id: u64,
    pane: *panes.Pane,
    wait: scripting.Wait,
};

pub const Peer = struct {
    connection: peer.Connection,
    handle: ControlHandle,
    requests: requests.Table = .{},
    subscriptions: subscriptions.Table = .{},
    live: slow_clients.Table = .{},
    attachments: [subscriptions.max_streams]?*Attachment = @splat(null),
    waits: [requests.max_outstanding]?PendingWait = @splat(null),
};

pub const Service = struct {
    allocator: std.mem.Allocator,
    loop: EventLoop,
    listener: socket.Listener,
    listener_handle: ControlHandle,
    peers: [limits.clients_max]?*Peer = @splat(null),
    pane_slots: [limits.panes_max]?*panes.Pane = @splat(null),
    scratch: [limits.pty_read_budget]u8 = undefined,
    daemon_id: [16]u8,
    engine_build_id: []const u8,
    advertised_limits: handshake.Limits,
    handshake_deadline_ms: u64,
    partial_frame_deadline_ms: u64,
    inherited_env: []const [*:0]const u8,
    socket_path: []const u8,
    spawn: ?Spawn,
    default_size: pty.Size,
    state: model.State,
    stop_reason: ?StopReason = null,
    wake: ?*signals.Relay = null,
    wake_handle: ?ControlHandle = null,
    input: input_mod.Input,
    /// The last theme any client declared, applied to every live pane and
    /// every pane created afterwards.
    theme: ?terminal.Theme = null,
    theme_store: ?persist.ThemeStore = null,
    theme_load: ThemeLoad = .missing,

    /// Takes ownership of `listener` on success. On error the caller still
    /// owns it and must close it.
    pub fn init(allocator: std.mem.Allocator, listener: socket.Listener, options: Options) !Service {
        if (!handshake.validEngineId(options.engine_build_id)) return error.InvalidEngineId;
        var daemon_id = options.daemon_id orelse blk: {
            var id: [16]u8 = undefined;
            c.arc4random_buf(&id, id.len);
            break :blk id;
        };
        if (std.mem.allEqual(u8, &daemon_id, 0)) daemon_id[15] = 1;

        var loop = try EventLoop.init(allocator);
        errdefer loop.deinit();
        const listener_handle = try loop.watchControl(listener.fd);
        errdefer loop.unwatchControl(listener_handle) catch {};

        var seed: [std.Random.DefaultCsprng.secret_seed_length]u8 = undefined;
        c.arc4random_buf(&seed, seed.len);
        var csprng = std.Random.DefaultCsprng.init(seed);
        var state = model.State.init(allocator, csprng.random());
        errdefer state.deinit();

        var theme: ?terminal.Theme = null;
        var theme_load: ThemeLoad = .missing;
        if (options.theme_store) |store| {
            switch (store.load()) {
                .loaded => |record| {
                    theme = themeFromRecord(record);
                    theme_load = .loaded;
                },
                .corrupt => theme_load = .corrupt,
                .missing => {},
            }
        }

        return .{
            .allocator = allocator,
            .loop = loop,
            .listener = listener,
            .listener_handle = listener_handle,
            .daemon_id = daemon_id,
            .engine_build_id = options.engine_build_id,
            .advertised_limits = options.advertised_limits,
            .handshake_deadline_ms = options.handshake_deadline_ms,
            .partial_frame_deadline_ms = options.partial_frame_deadline_ms,
            .inherited_env = options.inherited_env,
            .socket_path = options.socket_path,
            .spawn = options.spawn,
            .default_size = options.default_size,
            .state = state,
            .input = input_mod.Input.init(allocator, .{}),
            .theme = theme,
            .theme_store = options.theme_store,
            .theme_load = theme_load,
        };
    }

    pub fn deinit(self: *Service) void {
        // Peers hold subscriptions to pane runtimes; detach them before the
        // runtimes are freed.
        for (&self.peers) |*slot| {
            const entry = slot.* orelse continue;
            self.loop.unwatchControl(entry.handle) catch {};
            self.endPeerAttachments(entry);
            self.endPeerWaits(entry);
            self.input.forget(inputKey(entry));
            entry.live.deinit(self.allocator);
            entry.subscriptions.deinit(self.allocator);
            entry.requests.clear();
            entry.connection.deinit(self.allocator);
            self.allocator.destroy(entry);
            slot.* = null;
        }
        for (&self.pane_slots) |*slot| {
            if (slot.*) |pane| {
                pane.deinit();
                slot.* = null;
            }
        }
        self.input.deinit();
        self.state.deinit();
        if (self.wake_handle) |handle| self.loop.unwatchControl(handle) catch {};
        self.loop.unwatchControl(self.listener_handle) catch {};
        self.loop.deinit();
        self.listener.close();
        self.* = undefined;
    }

    pub fn peerCount(self: *const Service) usize {
        var count: usize = 0;
        for (self.peers) |slot| if (slot != null) {
            count += 1;
        };
        return count;
    }

    pub fn revision(self: *const Service) u64 {
        return self.state.revision;
    }

    pub fn stopReason(self: *const Service) ?StopReason {
        return self.stop_reason;
    }

    /// Whether the last theme record was loaded, absent or unreadable. A
    /// corrupt record is reported once by the caller without its values.
    pub fn themeLoad(self: *const Service) ThemeLoad {
        return self.theme_load;
    }

    /// Borrow a signal relay's read end as a control descriptor. The relay
    /// outlives the service; draining it records the stop reason.
    pub fn watchWake(self: *Service, relay: *signals.Relay) !void {
        if (self.wake_handle != null) return error.AlreadyWatchingWake;
        const handle = try self.loop.watchControl(relay.read_fd);
        self.wake = relay;
        self.wake_handle = handle;
    }

    /// Close every authenticated or handshaking peer. Panes are terminated by
    /// their owning task before this is used on a clean stop.
    pub fn disconnectAll(self: *Service) usize {
        var count: usize = 0;
        for (&self.peers) |*slot| {
            if (slot.*) |entry| {
                self.closePeer(entry.handle);
                count += 1;
            }
        }
        return count;
    }

    /// A pane that cannot start leaves the client with nothing to show. When
    /// the cause is this daemon's own program having been deleted (a moved or
    /// rebuilt install, or a removed build folder), keeping the daemon alive
    /// only repeats the failure. With no open window it stops after replying, so
    /// the client's reconnect starts a daemon that can spawn; with live panes it
    /// keeps draining them (Rule 5) and says why new panes fail.
    fn replySpawnFailed(self: *Service, entry: *Peer, request_id: u64) !void {
        if (!executableExists()) {
            // Closed panes held only for undo do not count: nobody sees them.
            if (self.state.windows.items.len == 0 and self.stop_reason == null) {
                self.stop_reason = .executable_missing;
                return self.replyError(entry, request_id, "internal", "The background service was moved or deleted and is restarting. Try again.");
            }
            return self.replyError(entry, request_id, "internal", "The background service was moved or deleted. Quit daVinci's sessions and reopen it to start new panes.");
        }
        return self.replyError(entry, request_id, "internal", "The pane could not be started.");
    }

    pub fn paneCount(self: *const Service) usize {
        var count: usize = 0;
        for (self.pane_slots) |slot| {
            if (slot != null) count += 1;
        }
        return count;
    }

    fn freePaneSlot(self: *Service) ?usize {
        for (&self.pane_slots, 0..) |*slot, index| {
            if (slot.* == null) return index;
        }
        return null;
    }

    fn findPaneRuntime(self: *Service, handle: PaneHandle) ?*panes.Pane {
        for (&self.pane_slots) |*slot| {
            if (slot.*) |pane| {
                if (pane.handle) |owned| if (owned == handle) return pane;
            }
        }
        return null;
    }

    fn removePaneRuntime(self: *Service, handle: PaneHandle) ?*panes.Pane {
        for (&self.pane_slots) |*slot| {
            if (slot.*) |pane| {
                if (pane.handle) |owned| if (owned == handle) {
                    slot.* = null;
                    return pane;
                };
            }
        }
        return null;
    }

    fn findPaneById(self: *Service, id: model.Id) ?*panes.Pane {
        for (&self.pane_slots) |*slot| {
            if (slot.*) |pane| if (pane.id == id) return pane;
        }
        return null;
    }

    /// Adopts a spawned child as an authoritative pane. The service takes
    /// ownership of the child and its runtime on success. A failure before
    /// adoption leaves the caller owning `child`, which is aborted here.
    pub fn spawnPane(self: *Service, id: model.Id, child: pty.Child) !*panes.Pane {
        var owned = child;
        const slot = self.freePaneSlot() orelse {
            owned.abort();
            return error.PaneLimit;
        };
        const runtime = panes.Pane.create(self.allocator, &self.loop, id, owned.pty.size, self.theme) catch |err| {
            owned.abort();
            return err;
        };
        errdefer runtime.deinit();
        const handle = self.loop.addChild(owned) catch |err| {
            owned.abort();
            return err;
        };
        runtime.attachHandle(handle);
        // Best effort: a later close may signal the session, but an
        // unprovable identity simply means the pane is left alone.
        if (pty.termination.Session.capture(event_loop.EventLoop.paneGeneration(handle), owned.pid)) |session| {
            self.loop.identifyPane(handle, session) catch {};
        } else |_| {}
        self.pane_slots[slot] = runtime;
        return runtime;
    }

    /// Adopts an already opened PTY with no child process. Control tests use
    /// this so a create request never starts the user's login shell.
    pub fn adoptDevicePane(self: *Service, id: model.Id, device: pty.Pty) !*panes.Pane {
        var owned = device;
        const slot = self.freePaneSlot() orelse {
            owned.close();
            return error.PaneLimit;
        };
        const runtime = panes.Pane.create(self.allocator, &self.loop, id, owned.size, self.theme) catch |err| {
            owned.close();
            return err;
        };
        errdefer runtime.deinit();
        const handle = self.loop.addPane(owned) catch |err| {
            owned.close();
            return err;
        };
        runtime.attachHandle(handle);
        self.pane_slots[slot] = runtime;
        return runtime;
    }

    /// Registers a pane already attached to this service's loop. Used by
    /// owners that built the PTY and runtime together before handing them off.
    pub fn adoptPaneRuntime(self: *Service, runtime: *panes.Pane) !void {
        if (runtime.loop != &self.loop) return error.ForeignPaneLoop;
        const slot = self.freePaneSlot() orelse return error.PaneLimit;
        self.pane_slots[slot] = runtime;
    }

    /// Waits for readiness once, services every reported control, then
    /// re-evaluates pending waits against the output and exit state they saw.
    pub fn step(self: *Service, timeout: ?*const c.timespec) !void {
        var sink: Sink = .{ .service = self };
        try self.loop.runOnce(timeout, &sink);
        self.evaluateWaits(peer.monotonicMs());
    }

    pub fn run(self: *Service) !void {
        while (true) {
            if (self.stop_reason != null) {
                self.flushAllPeers();
                return;
            }
            const now = peer.monotonicMs();
            self.closeExpired(now);
            self.expireCloses(now);
            var timeout: ?*const c.timespec = null;
            var timeout_value: c.timespec = undefined;
            if (self.nextDeadline()) |deadline| {
                const delta = if (deadline > now) deadline - now else 0;
                timeout_value = .{
                    .sec = @intCast(delta / 1000),
                    .nsec = @intCast((delta % 1000) * std.time.ns_per_ms),
                };
                timeout = &timeout_value;
            }
            try self.step(timeout);
        }
    }

    fn flushAllPeers(self: *Service) void {
        for (&self.peers) |*slot| {
            const entry = slot.* orelse continue;
            _ = entry.connection.flush() catch {
                self.closePeer(entry.handle);
                continue;
            };
            self.loop.setControlWrite(entry.handle, entry.connection.hasPendingWrite()) catch {
                self.closePeer(entry.handle);
            };
        }
    }

    fn nextDeadline(self: *const Service) ?u64 {
        var earliest = self.state.nextCloseDeadline();
        for (self.peers) |slot| {
            const entry = slot orelse continue;
            if (entry.connection.nextDeadline()) |deadline|
                earliest = if (earliest) |current| @min(current, deadline) else deadline;
            for (entry.waits) |pending| {
                const pending_wait = pending orelse continue;
                earliest = if (earliest) |current| @min(current, pending_wait.wait.deadline_ms) else pending_wait.wait.deadline_ms;
            }
        }
        return earliest;
    }

    /// Complete every pending wait that now matches or has reached its
    /// deadline. Evaluation runs once per loop turn, never on a timer thread.
    fn evaluateWaits(self: *Service, now_ms: u64) void {
        for (&self.peers) |*peer_slot| {
            const entry = peer_slot.* orelse continue;
            for (&entry.waits) |*slot| {
                const pending = slot.* orelse continue;
                const outcome = pending.wait.evaluate(
                    self.allocator,
                    scriptTarget(pending.pane),
                    now_ms,
                ) catch {
                    var failed = slot.*.?;
                    const request_id = failed.request_id;
                    failed.wait.deinit();
                    slot.* = null;
                    _ = entry.requests.remove(request_id);
                    self.replyError(entry, request_id, "internal", "The wait could not be evaluated.") catch {
                        self.closePeer(entry.handle);
                    };
                    if (peer_slot.* == null) break;
                    continue;
                };
                if (std.meta.activeTag(outcome) == .pending) continue;
                self.finishWait(entry, slot, outcome);
                if (peer_slot.* == null) break;
            }
            if (peer_slot.* == null) continue;
            if (entry.connection.hasPendingWrite()) {
                self.loop.setControlWrite(entry.handle, true) catch {
                    self.closePeer(entry.handle);
                };
            }
        }
    }

    fn finishWait(self: *Service, entry: *Peer, slot: *?PendingWait, outcome: scripting.WaitStatus) void {
        var pending = slot.* orelse return;
        const request_id = pending.request_id;
        pending.wait.deinit();
        slot.* = null;
        _ = entry.requests.remove(request_id);
        self.replyWaitOutcome(entry, request_id, outcome) catch {
            self.closePeer(entry.handle);
        };
    }

    fn expireCloses(self: *Service, now: u64) void {
        var batch: model.closing.TerminationBatch = .{};
        self.state.expire(now, &batch);
        for (batch.items()) |id| self.releaseTerminal(id);
    }

    fn closeExpired(self: *Service, now: u64) void {
        for (&self.peers) |*slot| {
            const entry = slot.* orelse continue;
            if (!entry.connection.expired(now)) continue;
            self.closePeer(entry.handle);
        }
    }

    fn closePeer(self: *Service, handle: ControlHandle) void {
        for (&self.peers) |*slot| {
            const entry = slot.* orelse continue;
            if (entry.handle != handle) continue;
            self.loop.unwatchControl(handle) catch {};
            self.endPeerAttachments(entry);
            self.endPeerWaits(entry);
            self.input.forget(inputKey(entry));
            entry.live.deinit(self.allocator);
            entry.subscriptions.deinit(self.allocator);
            entry.requests.clear();
            entry.connection.deinit(self.allocator);
            self.allocator.destroy(entry);
            slot.* = null;
            return;
        }
    }

    fn endPeerAttachments(self: *Service, entry: *Peer) void {
        for (&entry.attachments) |*slot| {
            const attachment = slot.* orelse continue;
            if (!attachment.dead) {
                attachment.pane.unsubscribe(attachment.pane_subscription);
                entry.subscriptions.end(self.allocator, attachment.attachment.stream_id);
                entry.live.remove(self.allocator, attachment.attachment.stream_id);
            }
            attachment.attachment.deinit();
            self.allocator.destroy(attachment);
            slot.* = null;
        }
    }

    fn endPeerWaits(_: *Service, entry: *Peer) void {
        for (&entry.waits) |*slot| {
            const pending = slot.* orelse continue;
            var owned = pending;
            owned.wait.deinit();
            slot.* = null;
        }
    }

    /// A closing pane must not leave a wait holding freed authority memory.
    fn cancelPaneWaits(self: *Service, id: model.Id) void {
        for (&self.peers) |*peer_slot| {
            const entry = peer_slot.* orelse continue;
            for (&entry.waits) |*slot| {
                const pending = slot.* orelse continue;
                if (pending.pane.id != id) continue;
                const request_id = pending.request_id;
                var owned = pending;
                owned.wait.deinit();
                slot.* = null;
                _ = entry.requests.remove(request_id);
                self.replyError(entry, request_id, "not_found", "Pane not found.") catch {};
            }
        }
    }

    fn endPaneAttachments(self: *Service, pane: *panes.Pane) void {
        for (&self.peers) |*slot| {
            const entry = slot.* orelse continue;
            for (&entry.attachments) |*attachment_slot| {
                const attachment = attachment_slot.* orelse continue;
                if (attachment.pane != pane) continue;
                if (!attachment.dead) {
                    attachment.pane.unsubscribe(attachment.pane_subscription);
                    entry.subscriptions.end(self.allocator, attachment.attachment.stream_id);
                    entry.live.remove(self.allocator, attachment.attachment.stream_id);
                }
                attachment.attachment.deinit();
                self.allocator.destroy(attachment);
                attachment_slot.* = null;
            }
        }
    }

    fn findPeer(self: *Service, handle: ControlHandle) ?*Peer {
        for (self.peers) |slot| {
            const entry = slot orelse continue;
            if (entry.handle == handle) return entry;
        }
        return null;
    }

    fn addPeer(self: *Service, fd: c.fd_t) !void {
        const slot = for (&self.peers, 0..) |*candidate, index| {
            if (candidate.* == null) break index;
        } else {
            _ = c.close(fd);
            return error.PeerLimit;
        };
        const handle = self.loop.watchControl(fd) catch |err| {
            _ = c.close(fd);
            return err;
        };
        const entry = self.allocator.create(Peer) catch |err| {
            self.loop.unwatchControl(handle) catch {};
            _ = c.close(fd);
            return err;
        };
        entry.* = .{
            .connection = peer.Connection.init(fd, .{
                .daemon_id = self.daemon_id,
                .engine_build_id = self.engine_build_id,
                .advertised_limits = self.advertised_limits,
                .handshake_deadline_ms = self.handshake_deadline_ms,
                .partial_frame_deadline_ms = self.partial_frame_deadline_ms,
            }, peer.monotonicMs()),
            .handle = handle,
        };
        self.peers[slot] = entry;
    }

    fn acceptReady(self: *Service) !void {
        var accepted: usize = 0;
        while (accepted < limits.clients_max) {
            const acceptance = self.listener.accept() catch return;
            switch (acceptance) {
                .exhausted => return,
                .skipped => continue,
                .peer => |fd| {
                    if (self.peerCount() >= limits.clients_max) {
                        _ = c.close(fd);
                        return;
                    }
                    accepted += 1;
                    self.addPeer(fd) catch continue;
                },
            }
        }
    }

    fn peerReady(self: *Service, handle: ControlHandle, ready: ControlReady) void {
        const entry = self.findPeer(handle) orelse return;
        if (ready.read) {
            var sink: FrameSink = .{ .service = self };
            entry.connection.onReadable(self.allocator, &self.scratch, peer.monotonicMs(), &sink) catch {
                self.closePeer(handle);
                return;
            };
        }
        if (ready.write) {
            _ = entry.connection.flush() catch {
                self.closePeer(handle);
                return;
            };
        }
        self.pumpAttachments(entry);
        const want_write = entry.connection.hasPendingWrite();
        self.loop.setControlWrite(handle, want_write) catch {
            self.closePeer(handle);
        };
    }

    fn pumpAllAttachments(self: *Service) void {
        for (&self.peers) |*slot| {
            const entry = slot.* orelse continue;
            self.pumpAttachments(entry);
            const want_write = entry.connection.hasPendingWrite();
            self.loop.setControlWrite(entry.handle, want_write) catch {
                self.closePeer(entry.handle);
            };
        }
    }

    /// Queue the rest of an attachment's snapshot, then any buffered live
    /// output, without growing past the connection's bounded queue. A full
    /// queue simply resumes when the socket becomes writable.
    fn pumpAttachments(self: *Service, entry: *Peer) void {
        for (&entry.attachments, 0..) |*slot, index| {
            const attachment = slot.* orelse continue;
            if (attachment.dead) {
                self.retireAttachment(entry, index);
                continue;
            }
            while (true) {
                if (!attachment.end_sent) {
                    if (attachment.attachment.peekChunk()) |snapshot_chunk| {
                        entry.connection.queue(self.allocator, .{
                            .message_type = .snapshot_chunk,
                            .stream_id = attachment.attachment.stream_id,
                            .payload = snapshot_chunk,
                        }) catch |err| switch (err) {
                            error.QueueFull => return,
                            else => {
                                attachment.dead = true;
                                return;
                            },
                        };
                        attachment.attachment.advanceChunk();
                        continue;
                    }
                    entry.connection.queue(self.allocator, .{
                        .message_type = .snapshot_end,
                        .stream_id = attachment.attachment.stream_id,
                    }) catch |err| switch (err) {
                        error.QueueFull => return,
                        else => {
                            attachment.dead = true;
                            return;
                        },
                    };
                    attachment.end_sent = true;
                    continue;
                }
                const chunk = entry.live.peek(attachment.attachment.stream_id) orelse break;
                const live_stream = entry.subscriptions.get(attachment.attachment.stream_id) orelse {
                    attachment.dead = true;
                    return;
                };
                // Credit is consumed only when the owner actually queues live
                // OUTPUT bytes. Resize frames advance the sequence and share
                // the bookkeeping bound, but consume zero output credit.
                const message_type: protocol.MessageType = switch (chunk.kind) {
                    .output => .output,
                    .resize => .resize,
                };
                const credited: u64 = switch (chunk.kind) {
                    .output => chunk.bytes.len,
                    .resize => 0,
                };
                if (!live_stream.canSend(credited)) return;
                entry.connection.queue(self.allocator, .{
                    .message_type = message_type,
                    .stream_id = attachment.attachment.stream_id,
                    .sequence = chunk.sequence,
                    .payload = chunk.bytes,
                }) catch |err| switch (err) {
                    error.QueueFull => return,
                    else => {
                        attachment.dead = true;
                        return;
                    },
                };
                const sequence = chunk.sequence;
                entry.live.pop(self.allocator, attachment.attachment.stream_id);
                if (live_stream.opted_in) {
                    live_stream.recordSendAt(self.allocator, sequence, credited, peer.monotonicMs()) catch {
                        attachment.dead = true;
                        return;
                    };
                }
            }
        }
    }

    fn onPeerFrame(self: *Service, entry: *Peer, frame: protocol.Frame) !void {
        switch (frame.header.message_type) {
            .request => try self.handleRequest(entry, frame),
            .output_ack => try applyOutputAck(entry, frame, peer.monotonicMs()),
            .input, .key, .mouse, .paste, .focus => try self.handleInput(entry, frame),
            else => {},
        }
    }

    /// Routes one client input frame through the daemon-side encoder and the
    /// pane's FIFO, then acknowledges the highest applied client number.
    fn handleInput(self: *Service, entry: *Peer, frame: protocol.Frame) !void {
        var lookup: InputLookup = .{ .entry = entry };
        const ack = try self.input.onFrame(inputKey(entry), frame, .{
            .context = &lookup,
            .find = findInputTarget,
        });
        if (ack) |value| {
            var buffer: [8]u8 = undefined;
            const payload = value.encodePayload(&buffer) catch return error.InvalidInput;
            try entry.connection.queue(self.allocator, .{
                .message_type = .input_ack,
                .stream_id = value.stream_id,
                .payload = payload,
            });
        }
    }

    /// The protocol codec validates the 16-byte payload; the subscription
    /// table alone decides whether the stream and counters are valid.
    fn applyOutputAck(entry: *Peer, frame: protocol.Frame, now_ms: u64) !void {
        const ack = (try protocol.binary.decode(.output_ack, frame.payload)).output_ack;
        _ = try entry.subscriptions.ackPayloadAt(frame.header.stream_id, ack, now_ms);
    }

    /// Structural errors close the connection. Valid requests are dispatched
    /// in arrival order; methods owned by later tasks receive a stable
    /// `unsupported` reply so clients can distinguish them from a bad frame.
    fn handleRequest(self: *Service, entry: *Peer, frame: protocol.Frame) !void {
        const request = try protocol.control.decodeRequest(self.allocator, entry.connection.version, frame);
        defer request.deinit();
        try entry.requests.add(.{ .request_id = request.request_id });
        // A pending wait keeps its request ID until it matches or expires.
        var keep_request = false;
        defer {
            if (!keep_request) _ = entry.requests.remove(request.request_id);
        }

        switch (request.outcome) {
            .rejected => |rejection| try self.replyError(entry, request.request_id, @tagName(rejection), "The request was rejected."),
            .call => |call| switch (call.method) {
                .@"server.status" => try self.replyStatus(entry, request.request_id),
                .@"theme.set" => try self.setTheme(entry, request.request_id, call.params),
                .@"server.stop" => try self.stopDaemon(entry, request.request_id, call.params),
                .@"window.list" => try self.listWindows(entry, request.request_id, call.params),
                .@"window.create" => try self.createWindow(entry, request.request_id, call.params),
                .@"window.close" => try self.closeWindow(entry, request.request_id, call.params),
                .@"tab.create" => try self.createTab(entry, request.request_id, call.params),
                .@"tab.close" => try self.closeTab(entry, request.request_id, call.params),
                .@"tab.move" => try self.moveTab(entry, request.request_id, call.params),
                .@"pane.create" => try self.createPane(entry, request.request_id, call.params),
                .@"pane.split" => try self.splitPane(entry, request.request_id, call.params),
                .@"pane.close" => try self.closePane(entry, request.request_id, call.params),
                .@"pane.focus" => try self.focusPane(entry, request.request_id, call.params),
                .@"pane.undo" => try self.undoClose(entry, request.request_id, call.params),
                .@"pane.resize" => try self.resizePane(entry, request.request_id, call.params),
                .@"pane.read" => try self.readPane(entry, request.request_id, call.params),
                .@"pane.info" => try self.infoPane(entry, request.request_id, call.params),
                .@"pane.send" => try self.sendPane(entry, request.request_id, call.params),
                .@"pane.wait" => keep_request = try self.waitPane(entry, request.request_id, call.params),
                .@"pane.attach" => try self.attachPane(entry, request.request_id, call.params),
                .@"pane.detach" => try self.detachPane(entry, request.request_id, call.params),
                else => try self.replyError(entry, request.request_id, "unsupported", "The daemon does not implement this method yet."),
            },
        }
    }

    fn replyStatus(self: *Service, entry: *Peer, request_id: u64) !void {
        var id: [32]u8 = undefined;
        lifecycle.writeId(&self.daemon_id, &id);
        const Result = struct { daemon_id: []const u8, revision: u64 };
        try self.replyResult(entry, request_id, Result{ .daemon_id = &id, .revision = self.state.revision });
    }

    /// Apply one viewer's theme to every live pane, remember it for panes
    /// created later and persist it. The schema has already validated the
    /// shape; this reads the values and rejects anything the engine cannot
    /// receive. A pane that cannot stage its mode-2031 report does not stop
    /// the others from receiving the new theme.
    fn setTheme(self: *Service, entry: *Peer, request_id: u64, params: protocol.control.Object) !void {
        const value = readThemeParams(params) orelse
            return self.replyError(entry, request_id, "invalid_params", "The theme is invalid.");
        self.theme = value;
        var applied = true;
        for (&self.pane_slots) |*slot| {
            const pane = slot.* orelse continue;
            pane.setTheme(value) catch {
                applied = false;
            };
        }
        if (self.theme_store) |store| {
            // The live panes already show the theme. A disk failure keeps
            // that behaviour and retries on the next successful save.
            store.save(themeRecord(value)) catch {};
        }
        if (!applied) return self.replyError(entry, request_id, "internal", "The theme could not be applied to every pane.");
        const Empty = struct {};
        try self.replyResult(entry, request_id, Empty{});
    }

    fn stopDaemon(self: *Service, entry: *Peer, request_id: u64, params: protocol.control.Object) !void {
        const id_value = params.get("daemon_id") orelse
            return self.replyError(entry, request_id, "invalid_params", "The request is missing a daemon ID.");
        if (id_value != .string) return self.replyError(entry, request_id, "invalid_params", "The daemon ID is invalid.");
        const requested_id = lifecycle.parseId(id_value.string) orelse
            return self.replyError(entry, request_id, "invalid_params", "The daemon ID is invalid.");
        if (!std.mem.eql(u8, &requested_id, &self.daemon_id))
            return self.replyError(entry, request_id, "not_found", "The daemon ID does not match.");

        const revision_value = params.get("expected_revision") orelse
            return self.replyError(entry, request_id, "invalid_params", "The request is missing a revision.");
        if (revision_value != .number_string)
            return self.replyError(entry, request_id, "invalid_params", "The revision is invalid.");
        const expected = std.fmt.parseInt(u64, revision_value.number_string, 10) catch
            return self.replyError(entry, request_id, "invalid_params", "The revision is invalid.");
        if (expected != self.state.revision)
            return self.replyError(entry, request_id, "revision_conflict", "The layout changed.");
        if (self.stop_reason != null)
            return self.replyError(entry, request_id, "invalid_params", "The daemon is already stopping.");

        const Empty = struct {};
        try self.replyResult(entry, request_id, Empty{});
        self.stop_reason = .request;
    }

    fn listWindows(self: *Service, entry: *Peer, request_id: u64, params: protocol.control.Object) !void {
        const offset = jsonU32(params, "offset") orelse 0;
        const start: usize = if (offset < self.state.windows.items.len) offset else self.state.windows.items.len;

        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        const allocator = arena.allocator();

        var out: std.ArrayList(u8) = .empty;
        try out.appendSlice(allocator, "{\"revision\":");
        try out.appendSlice(allocator, try std.fmt.allocPrint(allocator, "{d}", .{self.state.revision}));
        try out.appendSlice(allocator, ",\"windows\":[");

        var index = start;
        var count: u32 = 0;
        const budget = limits.control_json_max - 4096;
        while (index < self.state.windows.items.len and count < limits.windows_max) : (index += 1) {
            const encoded = try serializeWindow(allocator, self.state.windows.items[index]);
            const extra = encoded.len + @intFromBool(count != 0) + 1;
            if (out.items.len + extra > budget and count != 0) break;
            if (count != 0) try out.append(allocator, ',');
            try out.appendSlice(allocator, encoded);
            count += 1;
        }

        const more = index < self.state.windows.items.len;
        if (more) {
            const suffix = try std.fmt.allocPrint(allocator, "],\"next_offset\":{d}}}", .{offset + count});
            try out.appendSlice(allocator, suffix);
        } else {
            try out.appendSlice(allocator, "]}");
        }
        try self.replyRawResult(entry, request_id, out.items);
    }

    fn createWindow(self: *Service, entry: *Peer, request_id: u64, params: protocol.control.Object) !void {
        const spec = jsonNewPane(params.get("pane")) orelse
            return self.replyError(entry, request_id, "invalid_params", "The new pane is invalid.");
        const title = jsonString(params, "title") orelse "";
        const tab_title = jsonString(params, "tab_title") orelse "";
        const ids = self.state.id_generator.forRevision(3, self.state.revision);

        var spawned = self.spawnForPane(spec, ids[2]) catch
            return self.replySpawnFailed(entry, request_id);
        defer abortSpawned(spawned);

        _ = (try self.applyAction(entry, request_id, .{ .create_window = .{
            .title = title,
            .tab_title = tab_title,
            .pane = spec,
        } })) orelse return;
        try self.adoptSpawned(entry, request_id, ids[2], &spawned);

        var window_id = ids[0].toHex();
        var tab_id = ids[1].toHex();
        var pane_id = ids[2].toHex();
        const Result = struct { window_id: []const u8, tab_id: []const u8, pane_id: []const u8, revision: u64 };
        try self.replyResult(entry, request_id, Result{
            .window_id = &window_id,
            .tab_id = &tab_id,
            .pane_id = &pane_id,
            .revision = self.state.revision,
        });
    }

    fn closeWindow(self: *Service, entry: *Peer, request_id: u64, params: protocol.control.Object) !void {
        const id = jsonId(params, "window_id") orelse
            return self.replyError(entry, request_id, "invalid_params", "The window ID is invalid.");
        if (!try self.checkRevision(entry, request_id, params)) return;
        _ = (try self.applyAction(entry, request_id, .{ .close_window = .{ .window = id, .now_ms = peer.monotonicMs() } })) orelse return;
        self.processReleased();
        try self.replyRevision(entry, request_id);
    }

    fn createTab(self: *Service, entry: *Peer, request_id: u64, params: protocol.control.Object) !void {
        const window_id = jsonId(params, "window_id") orelse
            return self.replyError(entry, request_id, "invalid_params", "The window ID is invalid.");
        const spec = jsonNewPane(params.get("pane")) orelse
            return self.replyError(entry, request_id, "invalid_params", "The new pane is invalid.");
        const title = jsonString(params, "title") orelse "";
        const index = jsonU32(params, "index");
        const ids = self.state.id_generator.forRevision(2, self.state.revision);

        var spawned = self.spawnForPane(spec, ids[1]) catch
            return self.replySpawnFailed(entry, request_id);
        defer abortSpawned(spawned);

        _ = (try self.applyAction(entry, request_id, .{ .new_tab = .{
            .window = window_id,
            .index = if (index) |value| @intCast(value) else null,
            .title = title,
            .pane = spec,
        } })) orelse return;
        try self.adoptSpawned(entry, request_id, ids[1], &spawned);

        var tab_id = ids[0].toHex();
        var pane_id = ids[1].toHex();
        const Result = struct { tab_id: []const u8, pane_id: []const u8, revision: u64 };
        try self.replyResult(entry, request_id, Result{
            .tab_id = &tab_id,
            .pane_id = &pane_id,
            .revision = self.state.revision,
        });
    }

    fn closeTab(self: *Service, entry: *Peer, request_id: u64, params: protocol.control.Object) !void {
        const id = jsonId(params, "tab_id") orelse
            return self.replyError(entry, request_id, "invalid_params", "The tab ID is invalid.");
        if (!try self.checkRevision(entry, request_id, params)) return;
        _ = (try self.applyAction(entry, request_id, .{ .close_tab = .{ .tab = id, .now_ms = peer.monotonicMs() } })) orelse return;
        self.processReleased();
        try self.replyRevision(entry, request_id);
    }

    fn moveTab(self: *Service, entry: *Peer, request_id: u64, params: protocol.control.Object) !void {
        const id = jsonId(params, "tab_id") orelse
            return self.replyError(entry, request_id, "invalid_params", "The tab ID is invalid.");
        const window_id = jsonId(params, "window_id") orelse
            return self.replyError(entry, request_id, "invalid_params", "The window ID is invalid.");
        const index = jsonU32(params, "index") orelse
            return self.replyError(entry, request_id, "invalid_params", "The tab index is invalid.");
        if (!try self.checkRevision(entry, request_id, params)) return;
        _ = (try self.applyAction(entry, request_id, .{ .move_tab = .{
            .tab = id,
            .window = window_id,
            .index = @intCast(index),
        } })) orelse return;
        self.processReleased();
        try self.replyRevision(entry, request_id);
    }

    fn createPane(self: *Service, entry: *Peer, request_id: u64, params: protocol.control.Object) !void {
        const window_id = jsonId(params, "window_id") orelse
            return self.replyError(entry, request_id, "invalid_params", "The window ID is invalid.");
        const spec = jsonNewPane(params.get("pane")) orelse
            return self.replyError(entry, request_id, "invalid_params", "The new pane is invalid.");
        const ids = self.state.id_generator.forRevision(2, self.state.revision);

        var spawned = self.spawnForPane(spec, ids[1]) catch
            return self.replySpawnFailed(entry, request_id);
        defer abortSpawned(spawned);

        _ = (try self.applyAction(entry, request_id, .{ .new_tab = .{
            .window = window_id,
            .title = "",
            .pane = spec,
        } })) orelse return;
        try self.adoptSpawned(entry, request_id, ids[1], &spawned);

        var tab_id = ids[0].toHex();
        var pane_id = ids[1].toHex();
        const Result = struct { tab_id: []const u8, pane_id: []const u8, revision: u64 };
        try self.replyResult(entry, request_id, Result{
            .tab_id = &tab_id,
            .pane_id = &pane_id,
            .revision = self.state.revision,
        });
    }

    fn splitPane(self: *Service, entry: *Peer, request_id: u64, params: protocol.control.Object) !void {
        const id = jsonId(params, "pane_id") orelse
            return self.replyError(entry, request_id, "invalid_params", "The pane ID is invalid.");
        const direction = jsonDirection(params.get("direction")) orelse
            return self.replyError(entry, request_id, "invalid_params", "The split direction is invalid.");
        const spec = jsonNewPane(params.get("new_pane")) orelse
            return self.replyError(entry, request_id, "invalid_params", "The new pane is invalid.");
        const ids = self.state.id_generator.forRevision(2, self.state.revision);

        var spawned = self.spawnForPane(spec, ids[1]) catch
            return self.replySpawnFailed(entry, request_id);
        defer abortSpawned(spawned);

        _ = (try self.applyAction(entry, request_id, .{ .split_pane = .{
            .pane = id,
            .direction = direction,
            .new_pane = spec,
        } })) orelse return;
        try self.adoptSpawned(entry, request_id, ids[1], &spawned);

        var pane_id = ids[1].toHex();
        const Result = struct { pane_id: []const u8, revision: u64 };
        try self.replyResult(entry, request_id, Result{ .pane_id = &pane_id, .revision = self.state.revision });
    }

    fn closePane(self: *Service, entry: *Peer, request_id: u64, params: protocol.control.Object) !void {
        const id = jsonId(params, "pane_id") orelse
            return self.replyError(entry, request_id, "invalid_params", "The pane ID is invalid.");
        if (!try self.checkRevision(entry, request_id, params)) return;
        _ = (try self.applyAction(entry, request_id, .{ .close_pane = .{ .pane = id, .now_ms = peer.monotonicMs() } })) orelse return;
        self.processReleased();
        try self.replyRevision(entry, request_id);
    }

    fn focusPane(self: *Service, entry: *Peer, request_id: u64, params: protocol.control.Object) !void {
        const id = jsonId(params, "pane_id") orelse
            return self.replyError(entry, request_id, "invalid_params", "The pane ID is invalid.");
        _ = (try self.applyAction(entry, request_id, .{ .focus_pane = .{ .pane = id } })) orelse return;
        try self.replyRevision(entry, request_id);
    }

    fn undoClose(self: *Service, entry: *Peer, request_id: u64, params: protocol.control.Object) !void {
        const closed_id: ?model.Id = if (params.get("closed_id")) |value| jsonIdValue(value) else null;
        if (params.get("closed_id") != null and closed_id == null)
            return self.replyError(entry, request_id, "invalid_params", "The closed ID is invalid.");

        const events = (try self.applyAction(entry, request_id, .{ .undo_close = .{
            .now_ms = peer.monotonicMs(),
            .closed_id = closed_id,
        } })) orelse return;
        self.processReleased();
        for (events) |event| switch (event) {
            .close_restored => |restored| {
                var restored_id = restored.id.toHex();
                const Result = struct { restored_id: []const u8, kind: []const u8, revision: u64 };
                try self.replyResult(entry, request_id, Result{
                    .restored_id = &restored_id,
                    .kind = @tagName(restored.kind),
                    .revision = self.state.revision,
                });
                return;
            },
            else => {},
        };
        try self.replyError(entry, request_id, "internal", "The daemon returned an incomplete result.");
    }

    fn readPane(self: *Service, entry: *Peer, request_id: u64, params: protocol.control.Object) !void {
        const id = jsonId(params, "pane_id") orelse
            return self.replyError(entry, request_id, "invalid_params", "The pane ID is invalid.");
        const source_text = jsonString(params, "source") orelse
            return self.replyError(entry, request_id, "invalid_params", "The read source is invalid.");
        const source = std.meta.stringToEnum(scripting.Source, source_text) orelse
            return self.replyError(entry, request_id, "invalid_params", "The read source is invalid.");
        const requested_limit: ?u32 = if (params.get("limit_bytes")) |value|
            jsonU32Value(value) orelse return self.replyError(entry, request_id, "invalid_params", "The byte limit is invalid.")
        else
            null;

        const node = self.state.findPane(id) orelse
            return self.replyError(entry, request_id, "not_found", "Pane not found.");
        if (node.node.body.pane.content != .terminal)
            return self.replyError(entry, request_id, "unsupported", "Only terminal panes can be read.");
        const pane = self.findPaneById(id) orelse
            return self.replyError(entry, request_id, "not_found", "Pane not found.");

        // The encoded response must fit the control payload even when every
        // byte needs JSON escaping, so cap below the payload ceiling.
        const limit = @min(requested_limit orelse max_read_text_bytes, max_read_text_bytes);
        var result = scripting.read(self.allocator, scriptTarget(pane), source, limit) catch |err| switch (err) {
            error.OutOfMemory => return self.replyError(entry, request_id, "internal", "The read could not be allocated."),
            error.TextTooLarge => return self.replyError(entry, request_id, "limit_exceeded", "The requested text is too large."),
            else => return self.replyError(entry, request_id, "internal", "The pane text could not be read."),
        };
        defer result.deinit(self.allocator);

        const Result = struct { text: []const u8, truncated: bool };
        try self.replyResult(entry, request_id, Result{
            .text = result.text,
            .truncated = result.truncated,
        });
    }

    fn infoPane(self: *Service, entry: *Peer, request_id: u64, params: protocol.control.Object) !void {
        const id = jsonId(params, "pane_id") orelse
            return self.replyError(entry, request_id, "invalid_params", "The pane ID is invalid.");
        const node = self.state.findPane(id) orelse
            return self.replyError(entry, request_id, "not_found", "Pane not found.");
        if (node.node.body.pane.content != .terminal)
            return self.replyError(entry, request_id, "unsupported", "Only terminal panes report a program.");
        const pane = self.findPaneById(id) orelse
            return self.replyError(entry, request_id, "not_found", "Pane not found.");

        // A pane whose child is gone has no foreground process to describe.
        const foreground = if (pane.handle) |handle| self.loop.foregroundGroup(handle) else null;
        const facts: ?pty.ProcessFacts = if (pane.handle) |handle| self.loop.processFacts(handle) else null;
        const Progress = struct {
            state: []const u8,
            percent: ?u8 = null,
        };
        const Result = struct {
            name: ?[]const u8 = null,
            executable: ?[]const u8 = null,
            cwd: ?[]const u8 = null,
            title: ?[]const u8 = null,
            progress: ?Progress = null,
        };
        var result: Result = .{ .title = validText(pane.title(foreground)) };
        if (pane.progress(foreground)) |progress| {
            if (terminal.Effects.Progress.controlName(progress.state)) |state| {
                result.progress = .{ .state = state, .percent = progress.percent };
            }
        }
        if (facts) |*sample| {
            result.name = validText(sample.name());
            result.executable = validText(sample.executable());
            result.cwd = validText(sample.cwd());
        }
        // Absent fields are omitted, never sent as null.
        const payload = try std.json.Stringify.valueAlloc(self.allocator, .{
            .request_id = request_id,
            .result = result,
        }, .{ .emit_null_optional_fields = false });
        defer self.allocator.free(payload);
        try entry.connection.queue(self.allocator, .{ .message_type = .response, .payload = payload });
    }

    fn sendPane(self: *Service, entry: *Peer, request_id: u64, params: protocol.control.Object) !void {
        const id = jsonId(params, "pane_id") orelse
            return self.replyError(entry, request_id, "invalid_params", "The pane ID is invalid.");
        const node = self.state.findPane(id) orelse
            return self.replyError(entry, request_id, "not_found", "Pane not found.");
        if (node.node.body.pane.content != .terminal)
            return self.replyError(entry, request_id, "unsupported", "Only terminal panes accept input.");
        const pane = self.findPaneById(id) orelse
            return self.replyError(entry, request_id, "not_found", "Pane not found.");

        if (params.get("text")) |value| {
            if (value != .string)
                return self.replyError(entry, request_id, "invalid_params", "The text is invalid.");
            if (value.string.len != 0) {
                pane.sendUser(value.string) catch |err|
                    return self.replySendError(entry, request_id, err);
            }
        } else if (params.get("key")) |value| {
            if (value != .object)
                return self.replyError(entry, request_id, "invalid_params", "The key is invalid.");
            const object = value.object;
            const action = jsonU8(object, "action") orelse
                return self.replyError(entry, request_id, "invalid_params", "The key action is invalid.");
            const mods = jsonU16(object, "mods") orelse
                return self.replyError(entry, request_id, "invalid_params", "The key modifiers are invalid.");
            const consumed_mods = jsonU16(object, "consumed_mods") orelse
                return self.replyError(entry, request_id, "invalid_params", "The consumed modifiers are invalid.");
            const key_code = jsonU32(object, "key") orelse
                return self.replyError(entry, request_id, "invalid_params", "The key code is invalid.");
            const unshifted = jsonU32(object, "unshifted") orelse
                return self.replyError(entry, request_id, "invalid_params", "The unshifted key is invalid.");
            const text = jsonString(object, "text") orelse "";

            const event: terminal.Input.KeyEvent = .{
                .action = action,
                .key = key_code,
                .mods = mods,
                .consumed_mods = consumed_mods,
                .unshifted = unshifted,
                .text = text,
            };
            const buffer = self.allocator.alloc(u8, terminal.Input.keyCapacity(text.len)) catch
                return self.replyError(entry, request_id, "internal", "The key could not be encoded.");
            defer self.allocator.free(buffer);
            const bytes = pane.authority.encodeKey(event, buffer) catch
                return self.replyError(entry, request_id, "invalid_params", "The key is invalid.");
            if (bytes.len != 0) {
                pane.sendUser(bytes) catch |err|
                    return self.replySendError(entry, request_id, err);
            }
        } else {
            return self.replyError(entry, request_id, "invalid_params", "Send requires text or a key.");
        }

        const Empty = struct {};
        try self.replyResult(entry, request_id, Empty{});
    }

    fn replySendError(self: *Service, entry: *Peer, request_id: u64, err: panes.FeedError) !void {
        switch (err) {
            error.ReplyQueueFull => return self.replyError(entry, request_id, "limit_exceeded", "The pane input queue is full."),
            error.PaneClosed, error.ReplyInputUnavailable, error.ReplyWriteClosed, error.ReplyRegister => return self.replyError(entry, request_id, "unsupported", "The pane is not accepting input."),
            else => return self.replyError(entry, request_id, "internal", "The input could not be queued."),
        }
    }

    fn waitPane(self: *Service, entry: *Peer, request_id: u64, params: protocol.control.Object) !bool {
        const id = jsonId(params, "pane_id") orelse {
            try self.replyError(entry, request_id, "invalid_params", "The pane ID is invalid.");
            return false;
        };
        const kind_text = jsonString(params, "kind") orelse {
            try self.replyError(entry, request_id, "invalid_params", "The wait kind is invalid.");
            return false;
        };
        const kind = std.meta.stringToEnum(scripting.WaitKind, kind_text) orelse {
            try self.replyError(entry, request_id, "invalid_params", "The wait kind is invalid.");
            return false;
        };
        const timeout_ms = jsonU32(params, "timeout_ms") orelse {
            try self.replyError(entry, request_id, "invalid_params", "The wait timeout is invalid.");
            return false;
        };
        const text = jsonString(params, "text");

        const node = self.state.findPane(id) orelse {
            try self.replyError(entry, request_id, "not_found", "Pane not found.");
            return false;
        };
        if (node.node.body.pane.content != .terminal) {
            try self.replyError(entry, request_id, "unsupported", "Only terminal panes support waits.");
            return false;
        }
        const pane = self.findPaneById(id) orelse {
            try self.replyError(entry, request_id, "not_found", "Pane not found.");
            return false;
        };

        var pending_wait = scripting.Wait.init(
            self.allocator,
            scriptTarget(pane),
            kind,
            text,
            timeout_ms,
            peer.monotonicMs(),
        ) catch |err| switch (err) {
            error.OutOfMemory => {
                try self.replyError(entry, request_id, "internal", "The wait could not be allocated.");
                return false;
            },
            error.EmptyWaitText => {
                try self.replyError(entry, request_id, "invalid_params", "The wait text is empty.");
                return false;
            },
            else => {
                try self.replyError(entry, request_id, "internal", "The wait could not be started.");
                return false;
            },
        };

        var owned = true;
        defer if (owned) pending_wait.deinit();

        const outcome = pending_wait.evaluate(self.allocator, scriptTarget(pane), peer.monotonicMs()) catch {
            try self.replyError(entry, request_id, "internal", "The wait could not be evaluated.");
            return false;
        };
        if (std.meta.activeTag(outcome) != .pending) {
            try self.replyWaitOutcome(entry, request_id, outcome);
            return false;
        }

        for (&entry.waits) |*slot| {
            if (slot.* != null) continue;
            slot.* = .{ .request_id = request_id, .pane = pane, .wait = pending_wait };
            owned = false;
            return true;
        }

        try self.replyError(entry, request_id, "limit_exceeded", "The connection is at its wait limit.");
        return false;
    }

    fn replyWaitOutcome(self: *Service, entry: *Peer, request_id: u64, outcome: scripting.WaitStatus) !void {
        switch (outcome) {
            .pending => return error.UnexpectedPendingWait,
            .timed_out => {
                const Result = struct { matched: bool };
                try self.replyResult(entry, request_id, Result{ .matched = false });
            },
            .matched => |exit| {
                if (exit) |status| {
                    const Result = struct {
                        matched: bool,
                        exit: struct { kind: []const u8, code: i32 },
                    };
                    try self.replyResult(entry, request_id, Result{
                        .matched = true,
                        .exit = .{ .kind = @tagName(status.kind), .code = status.code },
                    });
                } else {
                    const Result = struct { matched: bool };
                    try self.replyResult(entry, request_id, Result{ .matched = true });
                }
            },
        }
    }

    fn resizePane(self: *Service, entry: *Peer, request_id: u64, params: protocol.control.Object) !void {
        const pane_id = jsonId(params, "pane_id") orelse
            return self.replyError(entry, request_id, "invalid_params", "The pane ID is invalid.");
        const view_size = jsonViewSize(params) orelse
            return self.replyError(entry, request_id, "invalid_params", "The view size is invalid.");
        view_size.validate() catch
            return self.replyError(entry, request_id, "invalid_params", "The view size is invalid.");
        const node = self.state.findPane(pane_id) orelse
            return self.replyError(entry, request_id, "not_found", "Pane not found.");
        if (node.node.body.pane.content != .terminal)
            return self.replyError(entry, request_id, "unsupported", "Only terminal panes can resize.");
        const pane = self.findPaneById(pane_id) orelse
            return self.replyError(entry, request_id, "not_found", "Pane not found.");
        if (pane.closed)
            return self.replyError(entry, request_id, "not_found", "Pane not found.");

        const size = view_size.terminalSize();
        if (!std.meta.eql(pane.size, size)) {
            if (pane.sequence() == std.math.maxInt(u64))
                return self.replyError(entry, request_id, "limit_exceeded", "The pane sequence is exhausted.");
            paneApplyViewSize(pane, size) catch |err| switch (err) {
                error.InvalidSize => return self.replyError(entry, request_id, "invalid_params", "The view size is invalid."),
                else => return self.replyError(entry, request_id, "internal", "The pane could not be resized."),
            };
            pane.publishResize(size) catch |err| switch (err) {
                error.PaneClosed => return self.replyError(entry, request_id, "not_found", "Pane not found."),
                error.SequenceExhausted => return self.replyError(entry, request_id, "limit_exceeded", "The pane sequence is exhausted."),
                else => return self.replyError(entry, request_id, "internal", "The pane could not publish the resize."),
            };
        }
        const Empty = struct {};
        try self.replyResult(entry, request_id, Empty{});
    }

    fn attachPane(self: *Service, entry: *Peer, request_id: u64, params: protocol.control.Object) !void {
        if (!entry.connection.engine_matches)
            return self.replyError(entry, request_id, "unsupported", "Terminal attachment needs an equal engine build.");

        const pane_id = jsonId(params, "pane_id") orelse
            return self.replyError(entry, request_id, "invalid_params", "The pane ID is invalid.");
        const view_size = jsonViewSize(params) orelse
            return self.replyError(entry, request_id, "invalid_params", "The view size is invalid.");
        const node = self.state.findPane(pane_id) orelse
            return self.replyError(entry, request_id, "not_found", "Pane not found.");
        if (node.node.body.pane.content != .terminal)
            return self.replyError(entry, request_id, "unsupported", "Only terminal panes can attach.");
        const pane = self.findPaneById(pane_id) orelse
            return self.replyError(entry, request_id, "not_found", "Pane not found.");

        const subscription_value = params.get("subscription");
        const read_options = if (subscription_value) |value|
            protocol.control.readSubscriptionOptions(value.object) orelse
                return self.replyError(entry, request_id, "invalid_params", "The subscription is invalid.")
        else
            protocol.control.SubscriptionOptions{};
        const options: attach.Options = .{
            .opted_in = subscription_value != null,
            .window = read_options.initial_window_bytes,
            .screen_only = read_options.screen_only,
            .compression = read_options.compression,
        };

        const max_snapshot: usize = @intCast(self.advertised_limits.snapshot_bytes);
        var attachment = attach.begin(
            self.allocator,
            .{
                .context = pane,
                .applyViewSize = paneApplyViewSize,
                .sequence = paneSequence,
                .epoch = paneEpoch,
                .encodeSnapshot = paneEncodeSnapshot,
                .encodeReadySnapshot = paneEncodeReadySnapshot,
            },
            view_size,
            options,
            &entry.subscriptions,
            max_snapshot,
        ) catch |err| return self.replyAttachError(entry, request_id, err);

        var slot_index: ?usize = null;
        for (&entry.attachments, 0..) |*slot, index| {
            if (slot.* == null) {
                slot_index = index;
                break;
            }
        }
        const index = slot_index orelse {
            entry.subscriptions.end(self.allocator, attachment.stream_id);
            attachment.deinit();
            return self.replyError(entry, request_id, "limit_exceeded", "The connection is at its stream limit.");
        };

        const stored = self.allocator.create(Attachment) catch {
            entry.subscriptions.end(self.allocator, attachment.stream_id);
            attachment.deinit();
            return self.replyError(entry, request_id, "internal", "The attachment could not be allocated.");
        };
        stored.* = .{
            .pane = pane,
            .attachment = attachment,
            .pane_subscription = 0,
            .peer = entry,
            .live = &entry.live,
            .allocator = self.allocator,
        };
        entry.attachments[index] = stored;
        // Re-attaching the same pane replaces this connection's previous
        // view. Retire it first: a long resize drag re-attaches many times,
        // and leaked subscribers would exhaust the pane's bounded slots and
        // freeze the view.
        for (&entry.attachments, 0..) |*slot, other| {
            if (other == index) continue;
            const previous = slot.* orelse continue;
            if (previous.pane.id != pane.id) continue;
            self.retireAttachment(entry, other);
        }
        stored.pane_subscription = pane.subscribe(stored, onPaneOutput) catch {
            entry.subscriptions.end(self.allocator, attachment.stream_id);
            stored.attachment.deinit();
            self.allocator.destroy(stored);
            entry.attachments[index] = null;
            return self.replyError(entry, request_id, "limit_exceeded", "The pane is at its viewer limit.");
        };
        entry.live.add(attachment.stream_id) catch {
            pane.unsubscribe(stored.pane_subscription);
            entry.subscriptions.end(self.allocator, attachment.stream_id);
            stored.attachment.deinit();
            self.allocator.destroy(stored);
            entry.attachments[index] = null;
            return self.replyError(entry, request_id, "limit_exceeded", "The connection is at its stream limit.");
        };

        var begin_buffer: [20]u8 = undefined;
        const begin_payload = stored.attachment.encodeBegin(&begin_buffer) catch {
            self.retireAttachment(entry, index);
            return self.replyError(entry, request_id, "internal", "The snapshot could not be encoded.");
        };

        // The response must precede the first snapshot frame: the client
        // only learns the stream ID from the response.
        const Result = struct { stream_id: u64, epoch: u32, output_window_bytes: ?u32 };
        try self.replyResult(entry, request_id, Result{
            .stream_id = stored.attachment.stream_id,
            .epoch = stored.attachment.epoch,
            .output_window_bytes = if (options.opted_in) options.window else null,
        });
        entry.connection.queue(self.allocator, .{
            .message_type = .snapshot_begin,
            .flags = stored.attachment.beginFlags(),
            .stream_id = stored.attachment.stream_id,
            .sequence = stored.attachment.sequence,
            .payload = begin_payload,
        }) catch {
            self.retireAttachment(entry, index);
            return;
        };
        self.pumpAttachments(entry);
    }

    fn detachPane(self: *Service, entry: *Peer, request_id: u64, params: protocol.control.Object) !void {
        const stream_id = jsonU64(params, "stream_id") orelse
            return self.replyError(entry, request_id, "invalid_params", "The stream ID is invalid.");
        for (&entry.attachments, 0..) |*slot, index| {
            const attachment = slot.* orelse continue;
            if (attachment.dead or attachment.attachment.stream_id != stream_id) continue;
            self.retireAttachment(entry, index);
            const Empty = struct {};
            return self.replyResult(entry, request_id, Empty{});
        }
        return self.replyError(entry, request_id, "not_found", "Subscription not found.");
    }

    fn retireAttachment(self: *Service, entry: *Peer, index: usize) void {
        const attachment = entry.attachments[index] orelse return;
        if (!attachment.dead) {
            attachment.pane.unsubscribe(attachment.pane_subscription);
            entry.subscriptions.end(self.allocator, attachment.attachment.stream_id);
            entry.live.remove(self.allocator, attachment.attachment.stream_id);
        }
        attachment.dead = true;
        attachment.attachment.deinit();
        self.allocator.destroy(attachment);
        entry.attachments[index] = null;
    }

    fn replyRevision(self: *Service, entry: *Peer, request_id: u64) !void {
        const Result = struct { revision: u64 };
        try self.replyResult(entry, request_id, Result{ .revision = self.state.revision });
    }

    fn checkRevision(self: *Service, entry: *Peer, request_id: u64, params: protocol.control.Object) !bool {
        const expected = jsonU64(params, "expected_revision") orelse {
            try self.replyError(entry, request_id, "invalid_params", "The expected revision is invalid.");
            return false;
        };
        if (expected != self.state.revision) {
            try self.replyError(entry, request_id, "revision_conflict", "The layout changed.");
            return false;
        }
        return true;
    }

    fn applyAction(self: *Service, entry: *Peer, request_id: u64, action: model.Action) !?[]const model.Event {
        return self.state.apply(action) catch |err| {
            try self.replyModelError(entry, request_id, err);
            return null;
        };
    }

    fn replyModelError(self: *Service, entry: *Peer, request_id: u64, err: model.Error) !void {
        const mapped = modelError(err);
        try self.replyError(entry, request_id, mapped.code, mapped.message);
    }

    fn spawnForPane(self: *Service, spec: model.NewPane, id: model.Id) !?Spawned {
        if (spec.content != .terminal) return null;
        var cwd_z: ?[:0]const u8 = null;
        if (spec.cwd.len != 0) cwd_z = try self.allocator.dupeSentinel(u8, spec.cwd, 0);
        defer if (cwd_z) |value| self.allocator.free(value);

        if (self.spawn) |spawner| {
            return try spawner.run(spawner.context, self.allocator, .{
                .pane = id,
                .cwd = cwd_z,
                .size = self.default_size,
            });
        }

        const env = try self.allocator.alloc([:0]const u8, self.inherited_env.len);
        defer self.allocator.free(env);
        for (self.inherited_env, env) |entry, *slot| slot.* = std.mem.span(entry);

        var pane_text = id.toHex();
        return .{ .child = try pty.spawnLoginShell(self.allocator, .{
            .inherited_env = env,
            .pane = &pane_text,
            .socket = self.socket_path,
            .cwd = cwd_z,
            .size = self.default_size,
        }, null) };
    }

    fn adoptSpawned(self: *Service, entry: *Peer, request_id: u64, id: model.Id, spawned: *?Spawned) !void {
        const value = spawned.* orelse return;
        switch (value) {
            .child => |child| {
                _ = self.spawnPane(id, child) catch {
                    return self.replyError(entry, request_id, "internal", "The pane could not be adopted.");
                };
            },
            .device => |device| {
                _ = self.adoptDevicePane(id, device) catch {
                    return self.replyError(entry, request_id, "internal", "The pane could not be adopted.");
                };
            },
        }
        spawned.* = null;
    }

    fn processReleased(self: *Service) void {
        for (self.state.releasedTerminals()) |id| self.releaseTerminal(id);
    }

    fn releaseTerminal(self: *Service, id: model.Id) void {
        const pane = self.findPaneById(id) orelse return;
        self.cancelPaneWaits(id);
        self.endPaneAttachments(pane);
        const handle = pane.handle orelse {
            _ = self.removePaneRuntimeById(id);
            pane.deinit();
            return;
        };
        if (self.loop.requestTermination(handle, .hangup)) |_| {
            _ = self.loop.requestTermination(handle, .kill) catch {};
            return;
        } else |_| {}
        if (self.removePaneRuntimeById(id)) |_| {
            self.loop.removePane(handle) catch {};
            pane.deinit();
        }
    }

    fn removePaneRuntimeById(self: *Service, id: model.Id) ?*panes.Pane {
        for (&self.pane_slots) |*slot| {
            if (slot.*) |pane| {
                if (pane.id == id) {
                    slot.* = null;
                    return pane;
                }
            }
        }
        return null;
    }

    fn replyAttachError(self: *Service, entry: *Peer, request_id: u64, err: attach.Error) !void {
        const code: []const u8 = switch (err) {
            error.InvalidViewSize, error.InvalidWindow, error.ScreenOnlyUnsupported, error.CompressionRequiresWindow => "invalid_params",
            error.OutOfMemory => "internal",
            else => "internal",
        };
        try self.replyError(entry, request_id, code, "Terminal attachment failed.");
    }

    fn replyRawResult(self: *Service, entry: *Peer, request_id: u64, result_json: []const u8) !void {
        const prefix = try std.fmt.allocPrint(self.allocator, "{{\"request_id\":{d},\"result\":", .{request_id});
        defer self.allocator.free(prefix);
        const payload = try std.mem.concat(self.allocator, u8, &.{ prefix, result_json, "}" });
        defer self.allocator.free(payload);
        try entry.connection.queue(self.allocator, .{ .message_type = .response, .payload = payload });
    }

    fn replyResult(self: *Service, entry: *Peer, request_id: u64, result: anytype) !void {
        const payload = try std.json.Stringify.valueAlloc(self.allocator, .{
            .request_id = request_id,
            .result = result,
        }, .{});
        defer self.allocator.free(payload);
        try entry.connection.queue(self.allocator, .{ .message_type = .response, .payload = payload });
    }

    fn replyError(self: *Service, entry: *Peer, request_id: u64, code: []const u8, message: []const u8) !void {
        const payload = try std.json.Stringify.valueAlloc(self.allocator, .{
            .request_id = request_id,
            .@"error" = .{ .code = code, .message = message },
        }, .{});
        defer self.allocator.free(payload);
        try entry.connection.queue(self.allocator, .{ .message_type = .response, .payload = payload });
    }
};

const PaneSummary = struct {
    pane_id: []const u8,
    kind: []const u8,
};

const TabSummary = struct {
    tab_id: []const u8,
    panes: []const PaneSummary,
};

const WindowSummary = struct {
    window_id: []const u8,
    title: []const u8,
    tabs: []const TabSummary,
};

fn hexId(allocator: std.mem.Allocator, id: model.Id) ![]const u8 {
    const text = id.toHex();
    return allocator.dupe(u8, &text);
}

fn serializeWindow(allocator: std.mem.Allocator, window: *const model.Window) ![]const u8 {
    var tabs: std.ArrayList(TabSummary) = .empty;
    for (window.tabs.items) |tab| {
        var pane_list: std.ArrayList(PaneSummary) = .empty;
        try collectPanes(allocator, tab.root, &pane_list);
        try tabs.append(allocator, .{
            .tab_id = try hexId(allocator, tab.id),
            .panes = pane_list.items,
        });
    }
    return std.json.Stringify.valueAlloc(allocator, WindowSummary{
        .window_id = try hexId(allocator, window.id),
        .title = window.title,
        .tabs = tabs.items,
    }, .{});
}

fn collectPanes(allocator: std.mem.Allocator, node: *const model.Node, out: *std.ArrayList(PaneSummary)) !void {
    switch (node.body) {
        .split => |split| {
            try collectPanes(allocator, split.first, out);
            try collectPanes(allocator, split.second, out);
        },
        .pane => |pane| try out.append(allocator, .{
            .pane_id = try hexId(allocator, node.id),
            .kind = @tagName(pane.content),
        }),
    }
}

fn readThemeParams(params: std.json.ObjectMap) ?terminal.Theme {
    const foreground = jsonThemeColor(params, "foreground") orelse return null;
    const background = jsonThemeColor(params, "background") orelse return null;
    const cursor = jsonThemeColor(params, "cursor") orelse return null;
    const scheme_text = jsonString(params, "scheme") orelse return null;
    const scheme: terminal.ColorScheme = std.meta.stringToEnum(terminal.ColorScheme, scheme_text) orelse return null;

    const palette_value = params.get("palette") orelse return null;
    if (palette_value != .array) return null;
    const count = palette_value.array.items.len;
    if (count < terminal.Theme.min_palette_len or count > terminal.Theme.max_palette_len) return null;
    var palette: [terminal.Theme.max_palette_len]terminal.ThemeColor = @splat(.{ .r = 0, .g = 0, .b = 0 });
    for (palette_value.array.items, 0..) |entry, index| {
        if (entry != .string) return null;
        palette[index] = parseThemeColor(entry.string) orelse return null;
    }

    return .{
        .foreground = foreground,
        .background = background,
        .cursor = cursor,
        .palette = palette,
        .palette_len = @intCast(count),
        .scheme = scheme,
    };
}

fn jsonThemeColor(params: std.json.ObjectMap, key: []const u8) ?terminal.ThemeColor {
    const text = jsonString(params, key) orelse return null;
    return parseThemeColor(text);
}

fn parseThemeColor(text: []const u8) ?terminal.ThemeColor {
    if (text.len != 7 or text[0] != '#') return null;
    const r = std.fmt.parseInt(u8, text[1..3], 16) catch return null;
    const g = std.fmt.parseInt(u8, text[3..5], 16) catch return null;
    const b = std.fmt.parseInt(u8, text[5..7], 16) catch return null;
    return .{ .r = r, .g = g, .b = b };
}

fn themeFromRecord(record: persist.ThemeRecord) terminal.Theme {
    var palette: [terminal.Theme.max_palette_len]terminal.ThemeColor = @splat(.{ .r = 0, .g = 0, .b = 0 });
    const slice = record.paletteSlice();
    for (slice, 0..) |color, index| palette[index] = .{ .r = color.r, .g = color.g, .b = color.b };
    return .{
        .foreground = .{ .r = record.foreground.r, .g = record.foreground.g, .b = record.foreground.b },
        .background = .{ .r = record.background.r, .g = record.background.g, .b = record.background.b },
        .cursor = .{ .r = record.cursor.r, .g = record.cursor.g, .b = record.cursor.b },
        .palette = palette,
        .palette_len = @intCast(slice.len),
        .scheme = switch (record.scheme) {
            .light => .light,
            .dark => .dark,
        },
    };
}

fn themeRecord(value: terminal.Theme) persist.ThemeRecord {
    var palette: [persist.ThemeRecord.max_palette_len]persist.ThemeColor = @splat(.{ .r = 0, .g = 0, .b = 0 });
    const slice = value.paletteSlice();
    for (slice, 0..) |color, index| palette[index] = .{ .r = color.r, .g = color.g, .b = color.b };
    return .{
        .foreground = .{ .r = value.foreground.r, .g = value.foreground.g, .b = value.foreground.b },
        .background = .{ .r = value.background.r, .g = value.background.g, .b = value.background.b },
        .cursor = .{ .r = value.cursor.r, .g = value.cursor.g, .b = value.cursor.b },
        .palette = palette,
        .palette_len = @intCast(slice.len),
        .scheme = switch (value.scheme) {
            .light => .light,
            .dark => .dark,
        },
    };
}

fn jsonString(object: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const value = object.get(key) orelse return null;
    if (value != .string) return null;
    return value.string;
}

fn jsonU64(object: std.json.ObjectMap, key: []const u8) ?u64 {
    const value = object.get(key) orelse return null;
    if (value != .number_string) return null;
    return std.fmt.parseInt(u64, value.number_string, 10) catch null;
}

fn jsonU32(object: std.json.ObjectMap, key: []const u8) ?u32 {
    const value = object.get(key) orelse return null;
    return jsonU32Value(value);
}

fn jsonU32Value(value: std.json.Value) ?u32 {
    if (value != .number_string) return null;
    return std.fmt.parseInt(u32, value.number_string, 10) catch null;
}

fn jsonU16(object: std.json.ObjectMap, key: []const u8) ?u16 {
    const value = object.get(key) orelse return null;
    if (value != .number_string) return null;
    return std.fmt.parseInt(u16, value.number_string, 10) catch null;
}

fn jsonU8(object: std.json.ObjectMap, key: []const u8) ?u8 {
    const value = object.get(key) orelse return null;
    if (value != .number_string) return null;
    return std.fmt.parseInt(u8, value.number_string, 10) catch null;
}

fn jsonId(object: std.json.ObjectMap, key: []const u8) ?model.Id {
    const value = object.get(key) orelse return null;
    return jsonIdValue(value);
}

fn jsonIdValue(value: std.json.Value) ?model.Id {
    if (value != .string) return null;
    return model.Id.parseHex(value.string) catch null;
}

fn jsonDirection(value: ?std.json.Value) ?model.Direction {
    const actual = value orelse return null;
    if (actual != .string) return null;
    return std.meta.stringToEnum(model.Direction, actual.string);
}

fn jsonNewPane(value: ?std.json.Value) ?model.NewPane {
    const actual = value orelse return .{};
    if (actual != .object) return null;
    const object = actual.object;
    const cwd = jsonString(object, "cwd") orelse "";
    const kind = jsonString(object, "kind") orelse "terminal";
    if (std.mem.eql(u8, kind, "browser")) {
        const url = jsonString(object, "url") orelse return null;
        return .{ .content = .{ .browser = url }, .cwd = cwd };
    }
    return .{ .content = .terminal, .cwd = cwd };
}

fn jsonViewSize(params: std.json.ObjectMap) ?attach.ViewSize {
    const value = params.get("view_size") orelse return null;
    if (value != .object) return null;
    const object = value.object;
    const cols = jsonU32(object, "cols") orelse return null;
    const rows = jsonU32(object, "rows") orelse return null;
    const cell_w = jsonU32(object, "cell_w") orelse return null;
    const cell_h = jsonU32(object, "cell_h") orelse return null;
    if (cols > std.math.maxInt(u16) or rows > std.math.maxInt(u16) or
        cell_w > std.math.maxInt(u16) or cell_h > std.math.maxInt(u16)) return null;
    return .{
        .cols = @intCast(cols),
        .rows = @intCast(rows),
        .cell_w = @intCast(cell_w),
        .cell_h = @intCast(cell_h),
    };
}

fn abortSpawned(spawned: ?Spawned) void {
    var value = spawned orelse return;
    switch (value) {
        .child => |*child| child.abort(),
        .device => |*device| device.close(),
    }
}

fn modelError(err: model.Error) struct { code: []const u8, message: []const u8 } {
    return switch (err) {
        error.UnknownWindow => .{ .code = "not_found", .message = "Window not found." },
        error.UnknownTab => .{ .code = "not_found", .message = "Tab not found." },
        error.UnknownPane => .{ .code = "not_found", .message = "Pane not found." },
        error.UnknownSplit => .{ .code = "not_found", .message = "Split not found." },
        error.DifferentTabs => .{ .code = "invalid_params", .message = "The panes are in different tabs." },
        error.NothingToUndo => .{ .code = "not_found", .message = "Closing record not found." },
        error.TooManyWindows => .{ .code = "limit_exceeded", .message = "Window limit reached." },
        error.TooManyTabs => .{ .code = "limit_exceeded", .message = "Tab limit reached." },
        error.TooManyPanes => .{ .code = "limit_exceeded", .message = "Pane limit reached." },
        error.SplitTooDeep => .{ .code = "limit_exceeded", .message = "Split depth limit reached." },
        error.TitleTooLong => .{ .code = "invalid_params", .message = "The title is too long." },
        error.PathTooLong => .{ .code = "invalid_params", .message = "The path is too long." },
        error.UrlTooLong => .{ .code = "invalid_params", .message = "The URL is too long." },
        error.InvalidText => .{ .code = "invalid_params", .message = "The text is invalid." },
        error.InvalidRatio, error.InvalidIndex, error.NotBrowser => .{ .code = "invalid_params", .message = "The parameters are invalid." },
        error.RevisionExhausted, error.Stopped, error.OutOfMemory => .{ .code = "internal", .message = "The daemon could not apply the action." },
    };
}

fn paneApplyViewSize(context: *anyopaque, size: terminal.Size) attach.PaneError!void {
    const pane: *panes.Pane = @ptrCast(@alignCast(context));
    try pane.authority.resize(size);
    pane.size = size;
    if (pane.handle) |handle| {
        pane.loop.resize(handle, .{
            .cols = size.grid.columns,
            .rows = size.grid.rows,
        }, null) catch |err| switch (err) {
            error.InvalidSize => return error.InvalidSize,
            error.Winsize => return error.Winsize,
            else => return error.Winsize,
        };
    }
}

/// OS names and program titles are arbitrary bytes; a control payload must
/// be valid UTF-8, so a field that is not is omitted rather than repaired.
fn validText(bytes: ?[]const u8) ?[]const u8 {
    const value = bytes orelse return null;
    return if (std.unicode.utf8ValidateSlice(value)) value else null;
}

fn scriptTarget(pane: *panes.Pane) scripting.Target {
    return .{
        .context = pane,
        .authority = pane.authority,
        .columns = pane.size.grid.columns,
        .rows = pane.size.grid.rows,
        .sendText = paneSendText,
        .sendKey = paneSendKey,
        .exitStatus = paneExitStatus,
        .promptCount = panePromptCount,
    };
}

fn paneSendText(context: *anyopaque, bytes: []const u8) anyerror!void {
    const pane: *panes.Pane = @ptrCast(@alignCast(context));
    return pane.sendUser(bytes);
}

fn paneSendKey(context: *anyopaque, event: scripting.KeyEvent) anyerror!void {
    const pane: *panes.Pane = @ptrCast(@alignCast(context));
    const buffer = try pane.gpa.alloc(u8, terminal.Input.keyCapacity(event.text.len));
    defer pane.gpa.free(buffer);
    const bytes = try pane.authority.encodeKey(.{
        .action = event.action,
        .key = event.key,
        .mods = event.mods,
        .consumed_mods = event.consumed_mods,
        .unshifted = event.unshifted,
        .text = event.text,
    }, buffer);
    if (bytes.len != 0) try pane.sendUser(bytes);
}

fn paneExitStatus(context: *anyopaque) ?scripting.Exit {
    const pane: *panes.Pane = @ptrCast(@alignCast(context));
    const status = pane.exit_status orelse return null;
    return switch (status) {
        .exited => |code| .{ .kind = .exit, .code = @intCast(code) },
        .signaled => |signal| .{ .kind = .signal, .code = @intCast(@backingInt(signal)) },
    };
}

fn panePromptCount(context: *anyopaque) u64 {
    const pane: *panes.Pane = @ptrCast(@alignCast(context));
    return pane.promptCount();
}

fn paneSequence(context: *anyopaque) u64 {
    const pane: *panes.Pane = @ptrCast(@alignCast(context));
    return pane.sequence();
}

fn paneEpoch(_: *anyopaque) u32 {
    return 0;
}

fn paneEncodeSnapshot(context: *anyopaque, allocator: std.mem.Allocator, max_bytes: usize) attach.PaneError!terminal.Snapshot.Encoded {
    const pane: *panes.Pane = @ptrCast(@alignCast(context));
    return pane.authority.encodeSnapshot(allocator, max_bytes);
}

fn paneEncodeReadySnapshot(context: *anyopaque, allocator: std.mem.Allocator, max_bytes: usize) attach.PaneError!terminal.Snapshot.Encoded {
    const pane: *panes.Pane = @ptrCast(@alignCast(context));
    return pane.authority.encodeReadySnapshot(allocator, max_bytes);
}

fn onPaneOutput(context: *anyopaque, sequence: u64, event: panes.Event) bool {
    const attachment: *Attachment = @ptrCast(@alignCast(context));
    if (attachment.dead) return false;
    var resize_buffer: [8]u8 = undefined;
    const kind: slow_clients.Kind = switch (event) {
        .output => .output,
        .resize => .resize,
    };
    const bytes: []const u8 = switch (event) {
        .output => |value| value,
        .resize => |size| blk: {
            const cell_w = std.math.cast(u16, size.cell_width_px) orelse {
                attachment.dead = true;
                return false;
            };
            const cell_h = std.math.cast(u16, size.cell_height_px) orelse {
                attachment.dead = true;
                return false;
            };
            break :blk protocol.binary.encode(&resize_buffer, .{
                .resize = .{
                    .cols = size.grid.columns,
                    .rows = size.grid.rows,
                    .cell_w = cell_w,
                    .cell_h = cell_h,
                },
            }) catch {
                attachment.dead = true;
                return false;
            };
        },
    };
    const result = attachment.live.appendKind(
        attachment.allocator,
        attachment.attachment.stream_id,
        sequence,
        kind,
        bytes,
        peer.monotonicMs(),
    ) catch {
        attachment.dead = true;
        return false;
    };
    switch (result) {
        .queued, .dropped => return true,
        .overflow => |overflow| {
            attachment.dead = true;
            var buffer: [4]u8 = undefined;
            const payload = protocol.binary.encode(&buffer, .{ .resync = overflow.reason }) catch &.{};
            attachment.peer.connection.queue(attachment.allocator, .{
                .message_type = .resync,
                .stream_id = attachment.attachment.stream_id,
                .payload = payload,
            }) catch {};
            attachment.peer.subscriptions.end(attachment.allocator, attachment.attachment.stream_id);
            attachment.peer.live.remove(attachment.allocator, attachment.attachment.stream_id);
            return false;
        },
    }
}

const Sink = struct {
    service: *Service,

    pub fn onControl(self: *Sink, _: *EventLoop, handle: ControlHandle, ready: ControlReady) !void {
        if (handle == self.service.listener_handle) {
            if (ready.read) try self.service.acceptReady();
            return;
        }
        if (self.service.wake_handle) |wake| if (handle == wake) {
            if (ready.read) {
                if (self.service.wake.?.drain()) |number| {
                    if (self.service.stop_reason == null) self.service.stop_reason = .{ .signal = number };
                }
            }
            return;
        };
        self.service.peerReady(handle, ready);
    }

    pub fn onOutput(self: *Sink, _: *EventLoop, handle: PaneHandle, bytes: []const u8) !void {
        const pane = self.service.findPaneRuntime(handle) orelse return error.UnknownPane;
        try pane.processOutput(bytes);
        self.service.pumpAllAttachments();
    }

    pub fn onStop(_: *Sink, _: *EventLoop, _: PaneHandle, _: Stop, _: bool) !void {}

    pub fn onChildExit(self: *Sink, loop: *EventLoop, handle: PaneHandle, status: pty.ExitStatus) !void {
        // The PTY is done but the authoritative grid and exit status stay
        // available to a script until the pane itself is closed.
        if (self.service.findPaneRuntime(handle)) |pane| {
            pane.recordExit(status);
            pane.handle = null;
            self.service.endPaneAttachments(pane);
        }
        try loop.removePane(handle);
    }
};

const InputLookup = struct {
    entry: *Peer,
};

fn inputKey(entry: *Peer) u64 {
    return @intFromPtr(entry);
}

fn findInputTarget(context: *anyopaque, stream_id: u64) ?input_mod.Target {
    const lookup: *InputLookup = @ptrCast(@alignCast(context));
    for (&lookup.entry.attachments) |*slot| {
        const attachment = slot.* orelse continue;
        if (attachment.dead) continue;
        if (attachment.attachment.stream_id != stream_id) continue;
        return .{
            .context = attachment.pane,
            .authority = attachment.pane.authority,
            .enqueue = enqueuePaneInput,
        };
    }
    return null;
}

fn enqueuePaneInput(context: *anyopaque, _: input_mod.EnqueueKind, bytes: []const u8) anyerror!void {
    const pane: *panes.Pane = @ptrCast(@alignCast(context));
    try pane.sendUser(bytes);
}

const FrameSink = struct {
    service: *Service,

    pub fn onFrame(self: *FrameSink, connection: *peer.Connection, frame: protocol.Frame) !void {
        const entry: *Peer = @fieldParentPtr("connection", connection);
        return self.service.onPeerFrame(entry, frame);
    }
};

const testing = std.testing;

extern "c" fn mkdtemp(template: [*:0]u8) ?[*:0]u8;
extern "c" fn cfmakeraw(settings: *c.termios) void;

fn connectPath(path: [:0]const u8) !c.fd_t {
    const fd = c.socket(c.AF.UNIX, c.SOCK.STREAM, 0);
    if (fd < 0) return error.Socket;
    errdefer _ = c.close(fd);
    var address: c.sockaddr.un = .{ .path = @splat(0) };
    const written = try std.fmt.bufPrintSentinel(&address.path, "{s}", .{path}, 0);
    address.len = @intCast(@offsetOf(c.sockaddr.un, "path") + written.len);
    if (c.connect(fd, @ptrCast(&address), address.len) != 0) return error.Connect;
    _ = c.fcntl(fd, c.F.SETFL, @as(c_int, @bitCast(c.O{ .NONBLOCK = true })));
    return fd;
}

fn writeAll(fd: c.fd_t, bytes: []const u8) !void {
    var offset: usize = 0;
    while (offset < bytes.len) {
        const count = c.write(fd, bytes[offset..].ptr, bytes.len - offset);
        if (count > 0) {
            offset += @intCast(count);
            continue;
        }
        return error.WriteFailed;
    }
}

fn readFrames(service: *Service, fd: c.fd_t, allocator: std.mem.Allocator, out: *std.ArrayList(protocol.Frame)) !void {
    var scratch: [4096]u8 = undefined;
    var decoder = protocol.Decoder.init(limits.control_json_max);
    defer decoder.deinit(allocator);
    const deadline = peer.monotonicMs() + 2_000;
    while (peer.monotonicMs() < deadline) {
        const count = c.read(fd, &scratch, scratch.len);
        if (count > 0) {
            var rest: []const u8 = scratch[0..@intCast(count)];
            while (try decoder.next(allocator, &rest)) |frame| try out.append(allocator, frame);
            if (out.items.len != 0) return;
            continue;
        }
        if (count < 0 and c.errno(count) != .AGAIN) return error.ReadFailed;
        try service.step(&wait);
    }
    return error.Timeout;
}

const wait: c.timespec = .{ .sec = 0, .nsec = 50 * std.time.ns_per_ms };

fn freeFrames(allocator: std.mem.Allocator, frames: *std.ArrayList(protocol.Frame)) void {
    for (frames.items) |frame| frame.deinit(allocator);
    frames.deinit(allocator);
}

test "service accepts a peer, completes the handshake and rejects a request" {
    var home: [64:0]u8 = undefined;
    const template = "/private/tmp/davinci-service.XXXXXX";
    @memcpy(home[0..template.len], template);
    home[template.len] = 0;
    const made = mkdtemp(&home) orelse return error.TempDirectory;
    const home_path = std.mem.span(made);
    defer std.Io.Dir.cwd().deleteTree(testing.io, home_path) catch {};

    const listener = try socket.Listener.open(home_path, 4);
    var service = try Service.init(testing.allocator, listener, .{ .daemon_id = @splat(9) });
    defer service.deinit();

    var socket_buffer: [c.PATH_MAX]u8 = undefined;
    const socket_path = try std.fmt.bufPrintSentinel(&socket_buffer, "{s}/Library/Application Support/daVinci/run/davincid.sock", .{home_path}, 0);
    const client = try connectPath(socket_path);
    var client_open = true;
    defer if (client_open) {
        _ = c.close(client);
    };

    try service.step(&wait);
    try testing.expectEqual(@as(usize, 1), service.peerCount());

    const hello = try std.json.Stringify.valueAlloc(testing.allocator, .{
        .min_version = 0,
        .max_version = 0,
        .client_kind = "cli",
        .engine_build_id = handshake.default_engine_build_id,
    }, .{});
    defer testing.allocator.free(hello);
    var buffer: [2048]u8 = undefined;
    try writeAll(client, try protocol.encode(&buffer, .{ .message_type = .hello, .payload = hello }));

    {
        var frames: std.ArrayList(protocol.Frame) = .empty;
        defer freeFrames(testing.allocator, &frames);
        try service.step(&wait);
        try readFrames(&service, client, testing.allocator, &frames);
        try testing.expectEqual(@as(usize, 1), frames.items.len);
        try testing.expectEqual(protocol.MessageType.welcome, frames.items[0].header.message_type);
    }

    try writeAll(client, try protocol.encode(&buffer, .{
        .message_type = .request,
        .payload = "{\"request_id\":0,\"method\":\"server.status\",\"params\":{}}",
    }));
    {
        var frames: std.ArrayList(protocol.Frame) = .empty;
        defer freeFrames(testing.allocator, &frames);
        try service.step(&wait);
        try readFrames(&service, client, testing.allocator, &frames);
        try testing.expectEqual(@as(usize, 1), frames.items.len);
        const response = frames.items[0];
        try testing.expectEqual(protocol.MessageType.response, response.header.message_type);
        const parsed = try protocol.control.parseObject(testing.allocator, response.payload);
        defer parsed.deinit();
        const result = parsed.value.object.get("result").?.object;
        try testing.expectEqualStrings("09090909090909090909090909090909", result.get("daemon_id").?.string);
        try testing.expectEqualStrings("0", result.get("revision").?.number_string);
    }

    _ = c.close(client);
    client_open = false;
    try service.step(&wait);
    try testing.expectEqual(@as(usize, 0), service.peerCount());
}

test "server.stop requires the right daemon and revision before accepting a clean stop" {
    var home: [64:0]u8 = undefined;
    const template = "/private/tmp/davinci-service.XXXXXX";
    @memcpy(home[0..template.len], template);
    home[template.len] = 0;
    const made = mkdtemp(&home) orelse return error.TempDirectory;
    const home_path = std.mem.span(made);
    defer std.Io.Dir.cwd().deleteTree(testing.io, home_path) catch {};

    const listener = try socket.Listener.open(home_path, 4);
    var service = try Service.init(testing.allocator, listener, .{ .daemon_id = @splat(7) });
    defer service.deinit();

    var socket_buffer: [c.PATH_MAX]u8 = undefined;
    const socket_path = try std.fmt.bufPrintSentinel(&socket_buffer, "{s}/Library/Application Support/daVinci/run/davincid.sock", .{home_path}, 0);
    const client = try connectPath(socket_path);
    defer _ = c.close(client);

    try service.step(&wait);
    const hello = try std.json.Stringify.valueAlloc(testing.allocator, .{
        .min_version = 0,
        .max_version = 0,
        .client_kind = "cli",
        .engine_build_id = handshake.default_engine_build_id,
    }, .{});
    defer testing.allocator.free(hello);
    var buffer: [4096]u8 = undefined;
    try writeAll(client, try protocol.encode(&buffer, .{ .message_type = .hello, .payload = hello }));
    {
        var frames: std.ArrayList(protocol.Frame) = .empty;
        defer freeFrames(testing.allocator, &frames);
        try service.step(&wait);
        try readFrames(&service, client, testing.allocator, &frames);
        try testing.expectEqual(@as(usize, 1), frames.items.len);
    }

    const wrong_id = "{\"request_id\":1,\"method\":\"server.stop\",\"params\":{\"daemon_id\":\"01010101010101010101010101010101\",\"expected_revision\":0}}";
    try writeAll(client, try protocol.encode(&buffer, .{ .message_type = .request, .payload = wrong_id }));
    try expectResponseCode(&service, client, "not_found");
    try testing.expect(service.stopReason() == null);

    const stale = "{\"request_id\":2,\"method\":\"server.stop\",\"params\":{\"daemon_id\":\"07070707070707070707070707070707\",\"expected_revision\":9}}";
    try writeAll(client, try protocol.encode(&buffer, .{ .message_type = .request, .payload = stale }));
    try expectResponseCode(&service, client, "revision_conflict");
    try testing.expect(service.stopReason() == null);

    const stop = "{\"request_id\":3,\"method\":\"server.stop\",\"params\":{\"daemon_id\":\"07070707070707070707070707070707\",\"expected_revision\":0}}";
    try writeAll(client, try protocol.encode(&buffer, .{ .message_type = .request, .payload = stop }));
    {
        var frames: std.ArrayList(protocol.Frame) = .empty;
        defer freeFrames(testing.allocator, &frames);
        try service.step(&wait);
        try readFrames(&service, client, testing.allocator, &frames);
        try testing.expectEqual(@as(usize, 1), frames.items.len);
        const parsed = try protocol.control.parseObject(testing.allocator, frames.items[0].payload);
        defer parsed.deinit();
        try testing.expect(parsed.value.object.get("result").? == .object);
    }
    try testing.expect(service.stopReason() != null);
    try testing.expectEqual(StopReason.request, service.stopReason().?);
}

fn expectResponseCode(service: *Service, client: c.fd_t, code: []const u8) !void {
    var frames: std.ArrayList(protocol.Frame) = .empty;
    defer freeFrames(testing.allocator, &frames);
    try service.step(&wait);
    try readFrames(service, client, testing.allocator, &frames);
    try testing.expectEqual(@as(usize, 1), frames.items.len);
    const parsed = try protocol.control.parseObject(testing.allocator, frames.items[0].payload);
    defer parsed.deinit();
    try testing.expectEqualStrings(code, parsed.value.object.get("error").?.object.get("code").?.string);
}

const TestSpawn = struct {
    fn run(_: ?*anyopaque, _: std.mem.Allocator, request: SpawnRequest) anyerror!Spawned {
        return .{ .device = try pty.Pty.open(request.size, null) };
    }
};

fn testService(listener: socket.Listener) !Service {
    return Service.init(testing.allocator, listener, .{
        .daemon_id = @splat(5),
        .spawn = .{ .context = null, .run = TestSpawn.run },
    });
}

fn openTestClient(service: *Service, home_path: []const u8) !c.fd_t {
    var socket_buffer: [c.PATH_MAX]u8 = undefined;
    const socket_path = try std.fmt.bufPrintSentinel(&socket_buffer, "{s}/Library/Application Support/daVinci/run/davincid.sock", .{home_path}, 0);
    const client = try connectPath(socket_path);
    errdefer _ = c.close(client);
    try service.step(&wait);

    const hello = try std.json.Stringify.valueAlloc(testing.allocator, .{
        .min_version = 0,
        .max_version = 0,
        .client_kind = "cli",
        .engine_build_id = handshake.default_engine_build_id,
    }, .{});
    defer testing.allocator.free(hello);
    var buffer: [2048]u8 = undefined;
    try writeAll(client, try protocol.encode(&buffer, .{ .message_type = .hello, .payload = hello }));
    {
        var frames: std.ArrayList(protocol.Frame) = .empty;
        defer freeFrames(testing.allocator, &frames);
        try service.step(&wait);
        try readFrames(service, client, testing.allocator, &frames);
        try testing.expectEqual(@as(usize, 1), frames.items.len);
        try testing.expectEqual(protocol.MessageType.welcome, frames.items[0].header.message_type);
    }
    return client;
}

fn callControl(service: *Service, client: c.fd_t, buffer: []u8, payload: []const u8) !std.json.Parsed(std.json.Value) {
    try writeAll(client, try protocol.encode(buffer, .{ .message_type = .request, .payload = payload }));
    var frames: std.ArrayList(protocol.Frame) = .empty;
    defer freeFrames(testing.allocator, &frames);
    try service.step(&wait);
    try readFrames(service, client, testing.allocator, &frames);
    for (frames.items) |frame| {
        if (frame.header.message_type != .response) continue;
        return protocol.control.parseObject(testing.allocator, frame.payload);
    }
    return error.NoResponse;
}

fn copyId(object: std.json.ObjectMap, key: []const u8, out: *[32]u8) !void {
    const text = jsonString(object, key) orelse return error.Incomplete;
    if (text.len != 32) return error.Incomplete;
    @memcpy(out, text[0..32]);
}

fn expectResultCode(parsed: std.json.Parsed(std.json.Value), code: []const u8) !void {
    const error_object = parsed.value.object.get("error") orelse return error.MissingError;
    try testing.expectEqualStrings(code, error_object.object.get("code").?.string);
}

test "control surface creates, lists, focuses, splits and closes over a live socket" {
    var home: [64:0]u8 = undefined;
    const template = "/private/tmp/davinci-control.XXXXXX";
    @memcpy(home[0..template.len], template);
    home[template.len] = 0;
    const made = mkdtemp(&home) orelse return error.TempDirectory;
    const home_path = std.mem.span(made);
    defer std.Io.Dir.cwd().deleteTree(testing.io, home_path) catch {};

    const listener = try socket.Listener.open(home_path, 4);
    var service = try testService(listener);
    defer service.deinit();
    const client = try openTestClient(&service, home_path);
    defer _ = c.close(client);

    var buffer: [8192]u8 = undefined;
    var window_id: [32]u8 = undefined;
    var tab_id: [32]u8 = undefined;
    var pane_id: [32]u8 = undefined;
    var second_pane: [32]u8 = undefined;
    var second_window: [32]u8 = undefined;

    {
        const parsed = try callControl(&service, client, &buffer, "{\"request_id\":1,\"method\":\"window.create\",\"params\":{\"title\":\"one\"}}");
        defer parsed.deinit();
        const result = parsed.value.object.get("result").?.object;
        try copyId(result, "window_id", &window_id);
        try copyId(result, "tab_id", &tab_id);
        try copyId(result, "pane_id", &pane_id);
        try testing.expectEqual(@as(u64, 1), jsonU64(result, "revision").?);
    }
    try testing.expectEqual(@as(usize, 1), service.paneCount());

    {
        const parsed = try callControl(&service, client, &buffer, "{\"request_id\":2,\"method\":\"window.list\",\"params\":{}}");
        defer parsed.deinit();
        const result = parsed.value.object.get("result").?.object;
        try testing.expectEqual(@as(u64, 1), jsonU64(result, "revision").?);
        const windows = result.get("windows").?.array.items;
        try testing.expectEqual(@as(usize, 1), windows.len);
        const listed_window = windows[0].object;
        const listed_id = jsonString(listed_window, "window_id").?;
        try testing.expectEqualStrings(&window_id, listed_id);
        const tabs = listed_window.get("tabs").?.array.items;
        try testing.expectEqual(@as(usize, 1), tabs.len);
        const listed_panes = tabs[0].object.get("panes").?.array.items;
        try testing.expectEqual(@as(usize, 1), listed_panes.len);
        try testing.expectEqualStrings(&pane_id, jsonString(listed_panes[0].object, "pane_id").?);
        try testing.expectEqualStrings("terminal", jsonString(listed_panes[0].object, "kind").?);
    }

    {
        const parsed = try callControl(&service, client, &buffer, "{\"request_id\":2,\"method\":\"window.list\",\"params\":{\"offset\":5}}");
        defer parsed.deinit();
        const result = parsed.value.object.get("result").?.object;
        try testing.expectEqual(@as(usize, 0), result.get("windows").?.array.items.len);
        try testing.expect(result.get("next_offset") == null);
    }

    {
        const request = try std.fmt.allocPrint(testing.allocator, "{{\"request_id\":3,\"method\":\"pane.split\",\"params\":{{\"pane_id\":\"{s}\",\"direction\":\"right\"}}}}", .{pane_id});
        defer testing.allocator.free(request);
        const parsed = try callControl(&service, client, &buffer, request);
        defer parsed.deinit();
        const result = parsed.value.object.get("result").?.object;
        try copyId(result, "pane_id", &second_pane);
        try testing.expectEqual(@as(u64, 2), jsonU64(result, "revision").?);
    }
    try testing.expectEqual(@as(usize, 2), service.paneCount());

    {
        const request = try std.fmt.allocPrint(testing.allocator, "{{\"request_id\":4,\"method\":\"pane.focus\",\"params\":{{\"pane_id\":\"{s}\"}}}}", .{pane_id});
        defer testing.allocator.free(request);
        const parsed = try callControl(&service, client, &buffer, request);
        defer parsed.deinit();
        const result = parsed.value.object.get("result").?.object;
        try testing.expectEqual(@as(u64, 3), jsonU64(result, "revision").?);
    }

    {
        const request = try std.fmt.allocPrint(testing.allocator, "{{\"request_id\":5,\"method\":\"pane.close\",\"params\":{{\"pane_id\":\"{s}\",\"expected_revision\":3}}}}", .{second_pane});
        defer testing.allocator.free(request);
        const parsed = try callControl(&service, client, &buffer, request);
        defer parsed.deinit();
        const result = parsed.value.object.get("result").?.object;
        try testing.expectEqual(@as(u64, 4), jsonU64(result, "revision").?);
    }

    {
        const parsed = try callControl(&service, client, &buffer, "{\"request_id\":6,\"method\":\"pane.undo\",\"params\":{}}");
        defer parsed.deinit();
        const result = parsed.value.object.get("result").?.object;
        try testing.expectEqualStrings(&second_pane, jsonString(result, "restored_id").?);
        try testing.expectEqualStrings("pane", jsonString(result, "kind").?);
        try testing.expectEqual(@as(u64, 5), jsonU64(result, "revision").?);
    }

    {
        const request = try std.fmt.allocPrint(testing.allocator, "{{\"request_id\":7,\"method\":\"tab.create\",\"params\":{{\"window_id\":\"{s}\",\"title\":\"second\"}}}}", .{window_id});
        defer testing.allocator.free(request);
        const parsed = try callControl(&service, client, &buffer, request);
        defer parsed.deinit();
        const result = parsed.value.object.get("result").?.object;
        try testing.expectEqual(@as(u64, 6), jsonU64(result, "revision").?);
    }

    {
        const parsed = try callControl(&service, client, &buffer, "{\"request_id\":8,\"method\":\"window.create\",\"params\":{\"title\":\"two\"}}");
        defer parsed.deinit();
        const result = parsed.value.object.get("result").?.object;
        try copyId(result, "window_id", &second_window);
        try testing.expectEqual(@as(u64, 7), jsonU64(result, "revision").?);
    }

    {
        const request = try std.fmt.allocPrint(testing.allocator, "{{\"request_id\":9,\"method\":\"tab.move\",\"params\":{{\"tab_id\":\"{s}\",\"window_id\":\"{s}\",\"index\":0,\"expected_revision\":7}}}}", .{ tab_id, second_window });
        defer testing.allocator.free(request);
        const parsed = try callControl(&service, client, &buffer, request);
        defer parsed.deinit();
        const result = parsed.value.object.get("result").?.object;
        try testing.expectEqual(@as(u64, 8), jsonU64(result, "revision").?);
    }

    {
        // The schema rejects a missing split direction before dispatch.
        const request = try std.fmt.allocPrint(testing.allocator, "{{\"request_id\":10,\"method\":\"pane.split\",\"params\":{{\"pane_id\":\"{s}\"}}}}", .{pane_id});
        defer testing.allocator.free(request);
        const parsed = try callControl(&service, client, &buffer, request);
        defer parsed.deinit();
        try expectResultCode(parsed, "invalid_params");
        try testing.expectEqual(@as(u64, 8), service.revision());
    }

    {
        const request = try std.fmt.allocPrint(testing.allocator, "{{\"request_id\":11,\"method\":\"window.close\",\"params\":{{\"window_id\":\"11111111111111111111111111111111\",\"expected_revision\":8}}}}", .{});
        defer testing.allocator.free(request);
        const parsed = try callControl(&service, client, &buffer, request);
        defer parsed.deinit();
        try expectResultCode(parsed, "not_found");
        try testing.expectEqual(@as(u64, 8), service.revision());
    }

    {
        const request = try std.fmt.allocPrint(testing.allocator, "{{\"request_id\":12,\"method\":\"pane.close\",\"params\":{{\"pane_id\":\"{s}\",\"expected_revision\":0}}}}", .{pane_id});
        defer testing.allocator.free(request);
        const parsed = try callControl(&service, client, &buffer, request);
        defer parsed.deinit();
        try expectResultCode(parsed, "revision_conflict");
        try testing.expectEqual(@as(u64, 8), service.revision());
    }
}

test "pane.attach returns a snapshot and detach ends the subscription" {
    var home: [64:0]u8 = undefined;
    const template = "/private/tmp/davinci-attach.XXXXXX";
    @memcpy(home[0..template.len], template);
    home[template.len] = 0;
    const made = mkdtemp(&home) orelse return error.TempDirectory;
    const home_path = std.mem.span(made);
    defer std.Io.Dir.cwd().deleteTree(testing.io, home_path) catch {};

    const listener = try socket.Listener.open(home_path, 4);
    var service = try testService(listener);
    defer service.deinit();
    const client = try openTestClient(&service, home_path);
    defer _ = c.close(client);

    var buffer: [8192]u8 = undefined;
    var pane_id: [32]u8 = undefined;
    {
        const parsed = try callControl(&service, client, &buffer, "{\"request_id\":1,\"method\":\"window.create\",\"params\":{}}");
        defer parsed.deinit();
        try copyId(parsed.value.object.get("result").?.object, "pane_id", &pane_id);
    }

    const request = try std.fmt.allocPrint(testing.allocator, "{{\"request_id\":2,\"method\":\"pane.attach\",\"params\":{{\"pane_id\":\"{s}\",\"view_size\":{{\"cols\":80,\"rows\":24,\"cell_w\":8,\"cell_h\":16}}}}}}", .{pane_id});
    defer testing.allocator.free(request);
    try writeAll(client, try protocol.encode(&buffer, .{ .message_type = .request, .payload = request }));

    var stream_id: u64 = 0;
    var saw_begin = false;
    var saw_end = false;
    const deadline = peer.monotonicMs() + 2_000;
    while ((!saw_begin or !saw_end) and peer.monotonicMs() < deadline) {
        var frames: std.ArrayList(protocol.Frame) = .empty;
        defer freeFrames(testing.allocator, &frames);
        try service.step(&wait);
        readFrames(&service, client, testing.allocator, &frames) catch |err| switch (err) {
            error.Timeout => continue,
            else => return err,
        };
        for (frames.items) |frame| switch (frame.header.message_type) {
            .response => {
                const parsed = try protocol.control.parseObject(testing.allocator, frame.payload);
                defer parsed.deinit();
                const result = parsed.value.object.get("result").?.object;
                stream_id = jsonU64(result, "stream_id").?;
                try testing.expect(stream_id != 0);
            },
            .snapshot_begin => {
                saw_begin = true;
                try testing.expectEqual(stream_id, frame.header.stream_id);
            },
            .snapshot_end => {
                saw_end = true;
                try testing.expectEqual(stream_id, frame.header.stream_id);
            },
            else => {},
        };
    }
    try testing.expect(saw_begin);
    try testing.expect(saw_end);

    const detach = try std.fmt.allocPrint(testing.allocator, "{{\"request_id\":3,\"method\":\"pane.detach\",\"params\":{{\"stream_id\":{d}}}}}", .{stream_id});
    defer testing.allocator.free(detach);
    const parsed = try callControl(&service, client, &buffer, detach);
    defer parsed.deinit();
    try testing.expect(parsed.value.object.get("result") != null);
}

test "re-attaching the same pane retires the previous subscription" {
    var home: [64:0]u8 = undefined;
    const template = "/private/tmp/davinci-reattach.XXXXXX";
    @memcpy(home[0..template.len], template);
    home[template.len] = 0;
    const made = mkdtemp(&home) orelse return error.TempDirectory;
    const home_path = std.mem.span(made);
    defer std.Io.Dir.cwd().deleteTree(testing.io, home_path) catch {};

    const listener = try socket.Listener.open(home_path, 4);
    var service = try testService(listener);
    defer service.deinit();
    const client = try openTestClient(&service, home_path);
    defer _ = c.close(client);

    var buffer: [8192]u8 = undefined;
    var pane_id: [32]u8 = undefined;
    {
        const parsed = try callControl(&service, client, &buffer, "{\"request_id\":1,\"method\":\"window.create\",\"params\":{}}");
        defer parsed.deinit();
        try copyId(parsed.value.object.get("result").?.object, "pane_id", &pane_id);
    }

    // Attach twice on the same connection, as a view does for every settled
    // size. The second attach must replace the first subscription instead of
    // leaking a subscriber slot.
    var streams: [2]u64 = undefined;
    for (0..2) |index| {
        const request = try std.fmt.allocPrint(testing.allocator, "{{\"request_id\":{d},\"method\":\"pane.attach\",\"params\":{{\"pane_id\":\"{s}\",\"view_size\":{{\"cols\":80,\"rows\":24,\"cell_w\":8,\"cell_h\":16}}}}}}", .{ index + 2, pane_id });
        defer testing.allocator.free(request);
        try writeAll(client, try protocol.encode(&buffer, .{ .message_type = .request, .payload = request }));

        var saw_end = false;
        const deadline = peer.monotonicMs() + 2_000;
        while (!saw_end and peer.monotonicMs() < deadline) {
            var frames: std.ArrayList(protocol.Frame) = .empty;
            defer freeFrames(testing.allocator, &frames);
            try service.step(&wait);
            readFrames(&service, client, testing.allocator, &frames) catch |err| switch (err) {
                error.Timeout => continue,
                else => return err,
            };
            for (frames.items) |frame| switch (frame.header.message_type) {
                .response => {
                    const parsed = try protocol.control.parseObject(testing.allocator, frame.payload);
                    defer parsed.deinit();
                    streams[index] = jsonU64(parsed.value.object.get("result").?.object, "stream_id").?;
                },
                .snapshot_end => {
                    try testing.expectEqual(streams[index], frame.header.stream_id);
                    saw_end = true;
                },
                else => {},
            };
        }
        try testing.expect(saw_end);
    }
    try testing.expect(streams[0] != streams[1]);

    const pane = service.findPaneById(try model.Id.parseHex(&pane_id)).?;
    var subscribers: usize = 0;
    for (pane.subscribers) |slot| {
        if (slot != null) subscribers += 1;
    }
    try testing.expectEqual(@as(usize, 1), subscribers);

    const detach_old = try std.fmt.allocPrint(testing.allocator, "{{\"request_id\":10,\"method\":\"pane.detach\",\"params\":{{\"stream_id\":{d}}}}}", .{streams[0]});
    defer testing.allocator.free(detach_old);
    const retired = try callControl(&service, client, &buffer, detach_old);
    defer retired.deinit();
    try expectResultCode(retired, "not_found");

    const detach_new = try std.fmt.allocPrint(testing.allocator, "{{\"request_id\":11,\"method\":\"pane.detach\",\"params\":{{\"stream_id\":{d}}}}}", .{streams[1]});
    defer testing.allocator.free(detach_new);
    const live = try callControl(&service, client, &buffer, detach_new);
    defer live.deinit();
    try testing.expect(live.value.object.get("result") != null);
}

test "windowed attach records live output so its acknowledgment keeps the client" {
    var home: [64:0]u8 = undefined;
    const template = "/private/tmp/davinci-windowed-ack.XXXXXX";
    @memcpy(home[0..template.len], template);
    home[template.len] = 0;
    const made = mkdtemp(&home) orelse return error.TempDirectory;
    const home_path = std.mem.span(made);
    defer std.Io.Dir.cwd().deleteTree(testing.io, home_path) catch {};

    const listener = try socket.Listener.open(home_path, 4);
    var service = try testService(listener);
    defer service.deinit();
    const client = try openTestClient(&service, home_path);
    defer _ = c.close(client);

    var buffer: [8192]u8 = undefined;
    var pane_id: [32]u8 = undefined;
    {
        const parsed = try callControl(&service, client, &buffer, "{\"request_id\":1,\"method\":\"window.create\",\"params\":{}}");
        defer parsed.deinit();
        try copyId(parsed.value.object.get("result").?.object, "pane_id", &pane_id);
    }

    const request = try std.fmt.allocPrint(testing.allocator, "{{\"request_id\":2,\"method\":\"pane.attach\",\"params\":{{\"pane_id\":\"{s}\",\"view_size\":{{\"cols\":80,\"rows\":24,\"cell_w\":8,\"cell_h\":16}},\"subscription\":{{\"initial_window_bytes\":65536,\"screen_only\":false,\"compression\":false}}}}}}", .{pane_id});
    defer testing.allocator.free(request);
    try writeAll(client, try protocol.encode(&buffer, .{ .message_type = .request, .payload = request }));

    var stream_id: u64 = 0;
    var saw_end = false;
    const attach_deadline = peer.monotonicMs() + 2_000;
    while (!saw_end and peer.monotonicMs() < attach_deadline) {
        var frames: std.ArrayList(protocol.Frame) = .empty;
        defer freeFrames(testing.allocator, &frames);
        try service.step(&wait);
        readFrames(&service, client, testing.allocator, &frames) catch |err| switch (err) {
            error.Timeout => continue,
            else => return err,
        };
        for (frames.items) |frame| switch (frame.header.message_type) {
            .response => {
                const parsed = try protocol.control.parseObject(testing.allocator, frame.payload);
                defer parsed.deinit();
                stream_id = jsonU64(parsed.value.object.get("result").?.object, "stream_id").?;
            },
            .snapshot_end => saw_end = true,
            else => {},
        };
    }
    try testing.expect(saw_end);
    try testing.expect(stream_id != 0);

    var pane: ?*panes.Pane = null;
    for (&service.pane_slots) |*slot| {
        if (slot.*) |value| {
            pane = value;
            break;
        }
    }
    const runtime = pane orelse return error.MissingPane;
    try runtime.processOutput("hello\n");
    service.pumpAllAttachments();

    var last_sequence: u64 = 0;
    var total_bytes: u64 = 0;
    const output_deadline = peer.monotonicMs() + 2_000;
    while (last_sequence == 0 and peer.monotonicMs() < output_deadline) {
        var frames: std.ArrayList(protocol.Frame) = .empty;
        defer freeFrames(testing.allocator, &frames);
        try service.step(&wait);
        readFrames(&service, client, testing.allocator, &frames) catch |err| switch (err) {
            error.Timeout => continue,
            else => return err,
        };
        for (frames.items) |frame| {
            if (frame.header.message_type != .output) continue;
            last_sequence = frame.header.sequence;
            total_bytes += frame.payload.len;
        }
    }
    try testing.expect(last_sequence != 0);
    try testing.expect(total_bytes != 0);

    var ack_buffer: [16]u8 = undefined;
    const ack = try protocol.binary.encode(&ack_buffer, .{ .output_ack = .{
        .highest_sequence_applied = last_sequence,
        .total_output_bytes_consumed = total_bytes,
    } });
    try writeAll(client, try protocol.encode(&buffer, .{
        .message_type = .output_ack,
        .stream_id = stream_id,
        .payload = ack,
    }));
    try service.step(&wait);
    try testing.expectEqual(@as(usize, 1), service.peerCount());

    // The connection still accepts live output after the acknowledgment. A
    // missing send record would have closed it above.
    try runtime.processOutput("world\n");
    service.pumpAllAttachments();

    var second_sequence: u64 = 0;
    const second_deadline = peer.monotonicMs() + 2_000;
    while (second_sequence <= last_sequence and peer.monotonicMs() < second_deadline) {
        var frames: std.ArrayList(protocol.Frame) = .empty;
        defer freeFrames(testing.allocator, &frames);
        try service.step(&wait);
        readFrames(&service, client, testing.allocator, &frames) catch |err| switch (err) {
            error.Timeout => continue,
            else => return err,
        };
        for (frames.items) |frame| {
            if (frame.header.message_type != .output) continue;
            second_sequence = frame.header.sequence;
        }
    }
    try testing.expect(second_sequence > last_sequence);
    try testing.expectEqual(@as(usize, 1), service.peerCount());
}

test "pane.resize updates a live pane without a new stream or snapshot" {
    var home: [64:0]u8 = undefined;
    const template = "/private/tmp/davinci-resize.XXXXXX";
    @memcpy(home[0..template.len], template);
    home[template.len] = 0;
    const made = mkdtemp(&home) orelse return error.TempDirectory;
    const home_path = std.mem.span(made);
    defer std.Io.Dir.cwd().deleteTree(testing.io, home_path) catch {};

    const listener = try socket.Listener.open(home_path, 4);
    var service = try testService(listener);
    defer service.deinit();
    const client = try openTestClient(&service, home_path);
    defer _ = c.close(client);

    var buffer: [8192]u8 = undefined;
    var pane_id: [32]u8 = undefined;
    {
        const parsed = try callControl(&service, client, &buffer, "{\"request_id\":1,\"method\":\"window.create\",\"params\":{}}");
        defer parsed.deinit();
        try copyId(parsed.value.object.get("result").?.object, "pane_id", &pane_id);
    }

    const attach_req = try std.fmt.allocPrint(testing.allocator, "{{\"request_id\":2,\"method\":\"pane.attach\",\"params\":{{\"pane_id\":\"{s}\",\"view_size\":{{\"cols\":80,\"rows\":24,\"cell_w\":8,\"cell_h\":16}},\"subscription\":{{\"initial_window_bytes\":65536,\"screen_only\":false,\"compression\":false}}}}}}", .{pane_id});
    defer testing.allocator.free(attach_req);
    try writeAll(client, try protocol.encode(&buffer, .{ .message_type = .request, .payload = attach_req }));

    var stream_id: u64 = 0;
    var saw_end = false;
    const attach_deadline = peer.monotonicMs() + 2_000;
    while (!saw_end and peer.monotonicMs() < attach_deadline) {
        var frames: std.ArrayList(protocol.Frame) = .empty;
        defer freeFrames(testing.allocator, &frames);
        try service.step(&wait);
        readFrames(&service, client, testing.allocator, &frames) catch |err| switch (err) {
            error.Timeout => continue,
            else => return err,
        };
        for (frames.items) |frame| switch (frame.header.message_type) {
            .response => {
                const parsed = try protocol.control.parseObject(testing.allocator, frame.payload);
                defer parsed.deinit();
                stream_id = jsonU64(parsed.value.object.get("result").?.object, "stream_id").?;
            },
            .snapshot_end => saw_end = true,
            else => {},
        };
    }
    try testing.expect(saw_end);
    try testing.expect(stream_id != 0);

    const runtime = service.findPaneById(try model.Id.parseHex(&pane_id)).?;
    try runtime.processOutput("before\n");
    service.pumpAllAttachments();

    const resize_req = try std.fmt.allocPrint(testing.allocator, "{{\"request_id\":3,\"method\":\"pane.resize\",\"params\":{{\"pane_id\":\"{s}\",\"view_size\":{{\"cols\":100,\"rows\":30,\"cell_w\":9,\"cell_h\":18}}}}}}", .{pane_id});
    defer testing.allocator.free(resize_req);
    try writeAll(client, try protocol.encode(&buffer, .{ .message_type = .request, .payload = resize_req }));

    var saw_result = false;
    var saw_snapshot = false;
    var saw_resize = false;
    var resize_sequence: u64 = 0;
    var last_sequence: u64 = 0;
    var output_bytes: u64 = 0;
    const resize_deadline = peer.monotonicMs() + 2_000;
    while ((!saw_result or !saw_resize) and peer.monotonicMs() < resize_deadline) {
        var frames: std.ArrayList(protocol.Frame) = .empty;
        defer freeFrames(testing.allocator, &frames);
        try service.step(&wait);
        readFrames(&service, client, testing.allocator, &frames) catch |err| switch (err) {
            error.Timeout => continue,
            else => return err,
        };
        for (frames.items) |frame| switch (frame.header.message_type) {
            .response => {
                const parsed = try protocol.control.parseObject(testing.allocator, frame.payload);
                defer parsed.deinit();
                try testing.expectEqual(@as(u64, 3), jsonU64(parsed.value.object, "request_id").?);
                try testing.expectEqual(@as(usize, 0), parsed.value.object.get("result").?.object.count());
                saw_result = true;
            },
            .snapshot_begin, .snapshot_chunk, .snapshot_end => saw_snapshot = true,
            .resize => {
                try testing.expectEqual(stream_id, frame.header.stream_id);
                const decoded = try protocol.binary.decode(.resize, frame.payload);
                try testing.expectEqual(@as(u16, 100), decoded.resize.cols);
                try testing.expectEqual(@as(u16, 30), decoded.resize.rows);
                try testing.expectEqual(@as(u16, 9), decoded.resize.cell_w);
                try testing.expectEqual(@as(u16, 18), decoded.resize.cell_h);
                resize_sequence = frame.header.sequence;
                last_sequence = frame.header.sequence;
                saw_resize = true;
            },
            .output => {
                try testing.expectEqual(stream_id, frame.header.stream_id);
                last_sequence = frame.header.sequence;
                output_bytes += frame.payload.len;
            },
            else => {},
        };
    }
    try testing.expect(saw_result);
    try testing.expect(!saw_snapshot);
    try testing.expect(saw_resize);
    try testing.expectEqual(@as(u16, 100), runtime.size.grid.columns);
    try testing.expectEqual(@as(u16, 30), runtime.size.grid.rows);

    try runtime.processOutput("after\n");
    service.pumpAllAttachments();

    const after_deadline = peer.monotonicMs() + 2_000;
    while (last_sequence <= resize_sequence and peer.monotonicMs() < after_deadline) {
        var frames: std.ArrayList(protocol.Frame) = .empty;
        defer freeFrames(testing.allocator, &frames);
        try service.step(&wait);
        readFrames(&service, client, testing.allocator, &frames) catch |err| switch (err) {
            error.Timeout => continue,
            else => return err,
        };
        for (frames.items) |frame| switch (frame.header.message_type) {
            .snapshot_begin, .snapshot_chunk, .snapshot_end => saw_snapshot = true,
            .output => {
                try testing.expectEqual(stream_id, frame.header.stream_id);
                last_sequence = frame.header.sequence;
                output_bytes += frame.payload.len;
            },
            else => {},
        };
    }
    try testing.expect(!saw_snapshot);
    try testing.expect(last_sequence > resize_sequence);

    // Resize consumes zero output credit, so acking the post-resize sequence
    // with only output payload bytes must keep the connection open.
    var ack_buffer: [16]u8 = undefined;
    const ack = try protocol.binary.encode(&ack_buffer, .{ .output_ack = .{
        .highest_sequence_applied = last_sequence,
        .total_output_bytes_consumed = output_bytes,
    } });
    try writeAll(client, try protocol.encode(&buffer, .{
        .message_type = .output_ack,
        .stream_id = stream_id,
        .payload = ack,
    }));
    try service.step(&wait);
    try testing.expectEqual(@as(usize, 1), service.peerCount());

    // Error paths: unknown pane, out-of-range size, and browser pane.
    {
        const bad_pane = try callControl(&service, client, &buffer, "{\"request_id\":4,\"method\":\"pane.resize\",\"params\":{\"pane_id\":\"11111111111111111111111111111111\",\"view_size\":{\"cols\":80,\"rows\":24,\"cell_w\":8,\"cell_h\":16}}}");
        defer bad_pane.deinit();
        try expectResultCode(bad_pane, "not_found");
    }
    {
        const bad_size = try std.fmt.allocPrint(testing.allocator, "{{\"request_id\":5,\"method\":\"pane.resize\",\"params\":{{\"pane_id\":\"{s}\",\"view_size\":{{\"cols\":1,\"rows\":24,\"cell_w\":8,\"cell_h\":16}}}}}}", .{pane_id});
        defer testing.allocator.free(bad_size);
        const parsed = try callControl(&service, client, &buffer, bad_size);
        defer parsed.deinit();
        try expectResultCode(parsed, "invalid_params");
    }
    {
        const split_browser = try std.fmt.allocPrint(testing.allocator, "{{\"request_id\":6,\"method\":\"pane.split\",\"params\":{{\"pane_id\":\"{s}\",\"direction\":\"right\",\"new_pane\":{{\"kind\":\"browser\",\"url\":\"https://example.com\"}}}}}}", .{pane_id});
        defer testing.allocator.free(split_browser);
        const created = try callControl(&service, client, &buffer, split_browser);
        defer created.deinit();
        var browser_id: [32]u8 = undefined;
        try copyId(created.value.object.get("result").?.object, "pane_id", &browser_id);
        const browser_resize = try std.fmt.allocPrint(testing.allocator, "{{\"request_id\":7,\"method\":\"pane.resize\",\"params\":{{\"pane_id\":\"{s}\",\"view_size\":{{\"cols\":80,\"rows\":24,\"cell_w\":8,\"cell_h\":16}}}}}}", .{browser_id});
        defer testing.allocator.free(browser_resize);
        const parsed = try callControl(&service, client, &buffer, browser_resize);
        defer parsed.deinit();
        try expectResultCode(parsed, "unsupported");
    }
}

test "service routes PTY output through the pane authority and replies" {
    var home: [64:0]u8 = undefined;
    const template = "/private/tmp/davinci-pane-service.XXXXXX";
    @memcpy(home[0..template.len], template);
    home[template.len] = 0;
    const made = mkdtemp(&home) orelse return error.TempDirectory;
    const home_path = std.mem.span(made);
    defer std.Io.Dir.cwd().deleteTree(testing.io, home_path) catch {};

    const listener = try socket.Listener.open(home_path, 4);
    var service = try Service.init(testing.allocator, listener, .{});
    defer service.deinit();

    const size: pty.Size = .{ .cols = 80, .rows = 24 };
    var opened = try pty.Pty.openWithSlave(size, null);
    defer _ = c.close(opened.slave);
    var settings: c.termios = undefined;
    try testing.expectEqual(@as(c_int, 0), c.tcgetattr(opened.slave, &settings));
    cfmakeraw(&settings);
    try testing.expectEqual(@as(c_int, 0), c.tcsetattr(opened.slave, .NOW, &settings));
    const slave_flags = c.fcntl(opened.slave, c.F.GETFL);
    try testing.expect(slave_flags != -1);
    try testing.expectEqual(@as(c_int, 0), c.fcntl(
        opened.slave,
        c.F.SETFL,
        slave_flags | @as(c_int, @bitCast(c.O{ .NONBLOCK = true })),
    ));

    const handle = service.loop.addPane(opened.pty) catch |err| {
        opened.pty.close();
        return err;
    };
    const runtime = try panes.Pane.init(testing.allocator, &service.loop, handle, model.Id.fromInt(1), size, null);
    try service.adoptPaneRuntime(runtime);
    try testing.expectEqual(@as(usize, 1), service.paneCount());

    try testing.expectEqual(@as(isize, 4), c.write(opened.slave, "\x1b[6n", 4));
    var reply: [16]u8 = undefined;
    var reply_len: usize = 0;
    const deadline = peer.monotonicMs() + 2_000;
    while (reply_len < 6 and peer.monotonicMs() < deadline) {
        try service.step(&wait);
        const count = c.read(opened.slave, reply[reply_len..].ptr, reply.len - reply_len);
        if (count > 0) {
            reply_len += @intCast(count);
            continue;
        }
        if (count < 0 and c.errno(count) != .AGAIN) return error.ReadFailed;
    }
    try testing.expectEqualStrings("\x1b[1;1R", reply[0..reply_len]);
}

const DeviceSpawn = struct {
    slave: c.fd_t = -1,
    size: pty.Size = .{ .cols = 80, .rows = 24 },

    fn run(context: ?*anyopaque, _: std.mem.Allocator, request: SpawnRequest) anyerror!Spawned {
        const self: *DeviceSpawn = @ptrCast(@alignCast(context.?));
        const opened = try pty.Pty.openWithSlave(request.size, null);
        self.slave = opened.slave;
        self.size = request.size;
        return .{ .device = opened.pty };
    }
};

fn rawDescriptor(fd: c.fd_t) !void {
    var settings: c.termios = undefined;
    if (c.tcgetattr(fd, &settings) != 0) return error.Termios;
    cfmakeraw(&settings);
    if (c.tcsetattr(fd, .NOW, &settings) != 0) return error.Termios;
    const flags = c.fcntl(fd, c.F.GETFL);
    if (flags == -1) return error.DescriptorFlags;
    if (c.fcntl(fd, c.F.SETFL, flags | @as(c_int, @bitCast(c.O{ .NONBLOCK = true }))) == -1)
        return error.DescriptorFlags;
}

fn writeSlave(fd: c.fd_t, bytes: []const u8) !void {
    var offset: usize = 0;
    while (offset < bytes.len) {
        const count = c.write(fd, bytes[offset..].ptr, bytes.len - offset);
        if (count > 0) {
            offset += @intCast(count);
            continue;
        }
        if (count < 0 and c.errno(count) == .AGAIN) continue;
        return error.WriteFailed;
    }
}

fn waitForScreen(service: *Service, pane: *panes.Pane, needle: []const u8) !void {
    const deadline = peer.monotonicMs() + 2_000;
    while (peer.monotonicMs() < deadline) {
        try service.step(&wait);
        const result = try scripting.read(testing.allocator, scriptTarget(pane), .screen, null);
        const found = std.mem.indexOf(u8, result.text, needle) != null;
        result.deinit(testing.allocator);
        if (found) return;
    }
    return error.Timeout;
}

const test_theme: terminal.Theme = terminal.Theme.initAnsi(
    .{ .r = 0xE6, .g = 0xE9, .b = 0xEC },
    .{ .r = 0x1C, .g = 0x1C, .b = 0x1C },
    .{ .r = 0x7F, .g = 0xD1, .b = 0xC1 },
    .{
        .{ .r = 0x01, .g = 0x02, .b = 0x03 },
        .{ .r = 0x11, .g = 0x12, .b = 0x13 },
        .{ .r = 0x21, .g = 0x22, .b = 0x23 },
        .{ .r = 0x31, .g = 0x32, .b = 0x33 },
        .{ .r = 0x41, .g = 0x42, .b = 0x43 },
        .{ .r = 0x51, .g = 0x52, .b = 0x53 },
        .{ .r = 0x61, .g = 0x62, .b = 0x63 },
        .{ .r = 0x71, .g = 0x72, .b = 0x73 },
        .{ .r = 0x81, .g = 0x82, .b = 0x83 },
        .{ .r = 0x91, .g = 0x92, .b = 0x93 },
        .{ .r = 0xA1, .g = 0xA2, .b = 0xA3 },
        .{ .r = 0xB1, .g = 0xB2, .b = 0xB3 },
        .{ .r = 0xC1, .g = 0xC2, .b = 0xC3 },
        .{ .r = 0xD1, .g = 0xD2, .b = 0xD3 },
        .{ .r = 0xE1, .g = 0xE2, .b = 0xE3 },
        .{ .r = 0xF1, .g = 0xF2, .b = 0xF3 },
    },
    .dark,
);

const theme_request = "{\"request_id\":20,\"method\":\"theme.set\",\"params\":{\"foreground\":\"#e6e9ec\",\"background\":\"#1c1c1c\",\"cursor\":\"#7fd1c1\",\"palette\":[\"#010203\",\"#111213\",\"#212223\",\"#313233\",\"#414243\",\"#515253\",\"#616263\",\"#717273\",\"#818283\",\"#919293\",\"#a1a2a3\",\"#b1b2b3\",\"#c1c2c3\",\"#d1d2d3\",\"#e1e2e3\",\"#f1f2f3\"],\"scheme\":\"dark\"}}";

fn expectSlaveReply(service: *Service, slave: c.fd_t, query: []const u8, expected: []const u8) !void {
    try writeSlave(slave, query);
    var received: std.ArrayList(u8) = .empty;
    defer received.deinit(testing.allocator);
    const deadline = peer.monotonicMs() + 2_000;
    while (received.items.len < expected.len and peer.monotonicMs() < deadline) {
        try service.step(&wait);
        var buffer: [256]u8 = undefined;
        while (true) {
            const count = c.read(slave, &buffer, buffer.len);
            if (count > 0) {
                try received.appendSlice(testing.allocator, buffer[0..@intCast(count)]);
                continue;
            }
            if (count < 0 and c.errno(count) == .AGAIN) break;
            if (count == 0) break;
            if (c.errno(count) == .INTR) continue;
            return error.ReadFailed;
        }
    }
    try testing.expectEqualStrings(expected, received.items);
}

/// Opens one PTY per spawned device and remembers its slave, so a test can
/// talk to several panes on one service.
const MultiDeviceSpawn = struct {
    slaves: [8]c.fd_t = @splat(-1),
    count: usize = 0,

    fn deinit(self: *MultiDeviceSpawn) void {
        for (self.slaves) |slave| {
            if (slave >= 0) _ = c.close(slave);
        }
        self.count = 0;
    }

    fn run(context: ?*anyopaque, _: std.mem.Allocator, request: SpawnRequest) anyerror!Spawned {
        const self: *MultiDeviceSpawn = @ptrCast(@alignCast(context.?));
        if (self.count >= self.slaves.len) return error.TooManyPanes;
        const opened = try pty.Pty.openWithSlave(request.size, null);
        self.slaves[self.count] = opened.slave;
        self.count += 1;
        return .{ .device = opened.pty };
    }
};

fn openStateDir(home_path: []const u8) !c.fd_t {
    var buffer: [c.PATH_MAX]u8 = undefined;
    const path = try std.fmt.bufPrintSentinel(&buffer, "{s}/Library/Application Support/daVinci", .{home_path}, 0);
    return std.posix.openat(std.posix.AT.FDCWD, path, .{ .DIRECTORY = true, .NOFOLLOW = true, .CLOEXEC = true }, 0);
}

fn createDevicePane(service: *Service, client: c.fd_t, buffer: []u8) ![32]u8 {
    var pane_id: [32]u8 = undefined;
    const parsed = try callControl(service, client, buffer, "{\"request_id\":1,\"method\":\"window.create\",\"params\":{}}");
    defer parsed.deinit();
    try copyId(parsed.value.object.get("result").?.object, "pane_id", &pane_id);
    return pane_id;
}

test "pane.info omits a title and facts it cannot attribute" {
    var home: [64:0]u8 = undefined;
    const template = "/private/tmp/davinci-info.XXXXXX";
    @memcpy(home[0..template.len], template);
    home[template.len] = 0;
    const made = mkdtemp(&home) orelse return error.TempDirectory;
    const home_path = std.mem.span(made);
    defer std.Io.Dir.cwd().deleteTree(testing.io, home_path) catch {};

    const listener = try socket.Listener.open(home_path, 4);
    var spawner: DeviceSpawn = .{ .size = .{ .cols = 20, .rows = 3 } };
    var service = try Service.init(testing.allocator, listener, .{
        .daemon_id = @splat(5),
        .spawn = .{ .context = &spawner, .run = DeviceSpawn.run },
        .default_size = spawner.size,
    });
    defer service.deinit();
    const client = try openTestClient(&service, home_path);
    defer _ = c.close(client);

    var buffer: [8192]u8 = undefined;
    const pane_id = try createDevicePane(&service, client, &buffer);
    const pane = service.findPaneById(try model.Id.parseHex(&pane_id)).?;
    try rawDescriptor(spawner.slave);
    try writeSlave(spawner.slave, "\x1b]2;notes\x07ready");
    try waitForScreen(&service, pane, "ready");

    const request = try std.fmt.allocPrint(testing.allocator, "{{\"request_id\":2,\"method\":\"pane.info\",\"params\":{{\"pane_id\":\"{s}\"}}}}", .{pane_id});
    defer testing.allocator.free(request);
    const parsed = try callControl(&service, client, &buffer, request);
    defer parsed.deinit();
    const result = parsed.value.object.get("result").?.object;
    // The test PTY has no foreground process, so no title can be attributed
    // to a group and the program facts are omitted, never sent as null.
    try testing.expect(result.get("title") == null);
    for ([_][]const u8{ "name", "executable", "cwd", "progress" }) |key| {
        if (result.get(key)) |value| try testing.expect(value == .string);
    }

    const missing = "{\"request_id\":3,\"method\":\"pane.info\",\"params\":{\"pane_id\":\"0000000000000000000000000000000f\"}}";
    const failed = try callControl(&service, client, &buffer, missing);
    defer failed.deinit();
    try testing.expectEqualStrings("not_found", failed.value.object.get("error").?.object.get("code").?.string);
}

test "pane.read separates the screen from history and honors the byte limit" {
    var home: [64:0]u8 = undefined;
    const template = "/private/tmp/davinci-read.XXXXXX";
    @memcpy(home[0..template.len], template);
    home[template.len] = 0;
    const made = mkdtemp(&home) orelse return error.TempDirectory;
    const home_path = std.mem.span(made);
    defer std.Io.Dir.cwd().deleteTree(testing.io, home_path) catch {};

    const listener = try socket.Listener.open(home_path, 4);
    var spawner: DeviceSpawn = .{ .size = .{ .cols = 20, .rows = 3 } };
    var service = try Service.init(testing.allocator, listener, .{
        .daemon_id = @splat(5),
        .spawn = .{ .context = &spawner, .run = DeviceSpawn.run },
        .default_size = spawner.size,
    });
    defer service.deinit();
    const client = try openTestClient(&service, home_path);
    defer _ = c.close(client);

    var buffer: [8192]u8 = undefined;
    const pane_id = try createDevicePane(&service, client, &buffer);
    const pane = service.findPaneById(try model.Id.parseHex(&pane_id)).?;
    try rawDescriptor(spawner.slave);
    try writeSlave(spawner.slave, "one\r\ntwo\r\nthree\r\nfour\r\nfive");
    try waitForScreen(&service, pane, "five");

    {
        const request = try std.fmt.allocPrint(testing.allocator, "{{\"request_id\":2,\"method\":\"pane.read\",\"params\":{{\"pane_id\":\"{s}\",\"source\":\"screen\"}}}}", .{pane_id});
        defer testing.allocator.free(request);
        const parsed = try callControl(&service, client, &buffer, request);
        defer parsed.deinit();
        const result = parsed.value.object.get("result").?.object;
        try testing.expectEqualStrings("three\nfour\nfive", result.get("text").?.string);
        try testing.expect(!result.get("truncated").?.bool);
    }

    {
        const request = try std.fmt.allocPrint(testing.allocator, "{{\"request_id\":3,\"method\":\"pane.read\",\"params\":{{\"pane_id\":\"{s}\",\"source\":\"history\"}}}}", .{pane_id});
        defer testing.allocator.free(request);
        const parsed = try callControl(&service, client, &buffer, request);
        defer parsed.deinit();
        const result = parsed.value.object.get("result").?.object;
        try testing.expect(std.mem.startsWith(u8, result.get("text").?.string, "one\ntwo"));
        try testing.expect(!result.get("truncated").?.bool);
    }

    {
        const request = try std.fmt.allocPrint(testing.allocator, "{{\"request_id\":4,\"method\":\"pane.read\",\"params\":{{\"pane_id\":\"{s}\",\"source\":\"screen\",\"limit_bytes\":4}}}}", .{pane_id});
        defer testing.allocator.free(request);
        const parsed = try callControl(&service, client, &buffer, request);
        defer parsed.deinit();
        const result = parsed.value.object.get("result").?.object;
        const text = result.get("text").?.string;
        try testing.expect(text.len <= 4);
        try testing.expect(std.unicode.utf8ValidateSlice(text));
        try testing.expect(result.get("truncated").?.bool);
    }
}

test "pane.send keeps order when the PTY is backpressured" {
    var home: [64:0]u8 = undefined;
    const template = "/private/tmp/davinci-send.XXXXXX";
    @memcpy(home[0..template.len], template);
    home[template.len] = 0;
    const made = mkdtemp(&home) orelse return error.TempDirectory;
    const home_path = std.mem.span(made);
    defer std.Io.Dir.cwd().deleteTree(testing.io, home_path) catch {};

    const listener = try socket.Listener.open(home_path, 4);
    var spawner: DeviceSpawn = .{};
    var service = try Service.init(testing.allocator, listener, .{
        .daemon_id = @splat(5),
        .spawn = .{ .context = &spawner, .run = DeviceSpawn.run },
    });
    defer service.deinit();
    const client = try openTestClient(&service, home_path);
    defer _ = c.close(client);

    var buffer: [8192]u8 = undefined;
    const pane_id = try createDevicePane(&service, client, &buffer);
    try rawDescriptor(spawner.slave);

    const big = try testing.allocator.alloc(u8, 4 * 1024);
    defer testing.allocator.free(big);
    @memset(big, 'A');

    {
        const request = try std.fmt.allocPrint(testing.allocator, "{{\"request_id\":2,\"method\":\"pane.send\",\"params\":{{\"pane_id\":\"{s}\",\"text\":\"{s}\"}}}}", .{ pane_id, big });
        defer testing.allocator.free(request);
        const frame = try testing.allocator.alloc(u8, request.len + 64);
        defer testing.allocator.free(frame);
        const parsed = try callControl(&service, client, frame, request);
        defer parsed.deinit();
        try testing.expect(parsed.value.object.get("result") != null);
    }
    {
        const request = try std.fmt.allocPrint(testing.allocator, "{{\"request_id\":3,\"method\":\"pane.send\",\"params\":{{\"pane_id\":\"{s}\",\"text\":\"TAIL\"}}}}", .{pane_id});
        defer testing.allocator.free(request);
        const parsed = try callControl(&service, client, &buffer, request);
        defer parsed.deinit();
        try testing.expect(parsed.value.object.get("result") != null);
    }

    var received: std.ArrayList(u8) = .empty;
    defer received.deinit(testing.allocator);
    const deadline = peer.monotonicMs() + 5_000;
    while (received.items.len < big.len + 4 and peer.monotonicMs() < deadline) {
        try service.step(&wait);
        var chunk: [4096]u8 = undefined;
        while (true) {
            const count = c.read(spawner.slave, &chunk, chunk.len);
            if (count > 0) {
                try received.appendSlice(testing.allocator, chunk[0..@intCast(count)]);
                continue;
            }
            if (count < 0 and c.errno(count) == .AGAIN) break;
            if (count == 0) break;
            if (c.errno(count) == .INTR) continue;
            return error.ReadFailed;
        }
    }
    try testing.expectEqual(big.len + 4, received.items.len);
    try testing.expectEqualSlices(u8, big, received.items[0..big.len]);
    try testing.expectEqualStrings("TAIL", received.items[big.len..]);
}

test "pane scripting rejects invalid params and unknown panes" {
    var home: [64:0]u8 = undefined;
    const template = "/private/tmp/davinci-script-errors.XXXXXX";
    @memcpy(home[0..template.len], template);
    home[template.len] = 0;
    const made = mkdtemp(&home) orelse return error.TempDirectory;
    const home_path = std.mem.span(made);
    defer std.Io.Dir.cwd().deleteTree(testing.io, home_path) catch {};

    const listener = try socket.Listener.open(home_path, 4);
    var service = try testService(listener);
    defer service.deinit();
    const client = try openTestClient(&service, home_path);
    defer _ = c.close(client);

    var buffer: [8192]u8 = undefined;
    const pane_id = try createDevicePane(&service, client, &buffer);

    {
        const request = try std.fmt.allocPrint(testing.allocator, "{{\"request_id\":2,\"method\":\"pane.read\",\"params\":{{\"pane_id\":\"{s}\",\"source\":\"bogus\"}}}}", .{pane_id});
        defer testing.allocator.free(request);
        const parsed = try callControl(&service, client, &buffer, request);
        defer parsed.deinit();
        try expectResultCode(parsed, "invalid_params");
    }
    {
        const request = try std.fmt.allocPrint(testing.allocator, "{{\"request_id\":3,\"method\":\"pane.send\",\"params\":{{\"pane_id\":\"{s}\",\"text\":\"x\",\"key\":{{\"action\":1,\"flags\":0,\"mods\":0,\"consumed_mods\":0,\"key\":13,\"unshifted\":0}}}}}}", .{pane_id});
        defer testing.allocator.free(request);
        const parsed = try callControl(&service, client, &buffer, request);
        defer parsed.deinit();
        try expectResultCode(parsed, "invalid_params");
    }
    {
        const request = try std.fmt.allocPrint(testing.allocator, "{{\"request_id\":4,\"method\":\"pane.wait\",\"params\":{{\"pane_id\":\"{s}\",\"kind\":\"text\",\"text\":\"\",\"timeout_ms\":0}}}}", .{pane_id});
        defer testing.allocator.free(request);
        const parsed = try callControl(&service, client, &buffer, request);
        defer parsed.deinit();
        try expectResultCode(parsed, "invalid_params");
    }
    {
        const request = try std.fmt.allocPrint(testing.allocator, "{{\"request_id\":5,\"method\":\"pane.read\",\"params\":{{\"pane_id\":\"11111111111111111111111111111111\",\"source\":\"screen\"}}}}", .{});
        defer testing.allocator.free(request);
        const parsed = try callControl(&service, client, &buffer, request);
        defer parsed.deinit();
        try expectResultCode(parsed, "not_found");
    }
}

test "pane.wait times out, matches text, prompt and exit status" {
    var home: [64:0]u8 = undefined;
    const template = "/private/tmp/davinci-wait.XXXXXX";
    @memcpy(home[0..template.len], template);
    home[template.len] = 0;
    const made = mkdtemp(&home) orelse return error.TempDirectory;
    const home_path = std.mem.span(made);
    defer std.Io.Dir.cwd().deleteTree(testing.io, home_path) catch {};

    const listener = try socket.Listener.open(home_path, 4);
    var spawner: DeviceSpawn = .{};
    var service = try Service.init(testing.allocator, listener, .{
        .daemon_id = @splat(5),
        .spawn = .{ .context = &spawner, .run = DeviceSpawn.run },
    });
    defer service.deinit();
    const client = try openTestClient(&service, home_path);
    defer _ = c.close(client);

    var buffer: [8192]u8 = undefined;
    const pane_id = try createDevicePane(&service, client, &buffer);
    const pane = service.findPaneById(try model.Id.parseHex(&pane_id)).?;
    try rawDescriptor(spawner.slave);

    {
        const request = try std.fmt.allocPrint(testing.allocator, "{{\"request_id\":2,\"method\":\"pane.wait\",\"params\":{{\"pane_id\":\"{s}\",\"kind\":\"text\",\"text\":\"never\",\"timeout_ms\":0}}}}", .{pane_id});
        defer testing.allocator.free(request);
        const parsed = try callControl(&service, client, &buffer, request);
        defer parsed.deinit();
        const result = parsed.value.object.get("result").?.object;
        try testing.expect(!result.get("matched").?.bool);
        try testing.expect(result.get("exit") == null);
    }

    try writeSlave(spawner.slave, "ready");
    try waitForScreen(&service, pane, "ready");
    {
        const request = try std.fmt.allocPrint(testing.allocator, "{{\"request_id\":3,\"method\":\"pane.wait\",\"params\":{{\"pane_id\":\"{s}\",\"kind\":\"text\",\"text\":\"ready\",\"timeout_ms\":0}}}}", .{pane_id});
        defer testing.allocator.free(request);
        const parsed = try callControl(&service, client, &buffer, request);
        defer parsed.deinit();
        const result = parsed.value.object.get("result").?.object;
        try testing.expect(result.get("matched").?.bool);
        try testing.expect(result.get("exit") == null);
    }

    {
        const request = try std.fmt.allocPrint(testing.allocator, "{{\"request_id\":4,\"method\":\"pane.wait\",\"params\":{{\"pane_id\":\"{s}\",\"kind\":\"prompt\",\"timeout_ms\":2000}}}}", .{pane_id});
        defer testing.allocator.free(request);
        try writeAll(client, try protocol.encode(&buffer, .{ .message_type = .request, .payload = request }));
        try service.step(&wait);
        try writeSlave(spawner.slave, "\x1b]133;A\x1b\\");
        var frames: std.ArrayList(protocol.Frame) = .empty;
        defer freeFrames(testing.allocator, &frames);
        try readFrames(&service, client, testing.allocator, &frames);
        var saw = false;
        for (frames.items) |frame| {
            if (frame.header.message_type != .response) continue;
            const parsed = try protocol.control.parseObject(testing.allocator, frame.payload);
            defer parsed.deinit();
            const result = parsed.value.object.get("result").?.object;
            try testing.expect(result.get("matched").?.bool);
            saw = true;
        }
        try testing.expect(saw);
    }

    pane.recordExit(.{ .exited = 7 });
    {
        const request = try std.fmt.allocPrint(testing.allocator, "{{\"request_id\":5,\"method\":\"pane.wait\",\"params\":{{\"pane_id\":\"{s}\",\"kind\":\"exit\",\"timeout_ms\":0}}}}", .{pane_id});
        defer testing.allocator.free(request);
        const parsed = try callControl(&service, client, &buffer, request);
        defer parsed.deinit();
        const result = parsed.value.object.get("result").?.object;
        try testing.expect(result.get("matched").?.bool);
        const exit = result.get("exit").?.object;
        try testing.expectEqualStrings("exit", exit.get("kind").?.string);
        try testing.expectEqual(@as(i32, 7), @as(i32, @intCast(jsonU32(exit, "code").?)));
    }
}

test "a pending wait is freed when its peer disconnects" {
    var home: [64:0]u8 = undefined;
    const template = "/private/tmp/davinci-wait-drop.XXXXXX";
    @memcpy(home[0..template.len], template);
    home[template.len] = 0;
    const made = mkdtemp(&home) orelse return error.TempDirectory;
    const home_path = std.mem.span(made);
    defer std.Io.Dir.cwd().deleteTree(testing.io, home_path) catch {};

    const listener = try socket.Listener.open(home_path, 4);
    var service = try testService(listener);
    defer service.deinit();
    const client = try openTestClient(&service, home_path);

    var buffer: [8192]u8 = undefined;
    const pane_id = try createDevicePane(&service, client, &buffer);
    {
        const request = try std.fmt.allocPrint(testing.allocator, "{{\"request_id\":2,\"method\":\"pane.wait\",\"params\":{{\"pane_id\":\"{s}\",\"kind\":\"text\",\"text\":\"never\",\"timeout_ms\":60000}}}}", .{pane_id});
        defer testing.allocator.free(request);
        try writeAll(client, try protocol.encode(&buffer, .{ .message_type = .request, .payload = request }));
        var frames: std.ArrayList(protocol.Frame) = .empty;
        defer freeFrames(testing.allocator, &frames);
        try service.step(&wait);
        readFrames(&service, client, testing.allocator, &frames) catch |err| switch (err) {
            error.Timeout => {},
            else => return err,
        };
        try testing.expectEqual(@as(usize, 0), frames.items.len);
    }

    var stored = false;
    for (service.peers) |slot| {
        const entry = slot orelse continue;
        for (entry.waits) |pending| {
            if (pending != null) stored = true;
        }
    }
    try testing.expect(stored);

    _ = c.close(client);
    const deadline = peer.monotonicMs() + 2_000;
    while (service.peerCount() != 0 and peer.monotonicMs() < deadline) try service.step(&wait);
    try testing.expectEqual(@as(usize, 0), service.peerCount());
}

test "theme.set reaches live panes, a later pane and the colour-scheme query" {
    var home: [64:0]u8 = undefined;
    const template = "/private/tmp/davinci-theme.XXXXXX";
    @memcpy(home[0..template.len], template);
    home[template.len] = 0;
    const made = mkdtemp(&home) orelse return error.TempDirectory;
    const home_path = std.mem.span(made);
    defer std.Io.Dir.cwd().deleteTree(testing.io, home_path) catch {};

    const listener = try socket.Listener.open(home_path, 4);
    var spawner: MultiDeviceSpawn = .{};
    defer spawner.deinit();
    var service = try Service.init(testing.allocator, listener, .{
        .daemon_id = @splat(5),
        .spawn = .{ .context = &spawner, .run = MultiDeviceSpawn.run },
    });
    defer service.deinit();
    const client = try openTestClient(&service, home_path);
    defer _ = c.close(client);

    var buffer: [8192]u8 = undefined;
    {
        const parsed = try callControl(&service, client, &buffer, "{\"request_id\":1,\"method\":\"window.create\",\"params\":{}}");
        defer parsed.deinit();
        try testing.expect(parsed.value.object.get("result") != null);
    }
    {
        const parsed = try callControl(&service, client, &buffer, "{\"request_id\":2,\"method\":\"window.create\",\"params\":{}}");
        defer parsed.deinit();
        try testing.expect(parsed.value.object.get("result") != null);
    }
    try testing.expectEqual(@as(usize, 2), spawner.count);
    try rawDescriptor(spawner.slaves[0]);
    try rawDescriptor(spawner.slaves[1]);

    const declared = try callControl(&service, client, &buffer, theme_request);
    defer declared.deinit();
    try testing.expect(declared.value.object.get("result") != null);

    try expectSlaveReply(&service, spawner.slaves[0], "\x1b]11;?\x1b\\", "\x1b]11;rgb:1c1c/1c1c/1c1c\x1b\\");
    try expectSlaveReply(&service, spawner.slaves[1], "\x1b]4;1;?\x1b\\", "\x1b]4;1;rgb:1111/1212/1313\x1b\\");
    try expectSlaveReply(&service, spawner.slaves[0], "\x1b[?996n", "\x1b[?997;1n");

    // A pane created after the declaration starts with the same theme.
    {
        const parsed = try callControl(&service, client, &buffer, "{\"request_id\":3,\"method\":\"window.create\",\"params\":{}}");
        defer parsed.deinit();
        try testing.expect(parsed.value.object.get("result") != null);
    }
    try testing.expectEqual(@as(usize, 3), spawner.count);
    try rawDescriptor(spawner.slaves[2]);
    try expectSlaveReply(&service, spawner.slaves[2], "\x1b]11;?\x1b\\", "\x1b]11;rgb:1c1c/1c1c/1c1c\x1b\\");
}

test "a persisted theme answers a pane created before any client connects" {
    var home: [64:0]u8 = undefined;
    const template = "/private/tmp/davinci-theme-restart.XXXXXX";
    @memcpy(home[0..template.len], template);
    home[template.len] = 0;
    const made = mkdtemp(&home) orelse return error.TempDirectory;
    const home_path = std.mem.span(made);
    defer std.Io.Dir.cwd().deleteTree(testing.io, home_path) catch {};

    {
        const listener = try socket.Listener.open(home_path, 4);
        const state_fd = try openStateDir(home_path);
        defer _ = c.close(state_fd);
        var spawner: MultiDeviceSpawn = .{};
        defer spawner.deinit();
        var service = try Service.init(testing.allocator, listener, .{
            .daemon_id = @splat(5),
            .spawn = .{ .context = &spawner, .run = MultiDeviceSpawn.run },
            .theme_store = persist.ThemeStore.init(state_fd),
        });
        defer service.deinit();
        const client = try openTestClient(&service, home_path);
        defer _ = c.close(client);

        var buffer: [8192]u8 = undefined;
        {
            const parsed = try callControl(&service, client, &buffer, "{\"request_id\":1,\"method\":\"window.create\",\"params\":{}}");
            defer parsed.deinit();
            try testing.expect(parsed.value.object.get("result") != null);
        }
        const declared = try callControl(&service, client, &buffer, theme_request);
        defer declared.deinit();
        try testing.expect(declared.value.object.get("result") != null);
    }

    // A fresh daemon reads the record at startup. No peer connects.
    const listener = try socket.Listener.open(home_path, 4);
    const state_fd = try openStateDir(home_path);
    defer _ = c.close(state_fd);
    var service = try Service.init(testing.allocator, listener, .{
        .daemon_id = @splat(6),
        .theme_store = persist.ThemeStore.init(state_fd),
    });
    defer service.deinit();
    try testing.expectEqual(ThemeLoad.loaded, service.themeLoad());

    const opened = try pty.Pty.openWithSlave(.{ .cols = 80, .rows = 24 }, null);
    defer _ = c.close(opened.slave);
    try rawDescriptor(opened.slave);
    _ = try service.adoptDevicePane(model.Id.fromInt(0x77), opened.pty);
    try expectSlaveReply(&service, opened.slave, "\x1b]11;?\x1b\\", "\x1b]11;rgb:1c1c/1c1c/1c1c\x1b\\");
}

fn buildThemeRequest(allocator: std.mem.Allocator, request_id: u64, count: usize) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var head_buf: [256]u8 = undefined;
    const head = try std.fmt.bufPrint(
        &head_buf,
        "{{\"request_id\":{d},\"method\":\"theme.set\",\"params\":{{\"foreground\":\"#e6e9ec\",\"background\":\"#1c1c1c\",\"cursor\":\"#7fd1c1\",\"palette\":[",
        .{request_id},
    );
    try out.appendSlice(allocator, head);
    for (0..count) |i| {
        if (i != 0) try out.append(allocator, ',');
        const color = switch (i) {
            16 => "\"#123456\"",
            232 => "\"#deadbe\"",
            255 => "\"#cafe42\"",
            else => "\"#010203\"",
        };
        try out.appendSlice(allocator, color);
    }
    try out.appendSlice(allocator, "],\"scheme\":\"dark\"}}");
    return out.toOwnedSlice(allocator);
}

test "theme.set accepts 256 palette entries, answers OSC 4 for 16-255, persists and rejects invalid counts" {
    var home: [64:0]u8 = undefined;
    const template = "/private/tmp/davinci-theme256.XXXXXX";
    @memcpy(home[0..template.len], template);
    home[template.len] = 0;
    const made = mkdtemp(&home) orelse return error.TempDirectory;
    const home_path = std.mem.span(made);
    defer std.Io.Dir.cwd().deleteTree(testing.io, home_path) catch {};

    {
        const listener = try socket.Listener.open(home_path, 4);
        const state_fd = try openStateDir(home_path);
        defer _ = c.close(state_fd);
        var spawner: MultiDeviceSpawn = .{};
        defer spawner.deinit();
        var service = try Service.init(testing.allocator, listener, .{
            .daemon_id = @splat(5),
            .spawn = .{ .context = &spawner, .run = MultiDeviceSpawn.run },
            .theme_store = persist.ThemeStore.init(state_fd),
        });
        defer service.deinit();
        const client = try openTestClient(&service, home_path);
        defer _ = c.close(client);

        var buffer: [8192]u8 = undefined;
        {
            const parsed = try callControl(&service, client, &buffer, "{\"request_id\":1,\"method\":\"window.create\",\"params\":{}}");
            defer parsed.deinit();
            try testing.expect(parsed.value.object.get("result") != null);
        }
        try rawDescriptor(spawner.slaves[0]);

        const req_256 = try buildThemeRequest(testing.allocator, 20, 256);
        defer testing.allocator.free(req_256);
        {
            const declared = try callControl(&service, client, &buffer, req_256);
            defer declared.deinit();
            try testing.expect(declared.value.object.get("result") != null);
        }

        try expectSlaveReply(&service, spawner.slaves[0], "\x1b]4;16;?\x1b\\", "\x1b]4;16;rgb:1212/3434/5656\x1b\\");
        try expectSlaveReply(&service, spawner.slaves[0], "\x1b]4;232;?\x1b\\", "\x1b]4;232;rgb:dede/adad/bebe\x1b\\");
        try expectSlaveReply(&service, spawner.slaves[0], "\x1b]4;255;?\x1b\\", "\x1b]4;255;rgb:caca/fefe/4242\x1b\\");

        // Invalid lengths (15 and 257) return invalid_params and leave the active 256-entry theme intact.
        for ([_]usize{ 15, 257 }, 0..) |bad_len, idx| {
            const bad_req = try buildThemeRequest(testing.allocator, 30 + idx, bad_len);
            defer testing.allocator.free(bad_req);
            const rejected = try callControl(&service, client, &buffer, bad_req);
            defer rejected.deinit();
            try expectResultCode(rejected, "invalid_params");
        }
        try expectSlaveReply(&service, spawner.slaves[0], "\x1b]4;232;?\x1b\\", "\x1b]4;232;rgb:dede/adad/bebe\x1b\\");
    }

    // Restarting the daemon restores all 256 palette entries before any client connects.
    const listener = try socket.Listener.open(home_path, 4);
    const state_fd = try openStateDir(home_path);
    defer _ = c.close(state_fd);
    var service = try Service.init(testing.allocator, listener, .{
        .daemon_id = @splat(6),
        .theme_store = persist.ThemeStore.init(state_fd),
    });
    defer service.deinit();
    try testing.expectEqual(ThemeLoad.loaded, service.themeLoad());

    const opened = try pty.Pty.openWithSlave(.{ .cols = 80, .rows = 24 }, null);
    defer _ = c.close(opened.slave);
    try rawDescriptor(opened.slave);
    _ = try service.adoptDevicePane(model.Id.fromInt(0x78), opened.pty);
    try expectSlaveReply(&service, opened.slave, "\x1b]4;232;?\x1b\\", "\x1b]4;232;rgb:dede/adad/bebe\x1b\\");
    try expectSlaveReply(&service, opened.slave, "\x1b]4;255;?\x1b\\", "\x1b]4;255;rgb:caca/fefe/4242\x1b\\");
}
