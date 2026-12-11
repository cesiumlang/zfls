//! The lines of the statements besides PRINT and WRITE (lfortran_lines.zig)
//! to which LFortran 0.69's `-g` gives no location of their own (#1002,
//! lfortran/lfortran#19697): IF, ELSE IF and CASE (their conditions), SELECT
//! CASE (a jump to its first CASE), DO WHILE and DO without control (the
//! loop's head), CYCLE, EXIT and RETURN (their branch, in a block of its
//! own), and READ (its runtime calls). Their instructions
//! carry the location of the statement before them. For each location,
//! the statements of these kinds between its line and the next line with a
//! location are matched in order with the patterns of the instructions that
//! carry it, and get their own lines; where they differ, nothing changes.

const std = @import("std");
const Allocator = std.mem.Allocator;
const ir_text = @import("ir_text.zig");
const dbgOf = ir_text.dbgOf;
const metadataId = ir_text.metadataId;
const field = ir_text.field;
const number = ir_text.number;
const word = ir_text.word;
const callee = ir_text.callee;
const label = ir_text.label;
const isInstruction = ir_text.isInstruction;
const isRecord = ir_text.isRecord;
const isValue = ir_text.isValue;
const lines_patch = @import("lfortran_lines.zig");
const Stmt = lines_patch.Stmt;
const objects = @import("../objects.zig");
const parser = @import("../parser.zig");

pub const Kind = enum { cond, loop, cycle, exit, @"return", read };

pub const Control = struct {
    line: usize,
    col: usize,
    kind: Kind,
    /// A one-line IF, whose statement can have a location of its own
    one_line: bool = false,
    /// The SELECT CASE of its first CASE
    select: ?Stmt = null,
};

pub const Unit = lines_patch.Unit(Control);

/// The statements of these kinds of a source's lines
pub fn controlStatements(a: Allocator, lines: []const []const u8, fixed: bool) ![]const Control {
    var out: std.ArrayList(Control) = .empty;
    var select: ?Stmt = null;
    for (try lines_patch.statementStarts(a, lines, fixed)) |s| {
        const code = unlabeled(s.code);
        const w = word(code);
        const rest = trim(code[w.len..]);
        if (is(w, "selectcase") or (is(w, "select") and is(word(rest), "case"))) {
            select = .{ .line = s.line, .col = s.col };
            continue;
        }
        if (is(w, "case")) {
            const close = if (rest.len > 0 and rest[0] == '(') lines_patch.closeParen(rest) else null;
            if (close) |c| if (!startsWith(trim(rest[c + 1 ..]), '=')) try out.append(a, .{ .line = s.line, .col = s.col, .kind = .cond, .select = select });
            select = null;
            continue;
        }
        try classify(a, &out, s, code, false);
    }
    return out.items;
}

/// Adds the statement at `code` (part of `s`'s), if one of these kinds
fn classify(a: Allocator, out: *std.ArrayList(Control), s: lines_patch.Start, code: []const u8, inner: bool) !void {
    const col = s.col + (code.ptr - s.code.ptr);
    const w = word(code);
    const rest = trim(code[w.len..]);
    // an assignment to a variable of that name
    if (startsWith(rest, '=') or startsWith(rest, '%')) return;
    const at: Control = .{ .line = s.line, .col = col, .kind = .cond };
    if (!inner and is(w, "if") and startsWith(rest, '(')) {
        // continued on the next line: an IF all the same
        const close = lines_patch.closeParen(rest) orelse return out.append(a, at);
        const after = trim(rest[close + 1 ..]);
        if (after.len == 0 or is(word(after), "then")) return out.append(a, at);
        // an arithmetic IF, or an element of an array IF
        if (std.ascii.isDigit(after[0]) or after[0] == '=') return;
        var one = at;
        one.one_line = true;
        try out.append(a, one);
        return classify(a, out, s, after, true);
    }
    if (!inner and (is(w, "elseif") or (is(w, "else") and is(word(rest), "if")))) return out.append(a, at);
    if (!inner and (is(w, "do") or is(w, "dowhile"))) {
        var r = if (is(w, "dowhile")) "while" else rest;
        // a label, and its comma
        r = trim(std.mem.trimStart(u8, r, "0123456789"));
        if (startsWith(r, ',')) r = trim(r[1..]);
        if (r.len == 0 or r[0] == ';' or r[0] == '!' or is(word(r), "while")) try out.append(a, .{ .line = s.line, .col = col, .kind = .loop });
        return;
    }
    if (startsWith(rest, '(')) {
        if (!is(w, "read")) return;
        const close = lines_patch.closeParen(rest) orelse return;
        if (startsWith(trim(rest[close + 1 ..]), '=')) return;
        return out.append(a, .{ .line = s.line, .col = col, .kind = .read });
    }
    const kind: Kind = if (is(w, "cycle")) .cycle else if (is(w, "exit")) .exit else if (is(w, "return")) .@"return" else if (is(w, "read") and rest.len > 0 and (rest[0] == '*' or rest[0] == '\'' or rest[0] == '"' or std.ascii.isDigit(rest[0]))) .read else return;
    try out.append(a, .{ .line = s.line, .col = col, .kind = kind });
}

