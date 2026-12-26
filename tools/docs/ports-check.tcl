# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Builds and runs the programs of the ports of the command reference
# (tools/docs/ports.tcl, ztcl#2047), and checks that the output of each
# language equals expected.txt: the results of the reference.
#
#   zig build install embed wasm
#   zig-out/bin/ztcl --allow interp,file,channels,exec --tclsh tools/docs/ports.tcl OUT
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/docs/ports-check.tcl OUT ?LANG ...?
#
# LANG is c, zig, go, rust, or js; the default is each language with its
# compiler on the PATH. C needs cc, Go needs go with cgo, Rust needs
# cargo, and JavaScript needs node. Zig builds the program with the module
# ztcl of this checkout (`zig build ports -Dports-main=FILE`). The C, Go,
# and Rust programs link zig-out/lib/libztcl-embed.a. The JavaScript
# program imports @beetlebug/ztcl from a folder node_modules with
# web/ztcl.mjs and zig-out/lib/ztcl.wasm, and its output must equal
# expected-js.txt.
#
# A line of expected.txt that is "?" is an example with no result in the
# reference: any line passes there. A result of several lines must
# match line for line.

# The programs write UTF-8, whatever the locale is: with no LANG, exec would
# read their output as ASCII or ISO 8859-1.
encoding system utf-8
fconfigure stdout -encoding utf-8

set root [file dirname [file dirname [file dirname [file normalize [info script]]]]]

proc fail {msg} {
    puts stderr "ports-check: $msg"
    exit 1
}

proc readfile {path} {
    set f [open $path r]
    fconfigure $f -encoding utf-8
    set t [read $f]
    close $f
    return $t
}

proc onPath {name} {
    foreach dir [split $::env(PATH) :] {
        if {[file executable [file join $dir $name]]} { return [file join $dir $name] }
    }
    return ""
}

# Runs the command and gives its output; a failure ends the check.
proc run {what args} {
    if {[catch {exec -keepnewline {*}$args 2>@1} out]} { fail "$what: [string range $out 0 2000]" }
    return $out
}

# Runs a program of the ports in its folder and gives its stdout. Its
# stderr goes to the file stderr.txt next to that folder, as the stderr
# of the examples is not in their output; a failure ends the check with
# that text.
proc runProgram {what args} {
    if {[catch {exec -keepnewline {*}$args 2> ../stderr.txt} out]} {
        set f [open ../stderr.txt]
        set err [read $f]
        close $f
        fail "$what: [string range "$out\n$err" 0 2000]"
    }
    return $out
}

# Goes to a new empty folder for the run of the program of LANG: the
# root folder of its examples with files.
proc here {out lang} {
    set dir [file join $out run-$lang]
    file delete -force $dir
    file mkdir $dir
    cd $dir
}

proc build_c {out} {
    global root
    set exe [file join $out all c.bin]
    run "cc" cc -O1 -o $exe [file join $out all main.c] -I [file join $root zig-out include] \
        [file join $root zig-out lib libztcl-embed.a] -lm -lpthread
    here $out c
    runProgram "the C program" $exe
}

proc build_zig {out} {
    global root
    cd $root
    run "zig build ports" zig build ports -Dports-main=[file join $out all main.zig]
    here $out zig
    runProgram "the Zig program" [file join $root zig-out bin ztcl-ports]
}

proc build_go {out} {
    global root
    set dir [file join $out go]
    file mkdir $dir
    file copy -force [file join $out all main.go] [file join $dir main.go]
    set f [open [file join $dir go.mod] w]
    puts $f "module ports\n\ngo 1.22\n\nrequire github.com/beetlebugorg/ztcl/bindings/go v0.0.0\n\nreplace github.com/beetlebugorg/ztcl/bindings/go => [file join $root bindings go]"
    close $f
    set ::env(CGO_ENABLED) 1
    set ::env(CGO_CFLAGS) "-I[file join $root zig-out include]"
    set ::env(CGO_LDFLAGS) "-L[file join $root zig-out lib]"
    cd $dir
    run "go build" go build -o go.bin .
    here $out go
    runProgram "the Go program" [file join $dir go.bin]
}

proc build_js {out} {
    global root
    here $out js
    set pkg [file join node_modules @beetlebug ztcl]
    file mkdir $pkg
    set f [open [file join $pkg package.json] w]
    puts $f "\{\"name\": \"@beetlebug/ztcl\", \"type\": \"module\", \"exports\": \"./ztcl.mjs\"\}"
    close $f
    file copy [file join $root web ztcl.mjs] [file join $root zig-out lib ztcl.wasm] $pkg
    file copy [file join $out all main.mjs] main.mjs
    runProgram "the JavaScript program" node main.mjs
}

proc build_rust {out} {
    global root
    set dir [file join $out rust]
    file mkdir [file join $dir src]
    file copy -force [file join $out all main.rs] [file join $dir src main.rs]
    set f [open [file join $dir Cargo.toml] w]
    puts $f "\[package\]\nname = \"ports\"\nversion = \"0.0.0\"\nedition = \"2021\"\n\n\[dependencies\]\nztcl = { path = \"[file join $root bindings rust ztcl]\" }"
    close $f
    set ::env(ZTCL_LIB_DIR) [file join $root zig-out lib]
    cd $dir
    run "cargo build" cargo build -q --release
    here $out rust
    runProgram "the Rust program" [file join $dir target release ports]
}

# The blocks of TEXT: a dict of the name of each line `== NAME` to the
# text after it.
proc blocks {text} {
    set out {}
    set name ""
    foreach line [split $text \n] {
        if {[string match "== *" $line]} {
            set name [string range $line 3 end]
            dict set out $name ""
        } elseif {$name ne ""} {
            dict append out $name $line\n
        }
    }
    return $out
}

# Compares the output GOT with WANT, entry by entry; gives the count of
# entries that differ, and prints the first ones.
proc compare {lang got want} {
    set g [blocks $got]
    set bad 0
    dict for {name w} [blocks $want] {
        # Not expr: it would make the text of a number, such as "0\n", a
        # number.
        set have "(no output)"
        if {[dict exists $g $name]} { set have [dict get $g $name] }
        if {$have eq $w} continue
        incr bad
        if {$bad <= 15} {
            set wl [split $w \n]
            set hl [split $have \n]
            for {set i 0} {$i < max([llength $wl], [llength $hl])} {incr i} {
                if {[lindex $wl $i] ne [lindex $hl $i]} break
            }
            puts "$lang: $name: line [expr {$i + 1}]: want [list [lindex $wl $i]], got [list [lindex $hl $i]]"
        }
    }
    return $bad
}

set out [file normalize [lindex $argv 0]]
if {$out eq "" || ![file isfile [file join $out expected.txt]]} {
    fail "usage: ports-check.tcl OUT ?LANG ...?, with OUT from tools/docs/ports.tcl"
}
set langs [lrange $argv 1 end]
if {![llength $langs]} {
    foreach {lang tool} {c cc zig zig go go rust cargo js node} {
        if {[onPath $tool] ne ""} { lappend langs $lang }
    }
}
set want [readfile [file join $out expected.txt]]
set want_js [readfile [file join $out expected-js.txt]]
set failed 0
foreach lang $langs {
    set got [build_$lang $out]
    set expected $want
    if {$lang eq "js"} { set expected $want_js }
    set bad [compare $lang $got $expected]
    puts "ports-check: $lang: [expr {$bad ? "$bad differences" : "ok"}]"
    if {$bad} { incr failed }
}
exit [expr {$failed ? 1 : 0}]
