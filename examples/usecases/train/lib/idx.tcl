# A reader for IDX files (the format of MNIST). It checks the magic number
# and the size of the file against the header.
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

# idx read PATH ?-dtype DT? ?-scale S? ?-rows N?
# Gives a tensor with the shape of the header. Only files of unsigned bytes
# are read. Each element is byte * S. With -rows, the tensor has only the
# first N rows.
proc ::ai::idx {cmd path args} {
    if {$cmd ne "read"} {error "idx: unknown subcommand \"$cmd\": use read"}
    array set o {-dtype f32 -scale 1.0 -rows -1}
    array set o $args
    set f [open $path rb]
    set data [read $f]
    close $f
    if {[string length $data] < 4} {error "idx: $path is too short"}
    binary scan $data cucucucu z0 z1 type rank
    if {$z0 != 0 || $z1 != 0 || $type != 8} {error "idx: $path is not an IDX file of unsigned bytes"}
    if {$rank < 1 || $rank > 8 || [string length $data] < 4 + 4 * $rank} {error "idx: $path has a bad header"}
    binary scan $data @4Iu$rank shape
    set n 1
    foreach d $shape {set n [expr {$n * $d}]}
    if {[string length $data] != 4 + 4 * $rank + $n} {
        error "idx: $path has [string length $data] bytes, and its header needs [expr {4 + 4 * $rank + $n}]"
    }
    if {$o(-rows) >= 0 && $o(-rows) < [lindex $shape 0]} {
        lset shape 0 $o(-rows)
        set n 1
        foreach d $shape {set n [expr {$n * $d}]}
    }
    tensor frombytes [string range $data [expr {4 + 4 * $rank}] [expr {3 + 4 * $rank + $n}]] $shape $o(-scale) $o(-dtype)
}
namespace eval ::ai {namespace export idx}
namespace import ::ai::idx
