# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Checks the structure of PDF files from ztcl::pdf.
#
#   zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/docs/pdf-check.tcl FILE.pdf...
#
# For each file it checks, from ISO 32000-2:
#
# - the header `%PDF-1.x`, the `startxref` offset, and the `%%EOF` line;
# - the cross-reference table: each entry of an object in use points at
#   the line `N 0 obj` of that object, and `/Size` is the count of entries;
# - the trailer: `/Root` is a catalog with `/Pages`, and `/Info` exists;
# - each stream: `/Length` is the count of bytes before `endstream`, and a
#   `/FlateDecode` stream inflates;
# - the page tree: `/Count` is the count of `/Kids`, and each kid is a page;
# - each Type 0 font: a CIDFontType2 descendant, a ToUnicode map, and an
#   embedded TrueType program whose table directory, table checksums, and
#   `loca` offsets are valid.
#
# With `qpdf` on the PATH, it also runs `qpdf --check` on each file. The
# tool inflates with tools/lib/inflate.tcl, since ztcl has no zlib. It
# exits with 1 on the first file with a problem.

source [file join [file dirname [file dirname [file normalize [info script]]]] lib inflate.tcl]

proc fail {path msg} {
    puts "$path: $msg"
    exit 1
}

# The text of a regexp group of DATA, or fail with MSG... (no match: error).
proc rx {re data} {
    if {![regexp $re $data - g]} {error "no match for $re"}
    return $g
}

proc has {data s} {expr {[string first $s $data] >= 0}}

# Gives {objs root}: objs is a dict of the number to the text of the object.
proc objects {path data} {
    if {![regexp {startxref\s+(\d+)\s+%%EOF\s*$} $data - xrefs]} {
        fail $path "no startxref and %%EOF at the end"
    }
    scan $xrefs %d xref
    if {[string range $data $xref [expr {$xref + 3}]] ne "xref"} {
        fail $path "startxref $xref does not point at the xref table"
    }
    set lines [split [string range $data $xref end] \n]
    lassign [lindex $lines 1] first count
    if {$first != 0} {fail $path "the xref table does not start at object 0"}
    set offsets {}
    for {set i 0} {$i < $count} {incr i} {
        set e [lindex $lines [expr {2 + $i}]]
        set l [string length $e]
        if {$l != 19 && $l != 20} {fail $path "xref entry $i is not 20 bytes"}
        set off [string range $e 0 9]
        set kind [string index $e 17]
        if {$kind eq "n"} {
            scan $off %d n
            set want "$i 0 obj"
            if {[string range $data $n [expr {$n + [string length $want] - 1}]] ne $want} {
                fail $path "xref entry $i points at offset $n, and object $i is not there"
            }
            dict set offsets $i $n
        }
    }
    set trailer [string range $data [string first trailer $data $xref] end]
    set size [rx {/Size (\d+)} $trailer]
    if {$size != $count} {fail $path "/Size $size differs from the $count xref entries"}
    set objs {}
    dict for {i n} $offsets {
        set end [string first endobj $data $n]
        dict set objs $i [string range $data $n [expr {$end - 1}]]
    }
    set root [rx {/Root (\d+) 0 R} $trailer]
    if {![regexp {/Info (\d+) 0 R} $trailer]} {fail $path "the trailer has no /Info"}
    return [list $objs [expr {$root + 0}]]
}

# The bytes of the stream of an object, or "" when it has none (a
# second value tells that: {has data}).
proc stream_of {path num body} {
    set s [string first "stream\n" $body]
    if {![regexp {/Length (\d+)} $body - lens] || $s < 0} {return {0 {}}}
    scan $lens %d length
    set raw [string range $body [expr {$s + 7}] [expr {$s + 6 + $length}]]
    if {[string range $body [expr {$s + 7 + $length}] [expr {$s + 16 + $length}]] ne "\nendstream"} {
        fail $path "object $num: /Length $length does not end at endstream"
    }
    set head [string range $body 0 [expr {$s - 1}]]
    if {[has $head /FlateDecode] && ![has $head /DCTDecode]} {
        if {[catch {inflate::inflate $raw} out]} {
            fail $path "object $num: the Flate data does not inflate: $out"
        }
        return [list 1 $out]
    }
    return [list 1 $raw]
}

