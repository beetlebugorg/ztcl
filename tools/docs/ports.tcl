# SPDX-License-Identifier: BSD-2-Clause
#
# The ports of the examples of the command reference to C, Zig, Go, and
# Rust (ztcl#2047). For each entry of docs/reference/, a port is a short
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
#   `ztcl` program that the API of a language does not have);
# - all/main.c, all/main.zig, all/main.go, all/main.rs: one program of
#   each language with the code of every port, after a line `== NAME`;
# - expected.txt: the output that each program of all/ must print;
# - skips.tsv: each entry with no port, and the reason, one to a line.
#   tools/docs/ports-pending.tcl compares it with the list of the entries
#   that wait for a port, tools/docs/ports-pending.tsv (ztcl#2049).
#
# tools/docs/ports-check.tcl builds and runs the programs of all/. The C
# API is include/ztcl.h, the Go binding bindings/go/ztcl, the Rust binding
# bindings/rust/ztcl, and the Zig API the module ztcl (docs/embedding.md).
# The flags `--allow file`, `--allow channels`, and `--root .` become the
# root folder of the API (ztcl_set_root): the folder where the port runs.

source [file join [file dirname [file dirname [info script]]] refdoc.tcl]

namespace eval ports {
    # The Tcl level of the ports: the shell of the pages runs 9.1.
    variable level 9.1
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

# 1 when FLAGS of the `ztcl` program need the root folder, 0 when they
# need nothing; an error when the API cannot give them.
proc ports::root {flags} {
    set root 0
    set i 0
    while {$i < [llength $flags]} {
        set f [lindex $flags $i]
        set v [lindex $flags [incr i]]
        incr i
        switch -- $f {
            --allow {
                foreach c [split $v ,] {
                    if {$c ni {file channels}} { return -code error "needs the capability $c" }
                }
                set root 1
            }
            --root {
                if {$v ne "."} { return -code error "needs --root $v" }
                set root 1
            }
            default { return -code error "needs the flag $f" }
        }
    }
    return $root
}

# The groups of the entry E for the ports: a list of dicts with the keys
# level, root, setup, scripts, and expected (the output of the group).
proc ports::groups {e} {
    variable level
    set out {}
    foreach g [refdoc::groups $e] {
        lassign $g where tcl flags items
        if {$tcl ne "" && $tcl ne $level} continue
        set root [root $flags]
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
        lappend out [dict create level $level root $root setup [refdoc::get $e setup] scripts $scripts expected $expected]
    }
    if {![llength $out]} { return -code error "has no example of Tcl $level" }
    return $out
}

# --- The code of one group in each language. ---

proc ports::group_c {g} {
    set b "    \{\n        ztcl *h = ztcl_new();\n        ztcl_set_output(h, out, NULL);\n"
    append b "        ztcl_set_tcl_version(h, [lit [dict get $g level]], [string length [dict get $g level]]);\n"
    if {[dict get $g root]} { append b "        ztcl_set_root(h, \".\", 1);\n" }
    if {[set s [string trim [dict get $g setup]]] ne ""} { append b "        ztcl_eval(h, [lit $s], [string length [encoding convertto utf-8 $s]]);\n" }
    foreach s [dict get $g scripts] { append b "        run(h, [lit $s]);\n" }
    append b "        ztcl_delete(h);\n    \}\n"
}

proc ports::group_zig {g} {
    set b "    \{\n        const it = try gpa.create(ztcl.Interp);\n        defer gpa.destroy(it);\n        try it.init(gpa);\n        defer it.deinit();\n        it.output = .\{ .ctx = &out.interface, .write = write \};\n"
    append b "        try it.setTclVersion(ztcl.interp.TclVersion.parse([lit [dict get $g level]]).?);\n"
    if {[dict get $g root]} {
        append b "        try ztcl.fsroot.setRoot(it, \".\");\n        try it.allow(@backingInt(ztcl.interp.Capability.file) | @backingInt(ztcl.interp.Capability.channels));\n"
    }
    if {[set s [string trim [dict get $g setup]]] ne ""} { append b "        _ = it.eval([lit $s]) catch null;\n" }
    foreach s [dict get $g scripts] { append b "        try run(it, &out.interface, [lit $s]);\n" }
    append b "    \}\n"
}

proc ports::group_go {g} {
    set b "\t\{\n\t\tin, err := ztcl.New()\n\t\tif err != nil \{\n\t\t\tpanic(err)\n\t\t\}\n\t\tin.SetOutput(os.Stdout)\n"
    append b "\t\tin.SetTclVersion([lit [dict get $g level]])\n"
    if {[dict get $g root]} { append b "\t\tin.SetRoot(\".\")\n" }
    if {[set s [string trim [dict get $g setup]]] ne ""} { append b "\t\tin.Eval([lit $s])\n" }
    foreach s [dict get $g scripts] { append b "\t\trun(in, [lit $s])\n" }
    append b "\t\tin.Close()\n\t\}\n"
}

proc ports::group_rust {g} {
    set b "    \{\n        let mut it = ztcl::Interp::new().unwrap();\n        it.set_output(Some(Box::new(std::io::stdout())));\n"
    append b "        it.set_tcl_version([lit [dict get $g level]]).unwrap();\n"
    if {[dict get $g root]} { append b "        it.set_root(\".\").unwrap();\n" }
    if {[set s [string trim [dict get $g setup]]] ne ""} { append b "        let _ = it.eval([lit $s]);\n" }
    foreach s [dict get $g scripts] { append b "        run(&mut it, [lit $s]);\n" }
    append b "    \}\n"
}

# --- The program of each language around the code of the entries: a list
# of names and codes. With one entry, the program is the port of the page;
# with more, each entry comes after a line `== NAME`. ---

proc ports::mark {lang bodies name} {
    if {[llength $bodies] == 2} { return "" }
    switch -- $lang {
        c { return "    printf(\"%s\\n\", [lit "== $name"]);\n" }
        zig { return "    try out.interface.print(\"\{s\}\\n\", .\{[lit "== $name"]\});\n" }
        go { return "\tfmt.Println([lit "== $name"])\n" }
        rust { return "    println!(\"\{\}\", [lit "== $name"]);\n" }
    }
}

proc ports::program_c {bodies} {
    set p "#include <stdio.h>\n#include <string.h>\n#include \"ztcl.h\"\n\n"
    append p "static void out(void *ctx, const char *bytes, size_t len) \{\n    (void)ctx;\n    fwrite(bytes, 1, len, stdout);\n\}\n\n"
    append p "// Runs a script and prints its result, or the message of its error.\n"
    append p "static void run(ztcl *h, const char *script) \{\n    int rc = ztcl_eval(h, script, strlen(script));\n    size_t n;\n    const char *r = ztcl_result(h, &n);\n    printf(\"%s%.*s\\n\", rc ? \"error: \" : \"\", (int)n, r);\n\}\n\n"
    append p "int main(void) \{\n"
    foreach {name body} $bodies { append p [mark c $bodies $name] $body }
    append p "    return 0;\n\}\n"
}

proc ports::program_zig {bodies} {
    set p "const std = @import(\"std\");\nconst ztcl = @import(\"ztcl\");\n\n"
    append p "fn write(ctx: ?*anyopaque, bytes: \[\]const u8) void \{\n    const w: *std.Io.Writer = @ptrCast(@alignCast(ctx));\n    w.writeAll(bytes) catch \{\};\n\}\n\n"
    append p "// Runs a script and prints its result, or the message of its error.\n"
    append p "fn run(it: *ztcl.Interp, w: *std.Io.Writer, script: \[\]const u8) !void \{\n    if (it.eval(script)) |v| \{\n        try w.print(\"\{s\}\\n\", .\{try it.str(v)\});\n    \} else |e| \{\n        if (e != error.TclError) return e;\n        try w.print(\"error: \{s\}\\n\", .\{try it.str(it.result)\});\n    \}\n\}\n\n"
    append p "pub fn main(init: std.process.Init) !void \{\n    const gpa = init.gpa;\n    var buf: \[4096\]u8 = undefined;\n    var out: std.Io.File.Writer = .initStreaming(std.Io.File.stdout(), init.io, &buf);\n    defer out.interface.flush() catch \{\};\n"
    foreach {name body} $bodies { append p [mark zig $bodies $name] $body }
    append p "\}\n"
}

proc ports::program_go {bodies} {
    set p "package main\n\nimport (\n\t\"fmt\"\n\t\"os\"\n\n\t\"github.com/beetlebugorg/ztcl/bindings/go/ztcl\"\n)\n\n"
    append p "// run runs a script and prints its result, or the message of its error.\n"
    append p "func run(in *ztcl.Interp, script string) \{\n\tr, err := in.Eval(script)\n\tif err != nil \{\n\t\tfmt.Println(\"error: \" + err.Error())\n\t\treturn\n\t\}\n\tfmt.Println(r)\n\}\n\n"
    append p "func main() \{\n"
    foreach {name body} $bodies { append p [mark go $bodies $name] $body }
    append p "\}\n"
}

proc ports::program_rust {bodies} {
    set p "use std::io::Write;\n\n// Runs a script and prints its result, or the message of its error.\n"
    append p "fn run(it: &mut ztcl::Interp, script: &str) \{\n    let r = it.eval(script);\n    let mut o = std::io::stdout();\n    let _ = match r \{\n        Ok(r) => writeln!(o, \"\{r\}\"),\n        Err(e) => writeln!(o, \"error: \{e\}\"),\n    \};\n\}\n\n"
    append p "fn main() \{\n"
    foreach {name body} $bodies { append p [mark rust $bodies $name] $body }
    append p "\}\n"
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
    set all {c {} zig {} go {} rust {}}
    set expected ""
    set nports 0
    set nskip 0
    set skips ""
    foreach e [refdoc::loadall] {
        set name [refdoc::get $e name]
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
        lappend json $name [refdoc::jobj {*}$entry]
        append expected "== $name\n" [join [lmap g $groups { dict get $g expected }] ""]
        incr nports
    }
    write [file join $out ports.json] [refdoc::jobj {*}$json]
    foreach {lang ext} {c c zig zig go go rust rs} {
        write [file join $out all main.$ext] [program_$lang [dict get $all $lang]]
    }
    write [file join $out expected.txt] $expected
    write [file join $out skips.tsv] $skips
    puts "ports: $nports entries with ports, $nskip with none, in $out"
}

if {[info exists argv0] && [file normalize $argv0] eq [file normalize [info script]]} {
    if {[llength $argv] != 1} {
        puts stderr "usage: ztcl --allow interp,file,channels,exec --tclsh tools/docs/ports.tcl OUT"
        exit 2
    }
    ports::main [lindex $argv 0]
}
