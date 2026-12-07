//! Fortran regular expressions (port of `fortls.regex_patterns`)

const std = @import("std");
const regex = @import("regex.zig");
const suffixes = @import("suffixes.zig");
const valgrind = @import("_test/valgrind.zig");
const Regex = regex.Regex;
const I = regex.I;

const Def = struct { []const u8, []const u8, bool };

/// (field name, pattern, ignore case)
const defs = [_]Def{
    .{ "USE", "[ ]*USE([, ]+(?:INTRINSIC|NON_INTRINSIC))?[ :]+([\\w$]*)([, ]+ONLY[ :]+)?", true },
    .{ "IMPORT", "[ ]*IMPORT" ++
        "(?:" ++
        "[ ]*,[ ]*(?P<spec>ALL|NONE)" ++
        "|" ++
        "[ ]*,[ ]*(?P<only>ONLY)[ ]*:[ ]*(?P<start1>[\\w_])" ++
        "|" ++
        "[ ]+(?:::[ ]*)?(?P<start2>[\\w_])" ++
        ")?", true },
    .{ "INCLUDE", "[ ]*INCLUDE[ :]*[\\'\\\"]([^\\'\\\"]*)", true },
    .{ "CONTAINS", "[ ]*(CONTAINS)[ ]*$", true },
    .{ "IMPLICIT", "[ ]*IMPLICIT[ ]+([a-z]*)", true },
    .{ "SUB_MOD", "[ ]*(?!<[,\\()][ ]*)\\b(PURE|IMPURE|ELEMENTAL|RECURSIVE|NON_RECURSIVE|SIMPLE)\\b(?![,\\)][ ]*)", true },
    .{ "SUB", "[ ]*SUBROUTINE[ ]+([\\w$]+)", true },
    .{ "END_SUB", "SUBROUTINE", true },
    .{ "FUN", "[ ]*FUNCTION[ ]+([\\w$]+)", true },
    .{ "RESULT", "RESULT[ ]*\\(([\\w$]*)\\)", true },
    .{ "END_FUN", "FUNCTION", true },
    .{ "MOD", "[ ]*MODULE[ ]+([\\w$]+)", true },
    .{ "END_MOD", "MODULE", true },
    .{ "SUBMOD", "[ ]*SUBMODULE[ ]*\\(", true },
    .{ "END_SMOD", "SUBMODULE", true },
    .{ "END_PRO", "(MODULE)?[ ]*PROCEDURE", true },
    // the keyword is the whole statement: not the start of a longer name, nor
    // the name of a construct (#532, #292)
    // (CRITICAL with a sync-stat list too, `critical (stat=st)`: #722)
    .{ "BLOCK", "[ ]*([a-z_]\\w*[ ]*:[ ]*)?(?:BLOCK|CRITICAL(?:[ ]*\\([ ]*(?:STAT|ERRMSG)[ ]*=.*\\))?)[ ]*(?:!.*)?$", true },
    .{ "END_BLOCK", "BLOCK|CRITICAL", true },
    // CHANGE TEAM, a construct ended by END TEAM (#720)
    .{ "CHANGE_TEAM", "[ ]*(?:[a-z_]\\w*[ ]*:[ ]*)?CHANGE[ ]*TEAM[ ]*\\(", true },
    .{ "END_TEAM", "TEAM", true },
    // BLOCK DATA is a program unit of its own (#264, #470)
    .{ "BLOCK_DATA", "[ ]*BLOCK[ ]*DATA(?:[ ]+([a-z_]\\w*))?[ ]*(?:!.*)?$", true },
    .{ "END_BLOCK_DATA", "BLOCK[ ]*DATA", true },
    .{ "DO", "[ ]*(?:[a-z_]\\w*[ ]*:[ ]*)?DO([ ]+[0-9]*|$)", true },
    .{ "END_DO", "DO", true },
    .{ "WHERE", "[ ]*(?:[a-z_]\\w*[ ]*:[ ]*)?WHERE[ ]*\\(", true },
    .{ "END_WHERE", "WHERE", true },
    .{ "IF", "[ ]*(?:[a-z_]\\w*[ ]*:[ ]*)?IF[ ]*\\(", true },
    .{ "THEN", "\\)[ ]*THEN$", true },
    .{ "END_IF", "IF", true },
    .{ "ASSOCIATE", "[ ]*(?:[a-z_]\\w*[ ]*:[ ]*)?ASSOCIATE[ ]*\\(", true },
    .{ "END_ASSOCIATE", "ASSOCIATE", true },
    .{ "END_FIXED", "[ ]*([0-9]*)[ ]*CONTINUE", true },
    .{ "SELECT", "[ ]*(?:[a-z_]\\w*[ ]*:[ ]*)?SELECT[ ]*(CASE|TYPE|RANK)[ ]*\\(([\\w=> ]*)", true },
    .{ "SELECT_TYPE", "[ ]*(TYPE|CLASS)[ ]+IS[ ]*\\(([\\w ]*)", true },
    .{ "SELECT_DEFAULT", "[ ]*CLASS[ ]+DEFAULT", true },
    // a case of SELECT RANK, `rank (1)`, `rank (*)`, `rank default` (not
    // an assignment to an element of an array named rank)
    // (`=` only in a rank's keyword arguments, not in the assignment
    // `rank(1) = 2`, #763)
    .{ "SELECT_RANK", "[ ]*RANK[ ]*(?:\\([^=]*\\)|DEFAULT)[ ]*(?:!.*)?$", true },
    .{ "END_SELECT", "SELECT", true },
    .{ "PROG", "[ ]*PROGRAM[ ]+([\\w$]+)", true },
    .{ "END_PROG", "PROGRAM", true },
    .{ "INT", "[ ]*(ABSTRACT)?[ ]*INTERFACE[ ]*([\\w$]*)", true },
    .{ "END_INT", "INTERFACE", true },
    .{ "END_WORD", "[ ]*END[ ]*(DO|WHERE|IF|BLOCK[ ]*DATA|BLOCK|CRITICAL|ASSOCIATE|SELECT" ++
        "|TYPE|STRUCTURE|ENUM|MODULE|SUBMODULE|PROGRAM|INTERFACE" ++
        "|SUBROUTINE|FUNCTION|PROCEDURE|FORALL|TEAM)?([ ]+(?![^\\w$])|$|(?<=TEAM)[ ]*\\()", true },
    .{ "TYPE_DEF", "[ ]*(TYPE)[, :]+", true },
    .{ "EXTENDS", "EXTENDS[ ]*\\([ ]*(\\w*)[ ]*\\)", true },
    .{ "GENERIC_PRO", "[ ]*(GENERIC)[, ]*(PRIVATE|PUBLIC)?[ ]*::[ ]*[a-z]", true },
    .{ "GEN_ASSIGN", "(ASSIGNMENT|OPERATOR)\\(", true },
    .{ "END_TYPED", "TYPE", true },
    // DEC structures (fortls #171): `STRUCTURE /name/ [fields]`, `RECORD
    // /name/ vars`, and the UNION and MAP blocks inside a structure
    .{ "STRUCTURE_DEF", "[ ]*STRUCTURE[ ]*(?:/[ ]*(\\w+)[ ]*/)?[ ]*([\\w, ]*)$", true },
    .{ "END_STRUCTURED", "STRUCTURE", true },
    .{ "RECORD_STMT", "[ ]*RECORD[ ]*/[ ]*(\\w+)[ ]*/[ ]*(.*)$", true },
    .{ "DEC_UNION_MAP", "[ ]*(END[ ]*)?(UNION|MAP)[ ]*$", true },
    .{ "ENUM_DEF", "[ ]*ENUM[, ]+", true },
    .{ "END_ENUMD", "ENUM", true },
    .{ "VAR", "[ ]*(INTEGER|REAL|DOUBLE[ ]*PRECISION|COMPLEX" ++
        "|DOUBLE[ ]*COMPLEX|CHARACTER|LOGICAL|PROCEDURE" ++
        "|EXTERNAL|TYPEOF|CLASSOF|CLASS|TYPE|BYTE|UNSIGNED)", true },
    // `()`: PROCEDURE() of no interface; `((4))`: a kind in parentheses
    .{ "KIND_SPEC", "[ ]*([*]?\\([ ]*[\\w*:(]|\\([ ]*\\)|\\*[ ]*[0-9:]*)", true },
    // CUDA Fortran's data attributes too, which hover does not show (#715)
    .{ "KEYWORD_LIST", "[ ]*,[ ]*(PUBLIC|PRIVATE|ALLOCATABLE|" ++
        "POINTER|TARGET|DIMENSION[ ]*\\(|RANK[ ]*\\(|" ++
        "OPTIONAL|INTENT[ ]*\\([ ]*(?:IN|OUT|IN[ ]*OUT)[ ]*\\)|DEFERRED|NOPASS|NON_OVERRIDABLE|" ++
        "PASS[ ]*\\([ ]*\\w*[ ]*\\)|PASS\\b|BIND[ ]*\\(|SAVE|PARAMETER|EXTERNAL|" ++
        "CONTIGUOUS|VOLATILE|ASYNCHRONOUS|PROTECTED|VALUE|AUTOMATIC|STATIC|CODIMENSION[ ]*\\[|" ++
        "DEVICE|MANAGED|CONSTANT|SHARED|PINNED|TEXTURE|UNIFIED)", true },
    .{ "PARAMETER_VAL", "\\w*[\\s\\&]*=(([\\s\\&]*[\\w\\.\\-\\+\\*\\/\\'\\\"])*)", true },
    // `extends ( base )` and `bind(c)` too (#964)
    .{ "TATTR_LIST", "[ ]*,[ ]*(PUBLIC|PRIVATE|ABSTRACT|EXTENDS[ ]*\\([ ]*\\w*[ ]*\\)|BIND[ ]*\\([ ]*C[ ]*\\))", true },
    .{ "VIS", "[ ]*\\b(PUBLIC|PRIVATE)\\b", true },
    .{ "WORD", "\\$*[a-z_][\\w\\$]*", true },
    .{ "NUMBER", "[\\+\\-]?(\\b\\d+\\.?\\d*|\\.\\d+)(_\\w+|d[\\+\\-]?\\d+|e[\\+\\-]?\\d+(_\\w+)?)?(?!\\w)", true },
    .{ "LOGICAL", ".true.|.false.", true },
    .{ "SUB_PAREN", "\\([\\w$, ]*\\)", true },
    .{ "SQ_STRING", "\\'[^\\']*\\'", true },
    .{ "DQ_STRING", "\\\"[^\\\"]*\\\"", true },
    // a preprocessor `#include "file"` or `#include <file>`, and its file name
    .{ "INCLUDE_DIRECTIVE", "[ \t]*#[ \t]*include[ \t]*[\"<]([^\">]+)[\">]", true },
    // the PARAMETER statement: `PARAMETER (name = value, ...)`
    .{ "PARAMETER_STMT", "[ ]*PARAMETER[ ]*\\((.*)\\)[ ]*$", true },
    .{ "NON_DEF", "[ ]*(CALL[ ]+[a-z_]|[a-z_][\\w%]*[ ]*=)", true },
    .{ "FIXED_COMMENT", "([!cd*]|[ ]{1,4}!|[ ]{6,}!)", true },
    .{ "FIXED_DOC", "(?:[!cd\\*]|[ ]{1,4}!|[ ]{6,}!)([<>!])", true },
    .{ "FREE_COMMENT", "([ ]*!)", false },
    .{ "FREE_DOC", "[ ]*!([<>!])", false },
    .{ "DEFINED", "defined[ \t]*\\(?[ \t]*([a-z_]\\w*)[ \t]*\\)?", true },
    // `#if(` and `#if!` too (#961)
    .{ "PP_REGEX", "[ \t]*#[ \t]*(ifdef|ifndef|if\\b|elif\\b|else|endif)", true },
    .{ "PP_DEF", "[ \t]*#[ \t]*(define|undef|undefined)[ \t]*(\\w+)(\\([ \t]*([ \t\\w,]*?)[ \t]*\\))?", true },
    .{ "PP_DEF_TEST", "(![ \t]*)?defined[ \t]*\\([ \t]*(\\w*)[ \t]*\\)$", true },
    .{ "PP_INCLUDE", "[ \t]*#[ \t]*include[ \t]*([\\\"<>\\w\\./\\\\-]*)", true },
    .{ "CALL", "[ ]*CALL[ ]+[\\w%]*$", true },
    .{ "INT_STMNT", "^[ ]*[a-z]*$", true },
    .{ "TYPE_STMNT", "[ ]*(TYPE|CLASS)[ ]*(IS)?[ ]*$", true },
    .{ "PROCEDURE_STMNT", "[ ]*(PROCEDURE)[ ]*$", true },
    .{ "PRO_LINK", "[ ]*(MODULE[ ]*PROCEDURE )", true },
    .{ "SCOPE_DEF", "[ ]*(MODULE|PROGRAM|SUBROUTINE|FUNCTION|INTERFACE)[ ]+", true },
    .{ "END", "[ ]*(END)(" ++
        " |MODULE|PROGRAM|SUBROUTINE|FUNCTION|PROCEDURE|TYPE|DO|IF|SELECT)?", true },
    .{ "CLASS_VAR", "(TYPE|CLASS)[ ]*\\(", true },
    .{ "DEF_KIND", "(\\w*)[ ]*\\((?:KIND|LEN)?[ =]*(\\w*)", true },
    .{ "OBJBREAK", "[\\/\\-(.,+*<>=: ]", true },
    // Patterns used inline elsewhere in fortls
    .{ "END_PROGRAM_NONE", "[ ]*END[ ]*PROGRAM", true },
    .{ "TYPE_DEF_CTX", "[ ]*(TYPE|CLASS)[ ]*\\([a-z0-9_ ]*$", true },
    .{ "IMP_DIM", "[ ]*\\w+[ ]*(\\()", true },
    .{ "IMP_CHAR", "(\\w+)[ ]*\\*[ ]*(\\d+|\\()", true },
    .{ "LEADING_COMMA", "^[, ]*", false },
    .{ "DOC_PARAM", "[@\\\\]param(?:[\\[\\(]\\s*[\\w,]+\\s*[\\]\\)])?\\s+(.*?)\\s+", false },
    .{ "SPLITLINES", "\\n|\\r\\n?", false },
    .{ "PAREN_CONTENT", "\\(.*\\)", false },
};

