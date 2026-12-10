# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Writes src/text/bidi_tables.zig, the tables of the bidirectional
# algorithm of ztcl::text (UAX #9, src/text/bidi.zig).
#
#   zig-out/bin/ztcl --allow file,channels --tclsh tools/gen/bidi-gen.tcl UCD_DIR | zig fmt --stdin > src/text/bidi_tables.zig
#
# UCD_DIR has these files of the Unicode Character Database (the data
# of Unicode, Inc., under the Unicode License V3):
#
# - extracted/DerivedBidiClass.txt: the Bidi_Class of each code point,
#   with the defaults of its @missing lines for the code points that
#   the data lines leave out.
# - BidiBrackets.txt: the paired brackets of rule N0.
# - BidiMirroring.txt: the mirrored glyph of a character of an odd
#   level (rule L4).
#
# The classes go in `classes`, one entry for each run of code points
# with one class, in order: the first code point shifted left 5 bits,
# with the class in the low 5 bits.

set CLASSES {L R AL EN ES ET AN CS NSM BN B S WS ON LRE LRO RLE RLO PDF LRI RLI FSI PDI}
set LONG {Left_To_Right Right_To_Left Arabic_Letter European_Number European_Separator
    European_Terminator Arabic_Number Common_Separator Nonspacing_Mark Boundary_Neutral
    Paragraph_Separator Segment_Separator White_Space Other_Neutral Left_To_Right_Embedding
    Left_To_Right_Override Right_To_Left_Embedding Right_To_Left_Override Pop_Directional_Format
    Left_To_Right_Isolate Right_To_Left_Isolate First_Strong_Isolate Pop_Directional_Isolate}
set N 0x110000

proc readFile {path} {
    set f [open $path rb]
    fconfigure $f -encoding utf-8
    set data [read $f]
    close $f
    return $data
}

# The data lines of a UCD file: a list of {lo hi fields}.
proc ranges {data} {
    set out {}
    foreach line [split $data \n] {
        set i [string first # $line]
        if {$i >= 0} {set line [string range $line 0 $i-1]}
        set line [string trim $line]
        if {$line eq ""} continue
        set parts [lmap p [split $line ";"] {string trim $p}]
        set r [split [lindex $parts 0] .]
        lappend out [list [scan [lindex $r 0] %x] [scan [lindex $r end] %x] [lrange $parts 1 end]]
    }
    return $out
}

proc main {ucd} {
    global CLASSES LONG N
    set data [readFile [file join $ucd extracted DerivedBidiClass.txt]]
    # The class of each code point: the @missing defaults in their
    # order, then the data lines.
    set cls [lrepeat $N -1]
    foreach line [split $data \n] {
        if {![regexp {^# @missing: ([0-9A-F]+)\.\.([0-9A-F]+); (\w+)} $line -> lo hi name]} continue
        set v [lsearch -exact $LONG $name]
        if {$v < 0} {error "no class $name"}
        for {set cp [scan $lo %x]} {$cp <= [scan $hi %x]} {incr cp} {lset cls $cp $v}
    }
    foreach r [ranges $data] {
        lassign $r lo hi f
        set v [lsearch -exact $CLASSES [lindex $f 0]]
        if {$v < 0} {error "no class [lindex $f 0]"}
        for {set cp $lo} {$cp <= $hi} {incr cp} {lset cls $cp $v}
    }
    set runs {}
    set last -1
    for {set cp 0} {$cp < $N} {incr cp} {
        set v [lindex $cls $cp]
        if {$v < 0} {error "no class for [format %04X $cp]"}
        if {$v != $last} {
            lappend runs [expr {$cp << 5 | $v}]
            set last $v
        }
    }
    set brackets {}
    foreach r [ranges [readFile [file join $ucd BidiBrackets.txt]]] {
        lassign $r lo hi f
        lappend brackets [list $lo [scan [lindex $f 0] %x] [expr {[lindex $f 1] eq "o" ? 1 : 0}]]
    }
    set mirrors {}
    foreach r [ranges [readFile [file join $ucd BidiMirroring.txt]]] {
        lassign $r lo hi f
        lappend mirrors [list $lo [scan [lindex $f 0] %x]]
    }
    regexp {DerivedBidiClass-([0-9.]+)\.txt} $data -> version

    puts "//! The tables of the bidirectional algorithm of ztcl::text, from the"
    puts "//! Unicode Character Database $version. tools/gen/bidi-gen.tcl writes"
    puts "//! this file. Do not edit it."
    puts "//!"
    puts "//! `classes` has one entry for each run of code points with one"
    puts "//! Bidi_Class: the first code point << 5 | the class (`Class` of"
    puts "//! bidi.zig). `brackets` has each paired bracket: the code point, its"
    puts "//! pair, and 1 for an opening bracket. `mirrors` has each code point"
    puts "//! with a mirrored glyph, and that glyph. All three are in the order"
    puts "//! of the code points."
    puts "//!"
    puts "//! Copyright (c) 2026 Jeremy Collins"
    puts "//! SPDX-License-Identifier: BSD-2-Clause AND Unicode-3.0"
    puts ""
    puts "pub const classes = \[_\]u32\{"
    for {set i 0} {$i < [llength $runs]} {incr i 8} {
        puts "    [join [lmap v [lrange $runs $i [expr {$i + 7}]] {format 0x%07x $v}] {, }],"
    }
    puts "\};"
    puts ""
    puts "pub const brackets = \[_\]\[3\]u32\{"
    foreach b $brackets { puts "    .\{ [format 0x%04X [lindex $b 0]], [format 0x%04X [lindex $b 1]], [lindex $b 2] \}," }
    puts "\};"
    puts ""
    puts "pub const mirrors = \[_\]\[2\]u32\{"
    foreach m $mirrors { puts "    .\{ [format 0x%04X [lindex $m 0]], [format 0x%04X [lindex $m 1]] \}," }
    puts "\};"
    puts stderr "classes [llength $runs], brackets [llength $brackets], mirrors [llength $mirrors]"
}
main [lindex $argv 0]