/// A statement without its label and construct name
fn unlabeled(code: []const u8) []const u8 {
    var c = trim(std.mem.trimStart(u8, code, "0123456789"));
    const w = word(c);
    const after = trim(c[w.len..]);
    if (w.len > 0 and startsWith(after, ':') and !startsWith(after[1..], ':')) c = trim(after[1..]);
    return c;
}

fn is(w: []const u8, keyword: []const u8) bool {
    return std.ascii.eqlIgnoreCase(w, keyword);
}

fn startsWith(s: []const u8, c: u8) bool {
    return s.len > 0 and s[0] == c;
}

fn trim(s: []const u8) []const u8 {
    return std.mem.trimStart(u8, s, " \t");
}

pub fn ofParsed(a: Allocator, file: *const parser.FortranFile, ast: *const objects.Ast) ![]const Unit {
    return lines_patch.procedures(Control, a, ast, try controlStatements(a, file.editLines(), file.fixed));
}

/// Instructions of one statement in the IR: from `first` to `last`, the
/// location they carry that of `key`'s
const Site = struct { kind: Kind, key: usize, first: usize, last: usize };

const Location = struct { line: usize, scope: u64 };

/// `ir` with the lines of the statements of `units`; as it was where it is
/// not LFortran's as zfls knows it
pub fn patch(a: Allocator, ir: []const u8, units: []const Unit) ![]const u8 {
    const lines = try ir_text.splitLines(a, ir);
    var subprograms: std.AutoHashMapUnmanaged(u64, lines_patch.Subprogram) = .empty;
    var locations: std.AutoHashMapUnmanaged(u64, Location) = .empty;
    var max_id: u64 = 0;
    for (lines) |l| {
        const id = metadataId(l) orelse continue;
        max_id = @max(max_id, id);
        if (std.mem.find(u8, l, "= distinct !DISubprogram(") != null) {
            try subprograms.put(a, id, .{ .name = field(l, "name: \"", '"') orelse "", .line = number(field(l, "line: ", ',')) orelse 0 });
        } else if (std.mem.find(u8, l, "= !DILocation(") != null) {
            try locations.put(a, id, .{ .line = number(field(l, "line: ", ',')) orelse 0, .scope = number(field(l, "scope: !", ')')) orelse 0 });
        }
    }
    const assigned = try a.alloc(?u64, lines.len);
    @memset(assigned, null);
    const before = try a.alloc([]const u8, lines.len);
    @memset(before, "");
    var added: std.ArrayList(u8) = .empty;
    var next_id = max_id + 1;
    var blocks: usize = 0;
    var i: usize = 0;
    while (i < lines.len) : (i += 1) {
        if (!std.mem.startsWith(u8, lines[i], "define ")) continue;
        const start = i;
        while (i < lines.len and !std.mem.eql(u8, lines[i], "}")) i += 1;
        const sp_id = dbgOf(lines[start]) orelse continue;
        // a block split would leave a successor's phi naming the wrong block
        const phis = for (lines[start..i]) |l| {
            if (std.mem.find(u8, l, " = phi ") != null) break true;
        } else false;
        const unit = lines_patch.matching(units, subprograms.get(sp_id) orelse continue) orelse continue;
        // the lines with a location in it
        var located: std.ArrayList(usize) = .empty;
        var it = locations.valueIterator();
        while (it.next()) |loc| if (loc.scope == sp_id) try located.append(a, loc.line);
        std.mem.sort(usize, located.items, {}, std.sort.asc(usize));
        const sites = try sitesOf(a, lines[start + 1 .. i], start + 1);
        var done: std.AutoHashMapUnmanaged(u64, void) = .empty;
        for (sites) |first_site| {
            const loc_id = dbgOf(lines[first_site.key]) orelse continue;
            if ((try done.getOrPut(a, loc_id)).found_existing) continue;
            const loc = locations.get(loc_id) orelse continue;
            if (loc.scope != sp_id) continue;
            const next = for (located.items) |n| {
                if (n > loc.line) break n;
            } else std.math.maxInt(usize);
            var group: std.ArrayList(Site) = .empty;
            for (sites) |s| if (dbgOf(lines[s.key]) == loc_id) try group.append(a, s);
            var stmts: std.ArrayList(Control) = .empty;
            for (unit.stmts) |st| if ((st.line > loc.line and st.line < next) or (st.line == next and st.one_line)) try stmts.append(a, st);
            if (stmts.items.len != group.items.len) continue;
            const same = for (stmts.items, group.items) |st, s| {
                if (st.kind != s.kind) break false;
            } else true;
            if (!same) continue;
            for (stmts.items, group.items) |st, s| {
                const id = try newLocation(a, &added, &next_id, .{ .line = st.line, .col = st.col }, sp_id);
                for (s.first..s.last + 1) |k| if (isInstruction(lines[k]) and dbgOf(lines[k]) != null) {
                    assigned[k] = id;
                };
                if (phis) continue;
                const old = dbgOf(lines[s.key]).?;
                if (st.select) |sel| {
                    // the SELECT CASE has no code of its own (the backend
                    // folds the selector's load into the first CASE's
                    // compare): a block of one jump, which it keeps
                    const sel_id = try newLocation(a, &added, &next_id, sel, sp_id);
                    const split = if (previousInstruction(lines, s.first) != null) try jumpBlock(a, &blocks, old) else "";
                    before[s.first] = try a.print("{s}{s}", .{ split, try jumpBlock(a, &blocks, sel_id) });
                } else if (s.kind == .cycle or s.kind == .exit or s.kind == .@"return") {
                    // a jump to the next block left would be dropped (a
                    // RETURN that ends a procedure): one of its own
                    if (previousInstruction(lines, s.key) != null) before[s.key] = try jumpBlock(a, &blocks, old);
                }
            }
        }
    }
    return ir_text.rewrite(a, lines, assigned, before, added.items);
}

