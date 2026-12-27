# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Checks the artifact suite-pages of the workflow Suite pages
# (.github/workflows/suite-pages.yml), then unpacks its files into the
# tree, for a release (docs/dev/release.md, ztcl#2610):
#
#   zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/suite/pages-artifact.tcl DIR
#
# DIR is the downloaded artifact: COMMIT, FILES, and files.tar. The run has
# to be of the commit of HEAD, FILES names only files of the pages of the
# suites (docs/dev/generated.md), and files.tar has those files and no
# other, each a plain file: no link and no folder. A fault stops the
# script before tar writes a file.

namespace eval pagesArtifact {
    # The files that ./dev suite pages writes (tools/dev/suite/pages.tcl).
    variable allowed {
        README.md
        docs/compatibility.md
        docs/dev/compatibility.md
        docs/dev/suite-counts-9.tsv
        docs/dev/suite-counts.tsv
        docs/dev/suite-tests.tsv
        docs/dev/suite.md
        docs/dev/suite9-tests.tsv
        docs/faq.md
        docs/language.md
        docs/site/compat.json
        docs/site/index.html
    }
}

# The faults of an artifact: COMMIT, the commit of HEAD, the names of
# FILES, the names in files.tar, and the lines of tar -tv for it, whose
# first character is the kind of the entry. An empty list when it is fine.
proc pagesArtifact::faults {commit head files listed verbose} {
    variable allowed
    set out {}
    if {$commit eq "" || $commit ne $head} {lappend out "the run is of \"$commit\", and HEAD is $head"}
    if {[llength $files] == 0} {lappend out "FILES names no file"}
    foreach f $files {
        if {$f ni $allowed} {lappend out "$f is no file of the pages"}
    }
    if {[lsort $listed] ne [lsort $files]} {
        lappend out "files.tar has {[join [lsort $listed] { }]}, and FILES names {[join [lsort $files] { }]}"
    }
    if {[llength $verbose] != [llength $listed]} {
        lappend out "tar -tv lists [llength $verbose] entries, and tar -t [llength $listed]"
    }
    foreach line $verbose {
        if {[string index $line 0] ne "-"} {lappend out "files.tar has an entry that is no plain file: $line"}
    }
    return $out
}

# The text of a file.
proc pagesArtifact::slurp {path} {
    set f [open $path rb]
    set data [read $f]
    close $f
    return $data
}

# The lines of a text, with no empty line.
proc pagesArtifact::lines {text} {
    lsearch -all -inline -not -exact [split [string map {\r ""} $text] \n] ""
}

if {![info exists ::pagesArtifactTest]} {
    if {[llength $argv] != 1} {
        puts stderr "use: ztcl --allow file,channels,exec --tclsh tools/suite/pages-artifact.tcl DIR"
        exit 2
    }
    set dir [lindex $argv 0]
    set tar [file join $dir files.tar]
    set commit [string trim [pagesArtifact::slurp [file join $dir COMMIT]]]
    set head [string trim [exec git rev-parse HEAD]]
    set files [pagesArtifact::lines [pagesArtifact::slurp [file join $dir FILES]]]
    # tar reads the file from its standard input: tar of Windows reads the
    # C: of a path as the name of a host.
    set listed [pagesArtifact::lines [exec tar -tf - < $tar]]
    set verbose [pagesArtifact::lines [exec tar -tvf - < $tar]]
    set faults [pagesArtifact::faults $commit $head $files $listed $verbose]
    if {[llength $faults]} {
        foreach f $faults {puts stderr "pages-artifact: $f"}
        exit 1
    }
    exec tar -xf - < $tar
    puts "pages-artifact: [llength $files] files of the run of $commit"
}
