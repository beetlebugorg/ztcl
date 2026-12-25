# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The checks of the area docs: the command reference, the pages that the
# runner makes, the examples of the pages, and the site (docs/dev/dev-
# tool.md).

namespace eval dev::check {

# Each registered command and each subcommand of an ensemble has an
# entry in the command reference.
check ref-coverage docs {
    set out [ztcl tools/docs/ref-coverage.tcl [runner]]
    if {[regexp {(\d+) commands} $out - n]} {metric commands $n "" -better high}
}

# The examples of the command reference and of each page with a mark
# (`run`, `session`, `console`) give the output that the page shows.
check doc-examples docs {
    set out [ztcl tools/docs/doc-examples.tcl [runner] --jobs 0 --reference --pages]
    if {[regexp {(\d+) examples} $out - n]} {metric examples $n "" -better high}
}

# Each page of docs/ is in the list of the site, or says why not.
check doc-coverage docs {
    ztcl tools/docs/doc-coverage.tcl [runner]
}

# The lint of the command reference.
check refdoc-lint docs {
    sh [shellQuote [runner]] --allow interp,file,channels,exec --tclsh tools/refdoc.tcl lint
}

# Each table line of a page of a module names an entry of the reference
# (docs/dev/pages.md). The docs build writes the tables: they are not in
# git (ztcl#2365).
check module-tables docs {
    sh [shellQuote [runner]] --allow interp,file,channels,exec --tclsh tools/refdoc.tcl tables -check
}

# The doc pack of `ztcl doc` (tools/release/docs.tcl): the names of the
# commands, the subcommands, and the modules, and text with no mark of a
# link or of a directive.
check doc-pack docs {
    set d [tmp doc-pack]
    set z [runner]
    sh [shellQuote $z] --allow interp,file,channels,exec --tclsh tools/release/docs.tcl [shellQuote $d/docs]
    set index [dev::read $d/docs/index.txt]
    foreach row {{lsort ref/lsort.txt} {{string range} ref/string.range.txt} {tsv::set ref/tsv.set.txt} {ztcl::avr modules/avr.txt} {ztcl::json {ref/ztcl-json.txt modules/json.txt}}} {
        lassign $row name files
        want "the files of $name" [string match "*\n$name\t$files\n*" $index] 1
    }
    metric names [llength [split $index \n]]
    match "the page of lsort" [dev::read $d/docs/ref/lsort.txt] "lsort \\?OPTION*DESCRIPTION*OPTIONS*-dictionary*EXAMPLES*ERRORS*"
    match "the page of ztcl::json has the commands" [dev::read $d/docs/modules/json.txt] "*ztcl::json parse \\?-null VALUE*Errors*ZT JSON SYNTAX*"
    set marks {}
    foreach f [concat [glob $d/docs/ref/*.txt] [glob $d/docs/modules/*.txt]] {
        if {[regexp -line {\]\(cmd:|^<!--|^\[//\]} [dev::read $f]]} {lappend marks [file tail $f]}
    }
    want "no page has a mark of a link or a directive" $marks {}
}

# docs/sdks.md names each file of a release: the list at the top of
# .github/workflows/release.yml, with each {A,B} part as each choice.
# A file of the libztcl SDK is on the page as libztcl-VERSION-TARGET,
# or libztcl8.6-VERSION-TARGET for Tcl 8.6.
check sdks-doc docs {
    set f [open .github/workflows/release.yml]
    set yml [read $f]
    close $f
    set f [open docs/sdks.md]
    fconfigure $f -encoding utf-8
    set page [read $f]
    close $f
    set names {}
    set on 0
    foreach line [split $yml \n] {
        if {[string match "# The files of a release*" $line]} { set on 1; continue }
        if {!$on} continue
        if {![regexp {^#   (\S+)} $line -> name]} break
        if {$name eq "SHA256SUMS"} break
        set todo [list $name]
        while {[llength $todo]} {
            set todo [lassign $todo n]
            if {[regexp {^(.*?)\{([^\}]*)\}(.*)$} $n -> a choices b]} {
                foreach c [split $choices ,] { lappend todo $a$c$b }
            } else {
                lappend names $n
            }
        }
    }
    if {![llength $names]} { fail "no list of the files of a release in release.yml" }
    set missing {}
    foreach n $names {
        if {[string match libztcl*.symbols.tar.gz $n]} { set n libztcl-VERSION-TARGET.symbols.tar.gz }
        if {[string match libztcl-* $n] && ![string match *.symbols.tar.gz $n]} { set n libztcl-VERSION-TARGET.tar.gz }
        if {[string match libztcl8.6-* $n]} { set n libztcl8.6-VERSION-TARGET.tar.gz }
        if {[string match ztcl-runtime-* $n]} { set n ztcl-runtime-VERSION-TARGET.gz }
        if {[string first $n $page] < 0} { lappend missing $n }
    }
    if {[llength $missing]} { fail "docs/sdks.md has no row for [join [lsort -unique $missing] {, }]" }
}

# The ports of the command reference to C, Zig, Go, and Rust: each
# entry has a port or waits in tools/docs/ports-pending.tsv, and each
# language with its compiler on the PATH prints the results of the
# reference (ztcl#2047, ztcl#2049).
check ports docs {
    zig build install embed wasm bindgen
    set z [shellQuote [runner]]
    set d [tmp ports]
    sh $z --allow interp,file,channels,exec --tclsh tools/docs/ports.tcl $d
    set out [sh $z --allow file,channels --tclsh tools/docs/ports-pending.tcl $d]
    if {[regexp {(\d+) entries with no port} $out - n]} {metric no-port $n "" -better low}
    # Each language of PORTS_LANGS, such as "c zig go rust js", must build: CI
    # gives each one. With none, each language whose compiler is on the PATH.
    sh $z --allow file,channels,exec,env --tclsh tools/docs/ports-check.tcl $d {*}[env PORTS_LANGS]
}

# The self test of the tool of the command reference.
check refdoc-selftest docs {
    sh -cases [shellQuote [runner]] --allow interp,file,channels,exec --tclsh tools/refdoc.tcl selftest
}

# `ztcl top` draws the screens of docs/images/observe with no error. The
# docs build writes them: they are not in git (ztcl#2365).
check top-shots docs {
    set d [tmp shots]
    sh [shellQuote [runner]] top --shots $d
    foreach f [lsort [glob -nocomplain $d/*.svg]] {shot $f [file rootname [file tail $f]]}
    metric screens [llength [glob -nocomplain $d/*.svg]]
}

# The examples of the typesetter make good PDFs, and the text of the
# terminal fits in 48 columns.
check typeset docs {
    set z [file normalize [runner]]
    ztcl tools/docs/doc-examples.tcl $z docs/modules/typeset.md
    set d [tmp pdf]
    foreach e {invoice report letter manual labels} {
        step "examples/pdf/$e.tcl"
        sh [shellQuote $z] --allow channels,file --tclsh examples/pdf/$e.tcl $d/$e.pdf
    }
    sh [shellQuote $z] --allow channels,file --tclsh examples/typeset/compare.tcl $d/compare.pdf
    step "the book"
    sh [shellQuote $z] --allow channels,file,exec --exec-allow sh --tclsh book/build.tcl [shellQuote $z] $d/book.pdf
    sh -cases [shellQuote $z] --allow file,channels,exec --tclsh tools/docs/pdf-check.tcl {*}[lsort [glob $d/*.pdf]]
    foreach f [lsort [glob $d/*.pdf]] {artifact $f [file tail $f]}
    metric book-size [expr {[file size $d/book.pdf] / 1024}] KiB
    set wide 0
    foreach line [split [dict get [prog $z examples/typeset/terminal.tcl] out] \n] {
        set wide [expr {max($wide, [string length $line])}]
    }
    metric terminal-columns $wide
    expect $wide <= 48 "the text of the terminal is too wide"
    # epubcheck of the W3C is a tool of the test host, and no part of ztcl.
    step "examples/typeset/epub.tcl"
    sh [shellQuote $z] --allow channels,file --tclsh examples/typeset/epub.tcl $d/book.epub
    artifact $d/book.epub book.epub
    if {[auto_execok epubcheck] ne ""} {
        sh epubcheck --failonwarnings $d/book.epub
    } else {step "no epubcheck on the PATH: the archive is not checked"}
    step "the hyphenation of the pattern files"
    foreach {file word want} {
        hyph-de-1996 Silbentrennung Sil-ben-tren-nung
        hyph-nl woordafbreking woord-af-bre-king
        hyph-no orddeling ord-de-ling
    } {
        set got [string trim [dict get [prog $z --allow file,channels examples/typeset/hyphenate.tcl examples/typeset/hyphenation/$file.pat.txt $word] out]]
        expect $got eq $want "the hyphens of $file are wrong"
    }
}

# The examples of the use-case pages (examples/usecases/).
check usecases docs {
    sh -cases [shellQuote [runner]] --allow file,channels,exec,env --tclsh tests/usecases.tcl [shellQuote [file normalize [runner]]]
}

# The examples of the debugging pages, and the lines that the pages show.
check debug-examples docs {
    sh -cases [shellQuote [runner]] --allow file,channels,exec,env --tclsh tests/debug-examples.tcl [shellQuote [file normalize [runner]]]
}

# The style of the pages: the words, the length of a sentence, the links.
check doc-style site {
    set out [sh -cases [shellQuote [runner]] --allow file,channels --tclsh tools/doc-style.tcl]
    if {[regexp {(\d+) pages} $out - n]} {metric pages $n}
}

# The site builds with Flight Manual (tools/docs/site.tcl), no page shows a
# comment of the Markdown as text, and each page has its theme, its
# contrast, and its fonts.
check site site -needs markdown {
    set site [file join [env DEV_RUN] site]
    file delete -force $site
    step "build the site"
    sh [shellQuote [runner]] --allow file,channels,exec --tclsh tools/docs/site.tcl [shellQuote $site]
    set pages [llength [split [string trim [sh "find [shellQuote $site] -name index.html"]] \n]]
    metric pages $pages "" -better high
    step "check the pages"
    sh -cases [shellQuote [runner]] --allow file,channels,exec,env,socket,package,clock,event --tclsh tests/site.tcl $site
}

# The live examples of the pages run in a browser, with a picture of each
# page.
check docs-live site -uses site -needs chrome {
    set shots [tmp shots]
    sh -cases DEV_SHOTS=$shots [shellQuote [runner]] --allow file,channels,socket,package,clock,event,exec --tclsh tools/docs/docs-live.tcl [shellQuote [file join [env DEV_RUN] site]] [shellQuote [chrome]]
}

# The accessibility of each page (docs/dev/accessibility.md): the
# contrast, the names, the tab order, the focus rings, the headings, the
# landmarks, the reflow, and the motion.
check site-a11y site -uses site -needs chrome {
    sh -cases [shellQuote [runner]] --allow file,channels,socket,package,clock,event,exec --tclsh tools/site-a11y.tcl [shellQuote [file join [env DEV_RUN] site]] [shellQuote [chrome]]
}

# The menu Language on the reference, a page of prose, a page of
# embedding, and the pane of the search, at two widths.
check site-lang site -uses site -needs chrome {
    sh -cases [shellQuote [runner]] --allow file,channels,socket,package,clock,event,exec --tclsh tools/docs/site-lang.tcl [shellQuote [file join [env DEV_RUN] site]] [shellQuote [chrome]]
}
}