fn newLocation(a: Allocator, added: *std.ArrayList(u8), next_id: *u64, at: Stmt, scope: u64) !u64 {
    const id = next_id.*;
    next_id.* += 1;
    try added.print(a, "!{d} = !DILocation(line: {d}, column: {d}, scope: !{d})\n", .{ id, at.line, at.col, scope });
    return id;
}

/// A jump at location `loc` to a block that begins after it: at -O0 the
/// backend drops a jump to the next block but for a block's only instruction
fn jumpBlock(a: Allocator, blocks: *usize, loc: u64) ![]const u8 {
    blocks.* += 1;
    return a.print("  br label %zfls.line{d}, !dbg !{d}\nzfls.line{d}:\n", .{ blocks.*, loc, blocks.* });
}

/// The statements' patterns of a function's `body` (its lines after the
/// `define`, the first of them `base` in the IR), in order
fn sitesOf(a: Allocator, body: []const []const u8, base: usize) ![]const Site {
    var sites: std.ArrayList(Site) = .empty;
    // the READ whose calls go on
    var reading: ?usize = null;
    var j: usize = 0;
    while (j < body.len) : (j += 1) {
        const l = body[j];
        if (label(l)) |name| {
            reading = null;
            if (unreachableAfter(name)) |kind| {
                const br = previousInstruction(body, j) orelse continue;
                try sites.append(a, .{ .kind = kind, .key = base + br, .first = base + br, .last = base + br });
            } else if (isHead(name)) {
                const end = blockEnd(body, j);
                if (end > j + 1 and isBranch(body[end - 1], ".body")) try sites.append(a, .{ .kind = .loop, .key = base + end - 1, .first = base + j + 1, .last = base + end - 1 });
            }
            continue;
        }
        if (!isInstruction(l)) continue;
        if (isBranch(l, "then")) {
            // a READ's check of IOSTAT: its own
            if (reading) |r| if (checksRead(body, j)) |end| {
                sites.items[r].last = base + end;
                j = end;
                continue;
            };
            try sites.append(a, .{ .kind = .cond, .key = base + j, .first = base + valuesBefore(body, j), .last = base + j });
            reading = null;
            continue;
        }
        const read_call = if (callee(l)) |c| isRead(c) else false;
        if (read_call or isOffsetReset(l)) {
            const starts = isOffsetReset(l) or std.mem.eql(u8, callee(l).?, "_lfortran_connect_unit_for_read");
            if (reading == null or starts) {
                try sites.append(a, .{ .kind = .read, .key = base + j, .first = base + valuesBefore(body, j), .last = base + j });
                reading = sites.items.len - 1;
            } else sites.items[reading.?].last = base + j;
            if (read_call and isOne(&read_ends, callee(l).?)) reading = null;
            continue;
        }
        if (callee(l) != null) reading = null;
    }
    // a loop's, found at its head's label, by its branch
    std.mem.sort(Site, sites.items, {}, struct {
        fn lt(_: void, x: Site, y: Site) bool {
            return x.key < y.key;
        }
    }.lt);
    return sites.items;
}

