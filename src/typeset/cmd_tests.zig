//! The tests of the commands `ztcl::pdf` and `ztcl::typeset` (`cmd.zig`).
//! Each test runs scripts in an interpreter with the modules and the files
//! of the host, and compares the result or the error of each script with
//! the text that it expects.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("../interp/interp.zig");
const reader = @import("pdf");
const cmd = @import("cmd.zig");

const Interp = interp.Interp;
const pdf_usage = cmd.pdf_usage;
const readDocument = cmd.readDocument;

/// The result of `script`, or the message and the `-errorcode` of its
/// error as `message | code`.
fn pdfOutcome(it: *Interp, script: []const u8) ![]const u8 {
    try it.setVar("script", .{ .str = script });
    return it.str(try it.eval("if {[catch $script m o]} {set m \"$m | [dict get $o -errorcode]\"}; set m"));
}

/// An interpreter with `ztcl::pdf`, the files of the host for a font of
/// the book, a document `$d` with the page `$p`, and the font `$f`.
fn pdfTestInterp(it: *Interp) !void {
    try it.init(std.testing.allocator);
    errdefer it.deinit();
    try it.allow(@backingInt(interp.Capability.channels) | @backingInt(interp.Capability.file));
    try @import("../fsroot.zig").setHost(it);
    _ = try it.eval(
        \\package require ztcl::pdf
        \\set fh [open book/fonts/SourceSerif4-Regular.ttf rb]; set bytes [read $fh]; close $fh
        \\set d [ztcl::pdf create]
        \\set p [ztcl::pdf page $d]
        \\set f [ztcl::pdf font $d $bytes]
    );
}

test "ztcl::pdf: the commands that draw draw on a file of open (#2022)" {
    var it: Interp = undefined;
    try pdfTestInterp(&it);
    defer it.deinit();
    _ = try it.eval(
        \\ztcl::pdf text $d $p $f 12 72 700 "First"
        \\set r [ztcl::pdf open [ztcl::pdf bytes $d]]
        \\set rf [ztcl::pdf font $r $bytes]
        \\ztcl::pdf text $r 0 $rf 12 72 600 "Second"
    );
    try std.testing.expectEqualStrings("First\n\nSecond", try pdfOutcome(&it, "ztcl::pdf extract $r 1"));
    // A text after a flush has a font of its own: the one before keeps
    // its glyphs.
    try std.testing.expectEqualStrings("First\n\nSecond\n\nThird", try pdfOutcome(&it, "ztcl::pdf text $r 0 $rf 12 72 500 Third; ztcl::pdf extract $r 1"));
    try std.testing.expectEqualStrings("1 1", try pdfOutcome(&it, "list [ztcl::pdf pages [ztcl::pdf open [ztcl::pdf bytes $r]]] [ztcl::pdf page $r 100 100]"));
    try std.testing.expectEqualStrings("Fourth", try pdfOutcome(&it, "ztcl::pdf text $r 1 $rf 12 10 50 Fourth; ztcl::pdf extract $r 2"));
    try std.testing.expectEqualStrings("1", try pdfOutcome(&it, "ztcl::pdf link $r 0 0 0 10 10 -uri https://example.com/; llength [ztcl::pdf get $r {Root Pages Kids 0 Annots} -plain 1]"));
    const ro = "the document \"pdf1\" is in the form of a file, and the command needs a document of create that no command of open changed | ZTCL PDF READONLY";
    try std.testing.expectEqualStrings(ro, try pdfOutcome(&it, "ztcl::pdf dest $r top 0 0 0"));
    try std.testing.expectEqualStrings(ro, try pdfOutcome(&it, "ztcl::pdf outline $r Top 1 0 0"));
    try std.testing.expectEqualStrings(ro, try pdfOutcome(&it, "ztcl::pdf link $r 0 0 0 1 1 -dest top"));
    try std.testing.expectEqualStrings("there is no page 2 | ZTCL PDF INDEX", try pdfOutcome(&it, "ztcl::pdf rect $r 2 0 0 1 1"));
}

test "ztcl::pdf: font takes a variable font and the values of its axes (#2131)" {
    var it: Interp = undefined;
    try pdfTestInterp(&it);
    defer it.deinit();
    _ = try it.eval(
        \\set fh [open src/typeset/data/vary-test.ttf rb]; set vf [read $fh]; close $fh
        \\set v0 [ztcl::pdf font $d $vf]
        \\set v1 [ztcl::pdf font $d $vf -axes {wght 900}]
        \\ztcl::pdf text $d $p $v1 12 72 700 "AB A"
    );
    // The advance of A is 600 units in the default instance and 680 at
    // `wght` 900.
    try std.testing.expectEqualStrings("12.0 13.6", try pdfOutcome(&it, "list [format %.1f [ztcl::pdf measure $d $v0 20 A]] [format %.1f [ztcl::pdf measure $d $v1 20 A]]"));
    try std.testing.expectEqualStrings("AB A", try pdfOutcome(&it, "ztcl::pdf extract [ztcl::pdf open [ztcl::pdf bytes $d]] 1"));
    try std.testing.expectEqualStrings("an axis of -axes is not an axis of the font | ZTCL PDF AXIS", try pdfOutcome(&it, "ztcl::pdf font $d $vf -axes {wdth 50}"));
    try std.testing.expectEqualStrings("an axis of -axes is not an axis of the font | ZTCL PDF AXIS", try pdfOutcome(&it, "ztcl::pdf font $d $bytes -axes {wght 700}"));
    try std.testing.expectEqualStrings("the axes are a list of tags and values, such as {wght 700} | ZTCL PDF AXIS", try pdfOutcome(&it, "ztcl::pdf font $d $vf -axes wght"));
    try std.testing.expectEqualStrings("an axis tag has 1 to 4 characters: \"weight\" | ZTCL PDF AXIS", try pdfOutcome(&it, "ztcl::pdf font $d $vf -axes {weight 700}"));
}

