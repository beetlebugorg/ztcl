# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Builds the test program tests/libztcl/embed.c twice, against the
# libtcl8.6 of the host and against libztcl, and compares the output and
# the exit code of each case.
#
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/libztcl/check.tcl [LIBDIR]
#
# LIBDIR has libtcl8.6.so of `zig build libztcl` (default zig-out/lib).
# The headers and libtcl8.6 come from the tclConfig.sh of the tclsh of
# the host. TCLSH names that tclsh (default tclsh). CC names the C
# compiler (default cc).
# On Windows (Git Bash, with a tclsh86 of MSYS2 MINGW64 as TCLSH)
# LIBDIR has the tcl86t.lib of libztcl, and its tcl86t.dll is in the bin
# folder next to it. That Tcl has no headers or import library, so both
# programs use the tcl.h of libztcl, and the program of the host links an
# import library of the names it uses. Each program runs from a folder
# of its own, so it loads its own Tcl. The C library and Tcl on
# Windows end a line with CR LF, so the outputs are compared with no CR.

set here [file dirname [file normalize [info script]]]
source $here/../lib/run.tcl
source $here/../lib/cext.tcl
set win [cext::isWindows]
if {$win} {cext::init -noconfig} else {cext::init}
set root $cext::root
set tclsh $cext::tclsh
set cc $cext::cc
if {[llength $argv]} {set lib [lindex $argv 0]} else {set lib $root/zig-out/lib}
set lib [file normalize $lib]
set out [cext::tmpdir]
set src $root/tests/libztcl
if {$win} {
    set cc [concat [cext::env ZIG zig] cc -target x86_64-windows-gnu]
    set inc [list -I$root/zig-out/include]
    file mkdir $out/tcl $out/ztcl
    # The names of Tcl that embed.c uses: a link with no Tcl library
    # names each one.
    catch {exec {*}$cc -O1 {*}$inc $src/embed.c -o $out/none.exe 2>@1} msg
    set names [lsort -unique [regexp -all -inline -line {(?<=undefined symbol: __declspec\(dllimport\) ).*$} $msg]]
    # The Tcl of the host is the tcl86*.dll in the folder of its tclsh,
    # and it loads from there.
    set bin [file dirname [exec sh -c {command -v "$1"} sh $tclsh]]
    set hostdll [file tail [lindex [lsort [glob -directory $bin tcl86*.dll]] 0]]
    cext::write $out/tclhost.def "LIBRARY $hostdll\nEXPORTS\n[join $names \n]\n"
    cext::must [cext::env ZIG zig] dlltool -d $out/tclhost.def -l $out/libtclhost.a -m i386:x86-64
    cext::must {*}$cc -O1 -Wall {*}$inc $src/embed.c -o $out/tcl/embed-tcl.exe -L$out -ltclhost
    cext::must {*}$cc -O1 -Wall {*}$inc $src/embed.c -o $out/ztcl/embed-ztcl.exe -L$lib -ltcl86t
    file copy -force $lib/../bin/tcl86t.dll $out/ztcl/
    # A C package built with the stub library of the kit, for `load`.
    cext::must {*}$cc -O1 -Wall -shared -DUSE_TCL_STUBS {*}$inc $src/kit/kitext.c -o $out/kitext.dll -L$lib -ltclstub86
    set ::env(PATH) $bin:$::env(PATH)
} else {
    cext::must {*}$cc -O1 -Wall {*}$cext::include $src/embed.c -o $out/embed-tcl {*}$cext::libspec
    cext::must {*}$cc -O1 -Wall {*}$cext::include $src/embed.c -o $out/embed-ztcl -L$lib -ltcl8.6 -Wl,-rpath,$lib
    # The program of libztcl must load the libtcl8.6.so of LIBDIR.
    cext::checkLdd $out/embed-ztcl $lib
}
file copy -force $src/embed.tcl $out/embed.tcl
file copy -force $src/paths.tcl $out/paths.tcl
cext::write $out/stdin.txt "puts \[sum 4 5\]\nset x 7\nerror boom\nputs \"x \$x \[rev {1 2 3}\]\"\nproc p {} {\n  return multi\n}\nputs \[p\]\n"
cext::write $out/fail.tcl "puts start\nerror \"the end\"\n"
set fail 0
proc run {name args} {
    global out win fail
    foreach v {tcl ztcl} {
        set prog ./embed-$v
        if {$win} {set prog ./$v/embed-$v.exe}
        cext::runIn $out $prog $out/in $out/$v.out {*}$args
    }
    if {$win} {cext::stripCR $out/tcl.out $out/ztcl.out}
    if {[cext::diffFiles $name $out/tcl.out $out/ztcl.out $out "" 1 0]} {set fail 1}
}
cext::write $out/in ""
run script embed.tcl a b c
run exit embed.tcl exit 3
run error fail.tcl
run eval -eval {set out [rev [list [sum 1 2] x]]; string length $out}
run eval-error -eval {sum 1 two}
run vargs -eval {set out [vargs]}
run paths paths.tcl
run eval-code -eval {catch {error boom {} {MY CODE}} m o; set out [list $m [dict get $o -errorcode] $::errorCode]}
if {$win} {
    run load -eval {load ./kitext.dll Kitext; set out [list [kitext_sum 1 2 40] [kitext_join a {b c}] [catch {kitext_sum x} m] $m [kitext_wide hé中]]}
    run wide -eval {set out [list [wide hé中] [wide abc 4] [wide {}]]}
}
# The array env has the environment of the process, and exec passes it
# to the program with the changes of the script.
set ::env(ZT_CHECK_ENV) from-env
set echoEnv {sh -c {echo $ZT_CHECK_ENV $ZT_SET}}
if {$win} {set echoEnv {cmd.exe /c echo %ZT_CHECK_ENV% %ZT_SET%}}
run env -eval "set env(ZT_SET) set; set out \[list \$::env(ZT_CHECK_ENV) \[string trim \[exec $echoEnv\]\]\]"
file copy -force $out/stdin.txt $out/in
run stdin
file delete -force $out
exit $fail
