//! Tests of `ztcl::typeset book` (cmd.zig and layout.zig): the pages, the
//! look, the space, the links, and the breaks of a whole book. Each test sets a
//! small book with a font of the repository, and reads the counts of the layout
//! or the PDF that came out.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const t = std.testing;
const cmd = @import("cmd.zig");
const Interp = @import("../interp/interp.zig").Interp;
const outcome = cmd.outcome;
const testInterp = cmd.testInterp;

test "ztcl::typeset: book sets a table and a table of contents with roman folios and links (#1562)" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    // One page of contents before the 2 pages of the text: 3 pages.
    try t.expectEqualStrings("3", try outcome(&it,
        \\set one "# One\n\n## Part\n\n| A | B |\n| :-- | --: |\n| x | 1 |\n| y | 2 |\n"
        \\set two "# Two\n\nText."
        \\dict get [ztcl::typeset book $d [list [list one 1 $one] [list two 2 $two]] -fonts [list serif $f] -style {toc 2 toc_title Inhalt}] pages
    ));
    const bytes = try outcome(&it, "ztcl::pdf bytes $d");
    try t.expect(std.mem.indexOf(u8, bytes, "/S /r /St 1") != null);
    try t.expect(std.mem.indexOf(u8, bytes, "/S /D /St 1") != null);
    // One link for each entry: two chapters and one section.
    try t.expectEqual(@as(usize, 3), std.mem.count(u8, bytes, "/Subtype /Link"));
    // A table wider than the measure is a message; a long entry of the
    // contents ends with an ellipsis.
    try t.expectEqualStrings("1", try outcome(&it,
        \\set w [string repeat x 60]
        \\set r [ztcl::typeset book $d [list [list w 1 "# [string repeat Long 30]\n\n| $w | $w |\n| - | - |\n| a | b |\n"]] -fonts [list serif $f] -style {toc 1}]
        \\llength [lsearch -all [dict get $r messages] {*a table is*}]
    ));
    try t.expectEqualStrings("toc is from 0 to 3 | ZTCL TYPESET VALUE", try outcome(&it, "ztcl::typeset book $d {} -fonts [list serif $f] -style {toc 4}"));
}

test "ztcl::typeset: book takes the keys of the look of a manual: colors, flags, and folios" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    // A ruled table with its label, a framed code block, numbered headings
    // in capitals with a rule, and folios such as "Page 1-1".
    try t.expectEqualStrings("1", try outcome(&it,
        \\set one "# One\n\n## Part\n\n| A | B |\n| :-- | --: |\n| x | 1 |\n\n```\ncode\n```\n"
        \\set st {head_upper 1 head_bold 1 number_inline 1 head_rule 1 table_grid 1 table_label 1 code_frame 1 folio_chapter 1 opener_lines 6 folio_word {Page } accent #9e2a1b text #1e1c18 gray #575146 link #9e2a1b code_bg #f5f2ea aside_bg #f5f2ea aside_bar #9e2a1b rule #8a836f}
        \\dict get [ztcl::typeset book $d [list [list one 1 $one]] -fonts [list serif $f] -style $st] pages
    ));
    try t.expectEqualStrings("a color is #rrggbb: \"red\" | ZTCL TYPESET VALUE", try outcome(&it, "ztcl::typeset book $d {} -fonts [list serif $f] -style {accent red}"));
    try t.expectEqualStrings("a color is #rrggbb: \"#12345g\" | ZTCL TYPESET VALUE", try outcome(&it, "ztcl::typeset book $d {} -fonts [list serif $f] -style {rule #12345g}"));
    try t.expectEqualStrings("opener_lines is from 5 to 20 | ZTCL TYPESET VALUE", try outcome(&it, "ztcl::typeset book $d {} -fonts [list serif $f] -style {opener_lines 4}"));
    try t.expectEqualStrings("table_grid is 0 or 1 | ZTCL TYPESET VALUE", try outcome(&it, "ztcl::typeset book $d {} -fonts [list serif $f] -style {table_grid 2}"));
}

