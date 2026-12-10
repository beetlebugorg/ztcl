# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Writes the slots of the four stubs tables of one Tcl release (8.6, 9.0,
# or 9.1), and the area and the signature of each public slot. The layout comes from the C
# preprocessor on the Tcl 8.6 headers, so the slot numbers are the
# numbers of the Unix build. The two platform tables of Windows differ:
# a second pass with the headers of win/ gives `plat_win` and
# `int_plat_win`. Only the slot numbers and the field names go into the
# output.
#
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/cext/stubs.tcl TCL_SRC > src/cext/slots.zig
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/cext/stubs.tcl TCL_SRC 9.0 > src/cext/slots_9_0.zig
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/cext/stubs.tcl TCL_SRC 9.1 > src/cext/slots_9_1.zig
#
# TCL_SRC is a source tree of the release, such as the one of
# `tools/fetch-tcl.sh core-9-0-3`. The signature of a public slot is one
# letter for the result, then one letter for each parameter:
#   i  int          z  Tcl_Size (int in Tcl 8.6, ptrdiff_t in Tcl 9)
#   I  int *        Z  Tcl_Size *
#   v  void         .  the ... of a variadic function
#   o  any other type
# src/cext/abi.zig checks the Zig function of each slot against it.
#
# CC names the C compiler of the Unix pass (default cc), and WIN_CC the
# one of the Windows pass (default zig cc -target x86_64-windows-gnu).

set tcl [lindex $argv 0]
set version [expr {[llength $argv] > 1 ? [lindex $argv 1] : "8.6"}]
if {$version ni {8.6 9.0 9.1}} {
    puts stderr "usage: stubs.tcl TCL_SRC ?8.6|9.0|9.1?"
    exit 2
}
set hc "#include <tclInt.h>\n#include <tclIntPlatDecls.h>\n#include <tclPlatDecls.h>\n"
set cc [expr {[info exists env(CC)] ? $env(CC) : "cc"}]
set wincc [expr {[info exists env(WIN_CC)] ? $env(WIN_CC) : "zig cc -target x86_64-windows-gnu"}]
set s [exec {*}$cc -E -P -DHAVE_UNISTD_H -DHAVE_SYS_PARAM_H -DHAVE_STDINT_H \
    -DHAVE_INTTYPES_H -DHAVE_LIMITS_H -DHAVE_STDLIB_H -DHAVE_STRING_H \
    -I$tcl/generic -I$tcl/unix -x c - << $hc]
set win [exec {*}$wincc -E -P -I$tcl/generic -I$tcl/win -x c - << $hc]

