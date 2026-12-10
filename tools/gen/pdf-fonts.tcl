# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Writes src/pdf/fontdata.zig, the font data of the PDF reader: the Adobe
# Glyph List, StandardEncoding, and the widths and metrics of the 14
# standard fonts, from the Core 14 AFM files of Adobe and the files of
# https://github.com/adobe-type-tools/agl-aglfn.
#
#   zig-out/bin/ztcl --allow file,channels --tclsh tools/gen/pdf-fonts.tcl DIR > src/pdf/fontdata.zig
#   zig fmt src/pdf/fontdata.zig
#
# DIR has glyphlist.txt, zapfdingbats.txt, and the 14 AFM files, such as
# Helvetica.afm. The widths of the 12 Latin fonts are by Unicode: the
# name of each glyph goes through the glyph list. Symbol and
# ZapfDingbats have their own encodings, so their widths are by code.

set dir [lindex $argv 0]

proc slurp {path} {
    set f [open $path r]
    fconfigure $f -encoding utf-8
    set data [read $f]
    close $f
    return $data
}

# The glyph list: name -> list of code points.
proc readList {path} {
    set out {}
    foreach line [split [slurp $path] \n] {
        if {$line eq "" || [string index $line 0] eq "#"} continue
        lassign [split $line ";"] name cps
        set l {}
        foreach h [split [string trim $cps] " "] { lappend l [scan $h %x] }
        dict set out $name $l
    }
    return $out
}
set agl [readList $dir/glyphlist.txt]
set zapf [readList $dir/zapfdingbats.txt]

# An AFM file: the metrics and a list of {code width name}.
proc readAfm {path} {
    set m [dict create ascent 0 descent 0 cap 0 bbox {0 0 0 0} glyphs {}]
    foreach line [split [slurp $path] \n] {
        set w [split [string trim $line]]
        switch -- [lindex $w 0] {
            Ascender { dict set m ascent [lindex $w 1] }
            Descender { dict set m descent [lindex $w 1] }
            CapHeight { dict set m cap [lindex $w 1] }
            FontBBox { dict set m bbox [lrange [regexp -all -inline {\S+} $line] 1 4] }
            C {
                if {![regexp {^C (-?\d+) ; WX (\d+) ; N (\S+)} $line -> code wx name]} continue
                dict lappend m glyphs [list $code $wx $name]
            }
        }
    }
    return $m
}

set latin {
    Helvetica Helvetica-Bold Helvetica-Oblique Helvetica-BoldOblique
    Times-Roman Times-Bold Times-Italic Times-BoldItalic
    Courier Courier-Bold Courier-Oblique Courier-BoldOblique
}

puts {//! The font data of the PDF reader: the Adobe Glyph List,
//! StandardEncoding, and the widths and metrics of the 14 standard
//! fonts. Made by tools/gen/pdf-fonts.tcl: do not edit.
//!
//! The widths and metrics are a modified form of the Core 14 AFM files of
//! Adobe: only the widths, the ascent, the descent, the cap height, and
//! the bounding box are kept, and the widths of the Latin fonts are by
//! Unicode. Copyright (c) 1985, 1987, 1989, 1990, 1991, 1993, 1997
//! Adobe Systems Incorporated. All Rights Reserved. The notice of the
//! files is in licenses/adobe-core14-afm.txt.
//!
//! The glyph list is Copyright 2002-2019 Adobe (http://www.adobe.com/),
//! under the license in licenses/adobe-glyph-list.txt.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause AND BSD-3-Clause
}

# ---- The glyph list ----

