# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Makes src/tls/testdata/rfc8448.txt from the text of RFC 8448.
#
#   zig-out/bin/ztcl --allow file,channels --tclsh tools/gen/rfc8448-vectors.tcl rfc8448.txt > src/tls/testdata/rfc8448.txt
#
# Fetch the RFC from https://www.rfc-editor.org/rfc/rfc8448.txt. The output
# has one line for each step of a trace and one line for each value:
#
#   S <section> <client|server> <the text of the step>
#   V <name> <hex, or - for no bytes>
#
# The page breaks of the RFC are left out. A value with no hex in the RFC,
# such as the salt "0 (all zero octets)", is written as "0".

set step_re {^   \{(client|server)\}  (.*)$}
set value_re {^      (\S.*?) \((\d+) octets\):\s*(.*)$}
set hex_re {^         ((?:[0-9a-f]{2} ?)+)$}
set section_re {^(\d+)\.  }

set f [open [lindex $argv 0] rb]
set lines [split [read $f] \n]
close $f
set section -1
set out {}
set cur -1
foreach line $lines {
    if {[string index $line 0] eq "\f" || [string match "RFC 8448*" $line] || [string match "Thomson*" $line]} continue
    if {[regexp $section_re $line - n]} {
        scan $n %d section
        set cur -1
        continue
    }
    if {$section < 3 || $section > 7} continue
    if {[regexp $step_re $line - who text]} {
        set cur -1
        set text [string trim [string trimright [string trim $text] :]]
        lappend out [list S "S $section $who $text"]
        continue
    }
    if {[regexp $value_re $line - name n rest]} {
        set rest [string trim $rest]
        if {[string match "(empty)*" $rest]} {
            set rest ""
        } elseif {[string match "0 (all zero*" $rest]} {
            set rest 0
        }
        scan $n %d n
        lappend out [list V $name $n [string map {" " ""} $rest]]
        set cur [expr {[llength $out] - 1}]
        continue
    }
    if {[string match "      salt:*" $line] && [string match "*all zero*" $line]} {
        lappend out [list V salt 0 0]
        set cur -1
        continue
    }
    if {[regexp $hex_re $line - hex] && $cur >= 0} {
        lset out $cur 3 [lindex $out $cur 3][string map {" " ""} $hex]
        continue
    }
    if {[string trim $line] eq ""} continue
    set cur -1
}
foreach o $out {
    if {[lindex $o 0] eq "S"} {
        puts [lindex $o 1]
        continue
    }
    lassign $o - name n h
    if {$h ne "0" && [string length $h] != 2 * $n} {
        puts stderr "$name: $n octets expected, [expr {[string length $h] / 2}] found"
        exit 1
    }
    if {$h eq ""} {set h -}
    puts "V [string map {" " _} $name] $h"
}
