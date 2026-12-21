# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The tests of the command component of WASI 0.3.2. Run `zig build
# wasi-component` first. The tests check that the component has no
# preview 1 and no 0.2 import, and run scripts under wasmtime with the
# flags of zig-out/bin/ztcl: the output on stdout, `argv` and `exit` of
# `--tclsh`, the exit code and the message of an error, the limits, and
# the capabilities `file`, channels, `clock`, and the event loop.
#
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/wasm/wasi-component.tcl

source [file join [file dirname [file dirname [file normalize [info script]]]] lib run.tcl]
set here [file dirname [file dirname [file normalize [info script]]]]
proc envOr {name default} {
    expr {[info exists ::env($name)] && $::env($name) ne "" ? $::env($name) : $default}
}
set c [envOr ZTCL_COMPONENT [file join $here .. zig-out bin ztcl.component.wasm]]
if {[file pathtype $c] ne "absolute"} {set c [file join [pwd] $c]}
set wasmtime [envOr WASMTIME wasmtime]
set dir [run::tmpdir ztcl-p3]
cd $dir
set fails 0

proc check {name want got} {
    if {$want eq $got} {
        puts "ok   $name"
    } else {
        puts "FAIL $name"
        puts "  want: $want"
        puts "  got:  $got"
        incr ::fails
    }
}
proc write {path text} {
    set f [open $path w]
    puts -nonewline $f $text
    close $f
}
# Runs the component with the arguments: a list of the status and the
# output. Options: -err drop|only|merge (the default is drop for stdout
# only: the standard error goes to the terminal in the shell, so the
# output here has no standard error), -in TEXT.
proc run {args} {
    set opts {}
    while {[lindex $args 0] in {-err -in}} {
        set args [lassign $args o v]
        lappend opts $o $v
    }
    if {![dict exists $opts -err]} {dict set opts -err drop}
    run::go {*}$opts -timeout 20 $::wasmtime run -W max-wasm-stack=8388608 --dir .::/ $::c {*}$args
}
proc out {args} {lindex [run {*}$args] 1}
proc oneLine {text} {string trimright [string map [list \n " "] $text] " "}
proc count {text pattern} {
    set n 0
    foreach l [split $text \n] {if {[string first $pattern $l] >= 0} {incr n}}
    set n
}

set wit [exec wasm-tools component wit $c]
check "no preview 1 import" 0 [count $wit wasi_snapshot_preview1]
check "no 0.2 import" 0 [count $wit @0.2]
set n 0
foreach l [split $wit \n] {if {[string first {export wasi:cli/run@0.3.2;} $l] >= 0} {incr n}}
check "the run export" 1 $n

write a.tcl "puts \"\[expr {6*7}\] \$argc \$argv\"\n"
check "stdout and argv of --tclsh" "42 2 one two" [out --tclsh a.tcl one two]
write fib.tcl "proc f {n} { if {\$n < 2} { return \$n }; expr {\[f \[expr {\$n-1}\]\] + \[f \[expr {\$n-2}\]\]} }\nputs \[f 20\]\n"
check "procs" 6765 [out fib.tcl]
write b.tcl "puts two\n"
check "two files in one interpreter" "6765 two" [oneLine [out --scripts fib.tcl b.tcl]]
write exit.tcl "puts before\nexit 3\n"
lassign [run --tclsh exit.tcl] rc o
check "exit code of exit" "before 3" "$o $rc"
write err.tcl "error boom\n"
check "errorInfo of --tclsh on stderr" "" [out --tclsh err.tcl]
check "errorInfo of --tclsh on stderr" boom [lindex [split [out -err only --tclsh err.tcl] \n] 0]
lassign [run err.tcl] rc o
check "the line and the exit code of an error" "err.tcl:1: boom 1" "$o $rc"
check "a missing script" 2 [lindex [run -err merge none.tcl] 0]
lassign [run -in "expr {1+2}\n" -err merge] rc o
check "commands from stdin" "% 3 %" [oneLine [lindex [run -in "expr {1+2}\n"] 1]]
write caps.tcl "puts \[info commands file\]|\[info commands exec\]|\[info commands socket\]|\[info commands after\]|\[info commands clock\]\n"
# `clock` and the event loop are on by default, as in tclsh.
check "no capability" "||||" [out --deny clock,event caps.tcl]
check "clock and the event loop by default" "|||after|clock" [out caps.tcl]
check "an unknown capability" 2 [lindex [run --allow nope caps.tcl] 0]
write loop.tcl "while 1 {}\n"
check "the compute limit" 1 [lindex [run --compute 100000 loop.tcl] 0]
set big [string repeat x 20000]
write big.tcl "puts \[string length \[string repeat x 20000\]\]\nputs \[string repeat x 20000\]\n"
check "a write of 20,000 bytes" "20000 $big" [oneLine [out big.tcl]]

