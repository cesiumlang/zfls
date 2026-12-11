//! The parts of the tests of `zfls dap` (tests/dap_gdb.zig with gdb,
//! tests/dap_lldb.zig with lldb-dap) that are LFortran's, as far as its
//! debug information goes (DWARF of language C): building as `zfls
//! build-command` answers, through LFortran's IR (#992), a session on
//! tests/dap/grid.f90 (line breakpoints, one on a PRINT, the stack, a
//! step, its integer variables without the compiler's temporaries, no
//! module variables scope, the runtime error of a bound exceeded), and the
//! stop at ERROR STOP, not at STOP, which both tests run for every
//! compiler.

const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Value = std.json.Value;

const dap = @import("dap_client.zig");
const Client = dap.Client;
const get = dap.get;
const str = dap.str;
const int = dap.int;
const items = dap.items;
const contains = dap.contains;
const check = dap.check;

/// The environment of `lfortran -g`, which runs `llvm-dwarfdump`: this
/// one's with LFortran's own directory first on the PATH (conda-forge's
/// environment has it there, beside `lfortran`, which CI links to from
/// another directory)
pub fn buildEnv(io: Io, a: Allocator, environ: *const std.process.Environ.Map, fc: []const u8) !*const std.process.Environ.Map {
    const exe = try onPath(io, a, environ, fc);
    const real = Io.Dir.cwd().realPathFileAlloc(io, exe, a) catch exe;
    const env = try a.create(std.process.Environ.Map);
    env.* = try environ.clone(a);
    const dir = std.Io.Dir.path.dirname(real) orelse return env;
    const path = environ.get("PATH") orelse "";
    try env.put("PATH", try a.print("{s}{c}{s}", .{ dir, std.Io.Dir.path.delimiter, path }));
    return env;
}

/// `name`, or where the PATH has it when it names no directory
fn onPath(io: Io, a: Allocator, environ: *const std.process.Environ.Map, name: []const u8) ![]const u8 {
    if (std.mem.findAny(u8, name, "/\\") != null) return name;
    var it = std.mem.tokenizeScalar(u8, environ.get("PATH") orelse "", std.Io.Dir.path.delimiter);
    while (it.next()) |dir| {
        const p = try std.Io.Dir.path.join(a, &.{ dir, name });
        Io.Dir.cwd().access(io, p, .{}) catch continue;
        return p;
    }
    return name;
}

/// Builds `src` into `out` as `zfls build-command` answers: through
/// LFortran's IR (`zfls lfortran-ir`, #992), in `dir`, with LFortran's
/// checks of bounds (on by default). Fails when zfls answers another build
/// (no clang or llc next to LFortran or on the PATH).
pub fn build(io: Io, a: Allocator, zfls: []const u8, fc: []const u8, env: *const std.process.Environ.Map, dir: []const u8, src: []const u8, out: []const u8) !void {
    const asked = try std.process.run(a, io, .{ .argv = &.{ zfls, "build-command", src, "--compiler", fc, "--output-dir", dir }, .environ_map = env });
    const answer = std.json.parseFromSliceLeaky(Value, a, asked.stdout, .{}) catch {
        std.debug.print("FAIL: zfls build-command: {s}{s}\n", .{ asked.stdout, asked.stderr });
        return error.BuildFailed;
    };
    const args = items(answer, "args");
    if (args.len == 0 or !eql(args[0].string, "lfortran-ir")) {
        std.debug.print("FAIL: zfls build-command answers no build through LFortran's IR ({s})\n", .{str(answer, "note") orelse "no note"});
        return error.BuildFailed;
    }
    if (!std.mem.endsWith(u8, str(answer, "program") orelse "", std.Io.Dir.path.basename(out))) {
        std.debug.print("FAIL: zfls build-command builds {s}, not {s}\n", .{ str(answer, "program") orelse "?", out });
        return error.BuildFailed;
    }
    var argv: std.ArrayList([]const u8) = .empty;
    try argv.append(a, str(answer, "compiler").?);
    for (args) |x| try argv.append(a, x.string);
    var build_env = try env.clone(a);
    if (get(answer, "env")) |e| {
        var it = e.object.iterator();
        while (it.next()) |kv| try build_env.put(kv.key_ptr.*, kv.value_ptr.string);
    }
    const built = try std.process.run(a, io, .{ .argv = argv.items, .cwd = .{ .path = str(answer, "cwd") orelse dir }, .environ_map = &build_env });
    if (!built.term.success()) {
        std.debug.print("{s} failed:\n{s}{s}\n", .{ argv.items[0], built.stdout, built.stderr });
        return error.BuildFailed;
    }
}

