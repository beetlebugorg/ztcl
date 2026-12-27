//! The languages of `ztcl::highlight`: one table for each, for the
//! scanners of `scan.zig`, and the search of a language by a file name,
//! a `#!` line, or a word.
//!
//! The words come from the reference of each language
//! (`docs/references/highlight.md`).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const scan = @import("scan.zig");
const Lang = scan.Lang;
const Class = scan.Class;
const Str = scan.Str;

const Words = std.StaticStringMap(Class);

/// The map of the words of three classes, each a text with blanks
/// between the words.
fn words(comptime keywords: []const u8, comptime types: []const u8, comptime builtins: []const u8) Words {
    @setEvalBranchQuota(200_000);
    comptime {
        var list: []const struct { []const u8, Class } = &.{};
        for ([_][]const u8{ keywords, types, builtins }, [_]Class{ .keyword, .type, .builtin }) |text, class| {
            var it = std.mem.tokenizeAny(u8, text, " \n");
            while (it.next()) |w| list = list ++ .{.{ w, class }};
        }
        return .initComptime(list);
    }
}

const double: Str = .{ .open = "\"", .close = "\"" };
const single: Str = .{ .open = "'", .close = "'" };
const slashes = [_][]const u8{"//"};
const hash_mark = [_][]const u8{"#"};
const stars = [2][]const u8{ "/*", "*/" };

const c_words = "auto break case const continue default do else enum extern for goto if inline register restrict return sizeof static struct switch typedef typeof union volatile while _Alignas _Alignof _Atomic _Generic _Noreturn _Static_assert _Thread_local alignas alignof static_assert thread_local constexpr";
const c_types = "bool char double float int long short signed unsigned void wchar_t _Bool _Complex FILE";
const c_builtins = "NULL true false nullptr";

const js_words = "as async await break case catch class const continue debugger default delete do else export extends finally for from function get if import in instanceof let new of return set static super switch this throw try typeof var void while with yield";
const js_builtins = "true false null undefined NaN Infinity console globalThis window document module require process";
const js_strings = [_]Str{ double, single, .{ .open = "`", .close = "`", .multiline = true } };

