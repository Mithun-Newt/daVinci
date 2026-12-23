const std = @import("std");
const c = std.c;
const daemon = @import("daemon");
const lifecycle = daemon.lifecycle;
const log = daemon.log;

pub fn main(init: std.process.Init.Minimal) u8 {
    const args = init.args.vector;
    if (args.len > 1 and std.mem.eql(u8, std.mem.span(args[1]), "bridge"))
        return daemon.bridge.run(init);
    if (args.len > 1 and std.mem.eql(u8, std.mem.span(args[1]), daemon.pty.launcher_argument))
        daemon.pty.runLauncher(args);

    _ = daemon.pty.raiseFdLimit() catch {
        std.debug.print("davincid: could not raise the descriptor limit\n", .{});
        return 1;
    };
    daemon.socket.ignoreSigpipe() catch {
        std.debug.print("davincid: could not ignore SIGPIPE\n", .{});
        return 1;
    };

    const custom_socket = std.c.getenv("DAVINCI_SOCKET");
    var listener = if (custom_socket) |value|
        daemon.socket.Listener.openPath(std.mem.span(value), 128) catch |err| {
            std.debug.print("davincid: could not open {s} ({s})\n", .{ std.mem.span(value), @errorName(err) });
            return 1;
        }
    else
        daemon.socket.Listener.openAccount(128) catch |err| {
            std.debug.print("davincid: could not open the local socket ({s})\n", .{@errorName(err)});
            return 1;
        };
    var listener_owned = true;
    defer if (listener_owned) listener.close();
    var logger = log.Logger.init(listener.runtime_fd, .{}) catch |err| blk: {
        std.debug.print("davincid: logging unavailable ({s})\n", .{@errorName(err)});
        break :blk log.Logger.disabled();
    };
    defer logger.deinit();

    var marker = lifecycle.CrashMarker.begin(listener.runtime_fd);
    defer marker.clean();

    // The theme record lives beside the runtime directory, so a custom
    // profile keeps its own theme instead of touching the account state.
    const state_fd = std.posix.openat(listener.runtime_fd, "..", .{
        .DIRECTORY = true,
        .NOFOLLOW = true,
        .CLOEXEC = true,
    }, 0) catch -1;
    defer if (state_fd >= 0) {
        _ = c.close(state_fd);
    };

    var home_buffer: [c.PATH_MAX]u8 = undefined;
    var socket_path_buffer: [c.PATH_MAX]u8 = undefined;
    const home = daemon.socket.accountHome(&home_buffer) catch "";
    const socket_path: []const u8 = if (custom_socket) |value|
        std.mem.span(value)
    else if (home.len != 0)
        daemon.socket.pathForHome(home, &socket_path_buffer) catch ""
    else
        "";

    var service = daemon.service.Service.init(std.heap.c_allocator, listener, .{
        .inherited_env = init.environ.block.view().slice,
        .socket_path = socket_path,
        .theme_store = if (state_fd >= 0) daemon.persist.ThemeStore.init(state_fd) else null,
    }) catch |err| {
        std.debug.print("davincid: could not start the peer service ({s})\n", .{@errorName(err)});
        return 1;
    };
    listener_owned = false;
    defer service.deinit();

    var status: lifecycle.Status = .{
        .daemon_id = service.daemon_id,
        .pid = c.getpid(),
        .started_wall_ms = lifecycle.wallMs(),
        .started_mono_ms = lifecycle.monotonicMs(),
        .crash_recovered = marker.previous_crash,
    };
    status.write(service.listener.runtime_fd);
    logger.event(.info, if (marker.previous_crash) "daemon.recovered" else "daemon.start", &.{
        .{ .name = "pid", .value = .{ .number = c.getpid() } },
    });
    if (service.themeLoad() == .corrupt) logger.event(.warn, "theme.unreadable", &.{});

    var relay = daemon.signals.Relay.install(&daemon.signals.termination) catch {
        logger.event(.err, "daemon.signal_install_failed", &.{});
        std.debug.print("davincid: could not install termination handlers\n", .{});
        return 1;
    };
    defer relay.deinit();
    service.watchWake(&relay) catch {
        logger.event(.err, "daemon.signal_watch_failed", &.{});
        return 1;
    };

    const run_result = service.run();
    if (service.stopReason()) |reason| {
        switch (reason) {
            .signal => |number| logger.event(.info, "daemon.stop_requested", &.{
                .{ .name = "signal", .value = .{ .number = number } },
            }),
            .request => logger.event(.info, "daemon.stop_requested", &.{
                .{ .name = "request", .value = .{ .boolean = true } },
            }),
            .executable_missing => logger.event(.warn, "daemon.executable_missing", &.{}),
        }
    }

    var runtime = Runtime{
        .service = &service,
        .logger = &logger,
        .status = &status,
        .dir = service.listener.runtime_fd,
    };
    const outcome = lifecycle.run(.{}, lifecycle.RealClock{}, .{
        .context = &runtime,
        .save_layout = Runtime.saveLayout,
        .save_history = Runtime.saveHistory,
        .terminate = Runtime.terminate,
        .flush = Runtime.flush,
    });

    status.phase = .done;
    status.clients = @intCast(service.peerCount());
    status.panes = 0;
    status.log_failures = logger.dropped;
    status.write(service.listener.runtime_fd);
    logger.event(.info, "daemon.stop", &.{
        .{ .name = "elapsed_ms", .value = .{ .count = outcome.elapsed_ms } },
        .{ .name = "within_budget", .value = .{ .boolean = outcome.within_budget } },
        .{ .name = "panes", .value = .{ .count = outcome.termination.panes } },
        .{ .name = "undo_records", .value = .{ .count = outcome.termination.undo_records } },
        .{ .name = "faults", .value = .{ .count = outcome.fault_count } },
        .{ .name = "dropped_logs", .value = .{ .count = logger.dropped } },
    });
    if (!outcome.within_budget) logger.event(.warn, "daemon.stop_over_budget", &.{});
    marker.clean();
    logger.flush();

    if (run_result) |_| {} else |err| {
        std.debug.print("davincid: service stopped ({s})\n", .{@errorName(err)});
        return 1;
    }
    return 0;
}