test "ztcl::pdf: a document of create takes the form of a file at a command of open (#2022)" {
    var it: Interp = undefined;
    try pdfTestInterp(&it);
    defer it.deinit();
    _ = try it.eval(
        \\ztcl::pdf text $d $p $f 12 72 700 "Before"
        \\ztcl::pdf outline $d Top 1 $p 700
        \\ztcl::pdf set $d {Root Lang} {string en}
        \\ztcl::pdf text $d $p $f 12 72 600 "After"
    );
    try std.testing.expectEqualStrings("Before\n\nAfter|en", try pdfOutcome(&it, "join [list [ztcl::pdf extract $d 1] [ztcl::pdf get $d {Root Lang} -plain 1]] |"));
    try std.testing.expectEqualStrings("Top", try pdfOutcome(&it, "ztcl::pdf get $d {Root Outlines First Title} -plain 1"));
    try std.testing.expectEqualStrings("the document \"pdf0\" is in the form of a file, and the command needs a document of create that no command of open changed | ZTCL PDF READONLY", try pdfOutcome(&it, "ztcl::pdf outline $d Two 1 0 0"));
    // -objectstreams for a document of create.
    try std.testing.expectEqualStrings("1 Before", try pdfOutcome(&it, "set c [ztcl::pdf create]; set cf [ztcl::pdf font $c $bytes]; ztcl::pdf text $c [ztcl::pdf page $c] $cf 12 72 700 Before; set b [ztcl::pdf bytes $c -objectstreams 1]; list [regexp ObjStm $b] [ztcl::pdf extract [ztcl::pdf open $b] 1]"));
}

test "ztcl::pdf: path, save, restore, transform, and clip write the operators of PDF (#1568)" {
    var it: Interp = undefined;
    try pdfTestInterp(&it);
    defer it.deinit();
    _ = try it.eval(
        \\proc content {doc} {
        \\    set r [ztcl::pdf open [ztcl::pdf bytes $doc]]
        \\    ztcl::pdf stream $r {Root Pages Kids 0 Contents}
        \\}
        \\set c [ztcl::pdf create -compress 0]
        \\ztcl::pdf page $c
        \\ztcl::pdf path $c 0 "M10 10 L20 10 Q30 30 10 20 Z" -fill {1 0 0} -stroke {0 0 1} -width 2 -cap round -join bevel -miter 4 -dash {3 1} -dashoffset 1 -rule evenodd -opacity 0.5 -blend multiply
        \\ztcl::pdf save $c 0
        \\ztcl::pdf transform $c 0 {1 0 0 -1 5 5}
        \\ztcl::pdf clip $c 0 "M0 0 h5 v5 z" -rule evenodd
        \\ztcl::pdf path $c 0 "M0 0 A2 2 0 0 1 4 0" -stroke {0 0 0}
        \\ztcl::pdf save $c 0
    );
    // Each save with no restore gets a Q at the end of the page.
    try std.testing.expectEqualStrings(
        \\q
        \\/GS0 gs
        \\1.000 0.000 0.000 rg
        \\0.000 0.000 1.000 RG
        \\2.000 w
        \\1 J
        \\2 j
        \\4.000 M
        \\[3.000 1.000] 1.000 d
        \\10 10 m
        \\20 10 l
        \\26.667 23.333 23.333 26.667 10 20 c
        \\h
        \\B*
        \\Q
        \\q
        \\1.00000 0.00000 0.00000 -1.00000 5.000 5.000 cm
        \\0 0 m
        \\5 0 l
        \\5 5 l
        \\h
        \\W* n
        \\q
        \\0.000 0.000 0.000 RG
        \\0 0 m
        \\0 -1.105 0.895 -2 2 -2 c
        \\3.105 -2 4 -1.105 4 0 c
        \\S
        \\Q
        \\q
        \\Q
        \\Q
        \\
    , try pdfOutcome(&it, "content $c"));
    try std.testing.expectEqualStrings("Type ExtGState ca 0.5 CA 0.5 BM Multiply", try pdfOutcome(&it, "ztcl::pdf get [ztcl::pdf open [ztcl::pdf bytes $c]] {Root Pages Kids 0 Resources ExtGState GS0} -plain 1"));
    // A path with no fill and no stroke fills in black; the same state
    // has one name; a restore closes a save.
    _ = try it.eval(
        \\set c [ztcl::pdf create -compress 0]
        \\ztcl::pdf page $c
        \\ztcl::pdf save $c 0
        \\ztcl::pdf path $c 0 "M0 0 H1 V1" -fillopacity 0.25
        \\ztcl::pdf restore $c 0
        \\ztcl::pdf path $c 0 "" 
        \\ztcl::pdf path $c 0 "M0 0 H1" -fillopacity 0.25 -strokeopacity 1
        \\ztcl::pdf path $c 0 "M0 0 H1" -fillopacity 0.25
    );
    try std.testing.expectEqualStrings("q\nq\n/GS0 gs\n0.000 0.000 0.000 rg\n0 0 m\n1 0 l\n1 1 l\nf\nQ\nQ\nq\n/GS1 gs\n0.000 0.000 0.000 rg\n0 0 m\n1 0 l\nf\nQ\nq\n/GS0 gs\n0.000 0.000 0.000 rg\n0 0 m\n1 0 l\nf\nQ\n", try pdfOutcome(&it, "content $c"));
}