pub const table = [_]Lang{
    .{
        .name = "tcl",
        .exts = &.{ "tcl", "tm", "tk", "exp" },
        .programs = &.{ "tclsh", "wish", "expect", "ztcl", "ztk" },
        .scan = scan.tclCode,
        .words = words(
            \\apply break catch continue coroutine else elseif error eval exit expr finally for foreach
            \\global if lmap namespace on oo::class oo::define oo::objdefine package proc return source
            \\switch tailcall then throw trap try uplevel upvar variable while yield yieldto
        , "",
            \\after append array binary cd chan clock close concat const dict encoding eof exec fblocked
            \\fconfigure fcopy file fileevent flush format gets glob history incr info interp join lappend
            \\lassign ledit lindex linsert list llength load lpop lrange lremove lrepeat lreplace lreverse
            \\lsearch lseq lset lsort open pid puts pwd read regexp regsub rename scan seek set socket split
            \\string subst tell time timerate trace unload unset update vwait zipfs zlib
        ),
    },
    .{
        .name = "c",
        .exts = &.{ "c", "h" },
        .words = words(c_words, c_types, c_builtins),
        .line_comments = &slashes,
        .block_comment = stars,
        .strings = &.{ double, single },
        .hash = .keyword,
        .t_suffix = true,
    },
    .{
        .name = "cpp",
        .exts = &.{ "cc", "cpp", "cxx", "c++", "hh", "hpp", "hxx", "ino" },
        .words = words(c_words ++
            \\ and asm catch class co_await co_return co_yield concept consteval constinit const_cast
            \\ decltype delete dynamic_cast explicit export final friend import module mutable namespace new
            \\ noexcept not operator or override private protected public reinterpret_cast requires
            \\ static_cast template this throw try typeid typename using virtual
        , c_types ++ " char8_t char16_t char32_t", c_builtins),
        .line_comments = &slashes,
        .block_comment = stars,
        .strings = &.{ double, single },
        .raw = .cpp,
        .hash = .keyword,
        .t_suffix = true,
        .caps = true,
    },
    .{
        .name = "zig",
        .exts = &.{ "zig", "zon" },
        .words = words(
            \\addrspace align allowzero and anyframe asm break callconv catch comptime const continue defer
            \\else enum errdefer error export extern fn for if inline linksection noalias noinline nosuspend
            \\opaque or orelse packed pub resume return struct suspend switch test threadlocal try union
            \\unreachable var volatile while
        ,
            \\anyerror anyopaque anytype bool c_char c_int c_long c_longdouble c_longlong c_short c_uint
            \\c_ulong c_ulonglong c_ushort comptime_float comptime_int f128 f16 f32 f64 f80 i128 i16 i32 i64
            \\i8 isize noreturn type u1 u128 u16 u2 u21 u3 u32 u4 u5 u6 u64 u7 u8 usize void
        , "true false null undefined"),
        .line_comments = &slashes,
        .strings = &.{ .{ .open = "\\\\", .close = "\n", .escape = false }, double, single },
        .at = .builtin,
        .caps = true,
    },
    .{
        .name = "go",
        .exts = &.{"go"},
        .words = words(
            \\break case chan const continue default defer else fallthrough for func go goto if import
            \\interface map package range return select struct switch type var
        ,
            \\any bool byte comparable complex128 complex64 error float32 float64 int int16 int32 int64 int8
            \\rune string uint uint16 uint32 uint64 uint8 uintptr
        ,
            \\append cap clear close complex copy delete false imag iota len make max min new nil panic
            \\print println real recover true
        ),
        .line_comments = &slashes,
        .block_comment = stars,
        .strings = &.{ double, single, .{ .open = "`", .close = "`", .escape = false, .multiline = true } },
        .caps = true,
    },
    .{
        .name = "rust",
        .exts = &.{"rs"},
        .words = words(
            \\as async await break const continue crate dyn else enum extern fn for if impl in let loop match
            \\mod move mut pub ref return self static struct super trait type union unsafe use where while
        ,
            \\Self bool char f32 f64 i128 i16 i32 i64 i8 isize str u128 u16 u32 u64 u8 usize
        , "true false None Some Ok Err"),
        .line_comments = &slashes,
        .block_comment = stars,
        .nested_comments = true,
        .strings = &.{.{ .open = "\"", .close = "\"", .multiline = true }},
        .prefixes = "bc",
        .raw = .rust,
        .lifetimes = true,
        .caps = true,
    },
    .{
        .name = "python",
        .exts = &.{ "py", "pyi", "pyw" },
        .programs = &.{ "python", "pypy" },
        .words = words(
            \\and as assert async await break case class continue def del elif else except finally for from
            \\global if import in is lambda match nonlocal not or pass raise return try while with yield
        , "bool bytearray bytes complex dict float frozenset int list object set str tuple type",
            \\False None True abs all any chr dir enumerate filter getattr hasattr hash id input isinstance
            \\issubclass iter len map max min next open ord print range repr reversed round self setattr
            \\sorted sum super vars zip
        ),
        .line_comments = &hash_mark,
        .strings = &.{
            .{ .open = "\"\"\"", .close = "\"\"\"", .multiline = true },
            .{ .open = "'''", .close = "'''", .multiline = true },
            double,
            single,
        },
        .prefixes = "rRbBuUfFtT",
        .at = .builtin,
        .caps = true,
    },
    .{
        .name = "javascript",
        .exts = &.{ "js", "mjs", "cjs", "jsx" },
        .programs = &.{ "node", "deno", "bun" },
        .words = words(js_words, "", js_builtins),
        .line_comments = &slashes,
        .block_comment = stars,
        .strings = &js_strings,
        .word_extra = "$",
        .at = .builtin,
        .caps = true,
        .regex = true,
    },
    .{
        .name = "typescript",
        .exts = &.{ "ts", "mts", "cts", "tsx" },
        .programs = &.{"ts-node"},
        .words = words(js_words ++ " abstract declare enum implements infer interface is keyof namespace override private protected public readonly satisfies type", "any bigint boolean never number object string symbol unknown", js_builtins),
        .line_comments = &slashes,
        .block_comment = stars,
        .strings = &js_strings,
        .word_extra = "$",
        .at = .builtin,
        .caps = true,
        .regex = true,
    },
    .{
        .name = "json",
        .exts = &.{ "json", "jsonc", "geojson", "webmanifest" },
        .words = words("", "", "true false null"),
        // JSON has no comments. The files of some editors do.
        .line_comments = &slashes,
        .block_comment = stars,
        .strings = &.{double},
        .operators = "-",
        .calls = false,
        .json_keys = true,
    },
    .{
        .name = "sh",
        .exts = &.{ "sh", "bash", "zsh", "ksh" },
        .programs = &.{ "sh", "bash", "zsh", "dash", "ksh", "ash" },
        .words = words("case do done elif else esac fi for function if in select then until while return break continue exit", "",
            \\alias bg cd command declare echo eval exec export false fg getopts hash jobs kill let local
            \\printf pwd read readonly set shift source test times trap true type typeset ulimit umask unalias
            \\unset wait
        ),
        .line_comments = &hash_mark,
        .comment_at_word = true,
        .strings = &.{ .{ .open = "\"", .close = "\"", .multiline = true, .dollar = true }, .{ .open = "'", .close = "'", .escape = false, .multiline = true } },
        .word_extra = "-",
        .operators = "=<>|&!",
        .dollar = true,
        .assign = true,
    },
    .{ .name = "markdown", .exts = &.{ "md", "markdown" }, .scan = scan.markdown },
    .{
        .name = "yaml",
        .exts = &.{ "yaml", "yml" },
        .scan = scan.yaml,
        .words = words("", "", "true false null yes no on off True False Null Yes No On Off TRUE FALSE NULL YES NO ON OFF ~"),
        .line_comments = &hash_mark,
        .comment_at_word = true,
        .strings = &.{ double, .{ .open = "'", .close = "'", .escape = false } },
        .operators = "",
        .calls = false,
        .json_keys = true,
    },
    .{
        .name = "toml",
        .exts = &.{"toml"},
        .words = words("", "", "true false inf nan"),
        .line_comments = &hash_mark,
        .strings = &.{
            .{ .open = "\"\"\"", .close = "\"\"\"", .multiline = true },
            .{ .open = "'''", .close = "'''", .escape = false, .multiline = true },
            double,
            .{ .open = "'", .close = "'", .escape = false },
        },
        .operators = "=",
        .calls = false,
        .toml_lines = true,
    },
    .{ .name = "diff", .exts = &.{ "diff", "patch" }, .scan = scan.diff },
    .{ .name = "html", .exts = &.{ "html", "htm", "xhtml", "xml", "svg" }, .scan = scan.html },
    .{ .name = "css", .exts = &.{"css"}, .scan = scan.css },
    .{
        .name = "sql",
        .exts = &.{"sql"},
        .words = words(
            \\add all alter and as asc begin between by cascade case check collate column commit conflict
            \\constraint create cross database default delete desc distinct do drop each else end escape
            \\except exists explain for foreign from full function grant group having if ignore in index
            \\inner insert intersect into is join key left like limit natural not nothing of offset on or
            \\order outer over partition pragma primary procedure recursive references rename replace
            \\returning revoke right rollback row rows savepoint select set table temp temporary then to
            \\transaction trigger union unique update using vacuum values view when where window with
        ,
            \\bigint binary bit blob boolean bytea char character date datetime decimal double float int
            \\integer interval json jsonb money numeric real serial smallint text time timestamp tinyint
            \\uuid varbinary varchar
        , "avg cast coalesce count false max min null nullif sum true"),
        .fold_case = true,
        .line_comments = &.{"--"},
        .block_comment = stars,
        // A doubled quote in a string is two strings side by side.
        .strings = &.{
            .{ .open = "'", .close = "'", .escape = false, .multiline = true },
            .{ .open = "\"", .close = "\"", .escape = false, .class = .variable },
            .{ .open = "`", .close = "`", .escape = false, .class = .variable },
        },
    },
    .{ .name = "text", .exts = &.{ "txt", "text" }, .scan = scan.text },
};