proc check_truetype {path num font} {
    if {[string length $font] < 12} {fail $path "object $num: the font program is too short"}
    binary scan $font @4Su n
    set tables {}
    for {set i 0} {$i < $n} {incr i} {
        binary scan $font @[expr {12 + 16 * $i}]a4IuIuIu tag csum off length
        if {$off + $length > [string length $font]} {
            fail $path "object $num: the table b'$tag' is past the end of the font"
        }
        set t [string range $font $off [expr {$off + $length - 1}]]
        set padded $t[string repeat "\0" [expr {(-$length) % 4}]]
        set total 0
        if {[string length $padded]} {
            binary scan $padded Iu* words
            foreach w $words {incr total $w}
        }
        set total [expr {$total & 0xFFFFFFFF}]
        if {$tag ne "head" && $total != $csum} {
            fail $path "object $num: the checksum of b'$tag' is wrong"
        }
        dict set tables $tag $t
    }
    foreach need {head hhea maxp hmtx loca glyf} {
        if {![dict exists $tables $need]} {fail $path "object $num: the font has no b'$need' table"}
    }
    binary scan [dict get $tables maxp] @4Su glyphs
    binary scan [dict get $tables head] @50S loc
    set long [expr {$loc == 1}]
    set loca [dict get $tables loca]
    set glyflen [string length [dict get $tables glyf]]
    set prev 0
    for {set g 0} {$g <= $glyphs} {incr g} {
        if {$long} {
            binary scan $loca @[expr {$g * 4}]Iu v
            set mult 1
        } else {
            binary scan $loca @[expr {$g * 2}]Su v
            set mult 2
        }
        set v [expr {$v * $mult}]
        if {$v < $prev || $v > $glyflen} {
            fail $path "object $num: loca entry $g is out of order or past glyf"
        }
        set prev $v
    }
}

proc check {path} {
    set f [open $path rb]
    set data [read $f]
    close $f
    if {![regexp {^%PDF-1\.[0-7]\n} $data]} {fail $path "no PDF header"}
    lassign [objects $path $data] objs root
    set streams {}
    dict for {i body} $objs {
        lassign [stream_of $path $i $body] has s
        if {$has} {dict set streams $i $s}
    }
    set cat [dict get $objs $root]
    if {![has $cat "/Type /Catalog"]} {fail $path "/Root is not a catalog"}
    set pages [rx {/Pages (\d+) 0 R} $cat]
    set tree [dict get $objs [expr {$pages + 0}]]
    set kids {}
    foreach {- k} [regexp -all -inline {(\d+) 0 R} [string range $tree [string first /Kids $tree] end]] {lappend kids $k}
    set count [rx {/Count (\d+)} $tree]
    if {$count != [llength $kids]} {fail $path "the page tree has /Count $count and [llength $kids] kids"}
    foreach k $kids {
        set k [expr {$k + 0}]
        if {![has [dict get $objs $k] "/Type /Page "]} {fail $path "object $k of /Kids is not a page"}
    }
    set fonts 0
    dict for {i body} $objs {
        if {![has $body "/Subtype /Type0"]} continue
        incr fonts
        set desc [expr {[rx {/DescendantFonts \[(\d+) 0 R\]} $body] + 0}]
        if {![has [dict get $objs $desc] /CIDFontType2]} {
            fail $path "object $i: the descendant font is not a CIDFontType2"
        }
        set tu [expr {[rx {/ToUnicode (\d+) 0 R} $body] + 0}]
        if {![has [expr {[dict exists $streams $tu] ? [dict get $streams $tu] : ""}] beginbfchar]} {
            fail $path "object $i: the ToUnicode map has no entries"
        }
        set fd [expr {[rx {/FontDescriptor (\d+) 0 R} [dict get $objs $desc]] + 0}]
        set ff [expr {[rx {/FontFile2 (\d+) 0 R} [dict get $objs $fd]] + 0}]
        check_truetype $path $ff [dict get $streams $ff]
    }
    set qpdf [auto_execok qpdf]
    if {$qpdf ne ""} {
        if {[catch {exec qpdf --check $path 2>@1} out]} {
            fail $path "qpdf --check: [lindex [split [string trim $out] \n] end]"
        }
    }
    puts "$path: ok, [dict size $objs] objects, $count pages, $fonts fonts[expr {$qpdf ne "" ? ", qpdf ok" : ""}]"
}

if {![llength $argv]} {
    puts stderr "usage: pdf-check.tcl FILE.pdf..."
    exit 1
}
foreach p $argv {check $p}