test "ztcl::pdf: path and clip on a file of open, and the errors of the graphics (#1568)" {
    var it: Interp = undefined;
    try pdfTestInterp(&it);
    defer it.deinit();
    _ = try it.eval(
        \\ztcl::pdf path $d $p "M0 0 H10 V10 Z" -opacity 0.5
        \\set r [ztcl::pdf open [ztcl::pdf bytes $d]]
        \\ztcl::pdf save $r 0
        \\ztcl::pdf path $r 0 "M0 0 H10 V10 Z" -blend screen
    );
    // The new state takes the name of the layer, next to the old one.
    try std.testing.expectEqualStrings("GS0 Ztcl1RGS0", try pdfOutcome(&it, "set b [ztcl::pdf open [ztcl::pdf bytes $r]]; lsort [dict keys [ztcl::pdf get $b {Root Pages Kids 0 Resources ExtGState} -plain 1]]"));
    try std.testing.expectEqualStrings("Q\n", try pdfOutcome(&it, "string range [ztcl::pdf stream $b {Root Pages Kids 0 Contents 2}] end-1 end"));
    const cases = [_][2][]const u8{
        .{ "ztcl::pdf path $d $p {M0 0 L1}", "the path data is not valid at index 7 | ZTCL PDF PATH" },
        .{ "ztcl::pdf path $d $p {L1 1}", "the path data is not valid at index 0 | ZTCL PDF PATH" },
        .{ "ztcl::pdf clip $d $p {M0 0 X}", "the path data is not valid at index 5 | ZTCL PDF PATH" },
        .{ "ztcl::pdf path $d $p {M1e8 0}", "a number of the path data at index 6 is outside the range of a PDF | ZTCL PDF NUMBER" },
        .{ "ztcl::pdf restore $d $p", "the page 0 has no save to restore | ZTCL PDF STATE" },
        .{ "ztcl::pdf path $d $p {M0 0} -cap flat", "bad cap \"flat\": must be butt, round, or square | TCL LOOKUP INDEX cap flat" },
        .{ "ztcl::pdf clip $d $p {M0 0} -rule odd", "bad rule \"odd\": must be nonzero or evenodd | TCL LOOKUP INDEX rule odd" },
        .{ "ztcl::pdf path $d $p {M0 0} -blend Multiply", "bad blend \"Multiply\": must be normal, multiply, screen, overlay, darken, lighten, color-dodge, color-burn, hard-light, soft-light, difference, exclusion, hue, saturation, color, or luminosity | TCL LOOKUP INDEX blend Multiply" },
        .{ "ztcl::pdf path $d $p {M0 0} -opacity 2", "an opacity is a number from 0 to 1 | ZTCL PDF NUMBER" },
        .{ "ztcl::pdf path $d $p {M0 0} -miter 0.5", "a miter limit is 1 or more | ZTCL PDF NUMBER" },
        .{ "ztcl::pdf path $d $p {M0 0} -dash {0 0}", "a dash is a list of at most 16 lengths of 0 or more, not all 0 | ZTCL PDF DASH" },
        .{ "ztcl::pdf path $d $p {M0 0} -dash {1 -1}", "a dash is a list of at most 16 lengths of 0 or more, not all 0 | ZTCL PDF DASH" },
        .{ "ztcl::pdf transform $d $p {1 0 0 1}", "a matrix is a list of 6 numbers: a b c d e f | ZTCL PDF MATRIX" },
        .{ "ztcl::pdf transform $d $p {1 0 0 1 0 1e300}", "the number 1e300 is outside the range of a PDF | ZTCL PDF NUMBER" },
        .{ "ztcl::pdf transform $d $p {1 0 0 1 0 x}", "expected number but got \"x\" | NONE" },
        .{ "ztcl::pdf save $d", "wrong # args: should be \"ztcl::pdf save doc page\" | TCL WRONGARGS" },
        .{ "ztcl::pdf path $d $p {M0 0} -fill", "wrong # args: should be \"ztcl::pdf path doc page data ?-fill rgb? ?-stroke rgb? ?-width w? ?-cap butt|round|square? ?-join miter|round|bevel? ?-miter limit? ?-dash list? ?-dashoffset n? ?-rule nonzero|evenodd? ?-opacity a? ?-fillopacity a? ?-strokeopacity a? ?-blend mode? ?-paint shading?\" | TCL WRONGARGS" },
    };
    for (cases) |c| try std.testing.expectEqualStrings(c[1], try pdfOutcome(&it, c[0]));
}

