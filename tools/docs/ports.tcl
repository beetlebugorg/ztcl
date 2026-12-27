# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The ports of the examples of the command reference to C, Zig, Go, Rust,
# and JavaScript (ztcl#2047). For each entry of docs/reference/, a port is a short
# program that runs the examples of the entry through the API of its
# language, as tools/refdoc.tcl check runs them in the `ztcl` program:
# one interpreter of Tcl 9.1 for each group of examples (the command and
# each subcommand), the setup of the entry first, then each example in
# order. A port prints the output of each example and then its result, or
# `error: MESSAGE`. The output of the four ports is the same, and it
# equals the results of the reference.
#
#   zig-out/bin/ztcl --allow interp,file,channels,exec --tclsh tools/docs/ports.tcl OUT
#
# OUT gets:
# - ports.json: for each entry, the code of each language, or `skip` with
#   the reason why the generator cannot write a port (a flag of the
#   `ztcl` program that the API of a language does not have); and
#   `one`: for the command and each subcommand, the code of each
#   language that runs one example, with "@CODE@" in the place of the
#   example, for the search of the site (docs/site/fm/ztcl.tcl);
# - all/main.c, all/main.zig, all/main.go, all/main.rs, all/main.mjs: one
#   program of each language with the code of every port, after a line
#   `== NAME`;
# - expected.txt: the output that each program of all/ must print, and
#   expected-js.txt the one of all/main.mjs;
# - skips.tsv: each entry with no port, and the reason, one to a line.
#   tools/docs/ports-pending.tcl compares it with the list of the entries
#   that wait for a port, tools/docs/ports-pending.tsv (ztcl#2049).
#
# tools/docs/ports-check.tcl builds and runs the programs of all/. The C
# API is include/ztcl.h, the Go binding bindings/go/ztcl, the Rust binding
# bindings/rust/ztcl, and the Zig API the module ztcl (docs/embedding.md).
# The flags `--allow NAME` become ztcl_allow, and `--root .` the root
# folder of the API (ztcl_set_root): the folder where the port runs.
#
# The JavaScript port runs on the module of npm, @beetlebug/ztcl
# (web/ztcl.mjs and ztcl.wasm), in Node.js. The WebAssembly build reaches
# nothing of the host, so an entry has a JavaScript port only when no
# group needs a capability or the root folder; ports.json has no key js
# for the others, until the binding of Node.js (ztcl#2073).

source [file join [file dirname [file dirname [info script]]] refdoc.tcl]

namespace eval ports {
    # The Tcl level of the ports: the shell of the pages runs 9.1.
    variable level 9.1
    # The commands that the WebAssembly build of the JavaScript port does
    # not have (docs/webassembly.md): the coroutines, and the modules that
    # the build leaves out. An entry that runs one has no JavaScript port.
    variable wasm_missing {coroutine yield yieldto coroinject coroprobe
        tcl::unsupported::corotype tcl::unsupported::inject ztcl::crypto ztcl::disasm ztcl::highlight
        ztcl::keys ztcl::pdf ztcl::probe ztcl::typeset}
}

# TEXT as a string literal of C, Zig, Go, and Rust: the four languages
# take the same escapes for these characters.
proc ports::lit {text} {
    set out "\""
    foreach ch [split $text ""] {
        switch -- $ch {
            "\\" { append out "\\\\" }
            "\"" { append out "\\\"" }
            "\n" { append out "\\n" }
            "\t" { append out "\\t" }
            "\r" { append out "\\r" }
            default {
                scan $ch %c code
                if {$code < 32 || $code == 127} {
                    append out [format "\\x%02x" $code]
                } else {
                    append out $ch
                }
            }
        }
    }
    return "$out\""
}

# The needs of FLAGS of the `ztcl` program: a list of 1 when they need the
# root folder `.`, and the names of the capabilities for ztcl_allow; an
# error when the API cannot give them. ztcl_allow gives file and channels
# as the flag --allow does: the files of the host with no root, and the
# channels stdin, stdout, and stderr.
proc ports::root {flags} {
    set root 0
    set caps {}
    set i 0
    while {$i < [llength $flags]} {
        set f [lindex $flags $i]
        set v [lindex $flags [incr i]]
        incr i
        switch -- $f {
            --allow {
                foreach c [split $v ,] {
                    switch -- $c {
                        sqlite { return -code error "needs a build with -Dmod-sqlite" }
                        launch { return -code error "needs the launcher of the ztcl program" }
                        default { if {$c ni $caps} { lappend caps $c } }
                    }
                }
            }
            --root {
                if {$v ne "."} { return -code error "needs --root $v" }
                set root 1
            }
            default { return -code error "needs the flag $f" }
        }
    }
    return [list $root $caps]
}

