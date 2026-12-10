# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Checks the DLLs that a Windows program loads at its start. ztcl and ztk
# share this file (tools/shared.sha256 of ztk).
#
#   tclsh tools/pe-imports.tcl ?-list? FILE...
#
# It reads the import table and the table of delay-loaded DLLs of each PE
# file (an .exe or a .dll), and fails when a DLL of the import table is
# not in ci/windows-imports.txt. A DLL of the import table loads before
# the program runs: when a Windows has no such DLL, the program does not
# start, and the loader looks for it in the folder of the program, the
# current folder, and PATH. So each DLL there must be one that each
# supported Windows has. A DLL of an optional feature of Windows loads at
# its first use from the folder of the system (LoadLibraryExW with
# LOAD_LIBRARY_SEARCH_SYSTEM32).
#
# With -list, it prints the DLLs of each file and checks nothing.
#
# The format is the PE/COFF specification of Microsoft: the optional
# header, its data directories 1 (import) and 13 (delay import), and the
# section table. It runs in tclsh 8.6 or later, and in ztcl with
# --allow file,channels.

namespace eval pe {
    variable allowFile [file join [file dirname [file dirname [file normalize [info script]]]] ci windows-imports.txt]
}

proc pe::u32 {d at} {
    set at [expr {$at}]
    binary scan $d @${at}iu v
    return $v
}

proc pe::u16 {d at} {
    set at [expr {$at}]
    binary scan $d @${at}su v
    return $v
}

# The two lists of a PE file: the DLLs of the import table, and the DLLs
# of the table of delay-loaded DLLs.
proc pe::imports {path} {
    set fh [open $path rb]
    set d [read $fh]
    close $fh
    if {[string range $d 0 1] ne "MZ"} {error "$path: not a PE file"}
    set pe [u32 $d 0x3c]
    if {[string range $d $pe [expr {$pe + 3}]] ne "PE\0\0"} {error "$path: not a PE file"}
    set nsec [u16 $d [expr {$pe + 6}]]
    set optSize [u16 $d [expr {$pe + 20}]]
    set opt [expr {$pe + 24}]
    set dirs [expr {$opt + ([u16 $d $opt] == 0x20b ? 112 : 96)}]
    set secs {}
    for {set i 0} {$i < $nsec} {incr i} {
        set s [expr {$opt + $optSize + $i * 40 + 8}]
        binary scan $d @${s}iuiuiuiu vsize va rsize raw
        lappend secs [list $va [expr {max($vsize, $rsize)}] $raw]
    }
    set out {}
    foreach {index entry nameAt} {1 20 12 13 32 4} {
        set list {}
        set rva [u32 $d [expr {$dirs + $index * 8}]]
        if {$rva != 0} {
            set o [Offset $path $secs $rva]
            while {[set n [u32 $d [expr {$o + $nameAt}]]] != 0} {
                set at [Offset $path $secs $n]
                set end [string first \0 $d $at]
                lappend list [string range $d $at [expr {$end - 1}]]
                incr o $entry
            }
        }
        lappend out $list
    }
    return $out
}

# The file offset of an RVA, through the section table.
proc pe::Offset {path secs rva} {
    foreach s $secs {
        lassign $s va size raw
        if {$va <= $rva && $rva < $va + $size} {return [expr {$raw + $rva - $va}]}
    }
    error [format "%s: RVA %#x in no section" $path $rva]
}

proc pe::main {argv} {
    variable allowFile
    set listing [expr {[lindex $argv 0] eq "-list"}]
    set files [expr {$listing ? [lrange $argv 1 end] : $argv}]
    if {![llength $files]} {
        puts stderr "usage: tools/pe-imports.tcl ?-list? FILE..."
        return 2
    }
    set allow {}
    set fh [open $allowFile]
    foreach line [split [read $fh] \n] {
        set line [string trim [lindex [split $line #] 0]]
        if {$line ne ""} {lappend allow [string tolower $line]}
    }
    close $fh
    set bad 0
    foreach f $files {
        lassign [imports $f] load delay
        set load [lsort -nocase $load]
        if {$listing} {
            puts "$f: [join $load]"
            if {[llength $delay]} {puts "$f: delay-loaded: [join [lsort -nocase $delay]]"}
            continue
        }
        foreach dll $load {
            if {[string tolower $dll] ni $allow} {
                puts "$f: $dll loads at the start and is not in ci/windows-imports.txt"
                incr bad
            }
        }
        if {!$bad} {puts "$f: [llength $load] DLLs at the start, each in the list"}
    }
    return [expr {$bad ? 1 : 0}]
}

exit [pe::main $argv]