test "ztcl::pdf: shading, group, and mask write shadings, forms, and soft masks (#1568)" {
    var it: Interp = undefined;
    try pdfTestInterp(&it);
    defer it.deinit();
    _ = try it.eval(
        \\set c [ztcl::pdf create -compress 0]
        \\ztcl::pdf page $c 200 100
        \\set lin [ztcl::pdf shading $c -coords {0 0 100 0} -stops {0 {1 0 0} 1 {0 0 1}}]
        \\set rad [ztcl::pdf shading $c -type radial -coords {50 50 0 50 50 40} -stops {0.25 {1 1 1} 0.5 {0 1 0} 1 {0 0 0}} -extend {0 1}]
        \\ztcl::pdf path $c 0 {M0 0 H10 V10 Z} -paint $rad -stroke {0 0 0} -rule evenodd
        \\ztcl::pdf group $c 0 begin -opacity 0.5 -blend screen
        \\ztcl::pdf mask $c 0 begin -type alpha
        \\ztcl::pdf path $c 0 {M0 0 H10 V10 Z} -paint $lin
        \\ztcl::pdf mask $c 0 end
        \\ztcl::pdf save $c 0
        \\ztcl::pdf rect $c 0 0 0 5 5
        \\ztcl::pdf group $c 0 end
        \\set r [ztcl::pdf open [ztcl::pdf bytes $c]]
        \\set res {Root Pages Kids 0 Resources}
    );
    try std.testing.expectEqualStrings("0 1", try pdfOutcome(&it, "list $lin $rad"));
    try std.testing.expectEqualStrings(
        \\q
        \\0 0 m
        \\10 0 l
        \\10 10 l
        \\h
        \\W* n
        \\/Sh1 sh
        \\Q
        \\q
        \\0.000 0.000 0.000 RG
        \\0 0 m
        \\10 0 l
        \\10 10 l
        \\h
        \\S
        \\Q
        \\q
        \\/GS1 gs
        \\/Fm1 Do
        \\Q
        \\
    , try pdfOutcome(&it, "ztcl::pdf stream $r {Root Pages Kids 0 Contents}"));
    // The mask is form 0, inside the group (form 1); the save in the
    // group closes at its end.
    try std.testing.expectEqualStrings("/GS0 gs\nq\n0.000 0.000 0.000 rg\n0.000 0.000 5.000 5.000 re f\nQ\n", try pdfOutcome(&it, "ztcl::pdf stream $r [list {*}$res XObject Fm1]"));
    try std.testing.expectEqualStrings("Type Mask S Alpha G {6 0 R}", try pdfOutcome(&it, "ztcl::pdf get $r [list {*}$res ExtGState GS0 SMask] -plain 1"));
    try std.testing.expectEqualStrings("Type ExtGState ca 0.5 CA 0.5 BM Screen", try pdfOutcome(&it, "ztcl::pdf get $r [list {*}$res ExtGState GS1] -plain 1"));
    try std.testing.expectEqualStrings("Form Transparency 0 0 200 100", try pdfOutcome(&it, "list [ztcl::pdf get $r [list {*}$res XObject Fm0 Subtype] -plain 1] [ztcl::pdf get $r [list {*}$res XObject Fm0 Group S] -plain 1] {*}[ztcl::pdf get $r [list {*}$res XObject Fm0 BBox] -plain 1]"));
    // Three stops and a pad before the first: a function of type 3.
    try std.testing.expectEqualStrings("ShadingType 3 ColorSpace DeviceRGB Coords {50 50 0 50 50 40} Function {FunctionType 3 Domain {0 1} Functions {{FunctionType 2 Domain {0 1} C0 {1 1 1} C1 {1 1 1} N 1} {FunctionType 2 Domain {0 1} C0 {1 1 1} C1 {0 1 0} N 1} {FunctionType 2 Domain {0 1} C0 {0 1 0} C1 {0 0 0} N 1}} Bounds {0.25 0.5} Encode {0 1 0 1 0 1}} Extend {0 1}", try pdfOutcome(&it, "ztcl::pdf get $r [list {*}$res Shading Sh1] -plain 1"));
    try std.testing.expectEqualStrings("FunctionType 2 Domain {0 1} C0 {1 0 0} C1 {0 0 1} N 1", try pdfOutcome(&it, "ztcl::pdf get $r [list {*}$res Shading Sh0 Function] -plain 1"));
    const cases = [_][2][]const u8{
        .{ "ztcl::pdf shading $d -coords {0 0 1 1} -extend {1 1}", "a shading needs -coords and -stops | ZTCL PDF SHADING" },
        .{ "ztcl::pdf shading $d -coords {0 0 1} -stops {0 {0 0 0}}", "the -coords of a linear shading are x0 y0 x1 y1 | ZTCL PDF SHADING" },
        .{ "ztcl::pdf shading $d -type radial -coords {0 0 1 1} -stops {0 {0 0 0}}", "the -coords of a radial shading are x0 y0 r0 x1 y1 r1 | ZTCL PDF SHADING" },
        .{ "ztcl::pdf shading $d -type radial -coords {0 0 -1 0 0 1} -stops {0 {0 0 0}}", "a radius is 0 or more | ZTCL PDF SHADING" },
        .{ "ztcl::pdf shading $d -coords {0 0 1 1} -stops {0.5 {0 0 0} 0.25 {1 1 1}}", "-stops is a list of an offset from 0 to 1 and a color for each stop, from 1 to 64 stops, with offsets in order | ZTCL PDF SHADING" },
        .{ "ztcl::pdf shading $d -coords {0 0 1 1} -stops {0 {0 0 0} 1}", "-stops is a list of an offset from 0 to 1 and a color for each stop, from 1 to 64 stops, with offsets in order | ZTCL PDF SHADING" },
        .{ "ztcl::pdf shading $d -coords {0 0 1 1} -stops {0 {0 0 0}} -extend 1", "-extend is a list of 2 booleans: before the start and after the end | ZTCL PDF SHADING" },
        .{ "ztcl::pdf shading $d -type conic -coords {0 0 1 1} -stops {0 {0 0 0}}", "bad type \"conic\": must be linear or radial | TCL LOOKUP INDEX type conic" },
        .{ "ztcl::pdf path $d $p {M0 0} -paint 5", "there is no shading 5 | ZTCL PDF INDEX" },
        .{ "ztcl::pdf group $d $p end", "the page 0 has no group to end | ZTCL PDF STATE" },
        .{ "ztcl::pdf group $d $p start", "bad action \"start\": must be begin or end | TCL LOOKUP INDEX action start" },
        .{ "ztcl::pdf mask $d $p begin -type red", "bad type \"red\": must be luminosity or alpha | TCL LOOKUP INDEX type red" },
        .{ "ztcl::pdf group $d $p begin -opacity 3", "an opacity is a number from 0 to 1 | ZTCL PDF NUMBER" },
        .{ "ztcl::pdf mask $d $p", "wrong # args: should be \"ztcl::pdf mask doc page begin|end ?-type luminosity|alpha?\" | TCL WRONGARGS" },
        .{ "ztcl::pdf group $d $p end extra", "wrong # args: should be \"ztcl::pdf group doc page begin|end ?-opacity a? ?-blend mode?\" | TCL WRONGARGS" },
        // A group with no end stops bytes and the commands of open, and
        // an end of the other kind is no end.
        .{ "ztcl::pdf group $d $p begin; ztcl::pdf bytes $d", "a page has a group or a mask with no end | ZTCL PDF STATE" },
        .{ "ztcl::pdf mask $d $p end", "the page 0 has no mask to end | ZTCL PDF STATE" },
        .{ "ztcl::pdf extract $d 1", "a page has a group or a mask with no end | ZTCL PDF STATE" },
        .{ "ztcl::pdf group $d $p end; expr {[string length [ztcl::pdf bytes $d]] > 0}", "1" },
    };
    for (cases) |c| try std.testing.expectEqualStrings(c[1], try pdfOutcome(&it, c[0]));
}

