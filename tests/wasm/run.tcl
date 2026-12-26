# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Builds the WASI programs of this folder and runs each one with
# `ztcl::wasm run` of the native ztcl. Compares the output with the
# file NAME.out. With wasmtime on the PATH, also compares the output
# of wasmtime. A Go program runs only when tinygo is on the PATH.
#
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tests/wasm/run.tcl [path/to/ztcl]
#
# With KEEP set in the environment, the temp folder stays.

source [file join [file dirname [file normalize [info script]]] .. .. tools lib run.tcl]
set here [file dirname [file normalize [info script]]]
set ztcl [file normalize [expr {[llength $argv] ? [lindex $argv 0] : [file join $here .. .. zig-out bin ztcl]}]]
set work [run::tmpdir ztcl-wasm-run]
proc finish {code} {
    if {![info exists ::env(KEEP)] || $::env(KEEP) eq ""} {file delete -force $::work}
    run::cleanup
    exit $code
}
cd $work
set fail 0
proc must {args} {
    lassign [run::go {*}$args] rc log
    if {$rc != 0} {puts $log; finish 1}
}
proc put {path text} {
    set f [open $path wb]
    puts -nonewline $f $text
    close $f
}
proc have {name} {expr {[auto_execok $name] ne ""}}

# A module with no memory as the first one of the program: the guard pages
# start at its first call. The program ends after 30 seconds, also when it
# waits for itself.
#   (func (export "add") (param i32 i32) (result i32) local.get 0 local.get 1 i32.add)
put first.tcl {package require ztcl::wasm
set code [binary decode hex 0061736d0100000001070160027f7f017f030201000707010361646400000a09010700200020016a0b]
puts [ztcl::wasm call [ztcl::wasm instantiate [ztcl::wasm new $code]] add 40 2]
}
set pid [exec $ztcl first.tcl > first.got 2> first.err &]
for {set i 0} {$i < 300 && [file size first.got] == 0 && [file size first.err] == 0} {incr i} {after 100}
if {[run::readBinary first.got] eq "42\n"} {
    puts "ok   first call"
} else {
    puts [run::readBinary first.err]
    puts "FAIL first call: a module with no memory gives no 42 in 30 seconds"
    set fail 1
    catch {exec kill -9 $pid}
}

must zig cc -target wasm32-wasi -O2 -s $here/hello.c -o hello.wasm
must zig cc -target wasm32-wasi -O2 -s $here/files.c -o files.wasm
must zig build-exe -target wasm32-wasi -OReleaseSmall $here/hello.zig -femit-bin=zhello.wasm
set progs {hello files zhello}
if {[have tinygo]} {
    if {[lindex [run::go tinygo build -target=wasip1 -o gohello.wasm $here/hello.go] 0] == 0} {
        lappend progs gohello
    }
}
foreach p $progs {
    file mkdir dir-$p
    put $p.tcl "package require ztcl::wasm
set code \[ztcl::wasm run $work/$p.wasm -args {a b} -env {WHO me} -stdin \"in line\\n\" -dirs {. $work/dir-$p}\]
puts \"exit \$code\"
"
    # A Go program of TinyGo 0.45 asks for random bytes at its start.
    set got [string cat [lindex [run::go $ztcl --allow file,channels,random $p.tcl] 1] \n]
    put $p.got $got
    if {$got ne [run::readBinary $here/$p.out]} {
        catch {exec diff -u $here/$p.out $p.got} d
        puts $d
        puts "FAIL $p"
        set fail 1
    }
    if {[have wasmtime]} {
        file mkdir wt-$p
        set old [pwd]
        cd wt-$p
        lassign [run::go -in "in line\n" wasmtime run --dir . --env WHO=me ../$p.wasm a b] rc wt
        cd $old
        set wt [string cat $wt \n "exit $rc\n"]
        # The order of stdout and stderr in one file can differ.
        set a [lsort [split [string trimright $wt \n] \n]]
        set b [lsort [split [string trimright [string map [list $work/ ""] $got] \n] \n]]
        if {$a ne $b} {
            puts "FAIL $p: the output differs from wasmtime"
            puts "wasmtime:\n$wt\nztcl:\n$got"
            set fail 1
        }
    }
}
if {!$fail} {puts "wasm programs: ok ($progs)"}
finish $fail
