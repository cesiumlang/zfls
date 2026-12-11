//! fypp 3.3 writes line markers inside branches of cpp that cpp then skips,
//! so cpp's line count is wrong after them and the compiler's diagnostics
//! land on other lines (aradi/fypp#80, #1001). As fypp's `--cpp-resync`
//! (not in a release yet) does, a line marker after each conditional
//! directive of cpp names the source line of the line after it.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// cpp's conditional directives, after `#`
const conditionals = [_][]const u8{ "if", "ifdef", "ifndef", "elif", "elifdef", "elifndef", "else", "endif" };

/// fypp's output `text` (with `--line-marker-format=cpp`) with a marker
/// after each conditional directive; its line ends kept
pub fn resync(a: Allocator, text: []const u8) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    const eol: []const u8 = if (std.mem.find(u8, text, "\r\n") != null) "\r\n" else "\n";
    // the quoted file of the last marker, and the source line of the next line
    var file: ?[]const u8 = null;
    var next: usize = 0;
    // in a conditional directive continued with `\`
    var continued = false;
    var start: usize = 0;
    while (start < text.len) {
        const end = if (std.mem.findScalarPos(u8, text, start, '\n')) |n| n + 1 else text.len;
        const raw = text[start..end];
        start = end;
        try out.appendSlice(a, raw);
        const line = std.mem.trimEnd(u8, raw, "\r\n");
        if (marker(line)) |m| {
            file = m.file;
            next = m.line;
            continue;
        }
        next += 1;
        if (!continued and !isConditional(line)) continue;
        continued = line.len > 0 and line[line.len - 1] == '\\';
        if (continued) continue;
        const f = file orelse continue;
        if (raw.len == line.len) try out.appendSlice(a, eol);
        try out.print(a, "# {d} {s}{s}", .{ next, f, eol });
    }
    return out.items;
}

/// A line marker `# N "file"` (flags after it allowed): N and the quoted file
fn marker(line: []const u8) ?struct { line: usize, file: []const u8 } {
    if (!std.mem.startsWith(u8, line, "# ")) return null;
    const digits = std.mem.findNone(u8, line[2..], "0123456789") orelse return null;
    if (digits == 0) return null;
    const rest = line[2 + digits ..];
    if (!std.mem.startsWith(u8, rest, " \"")) return null;
    const close = std.mem.findScalarPos(u8, rest, 2, '"') orelse return null;
    const n = std.fmt.parseInt(usize, line[2 .. 2 + digits], 10) catch return null;
    return .{ .line = n, .file = rest[1 .. close + 1] };
}

/// Whether `line` is a conditional directive of cpp
fn isConditional(line: []const u8) bool {
    const t = std.mem.trimStart(u8, line, " \t");
    if (t.len == 0 or t[0] != '#') return false;
    const d = std.mem.trimStart(u8, t[1..], " \t");
    const name_end = std.mem.findNone(u8, d, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_") orelse d.len;
    for (conditionals) |c| if (std.mem.eql(u8, d[0..name_end], c)) return true;
    return false;
}

test "a marker after each conditional directive, past the markers of a skipped branch" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    // fypp 3.3's output of a #:for in an #ifdef branch
    const in = "# 1 \"t.fypp\"\nsubroutine s()\n#ifdef GPU\n# 4 \"t.fypp\"\n  integer :: a0\n# 5 \"t.fypp\"\n# 4 \"t.fypp\"\n  integer :: a1\n# 6 \"t.fypp\"\n  a0 = 1\n#else\n  integer :: b\n#endif\n  call f(\n";
    const want = "# 1 \"t.fypp\"\nsubroutine s()\n#ifdef GPU\n# 3 \"t.fypp\"\n# 4 \"t.fypp\"\n  integer :: a0\n# 5 \"t.fypp\"\n# 4 \"t.fypp\"\n  integer :: a1\n# 6 \"t.fypp\"\n  a0 = 1\n#else\n# 8 \"t.fypp\"\n  integer :: b\n#endif\n# 10 \"t.fypp\"\n  call f(\n";
    try std.testing.expectEqualStrings(want, try resync(arena.allocator(), in));
}

test "a continued directive gets its marker after its last line; CRLF kept" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const in = "# 1 \"c.fypp\" 1\r\n#if defined(A) && \\\r\n    defined(B)\r\nx = 1\r\n#  endif";
    const want = "# 1 \"c.fypp\" 1\r\n#if defined(A) && \\\r\n    defined(B)\r\n# 3 \"c.fypp\"\r\nx = 1\r\n#  endif\r\n# 5 \"c.fypp\"\r\n";
    try std.testing.expectEqualStrings(want, try resync(arena.allocator(), in));
}

test "no marker before fypp's first, nor after #define or #include" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const in = "#if A\n#endif\n# 1 \"d.fypp\"\n#define X 1\n#include \"x.h\"\n#ifdefX\n";
    try std.testing.expectEqualStrings(in, try resync(arena.allocator(), in));
}