/// The places of a session on tests/dap/grid.f90
pub const Session = struct {
    /// The adapter's command line
    argv: []const []const u8,
    program: []const u8,
    src: []const u8,
    dir: []const u8,
    /// The line of a PRINT in `work`, which LFortran gives no line of its
    /// own (zfls's build does, #992)
    work_line: i64,
    /// The call of `work` in the main program
    call_line: i64,
    main_line: i64,
};

fn eql(x: ?[]const u8, y: []const u8) bool {
    return std.mem.eql(u8, x orelse return false, y);
}

fn inSource(frame: Value, file: []const u8) bool {
    return contains(str(get(frame, "source") orelse Value.null, "path"), file);
}

fn isTemporary(name: []const u8) bool {
    return std.mem.startsWith(u8, name, "__libasr") or std.mem.startsWith(u8, name, "__1_") or std.mem.startsWith(u8, name, "lfortran_implied_do_");
}

/// The variables of a frame's scope named `name` (none without it)
fn scopeVariables(c: *Client, frame: i64, name: []const u8) ![]Value {
    const scopes = items(try c.request("scopes", .{ .frameId = frame }), "scopes");
    for (scopes) |sc| if (eql(str(sc, "name"), name))
        return items(try c.request("variables", .{ .variablesReference = int(sc, "variablesReference") orelse 0 }), "variables");
    return &.{};
}

fn show(what: []const u8, vars: []Value) void {
    std.debug.print("   {s}: {d} variables", .{ what, vars.len });
    for (vars) |x| std.debug.print(" {s}={s} ({s})", .{ str(x, "name") orelse "?", str(x, "value") orelse "?", str(x, "type") orelse "-" });
    std.debug.print("\n", .{});
}