fn makeStruct() type {
    var names: [defs.len][]const u8 = undefined;
    var types: [defs.len]type = undefined;
    var attrs: [defs.len]std.lang.Type.Struct.FieldAttributes = undefined;
    for (defs, 0..) |d, i| {
        names[i] = d[0];
        types[i] = Regex;
        attrs[i] = .{};
    }
    return @Struct(.auto, null, &names, &types, &attrs);
}

pub const Patterns = makeStruct();

var storage: Patterns = undefined;
var initialized = std.atomic.Value(bool).init(false);

/// Compiled pattern table. Thread-safe after the first call to `init`.
pub fn get() *const Patterns {
    std.debug.assert(initialized.load(.acquire));
    return &storage;
}

/// Compile all patterns. Idempotent.
pub fn init() void {
    if (initialized.load(.acquire)) return;
    const a = std.heap.page_allocator;
    inline for (defs) |d| {
        @field(storage, d[0]) = Regex.compile(a, d[1], .{ .ignore_case = d[2] }) catch |e| {
            std.debug.panic("failed to compile pattern {s}: {s}", .{ d[0], @errorName(e) });
        };
    }
    initialized.store(true, .release);
}

/// Port of `create_src_file_exts_regex`: build a regex matching the default
/// Fortran file extensions (suffixes.zig) plus `input_exts` (already escaped
/// regex snippets).
pub fn createSrcFileExtsRegex(a: std.mem.Allocator, input_exts: []const []const u8) !Regex {
    const default = suffixes.pattern;
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(a);
    try buf.appendSlice(a, "((");
    try buf.appendSlice(a, default);
    for (input_exts) |ext| {
        try buf.appendSlice(a, "$)|(");
        try buf.appendSlice(a, ext);
    }
    try buf.appendSlice(a, "$))");
    return Regex.compile(a, buf.items, .{}) catch {
        return Regex.compile(a, "(" ++ default ++ "$)", .{});
    };
}

