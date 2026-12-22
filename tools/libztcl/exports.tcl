# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Builds libztcl at each Tcl C API level (-Dtcl-api, ztcl#1360) and checks
# its exported names: a name of the stubs tables of one level only is an
# export of that level only. On Windows it also checks libtommath.dll of
# the levels 9.0 and 9.1.
#
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/libztcl/exports.tcl [ZIG]
#
# The names come from `nm -D --defined-only` on Linux, `nm -gU` on macOS,
# and `dumpbin -exports` on Windows (set DUMPBIN to its path).
# Exit status: 0 passed, 1 failed.

source [file join [file dirname [file normalize [info script]]] levels.tcl]
levels::init [expr {[llength $argv] ? [lindex $argv 0] : "zig"}]

# Checks that the list NAMES has (or lacks) each name of ARGS.
proc expect {what names want args} {
    foreach n $args {
        set got [expr {$n in $names ? "has" : "lacks"}]
        if {$got eq $want} {levels::pass "$what $want $n"} else {levels::failed "$what $got $n"}
    }
}

set rules {
    8.6 has {Tcl_Eval Tcl_StaticPackage TclBN_mp_init TclBN_mp_to_unsigned_bin_n TclBN_mp_unsigned_bin_size}
    8.6 lacks {Tcl_GetBoolFromObj mp_init TclBN_mp_to_ubin}
    9.0 has {Tcl_EvalEx Tcl_GetBoolFromObj Tcl_GetString TclZipfs_Mount mp_init TclBN_mp_to_ubin}
    9.0 lacks {Tcl_Eval Tcl_StaticPackage Tcl_GetMonotonicTime}
    9.1 has {Tcl_GetMonotonicTime Tcl_IsEmpty mp_init TclBN_mp_to_ubin}
    9.1 lacks {Tcl_GetString Tcl_GetBoolean}
}
foreach level {8.6 9.0 9.1} {
    set out [levels::build $level]
    if {$out eq ""} continue
    if {$levels::win} {
        set lib $out/bin/[levels::dll $level].dll
    } else {
        set lib $out/lib/libtcl$level[expr {$levels::mac ? ".dylib" : ".so"}]
    }
    set names [levels::exports $lib]
    puts "$level: [llength $names] names"
    foreach {l want list} $rules {
        if {$l eq $level} {expect $level $names $want {*}$list}
    }
    if {!$levels::win} continue
    # libtommath.dll of the 9 levels on Windows (ztcl#1363).
    set dll $out/bin/libtommath.dll
    if {$level eq "8.6"} {
        if {[file exists $dll]} {levels::failed "8.6 has libtommath.dll"}
        continue
    }
    if {![file isfile $dll]} {
        levels::failed "$level has no libtommath.dll"
        continue
    }
    set names [levels::exports $dll]
    expect "$level libtommath.dll" $names has mp_init mp_to_ubin mp_ubin_size mp_read_radix
    expect "$level libtommath.dll" $names lacks TclBN_mp_init Tcl_EvalEx
}
levels::done
