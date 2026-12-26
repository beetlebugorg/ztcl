//! The tests of PDF/A-2b of `ztcl::pdf` and `ztcl::typeset book`
//! (`src/pdf/pdfa.zig`): the parts of the file that level B needs, and
//! the rule in the error of each document that breaks one.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("../interp/interp.zig");
const Interp = interp.Interp;

/// Runs `script` in an interpreter with both modules, the files of the
/// host, and random bytes, and compares its result with `want`.
fn expectScript(script: []const u8, want: []const u8) !void {
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const Cap = interp.Capability;
    try it.allow(@backingInt(Cap.channels) | @backingInt(Cap.file) | @backingInt(Cap.random));
    try @import("../fsroot.zig").setHost(&it);
    _ = try it.eval(
        \\package require ztcl::pdf
        \\package require ztcl::typeset
        \\proc slurp {path} { set f [open $path rb]; set b [read $f]; close $f; return $b }
    );
    try it.setVar("script", .{ .str = script });
    try std.testing.expectEqualStrings(want, try it.str(try it.eval("if {[catch $script m]} {set m \"error: $m\"}; set m")));
}

test "pdf bytes -pdfa 2b writes the metadata, the output intent, and the flags of the links (#1560)" {
    try expectScript(
        \\set d [ztcl::pdf create]
        \\set fonts [list [ztcl::pdf font $d [slurp book/fonts/SourceSerif4-Regular.ttf]] [ztcl::pdf font $d [slurp src/typeset/data/cff-test.otf]]]
        \\set p [ztcl::pdf page $d]
        \\ztcl::pdf text $d $p [lindex $fonts 0] 12 72 700 {Größe & <Text>}
        \\ztcl::pdf text $d $p [lindex $fonts 1] 12 72 650 {A fi a}
        \\ztcl::pdf path $d $p {M 72 72 h 50 v 50 z} -fill {1 0 0} -opacity 0.5 -blend multiply
        \\ztcl::pdf place $d $p [lindex [ztcl::pdf image $d [slurp docs/images/pdf/labels.png]] 0] 72 200 100 100
        \\ztcl::pdf link $d $p 0 0 9 9 -uri https://example.com/
        \\ztcl::pdf dest $d top $p 0 700
        \\ztcl::pdf link $d $p 0 9 9 18 -dest top
        \\ztcl::pdf outline $d Top 1 $p 700
        \\ztcl::pdf info $d Title {Größe & <Text>}
        \\ztcl::pdf info $d Author Ada
        \\set b [ztcl::pdf bytes $d -pdfa 2b]
        \\set same [expr {$b eq [ztcl::pdf bytes $d -pdfa 2b]}]
        \\set r [ztcl::pdf open $b]
        \\set out [list $same [string range $b 0 8]]
        \\# The comment after the header has 4 bytes of 128 or more.
        \\binary scan $b @9acu4 c high
        \\lappend out $c [expr {[lindex [lsort -integer $high] 0] >= 128}]
        \\set xmp [ztcl::pdf metadata $r]
        \\# The packet is plain text in the file.
        \\lappend out [expr {[string first [encoding convertto utf-8 $xmp] $b] > 0}]
        \\foreach re {<pdfaid:part>(.*?)< <pdfaid:conformance>(.*?)< <dc:title>.*?default">(.*?)</rdf <dc:creator>.*?li>(.*?)< <pdf:Producer>(.*?)<} {
        \\    lappend out [lindex [regexp -inline $re $xmp] 1]
        \\}
        \\lappend out [ztcl::pdf get $r {Root OutputIntents 0 S} -plain 1] [ztcl::pdf get $r {Root OutputIntents 0 DestOutputProfile N} -plain 1]
        \\set icc [ztcl::pdf stream $r {Root OutputIntents 0 DestOutputProfile}]
        \\binary scan $icc Iu size
        \\lappend out [expr {$size == [string length $icc]}] [string range $icc 12 22]
        \\lappend out [ztcl::pdf get $r {Root Pages Kids 0 Annots 0 F} -plain 1] [ztcl::pdf get $r {Root Pages Kids 0 Annots 1 F} -plain 1]
        \\lappend out [regexp {/ID \[} $b] [regexp /Encrypt $b]
        \\set out
    ,
        \\1 {%PDF-1.7
        \\} % 1 1 2 B {Größe &amp; &lt;Text&gt;} Ada ztcl::pdf GTS_PDFA1 3 1 {mntrRGB XYZ} 4 4 1 0
    );
}

test "pdf bytes with no -pdfa writes no metadata and no output intent (#1560)" {
    try expectScript(
        \\set d [ztcl::pdf create]
        \\ztcl::pdf page $d
        \\set b [ztcl::pdf bytes $d]
        \\ztcl::pdf delete $d
        \\regexp {Metadata|OutputIntents} $b
    ,
        \\0
    );
}

test "pdf bytes of a PDF/A document names the rule that the document breaks (#1560)" {
    try expectScript(
        \\set font [slurp book/fonts/SourceSerif4-Regular.ttf]
        \\set out {}
        \\foreach script {
        \\    {ztcl::pdf text $d 0 $f 12 72 700 "a ☃"}
        \\    {for {set i 0} {$i < 29} {incr i} {ztcl::pdf save $d 0}}
        \\    {ztcl::pdf page $d 2 100}
        \\    {ztcl::pdf info $d Title [string repeat x 40000]}
        \\    {ztcl::pdf image $d [binary format H* ffd8ffc0000b0800010001040111000000ffd9]; ztcl::pdf place $d 0 0 0 0 9 9}
        \\} {
        \\    set d [ztcl::pdf create]
        \\    set f [ztcl::pdf font $d $font]
        \\    ztcl::pdf page $d
        \\    eval $script
        \\    lappend out [catch {ztcl::pdf bytes $d -pdfa 2b} m o] $m [dict get $o -errorcode]
        \\    ztcl::pdf delete $d
        \\}
        \\join $out \n
    ,
        \\1
        \\the document is not PDF/A-2b: the font 0 has no glyph for "☃"
        \\ZTCL PDF PDFA
        \\1
        \\the document is not PDF/A-2b: a page has more than 28 levels of save
        \\ZTCL PDF PDFA
        \\1
        \\the document is not PDF/A-2b: a page side is not from 3 to 14,400 points
        \\ZTCL PDF PDFA
        \\1
        \\the document is not PDF/A-2b: the text of Title has more than 32767 bytes
        \\ZTCL PDF PDFA
        \\1
        \\the document is not PDF/A-2b: a color is CMYK, and the output intent is sRGB
        \\ZTCL PDF PDFA
    );
}

test "a PDF/A document takes no password, and one of book no command of open (#1560)" {
    try expectScript(
        \\set d [ztcl::pdf create]
        \\set f [ztcl::pdf font $d [slurp book/fonts/SourceSerif4-Regular.ttf]]
        \\ztcl::pdf page $d
        \\set out [list [catch {ztcl::pdf bytes $d -pdfa 2b -encrypt aes256 -password x} m] $m]
        \\# The option of bytes is for that file only.
        \\lappend out [regexp pdfaid [ztcl::pdf bytes $d]]
        \\ztcl::typeset book $d {{a 0 Text}} -fonts [list serif $f] -pdfa 2B
        \\lappend out [catch {ztcl::pdf set $d {Root Lang} {string en}} m] [string map [list $d DOC] $m]
        \\lappend out [catch {ztcl::pdf bytes $d -pdfa 1a} m o] $m [dict get $o -errorcode]
        \\ztcl::pdf delete $d
        \\join $out \n
    ,
        \\1
        \\the document is not PDF/A-2b: the file is encrypted
        \\0
        \\1
        \\the document "DOC" is PDF/A, and the command needs a document of open: open the bytes of the document
        \\1
        \\unknown PDF/A level "1a": the level is 2b
        \\TCL LOOKUP INDEX level 1a
    );
}

test "typeset book -pdfa 2b makes the document PDF/A (#1560)" {
    try expectScript(
        \\set d [ztcl::pdf create]
        \\set f [ztcl::pdf font $d [slurp book/fonts/SourceSerif4-Regular.ttf]]
        \\ztcl::typeset book $d {{a 1 "# One\n\nSee [the site](https://example.com/) and [](#two).\n\n- a list\n\n| A | B |\n|---|---|\n| 1 | 2 |"} {b 2 "# Two {#two}\n\nText."}} -fonts [list serif $f] -pdfa 2b
        \\set r [ztcl::pdf open [ztcl::pdf bytes $d -objectstreams 1]]
        \\set out [regexp {part>2<} [ztcl::pdf metadata $r]]
        \\lappend out [catch {ztcl::typeset markdown $d {# A} -fonts [list serif $f] -pdfa 2b} m] $m
        \\set out
    ,
        \\1 1 {unknown option "-pdfa": the options are -fonts, -style, -run}
    );
}
