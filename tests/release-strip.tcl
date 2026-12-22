# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Tests the Linux program of a release archive and its debug file
# (tools/release/strip.tcl, ztcl#2585).
#
#   tclsh tests/release-strip.tcl PROGRAM DEBUG-FILE
#
# The program has no debug data and runs. `ztcl build` and `ztcl build
# --aot` make programs from it. A crash report has the addresses, the debug
# file gives their names and lines, and with that file next to the program
# the report has them itself.
#
# No script of a release can cause a panic on purpose. So the test makes a
# copy of the program and writes a jump at the start of the function of
# `info`: the jump goes to the panic "reached unreachable code" of the Zig
# standard library. The debug file gives the two addresses.

if {[llength $argv] != 2} {
    puts stderr "usage: release-strip.tcl PROGRAM DEBUG-FILE"
    exit 2
}
lassign $argv program debug
set program [file normalize $program]
set debug [file normalize $debug]
set tmp [file join [expr {[info exists env(TMPDIR)] ? $env(TMPDIR) : "/tmp"}] release-strip.[pid]]
file mkdir $tmp/plain $tmp/link
set bad 0

proc check {name ok {detail ""}} {
    if {$ok} {
        puts "ok   $name"
    } else {
        incr ::bad
        puts "FAIL $name: $detail"
    }
}

proc slurp {path} {
    set f [open $path rb]
    set d [read $f]
    close $f
    return $d
}

proc put {path data} {
    set f [open $path wb]
    puts -nonewline $f $data
    close $f
    file attributes $path -permissions 0755
}

# The output of a command with its errors, also of one that fails.
proc run {args} {
    catch {exec {*}$args 2>@1} out
    return $out
}

# The sections of a 64-bit ELF file: a dict of name -> {type offset size}.
proc sections {d} {
    binary scan $d @40wu shoff
    binary scan $d @58sususu size count names
    set rows {}
    for {set i 0} {$i < $count} {incr i} {
        binary scan $d @[expr {$shoff + $i * $size}]iuiuwuwuwuwu name type flags va off len
        lappend rows [list $name $type $off $len]
    }
    set base [lindex $rows $names 2]
    set out [dict create]
    foreach r $rows {
        set at [expr {$base + [lindex $r 0]}]
        dict set out [string range $d $at [expr {[string first \0 $d $at] - 1}]] [lrange $r 1 end]
    }
    return $out
}

# The address of a function in the symbol table of the debug file.
proc symbol {d sections want} {
    lassign [dict get $sections .symtab] - at len
    lassign [dict get $sections .strtab] - names total
    set text [string range $d $names [expr {$names + $total - 1}]]
    set i [string first \0$want\0 $text]
    if {$i < 0} {return ""}
    incr i
    for {set end [expr {$at + $len}]} {$at < $end} {incr at 24} {
        binary scan $d @${at}iucucusuwu name info other section value
        if {$name == $i && $section != 0} {return $value}
    }
    return ""
}

# The place in the file of an address, from the program headers.
proc offset {d addr} {
    binary scan $d @32wu phoff
    binary scan $d @54susu size count
    for {set i 0} {$i < $count} {incr i} {
        binary scan $d @[expr {$phoff + $i * $size}]iuiuwuwuwuwu type flags off va pa len
        if {$type == 1 && $va <= $addr && $addr < $va + $len} {return [expr {$addr - $va + $off}]}
    }
    error "the address $addr is in no segment"
}

set code [catch {
    set bin [slurp $program]
    set have [sections $bin]
    set data [lsearch -all -inline -regexp [dict keys $have] {^\.(debug_|symtab$|strtab$)}]
    check "the program has no debug data" [expr {$data eq ""}] $data
    check "the program names its debug file" [dict exists $have .gnu_debuglink] [dict keys $have]
    set dbg [slurp $debug]
    set dsec [sections $dbg]
    check "the debug file has the symbols and the lines" [expr {[dict exists $dsec .symtab] && [dict exists $dsec .debug_line]}] [dict keys $dsec]

    put $tmp/fib.tcl {proc fib n {expr {$n < 2 ? $n : [fib [expr {$n-1}]] + [fib [expr {$n-2}]]}}
puts [fib 20]
}
    check "a script runs" [expr {[run $program $tmp/fib.tcl] eq "6765"}]
    set out [run $program build -o $tmp/app $tmp/fib.tcl]
    check "ztcl build makes a program from it" [expr {[run $tmp/app] eq "6765"}] $out
    check "the program of ztcl build adds only the payload" [expr {[file size $tmp/app] < [file size $program] + 4096}] [file size $tmp/app]
    set out [run $program build --aot -o $tmp/aot $tmp/fib.tcl]
    check "ztcl build --aot makes a program from it" [expr {[run $tmp/aot] eq "6765" && [string match "*aot: 1 of 1 procs*" $out]}] $out

    set from [symbol $dbg $dsec cmds.cmdInfo]
    set to [symbol $dbg $dsec {debug.FullPanic((function 'defaultPanic')).reachedUnreachable}]
    if {$from eq "" || $to eq ""} {error "the debug file has no symbol of the function of info or of the panic"}
    binary scan $bin @18su cpu
    switch -- $cpu {
        62 {set jump [binary format ci 0xe9 [expr {$to - $from - 5}]]}
        183 {set jump [binary format i [expr {0x14000000 | ((($to - $from) >> 2) & 0x3ffffff)}]]}
        default {error "no jump for the CPU $cpu"}
    }
    set at [offset $bin $from]
    set crash [string replace $bin $at [expr {$at + [string length $jump] - 1}] $jump]
    put $tmp/info.tcl "info commands x\n"
    put $tmp/plain/ztcl $crash
    set report [run $tmp/plain/ztcl $tmp/info.tcl]
    set addrs [regexp -all -inline {0x[0-9a-f]+(?= in )} $report]
    check "a crash report has the panic and the addresses" [expr {[string match "*panic: reached unreachable code*" $report] && [llength $addrs] >= 5}] $report
    check "the report has no names without the debug file" [expr {![string match "*eval.zig*" $report]}] $report

    foreach {tool flag} {llvm-symbolizer --obj= addr2line -fpe} {
        if {[auto_execok $tool] eq ""} {
            puts "skip $tool decodes the addresses: no $tool on the PATH"
            continue
        }
        set out [run $tool $flag$debug {*}$addrs]
        check "$tool decodes the addresses with the debug file" [expr {[string match "*evalCmd*eval.zig:*" $out]}] $out
    }

    put $tmp/link/ztcl $crash
    file copy $debug $tmp/link/ztcl.debug
    set report [run $tmp/link/ztcl $tmp/info.tcl]
    check "the report has names and lines with ztcl.debug next to the program" [regexp {eval\.zig:\d+:\d+: 0x[0-9a-f]+ in evalCmd} $report] $report
} message]
file delete -force $tmp
if {$code} {puts "FAIL the test stopped: $message"; exit 1}
exit [expr {$bad ? 1 : 0}]
