//! bindgen: writes the C header and the bindings of ztcl from the model
//! of its API (`src/api/ztcl.zig`), with Handlebars templates (ztcl#1924).
//!
//! The model goes to JSON with `std.json`. An interpreter of ztcl with no
//! capability parses it with `ztcl::json parse` and renders each template
//! of `tools/bindgen/templates/` with it through the native renderer of
//! `ztcl::template`; this program reads and writes the files. The map of
//! a type of the model to a type of each language is the table
//! `tools/bindgen/types.tsv`, read by the helper `type`. The helpers
//! name a function in each language and write a doc text as comment
//! lines.
//!
//! The files are not in git (ztcl#2365). `zig build embed` runs it with
//! `-out DIR` and installs the header as `zig-out/include/ztcl.h`.
//! `zig build bindgen` writes the files into the tree, for the tests of
//! the bindings and for the tag of a release (`tools/release/tag.tcl`),
//! which has the Go and Rust files so that `go get` finds them. Each run
//! also writes `zig-out/api/ztcl.json`, the model for other tools.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const ztcl = @import("ztcl");
const model = ztcl.api;

pub const std_options: std.Options = .{ .signal_stack_size = ztcl.sys.signal_stack_size };

/// Each template and the file that it writes, from the root of the tree.
const outputs = [_]struct { []const u8, []const u8 }{
    .{ "tools/bindgen/templates/c/ztcl.h.hbs", "include/ztcl.h" },
    .{ "tools/bindgen/templates/go/ztcl.go.hbs", "bindings/go/ztcl/ztcl.go" },
    .{ "tools/bindgen/templates/rust/lib.rs.hbs", "bindings/rust/ztcl/src/lib.rs" },
};

/// The partials of the templates: each one by its name.
const partials = [_]struct { []const u8, []const u8 }{
    .{ "gomethod", "tools/bindgen/templates/go/gomethod.hbs" },
    .{ "goargs", "tools/bindgen/templates/go/goargs.hbs" },
    .{ "rsargs", "tools/bindgen/templates/rust/rsargs.hbs" },
    .{ "rsffi", "tools/bindgen/templates/rust/rsffi.hbs" },
};