const read_ends = [_][]const u8{ "_lfortran_empty_read", "_lfortran_formatted_read", "_lfortran_string_formatted_read" };

fn isRead(name: []const u8) bool {
    return std.mem.startsWith(u8, name, "_lfortran_") and std.mem.find(u8, name, "read") != null;
}

/// `store i64 0, ptr %str_read_offset`: an internal READ begins
fn isOffsetReset(l: []const u8) bool {
    return std.mem.startsWith(u8, std.mem.trimStart(u8, l, " "), "store ") and std.mem.find(u8, l, "ptr %str_read_offset") != null;
}

fn isOne(names: []const []const u8, name: []const u8) bool {
    for (names) |n| if (std.mem.eql(u8, n, name)) return true;
    return false;
}

/// The kind of statement before an `unreachable_after_cycle` block
fn unreachableAfter(name: []const u8) ?Kind {
    const prefix = "unreachable_after_";
    if (!std.mem.startsWith(u8, name, prefix)) return null;
    const w = std.mem.trimEnd(u8, name[prefix.len..], "0123456789");
    return if (std.mem.eql(u8, w, "cycle")) .cycle else if (std.mem.eql(u8, w, "exit")) .exit else if (std.mem.eql(u8, w, "return")) .@"return" else null;
}

/// `loop.head`, `outer.head3`: a loop's head
fn isHead(name: []const u8) bool {
    return std.mem.endsWith(u8, std.mem.trimEnd(u8, name, "0123456789"), ".head");
}

/// `br i1 %c, label %<first>...`: a conditional branch whose first target's
/// name has `first` (`then`; `.body`, a loop's, not its end, as a counted
/// DO's head has)
fn isBranch(l: []const u8, first: []const u8) bool {
    const t = std.mem.trimStart(u8, l, " ");
    if (!std.mem.startsWith(u8, t, "br i1 ")) return false;
    const at = std.mem.find(u8, t, ", label %") orelse return false;
    const target = word2(t[at + ", label %".len ..]);
    // a condition of LFortran's own, not the source's, is a constant: `br i1 true`
    const constant = std.mem.startsWith(u8, t["br i1 ".len..], "true") or std.mem.startsWith(u8, t["br i1 ".len..], "false");
    if (std.mem.eql(u8, first, "then")) return !constant and std.mem.startsWith(u8, target, "then") and std.mem.find(u8, t[at + 1 ..], ", label %else") != null;
    return std.mem.find(u8, target, first) != null;
}

