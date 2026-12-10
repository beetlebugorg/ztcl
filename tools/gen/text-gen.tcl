# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Writes src/text/tables.zig, the break and width tables of ztcl::text.
#
#   zig-out/bin/ztcl --allow file,channels --tclsh tools/gen/text-gen.tcl UCD_DIR | zig fmt --stdin > src/text/tables.zig
#
# UCD_DIR has these files of the Unicode Character Database (the data
# of Unicode, Inc., under the Unicode License V3):
#
# - auxiliary/GraphemeBreakProperty.txt, auxiliary/WordBreakProperty.txt,
#   and auxiliary/SentenceBreakProperty.txt: the break classes of UAX #29.
# - DerivedCoreProperties.txt: Indic_Conjunct_Break and
#   Default_Ignorable_Code_Point.
# - emoji/emoji-data.txt: Extended_Pictographic, Emoji, and
#   Emoji_Presentation (UTS #51).
# - EastAsianWidth.txt: the East_Asian_Width of UAX #11.
# - extracted/DerivedGeneralCategory.txt: the general category.
#
# Each code point gets one 32-bit row of properties (see `Props` in
# src/text/seg.zig). The file keeps the distinct rows in `rows` and maps
# a code point to its row with three stages. Equal blocks are stored
# once. The script tries each block size and keeps the smallest.

set GCB {Other CR LF Control Extend ZWJ Regional_Indicator Prepend SpacingMark L V T LV LVT}
set WB {Other CR LF Newline Extend ZWJ Regional_Indicator Format Katakana Hebrew_Letter ALetter
    Single_Quote Double_Quote MidNumLet MidLetter MidNum Numeric ExtendNumLet WSegSpace}
set SB {Other CR LF Extend Sep Format Sp Lower Upper OLetter Numeric ATerm SContinue STerm Close}
set INCB {None Linker Consonant Extend}
set N 0x110000
set N [expr {$N}]

