# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Tests of the check of the artifact suite-pages
# (tools/suite/pages-artifact.tcl): the commit of the run, the names of
# the pages, and the files of the archive.
#
# Use: ztcl --allow file,channels --tclsh tests/dev/pages-artifact.tcl

set top [file dirname [file dirname [file dirname [file normalize [info script]]]]]
set pagesArtifactTest 1
source [file join $top tools suite pages-artifact.tcl]
set fails 0

proc expect {what got want} {
    if {$got ne $want} {
        puts "FAIL $what\n  got:  $got\n  want: $want"
        incr ::fails
    }
}

set head 0123456789abcdef0123456789abcdef01234567
set pages {docs/compatibility.md docs/dev/suite-tests.tsv README.md}

expect "a good artifact" [pagesArtifact::faults $head $head $pages $pages] {}
expect "the order of the archive" [pagesArtifact::faults $head $head $pages [lreverse $pages]] {}
expect "another commit" [pagesArtifact::faults 1111111111111111111111111111111111111111 $head $pages $pages] \
    [list "the run is of \"1111111111111111111111111111111111111111\", and HEAD is $head"]
expect "a short form of the commit" [llength [pagesArtifact::faults 0123456 $head $pages $pages]] 1
expect "no commit" [llength [pagesArtifact::faults "" $head $pages $pages]] 1
expect "no file" [pagesArtifact::faults $head $head {} {}] {{FILES names no file}}
expect "a file of the code" [pagesArtifact::faults $head $head {src/eval.zig} {src/eval.zig}] \
    {{src/eval.zig is no file of the pages}}
expect "a path out of the tree" [pagesArtifact::faults $head $head {../docs/faq.md} {../docs/faq.md}] \
    {{../docs/faq.md is no file of the pages}}
expect "a file more in the archive" \
    [pagesArtifact::faults $head $head {docs/faq.md} {docs/faq.md src/eval.zig}] \
    {{files.tar has {docs/faq.md src/eval.zig}, and FILES names {docs/faq.md}}}
expect "a file less in the archive" [llength [pagesArtifact::faults $head $head {docs/faq.md README.md} {docs/faq.md}]] 1
expect "the lines of FILES" [pagesArtifact::lines "a\r\nb\n\nc\n"] {a b c}

if {$fails} {
    puts "pages-artifact: $fails failed"
    exit 1
}
puts "pages-artifact: ok"
