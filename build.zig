const std = @import("std");

pub fn build(b: *std.Build) void {
    // The msvc ABI yields a noticeably smaller binary than Zig's default gnu
    // ABI for Windows (~60 KiB less); -Dtarget can still override it.
    const target = b.standardTargetOptions(.{
        .default_target = .{
            .cpu_arch = .x86_64,
            .os_tag = .windows,
            .abi = .msvc,
        },
    });
    const optimize = b.standardOptimizeOption(.{});

    const exe = b.addExecutable(.{
        .name = "http_box",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });

    // GUI application: no console window attached.
    //exe.subsystem = .windows;

    // POSIX interface enumeration uses getifaddrs from libc.
    if (target.result.os.tag != .windows) exe.root_module.link_libc = true;

    //    const mod = exe.root_module;
    //    mod.linkSystemLibrary("user32", .{});
    //    mod.linkSystemLibrary("gdi32", .{});
    //    mod.linkSystemLibrary("comdlg32", .{});
    //    mod.linkSystemLibrary("shcore", .{});

    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.addPassthruArgs();
    run_cmd.step.dependOn(b.getInstallStep());
    //if (b.args) |args| run_cmd.addArgs(args);

    const run_step = b.step("run", "Run the app");
    run_step.dependOn(&run_cmd.step);
}