# The data lines of a UCD file: a list of {lo hi fields}.
proc ranges {path} {
    set f [open $path rb]
    fconfigure $f -encoding utf-8
    set data [read $f]
    close $f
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

proc prop {path names} {
    global N
    set out [lrepeat $N 0]
    foreach r [ranges $path] {
        lassign $r lo hi f
        set v [lsearch -exact $names [lindex $f 0]]
        if {$v < 0} {error "no class [lindex $f 0]"}
        for {set cp $lo} {$cp <= $hi} {incr cp} {lset out $cp $v}
    }
    return $out
}

proc flag {path name} {
    global N
    set out [lrepeat $N 0]
    foreach r [ranges $path] {
        lassign $r lo hi f
        if {[lindex $f 0] ne $name} continue
        for {set cp $lo} {$cp <= $hi} {incr cp} {lset out $cp 1}
    }
    return $out
}

proc arr {name typ vals perline fmt} {
    puts -nonewline "pub const $name = \[_\]$typ\{\n"
    for {set i 0} {$i < [llength $vals]} {incr i $perline} {
        puts -nonewline "    [join [lmap v [lrange $vals $i [expr {$i + $perline - 1}]] {format $fmt $v}] {, }],\n"
    }
    puts -nonewline "\};\n\n"
}

proc main {ucd} {
    global GCB WB SB INCB N
    set gcb [prop [file join $ucd auxiliary GraphemeBreakProperty.txt] $GCB]
    set wb [prop [file join $ucd auxiliary WordBreakProperty.txt] $WB]
    set sb [prop [file join $ucd auxiliary SentenceBreakProperty.txt] $SB]
    set incb [lrepeat $N 0]
    set dcp [file join $ucd DerivedCoreProperties.txt]
    foreach r [ranges $dcp] {
        lassign $r lo hi f
        if {[lindex $f 0] eq "InCB"} {
            set v [lsearch -exact $INCB [lindex $f 1]]
            for {set cp $lo} {$cp <= $hi} {incr cp} {lset incb $cp $v}
        }
    }
    set ignorable [flag $dcp Default_Ignorable_Code_Point]
    set emojidata [file join $ucd emoji emoji-data.txt]
    set ep [flag $emojidata Extended_Pictographic]
    set emoji [flag $emojidata Emoji]
    set epres [flag $emojidata Emoji_Presentation]
    set eaw [lrepeat $N 1]
    foreach r [ranges [file join $ucd EastAsianWidth.txt]] {
        lassign $r lo hi f
        switch -- [lindex $f 0] {W - F {set v 2} A {set v 3} default {set v 1}}
        for {set cp $lo} {$cp <= $hi} {incr cp} {lset eaw $cp $v}
    }
    set gc [lrepeat $N ""]
    foreach r [ranges [file join $ucd extracted DerivedGeneralCategory.txt]] {
        lassign $r lo hi f
        set v [lindex $f 0]
        for {set cp $lo} {$cp <= $hi} {incr cp} {lset gc $cp $v}
    }
    set rows [dict create]
    set order {}
    set per {}
    for {set cp 0} {$cp < $N} {incr cp} {
        set c [lindex $gc $cp]
        set alnum [expr {[string index $c 0] in {L N} ? 1 : 0}]
        # The width of one code point: 0 for marks, formats, controls,
        # default ignorables, and the medial and final jamo of Hangul;
        # 2 for East_Asian_Width W and F and for Emoji_Presentation;
        # 3 for ambiguous (one or two by the option); else 1.
        # U+00AD SOFT HYPHEN is Cf, and terminals show it in one column.
        if {$cp != 0xAD && ($c in {Mn Me Cf Cc Zl Zp} || [lindex $ignorable $cp] || [lindex $GCB [lindex $gcb $cp]] in {V T})} {
            set w 0
        } elseif {[lindex $epres $cp]} {
            set w 2
        } else {
            set w [lindex $eaw $cp]
        }
        set r [expr {[lindex $gcb $cp] | [lindex $incb $cp] << 4 | [lindex $ep $cp] << 6 | [lindex $wb $cp] << 7
            | [lindex $sb $cp] << 12 | $w << 16 | [lindex $emoji $cp] << 18 | [lindex $epres $cp] << 19 | $alnum << 20}]
        if {![dict exists $rows $r]} {
            dict set rows $r [llength $order]
            lappend order $r
        }
        lappend per [dict get $rows $r]
    }
    if {[llength $order] >= 256} {error "too many rows: [llength $order]"}
    set perb [binary format c* $per]
    # Three stages: stage1[cp >> (LEAF + MID)] is a middle block,
    # stage2[mid << MID | (cp >> LEAF) & (1 << MID) - 1] is a leaf block,
    # and stage3[leaf << LEAF | cp & (1 << LEAF) - 1] is the row.
    set best {}
    for {set lb 3} {$lb < 9} {incr lb} {
        # The leaf blocks depend on lb only.
        set leaves [dict create]
        set lid {}
        set s3 {}
        set size [expr {1 << $lb}]
        set nblk [expr {$N >> $lb}]
        for {set i 0} {$i < $nblk} {incr i} {
            set key [string range $perb [expr {$i << $lb}] [expr {(($i + 1) << $lb) - 1}]]
            if {![dict exists $leaves $key]} {
                dict set leaves $key [dict size $leaves]
                binary scan $key c* vals
                foreach v $vals {lappend s3 [expr {$v & 255}]}
            }
            lappend lid [dict get $leaves $key]
        }
        for {set mb 2} {$mb < 10} {incr mb} {
            set mids [dict create]
            set s1 {}
            set s2 {}
            set nmid [expr {[llength $lid] >> $mb}]
            for {set i 0} {$i < $nmid} {incr i} {
                set key [lrange $lid [expr {$i << $mb}] [expr {(($i + 1) << $mb) - 1}]]
                if {![dict exists $mids $key]} {
                    dict set mids $key [dict size $mids]
                    lappend s2 {*}$key
                }
                lappend s1 [dict get $mids $key]
            }
            set w1 [expr {[dict size $mids] <= 256 ? 1 : 2}]
            set w2 [expr {[dict size $leaves] <= 256 ? 1 : 2}]
            set total [expr {[llength $s1] * $w1 + [llength $s2] * $w2 + [llength $s3] + [llength $order] * 4 + 128}]
            if {![llength $best] || $total < [lindex $best 0]} {
                set best [list $total $lb $mb $s1 $s2 $s3 $w1 $w2]
            }
        }
    }
    lassign $best total lb mb s1 s2 s3 w1 w2
    puts -nonewline "//! The break and width tables of ztcl::text, from the Unicode\n"
    puts -nonewline "//! Character Database 18.0.0. tools/gen/text-gen.tcl writes this file.\n"
    puts -nonewline "//! Do not edit it.\n"
    puts -nonewline "//!\n"
    puts -nonewline "//! `rows` has each distinct row of properties (`Props` of seg.zig).\n"
    puts -nonewline "//! The row of a code point is `rows\[stage3\[leaf << leaf_bits | cp &\n"
    puts -nonewline "//! leaf_mask\]\]`, with `leaf = stage2\[mid << mid_bits | (cp >>\n"
    puts -nonewline "//! leaf_bits) & mid_mask\]` and `mid = stage1\[cp >> (leaf_bits +\n"
    puts -nonewline "//! mid_bits)\]`. `ascii` is the row of each ASCII code point.\n"
    puts -nonewline "//! The data is $total bytes.\n"
    puts -nonewline "//!\n"
    puts -nonewline "//! Copyright (c) 2026 Jeremy Collins\n//! SPDX-License-Identifier: BSD-2-Clause AND Unicode-3.0\n\n"
    puts -nonewline "pub const leaf_bits = $lb;\n"
    puts -nonewline "pub const mid_bits = $mb;\n"
    puts -nonewline "pub const leaf_mask = [expr {(1 << $lb) - 1}];\n"
    puts -nonewline "pub const mid_mask = [expr {(1 << $mb) - 1}];\n\n"
    arr rows u32 $order 8 0x%06x
    arr ascii u8 [lrange $per 0 127] 32 %d
    arr stage1 [expr {$w1 == 1 ? "u8" : "u16"}] $s1 24 %d
    arr stage2 [expr {$w2 == 1 ? "u8" : "u16"}] $s2 24 %d
    arr stage3 u8 $s3 32 %d
    puts stderr "rows [llength $order], leaf $lb, mid $mb, stage1 [llength $s1], stage2 [llength $s2], stage3 [llength $s3], total $total bytes"
}
main [lindex $argv 0]