test "ztcl::typeset: book leaves a line of the grid below the box of an aside, and below a list with list_space" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    // The lines of 15 points between two texts of the book. The box of an
    // aside goes into the line below it, so the next text stands one further.
    _ = try it.eval(
        \\proc steps {md from to args} {
        \\    set d [ztcl::pdf create]
        \\    set f [ztcl::pdf font $d $::bytes]
        \\    ztcl::typeset book $d [list [list one 1 $md]] -fonts [list serif $f] -style [list size 10.4 leading 15 {*}$args]
        \\    set r [ztcl::pdf open [ztcl::pdf bytes $d]]
        \\    lassign [lmap w [list $from $to] {lindex [dict get [lindex [ztcl::pdf search $r $w] 0] boxes] 0 1}] a b
        \\    ztcl::pdf delete $d; ztcl::pdf delete $r
        \\    return [expr {round(($a - $b) / 15.0)}]
        \\}
        \\set aside "# One\n\nText.\n\n> \[!NOTE]\n> The boxed words.\n\n"
        \\set list "# One\n\nText.\n\n- first\n- second\n\n"
    );
    try t.expectEqualStrings("2 2 2 2", try outcome(&it, "list [steps ${aside}Below. boxed Below] [steps \"${aside}- point\" boxed point] [steps \"${aside}> \\[!NOTE]\\n> Another.\" boxed Another] [steps \"${list}> \\[!NOTE]\\n> Another.\" second Another]"));
    try t.expectEqualStrings("1 2 1", try outcome(&it, "list [steps ${list}Below. second Below] [steps ${list}Below. second Below list_space 1] [steps $list first second list_space 1]"));
    // A code block goes on over the end of the page at some of these places, and
    // stands as far below the box there as a whole one (found by Drew).
    _ = try it.eval(
        \\proc gap {fill} {
        \\    set code {}; for {set i 1} {$i <= 32} {incr i} {lappend code "line$i"}
        \\    set md "# One\n\n[string repeat "Fill.\n\n" $fill]> \[!NOTE]\n> The boxed words.\n\n```\n[join $code \n]\n```\n"
        \\    set d [ztcl::pdf create]
        \\    ztcl::typeset book $d [list [list one 1 $md]] -fonts [list serif [ztcl::pdf font $d $::bytes]] -style {size 10.4 leading 15}
        \\    set r [ztcl::pdf open [ztcl::pdf bytes $d]]
        \\    lassign [lmap w {boxed line1} {lindex [ztcl::pdf search $r $w] 0}] a b
        \\    lassign [lmap w {line1 line32} {lindex [ztcl::pdf search $r $w] end}] from to
        \\    set whole [expr {[dict get $b page] == [dict get $to page]}]
        \\    set same [expr {[dict get $a page] == [dict get $b page]}]
        \\    set far [expr {round(10 * ([lindex [dict get $a boxes] 0 1] - [lindex [dict get $b boxes] 0 1]))}]
        \\    ztcl::pdf delete $d; ztcl::pdf delete $r
        \\    return [expr {$same ? [list $whole $far] : {}}]
        \\}
        \\set gaps {}; set split 0
        \\for {set n 0} {$n < 20} {incr n} {lassign [gap $n] whole far; if {$far ne "" && $far ni $gaps} {lappend gaps $far}; if {$whole eq "0"} {incr split}}
    );
    try t.expectEqualStrings("1 1", try outcome(&it, "list [expr {[lindex [lsort -integer $gaps] 0] >= 280}] [expr {$split > 3}]"));
    try t.expectEqualStrings("list_space is 0 or 1 | ZTCL TYPESET VALUE", try outcome(&it, "steps $list first second list_space 2"));
}

test "ztcl::typeset: book sets front matter, parts, and chapters on right-hand pages (#1591)" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    // With no recto: 4 pages of front matter, 1 of contents, the part
    // page, and the 2 chapters.
    try t.expectEqualStrings("8", try outcome(&it,
        \\set ch [list [list p 0 Start {} part] [list a 1 "# One\n\nText."] [list b 2 "# Two\n\nText."]]
        \\set front {title Book subtitle {A test} author Someone publisher Press notice "Line one.\nLine two."}
        \\dict get [ztcl::typeset book $d $ch -fonts [list serif $f] -style {toc 1} -front $front] pages
    ));
    // With recto: a blank page after the contents, and a blank page
    // before each chapter that would start on an even folio: the part
    // is folio 1, the chapters 3 and 5.
    try t.expectEqualStrings("11", try outcome(&it,
        \\dict get [ztcl::typeset book $d $ch -fonts [list serif $f] -style {toc 1 recto 1} -front $front] pages
    ));
    const bytes = try outcome(&it, "ztcl::pdf bytes $d");
    try t.expect(std.mem.indexOf(u8, bytes, "/S /r /St 1") != null);
    try t.expect(std.mem.indexOf(u8, bytes, "/S /D /St 1") != null);
    try t.expectEqualStrings("the kind of a chapter is chapter or part | ZTCL TYPESET VALUE", try outcome(&it, "ztcl::typeset book $d {{x 0 T {} volume}} -fonts [list serif $f]"));
    try t.expectEqualStrings("unknown front key \"isbn\" | TCL LOOKUP INDEX {front key} isbn", try outcome(&it, "ztcl::typeset book $d {} -fonts [list serif $f] -front {isbn 1}"));
    try t.expectEqualStrings("recto is 0 or 1 | ZTCL TYPESET VALUE", try outcome(&it, "ztcl::typeset book $d {} -fonts [list serif $f] -style {recto 2}"));
}