# The groups of the entry E for the ports: a list of dicts with the keys
# level, root, setup, scripts, and expected (the output of the group).
proc ports::groups {e} {
    variable level
    set out {}
    foreach g [refdoc::groups $e] {
        lassign $g where tcl flags items
        if {$tcl ne "" && $tcl ne $level} continue
        lassign [root $flags] root caps
        # A setup that reads a file of the repository, such as a font of
        # book/fonts, works only in the check of the repository.
        if {[string match *../* [refdoc::get $e setup]]} { return -code error "reads files of the repository" }
        set scripts {}
        set expected ""
        foreach item $items {
            lassign $item - kind x
            if {[dict exists $x tcl] && [dict get $x tcl] ne $level} continue
            lappend scripts [dict get $x code]
            if {$kind eq "example"} {
                if {[dict exists $x output]} { append expected [dict get $x output] }
                append expected [dict get $x result] \n
            } else {
                append expected "error: [dict get $x message]\n"
            }
        }
        if {![llength $scripts]} continue
        lappend out [dict create where $where level $level root $root caps [join $caps ,] setup [refdoc::get $e setup] scripts $scripts expected $expected]
    }
    if {![llength $out]} { return -code error "has no example of Tcl $level" }
    return $out
}

# --- The code of one group in each language. ---

# The helper that runs an example of the group G: runc with the channel
# stdout, which keeps a line with no newline in its buffer, as the page
# shows the output of each example before its result.
proc ports::runner {g} {
    expr {"channels" in [split [dict get $g caps] ,] ? "runc" : "run"}
}

proc ports::group_c {g} {
    set b "    \{\n        ztcl *h = ztcl_new();\n        ztcl_set_output(h, out, NULL);\n        ztcl_set_error_output(h, err, NULL);\n"
    append b "        ztcl_set_tcl_version(h, [lit [dict get $g level]], [string length [dict get $g level]]);\n"
    if {[dict get $g root]} { append b "        ztcl_set_root(h, \".\", 1);\n" }
    if {[set c [dict get $g caps]] ne ""} { append b "        ztcl_allow(h, [lit $c], [string length $c]);\n" }
    if {[set s [string trim [dict get $g setup]]] ne ""} { append b "        ztcl_eval(h, [lit $s], [string length [encoding convertto utf-8 $s]]);\n" }
    foreach s [dict get $g scripts] { append b "        [runner $g](h, [lit $s]);\n" }
    append b "        ztcl_delete(h);\n    \}\n"
}

proc ports::group_zig {g} {
    set b "    \{\n        const it = try gpa.create(ztcl.Interp);\n        defer gpa.destroy(it);\n        try it.init(gpa);\n        defer it.deinit();\n        it.output = .\{ .ctx = &out.interface, .write = write, .err = writeErr \};\n"
    append b "        try it.setTclVersion(ztcl.interp.TclVersion.parse([lit [dict get $g level]]).?);\n"
    if {[dict get $g root]} {
        append b "        try ztcl.fsroot.setRoot(it, \".\");\n        try it.allow(@backingInt(ztcl.interp.Capability.file) | @backingInt(ztcl.interp.Capability.channels));\n"
    }
    if {[set c [dict get $g caps]] ne ""} {
        if {[regexp {(^|,)(clock|event)(,|$)} $c]} {
            append b "        it.hosts.clock = .\{ .now = realNow \};\n        it.hosts.event = .\{ .now = awakeNow, .sleep = sleepMicros \};\n"
        }
        if {"random" in [split $c ,]} { append b "        it.hosts.random = .\{ .fill = entropy \};\n" }
        append b "        try it.allow(ztcl.interp.Capability.parse([lit $c]).?);\n"
        if {"channels" in [split $c ,]} { append b "        try ztcl.chan.useStdio(it);\n" }
        if {![dict get $g root] && [regexp {(^|,)(file|channels)(,|$)} $c]} { append b "        try ztcl.fsroot.setHost(it);\n" }
    }
    if {[set s [string trim [dict get $g setup]]] ne ""} { append b "        _ = it.eval([lit $s]) catch null;\n" }
    foreach s [dict get $g scripts] { append b "        try [runner $g](it, &out.interface, [lit $s]);\n" }
    append b "    \}\n"
}

proc ports::group_go {g} {
    set b "\t\{\n\t\tin, err := ztcl.New()\n\t\tif err != nil \{\n\t\t\tpanic(err)\n\t\t\}\n\t\tin.SetOutput(os.Stdout)\n\t\tin.SetErrorOutput(os.Stderr)\n"
    append b "\t\tin.SetTclVersion([lit [dict get $g level]])\n"
    if {[dict get $g root]} { append b "\t\tin.SetRoot(\".\")\n" }
    if {[set c [dict get $g caps]] ne ""} { append b "\t\tif err := in.Allow([lit $c]); err != nil \{\n\t\t\tpanic(err)\n\t\t\}\n" }
    if {[set s [string trim [dict get $g setup]]] ne ""} { append b "\t\tin.Eval([lit $s])\n" }
    foreach s [dict get $g scripts] { append b "\t\t[runner $g](in, [lit $s])\n" }
    append b "\t\tin.Close()\n\t\}\n"
}

# The code of the group G in JavaScript, or an error when the WebAssembly
# build cannot run it.
proc ports::group_js {g} {
    variable wasm_missing
    if {[dict get $g root] || [dict get $g caps] ne ""} { return -code error "needs the host" }
    foreach s [list [dict get $g setup] {*}[dict get $g scripts]] {
        set re {(?:^|[\s\[;])(}
        append re [join $wasm_missing |] {)(?:[\s\];]|$)}
        if {[regexp $re $s - cmd]} { return -code error "needs $cmd" }
    }
    set b "\{\n  const tcl = await Interp.create(\{ tcl: [lit [dict get $g level]] \});\n"
    if {[set s [string trim [dict get $g setup]]] ne ""} { append b "  tcl.eval([lit $s]);\n" }
    foreach s [dict get $g scripts] { append b "  run(tcl, [lit $s]);\n" }
    append b "  tcl.close();\n\}\n"
}

proc ports::group_rust {g} {
    set b "    \{\n        let mut it = ztcl::Interp::new().unwrap();\n        it.set_output(Some(Box::new(std::io::stdout())));\n        it.set_error_output(Some(Box::new(std::io::stderr())));\n"
    append b "        it.set_tcl_version([lit [dict get $g level]]).unwrap();\n"
    if {[dict get $g root]} { append b "        it.set_root(\".\").unwrap();\n" }
    if {[set c [dict get $g caps]] ne ""} { append b "        it.allow([lit $c]).unwrap();\n" }
    if {[set s [string trim [dict get $g setup]]] ne ""} { append b "        let _ = it.eval([lit $s]);\n" }
    foreach s [dict get $g scripts] { append b "        [runner $g](&mut it, [lit $s]);\n" }
    append b "    \}\n"
}

# The code of the group G in LANG with one example, "@CODE@", and with
# no braces of the block around it: the lines that make the interpreter
# and run the example, for the search of the site.
proc ports::one {lang g} {
    dict set g scripts [list @CODE@]
    set lines [split [string trimright [group_$lang $g] \n] \n]
    set lines [lrange $lines 1 end-1]
    set cut 99
    foreach l $lines {
        if {[string trim $l] eq ""} continue
        regexp {^[ \t]*} $l lead
        set cut [expr {min($cut, [string length $lead])}]
    }
    join [lmap l $lines { string range $l $cut end }] \n
}

# --- The program of each language around the code of the entries: a list
# of names and codes. With one entry, the program is the port of the page;
# with more, each entry comes after a line `== NAME`. ---

proc ports::mark {lang bodies name} {
    if {[llength $bodies] == 2} { return "" }
    set dir [lit e[expr {[lsearch -exact $bodies $name] / 2 + 1}]]
    switch -- $lang {
        c { return "    printf(\"%s\\n\", [lit "== $name"]);\n    enter($dir);\n" }
        zig { return "    try out.interface.print(\"\{s\}\\n\", .\{[lit "== $name"]\});\n    try enter($dir);\n" }
        go { return "\tfmt.Println([lit "== $name"])\n\tenter($dir)\n" }
        rust { return "    println!(\"\{\}\", [lit "== $name"]);\n    enter($dir);\n" }
        js { return "process.stdout.write([lit "== $name\n"]);\n" }
    }
}

proc ports::program_c {bodies} {
    set p "#include <stdio.h>\n#include <string.h>\n#include \"ztcl.h\"\n\n"
    append p "static void out(void *ctx, const char *bytes, size_t len) \{\n    (void)ctx;\n    fwrite(bytes, 1, len, stdout);\n\}\n\n"
    append p "static void err(void *ctx, const char *bytes, size_t len) \{\n    (void)ctx;\n    fwrite(bytes, 1, len, stderr);\n\}\n\n"
    append p "// Runs a script and prints its result, or the message of its error.\n"
    append p "static void run(ztcl *h, const char *script) \{\n    int rc = ztcl_eval(h, script, strlen(script));\n    size_t n;\n    const char *r = ztcl_result(h, &n);\n    printf(\"%s%.*s\\n\", rc ? \"error: \" : \"\", (int)n, r);\n\}\n\n"
    if {[string match *runc(* $bodies]} {
        set p [string map {"<string.h>\n" "<string.h>\n#include <stdlib.h>\n"} $p]
        append p "// Runs a script, writes what waits in the buffer of the channel stdout,\n// and prints the result, or the message of the error.\n"
        append p "static void runc(ztcl *h, const char *script) \{\n    int rc = ztcl_eval(h, script, strlen(script));\n    size_t n;\n    const char *r = ztcl_result(h, &n);\n    char *text = malloc(n + 1);\n    memcpy(text, r, n);\n    ztcl_eval(h, \"flush stdout\", 12);\n    printf(\"%s%.*s\\n\", rc ? \"error: \" : \"\", (int)n, text);\n    free(text);\n\}\n\n"
    }
    if {[llength $bodies] > 2} {
        set p [string map {"#include \"ztcl.h\"\n" "#include \"ztcl.h\"\n#ifdef _WIN32\n#include <direct.h>\n#define mkdir(path, mode) _mkdir(path)\n#define chdir _chdir\n#else\n#include <sys/stat.h>\n#include <unistd.h>\n#endif\n"} $p]
        append p "// Goes to a new folder for the next entry, as each page runs in its own.\n"
        append p "static void enter(const char *dir) \{\n    static int inside;\n    if (inside && chdir(\"..\") != 0) return;\n    mkdir(dir, 0777);\n    inside = chdir(dir) == 0;\n\}\n\n"
    }
    append p "int main(void) \{\n    // The channel stdout writes to the descriptor, so the output of puts\n    // and of run must not wait in a buffer.\n    setvbuf(stdout, NULL, _IONBF, 0);\n"
    foreach {name body} $bodies { append p [mark c $bodies $name] $body }
    append p "    return 0;\n\}\n"
}

proc ports::program_zig {bodies} {
    set p "const std = @import(\"std\");\nconst ztcl = @import(\"ztcl\");\n\n"
    append p "fn write(ctx: ?*anyopaque, bytes: \[\]const u8) void \{\n    const w: *std.Io.Writer = @ptrCast(@alignCast(ctx));\n    w.writeAll(bytes) catch \{\};\n\}\n\n"
    append p "fn writeErr(_: ?*anyopaque, bytes: \[\]const u8) void \{\n    std.Io.File.stderr().writeStreamingAll(host_io, bytes) catch \{\};\n\}\n\n"
    append p "// The Io of the host: for stderr, and the clock of the capabilities\n// clock and event.\nvar host_io: std.Io = undefined;\n\n"
    append p "fn realNow(_: ?*anyopaque) i64 \{\n    return @intCast(@divFloor(std.Io.Clock.real.now(host_io).toNanoseconds(), 1000));\n\}\n\n"
    append p "fn awakeNow(_: ?*anyopaque) i64 \{\n    return @intCast(@divFloor(std.Io.Clock.awake.now(host_io).toNanoseconds(), 1000));\n\}\n\n"
    append p "fn sleepMicros(_: ?*anyopaque, micros: i64) void \{\n    std.Io.sleep(host_io, .fromNanoseconds(micros * 1000), .awake) catch \{\};\n\}\n\n"
    if {[string match {*.fill = entropy*} $bodies]} {
        append p "// The bytes of `ztcl::crypto random`, from the system.\nfn entropy(_: ?*anyopaque, buf: \[\]u8) bool \{\n    host_io.randomSecure(buf) catch return false;\n    return true;\n\}\n\n"
    }
    append p "// Runs a script and prints its result, or the message of its error.\n"
    append p "fn run(it: *ztcl.Interp, w: *std.Io.Writer, script: \[\]const u8) !void \{\n    if (it.eval(script)) |v| \{\n        try w.print(\"\{s\}\\n\", .\{try it.str(v)\});\n    \} else |e| \{\n        if (e != error.TclError) return e;\n        try w.print(\"error: \{s\}\\n\", .\{try it.str(it.result)\});\n    \}\n\}\n\n"
    if {[string match *runc(* $bodies]} {
        append p "// Runs a script, writes what waits in the buffer of the channel stdout,\n// and prints the result, or the message of the error.\n"
        append p "fn runc(it: *ztcl.Interp, w: *std.Io.Writer, script: \[\]const u8) !void \{\n    // Not it.alloc(): that can free the value before the copy.\n    const a = std.heap.page_allocator;\n    var bad = false;\n    const text = if (it.eval(script)) |v| try a.dupe(u8, try it.str(v)) else |e| blk: \{\n        if (e != error.TclError) return e;\n        bad = true;\n        break :blk try a.dupe(u8, try it.str(it.result));\n    \};\n    defer a.free(text);\n    _ = it.eval(\"flush stdout\") catch \{\};\n    try w.print(\"\{s\}\{s\}\\n\", .\{ if (bad) \"error: \" else \"\", text \});\n\}\n\n"
    }
    if {[llength $bodies] > 2} {
        append p "// Goes to a new folder for the next entry, as each page runs in its own.\nvar inside = false;\n\n"
        append p "fn enter(dir: \[\]const u8) !void \{\n    if (inside) try std.process.setCurrentPath(host_io, \"..\");\n    std.Io.Dir.cwd().createDir(host_io, dir, .default_dir) catch |e| if (e != error.PathAlreadyExists) return e;\n    try std.process.setCurrentPath(host_io, dir);\n    inside = true;\n\}\n\n"
    }
    append p "pub fn main(init: std.process.Init) !void \{\n    const gpa = init.gpa;\n    host_io = init.io;\n    var out: std.Io.File.Writer = .initStreaming(std.Io.File.stdout(), init.io, &.\{\});\n    defer out.interface.flush() catch \{\};\n"
    foreach {name body} $bodies { append p [mark zig $bodies $name] $body }
    append p "\}\n"
}

proc ports::program_go {bodies} {
    set p "package main\n\nimport (\n\t\"fmt\"\n\t\"os\"\n\n\t\"github.com/beetlebugorg/ztcl/bindings/go/ztcl\"\n)\n\n"
    append p "// run runs a script and prints its result, or the message of its error.\n"
    append p "func run(in *ztcl.Interp, script string) \{\n\tr, err := in.Eval(script)\n\tif err != nil \{\n\t\tfmt.Println(\"error: \" + err.Error())\n\t\treturn\n\t\}\n\tfmt.Println(r)\n\}\n\n"
    if {[string match *runc(* $bodies]} {
        append p "// runc runs a script, writes what waits in the buffer of the channel\n// stdout, and prints the result, or the message of the error.\n"
        append p "func runc(in *ztcl.Interp, script string) \{\n\tr, err := in.Eval(script)\n\tin.Eval(\"flush stdout\")\n\tif err != nil \{\n\t\tfmt.Println(\"error: \" + err.Error())\n\t\treturn\n\t\}\n\tfmt.Println(r)\n\}\n\n"
    }
    if {[llength $bodies] > 2} {
        append p "// enter goes to a new folder for the next entry, as each page runs in\n// its own.\nvar inside bool\n\n"
        append p "func enter(dir string) \{\n\tif inside \{\n\t\tos.Chdir(\"..\")\n\t\}\n\tos.Mkdir(dir, 0o777)\n\tif err := os.Chdir(dir); err != nil \{\n\t\tpanic(err)\n\t\}\n\tinside = true\n\}\n\n"
    }
    append p "func main() \{\n"
    foreach {name body} $bodies { append p [mark go $bodies $name] $body }
    append p "\}\n"
}

proc ports::program_rust {bodies} {
    set p "use std::io::Write;\n\n// Runs a script and prints its result, or the message of its error.\n"
    append p "fn run(it: &mut ztcl::Interp, script: &str) \{\n    let r = it.eval(script);\n    let mut o = std::io::stdout();\n    let _ = match r \{\n        Ok(r) => writeln!(o, \"\{r\}\"),\n        Err(e) => writeln!(o, \"error: \{e\}\"),\n    \};\n\}\n\n"
    if {[string match *runc(* $bodies]} {
        append p "// Runs a script, writes what waits in the buffer of the channel stdout,\n// and prints the result, or the message of the error.\n"
        append p "fn runc(it: &mut ztcl::Interp, script: &str) \{\n    let r = it.eval(script);\n    let _ = it.eval(\"flush stdout\");\n    let mut o = std::io::stdout();\n    let _ = match r \{\n        Ok(r) => writeln!(o, \"\{r\}\"),\n        Err(e) => writeln!(o, \"error: \{e\}\"),\n    \};\n\}\n\n"
    }
    if {[llength $bodies] > 2} {
        append p "// Goes to a new folder for the next entry, as each page runs in its own.\n"
        append p "fn enter(dir: &str) \{\n    static INSIDE: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);\n    if INSIDE.swap(true, std::sync::atomic::Ordering::Relaxed) \{\n        std::env::set_current_dir(\"..\").unwrap();\n    \}\n    let _ = std::fs::create_dir(dir);\n    std::env::set_current_dir(dir).unwrap();\n\}\n\n"
    }
    append p "fn main() \{\n"
    foreach {name body} $bodies { append p [mark rust $bodies $name] $body }
    append p "\}\n"
}

proc ports::program_js {bodies} {
    set p "import \{ Interp \} from \"@beetlebug/ztcl\";\n\n"
    append p "// Runs a script and prints its output and its result, or the message of\n// its error.\n"
    append p "function run(tcl, script) \{\n  const r = tcl.eval(script);\n  process.stdout.write(r.output + (r.ok ? \"\" : \"error: \") + r.result + \"\\n\");\n\}\n\n"
    foreach {name body} $bodies { append p [mark js $bodies $name] $body }
    return $p
}

proc ports::write {path text} {
    file mkdir [file dirname $path]
    set f [open $path w]
    fconfigure $f -encoding utf-8 -translation lf
    puts -nonewline $f $text
    close $f
}

proc ports::main {out} {
    set json {}
    set all {c {} zig {} go {} rust {} js {}}
    set expected ""
    set expected_js ""
    set njs 0
    set nports 0
    set nskip 0
    set nweb 0
    set skips ""
    foreach e [refdoc::loadall] {
        set name [refdoc::get $e name]
        # The commands of a page (ztcl-host.wasm) are not in the C API, so
        # they do not wait for a port.
        if {[string match web::* $name]} {
            lappend json $name [refdoc::jobj skip [refdoc::jstr "runs only in a page of the web"]]
            incr nweb
            continue
        }
        if {[catch {groups $e} groups]} {
            lappend json $name [refdoc::jobj skip [refdoc::jstr $groups]]
            append skips $name \t $groups \n
            incr nskip
            continue
        }
        set entry {}
        foreach lang {c zig go rust} {
            set body [join [lmap g $groups { group_$lang $g }] ""]
            lappend entry $lang [refdoc::jstr [program_$lang [list $name $body]]]
            dict lappend all $lang $name $body
        }
        set one {}
        foreach g $groups {
            set codes {}
            foreach lang {c zig go rust js} {
                if {![catch {one $lang $g} code]} { lappend codes $lang [refdoc::jstr $code] }
            }
            lappend one [dict get $g where] [refdoc::jobj {*}$codes]
        }
        lappend entry one [refdoc::jobj {*}$one]
        set text [join [lmap g $groups { dict get $g expected }] ""]
        if {![catch {join [lmap g $groups { group_js $g }] ""} body]} {
            lappend entry js [refdoc::jstr [program_js [list $name $body]]]
            dict lappend all js $name $body
            append expected_js "== $name\n" $text
            incr njs
        }
        lappend json $name [refdoc::jobj {*}$entry]
        append expected "== $name\n" $text
        incr nports
    }
    write [file join $out ports.json] [refdoc::jobj {*}$json]
    foreach {lang ext} {c c zig zig go go rust rs js mjs} {
        write [file join $out all main.$ext] [program_$lang [dict get $all $lang]]
    }
    write [file join $out expected.txt] $expected
    write [file join $out expected-js.txt] $expected_js
    write [file join $out skips.tsv] $skips
    puts "ports: $nports entries with ports, $njs of them in JavaScript, $nskip with none, $nweb of the web only, in $out"
}

if {[info exists argv0] && [file normalize $argv0] eq [file normalize [info script]]} {
    if {[llength $argv] != 1} {
        puts stderr "usage: ztcl --allow interp,file,channels,exec --tclsh tools/docs/ports.tcl OUT"
        exit 2
    }
    ports::main [lindex $argv 0]
}