/// A block's name: letters, digits, `_` and `.`
fn word2(s: []const u8) []const u8 {
    var e: usize = 0;
    while (e < s.len and (std.ascii.isAlphanumeric(s[e]) or s[e] == '_' or s[e] == '.')) e += 1;
    return s[0..e];
}

/// The line after a block's last
fn blockEnd(body: []const []const u8, at: usize) usize {
    var k = at + 1;
    while (k < body.len and label(body[k]) == null and !std.mem.eql(u8, body[k], "}")) k += 1;
    while (k > at + 1 and !isInstruction(body[k - 1])) k -= 1;
    return k;
}

fn previousInstruction(body: []const []const u8, at: usize) ?usize {
    var k = at;
    while (k > 0) {
        k -= 1;
        if (isInstruction(body[k])) return k;
        if (label(body[k]) != null) return null;
    }
    return null;
}

/// The first of the values before `j` in its block that it may use
fn valuesBefore(body: []const []const u8, j: usize) usize {
    var s = j;
    var k = j;
    while (k > 0) {
        k -= 1;
        if (isRecord(body[k])) continue;
        if (!isInstruction(body[k]) or !isValue(body[k])) break;
        s = k;
    }
    return s;
}

/// After LFortran's check of a READ's IOSTAT at `j` (`then` calls
/// `_lfortran_empty_read`), the last line of its `else` block
fn checksRead(body: []const []const u8, j: usize) ?usize {
    var k = j + 1;
    while (k < body.len and !isInstruction(body[k])) k += 1;
    if (k >= body.len or !std.mem.eql(u8, callee(body[k]) orelse "", "_lfortran_empty_read")) return null;
    while (k < body.len) : (k += 1) if (label(body[k])) |name| if (std.mem.startsWith(u8, name, "ifcont")) return previousInstruction(body, k);
    return null;
}

const testing = std.testing;

test "the control statements of a source, with their kinds (#1002)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const free = [_][]const u8{
        "  if (n > 2) then",
        "  else if (n > 1) then",
        "  if (i == 2) cycle",
        "  outer: do while (m > 10)",
        "  do",
        "  do i = 1, n",
        "  select case (n)",
        "  case (1)",
        "  case default",
        "  exit outer",
        "  10 return",
        "  read (*, *) n",
        "  read *, x",
        "  if (x) m = 1",
        "  read = 3",
        "  if (x) 10, 20, 30",
        "  case (2)",
    };
    const got = try controlStatements(a, &free, false);
    const want = [_]Control{
        .{ .line = 1, .col = 3, .kind = .cond },
        .{ .line = 2, .col = 3, .kind = .cond },
        .{ .line = 3, .col = 3, .kind = .cond, .one_line = true },
        .{ .line = 3, .col = 15, .kind = .cycle },
        .{ .line = 4, .col = 10, .kind = .loop },
        .{ .line = 5, .col = 3, .kind = .loop },
        .{ .line = 8, .col = 3, .kind = .cond, .select = .{ .line = 7, .col = 3 } },
        .{ .line = 10, .col = 3, .kind = .exit },
        .{ .line = 11, .col = 6, .kind = .@"return" },
        .{ .line = 12, .col = 3, .kind = .read },
        .{ .line = 13, .col = 3, .kind = .read },
        .{ .line = 14, .col = 3, .kind = .cond, .one_line = true },
        .{ .line = 17, .col = 3, .kind = .cond },
    };
    try testing.expectEqualSlices(Control, &want, got);
}