/// A session on tests/dap/grid.f90 built by LFortran: line breakpoints,
/// the stack, the main program's variables (integers, without LFortran's
/// temporaries), a step, no module variables scope, and the bound exceeded
/// as a Fortran runtime error
pub fn walkThrough(io: Io, gpa: Allocator, s: Session) !void {
    const c = try Client.start(io, gpa, s.argv);
    defer c.deinit();
    defer c.end(true);

    const caps = try c.request("initialize", .{ .adapterID = "fortran", .clientID = "test", .linesStartAt1 = true, .columnsStartAt1 = true, .pathFormat = "path", .supportsVariableType = true });
    const filters = items(caps, "exceptionBreakpointFilters");
    try check(filters.len > 0 and eql(str(filters[0], "filter"), "fortranRuntimeErrors"), "the filter of Fortran runtime errors first", .{});
    const launched = try c.send("launch", .{ .program = s.program, .args = [_][]const u8{}, .cwd = s.dir, .sourceRoot = s.dir });
    _ = try c.event("initialized");
    const bps = items(try c.request("setBreakpoints", .{ .source = .{ .path = s.src }, .breakpoints = .{ .{ .line = s.work_line }, .{ .line = s.main_line } } }), "breakpoints");
    try check(bps.len == 2, "two breakpoints", .{});
    for (bps) |b| std.debug.print("   breakpoint: line {?d}, verified {any}\n", .{ int(b, "line"), get(b, "verified") });
    _ = try c.request("setExceptionBreakpoints", .{ .filters = .{"fortranRuntimeErrors"} });
    _ = try c.request("configurationDone", .{});
    _ = try Client.bodyOf(try c.response(launched, "launch"), "launch");

    // in work, called from the main program
    var stopped = get(try c.event("stopped"), "body").?;
    const thread = int(stopped, "threadId").?;
    var stack = items(try c.request("stackTrace", .{ .threadId = thread }), "stackFrames");
    try check(stack.len >= 2 and inSource(stack[0], "grid.f90") and int(stack[0], "line") == s.work_line, "stopped in work, line {?d} ({s})", .{ int(stack[0], "line"), str(stack[0], "name") orelse "?" });
    try check(inSource(stack[1], "grid.f90") and int(stack[1], "line") == s.call_line, "called at line {?d} ({s})", .{ int(stack[1], "line"), str(stack[1], "name") orelse "?" });
    const scopes = items(try c.request("scopes", .{ .frameId = int(stack[0], "id").? }), "scopes");
    var modvars = false;
    for (scopes) |sc| modvars = modvars or eql(str(sc, "name"), "Module variables");
    try check(!modvars, "no Module variables scope (#366)", .{});
    for (scopes) |sc| {
        if (eql(str(sc, "name"), "Registers") or eql(str(sc, "name"), "Globals")) continue;
        show(str(sc, "name") orelse "?", items(try c.request("variables", .{ .variablesReference = int(sc, "variablesReference") orelse 0 }), "variables"));
    }

    // in the main program: its integers, not the compiler's temporaries
    _ = try c.request("continue", .{ .threadId = thread });
    stopped = get(try c.event("stopped"), "body").?;
    stack = items(try c.request("stackTrace", .{ .threadId = thread }), "stackFrames");
    try check(int(stack[0], "line") == s.main_line, "stopped in main ({?d})", .{int(stack[0], "line")});
    var locals = try scopeVariables(c, int(stack[0], "id").?, "Locals");
    show("Locals", locals);
    const temporary: ?Value = for (locals) |x| {
        if (isTemporary(str(x, "name") orelse "")) break x;
    } else null;
    try check(temporary == null, "no temporaries of LFortran's among the locals ({s})", .{if (temporary) |x| str(x, "name") orelse "?" else "none"});
    var k: ?Value = null;
    for (locals) |x| if (eql(str(x, "name"), "k")) {
        k = x;
    };
    try check(k != null, "k among the locals", .{});

    // a step: k = 4
    _ = try c.request("next", .{ .threadId = thread });
    stopped = get(try c.event("stopped"), "body").?;
    stack = items(try c.request("stackTrace", .{ .threadId = thread }), "stackFrames");
    try check(eql(str(stopped, "reason"), "step") and int(stack[0], "line") == s.main_line + 1, "a step to line {?d}", .{int(stack[0], "line")});
    locals = try scopeVariables(c, int(stack[0], "id").?, "Locals");
    k = null;
    for (locals) |x| if (eql(str(x, "name"), "k")) {
        k = x;
    };
    try check(k != null and eql(str(k.?, "value"), "4"), "k = {s} ({s})", .{ if (k) |x| str(x, "value") orelse "?" else "-", if (k) |x| str(x, "type") orelse "-" else "-" });

    // the bound exceeded: a Fortran runtime error
    _ = try c.request("continue", .{ .threadId = thread });
    stopped = get(try c.event("stopped"), "body").?;
    try check(eql(str(stopped, "reason"), "exception") and eql(str(stopped, "description"), "Fortran runtime error"), "stopped by a Fortran runtime error ({s}: {s})", .{ str(stopped, "reason") orelse "?", str(stopped, "description") orelse "?" });
    const info = try c.request("exceptionInfo", .{ .threadId = thread });
    try check(eql(str(info, "exceptionId"), "_lcompilers_runtime_error_exit"), "exception info: {s}", .{str(info, "exceptionId") orelse "?"});
    stack = items(try c.request("stackTrace", .{ .threadId = thread }), "stackFrames");
    const ours = for (stack) |f| {
        if (!eql(str(f, "presentationHint"), "subtle")) break f;
    } else Value.null;
    try check(ours != .null and inSource(ours, "grid.f90") and int(ours, "line") == s.main_line + 1, "the program's frame first: line {?d}", .{int(ours, "line")});
    _ = try c.request("continue", .{ .threadId = thread });
    const exited = get(try c.event("exited"), "body").?;
    try check(int(exited, "exitCode") == 1, "the program exited with 1 ({?d})", .{int(exited, "exitCode")});
}

/// tests/dap/control.f90 built in the `setup` of tests/dap_gdb.zig or
/// tests/dap_lldb.zig, LFortran's, and its `controlLines`
pub fn control(io: Io, gpa: Allocator, setup: anytype) !void {
    if (setup.compiler != .lfortran) return std.debug.print("skipped: LFortran's\n", .{});
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const argv: []const []const u8 = if (@hasField(@TypeOf(setup), "gdb")) &.{ setup.zfls, "dap", "--gdb", setup.gdb } else &.{ setup.zfls, "dap", "--lldb", setup.lldb };
    const text = try Io.Dir.cwd().readFileAlloc(io, "tests/dap/control.f90", a, .limited(1 << 16));
    const src = try std.Io.Dir.path.join(a, &.{ setup.dir, "control.f90" });
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = src, .data = text });
    const exe = try std.Io.Dir.path.join(a, &.{ setup.dir, if (builtin.target.os.tag == .windows) "control.exe" else "control" });
    try build(io, a, setup.zfls, setup.fc, setup.build_env.?, setup.dir, src, exe);
    try controlLines(io, gpa, argv, exe, src, text, setup.dir);
}