set names [lsort [dict keys $agl]]
set blob ""
set offs {}
set cps {}
set multi {}
foreach n $names {
    lappend offs [string length $blob]
    append blob $n
    set l [dict get $agl $n]
    if {[llength $l] == 1} {
        lappend cps [format 0x%X [lindex $l 0]]
    } else {
        lappend cps [format 0x%X [expr {0x200000 + [llength $multi]}]]
        lappend multi $l
    }
}
lappend offs [string length $blob]
puts "/// The names of the glyph list, sorted, one after the other."
puts "pub const agl_names = \"$blob\";"
puts "/// The start of each name in `agl_names`, and the end of the last."
puts "pub const agl_offsets = \[_\]u16{ [join $offs {, }] };"
puts "/// The code point of each name, or 0x200000 + an index of `agl_multi`."
puts "pub const agl_codes = \[_\]u32{ [join $cps {, }] };"
puts "/// The names of more than one code point."
set ms {}
foreach l $multi {
    set h {}
    foreach c $l { lappend h [format 0x%X $c] }
    lappend ms "&.{ [join $h {, }] }"
}
puts "pub const agl_multi = \[_\]\[\]const u21{ [join $ms {, }] };"
puts ""

proc unicodeOf {name} {
    global agl zapf
    if {[dict exists $agl $name]} { return [lindex [dict get $agl $name] 0] }
    if {[dict exists $zapf $name]} { return [lindex [dict get $zapf $name] 0] }
    return 0
}

# ---- StandardEncoding: the codes of Helvetica ----

set std [lrepeat 256 0]
foreach g [dict get [readAfm $dir/Helvetica.afm] glyphs] {
    lassign $g code wx name
    if {$code >= 0 && $code < 256} { lset std $code [format 0x%X [unicodeOf $name]] }
}
puts "/// StandardEncoding by Unicode, 0 for a code with no glyph."
puts "pub const standard = \[256\]u21{ [join $std {, }] };"
puts ""

# ---- The 14 fonts ----

puts "pub const Metrics = struct { ascent: i16, descent: i16, cap: i16, bbox: \[4\]i16 };"
puts ""
puts "/// A standard font: its metrics and its widths."
puts "pub const Std = struct {"
puts "    name: \[\]const u8,"
puts "    metrics: Metrics,"
puts "    /// The widths of a Latin font: (code point << 11) | width, sorted."
puts "    widths: \[\]const u32 = &.{},"
puts "    /// The built-in encoding of Symbol and ZapfDingbats by Unicode, and"
puts "    /// the widths by code."
puts "    codes: ?*const \[256\]u21 = null,"
puts "    code_widths: ?*const \[256\]u16 = null,"
puts "};"
puts ""

proc metricsOf {m} {
    lassign [dict get $m bbox] a b c d
    return ".{ .ascent = [dict get $m ascent], .descent = [dict get $m descent], .cap = [dict get $m cap], .bbox = .{ $a, $b, $c, $d } }"
}

set entries {}
foreach f $latin {
    set m [readAfm $dir/$f.afm]
    set pairs {}
    foreach g [dict get $m glyphs] {
        lassign $g code wx name
        set u [unicodeOf $name]
        if {$u == 0} continue
        dict set pairs $u $wx
    }
    set ws {}
    foreach u [lsort -integer [dict keys $pairs]] {
        lappend ws [format 0x%X [expr {($u << 11) | [dict get $pairs $u]}]]
    }
    set id [string map {- _} [string tolower $f]]
    puts "const ${id}_widths = \[_\]u32{ [join $ws {, }] };"
    lappend entries ".{ .name = \"$f\", .metrics = [metricsOf $m], .widths = &${id}_widths }"
}
foreach f {Symbol ZapfDingbats} {
    set m [readAfm $dir/$f.afm]
    set codes [lrepeat 256 0]
    set widths [lrepeat 256 0]
    foreach g [dict get $m glyphs] {
        lassign $g code wx name
        if {$code < 0 || $code > 255} continue
        lset codes $code [format 0x%X [unicodeOf $name]]
        lset widths $code $wx
    }
    set id [string tolower $f]
    puts "const ${id}_codes = \[256\]u21{ [join $codes {, }] };"
    puts "const ${id}_widths = \[256\]u16{ [join $widths {, }] };"
    lappend entries ".{ .name = \"$f\", .metrics = [metricsOf $m], .codes = &${id}_codes, .code_widths = &${id}_widths }"
}
puts ""
puts "/// The 14 standard fonts, by the names of PDF."
puts "pub const fonts = \[_\]Std{ [join $entries {, }] };"
