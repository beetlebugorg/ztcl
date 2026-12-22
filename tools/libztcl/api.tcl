# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The C test of the import table of Python's _tkinter at one Tcl C API
# level of libztcl (ztcl#1365): tests/libztcl/tkapi.c, built against the
# real headers of the release of LEVEL.
#
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/libztcl/api.tcl LEVEL [TCLSRC]
#
# LEVEL is 8.6, 9.0, or 9.1. TCLSRC is the folder of a Tcl source release
# of that level. Without it, 8.6 uses the headers of the kit
# (packaging/libztcl/include), and 9.0 and 9.1 download tcl.h,
# tclDecls.h, tclPlatDecls.h, tclTomMath.h, and tclTomMathDecls.h of the
# tag core-9-0-4 or core-9-1-0 into a temporary folder. That download is
# the only access to the network.
#
# Steps: build libztcl at LEVEL; compile tkapi.c; compare the Tcl names
# that the object imports with the import table of the level (a
# difference fails with the names); run it on libztcl and compare the
# output with tests/libztcl/tkapi.want. At 8.6 it also runs the same
# program on the libtcl of the host when one exists, and the outputs
# must be equal.
#
# The names come from `nm -u` on Linux and macOS, and from
# `dumpbin -symbols` on Windows (set DUMPBIN to its path). CC is the C
# compiler: cc by default, `zig cc` on Windows. ZIG is the zig program.
# Exit status: 0 passed, 1 failed, 2 usage.

source [file join [file dirname [file normalize [info script]]] levels.tcl]
source $levels::root/tools/lib/fetch.tcl
lassign $argv level tclsrc
if {$level ni {8.6 9.0 9.1}} {
    puts stderr "usage: api.tcl 8.6|9.0|9.1 \[TCLSRC\]"
    exit 2
}
levels::init [levels::env ZIG zig]
set src $levels::root/tests/libztcl
set tmp $levels::tmp

# Prints a failure that ends the check.
proc stop {text {detail {}}} {
    levels::failed $text $detail
    levels::done
}

