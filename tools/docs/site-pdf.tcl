# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Sets the user pages of the site as one book with ztcl::typeset and
# writes it as a PDF. tools/docs/site.tcl runs it at each build of the
# site and puts the file at ztcl.pdf:
#
#   ztcl --allow file,channels --tclsh tools/docs/site-pdf.tcl ROOT LIST OUT
#
# LIST has one Markdown file of ROOT on each line, in the order of the
# menu of the site. Each file is a chapter. An image of a chapter (a line
# ![alt](path)) goes in as a figure: a PNG or a JPEG as an image, an SVG
# as vectors. The fonts are the fonts of the book (book/fonts/, OFL).
#
# It prints the counts of the layout. A line past the margin, a table
# wider than the text, a page that ends short inside a chapter, or a
# message of the layout is an error: the script ends with exit code 1.
# A link to a page that is not in the book is no error.

package require ztcl::pdf
package require ztcl::typeset

lassign $argv root list out
if {$out eq ""} {
    puts stderr "usage: site-pdf.tcl ROOT LIST OUT"
    exit 2
}

proc slurp {file {binary 0}} {
    set f [open $file r]
    if {$binary} { fconfigure $f -translation binary } else { fconfigure $f -encoding utf-8 }
    set data [read $f]
    close $f
    return $data
}

set doc [ztcl::pdf create]
ztcl::pdf info $doc Title "ztcl: the documentation"
set fonts {}
foreach {key file} {
    serif SourceSerif4-Regular.ttf  italic SourceSerif4-Italic.ttf
    bold SourceSerif4-Semibold.ttf  bolditalic SourceSerif4-SemiboldItalic.ttf
    sans SourceSans3-Regular.ttf  sansbold SourceSans3-Semibold.ttf
    mono SourceCodePro-Regular.ttf  monobold SourceCodePro-Semibold.ttf
} {
    dict set fonts $key [ztcl::pdf font $doc [slurp [file join $root book fonts $file] 1]]
}

set chapters {}
set n 0
foreach file [split [string trim [slurp $list]] \n] {
    set text [slurp [file join $root $file]]
    # A Run link of a lesson (`[CODE](run: "RESULT")`) runs in the shell
    # of the site. The book has no shell: it keeps the text of the link.
    regsub -all {\[(`[^`]*`)\]\(run:(?: "(?:[^"\\]|\\.)*")?\)} $text {\1} text
    # A folded part of a page (<details>) is open in the book.
    regsub -all {</?(?:details|summary)>} $text {} text
    set images {}
    foreach {- path} [regexp -all -inline -line {^!\[[^\]]*\]\(([^)\s]+)\)} $text] {
        set image [file join $root [file dirname $file] $path]
        if {[file exists $image]} { dict set images $path [slurp $image 1] }
    }
    lappend chapters [list $file [incr n] $text $images]
}

set stats [ztcl::typeset book $doc $chapters -fonts $fonts -style {toc 2}]
set bad 0
dict for {key value} $stats {
    if {$key eq "messages"} continue
    puts "$key $value"
    if {$key in {overfull code_wide short_pages} && $value > 0} { set bad 1 }
}
# A link to a page outside the book keeps its text, and the typesetter
# says so. That is no fault of the layout.
foreach m [dict get $stats messages] {
    puts "message: $m"
    if {![string match {unknown link target *} $m]} { set bad 1 }
}

set f [open $out w]
fconfigure $f -translation binary
puts -nonewline $f [ztcl::pdf bytes $doc]
close $f
puts "wrote $out"
exit $bad
