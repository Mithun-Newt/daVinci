//! The davinci command: usage parsing, one control connection, exit codes.

const std = @import("std");

pub const protocol = @import("protocol");
pub const client = @import("client");
pub const args = @import("args.zig");
pub const commands = @import("commands.zig");
pub const connection = @import("connection.zig");
pub const doctor = @import("doctor.zig");
pub const diagnostics = @import("diagnostics.zig");
pub const help = @import("help.zig");
pub const version = @import("version.zig");
pub const attach = @import("attach.zig");
pub const key = @import("key.zig");
pub const scripting = @import("scripting.zig");
pub const unix = @import("unix.zig");
pub const remote = @import("remote.zig");
pub const shell = @import("shell.zig");
pub const run_many = @import("run-many.zig");
pub const run_local = @import("run-local.zig");
pub const app_endpoint = @import("app-endpoint.zig");
pub const agent_commands = @import("agent-commands.zig");
pub const mcp = @import("mcp.zig");
pub const mcp_tools = @import("mcp-tools.zig");
pub const agents = @import("agents.zig");
pub const worktree = @import("worktree.zig");
pub const setup = @import("setup.zig");

pub const run = @import("run.zig").run;
pub const Options = @import("run.zig").Options;

test "cli sees protocol and client" {
    try std.testing.expectEqualStrings("protocol", protocol.module_name);
    try std.testing.expectEqualStrings(version.version, client.version);
}

test {
    _ = key;
    _ = scripting;
    _ = doctor;
    _ = diagnostics;
    _ = version;
    _ = remote;
    _ = shell;
    _ = run_many;
    _ = run_local;
    _ = @import("test-server.zig");
    _ = @import("run-test.zig");
    _ = @import("screen.zig");
    _ = @import("term.zig");
    _ = @import("chord.zig");
    _ = @import("app-endpoint.zig");
    _ = @import("agent-commands.zig");
    _ = @import("mcp.zig");
    _ = @import("mcp-tools.zig");
    _ = @import("agents.zig");
    _ = @import("worktree.zig");
    _ = @import("setup.zig");
}