# The text x with each `__attribute__ ((...))`, with its nested
# parentheses, removed. Tcl 9 puts one before a slot (TCL_NORETURN) and
# one after it (the printf format), as in `Tcl_Panic`.
proc noattr {x} {
    while {[set at [string first __attribute__ $x]] >= 0} {
        set i [string first ( $x $at]
        if {$i < 0} break
        set depth 0
        for {set j $i} {$j < [string length $x]} {incr j} {
            switch -- [string index $x $j] {
                ( {incr depth}
                ) {if {[incr depth -1] == 0} break}
            }
        }
        set x [string replace $x $at $j]
    }
    return [string trim [regsub -all {\s+} $x " "]]
}

# The field names of the struct T, with null for a reserved slot.
proc fields {t src} {
    if {![regexp "typedef struct $t \\{(.*?)\\} $t;" $src - body]} {
        error "no table $t"
    }
    set out {}
    set n 0
    foreach x [split $body ";"] {
        if {[string trim $x] eq ""} continue
        if {[incr n] <= 2} continue
        set x [regsub -all {\s+} [string trim $x] " "]
        set x [noattr $x]
        if {![regexp {^(.*?)\(\s*\*\s*(\w+)\)\s*\((.*)\)$} $x - ret name plist]} {
            error "slot [expr {$n - 3}] of $t: no function pointer in \"$x\""
        }
        if {[string match reserved* $name]} {
            lappend out null
        } else {
            lappend out [list [string toupper [string index $name 0]][string range $name 1 end] [sig $ret $plist]]
        }
    }
    return $out
}

# The letter of one C type with no parameter name.
proc kind {t} {
    set t [string map {const "" TCL_NORETURN "" volatile "" struct ""} $t]
    set t [string trim [regsub -all {\s*\*\s*} [regsub -all {\s+} $t " "] "*"]]
    switch -- $t {
        int {return i}
        Tcl_Size {return z}
        int* {return I}
        Tcl_Size* {return Z}
        void {return v}
        ... {return .}
        default {return o}
    }
}

# The type of one parameter: the text with no name at the end.
proc paramType {p} {
    set p [string trim $p]
    if {[string match *(* $p]} {return "(*)"}
    if {$p in {void ...}} {return $p}
    regsub {\[\d*\]$} $p "*" p
    if {[regexp {^(.*[\s*])\w+$} $p - t]} {return $t}
    return $p
}

# The signature of a slot: the result, then each parameter. The commas
# of a parameter that is a function pointer do not split.
proc sig {ret plist} {
    set ps {}
    set cur ""
    set depth 0
    foreach ch [split $plist ""] {
        if {$ch eq "("} {incr depth} elseif {$ch eq ")"} {incr depth -1}
        if {$ch eq "," && $depth == 0} {lappend ps $cur; set cur ""; continue}
        append cur $ch
    }
    if {[string trim $cur] ne ""} {lappend ps $cur}
    if {[llength $ps] == 1 && [string trim [lindex $ps 0]] eq "void"} {set ps {}}
    set s [kind $ret]
    foreach p $ps {append s [kind [paramType $p]]}
    return $s
}

# The first rule that matches the name without its "Tcl_" prefix gives
# the area. The order of the rules matters.
set rules {
    {memory} {(Attempt)?(Alloc|Free|Realloc)|(Attempt)?DbCk\w+|DumpActiveMemory|ValidateAllMemory|InitMemory|Preserve|Release|EventuallyFree}
    {threads} {Mutex\w+|Condition\w+|CreateThread|JoinThread|ExitThread|FinalizeThread|GetCurrentThread|GetThreadData|\w*ThreadExitHandler|GetAllocMutex}
    {errors} {Panic(VA)?|SetPanicProc|Add(Obj)?ErrorInfo|AppendObjToErrorInfo|Set(Obj)?ErrorCode(VA)?|Background(Error|Exception)|PosixError|Errno(Id|Msg)|[GS]etErrno|Signal(Id|Msg)|LogCommandInfo|[GS]etErrorLine|[GS]etReturnOptions|WrongNumArgs|AllowExceptions}
    {lists and dicts} {ListObj\w+|(Db)?New(List|Dict)Obj|SetListObj|DictObj\w+|SplitList|Merge|Scan(Counted)?Element|Convert(Counted)?Element|Concat(Obj)?}
    {zlib} {Zlib\w+}
    {events} {(Create|Delete)FileHandler|SetTimer\w*|Sleep\w*|WaitForEvent\w*|\w*TimerHandler\w*|DoWhenIdle|CancelIdleCall|\w*EventSource|QueueEvent|ServiceEvent|ServiceAll|DeleteEvents|DoOneEvent|SetMaxBlockTime\w*|\w*ServiceMode\w*|\w*Notifier|ThreadQueueEvent|ThreadAlert|SetMainLoop|GetTime|GetDayTime|GetMonotonicTime|SetTimeProc|QueryTimeProc|Async\w+}
    {channels} {\w*Channel\w*|Close(Ex)?|Eof|Flush|Gets(Obj)?|Read(Raw|Chars)?|Write(Raw|Chars|Obj)?|Ungets|Seek(Old)?|Tell(Old)?|Input(Blocked|Buffered)|OutputBuffered|GetOpenFile|OpenTcp\w+|CreatePipe|DetachPids|ReapDetachedProcs|WaitPid|(Create|Delete)CloseHandler}
    {filesystem} {FS\w+|Get\w+FromStat|AllocStatBuf|Access|Stat|GetCwd|Chdir|JoinPath|SplitPath|GetPathType|TranslateFileName}
    {strings and encodings} {Utf\w+|UniChar\w+|NumUtfChars|\w*Encoding\w*|ExternalToUtf\w*|(New|Set)UnicodeObj|GetCharLength|GetUniChar|GetUnicode\w*|GetRange|AppendUnicodeToObj|String(Case)?Match|Backslash|DString\w+|Format|AppendFormatToObj|ObjPrintf|AppendPrintfToObj|AppendLimitedToObj|PrintDouble|RegExp\w+|GetRegExpFromObj}
    {namespaces} {\w*Namespace\w*|AppendExportList|Export|Import|ForgetImport|\w*Ensemble\w*}
    {packages} {Pkg\w+|StaticPackage|GetVersion|RegisterConfig|LoadFile|FindSymbol|FindExecutable|GetNameOfExecutable|SourceRCFile|[SG]etStartupScript|Init}
    {scripts and results} {Eval\w*|GlobalEval\w*|VarEval\w*|RecordAndEval\w*|Expr\w*|SubstObj|NR\w+|Parse\w+|EvalTokens\w*|FreeParse|CommandComplete|\w*Result\w*|AppendElement|(Save|Restore|Discard)InterpState|CancelEval|Canceled}
    {variables} {\w*Var\w*}
    {hash tables} {\w*HashTable|\w*HashEntry|HashStats|\w*AssocData}
    {interps and commands} {Create(Alias|Obj)\w*|GetAliasObj|ProcObjCmd|CreateObjTrace|GetCommandFromObj}
    {objects} {\w*Obj\w*|GetBoolean|GetDouble|GetInt|InvalidateStringRep|GetString|AppendAllObjTypes|ConvertToType|Db(Decr|Incr)RefCount|DbIsShared|FreeObj|\w*Bignum\w*|AppendToObj|AppendStringsToObj(VA)?|SetByteArrayLength}
    {interps and commands} {\w+}
}
set areas {}
foreach {a r} $rules {
    if {$a ni $areas} {lappend areas $a}
}
proc area {n} {
    global rules
    regsub {^Tcl_?} $n {} b
    foreach {a r} $rules {
        if {[regexp "^(?:$r)\$" $b]} {return $a}
    }
}
proc ident {a} {string map {" " _} $a}

set pub [fields TclStubs $s]
puts "//! The slots of the four stubs tables of Tcl $version, from the Unix headers,
//! and the two platform tables of Windows (`plat_win`, `int_plat_win`).
//! `tools/cext/stubs.tcl` writes this file. A null slot is reserved.
//! Each public slot has the area of its group of the build-out, and the
//! signature of its integer types (the letters are in stubs.tcl).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
"
if {$version ne "8.6"} {
    puts "const slots = @import(\"slots.zig\");\nconst Slot = slots.Slot;\n"
} else {
puts "pub const Area = enum \{"
foreach a $areas {puts "    [ident $a],"}
puts ""
puts "    pub fn label(a: Area) \[\]const u8 \{"
puts "        return switch (a) \{"
foreach a $areas {puts "            .[ident $a] => \"$a\","}
puts "        \};"
puts "    \}"
puts "\};"
puts ""
puts "pub const Slot = struct \{ name: \[\]const u8, area: Area, sig: \[\]const u8 \};"
puts ""
}
puts "pub const public = \[_\]?Slot\{"
foreach x $pub {
    if {$x eq "null"} {
        puts "    null,"
    } else {
        lassign $x n sg
        puts "    .\{ .name = \"$n\", .area = .[ident [area $n]], .sig = \"$sg\" \},"
    }
}
puts "\};"
foreach {t k src} [list TclIntStubs internal $s TclPlatStubs plat $s TclIntPlatStubs int_plat $s \
        TclPlatStubs plat_win $win TclIntPlatStubs int_plat_win $win] {
    puts ""
    set fs [fields $t $src]
    if {![llength $fs]} {
        puts "pub const $k = \[_\]?\[\]const u8\{\};"
        continue
    }
    puts "pub const $k = \[_\]?\[\]const u8\{"
    foreach x $fs {
        if {$x eq "null"} {puts "    null,"} else {puts "    \"[lindex $x 0]\","}
    }
    puts "\};"
}