# The capabilities on WASI 0.3.2.
file mkdir root
write root/fs.tcl {set f [open x.txt w]
puts -nonewline $f [string repeat ab 10000]
close $f
set f [open x.txt a]
puts -nonewline $f cd
close $f
set f [open x.txt]
seek $f -4 end
set tail [read $f]
seek $f 0
set n [string length [read $f]]
close $f
file mkdir d
file rename x.txt d/y.txt
set g [glob -directory d *]
set s [file size d/y.txt]
file delete d/y.txt
puts "$tail $n $g $s [file exists d/y.txt] [file isdirectory d]"
puts [catch {open ../out.txt w} msg]
}
check "files and channels below --root" "abcd 20002 d/y.txt 20002 0 1 1" [oneLine [lindex [run -err merge --allow file,channels --root /root /root/fs.tcl] 1]]
check "no file outside the root" absent [expr {[file exists out.txt] ? "present" : "absent"}]
write ev.tcl "set t \[clock milliseconds\]\nafter 100 {set ::done 1}\nvwait done\nputs \[expr {\[clock milliseconds\] - \$t >= 100}\]\nputs \[expr {\[clock seconds\] > 1700000000}\]\n"
check "clock and the event loop" "1 1" [oneLine [out --allow clock,event ev.tcl]]
# A bundle of `ztcl build --component` (#3 level 1) gives the output of
# the native app of `ztcl build`. It needs the native zig-out/bin/ztcl.
set z [envOr ZTCL [file join $here .. zig-out bin ztcl]]
if {[file executable $z]} {
    file mkdir app
    write app/app.tcl "puts \"\$argc \$argv\"\nputs \[lsort \[glob -directory //zipfs:/app *\]\]\nset f \[open //zipfs:/app/data.txt\]\nputs \[read -nonewline \$f\]\nclose \$f\nputs \[info commands file\]|\[info commands clock\]\nexit 4\n"
    write app/data.txt "hello\n"
    set z [file normalize $z]
    cd app
    exec $z build --component --base $c --embed data.txt -o ../app.wasm app.tcl >/dev/null
    exec $z build --embed data.txt -o ../app.bin app.tcl >/dev/null
    cd ..
    lassign [run::go $dir/app.bin one two] rc o
    # The shell compares the output with the standard error of the app on the terminal.
    set want "[lindex [run::go -err drop $dir/app.bin one two] 1]\nexit $rc"
    lassign [run::go -err drop -timeout 20 $wasmtime run -W max-wasm-stack=8388608 app.wasm one two] rc2 o2
    set got "$o2\nexit $rc2"
    check "a bundle gives the output of the native app" $want $got
    write app/c.tcl "puts \[clock seconds\]\n"
    cd app
    exec $z build --component --base $c --allow clock -o ../clock.wasm c.tcl >/dev/null
    cd ..
    lassign [run::go -err drop -timeout 20 $wasmtime run clock.wasm] - o
    check "the capabilities of a bundle" 1 [expr {[lindex $o 0] > 1700000000}]
    set rc [lindex [run::go $z build --component --base app.wasm -o x.wasm app/app.tcl] 0]
    check "a bundle of a bundle" 1 [expr {$rc != 0 ? 1 : 0}]
} else {
    puts "skip the bundle tests: no $z"
}
cd /
file delete -force $dir
if {$fails} {
    puts "$fails failed"
    exit 1
}