# The headers.
set inc $tmp/include
file mkdir $inc
set headers {tcl.h tclDecls.h tclPlatDecls.h tclTomMath.h tclTomMathDecls.h}
if {$tclsrc ne ""} {
    foreach h $headers {
        if {[catch {file copy $tclsrc/generic/$h $inc/$h}]} {stop "$tclsrc/generic/$h is missing"}
    }
} elseif {$level eq "8.6"} {
    set inc $levels::root/packaging/libztcl/include
} else {
    set tag [dict get {9.0 core-9-0-4 9.1 core-9-1-0} $level]
    foreach h $headers {
        if {[catch {fetch::download https://raw.githubusercontent.com/tcltk/tcl/$tag/generic/$h $inc/$h}]} {
            stop "no download of generic/$h of the tag $tag" \
                "Give TCLSRC, the folder of a Tcl $level source release, when there is no network."
        }
    }
}

# libztcl at the level.
set out [levels::build $level]
if {$out eq ""} {levels::done}

# The import table of the spec on beetlebugorg/ztk#880 with no Tk
# function, and Tcl_AttemptAlloc and Tcl_Free, which _tkinter.c of
# Python 3.14 calls as attemptckalloc and ckfree.
set want {
    Tcl_CreateInterp Tcl_DeleteInterp Tcl_Init Tcl_FindExecutable Tcl_FinalizeThread
    Tcl_CreateObjCommand Tcl_DeleteCommand Tcl_EvalFile Tcl_EvalObjEx Tcl_RecordAndEval
    Tcl_ExprString Tcl_ExprLong Tcl_ExprDouble Tcl_ExprBoolean
    Tcl_GetObjResult Tcl_SetObjResult Tcl_ResetResult Tcl_GetVar2 Tcl_GetVar2Ex Tcl_SetVar2 Tcl_SetVar2Ex Tcl_UnsetVar2
    Tcl_GetInt Tcl_GetDouble Tcl_GetDoubleFromObj Tcl_GetWideIntFromObj Tcl_NewDoubleObj Tcl_NewWideIntObj
    Tcl_GetBignumFromObj Tcl_NewBignumObj Tcl_GetObjType TclFreeObj
    Tcl_GetCurrentThread Tcl_MutexLock Tcl_MutexUnlock Tcl_ConditionWait Tcl_ConditionNotify Tcl_ConditionFinalize
    Tcl_ThreadQueueEvent Tcl_ThreadAlert Tcl_CreateTimerHandler Tcl_DeleteTimerHandler Tcl_DoOneEvent
    Tcl_NewStringObj Tcl_GetStringFromObj Tcl_NewUnicodeObj Tcl_GetUnicodeFromObj Tcl_NewByteArrayObj
    Tcl_NewListObj Tcl_ListObjLength Tcl_ListObjIndex Tcl_ListObjGetElements Tcl_SplitList Tcl_EvalObjv Tcl_GetThreadData
    TclBN_mp_init TclBN_mp_clear TclBN_mp_read_radix Tcl_AttemptAlloc Tcl_Free
}
if {!$levels::win} {lappend want Tcl_CreateFileHandler Tcl_DeleteFileHandler}
if {$level eq "8.6"} {
    lappend want Tcl_Eval Tcl_GetString Tcl_GetStringResult Tcl_AddErrorInfo Tcl_GetBoolean Tcl_GetBooleanFromObj \
        Tcl_GetByteArrayFromObj Tcl_NewIntObj Tcl_NewLongObj Tcl_StaticPackage TclBN_mp_to_unsigned_bin_n TclBN_mp_unsigned_bin_size
} else {
    lappend want Tcl_EvalEx Tcl_AppendObjToErrorInfo Tcl_GetBool Tcl_GetBoolFromObj Tcl_GetBytesFromObj Tcl_StaticLibrary \
        TclBN_mp_to_ubin TclBN_mp_ubin_size
    if {$levels::win} {lappend want TclZipfs_Mount Tcl_Char16ToUtfDString Tcl_DStringInit Tcl_DStringFree}
}
set want [lsort -unique $want]

# The Tcl names that an object file imports.
proc imports {object} {
    set names {}
    if {$levels::win} {
        foreach line [split [levels::dumpbin symbols $object] \n] {
            if {[string match *UNDEF* $line] && [string match *External* $line]} {
                lappend names [regsub {^__imp_} [lindex [run::words $line] end] {}]
            }
        }
    } else {
        foreach line [split [exec nm -u $object] \n] {
            lappend names [regsub {^_} [lindex [run::words $line] end] {}]
        }
    }
    lsort -unique [lsearch -all -inline -regexp $names {^(Tcl|mp_)}]
}

# The object and its Tcl imports.
set object $tmp/tkapi.o
set log [levels::compile -c -I$inc -o $object $src/tkapi.c]
if {$log ne ""} {stop "$level tkapi.c does not compile cleanly" $log}
set got [imports $object]
if {![llength $got]} {stop "$level no Tcl name in the imports of the object (set DUMPBIN on Windows)"}
if {$got eq $want} {
    levels::pass "$level the object imports the [llength $want] names of the table"
} else {
    set lines {}
    foreach n $want {if {$n ni $got} {lappend lines "  not imported: $n"}}
    foreach n $got {if {$n ni $want} {lappend lines "  not in the table: $n"}}
    levels::failed "$level the imports differ from the table" [join $lines \n]
}

# Runs PROGRAM in a folder of its own, and compares its output with
# tkapi.want. The program prints the same text when it fails, so its
# status does not count.
proc compare {what program} {
    set dir $::tmp/run
    file mkdir $dir
    set text [lindex [levels::execute $dir $program] 1]
    set f [open $::tmp/got.txt wb]
    puts $f $text
    close $f
    lassign [run::go diff -u $::src/tkapi.want $::tmp/got.txt] rc diff
    if {$rc == 0} {
        levels::pass "$::level $what ([levels::oks $text] checks)"
    } else {
        levels::failed "$::level $what" $diff
    }
}

# On libztcl.
set program [levels::program tkapi $out]
set log [levels::compile -o $program $object {*}[levels::link $level $out] {*}[expr {$levels::win ? "" : "-lpthread"}]]
if {![file exists $program]} {stop "$level the program does not link" $log}
compare libztcl $program

# Links tkapi with the libtcl8.6 of the host as PROGRAM. Gives the name of
# that Tcl, or an empty string when the host has none.
proc host {program} {
    if {!$levels::win} {
        foreach name {tcl8.6 tcl} {
            lassign [run::go -err drop pkg-config --libs $name] rc libs
            if {$rc != 0} continue
            levels::compile -o $program $::object {*}[run::words $libs] -lpthread
            return [expr {[file exists $program] ? "the libtcl of pkg-config" : ""}]
        }
        return ""
    }
    # The Tcl of MSYS2 has its DLL and no import library for zig cc: one
    # comes from its exports.
    if {[catch {exec cygpath -m /mingw64/bin} bin] || ![file isfile $bin/tcl86.dll]} {return ""}
    set f [open $::tmp/tcl86.def w]
    puts $f "LIBRARY tcl86.dll\nEXPORTS\n[join [levels::exports $bin/tcl86.dll] \n]"
    close $f
    lassign [run::go $levels::zig dlltool -m i386:x86-64 -d $::tmp/tcl86.def -l $::tmp/tcl86.lib] rc
    if {$rc != 0} {return ""}
    levels::compile -o $program $::object $::tmp/tcl86.lib
    set ::env(PATH) "[file nativename $bin];$::env(PATH)"
    return [expr {[file exists $program] ? "the Tcl of MSYS2" : ""}]
}

# On the libtcl of the host, at 8.6.
if {$level eq "8.6"} {
    set program $tmp/tkapi-host[expr {$levels::win ? ".exe" : ""}]
    set name [host $program]
    if {$name ne ""} {compare $name $program} else {puts "SKIP: 8.6 no libtcl8.6 of the host"}
}
levels::done