/// tests/dap/control.f90 (`text`, at `src`), built: a breakpoint on each
/// line marked `stop`, a statement LFortran gives no line of its own (zfls's
/// build does, #1002), is verified, and the program stops at each
pub fn controlLines(io: Io, gpa: Allocator, argv: []const []const u8, program: []const u8, src: []const u8, text: []const u8, dir: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const Line = struct { line: i64 };
    var marked: std.ArrayList(Line) = .empty;
    var it = std.mem.splitScalar(u8, text, '\n');
    var n: i64 = 0;
    while (it.next()) |l| {
        n += 1;
        if (std.mem.endsWith(u8, std.mem.trimEnd(u8, l, " \r"), "! stop")) try marked.append(a, .{ .line = n });
    }
    const c = try Client.start(io, gpa, argv);
    defer c.deinit();
    defer c.end(true);
    _ = try c.request("initialize", .{ .adapterID = "fortran", .linesStartAt1 = true, .pathFormat = "path" });
    const launched = try c.send("launch", .{ .program = program, .cwd = dir });
    _ = try c.event("initialized");
    const bps = items(try c.request("setBreakpoints", .{ .source = .{ .path = src }, .breakpoints = marked.items }), "breakpoints");
    try check(bps.len == marked.items.len, "{d} breakpoints", .{marked.items.len});
    for (bps, marked.items) |b, m| try check((get(b, "verified") orelse Value{ .bool = false }).bool and int(b, "line") == m.line, "a breakpoint verified at line {d} ({?d})", .{ m.line, int(b, "line") });
    _ = try c.request("configurationDone", .{});
    _ = try Client.bodyOf(try c.response(launched, "launch"), "launch");
    var stopped: std.AutoHashMapUnmanaged(i64, void) = .empty;
    var stops: usize = 0;
    while (stops < 50) : (stops += 1) {
        const e = try c.eventOf(&.{ "stopped", "exited" });
        if (eql(str(e, "event"), "exited")) break;
        const thread = int(get(e, "body").?, "threadId").?;
        const stack = items(try c.request("stackTrace", .{ .threadId = thread, .levels = 1 }), "stackFrames");
        if (stack.len > 0) if (int(stack[0], "line")) |l| try stopped.put(a, l, {});
        _ = try c.request("continue", .{ .threadId = thread });
    }
    for (marked.items) |m| try check(stopped.contains(m.line), "stopped at line {d}", .{m.line});
}

/// tests/dap/stops.f90, built: the filter of Fortran runtime errors stops
/// at its ERROR STOP 3, which the stop calls so, and not at its STOP 0
/// (`stops plain`)
pub fn errorStop(io: Io, gpa: Allocator, argv: []const []const u8, program: []const u8, dir: []const u8) !void {
    for ([_]bool{ true, false }) |plain| {
        const c = try Client.start(io, gpa, argv);
        defer c.deinit();
        defer c.end(true);
        _ = try c.request("initialize", .{ .adapterID = "fortran", .linesStartAt1 = true, .pathFormat = "path" });
        const launched = try c.send("launch", .{ .program = program, .args = if (plain) &[_][]const u8{"plain"} else &[_][]const u8{}, .cwd = dir });
        _ = try c.event("initialized");
        _ = try c.request("setExceptionBreakpoints", .{ .filters = .{"fortranRuntimeErrors"} });
        _ = try c.request("configurationDone", .{});
        _ = try Client.bodyOf(try c.response(launched, "launch"), "launch");
        const e = try c.eventOf(&.{ "stopped", "exited" });
        const body = get(e, "body").?;
        if (plain) {
            try check(eql(str(e, "event"), "exited") and int(body, "exitCode") == 0, "STOP 0: no stop, exited with 0 ({s} {?d})", .{ str(e, "event").?, int(body, "exitCode") });
            continue;
        }
        try check(eql(str(e, "event"), "stopped") and eql(str(body, "reason"), "exception") and eql(str(body, "description"), "ERROR STOP"), "ERROR STOP 3: stopped ({s}: {s}, {s})", .{ str(e, "event").?, str(body, "reason") orelse "-", str(body, "description") orelse "-" });
        const stack = items(try c.request("stackTrace", .{ .threadId = int(body, "threadId").? }), "stackFrames");
        const ours = for (stack) |f| {
            if (!eql(str(f, "presentationHint"), "subtle")) break f;
        } else Value.null;
        try check(ours != .null and inSource(ours, "stops.f90"), "the program's frame first: {s}:{?d}", .{ str(get(ours, "source") orelse Value.null, "path") orelse "?", int(ours, "line") });
        _ = try c.request("continue", .{ .threadId = int(body, "threadId").? });
        const exited = get(try c.event("exited"), "body").?;
        try check(int(exited, "exitCode") == 3, "the program exited with 3 ({?d})", .{int(exited, "exitCode")});
    }
}