test "LFortran's READ, IF, ELSE IF, CYCLE, EXIT, DO WHILE, SELECT CASE and RETURN get their lines (#1002)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const source = "program k\n  implicit none\n  integer :: i, n, m\n  n = 3\n  m = 0\n  read (*, *) n\n  if (n > 2) then\n    m = 1\n  else if (n > 1) then\n    m = 2\n  end if\n  do i = 1, n\n    if (i == 2) cycle\n    if (i == 5) exit\n    m = m + i\n  end do\n  do while (m > 10)\n    m = m - 1\n  end do\n  select case (n)\n  case (1)\n    m = 7\n  case default\n    m = 8\n  end select\n  call s(m)\ncontains\n  subroutine s(x)\n    integer :: x\n    if (x > 100) return\n    x = x + 1\n  end subroutine\nend program\n";
    // as LFortran 0.69.0 writes them (`-g --show-llvm`), shortened
    const ir =
        \\define i32 @main(i32 %0, ptr %1) !dbg !2 {
        \\.entry:
        \\  store i32 0, ptr %m, align 4, !dbg !13
        \\  call void @_lfortran_read_int32(ptr %n, i32 -1, ptr null), !dbg !13
        \\  call void @_lfortran_empty_read(i32 -1, ptr %5, i32 0), !dbg !13
        \\  %6 = load i32, ptr %n, align 4, !dbg !13
        \\  %7 = icmp sgt i32 %6, 2, !dbg !13
        \\  br i1 %7, label %then, label %else, !dbg !13
        \\
        \\then:                                             ; preds = %.entry
        \\  store i32 1, ptr %m, align 4, !dbg !14
        \\  br label %ifcont3, !dbg !14
        \\
        \\else:                                             ; preds = %.entry
        \\  %8 = load i32, ptr %n, align 4, !dbg !14
        \\  %9 = icmp sgt i32 %8, 1, !dbg !14
        \\  br i1 %9, label %then1, label %else2, !dbg !14
        \\
        \\then1:                                            ; preds = %else
        \\  store i32 2, ptr %m, align 4, !dbg !15
        \\  br label %ifcont3, !dbg !15
        \\
        \\else2:                                            ; preds = %else
        \\  br label %ifcont3, !dbg !15
        \\
        \\ifcont3:                                          ; preds = %else2, %then1, %then
        \\  %10 = load i32, ptr %n, align 4, !dbg !16
        \\  store i32 1, ptr %i, align 4, !dbg !16
        \\  %11 = icmp sle i32 1, %10, !dbg !16
        \\  br i1 %11, label %do_loop.body, label %do_loop.end, !dbg !16
        \\
        \\do_loop.body:                                     ; preds = %do_loop.head, %ifcont3
        \\  %12 = load i32, ptr %i, align 4, !dbg !16
        \\  %13 = icmp eq i32 %12, 2, !dbg !16
        \\  br i1 %13, label %then4, label %else5, !dbg !16
        \\
        \\then4:                                            ; preds = %do_loop.body
        \\  br label %do_loop.head, !dbg !16
        \\
        \\unreachable_after_cycle:                          ; No predecessors!
        \\  br label %ifcont6, !dbg !16
        \\
        \\else5:                                            ; preds = %do_loop.body
        \\  br label %ifcont6, !dbg !16
        \\
        \\ifcont6:                                          ; preds = %else5, %unreachable_after_cycle
        \\  %14 = load i32, ptr %i, align 4, !dbg !16
        \\  %15 = icmp eq i32 %14, 5, !dbg !16
        \\  br i1 %15, label %then7, label %else8, !dbg !16
        \\
        \\then7:                                            ; preds = %ifcont6
        \\  br label %do_loop.end, !dbg !16
        \\
        \\unreachable_after_exit:                           ; No predecessors!
        \\  br label %ifcont9, !dbg !16
        \\
        \\else8:                                            ; preds = %ifcont6
        \\  br label %ifcont9, !dbg !16
        \\
        \\ifcont9:                                          ; preds = %else8, %unreachable_after_exit
        \\  store i32 %18, ptr %m, align 4, !dbg !17
        \\  br label %do_loop.head, !dbg !17
        \\
        \\do_loop.head:                                     ; preds = %ifcont9, %then4
        \\  %21 = icmp eq i32 %19, %10, !dbg !17
        \\  br i1 %21, label %do_loop.end, label %do_loop.body, !dbg !17
        \\
        \\do_loop.end:                                      ; preds = %do_loop.head, %then7, %ifcont3
        \\  br label %loop.head, !dbg !17
        \\
        \\loop.head:                                        ; preds = %loop.body, %do_loop.end
        \\  %22 = load i32, ptr %m, align 4, !dbg !17
        \\  %23 = icmp sgt i32 %22, 10, !dbg !17
        \\  br i1 %23, label %loop.body, label %loop.end, !dbg !17
        \\
        \\loop.body:                                        ; preds = %loop.head
        \\  store i32 %25, ptr %m, align 4, !dbg !18
        \\  br label %loop.head, !dbg !18
        \\
        \\loop.end:                                         ; preds = %loop.head
        \\  %26 = load i32, ptr %n, align 4, !dbg !18
        \\  %27 = icmp eq i32 %26, 1, !dbg !18
        \\  br i1 %27, label %then10, label %else11, !dbg !18
        \\
        \\then10:                                           ; preds = %loop.end
        \\  store i32 7, ptr %m, align 4, !dbg !19
        \\  br label %ifcont12, !dbg !19
        \\
        \\else11:                                           ; preds = %loop.end
        \\  store i32 8, ptr %m, align 4, !dbg !20
        \\  br label %ifcont12, !dbg !20
        \\
        \\ifcont12:                                         ; preds = %else11, %then10
        \\  call void @k.s(ptr %m), !dbg !21
        \\  ret i32 0, !dbg !10
        \\}
        \\
        \\define internal void @k.s(ptr %x) !dbg !22 {
        \\.entry:
        \\  %0 = load i32, ptr %x, align 1, !dbg !25
        \\  %1 = icmp sgt i32 %0, 100, !dbg !25
        \\  br i1 %1, label %then, label %else, !dbg !25
        \\
        \\then:                                             ; preds = %.entry
        \\  br label %return, !dbg !25
        \\
        \\unreachable_after_return:                         ; No predecessors!
        \\  br label %ifcont, !dbg !25
        \\
        \\else:                                             ; preds = %.entry
        \\  br label %ifcont, !dbg !25
        \\
        \\ifcont:                                           ; preds = %else, %unreachable_after_return
        \\  store i32 %3, ptr %x, align 1, !dbg !26
        \\  br label %return, !dbg !25
        \\
        \\return:                                           ; preds = %ifcont, %then
        \\  ret void, !dbg !25
        \\}
        \\
        \\!0 = distinct !DICompileUnit(language: DW_LANG_C, file: !1)
        \\!1 = !DIFile(filename: "k.f90", directory: ".")
        \\!2 = distinct !DISubprogram(name: "k", scope: !1, file: !1, line: 1, unit: !0)
        \\!10 = !DILocation(line: 1, column: 1, scope: !2)
        \\!13 = !DILocation(line: 5, column: 3, scope: !2)
        \\!14 = !DILocation(line: 8, column: 5, scope: !2)
        \\!15 = !DILocation(line: 10, column: 5, scope: !2)
        \\!16 = !DILocation(line: 12, column: 3, scope: !2)
        \\!17 = !DILocation(line: 15, column: 5, scope: !2)
        \\!18 = !DILocation(line: 18, column: 5, scope: !2)
        \\!19 = !DILocation(line: 22, column: 5, scope: !2)
        \\!20 = !DILocation(line: 24, column: 5, scope: !2)
        \\!21 = !DILocation(line: 26, column: 3, scope: !2)
        \\!22 = distinct !DISubprogram(name: "s", scope: !1, file: !1, line: 28, unit: !0)
        \\!25 = !DILocation(line: 28, column: 3, scope: !22)
        \\!26 = !DILocation(line: 31, column: 5, scope: !22)
        \\
    ;
    const parsed = try lines_patch.parse(a, testing.io, "/w/k.f90", source);
    const out = try patch(a, ir, try ofParsed(a, parsed.file, parsed.ast));
    try testing.expect(std.mem.find(u8, out, "loop.end:                                         ; preds = %loop.head\n  br label %zfls.line1, !dbg !") != null);
    try testing.expect(std.mem.find(u8, out, "zfls.line2") == null);
    // each instruction's line, by a piece of it
    try expectLines(a, out, &.{
        .{ "store i32 0, ptr %m", 5 },
        .{ "@_lfortran_read_int32", 6 },
        .{ "@_lfortran_empty_read", 6 },
        .{ "%7 = icmp", 7 },
        .{ "%6 = load", 7 },
        .{ "%9 = icmp", 9 },
        .{ "%13 = icmp", 13 },
        .{ "br label %do_loop.head, !dbg", 13 },
        .{ "%15 = icmp", 14 },
        .{ "br label %do_loop.end, !dbg", 14 },
        .{ "%21 = icmp", 15 },
        .{ "%23 = icmp", 17 },
        .{ "br label %zfls.line1, !dbg", 20 },
        .{ "%26 = load", 21 },
        .{ "%27 = icmp", 21 },
        .{ "%1 = icmp", 30 },
        .{ "br label %return, !dbg", 30 },
        .{ "store i32 %3, ptr %x", 31 },
    });
}

