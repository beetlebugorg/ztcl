# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Shared helpers of the checks that build libztcl at the levels of the
# Tcl C API (-Dtcl-api): api.tcl, exports.tcl, and size9.tcl. Load it
# with `source`. It needs the capabilities file, channels, exec, and env.
#
# A build of a level goes into a folder of its own below levels::tmp. The
# C compiler is CC, or cc, and `zig cc` on Windows. The exported names of
# a library come from `nm` on Linux and macOS, and from `dumpbin` on
# Windows (set DUMPBIN to its path).

source [file join [file dirname [file normalize [info script]]] .. lib run.tcl]

namespace eval levels {
    variable root [file dirname [file dirname [file dirname [file normalize [info script]]]]]
    variable zig zig
    variable cc cc
    variable win 0
    variable mac 0
    variable tmp {}
    variable fail 0
}

# Finds the system and the C compiler, and makes the temp folder.
proc levels::init {zigProgram} {
    variable zig $zigProgram
    variable cc
    variable win
    variable mac
    variable tmp
    set win [expr {$::tcl_platform(platform) eq "windows"}]
    set mac [expr {$::tcl_platform(os) eq "Darwin"}]
    set cc [run::words [levels::env CC [expr {$win ? "" : "cc"}]]]
    if {![llength $cc]} {set cc [list $zig cc]}
    set tmp [run::tmpdir levels]
}

# The value of an environment variable, or a default.
proc levels::env {name default} {
    if {[info exists ::env($name)] && $::env($name) ne ""} {return $::env($name)}
    return $default
}

# Removes the temp folder and ends the script: 0 passed, 1 failed.
proc levels::done {} {
    variable tmp
    variable fail
    file delete -force $tmp
    exit $fail
}

proc levels::pass {text} {puts "PASS: $text"}

# Prints a failure, and the lines of DETAIL below it.
proc levels::failed {text {detail {}}} {
    variable fail 1
    puts "FAIL: $text"
    if {$detail ne ""} {puts $detail}
}

# Builds libztcl at LEVEL. Gives the folder of the build, or an empty
# string after a message with the end of the log.
proc levels::build {level} {
    variable root
    variable zig
    variable tmp
    set out [file join $tmp $level]
    set old [pwd]
    cd $root
    lassign [run::go $zig build libztcl -Dtcl-api=$level -p $out] rc log
    cd $old
    if {$rc == 0} {return $out}
    levels::failed "$level does not build" [run::tail $log 20]
    return ""
}

# The base name of the Tcl DLL of LEVEL on Windows. The DLL of 8.6 is
# tcl86t, the name of a Tcl with threads.
proc levels::dll {level} {
    if {$level eq "8.6"} {return tcl86t}
    return tcl[string map {. {}} $level]
}

# The arguments of the C compiler that link a program with the libztcl of
# the build OUT. On Linux and macOS the program loads it from there.
proc levels::link {level out} {
    variable win
    variable mac
    if {$win} {return [list $out/lib/[levels::dll $level].lib]}
    set ext [expr {$mac ? "dylib" : "so"}]
    return [list $out/lib/libtcl$level.$ext -Wl,-rpath,$out/lib]
}

# The path of the test program NAME. On Windows it is in the folder of
# the DLL of the build OUT.
proc levels::program {name out} {
    variable win
    variable tmp
    if {$win} {return $out/bin/$name.exe}
    return $tmp/$name
}

# Runs the C compiler. Gives its messages: an empty string is a clean
# compile, and a failure always gives a text.
proc levels::compile {args} {
    variable cc
    lassign [run::go {*}$cc {*}$args] rc log
    if {$rc != 0 && $log eq ""} {return "the C compiler exits with $rc"}
    return $log
}

# Runs PROGRAM from DIR. Gives a list of its status and its output, with
# no CR at the end of a line.
proc levels::execute {dir args} {
    set old [pwd]
    cd $dir
    set got [run::go {*}$args]
    cd $old
    return [list [lindex $got 0] [string map [list \r\n \n] [lindex $got 1]]]
}

# The count of the lines of TEXT that start with "ok".
proc levels::oks {text} {
    regexp -all -line {^ok} $text
}

# The output of dumpbin with the option OPT for FILE.
proc levels::dumpbin {opt file} {
    exec [levels::env DUMPBIN dumpbin] -nologo -$opt [file nativename $file]
}

# The exported names of a library, sorted. A name of macOS loses its
# first "_".
proc levels::exports {file} {
    variable win
    variable mac
    set names {}
    if {$win} {
        foreach {- n} [regexp -all -inline -line {^\s*\d+\s+[0-9A-Fa-f]+\s+[0-9A-F]+\s+(\S+)} [levels::dumpbin exports $file]] {
            lappend names $n
        }
    } else {
        set text [exec nm {*}[expr {$mac ? "-gU" : "-D --defined-only"}] $file]
        foreach {- n} [regexp -all -inline -line {^[0-9a-fA-F]+ \S (\S+)} $text] {
            lappend names [expr {$mac ? [regsub {^_} $n {}] : $n}]
        }
    }
    lsort -unique $names
}
