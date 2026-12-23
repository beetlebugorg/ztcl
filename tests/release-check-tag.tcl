# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Tests tools/release/check-tag.tcl with a git repository of the test: a
# tag as tools/release/tag.tcl makes it passes; a tag on a branch off
# main, a tag that also changes another file, a tag that lacks a generated
# file, a tag on a merge, and a tag in the middle of a branch that main
# merged fail.
#
#   tclsh tests/release-check-tag.tcl

set src [file dirname [file dirname [file normalize [info script]]]]
set tmp [file join [expr {[info exists env(TMPDIR)] ? $env(TMPDIR) : "/tmp"}] check-tag.[pid]]
file delete -force $tmp
file mkdir $tmp/repo/tools/release
foreach f {check-tag.tcl bindings.tcl} { file copy $src/tools/release/$f $tmp/repo/tools/release/ }
cd $tmp/repo
set bad 0
proc g {args} { string trim [exec git -c user.name=t -c user.email=t@t -c core.autocrlf=false {*}$args] }
proc put {path text} { file mkdir [file dirname $path]; set f [open $path wb]; puts -nonewline $f $text; close $f }
proc check {name want args} {
    set rc 0
    if {[catch {exec tclsh tools/release/check-tag.tcl {*}$args} out opts]} {
        set code [dict get $opts -errorcode]
        set rc [expr {[lindex $code 0] eq "CHILDSTATUS" ? [lindex $code 2] : -1}]
    }
    if {$rc != $want} { puts "FAIL $name: exit $rc: $out"; incr ::bad } else { puts "ok $name" }
}

g init -q -b main
put src/a.zig "const a = 1;\n"
put .gitignore "include/\nbindings/\n"
g add -A
g commit -q -m main
g update-ref refs/remotes/origin/main HEAD
set main [g rev-parse HEAD]

# A tag commit on top of BASE: the generated files, then the script.
proc tagged {name base {extra {}}} {
    g checkout -q --detach $base
    foreach f [releaseBindings] { put $f "// $f\n" }
    g add -f {*}[releaseBindings]
    eval $extra
    g commit -q -m $name
    g tag $name
    g checkout -q main
}
source tools/release/bindings.tcl
tagged v1.0.0 $main
check "a tag of tools/release/tag.tcl" 0 v1.0.0

g checkout -q -b release
put src/a.zig "const a = 2;\n"
g commit -q -am fix
set off [g rev-parse HEAD]
g checkout -q main
tagged v1.0.1 $off
check "a tag on a branch off main" 1 v1.0.1

tagged v1.0.2 $main {put src/a.zig "const a = 3;\n"; g add src/a.zig}
check "a tag that changes another file" 1 v1.0.2

tagged v1.0.3 $main {g rm -q --cached [lindex [releaseBindings] 0]}
check "a tag that lacks a generated file" 1 v1.0.3

g checkout -q --detach $main
foreach f [releaseBindings] { put $f "// $f\n" }
g add -f {*}[releaseBindings]
g commit -q -m merge-parent
g checkout -q main
g merge -q --no-ff -m merge [g rev-parse HEAD@{1}]
g tag v1.0.4
g reset -q --hard $main
check "a tag on a merge" 1 v1.0.4

# A branch that landed as a merge: its first commit is an ancestor of
# main, and never was main.
g checkout -q -b side $main
put src/b.zig "const b = 1;\n"
g add src/b.zig
g commit -q -m side-1
set mid [g rev-parse HEAD]
put src/b.zig "const b = 2;\n"
g commit -q -am side-2
g checkout -q main
g merge -q --no-ff -m "merge side" side
g update-ref refs/remotes/origin/main HEAD
tagged v1.0.5 $mid
check "a tag in the middle of a merged branch" 1 v1.0.5
tagged v1.0.6 [g rev-parse HEAD]
check "a tag on the merge commit of main" 0 v1.0.6

check "a wrong call" 2

cd $src
file delete -force $tmp
puts [expr {$bad ? "$bad failed" : "ok: all cases"}]
exit [expr {$bad != 0}]