test "ztcl::pdf: the palette of an image is encrypted with the other strings of a file" {
    var it: Interp = undefined;
    try pdfTestInterp(&it);
    defer it.deinit();
    try it.allow(@backingInt(interp.Capability.random));
    try std.testing.expectEqualStrings("1", try pdfOutcome(&it,
        \\set fh [open docs/images/pdf/labels.png rb]; set png [read $fh]; close $fh
        \\ztcl::pdf place $d $p [lindex [ztcl::pdf image $d $png] 0] 0 0 10 10
        \\set plain [ztcl::pdf open [ztcl::pdf bytes $d]]
        \\set enc [ztcl::pdf open [ztcl::pdf bytes $d -encrypt aes128 -password pw] -password pw]
        \\set path {Root Pages Kids 0 Resources XObject Im0 ColorSpace 3}
        \\string equal [ztcl::pdf get $plain $path] [ztcl::pdf get $enc $path]
    ));
}

test "ztcl::pdf: -compress and -ligatures read the booleans of Tcl (#760)" {
    var it: Interp = undefined;
    try pdfTestInterp(&it);
    defer it.deinit();
    _ = try it.eval("proc size {v} {set x [ztcl::pdf create -compress $v]; ztcl::pdf page $x; for {set i 0} {$i < 20} {incr i} {ztcl::pdf rect $x 0 $i $i 10 10}; set n [string length [ztcl::pdf bytes $x]]; ztcl::pdf delete $x; set n}");
    // Each false word gives the size of 0, and each true word the size of 1.
    try std.testing.expectEqualStrings("1 1 1 1 1 1 1", try pdfOutcome(&it, "list [expr {[size 1] < [size 0]}] [expr {[size no] == [size 0]}] [expr {[size false] == [size 0]}] [expr {[size off] == [size 0]}] [expr {[size yes] == [size 1]}] [expr {[size 2] == [size 1]}] [expr {[size on] == [size 1]}]"));
    try std.testing.expectEqualStrings("expected boolean value but got \"x\" | TCL VALUE NUMBER", try pdfOutcome(&it, "ztcl::pdf create -compress x"));
    try std.testing.expectEqualStrings("expected boolean value but got \"x\" | TCL VALUE NUMBER", try pdfOutcome(&it, "ztcl::pdf text $d $p $f 10 72 700 fi -ligatures x"));
    // A refused -compress makes no document: the handles before and
    // after it have numbers that follow.
    try std.testing.expectEqualStrings("1", try pdfOutcome(&it, "set a [ztcl::pdf create]; catch {ztcl::pdf create -compress x}; set b [ztcl::pdf create]; expr {[string range $b 3 end] - [string range $a 3 end]}"));
}

test "ztcl::pdf: a color and a line width outside their range are errors (#760)" {
    var it: Interp = undefined;
    try pdfTestInterp(&it);
    defer it.deinit();
    const color_msg = "a color is a list of 3 numbers from 0 to 1 | ZTCL PDF COLOR";
    try std.testing.expectEqualStrings(color_msg, try pdfOutcome(&it, "ztcl::pdf text $d $p $f 10 72 700 x -color {2 0 0}"));
    try std.testing.expectEqualStrings(color_msg, try pdfOutcome(&it, "ztcl::pdf rect $d $p 0 0 10 10 -fill {0 -0.5 0}"));
    try std.testing.expectEqualStrings(color_msg, try pdfOutcome(&it, "ztcl::pdf text $d $p $f 10 72 700 x -color red"));
    try std.testing.expectEqualStrings("", try pdfOutcome(&it, "ztcl::pdf line $d $p 0 0 100 100 -width 0 -color {0 0.5 1}"));
    try std.testing.expectEqualStrings("a line width is 0 or more | ZTCL PDF NUMBER", try pdfOutcome(&it, "ztcl::pdf line $d $p 0 0 100 100 -width -1"));
}

