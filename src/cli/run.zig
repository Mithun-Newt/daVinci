//! Usage parsing, one control connection and exit-code mapping.

const std = @import("std");
const args = @import("args.zig");
const commands = @import("commands.zig");
const connection = @import("connection.zig");
const doctor = @import("doctor.zig");
const help = @import("help.zig");
const version = @import("version.zig");
const remote = @import("remote.zig");
const run_many = @import("run-many.zig");

pub const Options = struct {
    connector: connection.Connector,
    io: std.Io,
    timeout_ms: u64 = connection.default_timeout_ms,
    attach_runner: ?commands.AttachRunner = null,
    /// The pane this command runs inside, from the P1.5 `DAVINCI_PANE`
    /// environment. `open` places its browser pane beside it when set.
    open_pane: ?[]const u8 = null,
    /// `--on` runs the same command through this SSH client. Tests point it
    /// at a script.
    ssh_path: [:0]const u8 = "/usr/bin/ssh",
    remote_program: []const u8 = "davinci",
    /// Tests replace the per-target runner instead of starting SSH.
    host_runner: ?run_many.HostRunner = null,
};

pub fn run(
    allocator: std.mem.Allocator,
    argv: []const []const u8,
    options: Options,
    out: *std.Io.Writer,
    err: *std.Io.Writer,
) u8 {
    const parsed = args.parse(argv) catch |failure| {
        err.print("davinci: {s}\n", .{args.message(failure)}) catch {};
        err.print("Try 'davinci help'.\n", .{}) catch {};
        return commands.exit_usage;
    };

    if (std.meta.activeTag(parsed.command) == .help) {
        help.write(out) catch {};
        return commands.exit_ok;
    }

    if (std.meta.activeTag(parsed.command) == .help_agents) {
        help.writeAgents(out) catch {};
        return commands.exit_ok;
    }

    if (std.meta.activeTag(parsed.command) == .version) {
        version.write(out, parsed.json) catch {
            err.print("davinci: out of memory\n", .{}) catch {};
            return commands.exit_error;
        };
        return commands.exit_ok;
    }

    // `run` owns its own targets. It either runs here through the daemon or
    // starts one SSH process per named machine; a leading `--on` was already
    // folded into the parsed command by `args`.
    if (std.meta.activeTag(parsed.command) == .run) {
        const value = parsed.command.run;
        if (!value.here) {
            const hosts = value.hosts orelse {
                err.print("davinci: run needs --on <hosts>\n", .{}) catch {};
                return commands.exit_usage;
            };
            return run_many.run(allocator, .{
                .ssh_path = options.ssh_path,
                .remote_program = options.remote_program,
                .jobs = value.jobs,
                .timeout_ms = value.timeout_ms,
                .json = parsed.json,
                .runner = options.host_runner,
            }, hosts, value.command, out, err);
        }
    }

    // `--on` forwards the whole command to the remote CLI over SSH. Every
    // command, including doctor, works the same way there.
    if (parsed.on) |host| {
        return remote.run(allocator, argv, host, .{
            .ssh_path = options.ssh_path,
            .remote_program = options.remote_program,
        }, err);
    }

    // Doctor inspects the installed bundle and never starts or connects to the
    // daemon, so it also works before the first session exists.
    if (std.meta.activeTag(parsed.command) == .doctor) {
        return doctor.run(allocator, options.io, .{
            .app = parsed.command.doctor.app,
            .diagnostic_bundle = parsed.command.doctor.diagnostic_bundle,
            .bundle_path = parsed.command.doctor.bundle_path,
            .json = parsed.json,
        }, out, err);
    }

    // The agent-facing commands reach the app endpoint or the daemon through
    // their own clients, so a stub returns before this daemon connection.
    switch (parsed.command) {
        .state, .actions, .action, .config, .mcp, .agent, .worktree, .setup, .machine => return commands.runStub(allocator, parsed.command, out, err, options.io),
        else => {},
    }

    // A wait request keeps the connection open until its own deadline, so the
    // client read timeout must outlive the requested wait plus network slack.
    const timeout_ms = switch (parsed.command) {
        .wait => |value| @max(options.timeout_ms, @as(u64, value.timeout_ms) + 5 * std.time.ms_per_s),
        else => options.timeout_ms,
    };

    const stream = options.connector.connect(allocator, timeout_ms) catch |failure| {
        err.print("davinci: {s}\n", .{commands.transportMessage(failure)}) catch {};
        return commands.transportExit(failure);
    };

    var control = connection.Client.init(allocator, stream, timeout_ms);
    defer control.deinit();
    control.handshake() catch |failure| {
        err.print("davinci: {s}\n", .{commands.transportMessage(failure)}) catch {};
        return commands.transportExit(failure);
    };

    var runner: commands.Runner = .{
        .allocator = allocator,
        .client = &control,
        .out = out,
        .err = err,
        .json = parsed.json,
        .attach_runner = options.attach_runner,
        .open_pane = options.open_pane,
    };
    return runner.execute(parsed.command);
}
