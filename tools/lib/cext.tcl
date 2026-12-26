# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Shared helpers of the C package checks of tools/cext/. Load it with
# `source`, after tools/lib/run.tcl. It needs the capabilities file,
# channels, exec, and env.

namespace eval cext {
    variable tclsh tclsh
    variable cc {}
    variable include {}
    variable stub {}
    variable libspec {}
    variable root [file dirname [file dirname [file dirname [file normalize [info script]]]]]
}

# The value of an environment variable, or a default.
proc cext::env {name default} {
    if {[info exists ::env($name)] && $::env($name) ne ""} {return $::env($name)}
    return $default
}

# Sets the environment of the checks, finds the C compiler, and reads
# the tclConfig.sh of the tclsh of the host. The tclsh takes its system
# encoding from the locale. A container with no LANG gives iso8859-1,
# and the text of the checks is UTF-8. The C compiler is cc, or zig cc
# when the host has no cc (the container of the self-hosted runner).
# With -noconfig, the proc does not read tclConfig.sh.
proc cext::init {args} {
    variable tclsh
    variable cc
    variable include
    variable stub
    variable libspec
    set ::env(LANG) C.UTF-8
    set ::env(LC_ALL) C.UTF-8
    set tclsh [cext::env TCLSH tclsh]
    set cc [cext::compiler]
    if {"-noconfig" in $args} return
    set vars [cext::config [cext::hostConfig] {TCL_INCLUDE_SPEC TCL_STUB_LIB_SPEC TCL_LIB_SPEC}]
    set include [run::words [dict get $vars TCL_INCLUDE_SPEC]]
    set stub [run::words [dict get $vars TCL_STUB_LIB_SPEC]]
    set libspec [run::words [dict get $vars TCL_LIB_SPEC]]
}

# The C compiler as a list of words: CC, cc, or zig cc.
proc cext::compiler {} {
    if {[info exists ::env(CC)] && $::env(CC) ne ""} {
        return [run::words $::env(CC)]
    }
    if {![catch {exec sh -c {command -v cc}}]} {return cc}
    return [concat [cext::env ZIG zig] cc]
}

# The path of the tclConfig.sh of the tclsh of the host.
proc cext::hostConfig {} {
    variable tclsh
    set lib [exec $tclsh << {puts [info library]}]
    set cfg $lib/tclConfig.sh
    foreach c [list $cfg [file dirname [file dirname $cfg]]/tclConfig.sh \
            /usr/lib/tclConfig.sh /usr/lib/tcl8.6/tclConfig.sh \
            /usr/lib/x86_64-linux-gnu/tcl8.6/tclConfig.sh \
            /usr/local/lib/tclConfig.sh /opt/homebrew/lib/tclConfig.sh] {
        if {[file isfile $c]} {return $c}
    }
    return $cfg
}

# The values of variables of a tclConfig.sh, as a dict. The file is a
# shell file, so a shell reads it.
proc cext::config {cfg names} {
    set script {. "$1"; shift; for v; do eval "printf '%s\\n' \"\$$v\""; done}
    set lines [split [exec sh -c $script sh $cfg {*}$names] \n]
    set d {}
    foreach n $names v $lines {dict set d $n $v}
    return $d
}

# Makes a new folder for the output of a check.
proc cext::tmpdir {} {
    return [run::tmpdir cext]
}

# The names of the test packages: the arguments, or each script of
# tests/cext.
proc cext::names {names} {
    variable root
    if {[llength $names]} {return $names}
    set out {}
    foreach f [lsort [glob -tails -directory $root/tests/cext *.tcl]] {
        lappend out [file rootname $f]
    }
    return $out
}

# Runs a program with the output of this script. A failure stops the
# script with the exit code 1, as `set -e` does.
proc cext::must {args} {
    if {[catch {exec {*}$args >@stdout 2>@stderr} msg opts]} {
        exit [run::status $opts]
    }
}

# Builds a test package for tclsh with the headers and the stub library
# of the host.
proc cext::native {n out extra} {
    variable cc
    variable include
    variable stub
    variable root
    cext::must {*}$cc -shared -fPIC -O1 {*}$extra -DUSE_TCL_STUBS {*}$include \
        $root/tests/cext/$n.c -o $out/$n.so {*}$stub
}

# Writes the script of a package with the line that sets dir, in front.
proc cext::script {n out} {
    variable root
    cext::write $out/$n.tcl "set dir $out\n[run::read $root/tests/cext/$n.tcl]"
}

# Runs a command and writes its output and its error to one file. The
# exit status does not count.
proc cext::runTo {file args} {
    catch {exec {*}$args >& $file}
}

# The headers of Tcl, and the export flags, for a build to wasm32-wasi.
# Only the headers of Tcl: the folder of tcl.h can be /usr/include,
# whose C headers are those of the host and not those of WASI.
proc cext::wasmSetup {out} {
    variable include
    file mkdir $out/inc
    foreach h {tcl.h tclDecls.h tclPlatDecls.h} {
        file copy -force [string range [lindex $include 0] 2 end]/$h $out/inc/$h
    }
    set exports {}
    foreach e {buf args reply dispatch interp interp_free result precision} {
        lappend exports -Wl,--export=ztcl_cext_$e
    }
    return $exports
}

# Builds a test package to wasm32-wasi.
proc cext::wasm {n out exports} {
    variable root
    set zig [cext::env ZIG zig]
    set init [string toupper $n 0 0]_Init
    cext::must $zig cc -target wasm32-wasi -O1 -DUSE_TCL_STUBS -I$out/inc -mexec-model=reactor \
        $root/tests/cext/$n.c $root/zig-out/lib/libztclstubs.a -Wl,--export=$init {*}$exports -o $out/$n.wasm
}

