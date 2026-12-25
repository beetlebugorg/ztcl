# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Writes a small book with ztcl::typeset epub: two chapters, a figure, a
# table, code, and the fonts of book/fonts/ in the archive.
#
#   ztcl --allow file,channels --tclsh examples/typeset/epub.tcl OUT.epub
package require ztcl::typeset

if {[llength $argv] != 1} {
    puts stderr "usage: epub.tcl OUT.epub"
    exit 2
}

proc slurp {path} {
    set f [open $path rb]
    set bytes [read $f]
    close $f
    return $bytes
}

set folder [file join [file dirname [file dirname [file dirname [file normalize [info script]]]]] book fonts]
set fonts {}
foreach {face file} {
    serif      SourceSerif4-Regular.ttf
    italic     SourceSerif4-Italic.ttf
    bold       SourceSerif4-Semibold.ttf
    bolditalic SourceSerif4-SemiboldItalic.ttf
    sans       SourceSans3-Regular.ttf
    sansbold   SourceSans3-Semibold.ttf
    mono       SourceCodePro-Regular.ttf
    monobold   SourceCodePro-Semibold.ttf
} {
    dict set fonts $face [slurp [file join $folder $file]]
}

set figure {<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 120 40" width="120" height="40"><rect x="2" y="2" width="116" height="36" fill="none" stroke="#333" stroke-width="2"/><path d="M12 30 L40 12 L68 24 L108 8" fill="none" stroke="#a33" stroke-width="3"/></svg>}

set chapters [list [list "The words" 1 {# The words {#words}

A book has a text in *italic* and in **bold**, and `code` in a line.

## A list {#list}

- The first item
- The second item

```tcl
puts "Hello, book"
```
}] [list "The picture" 2 {# The picture {#picture}

The chapter [](#words) has the text. This one has a figure.

![A line that goes up](line.svg)

| Name | Count |
|---|---:|
| Pages | 12 |
| Fonts | 8 |
} [dict create line.svg [encoding convertto utf-8 $figure]]]]

set out [open [lindex $argv 0] wb]
puts -nonewline $out [ztcl::typeset epub $chapters -front {title "A small book" author "Ada" lang en} -fonts $fonts]
close $out