test "ztcl::pdf: the subcommand is checked before the handle, and each lookup has a code (#760)" {
    var it: Interp = undefined;
    try pdfTestInterp(&it);
    defer it.deinit();
    const sub = "unknown subcommand \"{s}\": must be annotate, annotations, annotdelete, annotset, bytes, clip, create, delete, dest, display, extract, font, get, group, image, info, insert, line, link, mask, measure, metadata, move, new, open, outline, page, pageinfo, pages, pageset, path, place, rect, remove, restore, save, search, set, shading, status, stream, text, or transform | TCL LOOKUP SUBCOMMAND {s}";
    try std.testing.expectEqualStrings(std.fmt.comptimePrint(sub, .{ "bogus", "bogus" }), try pdfOutcome(&it, "ztcl::pdf bogus"));
    try std.testing.expectEqualStrings(std.fmt.comptimePrint(sub, .{ "bogus", "bogus" }), try pdfOutcome(&it, "ztcl::pdf bogus x"));
    try std.testing.expectEqualStrings(std.fmt.comptimePrint(sub, .{ "bogus", "bogus" }), try pdfOutcome(&it, "ztcl::pdf bogus $d"));
    try std.testing.expectEqualStrings(std.fmt.comptimePrint(sub, .{ "pa", "pa" }), try pdfOutcome(&it, "ztcl::pdf pa $d"));
    // A known subcommand keeps the checks of the count and the handle.
    try std.testing.expectEqualStrings("wrong # args: should be \"" ++ pdf_usage ++ "\" | TCL WRONGARGS", try pdfOutcome(&it, "ztcl::pdf page"));
    try std.testing.expectEqualStrings("can not find document \"x\" | ZTCL PDF HANDLE", try pdfOutcome(&it, "ztcl::pdf page x"));
    try std.testing.expectEqualStrings("unknown option \"-bogus\": the options are -color, -ligatures | TCL LOOKUP INDEX option -bogus", try pdfOutcome(&it, "ztcl::pdf text $d $p $f 10 72 700 x -bogus 1"));
    try std.testing.expectEqualStrings("unknown key \"Bogus\": the keys are Title, Author, Subject, and Keywords | TCL LOOKUP INDEX key Bogus", try pdfOutcome(&it, "ztcl::pdf info $d Bogus x"));
}

test "ztcl::pdf: a font with no glyph is a bad font (#873)" {
    var it: Interp = undefined;
    try pdfTestInterp(&it);
    defer it.deinit();
    // The font of the test with `numGlyphs` of its `maxp` table at 0.
    // `ztcl::pdf bytes` wrote outside a slice of no element for it.
    _ = try it.eval(
        \\binary scan $bytes @4Su n
        \\set bad $bytes
        \\for {set i 0} {$i < $n} {incr i} {
        \\    binary scan $bytes @[expr {12 + 16 * $i}]a4IuIu tag sum off
        \\    if {$tag eq "maxp"} {set bad [string replace $bytes [expr {$off + 4}] [expr {$off + 5}] \0\0]}
        \\}
    );
    try std.testing.expectEqualStrings("0", try it.str(try it.eval("expr {$bad eq $bytes}")));
    try std.testing.expectEqualStrings("1 {ZTCL PDF FONT}", try it.str(try it.eval("list [catch {ztcl::pdf font $d $bad} m o] [dict get $o -errorcode]")));
    // The document still writes with its good font.
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("ztcl::pdf text $d $p $f 12 10 10 A; expr {[string length [ztcl::pdf bytes $d]] > 1000}")));
}

test "ztcl::pdf: text gives the width of measure, and a 16-bit PNG has the message of an image (#760)" {
    var it: Interp = undefined;
    try pdfTestInterp(&it);
    defer it.deinit();
    try std.testing.expectEqualStrings("1", try pdfOutcome(&it, "set w [ztcl::pdf text $d $p $f 24 72 700 {Hello, PDF}]; expr {$w eq [ztcl::pdf measure $d $f 24 {Hello, PDF}] && [string length $w] < 10}"));
    // A PNG of 1 by 1 with 16 bits for each sample: the signature, IHDR,
    // and IEND.
    try std.testing.expectEqualStrings("the image has a form that ztcl::pdf does not read (an interlaced PNG, or a PNG with a bit depth other than 8) | ZTCL PDF UNSUPPORTED", try pdfOutcome(&it, "ztcl::pdf image $d [binary format H* 89504e470d0a1a0a0000000d494844520000000100000001100000000000000000000000000049454e44ae426082]"));
    try std.testing.expectEqualStrings("the font has a form that ztcl::pdf does not read (CFF2 outlines or a font collection) | ZTCL PDF UNSUPPORTED", try pdfOutcome(&it, "ztcl::pdf font $d [binary format H* 747463660000000000000000]"));
}

const t = std.testing;

/// The result of `script`, or the message and the `-errorcode` of its
/// error as `message | code`.
pub fn outcome(it: *Interp, script: []const u8) ![]const u8 {
    try it.setVar("script", .{ .str = script });
    return it.str(try it.eval("if {[catch $script m o]} {set m \"$m | [dict get $o -errorcode]\"}; set m"));
}

