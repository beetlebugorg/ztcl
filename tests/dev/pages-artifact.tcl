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

# The lines of tar -tv for plain files of these names.
proc plain {names} {
    lmap n $names {string cat "-rw-r--r-- runner/runner 10 2026-12-27 23:00 " $n}
}
# The faults, with tar -tv of plain files of the names of the archive.
proc faults {commit head files listed} {
    pagesArtifact::faults $commit $head $files $listed [plain $listed]
}

expect "a good artifact" [faults $head $head $pages $pages] {}
expect "the order of the archive" [faults $head $head $pages [lreverse $pages]] {}
expect "another commit" [faults 1111111111111111111111111111111111111111 $head $pages $pages] \
    [list "the run is of \"1111111111111111111111111111111111111111\", and HEAD is $head"]
expect "a short form of the commit" [llength [faults 0123456 $head $pages $pages]] 1
expect "no commit" [llength [faults "" $head $pages $pages]] 1
expect "no file" [faults $head $head {} {}] {{FILES names no file}}
expect "a file of the code" [faults $head $head {src/eval.zig} {src/eval.zig}] \
    {{src/eval.zig is no file of the pages}}
expect "a path out of the tree" [faults $head $head {../docs/faq.md} {../docs/faq.md}] \
    {{../docs/faq.md is no file of the pages}}
expect "a file more in the archive" \
    [faults $head $head {docs/faq.md} {docs/faq.md src/eval.zig}] \
    {{files.tar has {docs/faq.md src/eval.zig}, and FILES names {docs/faq.md}}}
expect "a file less in the archive" [llength [faults $head $head {docs/faq.md README.md} {docs/faq.md}]] 1
expect "a link with the name of a page" \
    [pagesArtifact::faults $head $head {README.md} {README.md} {{lrwxrwxrwx runner/runner 0 2026-12-27 23:00 README.md -> ../../.ssh/id}}] \
    {{files.tar has an entry that is no plain file: lrwxrwxrwx runner/runner 0 2026-12-27 23:00 README.md -> ../../.ssh/id}}
expect "a hard link" [llength [pagesArtifact::faults $head $head {README.md} {README.md} {{hrw-r--r-- runner/runner 0 2026-12-27 23:00 README.md link to docs/faq.md}}]] 1
expect "a folder" [llength [pagesArtifact::faults $head $head {docs/faq.md} {docs/faq.md} {{drwxr-xr-x runner/runner 0 2026-12-27 23:00 docs/faq.md/}}]] 1
expect "an entry more in tar -tv" [llength [pagesArtifact::faults $head $head {README.md} {README.md} [plain {README.md docs/faq.md}]]] 1
expect "the lines of FILES" [pagesArtifact::lines "a\r\nb\n\nc\n"] {a b c}

if {$fails} {
    puts "pages-artifact: $fails failed"
    exit 1
}
puts "pages-artifact: ok"