test "ztcl::typeset: book wraps long code lines and splits a long table row and code across pages (#1577)" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    // A code line of 200 columns wraps, with a comment after it and a shell
    // command with ` \`: nothing goes past the margin.
    try t.expectEqualStrings("0 0", try outcome(&it,
        \\set long "set x \[list [string repeat {alpha::beta } 18]\] ;# [string repeat {note } 20]"
        \\set sh "\$ ztcl [string repeat {--allow file } 15]"
        \\set r [ztcl::typeset book $d [list [list c 1 "# C\n\n```tcl\n$long\n```\n\n```sh\n$sh\n```\n"]] -fonts [list serif $f]]
        \\list [dict get $r code_wide] [dict get $r overfull]
    ));
    // A table of many rows of several lines goes across pages with no page
    // that ends short, and its columns fit in the measure.
    try t.expectEqualStrings("0 0", try outcome(&it,
        \\set rows "| Name | Text |\n| - | - |\n"
        \\for {set i 0} {$i < 30} {incr i} { append rows "| row $i | [string repeat {word } 40] |\n" }
        \\set r [ztcl::typeset book $d [list [list t 1 "# T\n\n$rows"]] -fonts [list serif $f]]
        \\list [dict get $r short_pages] [dict get $r overfull]
    ));
}

test "ztcl::typeset: book keeps a heading with the lines after it (#1600)" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    // A heading at the foot of a page goes to the next page with the two
    // lines of the list after it.
    try t.expectEqualStrings("0", try outcome(&it,
        \\set src "# H\n\n[string repeat {Line of text. } 300]\n\n## Last\n\n- one\n- two\n"
        \\set bad 0
        \\for {set n 12} {$n < 40} {incr n} {
        \\    set x [ztcl::pdf create -compress 0]; set fx [ztcl::pdf font $x $bytes]
        \\    ztcl::typeset book $x [list [list h 1 $src]] -fonts [list serif $fx] -style [list lines $n]
        \\    set b [ztcl::pdf bytes $x]; ztcl::pdf delete $x
        \\    set head [lindex [regexp -all -inline {/Dest \[(\d+) 0 R /XYZ 0 } $b] end]
        \\    set last 0
        \\    foreach {- p} [regexp -all -inline {(\d+) 0 obj\s*<< /Type /Page } $b] { set last [expr {max($last, $p)}] }
        \\    if {$head != $last} { incr bad }
        \\}
        \\set bad
    ));
}

test "ztcl::typeset: book sets inline HTML (#1598)" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    // Inline HTML: a key, a superscript, and a break set with no message;
    // another tag is a message, and its text stays.
    try t.expectEqualStrings("{{the HTML tag <span> is not in the book: its text stays}}", try outcome(&it,
        \\set r [ztcl::typeset book $d [list [list k 1 "# K\n\nPress <kbd>Ctrl</kbd>, x<sup>2</sup><br>and <span>this</span>."]] -fonts [list serif $f]]
        \\list [dict get $r messages]
    ));
}

test "ztcl::typeset: book links to chapters and headings with their pages (#1599)" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    // A link to another chapter and to a heading of it goes to its place
    // in the book; a link to a file that is not in the book is a message.
    try t.expectEqualStrings("1 {{unknown link target \"gone.md\"}}", try outcome(&it,
        \\set x [ztcl::pdf create -compress 0]; set fx [ztcl::pdf font $x $bytes]
        \\set one "# One\n\nSee \[two\](two.md), \[its part\](two.md#the-part), and \[gone\](gone.md)."
        \\set two "# Two\n\n## The part\n\nText."
        \\set r [ztcl::typeset book $x [list [list docs/one.md 1 $one] [list docs/two.md 2 $two]] -fonts [list serif $fx]]
        \\set b [ztcl::pdf bytes $x]; ztcl::pdf delete $x
        \\list [expr {[regexp -all {/Subtype /Link[^>]*/Dest} $b] >= 2}] [dict get $r messages]
    ));
}

test "ztcl::typeset: book links to a heading by the anchor of GitHub and of the site (#2444)" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    // "One & Two" has the anchor one--two on GitHub and one-two in the
    // HTML of ztcl::markdown: a link of either form goes to the heading.
    try t.expectEqualStrings("1 {}", try outcome(&it,
        \\set x [ztcl::pdf create -compress 0]; set fx [ztcl::pdf font $x $bytes]
        \\set a "# A\n\n## One & Two\n\nText."
        \\set b "# B\n\nSee \[one\](../README.md#one-two) and \[two\](../README.md#one--two)."
        \\set r [ztcl::typeset book $x [list [list README.md 1 $a] [list docs/b.md 2 $b]] -fonts [list serif $fx]]
        \\set p [ztcl::pdf bytes $x]; ztcl::pdf delete $x
        \\list [expr {[regexp -all {/Subtype /Link[^>]*/Dest} $p] >= 2}] [dict get $r messages]
    ));
}