/// An interpreter with both modules, the files of the host for a font of
/// the book, a document `$d`, and the font as `$font` and as `$f` of the
/// document.
pub fn testInterp(it: *Interp) !void {
    try it.init(t.allocator);
    errdefer it.deinit();
    try it.allow(@backingInt(interp.Capability.channels) | @backingInt(interp.Capability.file));
    try @import("../fsroot.zig").setHost(it);
    _ = try it.eval(
        \\package require ztcl::pdf
        \\package require ztcl::typeset
        \\set fh [open book/fonts/SourceSerif4-Regular.ttf rb]; set bytes [read $fh]; close $fh
        \\set font [ztcl::typeset font load $bytes]
        \\set d [ztcl::pdf create]
        \\set f [ztcl::pdf font $d $bytes]
    );
}

test "ztcl::typeset: markdown names itself in its usage (#762)" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    const usage = "wrong # args: should be \"ztcl::typeset markdown doc text -fonts dict ?-style dict? ?-run prefix?\" | TCL WRONGARGS";
    try t.expectEqualStrings(usage, try outcome(&it, "ztcl::typeset markdown"));
    try t.expectEqualStrings(usage, try outcome(&it, "ztcl::typeset markdown $d x"));
    try t.expectEqualStrings(usage, try outcome(&it, "ztcl::typeset markdown $d x -style {}"));
    try t.expectEqualStrings("wrong # args: should be \"ztcl::typeset book doc chapters -fonts dict ?-style dict? ?-run prefix? ?-front dict? ?-pdfa level?\" | TCL WRONGARGS", try outcome(&it, "ztcl::typeset book $d {}"));
}

test "ztcl::typeset: -patterns takes the patterns of a language that is not in the program (#1565)" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    try t.expectEqualStrings("no hyphenation patterns for \"de\": the languages are da, en-us, es, fr, it, or pt; -patterns takes the text of others | ZTCL TYPESET LANG", try outcome(&it, "ztcl::typeset hyphenate wort -lang de"));
    try t.expectEqualStrings("ab-ba xy-xy abb-aa", try outcome(&it,
        \\list [ztcl::typeset hyphenate abba -lang de -patterns "b1b"] [ztcl::typeset hyphenate xyxy -patterns "y1x"] [ztcl::typeset hyphenate abbaa -patterns "b1b abb-aa"]
    ));
    try t.expectEqualStrings("the text of -patterns is larger than 1 MiB | ZTCL TYPESET SIZE", try outcome(&it, "ztcl::typeset hyphenate abba -patterns [string repeat {b1b } 262145]"));
    try t.expectEqualStrings("ab-ba", try outcome(&it, "ztcl::typeset hyphenate abba -patterns [string repeat {b1b } 262144]"));
    // The program's own patterns come back, and break takes the option.
    try t.expectEqualStrings("type-set-ting abba", try outcome(&it, "list [ztcl::typeset hyphenate typesetting] [ztcl::typeset hyphenate abba]"));
    try t.expectEqualStrings("ab- babb", try outcome(&it, "lmap l [ztcl::typeset break abbabb -width 5 -patterns b1b] {dict get $l text}"));
}

test "ztcl::typeset: a break that ends at the compute limit takes each unit, and a catch does not stop the error (#1561)" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    // 27,000 words: the text costs 528 units, and the line breaker needs
    // more steps than the other units give.
    _ = try it.eval("set text [string repeat {The quick brown fox jumps over the lazy dog. } 3000]");
    it.compute_limit = 3000;
    try t.expectError(error.TclError, it.eval("catch {ztcl::typeset break $text -width 60}"));
    try t.expectEqualStrings("compute limit reached", try it.str(it.result));
    try t.expectEqual(@as(u64, 0), it.compute_limit);
}

test "ztcl::typeset: an unknown subcommand, option, and value have error codes (#762)" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    const sub = "unknown subcommand \"{s}\": must be book, break, epub, font, html, hyphenate, justify, markdown, pages, or svg | TCL LOOKUP SUBCOMMAND {s}";
    try t.expectEqualStrings(std.fmt.comptimePrint(sub, .{ "bogus", "bogus" }), try outcome(&it, "ztcl::typeset bogus"));
    try t.expectEqualStrings(std.fmt.comptimePrint(sub, .{ "h", "h" }), try outcome(&it, "ztcl::typeset h x"));
    try t.expectEqualStrings("unknown option \"-bogus\": the options are -width, -font, -size, -method, -hyphenate, -indent, -tolerance, -align, -lang, -patterns | TCL LOOKUP INDEX option -bogus", try outcome(&it, "ztcl::typeset justify x -width 5 -bogus 1"));
    try t.expectEqualStrings("unknown method \"bogus\": must be total or greedy | TCL LOOKUP INDEX method bogus", try outcome(&it, "ztcl::typeset break x -width 7 -method bogus"));
    try t.expectEqualStrings("unknown alignment \"up\": must be justify, left, right, or center | TCL LOOKUP INDEX alignment up", try outcome(&it, "ztcl::typeset break x -width 7 -align up"));
    try t.expectEqualStrings("-lines is 1 to 10000, -columns 1 to 100, -gap 0 to 100 | ZTCL TYPESET VALUE", try outcome(&it, "ztcl::typeset pages {3} -lines 0"));
    try t.expectEqualStrings("-width must be more than 0 | ZTCL TYPESET VALUE", try outcome(&it, "ztcl::typeset break x -width 0"));
    try t.expectEqualStrings("a chapter is a list of {name number text ?images? ?kind?} | ZTCL TYPESET VALUE", try outcome(&it, "ztcl::typeset book $d {x} -fonts [list serif $f]"));
    try t.expectEqualStrings("unknown style key \"bogus\" | TCL LOOKUP INDEX {style key} bogus", try outcome(&it, "ztcl::typeset markdown $d x -fonts [list serif $f] -style {bogus 1}"));
    // The codes of before stay.
    try t.expectEqualStrings("can not find font \"font9\" | ZTCL TYPESET HANDLE", try outcome(&it, "ztcl::typeset font metrics font9 10"));
    try t.expectEqualStrings("-fonts needs at least the key serif | ZTCL TYPESET FONTS", try outcome(&it, "ztcl::typeset markdown $d x -fonts {}"));
}