/// Port of `create_src_file_exts_str`: like `createSrcFileExtsRegex` but the
/// extensions are escaped first.
pub fn createSrcFileExtsStr(a: std.mem.Allocator, input_exts: []const []const u8) !Regex {
    var escaped: std.ArrayList([]const u8) = .empty;
    defer {
        for (escaped.items) |e| a.free(e);
        escaped.deinit(a);
    }
    for (input_exts) |ext| try escaped.append(a, try regex.escape(a, ext));
    return createSrcFileExtsRegex(a, escaped.items);
}

test "patterns compile" {
    init();
    const R = get();
    try std.testing.expect(R.USE.match("use foo, only: bar") != null);
    try std.testing.expect(R.END_WORD.match("end subroutine foo") != null);
}

test "src file exts regex" {
    const a = std.testing.allocator;
    const exts = [_][]const u8{ "\\.fypp", "\\.inc" };
    var re = try createSrcFileExtsRegex(a, &exts);
    defer re.deinit();
    try std.testing.expect(re.search("test.fypp") != null);
    try std.testing.expect(re.search("test.inc") != null);
    try std.testing.expect(re.search("test.F90") != null);
    try std.testing.expect(re.search("kernels.cuf") != null);
    try std.testing.expect(re.search("test.c") == null);
    // and in either case (#250)
    for ([_][]const u8{ "f", "f77", "for", "ftn", "fpp", "f90", "f95", "f03", "f05", "f08", "f18", "f23", "cuf", "pf", "fypp" }) |ext| {
        var lower: [8]u8 = undefined;
        var upper: [8]u8 = undefined;
        try std.testing.expect(re.search(try std.mem.print(&lower, "x.{s}", .{ext})) != null);
        try std.testing.expect(re.search(std.ascii.upperString(&upper, try std.mem.print(&lower, "x.{s}", .{ext}))) != null);
    }
    for ([_][]const u8{ "x.f2", "x.ft", "x.f233", "x.F233", "x.pff", "x.fyp", "x.f90.bak" }) |name| try std.testing.expect(re.search(name) == null);

    const bad = [_][]const u8{"*.inc"};
    var re2 = try createSrcFileExtsRegex(a, &bad);
    defer re2.deinit();
    try std.testing.expect(re2.search("test.inc") == null);
}

