//! Reading LLVM IR as text, for the patches of LFortran's IR
//! (lfortran_lines.zig, lfortran_control.zig, lfortran_types.zig): lines,
//! metadata ids, fields, instructions, and the rewrite of their locations.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// The id of an instruction's `!dbg !N` (or a `define`'s)
pub fn dbgOf(l: []const u8) ?u64 {
    const at = std.mem.findLast(u8, l, "!dbg !") orelse return null;
    return number(l[at + "!dbg !".len ..]);
}

/// The id of a metadata line, `!N = ...`
pub fn metadataId(l: []const u8) ?u64 {
    if (l.len < 2 or l[0] != '!' or !std.ascii.isDigit(l[1])) return null;
    return number(l[1..]);
}

/// The text after `key` up to `end`
pub fn field(l: []const u8, key: []const u8, end: u8) ?[]const u8 {
    const at = (std.mem.find(u8, l, key) orelse return null) + key.len;
    const e = std.mem.findScalarPos(u8, l, at, end) orelse l.len;
    return l[at..e];
}

/// The number at the start of `s`
pub fn number(s: ?[]const u8) ?u64 {
    const t = s orelse return null;
    var e: usize = 0;
    while (e < t.len and std.ascii.isDigit(t[e])) e += 1;
    return std.fmt.parseInt(u64, t[0..e], 10) catch null;
}

/// The text's lines, without carriage returns
pub fn splitLines(a: Allocator, text: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, std.mem.trimEnd(u8, text, "\n"), '\n');
    while (it.next()) |l| try out.append(a, std.mem.trimEnd(u8, l, "\r"));
    return out.items;
}

/// The word (letters, digits, `_`) at the start of `s`
pub fn word(s: []const u8) []const u8 {
    var e: usize = 0;
    while (e < s.len and (std.ascii.isAlphanumeric(s[e]) or s[e] == '_')) e += 1;
    return s[0..e];
}

/// A value computed without effects: `%x = load ...`, not a call
pub fn isValue(l: []const u8) bool {
    const t = std.mem.trimStart(u8, l, " ");
    if (t.len == 0 or t[0] != '%') return false;
    const eq = std.mem.find(u8, t, " = ") orelse return false;
    const op = word(t[eq + 3 ..]);
    return !std.mem.eql(u8, op, "call") and !std.mem.eql(u8, op, "alloca") and !std.mem.eql(u8, op, "invoke");
}

pub fn isInstruction(l: []const u8) bool {
    return l.len > 2 and l[0] == ' ' and !isRecord(l) and std.mem.trimStart(u8, l, " ").len > 0 and std.mem.trimStart(u8, l, " ")[0] != ';';
}

/// `#dbg_declare(...)` and the like
pub fn isRecord(l: []const u8) bool {
    return std.mem.startsWith(u8, std.mem.trimStart(u8, l, " "), "#dbg_");
}

/// The function an instruction calls: `call void @f(...)`
pub fn callee(l: []const u8) ?[]const u8 {
    if (!isInstruction(l)) return null;
    const c = std.mem.find(u8, l, "call ") orelse return null;
    const at = std.mem.findScalarPos(u8, l, c, '@') orelse return null;
    const open = std.mem.findScalarPos(u8, l, at, '(') orelse return null;
    return l[at + 1 .. open];
}

/// The name of the block a line begins: `then4:`
pub fn label(l: []const u8) ?[]const u8 {
    if (l.len == 0 or l[0] == ' ' or l[0] == '!' or l[0] == ';') return null;
    const colon = std.mem.findScalar(u8, l, ':') orelse return null;
    if (std.mem.findAny(u8, l[0..colon], " =") != null) return null;
    return l[0..colon];
}

/// `lines` with the `!dbg` of the instructions that `assigned` gives a
/// location replaced by it, each after its text of `before` (none if null),
/// then the metadata `added`
pub fn rewrite(a: Allocator, lines: []const []const u8, assigned: []const ?u64, before: ?[]const []const u8, added: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (lines, assigned, 0..) |l, n, k| {
        if (before) |b| try out.appendSlice(a, b[k]);
        if (n) |id| {
            const at = std.mem.findLast(u8, l, ", !dbg !").? + ", !dbg !".len;
            var e = at;
            while (e < l.len and std.ascii.isDigit(l[e])) e += 1;
            try out.print(a, "{s}{d}{s}\n", .{ l[0..at], id, l[e..] });
        } else {
            try out.appendSlice(a, l);
            try out.append(a, '\n');
        }
    }
    try out.appendSlice(a, added);
    return out.items;
}
