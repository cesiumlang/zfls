//! zfls.dSYM beside a macOS build. Mach-O leaves the debug info in the
//! build's object files; a crash trace reads it from `<exe>.dSYM` beside
//! the binary (std.debug), so packages ship the bundle.

const std = @import("std");

const Build = std.Build;

/// The step installing `bin/<exe>.dSYM`, made by the `-Ddsymutil` program;
/// null without that option, for other targets and for stripped builds.
pub fn add(b: *Build, exe: *Build.Step.Compile) ?*Build.Step {
    const dsymutil = b.option([]const u8, "dsymutil", "On a macOS target, make zfls.dSYM (debug info for crash traces) with this dsymutil") orelse return null;
    if (exe.rootModuleTarget().os.tag != .macos or exe.root_module.strip == true) return null;
    const run = b.addSystemCommand(&.{dsymutil});
    run.addArtifactArg2(exe, .{});
    run.addArg("-o");
    const name = b.fmt("{s}.dSYM", .{exe.name});
    const bundle = run.addOutputDirectoryArg2(name, .{});
    return &b.addInstallDirectory(.{ .source_dir = bundle, .install_dir = .bin, .install_subdir = name }).step;
}
