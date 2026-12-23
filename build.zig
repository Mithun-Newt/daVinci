const std = @import("std");
const builtin = @import("builtin");

// Every contributor and CI run must use the same compiler; std.Build changes
// between minor releases. The exact pin lives in .zig-version.
comptime {
    const pinned: std.SemanticVersion = .{ .major = 0, .minor = 17, .patch = 1 };
    if (builtin.zig_version.order(pinned) != .eq) {
        @compileError("daVinci requires Zig 0.17.1; see .zig-version");
    }
}

const min_macos: std.SemanticVersion = .{ .major = 14, .minor = 0, .patch = 0 };

const Version = struct {
    version: []const u8,
    build: []const u8,
};

pub fn build(b: *std.Build) void {
    const target = resolveTarget(b);
    const optimize = b.standardOptimizeOption(.{});

    // VERSION is the one source of truth for the release version and build
    // number. scripts/bundle and scripts/package read the same file, so the
    // app bundle and `davinci version` cannot disagree.
    const version = readVersion(b);
    const version_options = b.addOptions();
    version_options.addOption([:0]const u8, "version", b.graph.arena.dupeSentinel(u8, version.version, 0) catch @panic("out of memory"));
    version_options.addOption([:0]const u8, "build", b.graph.arena.dupeSentinel(u8, version.build, 0) catch @panic("out of memory"));
    const version_module = version_options.createModule();

    // Module graph (docs/architecture.md, "Planned source tree").
    //
    // Layering is enforced by construction: a module can only @import the
    // modules listed in its `.imports`, so a forbidden import fails to build
    // with "no module named ...". Do not add an import here without changing
    // the architecture doc first.
    //
    // Leaves: pty, model, terminal, protocol. These must never import one
    // another. Persistence uses the model to copy and restore the tree.
    //
    // link_libc: pty, persist, terminal, daemon, client and cli call libc
    // directly (PTYs, kqueue, posix_spawn, fsync, the engine's C ABI). model
    // and protocol are pure Zig and stay that way.
    const pty = addLeaf(b, "pty", target, optimize, true);
    const model = addLeaf(b, "model", target, optimize, false);
    const persist = addLeaf(b, "persist", target, optimize, true);
    persist.addImport("model", model);
    const terminal = addLeaf(b, "terminal", target, optimize, true);
    const protocol = addLeaf(b, "protocol", target, optimize, false);

    // The engine's C API is private to `terminal`.
    const engine = b.dependency("ghostty_vt", .{});
    const macos_slice = "macos-arm64_x86_64";
    const engine_archive = engine.path(macos_slice ++ "/libghostty-vt.a");
    const engine_c = b.addTranslateC(.{
        .root_source_file = b.path("src/terminal/engine.h"),
        .target = target,
        .optimize = optimize,
    });
    engine_c.addIncludePath(engine.path(macos_slice ++ "/Headers"));
    terminal.addImport("engine_c", engine_c.createModule());
    terminal.addObjectFile(engine_archive);

    const daemon = b.addModule("daemon", .{
        .root_source_file = b.path("src/daemon/root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "pty", .module = pty },
            .{ .name = "model", .module = model },
            .{ .name = "persist", .module = persist },
            .{ .name = "terminal", .module = terminal },
            .{ .name = "protocol", .module = protocol },
        },
    });

    daemon.addImport("version_options", version_module);
    const client = b.addModule("client", .{
        .root_source_file = b.path("src/client/root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "terminal", .module = terminal },
            .{ .name = "protocol", .module = protocol },
            .{ .name = "version_options", .module = version_module },
        },
    });
    // The C ABI header is the contract the Swift app includes.
    client.addIncludePath(b.path("include"));

    // The architecture lists cli → protocol. cli also gets client because
    // `davinci attach` (P6.4) renders through the client's mirror terminal
    // rather than duplicating it.
    const cli = b.addModule("cli", .{
        .root_source_file = b.path("src/cli/root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "protocol", .module = protocol },
            .{ .name = "client", .module = client },
            .{ .name = "terminal", .module = terminal },
            .{ .name = "version_options", .module = version_module },
        },
    });

    // Entry points import only their own module.
    const davincid_main = b.createModule(.{
        .root_source_file = b.path("src/daemon/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{.{ .name = "daemon", .module = daemon }},
    });
    const davinci_main = b.createModule(.{
        .root_source_file = b.path("src/cli/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{.{ .name = "cli", .module = cli }},
    });

    const davincid = b.addExecutable(.{ .name = "davincid", .root_module = davincid_main });
    const davinci = b.addExecutable(.{ .name = "davinci", .root_module = davinci_main });
    // libdavinci_client.a, linked by the app through a C target (P0.3).
    const client_lib = b.addLibrary(.{
        .name = "davinci_client",
        .linkage = .static,
        .root_module = client,
    });
    b.installArtifact(davincid);
    b.installArtifact(davinci);
    // Zig leaves dependent archives out of static libraries. Flatten the
    // selected engine slice into the installed C client archive for AppKit.
    const client_archive = b.addSystemCommand(&.{
        "xcrun",                                                                               "libtool", "-static", "-arch_only",
        if (target.result.cpu.arch == .aarch64) "arm64" else @tagName(target.result.cpu.arch), "-o",
    });
    const bundled_client = client_archive.addOutputFileArg("libdavinci_client.a");
    client_archive.addFileArg(client_lib.getEmittedBin());
    client_archive.addFileArg(engine_archive);
    b.getInstallStep().dependOn(&b.addInstallLibFile(bundled_client, "libdavinci_client.a").step);

    // PTY tests exercise the real launcher entry point. Keep its build
    // output path on the test module to avoid a dependency cycle.
    const pty_test = b.createModule(.{
        .root_source_file = b.path("src/pty/root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    const pty_test_options = b.addOptions();
    pty_test_options.addOptionPath("launcher_path", davincid.getEmittedBin());
    pty_test.addOptions("pty_test_options", pty_test_options);

    const test_step = b.step("test", "Run unit tests for every module");
    const tested = [_]struct { []const u8, *std.Build.Module }{
        .{ "pty", pty_test },
        .{ "model", model },
        .{ "persist", persist },
        .{ "terminal", terminal },
        .{ "protocol", protocol },
        .{ "daemon", daemon },
        .{ "client", client },
        .{ "cli", cli },
        .{ "davincid-main", davincid_main },
        .{ "davinci-main", davinci_main },
    };
    for (tested) |entry| {
        const name, const module = entry;
        const unit = b.addTest(.{ .name = name, .root_module = module });
        test_step.dependOn(&b.addRunArtifact(unit).step);
    }

    const protocol_golden = b.createModule(.{
        .root_source_file = b.path("tests/vectors/protocol/golden.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "protocol", .module = protocol }},
    });
    const protocol_golden_test = b.addTest(.{ .name = "protocol-golden", .root_module = protocol_golden });
    test_step.dependOn(&b.addRunArtifact(protocol_golden_test).step);

    const fuzz_options = b.addOptions();
    fuzz_options.addOption(u32, "seconds", b.option(u32, "fuzz-protocol-seconds", "Seconds to fuzz the frame codec") orelse 3600);
    const protocol_fuzz = b.createModule(.{
        .root_source_file = b.path("tests/fuzz/protocol.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "protocol", .module = protocol },
            .{ .name = "fuzz_options", .module = fuzz_options.createModule() },
        },
    });
    const protocol_fuzz_test = b.addTest(.{ .name = "protocol-fuzz-test", .root_module = protocol_fuzz });
    test_step.dependOn(&b.addRunArtifact(protocol_fuzz_test).step);
    const protocol_fuzz_runner = b.addExecutable(.{ .name = "protocol-fuzz", .root_module = protocol_fuzz });
    const protocol_fuzz_run = b.addRunArtifact(protocol_fuzz_runner);
    protocol_fuzz_run.has_side_effects = true;
    b.step("fuzz-protocol", "Run the timed seeded protocol fuzz harness").dependOn(&protocol_fuzz_run.step);

    // Prove the C header layout from C, independently of the Zig mirror.
    const c_abi_module = b.createModule(.{
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    c_abi_module.addCSourceFile(.{
        .file = b.path("tests/abi/c-layout.c"),
        .flags = &.{ "-std=c11", "-Wall", "-Wextra", "-Werror" },
    });
    c_abi_module.addIncludePath(b.path("include"));
    const c_abi = b.addExecutable(.{ .name = "c-abi-layout", .root_module = c_abi_module });
    const c_abi_run = b.addRunArtifact(c_abi);
    test_step.dependOn(&c_abi_run.step);

    const mirror_options = b.addOptions();
    mirror_options.addOption(u64, "cases", b.option(u64, "mirror-cases", "Seeded mirror differential cases (100000 for the acceptance run)") orelse 10_000);
    mirror_options.addOptionPath("regressions_path", b.path("tests/fuzz/mirror/regressions.txt"));
    const mirror_fuzz = b.createModule(.{
        .root_source_file = b.path("tests/fuzz/mirror/mirror.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "terminal", .module = terminal },
            .{ .name = "mirror_options", .module = mirror_options.createModule() },
        },
    });
    const mirror_fuzz_test = b.addTest(.{ .name = "mirror-fuzz-test", .root_module = mirror_fuzz });
    test_step.dependOn(&b.addRunArtifact(mirror_fuzz_test).step);

    const fmt_check = b.addFmt(.{
        .paths = &.{ b.path("src"), b.path("tests"), b.path("build.zig"), b.path("build.zig.zon") },
        .check = true,
    });
    b.step("fmt-check", "Check formatting of Zig sources and build files").dependOn(&fmt_check.step);
}

fn readVersion(b: *std.Build) Version {
    const text = std.Io.Dir.cwd().readFileAlloc(
        b.graph.io,
        "VERSION",
        b.graph.arena,
        .limited(4096),
    ) catch @panic("VERSION is missing or unreadable; see docs/release.md");

    var version_value: ?[]const u8 = null;
    var build_value: ?[]const u8 = null;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        const equals = std.mem.indexOfScalar(u8, line, '=') orelse
            @panic("VERSION lines must be key=value");
        const key = std.mem.trim(u8, line[0..equals], " \t");
        const value = std.mem.trim(u8, line[equals + 1 ..], " \t");
        if (value.len == 0) @panic("VERSION has an empty value");
        if (std.mem.eql(u8, key, "version")) {
            version_value = value;
        } else if (std.mem.eql(u8, key, "build")) {
            build_value = value;
        } else {
            @panic("VERSION has an unknown key");
        }
    }
    return .{
        .version = version_value orelse @panic("VERSION is missing version="),
        .build = build_value orelse @panic("VERSION is missing build="),
    };
}

fn addLeaf(
    b: *std.Build,
    comptime name: []const u8,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    link_libc: bool,
) *std.Build.Module {
    return b.addModule(name, .{
        .root_source_file = b.path("src/" ++ name ++ "/root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = link_libc,
    });
}

/// macOS only, never older than 14. A target given without a version
/// (`-Dtarget=x86_64-macos`) gets 14.0 rather than Zig's older default.
fn resolveTarget(b: *std.Build) std.Build.ResolvedTarget {
    var query = b.standardTargetOptionsQueryOnly(.{
        .default_target = .{ .os_tag = .macos },
    });
    const os_tag = query.os_tag orelse builtin.os.tag;
    if (os_tag != .macos) {
        std.debug.print("error: daVinci only targets macOS; got -Dtarget os {t}\n", .{os_tag});
        std.process.exit(1);
    }
    if (query.os_version_min) |requested| switch (requested) {
        .semver => |v| if (v.order(min_macos) == .lt) {
            std.debug.print("error: minimum macOS is 14.0\n", .{});
            std.process.exit(1);
        },
        else => {},
    } else {
        query.os_version_min = .{ .semver = min_macos };
    }
    return b.resolveTargetQuery(query);
}