# The load of a missing file: tclsh on macOS gives the text of dyld, and
# the loader of WebAssembly gives the text of Linux, so the comparison
# puts the text of Linux in place of that of dyld.
proc cext::darwinFix {file} {
    if {[exec uname -s] ne "Darwin"} return
    set text [run::read $file]
    regsub -all -line {^([0-9]+):dlopen\(([^,]*), 0x[0-9a-f]+\): tried: .*\(no such file\).*$} $text \
        {\1:couldn't load file "\2": \2: cannot open shared object file: No such file or directory} text
    cext::write $file $text
}

# Compares the output of tclsh with the output of the other run. It
# prints a line `NAME: ok (N lines)`, or the diff with the folder named
# OUT, at most LIMIT lines (0 for all). It gives 1 on a difference.
proc cext::compare {n out limit} {
    set want $out/$n.want
    if {![catch {exec diff -a -u $want $out/$n.got} diff]} {
        puts "$n: ok ([regexp -all {\n} [run::read $want]] lines)"
        return 0
    }
    set lines [split [string map [list $out OUT] $diff] \n]
    # exec adds a line for the exit status 1 of diff.
    if {[lindex $lines end] eq "child process exited abnormally"} {set lines [lrange $lines 0 end-1]}
    if {$limit} {set lines [lrange $lines 0 $limit-1]}
    puts [join $lines \n]
    return 1
}

# True on Windows under Git Bash or MSYS.
proc cext::isWindows {} {
    return [regexp {^(MINGW|MSYS)} [exec uname -s]]
}

# Writes the bytes of TEXT to a file, with no encoding and no
# translation: the text of run::read is bytes, and a write with
# `w` encoded it a second time.
proc cext::write {path text} {
    set f [open $path wb]
    puts -nonewline $f $text
    close $f
}

# Appends a line to a file.
proc cext::append {path text} {
    set f [open $path a]
    puts $f $text
    close $f
}

# Runs a program from DIR with the file IN as standard input, and writes
# its output and error to the file OUT. A last line `exit N` has the exit
# status.
proc cext::runIn {dir prog in out args} {
    set old [pwd]
    cd $dir
    set code 0
    # The `ztcl` program looks for a relative program name in the folder that it
    # started in, so the proc gives a full path.
    if {[string match ./* $prog]} {set prog [file join $dir $prog]}
    if {[catch {exec $prog {*}$args < $in >& $out} - opts]} {
        set code [run::status $opts]
    }
    cd $old
    cext::append $out "exit $code"
}

# Compares two output files. It prints `NAME: ok SUFFIX` when they are
# equal. Else it prints `NAME: differs` (when DIFFERS is 1) and the diff
# with the folder named OUT, at most LIMIT lines (0 for all). It gives 1
# on a difference.
proc cext::diffFiles {name want got out suffix differs limit} {
    if {![catch {exec diff -a -u $want $got} diff]} {
        puts "$name: ok$suffix"
        return 0
    }
    if {$differs} {puts "$name: differs"}
    set lines [split [string map [list $out OUT] $diff] \n]
    if {[lindex $lines end] eq "child process exited abnormally"} {set lines [lrange $lines 0 end-1]}
    if {$limit} {set lines [lrange $lines 0 $limit-1]}
    puts [join $lines \n]
    return 1
}

# Removes the CR of each line end of files.
proc cext::stripCR {args} {
    foreach f $args {cext::write $f [string map [list \r\n \n] [run::read $f]]}
}

# Checks that a program loads the libtcl of a folder: libtcl8.6.so, or
# another name such as libtcl9.1.so.
proc cext::checkLdd {prog lib {name libtcl8.6.so}} {
    if {[catch {exec sh -c {command -v ldd}}]} return
    if {[string first $lib/$name [exec ldd $prog]] < 0} {
        puts "[file tail $prog] does not load $lib/$name"
        exit 1
    }
}

# The flags of the package `name` in the pkgconfig folder `pcpath`: from
# pkg-config, or on a host with no pkg-config (the container of the CI
# runner) from the variables and the lines Cflags and Libs of its .pc
# file.
proc cext::pkgflags {pcpath name} {
    if {![catch {exec sh -c {command -v pkg-config}}]} {
        set ::env(PKG_CONFIG_PATH) $pcpath
        return [run::words [exec pkg-config --cflags --libs $name]]
    }
    set vars [dict create pcfiledir $pcpath]
    set cflags {}
    set libs {}
    foreach line [split [run::read $pcpath/$name.pc] \n] {
        if {[regexp {^Cflags:(.*)$} $line - rest]} {
            set cflags [cext::pcExpand $rest $vars]
        } elseif {[regexp {^Libs:(.*)$} $line - rest]} {
            set libs [cext::pcExpand $rest $vars]
        } elseif {[regexp {^([a-z][A-Za-z0-9_]*)=(.*)$} $line - k val]} {
            dict set vars $k [cext::pcExpand $val $vars]
        }
    }
    return [run::words "$cflags $libs"]
}

# Replaces each ${NAME} of a .pc file with its value.
proc cext::pcExpand {text vars} {
    while {[regexp {\$\{([A-Za-z0-9_]+)\}} $text m k]} {
        set val [expr {[dict exists $vars $k] ? [dict get $vars $k] : ""}]
        set text [string map [list $m $val] $text]
    }
    return $text
}