test "the prefilter never rejects a line that matches" {
    try valgrind.skip();
    init();
    const words = [_][]const u8{
        "subroutine", "end", "module", "program", "integer",  "real",     "type",     "class", "use",       "only",
        "interface",  "if",  "do",     "call",    "function", "contains", "implicit", "none",  "parameter", "block",
        "foo",        "x",   "(",      ")",       ",",        "::",       "=",        "=>",    "!",         "!>",
        "&",          "#",   "'",      "\"",      "1",        "10",       "*",        "%",     ":",
    };
    var prng = std.Random.DefaultPrng.init(0xf17e);
    const rng = prng.random();
    var buf: [200]u8 = undefined;
    for (0..3000) |_| {
        var len: usize = 0;
        const lead = rng.uintAtMost(usize, 8);
        @memset(buf[0..lead], ' ');
        len = lead;
        const n_words = rng.uintAtMost(usize, 7);
        for (0..n_words) |_| {
            const w = words[rng.uintLessThan(usize, words.len)];
            const sp: usize = rng.uintAtMost(usize, 2);
            if (len + w.len + sp > buf.len) break;
            @memset(buf[len .. len + sp], ' ');
            len += sp;
            for (w, 0..) |c, i| buf[len + i] = if (rng.boolean()) std.ascii.toUpper(c) else c;
            len += w.len;
        }
        const line = buf[0..len];
        inline for (defs) |d| {
            const re = &@field(storage, d[0]);
            const want = re.matchAtUnfiltered(line, 0);
            const got = re.match(line);
            try std.testing.expectEqual(want != null, got != null);
            if (want) |w| try std.testing.expectEqual(w.start(0), got.?.start(0));
            // search: the first position where the unfiltered pattern matches
            var first: ?usize = null;
            var i: usize = 0;
            while (i <= line.len) : (i += 1) {
                if (re.matchAtUnfiltered(line, i) != null) {
                    first = i;
                    break;
                }
            }
            const found = re.search(line);
            try std.testing.expectEqual(first != null, found != null);
            if (first) |f| try std.testing.expectEqual(f, found.?.start(0));
        }
    }
}
