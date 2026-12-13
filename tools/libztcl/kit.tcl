# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Checks the development kit of libztcl (docs/libztcl.md) under PREFIX,
# the --prefix of `zig build libztcl`.
#
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/libztcl/kit.tcl PREFIX [ZTCL]
#
# 1. Builds tests/libztcl/kit/kitext.c as a TEA extension is built: with
#    the variables of PREFIX/lib/tclConfig.sh and the stub library.
# 2. Builds tests/libztcl/kit/kitembed.c with `pkg-config --cflags --libs
#    tcl` of PREFIX/lib/pkgconfig.
# 3. Runs tests/libztcl/kit/kit.tcl in kitembed (on libztcl), in ZTCL (a
#    runner built with -Dcext=true), and in the tclsh of the host (on
#    the libtcl8.6 of Tcl), and compares each output with kit.want.
#
# TCLSH names the tclsh (default tclsh); a missing tclsh skips its run.

set here [file dirname [file normalize [info script]]]
source $here/../lib/run.tcl
source $here/../lib/cext.tcl
set win [cext::isWindows]
cext::init -noconfig
set root $cext::root
set prefix [file normalize [lindex $argv 0]]
set ztcl [expr {[llength $argv] > 1 ? [file normalize [lindex $argv 1]] : ""}]
set tclsh $cext::tclsh
set src $root/tests/libztcl/kit
set out [cext::tmpdir]

# A host with no cc (the container of the CI runner) gets zig cc under
# that name: tclConfig.sh names cc as the compiler and as the linker of
# a shared library.
if {[catch {exec sh -c {command -v cc}}]} {
    file mkdir $out/bin
    cext::write $out/bin/cc "#!/bin/sh\nexec [cext::env ZIG zig] cc \"\$@\"\n"
    file attributes $out/bin/cc -permissions 0755
    set ::env(PATH) $out/bin:$::env(PATH)
}

# TEA sets TCL_BIN_DIR to the folder of tclConfig.sh and sources it.
# Without it, tclConfig.sh names the prefix /usr/local.
set cfg $prefix/lib/tclConfig.sh
set ::env(TCL_BIN_DIR) $prefix/lib
set v [cext::config $cfg {TCL_CC TCL_SHLIB_CFLAGS TCL_INCLUDE_SPEC TCL_SHLIB_SUFFIX TCL_STUB_LIB_SPEC TCL_LIB_FILE TCL_VERSION}]
set cc [expr {[info exists ::env(CC)] && $::env(CC) ne "" ? $::env(CC) : [dict get $v TCL_CC]}]
set ccWords [run::words $cc]
set cflags {-O1 -Wall}
cext::must {*}$ccWords {*}$cflags -DUSE_TCL_STUBS {*}[run::words [dict get $v TCL_SHLIB_CFLAGS]] \
    {*}[run::words [dict get $v TCL_INCLUDE_SPEC]] -c $src/kitext.c -o $out/kitext.o
set ext kitext[dict get $v TCL_SHLIB_SUFFIX]
# TCL_SHLIB_LD is shell text that names CC, CFLAGS, LDFLAGS, and LIBS.
cext::must sh -c {. "$1"; CC=$2; CFLAGS="-O1 -Wall"; LDFLAGS=; LIBS=
    eval "$TCL_SHLIB_LD -o \"$3\" \"$4\" $TCL_STUB_LIB_SPEC"} sh $cfg $cc $out/$ext $out/kitext.o
cext::write $out/pkgIndex.tcl "package ifneeded kitext 1.0 \[list load \[file join \$dir $ext\] Kitext\]\n"
# The extension must not import a Tcl function: each call goes through
# the stubs table.
if {![catch {exec sh -c {command -v nm}}]} {
    set hits [regexp -all -inline -line {^.* _?(Tcl|tcl)[A-Za-z_].*$} [exec nm -u $out/$ext]]
    if {[llength $hits]} {
        foreach {line -} $hits {puts $line}
        puts "kitext imports Tcl functions"
        exit 1
    }
}