const Runtime = struct {
    service: *daemon.service.Service,
    logger: *log.Logger,
    status: *lifecycle.Status,
    dir: c.fd_t,

    fn saveLayout(context: *anyopaque, deadline_ms: u64) anyerror!void {
        const self: *Runtime = @ptrCast(@alignCast(context));
        self.status.phase = .saving_layout;
        self.status.write(self.dir);
        // The model owner supplies the snapshot when P4.4's daemon integration
        // lands; the lifecycle still enforces the phase order and deadline.
        _ = deadline_ms;
        self.logger.event(.info, "shutdown.layout_phase", &.{});
    }

    fn saveHistory(context: *anyopaque, deadline_ms: u64) anyerror!void {
        const self: *Runtime = @ptrCast(@alignCast(context));
        self.status.phase = .saving_history;
        self.status.write(self.dir);
        // P4.5 supplies styled history. Private panes must never reach here.
        _ = deadline_ms;
        self.logger.event(.info, "shutdown.history_phase", &.{});
    }

    fn terminate(context: *anyopaque, grace_ms: u64, deadline_ms: u64) anyerror!lifecycle.Termination {
        const self: *Runtime = @ptrCast(@alignCast(context));
        self.status.phase = .terminating;
        self.status.write(self.dir);
        _ = self.service.disconnectAll();
        _ = grace_ms;
        _ = deadline_ms;
        return .{};
    }

    fn flush(context: *anyopaque) void {
        const self: *Runtime = @ptrCast(@alignCast(context));
        self.status.phase = .flushing;
        self.status.write(self.dir);
        self.logger.flush();
    }
};

test {
    _ = daemon;
}