test "ztcl::typeset: font metrics and break -font give the digits of a 32-bit number (#762)" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    try t.expectEqualStrings("10.36 6.7 4.75", try outcome(&it, "set m [ztcl::typeset font metrics $font 10]; list [dict get $m ascent] [dict get $m capheight] [dict get $m xheight]"));
    // No number of a line has more than the 9 digits of a 32-bit number.
    try t.expectEqualStrings("0", try outcome(&it,
        \\set long 0
        \\foreach line [ztcl::typeset break "The quick brown fox jumps over the lazy dog and runs away" -width 120 -font $font -size 12] {
        \\    foreach n [list [dict get $line ratio] [dict get $line width] {*}[dict keys [dict get $line words]]] {
        \\        if {[string length [string map {- {} . {}} $n]] > 9} {incr long}
        \\    }
        \\}
        \\set long
    ));
}

test "ztcl::typeset: no line of break is wider than -width, in each alignment" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    // The lines of a ragged paragraph and the last line of a justified one were
    // up to a third of a space for each gap too wide.
    try t.expectEqualStrings("0 0 0 0", try outcome(&it,
        \\lmap align {justify left right center} {
        \\    set over 0
        \\    for {set w 120} {$w <= 320} {incr w} {
        \\        foreach line [ztcl::typeset break "A boat on a bright track through a channel, inside the ring of a compass. The blank pages are gone, and 196 are left." -width $w -font $font -size 9.4 -align $align] {
        \\            set words [dict get $line words]
        \\            set end [expr {[lindex $words end-1] + [ztcl::typeset font measure $font 9.4 [lindex $words end]]}]
        \\            if {$end > $w + 0.01 || [dict get $line width] > $w + 0.01 || [lindex $words 0] < -0.01} {incr over}
        \\        }
        \\    }
        \\    set over
        \\}
    ));
}

test "ztcl::pdf: readDocument gives the document of a handle to a host in Zig (ztk#1756)" {
    var it: Interp = undefined;
    try pdfTestInterp(&it);
    defer it.deinit();
    _ = try it.eval("ztcl::pdf text $d $p $f 12 72 700 Hello");
    const d = try readDocument(&it, try it.eval("set d"));
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var cache: std.AutoHashMapUnmanaged(u32, *reader.fonts.Font) = .empty;
    const dl = try reader.display.page(d, arena.allocator(), 0, &cache, true);
    var glyphs: usize = 0;
    for (dl.items) |item| glyphs += @intFromBool(item.kind == .glyph);
    try std.testing.expectEqual(@as(usize, 5), glyphs);
    try std.testing.expectEqualStrings("can not find document \"pdf9\" | ZTCL PDF HANDLE", try pdfOutcome(&it, "ztcl::pdf pages pdf9"));
    try std.testing.expectError(error.TclError, readDocument(&it, .{ .str = "pdf9" }));
}

test "ztcl::pdf display charges the outline programs of the fonts (#2587)" {
    var it: Interp = undefined;
    try pdfTestInterp(&it);
    defer it.deinit();
    const data = try reader.display.testHeavyFontPdf(it.alloc(), 3, 10_000);
    try it.setVar("data", .{ .str = data });
    _ = try it.eval("set r [ztcl::pdf open $data]");
    it.compute_limit = 100_000;
    try std.testing.expectEqualStrings("3", try it.str(try it.eval("llength [dict get [ztcl::pdf display $r 1] items]")));
    // 60,004 operators are 937 units.
    try std.testing.expect(100_000 - it.compute_limit >= 937);
    it.compute_limit = 500;
    try std.testing.expectError(error.TclError, it.eval("ztcl::pdf display $r 1"));
    try std.testing.expectEqualStrings("compute limit reached", try it.str(it.result));
}

test "ztcl::typeset: epub and html write a book (#1563)" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    try t.expectEqualStrings("PK 1", try outcome(&it,
        \\set z [ztcl::typeset epub {{One 1 "# One\n\nText."}} -front {title T lang de}]
        \\list [string range $z 0 1] [expr {[string first "<dc:language>de" $z] > 0}]
    ));
    try t.expectEqualStrings("1", try outcome(&it,
        \\set h [ztcl::typeset html {{One 1 "# One\n\nA & b."}}]
        \\expr {[string first "<p>A &amp; b.</p>" $h] > 0}
    ));
    try t.expectEqualStrings("unknown front key \"x\" | TCL LOOKUP INDEX {front key} x", try outcome(&it, "ztcl::typeset html {} -front {x 1}"));
    try t.expectEqualStrings("1", try outcome(&it, "expr {[string first \"url(fonts/serif.otf)\" [ztcl::typeset epub {} -fonts {serif OTTO}]] > 0}"));
    try t.expectEqualStrings("unknown option \"-fonts\": the options are -front | TCL LOOKUP INDEX option -fonts", try outcome(&it, "ztcl::typeset html {} -fonts {}"));
}