pub fn byName(name: []const u8) ?*const Lang {
    for (&table) |*l| if (std.mem.eql(u8, l.name, name)) return l;
    return null;
}

fn byExt(ext: []const u8) ?*const Lang {
    for (&table) |*l| for (l.exts) |e| {
        if (std.ascii.eqlIgnoreCase(e, ext)) return l;
    };
    return null;
}

/// The language of the word after the fence of a code block: a name, an
/// extension, or a program.
pub fn byWord(w: []const u8) ?*const Lang {
    return byName(w) orelse byExt(w) orelse byProgram(w);
}

fn byProgram(name: []const u8) ?*const Lang {
    // The version, such as `python3.14` and `tclsh9.1`.
    const base = std.mem.trimEnd(u8, name, "0123456789.");
    for (&table) |*l| for (l.programs) |p| {
        if (std.mem.eql(u8, p, base)) return l;
    };
    return null;
}

/// The language of a file, by its extension, then by its `#!` line. The
/// result is `text` when both are not known.
pub fn ofFile(name: []const u8, first: []const u8) *const Lang {
    const base = name[if (std.mem.findLastAny(u8, name, "/\\")) |i| i + 1 else 0..];
    if (std.mem.findScalarLast(u8, base, '.')) |i| if (byExt(base[i + 1 ..])) |l| return l;
    if (std.mem.startsWith(u8, first, "#!")) {
        const line = first[2 .. std.mem.findScalar(u8, first, '\n') orelse first.len];
        var it = std.mem.tokenizeAny(u8, line, " \t\r");
        while (it.next()) |w| {
            const program = w[if (std.mem.findScalarLast(u8, w, '/')) |i| i + 1 else 0..];
            // `env` has the program after its options and variables.
            if (std.mem.eql(u8, program, "env") or w[0] == '-' or std.mem.findScalar(u8, w, '=') != null) continue;
            if (byProgram(program)) |l| return l;
            break;
        }
    }
    return byName("text").?;
}