test "LFortran's RETURN that ends a procedure gets a jump of its own (#1002)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const source = "program r\n  implicit none\n  integer :: m\n  m = 1\n  call bump(m)\n  print *, m\ncontains\n  subroutine bump(x)\n    integer, intent(inout) :: x\n    x = x + 1\n    return\n  end subroutine\nend program\n";
    // as LFortran 0.69.0 writes it (`-g --show-llvm`), shortened
    const ir =
        \\define internal void @r.bump(ptr %x) !dbg !12 {
        \\.entry:
        \\  %0 = load i32, ptr %x, align 1, !dbg !15
        \\  %1 = add i32 %0, 1, !dbg !15
        \\  store i32 %1, ptr %x, align 1, !dbg !15
        \\  br label %return, !dbg !15
        \\
        \\unreachable_after_return:                         ; No predecessors!
        \\  br label %return, !dbg !16
        \\
        \\return:                                           ; preds = %unreachable_after_return, %.entry
        \\  br label %FINALIZE_SYMTABLE_bump, !dbg !16
        \\
        \\FINALIZE_SYMTABLE_bump:                           ; preds = %return
        \\  ret void, !dbg !16
        \\}
        \\
        \\!0 = distinct !DICompileUnit(language: DW_LANG_C, file: !1)
        \\!1 = !DIFile(filename: "r.f90", directory: ".")
        \\!12 = distinct !DISubprogram(name: "bump", scope: !1, file: !1, line: 8, unit: !0)
        \\!15 = !DILocation(line: 10, column: 5, scope: !12)
        \\!16 = !DILocation(line: 8, column: 3, scope: !12)
        \\
    ;
    const parsed = try lines_patch.parse(a, testing.io, "/w/r.f90", source);
    const out = try patch(a, ir, try ofParsed(a, parsed.file, parsed.ast));
    try testing.expect(std.mem.find(u8, out, "  store i32 %1, ptr %x, align 1, !dbg !15\n  br label %zfls.line1, !dbg !15\nzfls.line1:\n  br label %return, !dbg !17\n") != null);
    try expectLines(a, out, &.{.{ "br label %return, !dbg !17", 11 }});
}

/// Each instruction of `out` that has a piece of `want` is at its line
fn expectLines(a: Allocator, out: []const u8, want: []const struct { []const u8, usize }) !void {
    const lines = try ir_text.splitLines(a, out);
    var locs: std.AutoHashMapUnmanaged(u64, usize) = .empty;
    for (lines) |l| if (metadataId(l)) |id| if (std.mem.find(u8, l, "!DILocation(") != null) try locs.put(a, id, number(field(l, "line: ", ',')).?);
    for (want) |w| {
        const l = for (lines) |l| {
            if (std.mem.find(u8, l, w[0]) != null) break l;
        } else return error.TestUnexpectedResult;
        const got = locs.get(dbgOf(l).?).?;
        if (got != w[1]) {
            std.debug.print("{s}: line {d}, not {d}\n", .{ w[0], got, w[1] });
            return error.TestUnexpectedResult;
        }
    }
}
