# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The smoke tests of the WASI build. Run `zig build -Dtarget=wasm32-wasi`
# first. Each test runs zig-out/bin/ztcl.wasm under wasmtime through
# tools/wasm/wasi-run.tcl and compares the output with the expected text.
#
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/wasm/wasi-smoke.tcl
#
# The tests: a script from stdin and from a file, the compute limit, the
# memory limit, the nesting limit, the commands of each capability that
# are absent by default, and `exec`, `thread`, and `socket`, which are
# absent also when `--allow` names them. With `--allow`, the tests use
# files and channels in a root folder, the checks of the jail, `clock`,
# and the event loop.

source [file join [file dirname [file dirname [file normalize [info script]]]] lib run.tcl]
set here [file dirname [file dirname [file normalize [info script]]]]
set runner [file join $here wasm wasi-run.tcl]
set dir [run::tmpdir ztcl-wasi]
cd $dir
set fails 0

# check NAME EXPECTED ACTUAL
proc check {name expected actual} {
    if {$expected eq $actual} {
        puts "ok   $name"
    } else {
        puts "FAIL $name"
        puts "  expected: $expected"
        puts "  got:      $actual"
        incr ::fails
    }
}
proc write {path text} {
    set f [open $path w]
    puts -nonewline $f $text
    close $f
}
# The output of the `ztcl` program with the standard error mixed in.
proc t {args} {
    set in {}
    if {[lindex $args 0] eq "-in"} {set args [lassign $args - in]}
    lindex [run::go -timeout 20 -in $in $::runner {*}$args] 1
}
proc first {text} {lindex [split $text \n] 0}
proc oneLine {text} {string trimright [string map [list \n " "] $text] " "}

check stdin {% 42} [first [t -in "puts \[expr {6*7}\]\n"]]
write t.tcl "puts ok\n"
check file-absolute ok [t /t.tcl]
check file-relative ok [t t.tcl]
check step-limit {% error: compute limit reached} [first [t -in "while 1 {}\n" --compute 1000]]
write m.tcl "set l {}; while 1 {lappend l \[string repeat x 1000\]}\n"
check mem-limit {/m.tcl:1: the script used too much memory} [t --mem 1000000 /m.tcl]
write n.tcl "proc f {n} {f \[incr n\]}\ncatch {f 0} m\nputs \$m\n"
check nest-limit {too many nested evaluations (infinite loop?)} [t /n.tcl]
write caps.tcl {set out {}
foreach c {interp clock open file after vwait fileevent socket exec sqlite3 thread} {
    if {[llength [info commands $c]]} { lappend out $c }
}
if {[info exists ::env]} { lappend out env }
puts "present: $out"
}
# clock and the event loop are on by default (ztcl#2556); --deny takes
# them away, and no other capability is on.
write clock.tcl {puts [llength [info commands clock]]}
check caps-clock 1 [t /clock.tcl]
check caps-default {present: } [t --deny clock,event /caps.tcl]
check caps-absent {present: } [t --deny clock,event --allow exec,thread,socket /caps.tcl]
file mkdir root/sub
exec ln -s /etc root/out
exec ln -s /etc/passwd root/sub/pw
write root/files.tcl {set f [open /a.txt w]; puts $f hello; close $f
set f [open a.txt]; puts -nonewline [gets $f]; close $f
puts " [lsort [glob *]] [file isdirectory sub] [file size a.txt]"
file mkdir d1/d2; file rename a.txt d1/b.txt
puts "[file exists d1/b.txt] [file delete -force d1][file exists d1]"
}
check files {hello a.txt files.tcl out sub 1 6 1 0} [oneLine [t --allow file,channels --root $dir/root $dir/root/files.tcl]]
write root/jail.tcl {foreach p {../x /../x out/passwd sub/pw} { catch {open $p} m; puts $m }
catch {file rename files.tcl ../x} m; puts $m
}
check jail {couldn't open "../x": permission denied|couldn't open "/../x": permission denied|couldn't open "out/passwd": permission denied|couldn't open "sub/pw": permission denied|couldn't access "../x": permission denied} \
    [string map [list \n |] [t --allow file,channels --root $dir/root $dir/root/jail.tcl]]
write ev.tcl "puts \[clock format 0 -gmt 1\]\nafter 5 {set ::x 1}; vwait ::x; puts \$::x\n"
check clock-event {Thu Jan 01 00:00:00 GMT 1970 1} [oneLine [t --allow clock,event /ev.tcl]]
cd /
file delete -force $dir
if {$fails == 0} {
    puts "wasi smoke ok"
    exit 0
}
puts "wasi smoke: $fails failed"
exit 1