set pcpath $prefix/lib/pkgconfig
set ::env(PKG_CONFIG_PATH) $pcpath
# The flags of a package: from pkg-config, or on a host with no
# pkg-config (the container of the CI runner) from the variables and
# the lines Cflags and Libs of its .pc file.
proc pkgflags {name} {
    global pcpath
    if {![catch {exec sh -c {command -v pkg-config}}]} {
        return [run::words [exec pkg-config --cflags --libs $name]]
    }
    set vars [dict create pcfiledir $pcpath]
    set cflags {}
    set libs {}
    foreach line [split [run::read $pcpath/$name.pc] \n] {
        if {[regexp {^Cflags:(.*)$} $line - rest]} {
            set cflags [pcExpand $rest $vars]
        } elseif {[regexp {^Libs:(.*)$} $line - rest]} {
            set libs [pcExpand $rest $vars]
        } elseif {[regexp {^([a-z][A-Za-z0-9_]*)=(.*)$} $line - k val]} {
            dict set vars $k [pcExpand $val $vars]
        }
    }
    return [run::words "$cflags $libs"]
}
proc pcExpand {text vars} {
    while {[regexp {\$\{([A-Za-z0-9_]+)\}} $text m k]} {
        set val [expr {[dict exists $vars $k] ? [dict get $vars $k] : ""}]
        set text [string map [list $m $val] $text]
    }
    return $text
}
set flags [pkgflags tcl]
if {![llength $flags]} {puts "tcl.pc gives no flags"; exit 1}
if {$flags ne [pkgflags ztcl]} {puts "tcl.pc and ztcl.pc differ"; exit 1}
# On Windows the program loads the tcl86t.dll next to it, and has no
# rpath.
if {$win} {
    cext::must {*}$ccWords {*}$cflags $src/kitembed.c -o $out/kitembed.exe {*}$flags
    file copy -force $prefix/bin/[file rootname [dict get $v TCL_LIB_FILE]].dll $out/
    set embed $out/kitembed.exe
} else {
    cext::must {*}$ccWords {*}$cflags $src/kitembed.c -o $out/kitembed {*}$flags -Wl,-rpath,$prefix/lib
    cext::checkLdd $out/kitembed $prefix/lib [dict get $v TCL_LIB_FILE]
    set embed $out/kitembed
}

# The folder of the extension as the interpreters name it: a path of
# Windows there, as Git Bash names it below /tmp.
set dir $out
if {$win} {set dir [exec cygpath -m $out]}
set fail 0
proc check {name} {
    global out src win
    # Tcl on Windows ends a line of stdout with CR LF.
    if {$win} {cext::stripCR $out/$name.got}
    if {[cext::diffFiles $name $src/kit.want $out/$name.got $out "" 0 0]} {set ::fail 1}
}
cext::runTo $out/libztcl.got $embed $dir $src/kit.tcl
check libztcl
proc runScript {} {
    global out dir src
    cext::write $out/run.tcl "set dir $dir\n[run::read $src/kit.tcl]"
}
if {$ztcl ne ""} {
    runScript
    cext::runTo $out/ztcl.got $ztcl --allow cext,package,channels,file $out/run.tcl
    check ztcl
}
# The tclsh of the host loads the extension only at its own version.
set hostv ""
if {![catch {exec sh -c {command -v "$1"} sh $tclsh}]} {
    catch {set hostv [exec sh -c {echo 'puts $tcl_version' | "$1"} sh $tclsh]}
}
if {$hostv ne "" && $hostv ne [dict get $v TCL_VERSION]} {
    puts "tcl: skipped, $tclsh is Tcl $hostv"
} elseif {$hostv ne ""} {
    runScript
    cext::runTo $out/tcl.got $tclsh $out/run.tcl
    check tcl
} else {
    puts "tcl: skipped, no $tclsh"
}
file delete -force $out
exit $fail