/// The helpers of the templates, in Tcl:
/// - `type LANG T`: the type of the model T in LANG, from types.tsv.
/// - `fname LANG NAME`: the name of the function NAME in LANG.
/// - `camel NAME`: set_root to setRoot, for the fields of Go.
/// - `comment LANG PREFIX TEXT`: TEXT, with `{name}` as `fname`, in
///   lines of at most 76 characters that start with PREFIX.
/// - `ccomment TEXT ...`: the texts as one C comment.
/// - `cdecl T NAME`: the C type T and NAME, as in a declaration.
/// - `codes LANG FAILS`: the sentence of the error codes of a function.
/// - `lennote KIND`: the sentence of the length of a text in C.
/// - `has PARAMS T`: whether a parameter has the type T.
/// - `lead NAME TEXT`: a doc text that starts with the name, for Go.
const helpers =
    \\package require ztcl::template
    \\package require ztcl::json
    \\set types {}
    \\set cols {}
    \\foreach line [split $typesTsv \n] {
    \\    if {$line eq "" || [string match #* $line]} continue
    \\    set f [split $line \t]
    \\    if {$cols eq ""} {set cols [lrange $f 1 end]; continue}
    \\    foreach c $cols v [lrange $f 1 end] {dict set types $c [lindex $f 0] [expr {$v eq "-" ? "" : $v}]}
    \\}
    \\proc type {lang t} {dict get $::types $lang $t}
    \\proc camel {name} {
    \\    set out ""
    \\    foreach w [split $name _] {append out [string toupper $w 0 0]}
    \\    string tolower $out 0 0
    \\}
    \\proc fname {lang name} {
    \\    switch $lang {
    \\        c {return ztcl_$name}
    \\        go {return [string toupper [camel $name] 0 0]}
    \\        rust {return "`$name`"}
    \\    }
    \\}
    \\proc comment {lang prefix text} {
    \\    set text [regsub -all {\{([a-z_]+)\}} $text {[fname $lang \1]}]
    \\    set text [subst -nobackslashes -novariables $text]
    \\    set lines {}
    \\    set line ""
    \\    foreach w [regexp -all -inline {\S+} $text] {
    \\        if {$line ne "" && [string length "$prefix$line $w"] > 76} {
    \\            lappend lines [string trimright $prefix$line]
    \\            set line $w
    \\        } elseif {$line eq ""} {set line $w} else {append line " " $w}
    \\    }
    \\    if {$line ne ""} {lappend lines $prefix$line}
    \\    join $lines \n
    \\}
    \\proc codes {lang fails} {
    \\    if {![llength $fails]} {return ""}
    \\    set parts {}
    \\    foreach f $fails {
    \\        set t [dict get $f text]
    \\        if {[dict get $f arg] ne ""} {append t " " [dict get $f arg]}
    \\        if {[dict get $f result]} {append t ", with its message in {result}"}
    \\        lappend parts "[dict get $f code], $t"
    \\    }
    \\    return "Gives 0 or an error code: [join $parts {; }]."
    \\}
    \\proc cdecl {t name} {
    \\    set c [type c $t]
    \\    expr {[string index $c end] eq "*" ? "$c$name" : "$c $name"}
    \\}
    \\proc ccomment {args} {
    \\    set lines [split [comment c " * " [join [lmap a $args {if {$a eq ""} continue; set a}] " "]] \n]
    \\    set lines [lreplace $lines 0 0 "/*[string range [lindex $lines 0] 2 end]"]
    \\    if {[llength $lines] == 1} {return "[lindex $lines 0] */"}
    \\    return "[join $lines \n] */"
    \\}
    \\proc has {params t} {expr {[lsearch -exact [lmap p $params {dict get $p type}] $t] >= 0}}
    \\proc lead {name text} {return "$name [string tolower $text 0 0]"}
    \\proc lennote {kind} {expr {$kind eq "text" ? "len gets its length when it is not null." : ""}}
    \\foreach h {type fname camel comment codes cdecl ccomment lead has lennote} {ztcl::template helper $h $h}
    \\set model [ztcl::json parse $modelJson]
;

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const io = init.io;
    const cwd = std.Io.Dir.cwd();
    const args = try init.minimal.args.toSlice(a);
    var out_dir: []const u8 = ".";
    var json_path: []const u8 = "zig-out/api/ztcl.json";
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "-out") and i + 1 < args.len) {
            i += 1;
            out_dir = args[i];
        } else if (std.mem.eql(u8, args[i], "-json") and i + 1 < args.len) {
            i += 1;
            json_path = args[i];
        } else {
            std.debug.print("usage: bindgen ?-out DIR? ?-json FILE?\n", .{});
            std.process.exit(2);
        }
    }

    const json = try std.json.Stringify.valueAlloc(a, .{ .name = model.name, .doc = model.doc, .fns = model.fns }, .{ .whitespace = .indent_2 });
    if (std.fs.path.dirname(json_path)) |d| try cwd.createDirPath(io, d);
    try cwd.writeFile(io, .{ .sub_path = json_path, .data = json });

    var it: ztcl.Interp = undefined;
    try it.init(gpa);
    defer it.deinit();
    try it.setVar("modelJson", .{ .str = json });
    try it.setVar("typesTsv", .{ .str = try cwd.readFileAlloc(io, "tools/bindgen/types.tsv", a, .limited(1 << 20)) });
    _ = try evalOrDie(&it, helpers);

    for (partials) |p| {
        try it.setVar("tpl", .{ .str = try cwd.readFileAlloc(io, p[1], a, .limited(1 << 20)) });
        try it.setVar("tname", .{ .str = p[0] });
        _ = try evalOrDie(&it, "ztcl::template partial $tname $tpl");
    }

    for (outputs) |o| {
        const tpl, const rel = o;
        try it.setVar("tpl", .{ .str = try cwd.readFileAlloc(io, tpl, a, .limited(1 << 20)) });
        const text = try evalOrDie(&it, "ztcl::template render $tpl $model");
        const out = try std.fs.path.join(a, &.{ out_dir, rel });
        if (std.fs.path.dirname(out)) |d| try cwd.createDirPath(io, d);
        try cwd.writeFile(io, .{ .sub_path = out, .data = text });
        if (std.mem.eql(u8, out_dir, ".")) std.debug.print("wrote {s}\n", .{out});
    }
}

fn evalOrDie(it: *ztcl.Interp, script: []const u8) ![]const u8 {
    const v = it.eval(script) catch |e| {
        const msg = if (e == error.TclError) try it.str(it.result) else @errorName(e);
        std.debug.print("bindgen: {s}\n", .{msg});
        std.process.exit(1);
    };
    return it.str(v);
}
