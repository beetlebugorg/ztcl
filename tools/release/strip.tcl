# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Moves the debug data of a Linux program or shared library into a file
# of its own (ztcl#2585).
#
#   tclsh tools/release/strip.tcl PROGRAM DEBUG-FILE
#
# DEBUG-FILE gets the symbols and the DWARF sections of PROGRAM, and
# PROGRAM loses them. PROGRAM also gets the section .gnu_debuglink: the
# name and the CRC of DEBUG-FILE. With that file next to the program, gdb
# and the crash report of the program itself read the names and the lines
# from it. Without it, a crash report has the addresses only. The code and
# the data do not move, so the addresses of a report fit the file.
#
# The script fails when a section that the loader maps has other bytes
# after the strip. So a library keeps its dynamic symbol table whole.
#
# The tool is llvm-objcopy (LLVM_OBJCOPY names it, or the PATH has it, also
# with a version suffix), which reads the programs of each CPU, or else the
# objcopy of the system.
# Exit status: 1 on a failure, 2 on a wrong call.

if {[llength $argv] != 2} {
    puts stderr "usage: strip.tcl PROGRAM DEBUG-FILE"
    exit 2
}
lassign $argv program debug

proc objcopy {} {
    if {[info exists ::env(LLVM_OBJCOPY)] && $::env(LLVM_OBJCOPY) ne ""} {return $::env(LLVM_OBJCOPY)}
    set found [auto_execok llvm-objcopy]
    if {$found ne ""} {return [lindex $found 0]}
    set found [lsort -dictionary [glob -nocomplain /usr/bin/llvm-objcopy-* /usr/lib/llvm-*/bin/llvm-objcopy]]
    if {[llength $found]} {return [lindex $found end]}
    set found [auto_execok objcopy]
    if {$found eq ""} {
        puts stderr "error: no llvm-objcopy and no objcopy: install LLVM"
        exit 1
    }
    return [lindex $found 0]
}

# The sections of a 64-bit ELF file that the loader maps: a dict of the
# name, or for a section with no bytes in the file its size.
proc mapped {path} {
    set f [open $path rb]
    set d [read $f]
    close $f
    binary scan $d @40wu shoff
    binary scan $d @58sususu size count names
    set rows {}
    for {set i 0} {$i < $count} {incr i} {
        binary scan $d @[expr {$shoff + $i * $size}]iuiuwuwuwuwu name type flags va off len
        lappend rows [list $name $type $flags $va $off $len]
    }
    set base [lindex $rows $names 4]
    set out [dict create]
    foreach r $rows {
        lassign $r name type flags va off len
        # SHF_ALLOC. SHT_NOBITS has no bytes.
        if {!($flags & 2)} continue
        set at [expr {$base + $name}]
        set name [string range $d $at [expr {[string first \0 $d $at] - 1}]]
        set bytes [expr {$type == 8 ? "" : [string range $d $off [expr {$off + $len - 1}]]}]
        dict set out $name [list $va $len $bytes]
    }
    return $out
}

set tool [objcopy]
set before [file size $program]
if {[catch {
    exec $tool --only-keep-debug $program $debug 2>@stderr
    file attributes $debug -permissions 0644
    exec $tool --strip-all --add-gnu-debuglink=$debug $program $program.stripped 2>@stderr
    set old [mapped $program]
    set new [mapped $program.stripped]
    if {[dict keys $old] ne [dict keys $new]} {error "the strip changed the list of the mapped sections"}
    foreach name [dict keys $old] {
        if {[dict get $old $name] ne [dict get $new $name]} {error "the strip changed the section $name"}
    }
    file attributes $program.stripped -permissions [file attributes $program -permissions]
    file rename -force $program.stripped $program
} message]} {
    file delete $program.stripped $debug
    puts stderr "error: $message"
    exit 1
}
puts "$program: $before bytes, now [file size $program], and [file size $debug] in $debug"
