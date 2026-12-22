# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Moves the debug data of a Linux program into a file of its own
# (ztcl#2585).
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

set tool [objcopy]
set before [file size $program]
if {[catch {
    exec $tool --only-keep-debug $program $debug 2>@stderr
    file attributes $debug -permissions 0644
    exec $tool --strip-all --add-gnu-debuglink=$debug $program $program.stripped 2>@stderr
    file attributes $program.stripped -permissions [file attributes $program -permissions]
    file rename -force $program.stripped $program
} message]} {
    file delete $program.stripped
    puts stderr "error: $message"
    exit 1
}
puts "$program: $before bytes, now [file size $program], and [file size $debug] in $debug"
