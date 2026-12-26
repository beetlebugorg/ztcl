# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: MIT
#
# The plugin of the ztcl docs site. It has the parts of
# tools/build-docs.py of ztcl that only the ztcl site uses:
#
# - pages: the lessons of the Learn course (docs/learn/NN-slug.md), and
#   the pages of the command reference from the JSON files of
#   `tools/refdoc.tcl pages` and `legacy` (tools/docs/site.tcl writes
#   them to zig-out/fm/ of the checkout);
# - source: the comment lines before a code block (<!-- run -->,
#   <!-- live -->, <!-- shell -->, <!-- helper: TITLE -->, and the
#   others of build-docs.py). The hook finds them with the events of
#   ztcl::markdown, removes them, and marks the code block with a word
#   "fm:N" in its info string;
# - fence: the HTML of each marked block (a live example, the shell of
#   the page, a helper), of a synopsis, and of a session of the shell;
# - source: also the entries of changes/ in the section Unreleased of
#   CHANGELOG.md;
# - html: the Run links, the first link of a command in a lesson, the
#   placeholders of a heading, the charts with a dark form, the shell of
#   the course, the icon of the PDF, and the index of the reference;
# - nav: the commands of the reference in the menu, and the buttons that
#   show them by group or from A to Z;
# - files: also pdf-pages.txt, the pages of the book ztcl.pdf;
# - head: the scripts of a page;
# - files: the redirects of old page paths;
# - search: a short example of each command as the data of its entry;
# - searchext: a query hook for the clock.
#
# It runs in a safe interpreter with the capability file of site.fm, so
# it reads the files of the ztcl checkout with fm::read and fm::files.

package require ztcl::json
package require ztcl::markdown
# nameorder: the order of each list of commands.
eval [fm::read tools/docs/name-order.tcl]

namespace eval z {
    variable site https://beetlebug.org/ztcl/
    variable repo https://github.com/beetlebugorg/ztcl
    # The areas of the index of the reference, in order (tools/reference.py).
    variable areas {
        strings Strings lists Lists dicts {Dicts and arrays} math Math
        variables Variables control {Control flow} procs {Procs and namespaces}
        errors Errors io {Channels and I/O} files {Files and folders}
        time {Time and events} introspection Introspection
        interps {Interpreters and packages} objects Objects threads Threads
        system {The system} ztcl {ztcl modules}
    }
    variable redirects {
        npm/ install/#npm
        design/ https://github.com/beetlebugorg/ztcl/blob/main/docs/dev/design.md
        testing/ performance/
        tcl9/ language/#tcl-9
        release/ changelog/
        roadmap/ faq/#where-is-the-roadmap
    }
    variable learnAnchors {
        words-and-substitution 01 variables-and-numbers 02 lists 03 dicts 03
        control-flow 04 procs 04 strings 05 errors 06 namespaces 07
        files 08 events 09 coroutines 09 objects 10 lambdas 04
        mistakes-to-avoid 04
    }
    # The state of the build: the lessons, the first lesson, the command
    # names of the reference and their pages, the index of the reference,
    # and the state of each page (its marked blocks, its checkpoint, its
    # files, and its scripts).
    variable lessons {}
    variable first ""
    variable refNames {}
    variable refIndex ""
    variable refTops {}
    variable book {}
    variable entries {}
    variable pg {}
    # The links to the releases of each page of the changelog (z::source).
    variable clnav {}
    # The HTML of the groups of the section Unreleased (z::changelog).
    variable clgroups ""
}

proc z::esc {text} { string map {& &amp; < &lt; > &gt; \" &quot;} $text }
proc z::unesc {text} { string map {&lt; < &gt; > &quot; \" &#39; ' &amp; &} $text }

# The relative link from page FROM to page TO (build-docs.py rel).
proc z::rel {from to} {
    set a [lmap x [split [string trimright $from /] /] { if {$x eq ""} continue; set x }]
    set b [lmap x [split [string trimright $to /] /] { if {$x eq ""} continue; set x }]
    set n 0
    while {$n < [llength $a] && $n < [llength $b] && [lindex $a $n] eq [lindex $b $n]} { incr n }
    set parts [concat [lrepeat [expr {[llength $a] - $n}] ..] [lrange $b $n end]]
    if {![llength $parts]} { return ./ }
    return [join $parts /]/
}

# The page folder of a command name (tools/reference.py slug).
proc z::slug {name} {
    set s [string trim [regsub -all {[^A-Za-z0-9_-]+} [string trim $name :] -] -]
    expr {$s eq "" ? "op" : $s}
}

proc z::names {e} {
    set out [list [dict get $e name]]
    if {[dict exists $e names]} { lappend out {*}[join [dict get $e names] " "] }
    return $out
}

proc z::json {path} {
    if {[fm::kind $path] ne "file"} {
        error "$path is missing: run tools/docs/site.tcl"
    }
    ztcl::json parse [fm::read $path]
}

# The placeholders of a synopsis: each word in capitals is a <var>.
proc z::synopsis {text} {
    set out ""
    set at 0
    foreach m [regexp -all -inline -indices {\m[A-Z][A-Z0-9_]*(?:-[A-Z0-9_]+)*\M} $text] {
        lassign $m s e
        append out [esc [string range $text $at [expr {$s - 1}]]] "<var>[esc [string range $text $s $e]]</var>"
        set at [expr {$e + 1}]
    }
    return $out[esc [string range $text $at end]]
}

# A JSON object of strings.
proc z::strings {d} {
    set args {}
    dict for {k v} $d { lappend args $k [ztcl::json string $v] }
    ztcl::json object {*}$args
}

# The JSON of the state of a shell: its setup script and its files.
proc z::state {setup files} {
    ztcl::json object setup [ztcl::json string $setup] files [strings $files]
}

# ---- pages

proc z::pages {list} {
    variable lessons
    variable first
    variable refNames
    set learn {}
    set advanced {}
    foreach f [fm::files docs/learn] {
        set name [lindex [split $f /] end]
        if {![regexp {^(\d\d)-(.*)\.md$} $name -> nn]} { continue }
        set title [string trim [string trimleft [lindex [split [fm::read $f] \n] 0] "# "]]
        set n [scan $nn %d]
        set page learn/[regsub {\.md$} $name ""]/
        if {$n >= 90} {
            lappend advanced [dict create src $f page $page group "Learn: advanced" label $title class course]
        } else {
            lappend learn [dict create src $f page $page group Learn label "$n. $title" class course]
        }
    }
    set lessons $learn
    set first [dict get [lindex $learn 0] page]
    set out {}
    foreach p $list {
        if {[dict get $p src] eq "docs/language.md"} { lappend out {*}$learn }
        lappend out $p
        if {[dict get $p src] eq "docs/i18n.md"} { lappend out {*}$advanced }
    }
    # A page for each release of CHANGELOG.md (changelog/VERSION/), and
    # the list of all the releases (changelog/all/), after the page of the
    # changelog. They are not in the menu: a project with hundreds of
    # releases keeps one entry, Changelog. The book has the changelog one
    # time.
    set at [lsearch -exact [lmap p $out { dict get $p src }] CHANGELOG.md]
    set add {}
    if {$at >= 0} {
        set cl [lindex $out $at]
        lappend add [dict create src CHANGELOG.md page changelog/all/ group [dict get $cl group] label "All releases" menu 0]
        foreach v [releases [fm::read CHANGELOG.md]] {
            lappend add [dict create src CHANGELOG.md page changelog/[lindex $v 0]/ group [dict get $cl group] \
                label [lindex $v 0] menu 0]
        }
    }
    variable book
    set book [lmap p $out { dict get $p src }]
    if {[llength $add]} { set out [linsert $out [expr {$at + 1}] {*}$add] }
    set known [dict create]
    foreach p $out { dict set known [dict get $p page] 1 }
    lappend out {*}[reference $known]
    return $out
}

# The pages of the command reference, and the index for reference/.
proc z::reference {known} {
    variable areas
    set refArea [dict create]
    variable refTops
    variable refNames
    variable refIndex
    variable entries
    set entries [json zig-out/fm/legacy.json]
    set ref2 [dict create]
    set byPrefix {}
    set pages [json zig-out/fm/pages.json]
    foreach p $pages { dict set ref2 [dict get $p title] [dict get $p page] }
    set legacy [dict create]
    foreach e $entries {
        foreach n [names $e] {
            dict set legacy $n reference/[slug [dict get $e name]]/
            if {![string match *::* $n] || [string match ztcl::* $n]} {
                dict set refNames $n reference/[slug [dict get $e name]]/
            }
        }
    }
    set out {}
    set sections ""
    foreach {area label} $areas {
        set rows ""
        foreach e $entries {
            if {[dict get $e area] ne $area} { continue }
            set slug [slug [dict get $e name]]
            set page reference/$slug/
            dict set refArea $page $label
            foreach p $pages {
                if {![string match $page* [dict get $p page]]} { continue }
                set at [dict get $p page]
                set body [dict get $p body]
                set new ""
                set pos 0
                foreach {m t} [regexp -all -inline -indices {href="refdoc:([^"]*)"} $body] {
                    set target [unesc [string range $body {*}$t]]
                    append new [string range $body $pos [expr {[lindex $m 0] - 1}]]
                    append new "href=\"[esc [reflink $target $at $ref2 $legacy $known]]\""
                    set pos [expr {[lindex $m 1] + 1}]
                }
                append new [string range $body $pos end]
                set new [portTabs $at [dict get $e name] $new]
                lappend out [dict create src "" page $at group Reference label [dict get $p title] \
                    title [dict get $p title] description [dict get $p description] \
                    head "[dict get $p head]\n<script type=\"module\" src=\"[rel $at ""]assets/shell.js\"></script>\n" \
                    body $new menu 0 open 1 class course]
            }
            set cap [expr {[dict exists $e cap] ? " <span class=\"ref-cap\">[esc [dict get $e cap]]</span>" : ""}]
            set does [dict get $e does]
            set i [string first ". " $does]
            set one [expr {$i < 0 ? $does : [string range $does 0 [expr {$i - 1}]]}]
            set one "[string trimright $one .]."
            set one [regsub -all {`([^`]+)`} [esc $one] {<code>\1</code>}]
            append rows "<li data-name=\"[esc [string tolower [join [names $e] " "]]]\"><a href=\"$slug/\"><code>[esc [dict get $e name]]</code></a>$cap $one</li>"
        }
        if {$rows ne ""} {
            append sections "<section class=\"ref-area\"><h2 id=\"$area\">[esc $label]</h2><ul class=\"ref-list\">$rows</ul></section>"
        }
    }
    # The place of each command from A to Z, for the rail of the menu.
    set place [dict create]
    foreach at [nameorder [concat {*}[lmap e $entries { list [dict get $e name] reference/[slug [dict get $e name]]/ }]]] {
        dict set place $at [dict size $place]
    }
    # The commands of the rail of the menu, and the links to the previous
    # and the next page of the reference in its order: each command, then
    # its subcommands.
    set refTops {}
    foreach p $out {
        set at [dict get $p page]
        if {[regexp {^reference/[^/]+/$} $at]} {
            lappend refTops [dict get $p title] $at [expr {[dict exists $refArea $at] ? [dict get $refArea $at] : ""}] \
                [expr {[dict exists $place $at] ? [dict get $place $at] : [dict size $place]}]
        }
    }
    set n [llength $out]
    for {set i 0} {$i < $n} {incr i} {
        set p [lindex $out $i]
        set at [dict get $p page]
        set root [rel $at ""]
        set pager ""
        if {$i > 0} {
            set o [lindex $out [expr {$i - 1}]]
            append pager "<a class=\"prev\" href=\"[rel $at [dict get $o page]]\"><span>Previous</span>[esc [dict get $o title]]</a>"
        }
        if {$i + 1 < $n} {
            set o [lindex $out [expr {$i + 1}]]
            append pager "<a class=\"next\" href=\"[rel $at [dict get $o page]]\"><span>Next</span>[esc [dict get $o title]]</a>"
        }
        append pager "<a class=\"up\" href=\"[rel $at reference/]\"><span>Index</span>All commands</a>"
        dict set p body "[pdfhead [dict get $p body] $root]<nav class=\"pager\" aria-label=\"Pages\">$pager</nav>[course $at "" {}]"
        lset out $i $p
    }
    # The field of the index is a field of the search panel with the
    # filter command: (web/panel.tcl, addLocal): the same engine, and it
    # hides the rows of the list that are not results.
    set refIndex "<form class=\"search fm-search fm-local\" role=\"search\" action=\"../search/\" method=\"get\"><label class=\"visually-hidden\" for=\"ref-q\">Find a command</label><input id=\"ref-q\" type=\"search\" name=\"q\" placeholder=\"Find a command: lsort, dict, socket\" autocomplete=\"off\" spellcheck=\"false\" data-fm-pills=\"command:\" data-fm-filter=\".ref-list li\" data-fm-group=\".ref-area\" data-fm-none=\".ref-none\"></form><p class=\"ref-none\" hidden>No command matches.</p>[azList $entries $ref2]$sections"
    return $out
}

# The list of each command from A to Z above the groups of the index: each
# name of an entry one time, with a row of links to the letters. A name
# such as thread::send links to the page of the subcommand "thread send"
# when the reference has one (REF2: the title and the path of each page),
# else to the page of its entry.
proc z::azList {entries ref2} {
    set links [dict create]
    # The name of an entry links to its own page, so these names go first.
    foreach e $entries { dict set links [dict get $e name] reference/[slug [dict get $e name]]/ }
    foreach e $entries {
        set name [dict get $e name]
        foreach n [names $e] {
            if {[dict exists $links $n]} { continue }
            set sub "$name [namespace tail $n]"
            dict set links $n [expr {[dict exists $ref2 $sub] ? [dict get $ref2 $sub] : "reference/[slug $name]/"}]
        }
    }
    set jump ""
    set out ""
    set last ""
    foreach n [nameorder [concat {*}[lmap n [dict keys $links] { list $n $n }]]] {
        set letter [string toupper [string index $n 0]]
        if {$letter ne $last} {
            if {$last ne ""} { append out "</ul>" }
            set id az-[string tolower $letter]
            append jump "<a href=\"#$id\">[esc $letter]</a>"
            append out "<h3 id=\"$id\">[esc $letter]</h3><ul class=\"ref-names\">"
            set last $letter
        }
        append out "<li><a href=\"[rel reference/ [dict get $links $n]]\"><code>[string map {:: ::<wbr>} [esc $n]]</code></a></li>"
    }
    if {$last ne ""} { append out "</ul>" }
    return "<section class=\"ref-az\"><h2 id=\"a-to-z\">A to Z</h2><nav class=\"ref-letters\" aria-label=\"Letters\">$jump<a href=\"#by-group\">By group</a></nav>$out</section><span id=\"by-group\"></span>"
}

# The href of a link of a page of the reference (build-docs.py ref_link).
proc z::reflink {target at ref2 legacy known} {
    if {[regexp {^[a-z][a-z0-9+.-]*:} $target] && ![string match cmd:* $target]} { return $target }
    set frag ""
    set path $target
    regexp {^([^#]*)#(.*)$} $target -> path frag
    if {[string match cmd:* $path]} {
        set name [string range $path 4 end]
        if {[dict exists $ref2 $name]} {
            set other [dict get $ref2 $name]
        } elseif {[dict exists $legacy $name]} {
            set other [dict get $legacy $name]
        } elseif {[dict exists $legacy [lindex $name 0]]} {
            set other [dict get $legacy [lindex $name 0]]
        } else {
            error "$at: a link to a command with no page: $name"
        }
    } else {
        set other $path
        if {![dict exists $known $other] && ![string match reference/* $other]} {
            error "$at: a link to a missing page: $target"
        }
    }
    return "[rel $at $other][expr {$frag eq "" ? "" : "#$frag"}]"
}

# ---- source

# Finds each comment line before a code block, removes it, and marks the
# block with "fm:N" in its info string. The state of the page keeps the
# kind of each mark.
# The tables of the reference between their marker lines (refdoc.tcl
# `tables`): the command tables of docs/modules/ and the table of
# docs/extensions.md. tools/docs/site.tcl writes zig-out/fm/tables.json.
proc z::tables {text} {
    variable tables
    if {![info exists tables]} { set tables [json zig-out/fm/tables.json] }
    set out ""
    set at 0
    foreach {all key} [regexp -all -inline -indices {\[//\]: # \((commands \S+|extensions)\)\n} $text] {
        set k [string range $text {*}$key]
        set end [string first [expr {$k eq "extensions" ? "\[//\]: # (end extensions)" : "\[//\]: # (end commands)"}] $text [lindex $all 1]]
        if {$end < 0 || ![dict exists $tables $k]} { error "no table for ($k)" }
        append out [string range $text $at [lindex $all 1]] "\n" [dict get $tables $k] "\n"
        set at $end
    }
    append out [string range $text $at end]
}

proc z::source {page text} {
    variable pg
    if {[string first "\[//\]: # (" $text] >= 0} { set text [tables $text] }
    set p [dict get $page page]
    set src [dict get $page src]
    set st [dict create marks {} files {} checkpoint "" shell 0 helpers 0 live 0 needsShell 0 scripts {}]
    # The blocks in order: kind, start, end, attributes, and the text of
    # an html block or a heading.
    set blocks {}
    set open {}
    set depth 0
    foreach ev [ztcl::markdown events $text] {
        switch -- [lindex $ev 0] {
            enter {
                lassign $ev - kind s e attrs
                if {$kind in {html code heading paragraph table quote list rule}} {
                    lappend blocks [list $kind $s $e $attrs ""]
                    set open $kind
                }
            }
            text {
                if {$open in {html heading} && [llength $blocks]} {
                    set b [lindex $blocks end]
                    set t [expr {[llength $ev] > 3 ? [lindex $ev 3] : [string range $text [lindex $ev 1] [expr {[lindex $ev 2] - 1}]]}]
                    lset blocks end 4 "[lindex $b 4]$t"
                }
            }
            exit { set open "" }
        }
    }
    # The edits: a list of the start, the end, and the new text, done from
    # the end of the text.
    set edits {}
    set n [llength $blocks]
    for {set i 0} {$i < $n} {incr i} {
        lassign [lindex $blocks $i] kind s e attrs btext
        if {$kind eq "heading" && [string trim $btext] eq "Synopsis" && $i + 1 < $n} {
            lassign [lindex $blocks [expr {$i + 1}]] k2 s2 e2 a2
            if {$k2 eq "code" && [dict exists $a2 info] && [lindex [dict get $a2 info] 0] eq "tcl"} {
                lappend edits [mark $text $s2 syn]
            }
            continue
        }
        if {$kind ne "html"} { continue }
        set c [string trim $btext]
        if {![string match <!--* $c]} { continue }
        set next [lindex $blocks [expr {$i + 1}]]
        lassign $next k2 s2 e2 a2
        if {$k2 ne "code" || ![dict exists $a2 fenced]} {
            error "a comment line is not just before a code block: $c"
        }
        set info [expr {[dict exists $a2 info] ? [dict get $a2 info] : ""}]
        set lang [lindex $info 0]
        set code [codetext $text $s2 $e2]
        lappend edits [list $s [expr {$s2 - 1}] ""]
        if {[regexp {^<!-- file: (.*) -->$} $c -> name]} {
            dict set st files [string trim $name] $code
            lappend edits [mark $text $s2 [list file [string trim $name]]]
            continue
        }
        # The examples of the Tcl C API are C blocks that
        # tools/docs/capi-check.tcl compiles and runs: the site shows them
        # as they are.
        if {[regexp {^<!-- capi example(?:: [a-z-]+)? -->$} $c]} { continue }
        # tools/docs/doc-examples.tcl runs these commands, and the site shows
        # them as they are.
        if {[regexp {^<!-- console(?:: .*)? -->$} $c]} {
            if {$lang ne "console"} { error "a comment line is not just before a console block: $c" }
            continue
        }
        if {$lang ne "tcl"} { error "a comment line is not just before a tcl block: $c" }
        if {[string match "<!-- run:*" $c]} { continue }
        switch -regexp -matchvar m -- $c {
            {^<!-- checkpoint(: .*)? -->$} {
                dict set st checkpoint $code
                lappend edits [list $s2 [expr {$e2 - 1}] ""]
            }
            {^<!-- define -->$} { lappend edits [mark $text $s2 define] }
            {^<!-- shell -->$} {
                if {[dict get $st shell]} { error "a page has one shell" }
                dict set st shell 1
                lappend edits [mark $text $s2 shell]
            }
            {^<!-- helper: (.*) -->$} {
                dict incr st helpers
                if {![regexp -line {^# shell: none$} $code]} { dict set st needsShell 1 }
                lappend edits [mark $text $s2 [list helper [string trim [lindex $m 1]] helper-[dict get $st helpers]]]
            }
            {^<!-- dom -->$} {
                lassign [lindex $blocks [expr {$i + 2}]] k3 s3 e3 a3
                if {$k3 ne "code" || ![dict exists $a3 info] || [lindex [dict get $a3 info] 0] ne "html"} {
                    error "<!-- dom --> needs an html block after the tcl block"
                }
                dict incr st live
                lappend edits [mark $text $s2 [list live live-[dict get $st live] "" [codetext $text $s3 $e3]]]
                lappend edits [list $s3 [expr {$e3 - 1}] ""]
            }
            {^<!-- (live|run) -->$} {
                dict incr st live
                set out ""
                lassign [lindex $blocks [expr {$i + 2}]] k3 s3 e3 a3
                if {[lindex $m 1] eq "run" && $k3 eq "code" && [dict exists $a3 info] && [string trim [dict get $a3 info]] eq "text"} {
                    set out [codetext $text $s3 $e3]
                    lappend edits [list $s3 [expr {$e3 - 1}] ""]
                }
                lappend edits [mark $text $s2 [list live live-[dict get $st live] $out ""]]
            }
            default { error "an unknown comment line: $c" }
        }
    }
    if {[dict get $st needsShell] && ![dict get $st shell] && [dict get $st checkpoint] eq ""} {
        error "a page with a helper needs a shell (<!-- shell -->)"
    }
    # The marks go into the info string: an edit that inserts " fm:N" at
    # the end of the first line of the block.
    set marks {}
    set final {}
    foreach ed $edits {
        if {[lindex $ed 0] eq "mark"} {
            lassign $ed - at kind
            lappend marks $kind
            lappend final [list $at [expr {$at - 1}] " fm:[expr {[llength $marks] - 1}]"]
        } else {
            lappend final $ed
        }
    }
    dict set st marks $marks
    dict set pg $p $st
    foreach ed [lsort -integer -decreasing -index 0 $final] {
        lassign $ed s e new
        set text "[string range $text 0 [expr {$s - 1}]]$new[string range $text [expr {$e + 1}] end]"
    }
    return $text
}

# An edit that marks the code block at START with KIND: the place is the
# end of the first line of the block.
proc z::mark {text start kind} {
    set nl [string first \n $text $start]
    return [list mark $nl $kind]
}

# The text of a code block from its events, as ztcl::markdown reads it.
proc z::codetext {text s e} {
    foreach ev [ztcl::markdown events [string range $text $s [expr {$e - 1}]]] {
        if {[lindex $ev 0] eq "text"} {
            if {[llength $ev] > 3} { return [lindex $ev 3] }
            set block [string range $text $s [expr {$e - 1}]]
            return [string range $block [lindex $ev 1] [expr {[lindex $ev 2] - 1}]]
        }
    }
    return ""
}

# ---- fence

proc z::fence {page info text} {
    variable pg
    set p [dict get $page page]
    set lang [lindex $info 0]
    set k ""
    foreach w $info { if {[regexp {^fm:(\d+)$} $w -> k]} break }
    # A block of a group of tabs (tools/docs/wit-doc.tcl, ztcl#2541):
    # z::tabRuns joins each run of them.
    foreach w $info {
        if {[regexp {^tab:([a-z0-9-]+):([A-Za-z]+)$} $w -> g label]} {
            return "<div class=\"ztab\" data-group=\"$g\" data-tab=\"$label\"><pre><code class=\"language-[esc $lang]\">[esc $text]</code></pre></div>\n"
        }
    }
    if {$k eq ""} {
        if {$lang eq "console"} { return [console $text] }
        return ""
    }
    set kind [lindex [dict get $pg $p marks] $k]
    set code [esc $text]
    switch -- [lindex $kind 0] {
        syn {
            return "<pre class=\"ref-syn\"><code>[synopsis [string trimright $text \n]]</code></pre>\n"
        }
        file {
            set name [esc [lindex $kind 1]]
            set cls [expr {$lang eq "" ? "" : " class=\"language-[esc $lang]\""}]
            return "<figure class=\"zfile\"><figcaption><code>$name</code></figcaption><pre><code$cls>$code</code></pre>\n</figure>\n"
        }
        define {
            return "<figure class=\"zdefine\"><pre><code class=\"language-tcl\">$code</code></pre><figcaption><button type=\"button\" class=\"zrun-box\" data-cmd=\"[esc [string trimright $text]]\">Run in the shell</button></figcaption></figure>\n"
        }
        shell { return [shell $p $text] }
        helper {
            lassign $kind - title id
            return [helper $title $id $text]
        }
        live {
            lassign $kind - id out stage
            set term [expr {[string first ztcl::vt $text] >= 0 ? { data-term="1"} : ""}]
            set dom ""
            set st ""
            if {$stage ne ""} {
                set st "<div class=\"ld-stage\">$stage</div>"
                set dom { data-dom="1"}
            }
            set kit ""
            if {[regexp {ztcl::(typeset|pdf|probe|disasm)} $text]} {
                set fonts [lsort -unique [regexp -all -inline {book/fonts/[\w.-]+\.ttf} $text]]
                set kit { data-wasm="ztcl-shell.wasm"}
                if {[llength $fonts]} { append kit " data-files=\"[join $fonts " "]\"" }
            }
            dict set pg $p scripts live 1
            return "<figure class=\"live-demo\" id=\"$id\"$term$dom$kit><div class=\"ld-code\"><pre><code class=\"language-tcl\">$code</code></pre></div>$st<pre class=\"ld-out\" aria-live=\"polite\">[esc $out]</pre><figcaption class=\"ld-bar\"><span class=\"ld-tag\">Live</span></figcaption></figure>\n"
        }
    }
    return ""
}

proc z::console {text} {
    set lines {}
    foreach line [split [string trimright $text \n] \n] {
        if {[string match {$ *} $line]} {
            lappend lines "<span class=\"ref-p\">\$ </span>[esc [string range $line 2 end]]"
        } else {
            lappend lines [esc $line]
        }
    }
    return "<pre class=\"ref-ex session\"><code>[join $lines \n]</code></pre>\n"
}

proc z::shell {p setup} {
    variable pg
    dict set pg $p scripts shell 1
    set files [dict get $pg $p files]
    set banner {ztcl in your browser. No network or clock.\nThe state of this page is loaded. Each command can use 10,000,000 compute units.}
    if {[dict size $files]} { append banner "\\nRead-only files:" [join [lmap n [dict keys $files] { string cat " " [esc $n] }] ""] }
    set poster [esc [string map {\\n \n} $banner]]
    set data [string map {</ <\\/} [state $setup $files]]
    return "<div class=\"zshell zpage-shell\" id=\"shell\" style=\"--rows: 12\" data-rows=\"12\" data-label=\"ztcl shell of this page. Type a Tcl command. Tab completes.\" data-banner=\"[esc $banner]\">
  <div class=\"bar\"><i></i><i></i><i></i><span>ztcl shell</span><button type=\"button\" class=\"zshell-dock\" aria-pressed=\"false\" hidden>Keep in view</button><label><input class=\"zshell-vi\" type=\"checkbox\" disabled> vim keys</label></div>
<pre class=\"zshell-poster\" aria-hidden=\"true\">$poster
<span class=\"p\">%</span> </pre>
  <div class=\"zshell-foot\">
    <span class=\"zshell-hint\" id=\"shell-hint\"><kbd>Tab</kbd> completes. <kbd>Up</kbd> is history. <kbd>Ctrl-X</kbd> <kbd>Ctrl-E</kbd> edits. <kbd>Alt-I</kbd> inspects the last result. <kbd>Esc</kbd> <kbd>Tab</kbd> leaves.</span>
    <span class=\"zshell-meter\"><span>Compute limit: 10,000,000 compute units for each command</span><progress value=\"0\" max=\"10000000\" aria-label=\"Compute units of the last command\"></progress></span>
  </div>
  <noscript><p class=\"zshell-foot\">The shell needs JavaScript and WebAssembly.</p></noscript>
  <script type=\"application/json\" class=\"zpage-state\">$data</script>
</div>
<details class=\"zsetup\"><summary>The state of the shell</summary><pre><code class=\"language-tcl\">[esc $setup]</code></pre></details>
"
}

proc z::helper {title id script} {
    set lines [regexp -all \n $script]
    set height 240
    regexp -line {^# height: (\d+)$} $script -> height
    set caption ""
    set i [string first | $title]
    if {$i >= 0} {
        set caption [string trim [string range $title [expr {$i + 1}] end]]
        set title [string range $title 0 [expr {$i - 1}]]
    }
    set t [esc [string trim $title]]
    set c [esc $caption]
    set alone [regexp -line {^# shell: none$} $script]
    set hint [expr {$alone ? "Its commands do not run in this page." : "Put in the shell puts the command on the line of the shell of this page."}]
    set toy [regexp -line {^# toy$} $script]
    if {$toy} { set tag Toy; set what "this window"; set hint "" } else { set tag Tool; set what "this tool" }
    set out "<figure class=\"zhelper\" id=\"$id\" aria-label=\"Helper: $t\"[expr {$alone ? { data-shell="none"} : ""}]>"
    append out "<figcaption class=\"zhelper-bar\"><span class=\"zhelper-tag\">$tag</span><span class=\"zhelper-title\">$t</span>"
    if {$c ne ""} { append out "<span class=\"zhelper-caption\">$c</span>" }
    if {$hint ne ""} { append out "<span class=\"zhelper-hint\">$hint</span>" }
    append out "</figcaption><div class=\"zhelper-app\" style=\"height: ${height}px\"><p class=\"zhelper-poster\">It starts when it comes into view. It needs JavaScript and WebAssembly.</p></div>"
    append out "<details><summary>How $what is made: $lines lines of Tcl with the ztk GUI toolkit</summary><pre><code class=\"language-tcl\">[esc $script]</code></pre></details></figure>\n"
    return $out
}

# The shell of the Learn course and of a page of the reference.
proc z::course {p setup files} {
    set banner {ztcl in your browser. No network or clock.\nThe state of this page is loaded.\nEach command can use 10,000,000 compute units.}
    if {[dict size $files]} { append banner "\\nRead-only files:" [join [lmap n [dict keys $files] { string cat " " $n }] ""] }
    set data [string map {</ <\\/} [state $setup $files]]
    set lesson [string map {/ :} [string trim $p /]]
    return "<aside class=\"zcourse-dock\" aria-label=\"The shell of the course\">
<button type=\"button\" class=\"zcourse-open\" aria-controls=\"shell\" aria-expanded=\"false\" hidden>Try it</button>
<div class=\"zshell zpage-shell zcourse\" id=\"shell\" data-rows=\"12\" data-lesson=\"$lesson\" data-label=\"ztcl shell of this page. Type a Tcl command. Tab completes.\" data-banner=\"[esc $banner]\">
  <span class=\"zcourse-grip\" aria-hidden=\"true\" title=\"Drag to resize\"></span>
  <div class=\"bar\"><i></i><i></i><i></i><span>ztcl shell</span><button type=\"button\" class=\"zcourse-again\">Start again</button><button type=\"button\" class=\"zcourse-close\">Close</button></div>
<pre class=\"zshell-poster\" aria-hidden=\"true\">[esc [string map {\\n \n} $banner]]
<span class=\"p\">%</span> </pre>
  <div class=\"zshell-foot\">
    <span class=\"zshell-hint\" id=\"shell-hint\">A <kbd>Run</kbd> link on this page runs its command here. <kbd>Tab</kbd> completes. <kbd>Up</kbd> is history. <kbd>Esc</kbd> <kbd>Tab</kbd> leaves.</span>
    <span class=\"zshell-meter\"><span>Compute limit: 10,000,000 compute units for each command</span><progress value=\"0\" max=\"10000000\" aria-label=\"Compute units of the last command\"></progress></span>
  </div>
  <noscript><p class=\"zshell-foot\">The shell needs JavaScript and WebAssembly.</p></noscript>
  <script type=\"application/json\" class=\"zpage-state\">$data</script>
</div></aside>
"
}

# ---- html

# A page of the reference can have the same command under several options.
# The second Run link of a command gets "example 2" in its name, and so
# on, so that no two links of a page have one name for a screen reader.
proc z::runNames {body} {
    set out ""
    set at 0
    foreach {m name} [regexp -all -inline -indices {aria-label="Run in the shell: ([^"]*)"} $body] {
        lassign $name s e
        if {[incr seen([string range $body $s $e])] == 1} { continue }
        append out [string range $body $at $e] ", example $seen([string range $body $s $e])"
        set at [expr {$e + 1}]
    }
    return $out[string range $body $at end]
}

proc z::html {page body} {
    variable pg
    variable refNames
    variable refIndex
    set p [dict get $page page]
    # The links to the releases on a page of the changelog.
    variable clnav
    variable clgroups
    set body [string map [list <p>FMZCLGROUPS</p> $clgroups] $body]
    if {[dict exists $clnav $p]} { set body [string map [list <p>FMZCLNAV</p> [dict get $clnav $p]] $body] }
    if {![dict exists $pg $p]} { dict set pg $p [dict create marks {} files {} checkpoint "" scripts {}] }
    # A Run link: [`command`](run: "result").
    set body [regsub -all {<a href="run:"(?: title="([^"]*)")?><code>([^<]*)</code></a>} $body \
        {<span class="zrun" role="button" tabindex="0" data-cmd="\2" data-want="\1" aria-label="Run in the shell: \2"><code>\2</code></span>}]
    set body [string map {{ data-want=""} {}} $body]
    if {[string match learn/* $p]} { set body [reflinks $p $body] }
    # The placeholders of a heading that is one synopsis in code.
    set out ""
    set at 0
    foreach {m a t b} [regexp -all -inline -indices {(<h3[^>]*><code>)([^<]*)(</code></h3>)} $body] {
        append out [string range $body $at [expr {[lindex $t 0] - 1}]] [synopsis [unesc [string range $body {*}$t]]]
        set at [expr {[lindex $t 1] + 1}]
    }
    set body $out[string range $body $at end]
    # A chart of docs/site/bench/ and a picture of ztcl top have a dark form.
    set body [regsub -all {<img src="([^"]*assets/bench/[\w-]+)-light\.svg" alt="([^"]*)"\s*/?>} $body \
        {<picture><source media="(prefers-color-scheme: dark)" srcset="\1-dark.svg"><img class="chart-img" src="\1-light.svg" alt="\2" loading="lazy"></picture>}]
    set body [regsub -all {<img src="((?:\.\./)*images/observe/[\w-]+)-light\.svg" alt="([^"]*)"\s*/?>} $body \
        {<picture><source media="(prefers-color-scheme: dark)" srcset="\1-dark.svg"><img class="term-img" src="\1-light.svg" alt="\2" loading="lazy"></picture>}]
    set body [tabRuns $p $body]
    if {$p eq "reference/"} { append body $refIndex }
    set root [rel $p ""]
    if {$root eq "./"} { set root "" }
    set body [pdfhead $body $root]
    if {[string match learn/* $p]} {
        set setup [dict get $pg $p checkpoint]
        if {$setup ne ""} {
            append body "<details class=\"zsetup\"><summary>The state of the shell at the start of this lesson</summary><pre><code class=\"language-tcl\">[esc $setup]</code></pre></details>\n"
        }
        append body [course $p $setup [dict get $pg $p files]]
        dict set pg $p scripts shell 1
    }
    if {[string first {class="zshell} $body] >= 0} { dict set pg $p scripts shell 1 }
    if {[string first {class="zhelper"} $body] >= 0} { dict set pg $p scripts helper 1 }
    return $body
}

# Each run of blocks of z::fence with the same group becomes a group of
# tabs, with the markup of z::portTabs, so docs/site/tabs.js and the
# language switch of the top bar work on it (ztcl#2541).
proc z::tabRuns {p body} {
    set re {<div class="ztab" data-group="([^"]+)" data-tab="([^"]+)">(<pre><code[^>]*>[^<]*</code></pre>)</div>\s*}
    set out ""
    set at 0
    set run {}
    set group ""
    set end 0
    set flush {
        if {[llength $run]} {
            set id "ex-[regsub -all {[^a-z0-9]+} [string tolower $p$group] -]"
            set box "<div class=\"tabs ref-langs\">"
            set k 0
            foreach {label html} $run {
                append box "<input type=\"radio\" name=\"$id\" id=\"$id$k\" data-tab=\"$label\"[expr {$k == 0 ? " checked" : ""}]><label for=\"$id$k\">$label</label><div class=\"tab\">$html</div>"
                incr k
            }
            append out "$box</div>\n"
            set run {}
        }
    }
    foreach {m gi li hi} [regexp -all -inline -indices $re $body] {
        set g [string range $body {*}$gi]
        if {[llength $run] && ($g ne $group || [lindex $m 0] != $end)} { eval $flush }
        if {![llength $run]} { append out [string range $body $at [expr {[lindex $m 0] - 1}]] }
        set group $g
        lappend run [string range $body {*}$li] [string range $body {*}$hi]
        set end [expr {[lindex $m 1] + 1}]
        set at $end
    }
    eval $flush
    return $out[string range $body $at end]
}

# The first mention of a command of the reference in a lesson links to
# its page. A code span in a link, a Run link, or a code block stays.
proc z::reflinks {p body} {
    variable refNames
    set linked {}
    set out ""
    set at 0
    # The code spans outside each <pre> element. A scan with string first
    # finds the <pre> elements: a regular expression with "|" in Tcl
    # gives the longest match, so it does not stop at the first </pre>.
    set spans {}
    set pos 0
    while 1 {
        set pre [string first <pre $body $pos]
        set stop [expr {$pre < 0 ? [string length $body] : $pre}]
        foreach m [regexp -all -inline -indices -start $pos {<code>[^<]*</code>} [string range $body 0 [expr {$stop - 1}]]] {
            lappend spans $m
        }
        if {$pre < 0} { break }
        set end [string first </pre> $body $pre]
        if {$end < 0} { break }
        set pos [expr {$end + 6}]
    }
    foreach m $spans {
        lassign $m s e
        set piece [string range $body $s $e]
        set name [unesc [string range $piece 6 end-7]]
        if {![dict exists $refNames $name] || $name in $linked} { continue }
        set before [string range $body [expr {max(0, $s - 300)}] [expr {$s - 1}]]
        if {[regexp {<(a|span)\s[^>]*>$} $before]} { continue }
        lappend linked $name
        append out [string range $body $at [expr {$s - 1}]]
        append out "<a class=\"ref-link\" href=\"[rel $p [dict get $refNames $name]]\">$piece</a>"
        set at [expr {$e + 1}]
    }
    return $out[string range $body $at end]
}

# The icon of the PDF of all the docs, on the line of the first heading
# of a page (build-docs.py pdf_head). tools/site.tcl of ztcl writes
# ztcl.pdf after the build.
proc z::pdfhead {body root} {
    set icon "<a class=\"page-pdf\" href=\"${root}ztcl.pdf\" title=\"All the docs as one PDF\" aria-label=\"Download all the docs as one PDF\"><svg width=\"14\" height=\"14\" viewBox=\"0 0 32 32\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2.6\" stroke-linecap=\"square\" stroke-linejoin=\"miter\" aria-hidden=\"true\"><path d=\"M16 4v16M9 13l7 7 7-7\"/><path d=\"M5 22v6h22v-6\"/></svg><span>PDF</span></a>"
    # The h1 of a page of the reference comes after its trail of links.
    if {![regexp -indices {<h1[^>]*>.*?</h1>} $body h1]} { return $icon$body }
    lassign $h1 s e
    return "[string range $body 0 [expr {$s - 1}]]<div class=\"page-head\">[string range $body $s $e]$icon</div>[string range $body [expr {$e + 1}] end]"
}

# ---- nav

# The commands of an area as a tree of their namespaces: a namespace with
# two or more commands below it is a group that shows its name once, and
# each command in it shows only its last name. ztcl::train::bpe and
# ztcl::train::model go in the group ztcl::train as "bpe" and "model";
# web::call goes in the group web, and web::usb::open in the group
# web::usb inside it. The namespace ztcl itself is no group: its commands,
# such as ztcl::json, keep their full names. The full name stays in the
# title of each link, and a group is open when it has the command of the
# page. In a group, its own commands come before its namespaces. AREA is
# the area of the commands. It is in the name of each group for a screen
# reader, as the namespace tcl has a group in several areas.
proc z::nestNs {items area} {
    set rows {}
    foreach line [split [string trimright $items \n] \n] {
        if {![regexp {^<li><a class="cmd" href="([^"]*)"([^>]*)>(.*)</a></li>$} $line -> href mark title]} {
            lappend rows [list "" $line]
            continue
        }
        lappend rows [list [z::unesc $title] $href $mark $line]
    }
    return [z::nestRows $rows "" $area]
}

# The rows below the namespace NS, in their order. A row is {} LINE for a
# line that is no command, else NAME HREF MARK LINE.
proc z::nestRows {rows ns area} {
    set out ""
    # In a group, its own commands come first, then its namespaces.
    set subs ""
    set n [llength $rows]
    set i 0
    while {$i < $n} {
        set row [lindex $rows $i]
        set name [lindex $row 0]
        set child [z::nsBelow $name $ns]
        if {$child ne ""} {
            set j $i
            while {$j < $n && [z::nsBelow [lindex $rows $j 0] $ns] eq $child} { incr j }
        }
        if {$child eq "" || $j - $i < 2} {
            if {$name eq ""} {
                append out [lindex $row 1] \n
            } elseif {$ns eq ""} {
                append out [lindex $row 3] \n
            } else {
                lassign $row name href mark
                append out "<li><a class=\"cmd\" href=\"$href\" title=\"[z::esc $name]\"$mark>[z::esc [z::nsTail $name $ns]]</a></li>\n"
            }
            incr i
            continue
        }
        set group [lrange $rows $i [expr {$j - 1}]]
        set open 0
        foreach r $group { if {[string match *aria-current* [lindex $r 2]]} { set open 1 } }
        set inner [z::nestRows $group $child $area]
        # The namespace ztcl is the top of most commands: no group.
        if {$child eq "ztcl"} {
            append out [z::nestRows $group "ztcl:flat" $area]
        } else {
            append [expr {$ns eq "" ? "out" : "subs"}] "<li><details class=\"cmd-ns\"[expr {$open ? " open" : ""}]><summary[expr {$area eq "" ? "" : " aria-label=\"[z::esc "$child, $area"]\""}]>[z::esc [z::nsTail $child $ns]]</summary><ul>\n$inner</ul></details></li>\n"
        }
        set i $j
    }
    return $out$subs
}

# The namespace one level below NS that has the command NAME, or "" when
# NAME is a command of NS itself. NS "ztcl:flat" is the namespace ztcl,
# whose commands keep their full names.
proc z::nsBelow {name ns} {
    if {$name eq ""} { return "" }
    set q [namespace qualifiers $name]
    if {$ns eq "ztcl:flat"} {
        if {$q eq "ztcl"} { return "" }
        set rest [string range $name 6 end]
        return ztcl::[lindex [split [string map {:: \x01} $rest] \x01] 0]
    }
    if {$q eq $ns} { return "" }
    if {$ns eq ""} { return [lindex [split [string map {:: \x01} $name] \x01] 0] }
    if {![string match ${ns}::* $name]} { return "" }
    set rest [string range $name [string length ${ns}::] end]
    return ${ns}::[lindex [split [string map {:: \x01} $rest] \x01] 0]
}

# The name below NS that the rail shows: the full name in the namespace
# ztcl, else the part after NS.
proc z::nsTail {name ns} {
    if {$ns eq "" || $ns eq "ztcl:flat"} { return $name }
    return [string range $name [string length ${ns}::] end]
}

# The rail of the reference: each command after the entry "Commands" of
# the group Reference. The command of the page is the current entry, and
# the command of a page of a subcommand is marked too (ztcl#1287).
#
# Two buttons show the commands by group or from A to Z (ztcl#1383).
# data-az is the place of a command from A to Z: the script of
# style/page.html makes that list from the links of the groups, so a page
# has each link one time. The buttons are hidden with no script.
proc z::nav {page nav} {
    variable refTops
    set p [dict get $page page]
    # The commands in the groups of their area, in the order of the
    # index of the reference. The group of the command of the page is
    # open; the other groups are closed.
    set groups {}
    foreach {title top area place} $refTops {
        set mark [expr {$top eq $p ? { aria-current="page"} : [string match $top* $p] ? { aria-current="true"} : ""}]
        if {![llength $groups] || [lindex $groups end-2] ne $area} { lappend groups $area 0 "" }
        if {$mark ne ""} { lset groups end-1 1 }
        lset groups end "[lindex $groups end]<li><a class=\"cmd\" href=\"[rel $p $top]\" data-az=\"$place\"$mark>[esc $title]</a></li>\n"
    }
    set rail "<li class=\"cmd-by\" role=\"group\" aria-label=\"Order of the commands\" hidden><button type=\"button\" data-by=\"group\" aria-pressed=\"true\">By group</button><button type=\"button\" data-by=\"az\" aria-pressed=\"false\">A to Z</button></li>\n"
    foreach {area open items} $groups {
        set items [z::nestNs $items $area]
        if {$area eq ""} { append rail $items; continue }
        append rail "<li><details class=\"cmd-area\"[expr {$open ? " open" : ""}]><summary>[esc $area]</summary><ul>\n$items</ul></details></li>\n"
    }
    set at [string first ">Commands</a></li>\n" $nav]
    if {$at < 0} { return $nav }
    set at [expr {$at + [string length ">Commands</a></li>\n"]}]
    return [string range $nav 0 [expr {$at - 1}]]$rail[string range $nav $at end]
}

# ---- programming languages

# The examples of the page AT of the reference entry NAME in each
# programming language (ztcl#2045). tools/docs/ports.tcl writes, for each
# entry, one program in C, Zig, Go, and Rust that runs the examples of the
# entry through the API of its language (zig-out/fm/ports/ports.json,
# which tools/docs/site.tcl and the deploy make). The section Examples of
# the page becomes a tab group: the tab Tcl has the examples, and each
# other tab the program of its language. docs/site/tabs.js opens the tab
# of the language menu of the page, and says so when an entry has no port.
proc z::portTabs {at name body} {
    variable ports
    if {![info exists ports]} {
        set ports {}
        if {[fm::kind zig-out/fm/ports/ports.json] eq "file"} {
            set ports [ztcl::json parse [fm::read zig-out/fm/ports/ports.json]]
        }
    }
    if {![regexp -indices {<h2 id="examples">.*?</h2>} $body h]} { return $body }
    set from [expr {[lindex $h 1] + 1}]
    set to [string first "<h2 " $body $from]
    if {$to < 0} { set to [string first "</article>" $body $from] }
    if {$to < 0} { return $body }
    set tcl [string range $body $from [expr {$to - 1}]]
    set tabs [list Tcl $tcl]
    if {[dict exists $ports $name] && ![dict exists $ports $name skip]} {
        foreach {label lang api} {C c {the C API (<code>ztcl.h</code>)} Zig zig {the module <code>ztcl</code>} \
                Go go {the Go binding} Rust rust {the Rust binding} \
                JavaScript js {the npm package <code>@beetlebug/ztcl</code>}} {
            if {![dict exists $ports $name $lang]} { continue }
            # A page of a subcommand links to the program on the page of
            # its command, which runs these examples too.
            if {[regexp {^reference/([^/]+)/[^/]+/$} $at -> top]} {
                lappend tabs $label "<p class=\"ref-p\">The $label program on the page of <a href=\"../\"><code>[esc $name]</code></a> runs these examples with $api.</p>"
                continue
            }
            lappend tabs $label "<p class=\"ref-p\">One program runs each example of <code>[esc $name]</code> with $api, and prints the same output. <a href=\"[rel $at embedding/]\">Embedding</a> has the setup.</p><pre><code class=\"language-$lang\">[esc [string trimright [dict get $ports $name $lang] \n]]</code></pre>"
        }
    }
    # An entry with no port still gets a group with its one tab, so the
    # menu of the page says that its examples are in Tcl only.
    set id "ex-[regsub -all {[^a-z0-9]+} [string tolower $at] -]"
    set g "<div class=\"tabs ref-langs\">"
    set k 0
    foreach {label html} $tabs {
        append g "<input type=\"radio\" name=\"$id\" id=\"$id$k\" data-tab=\"$label\"[expr {$k == 0 ? " checked" : ""}]><label for=\"$id$k\">$label</label><div class=\"tab\">$html</div>"
        incr k
    }
    return "[string range $body 0 [expr {$from - 1}]]$g</div>\n[string range $body $to end]"
}

# ---- changelog

# The areas of the classifier of an entry (z::area): the one table of
# AREA and a regular expression. The first area whose expression matches
# the text wins. A line `<!-- area: NAME -->` in the file wins over it.
# The first `ztcl::NAME` of an entry gives its area through z::moduleArea.
# An entry that matches nothing is in Core.
proc z::areaWords {} { return {
    Bindings          {\m(bindgen|bindings?|C ABI|C API|libztcl|cext)\M}
    {Text Processing} {\m(pdf|typeset|markdown|html|svg|font|fonts|unicode|regexp?)\M}
    JIT               {\m(jit|aot)\M}
    Performance       {\m(faster|speed|bench\w*|tclbench)\M}
    Web               {\m(wasm|web|browser|playground)\M}
    Platforms         {\m(windows|macos|ios|android|arm64|linux|wayland|pi)\M}
    Compatibility     {\m(suite|tclsh|compatibility)\M}
    Tools             {\m(tools?|dev|debugger|lsp)\M}
    Docs              {\m(docs|site|reference|page of|search field)\M}
} }

# The area of a module NAME of ztcl::NAME.
proc z::moduleArea {name} {
    switch -- $name {
        pdf - typeset - markdown - html - text - font - svg - regex { return {Text Processing} }
        tensor - llm { return {Machine Learning} }
        audio - speech { return {Audio and Speech} }
        jit - aot { return JIT }
        web - wasm { return Web }
        default { return Modules }
    }
}

# The area of an entry TEXT.
proc z::area {text} {
    if {[regexp -line {^<!--\s*area:\s*(.*?)\s*-->\s*$} $text -> a] && $a ne ""} { return $a }
    if {[regexp {ztcl::(\w+)} $text -> mod]} { return [z::moduleArea $mod] }
    foreach {area re} [z::areaWords] {
        if {[regexp -nocase $re $text]} { return $area }
    }
    return Core
}

# "Dec 10, 14:05 UTC" from the time ISO, such as 2026-12-10T14:05:00Z.
proc z::clTime {iso} {
    set m {Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec}
    if {![regexp {^(\d+)-(\d+)-(\d+)T(\d+:\d+)} $iso -> y mo d hm]} { return $iso }
    return "[lindex $m [expr {[scan $mo %d] - 1}]] [scan $d %d], $hm UTC"
}

# The bold title of an entry: the text of its first **...**, with no
# trailing colon or full stop.
proc z::clTitle {text} {
    if {![regexp -indices {\*\*(.+?)\*\*} $text all in]} { return "" }
    set t [string range $text {*}$in]
    set rest [string range $text [expr {[lindex $all 1] + 1}] end]
    set t [string trimright $t ":."]
    # A word such as Added says little: use the start of the text after it.
    if {$t in {Added Changed Fixed Removed Improved Faster Docs}} {
        set rest [string trim [regsub -all {\(#?\w+/?\w*\)|^:} $rest ""]]
        if {$rest ne ""} {
            if {[string length $rest] > 60} { set rest "[string trimright [string range $rest 0 58]]…" }
            set t "$t: $rest"
        }
    }
    return [string map {` {}} $t]
}

# The entries of changes/ that no release has moved yet, at the end of
# the section "## Unreleased" of CHANGELOG.md. The entries are in one
# <details> for each area, with the areas by name and the entries of an
# area newest first. The time of each entry is in zig-out/fm/changes.tsv
# (tools/docs/site.tcl). The files of a release folder, such as
# changes/1.0.0-beta.16/, are in CHANGELOG.md.
proc z::changelog {text} {
    set times {}
    if {[fm::kind zig-out/fm/changes.tsv] eq "file"} {
        foreach line [split [fm::read zig-out/fm/changes.tsv] \n] {
            lassign [split $line \t] n t
            if {$n ne ""} { dict set times $n $t }
        }
    }
    set entries {}
    foreach f [fm::files changes] {
        # A file of a release folder is in CHANGELOG.md already.
        set parts [split $f /]
        if {[llength $parts] != 2} { continue }
        set name [lindex $parts end]
        if {$name eq "README.md" || ![string match *.md $name]} { continue }
        set t [string trim [fm::read $f]]
        if {$t eq ""} { continue }
        # An entry about the work of the project stays out (changes/README.md).
        if {[regexp -line {^<!--\s*notes:\s*no\s*-->\s*$} $t]} { continue }
        set iso [expr {[dict exists $times $name] ? [dict get $times $name] : "1970-01-01T00:00:00Z"}]
        set body [string trim [regsub -all -line {^<!--\s*area:.*?-->\s*$} $t ""]]
        lappend entries [list $iso $name [z::area $t] $body]
    }
    if {![llength $entries]} { return $text }
    # Newest first, then by name.
    set entries [lsort -decreasing -index 0 [lsort -index 1 $entries]]
    set groups {}
    foreach e $entries { dict lappend groups [lindex $e 2] $e }
    set add ""
    # The group of the newest entry opens.
    set open [lindex $entries 0 2]
    foreach area [lsort -dictionary [dict keys $groups]] {
        set list [dict get $groups $area]
        set titles {}
        foreach e [lrange $list 0 2] {
            set t [z::clTitle [lindex $e 3]]
            if {$t ne ""} { lappend titles $t }
        }
        set sum [join $titles "; "]
        if {[string length $sum] > 140} { set sum "[string trimright [string range $sum 0 138]]…" }
        set n [llength $list]
        append add "<details class=\"cl-group\"[expr {$area eq $open ? " open" : ""}]>\n<summary><span class=\"cl-area\">[z::esc $area]</span> "
        append add "<span class=\"cl-count\">$n [expr {$n == 1 ? "entry" : "entries"}]</span> "
        append add "<time class=\"cl-time\" datetime=\"[lindex $list 0 0]\">[z::clTime [lindex $list 0 0]]</time> "
        append add "<span class=\"cl-sum\">[z::esc $sum]</span></summary>\n"
        set items ""
        foreach e $list {
            lassign $e iso name - body
            # The Markdown of the entry is a list item: the time goes at
            # the end of the item.
            set h [string trim [ztcl::markdown html $body]]
            regsub {^<ul>\s*} $h {} h
            regsub {\s*</ul>$} $h {} h
            regsub {\s*</li>$} $h " <time class=\"cl-time\" datetime=\"$iso\">[z::clTime $iso]</time></li>" h
            append items $h \n
        }
        append add "<ul>\n$items</ul>\n</details>\n"
    }
    set head "## Unreleased\n"
    set i [string first $head $text]
    if {$i < 0} { error "CHANGELOG.md has no section \"## Unreleased\"" }
    set j [string first "\n## " $text [expr {$i + [string length $head]}]]
    set end [expr {$j < 0 ? [string length $text] : $j + 1}]
    set body [string trimright [string range $text [expr {$i + [string length $head]}] [expr {$end - 1}]] \n]
    variable clgroups
    set clgroups $add
    set body [expr {[string trim $body] ne "" ? "$body\n\nFMZCLGROUPS\n" : "\nFMZCLGROUPS\n"}]
    return [string range $text 0 [expr {$i - 1}]]$head$body[string range $text $end end]
}

# The releases of the changelog TEXT, newest first: a list of {VERSION
# DATE START END}, START and END the range of the section in TEXT.
proc z::releases {text} {
    set out {}
    set heads [regexp -all -indices -inline -line {^## (v[^ ]+)(?: \(([0-9-]+)\))?$} $text]
    set n [llength $heads]
    for {set i 0} {$i < $n} {incr i 3} {
        lassign [lindex $heads $i] s -
        set v [string range $text {*}[lindex $heads [expr {$i + 1}]]]
        set d [string range $text {*}[lindex $heads [expr {$i + 2}]]]
        set e [expr {$i + 3 < $n ? [lindex $heads [expr {$i + 3}] 0] - 1 : [string length $text] - 1}]
        lappend out [list $v $d $s $e]
    }
    return $out
}

# The page P of the changelog TEXT: the page changelog/ has the changes
# since the last release and the newest release; the page
# changelog/VERSION/ has the one release; changelog/all/ lists the
# releases. Each page starts with the links to the other releases. Gives
# the Markdown, with the paragraph FMZCLNAV where the links go, and the
# HTML of the links. As in ztk (docs/site/fm/ztk.tcl of ztk).
proc z::changelogPage {p text} {
    set rels [releases $text]
    set root [string repeat ../ [regexp -all / $p]]
    set here [expr {$p eq "changelog/" ? "" : [string trimright [string range $p 10 end] /]}]
    # The tabs: Latest, the 5 newest releases, the release of the page
    # when it is older, and All releases.
    set shown [lrange [lmap r $rels { lindex $r 0 }] 0 4]
    if {$here ni [list "" all] && $here ni $shown} { lappend shown $here }
    set tab {{root href label on} {
        return "<a href=\"$root$href\"[expr {$on ? " aria-current=\"page\"" : ""}]>[z::esc $label]</a>"
    }}
    set links [list [apply $tab $root changelog/ Latest [expr {$here eq ""}]]]
    foreach v $shown { lappend links [apply $tab $root changelog/$v/ [regsub {^v1\.0\.0-} $v {}] [expr {$v eq $here}]] }
    lappend links [apply $tab $root changelog/all/ "All releases" [expr {$here eq "all"}]]
    set nav "<nav class=\"cl-releases\" aria-label=\"Releases\">[join $links {}]</nav>"
    if {$here eq ""} {
        set end [expr {[llength $rels] > 1 ? [lindex $rels 1 2] - 1 : [string length $text] - 1}]
        # The Latest page starts at "## Unreleased", or at the first
        # release when the file has no Unreleased section, so the title
        # of the file never shows on the page.
        set from [string first "## Unreleased" $text]
        if {$from < 0} { set from [lindex $rels 0 2] }
        return [list "# Changelog\n\nFMZCLNAV\n\n[string trim [string range $text $from $end]]\n" $nav]
    }
    if {$here eq "all"} {
        # Each release with its date and the first line of its summary.
        set rows ""
        foreach r $rels {
            lassign $r v d s e
            set body [string trim [string range $text [string first \n $text $s] $e]]
            set first [lindex [split $body \n] 0]
            set sum [expr {[string match {-*} $first] || [string match {#*} $first] || $first eq "" ? "" : $first}]
            if {[string length $sum] > 160} { set sum "[string range $sum 0 [string wordstart $sum 156]-1]…" }
            append rows "<li><a href=\"${root}changelog/$v/\">[esc $v]</a>[expr {$d ne "" ? " <span class=\"cl-date\">[esc $d]</span>" : ""}][expr {$sum ne "" ? "<p>[esc $sum]</p>" : ""}]</li>"
        }
        return [list "# All releases\n\nFMZCLNAV\n" "$nav<ul class=\"cl-all\">$rows</ul>"]
    }
    foreach r $rels {
        lassign $r v d s e
        if {$v ne $here} { continue }
        set body [string range $text [string first \n $text $s] $e]
        set date [expr {$d ne "" ? "Released $d.\n\n" : ""}]
        # The page has the release as its h1, so its parts are h2.
        set body [regsub -all -line {^### } [string trim $body] {## }]
        return [list "# $v\n\nFMZCLNAV\n\n$date$body\n" $nav]
    }
    error "CHANGELOG.md has no release $here"
}

# ---- head

proc z::head {page} {
    variable pg
    set p [dict get $page page]
    if {![dict exists $pg $p]} { return "" }
    set root [rel $p ""]
    if {$root eq "./"} { set root "" }
    set out ""
    set s [dict get $pg $p scripts]
    if {[dict exists $s live]} { append out "<script type=\"module\" src=\"${root}assets/live.js\"></script>\n" }
    if {[dict exists $s shell]} { append out "<script type=\"module\" src=\"${root}assets/shell.js\"></script>\n" }
    if {[dict exists $s helper]} { append out "<script type=\"module\" src=\"${root}assets/helper.js\"></script>\n" }
    return $out
}

# ---- files

# The part before " | " of a line of a subcommand or an option, and the
# part after it.
proc z::splitsub {text} {
    set parts [lmap x [split [string map {" | " \x01} $text] \x01] { string trim $x }]
    list [lindex $parts 0] [join [lrange $parts 1 end] " | "]
}

proc z::jlist {items} { ztcl::json array {*}[lmap i $items { ztcl::json string $i }] }
proc z::jopt {e key} {
    expr {[dict exists $e $key] ? [ztcl::json string [dict get $e $key]] : [ztcl::json null]}
}

# reference/api.json: one object for each entry of the reference, for
# agents and tools (tools/reference.py api).
proc z::api {} {
    variable entries
    variable site
    set rows {}
    foreach e $entries {
        set get [lambda {e k} { expr {[dict exists $e $k] ? [dict get $e $k] : {}} }]
        set subs [lmap x [{*}$get $e sub] { lassign [splitsub $x] a b; ztcl::json object synopsis [ztcl::json string $a] summary [ztcl::json string $b] }]
        set opts [lmap x [{*}$get $e opt] { lassign [splitsub $x] a b; ztcl::json object option [ztcl::json string $a] summary [ztcl::json string $b] }]
        set ex {}
        foreach x [{*}$get $e ex] {
            if {[regexp {^(.*?) =>(?: (.*))?$} $x -> c w]} {
                lappend ex [ztcl::json object command [ztcl::json string [string trim $c]] result [ztcl::json string $w]]
            } else {
                lappend ex [ztcl::json object command [ztcl::json string [string trim $x]] result [ztcl::json null]]
            }
        }
        set errs [lmap x [{*}$get $e err] { lassign [splitsub $x] c m; ztcl::json object command [ztcl::json string $c] message [ztcl::json string $m] }]
        lappend rows [ztcl::json object \
            name [ztcl::json string [dict get $e name]] area [ztcl::json string [dict get $e area]] \
            synopsis [jlist [{*}$get $e syn]] summary [ztcl::json string [dict get $e does]] \
            names [jlist [names $e]] subcommands [ztcl::json array {*}$subs] options [ztcl::json array {*}$opts] \
            capability [jopt $e cap] tcl [jopt $e tcl] \
            compute [ztcl::json string [expr {[dict exists $e cost] ? [dict get $e cost] : "1 for the call"}]] \
            examples [ztcl::json array {*}$ex] errors [ztcl::json array {*}$errs] \
            differences [jlist [{*}$get $e diff]] page [ztcl::json string ${site}reference/[slug [dict get $e name]]/]]
    }
    ztcl::json pretty [ztcl::json object version [ztcl::json number 1] commands [ztcl::json array {*}$rows]]
}
proc z::lambda {args body} { list apply [list $args $body] }

proc z::files {} {
    variable redirects
    variable lessons
    variable first
    variable learnAnchors
    variable site
    set out {}
    dict for {old new} $redirects {
        if {![string match https:* $new]} {
            set frag ""
            regexp {^([^#]*)#(.*)$} $new -> new frag
            set new "[rel $old $new][expr {$frag eq "" ? "" : "#$frag"}]"
        }
        set t [esc $new]
        lappend out ${old}index.html "<!doctype html><meta charset=\"utf-8\"><title>Moved</title><meta http-equiv=\"refresh\" content=\"0; url=$t\"><link rel=\"canonical\" href=\"$t\"><a href=\"$t\">This page moved.</a>\n"
    }
    set table {}
    dict for {a n} $learnAnchors {
        foreach l $lessons {
            if {[string match learn/$n-* [dict get $l page]]} { dict set table $a [rel learn/ [dict get $l page]] }
        }
    }
    set f [rel learn/ $first]
    set json [strings $table]
    lappend out learn/index.html "<!doctype html><meta charset=\"utf-8\"><meta name=\"color-scheme\" content=\"light dark\"><style>html{background:#131416}@media (prefers-color-scheme: light){html{background:#ecebe6}}html\[data-theme=light\]{background:#ecebe6}html\[data-theme=dark\]{background:#131416}</style><script>try{var m=localStorage.getItem(\"beetlebug-theme\");if(m==\"light\"||m==\"dark\")document.documentElement.dataset.theme=m}catch(e){}</script><title>Learn Tcl</title><link rel=\"canonical\" href=\"$site$first\"><script>const t = $json; location.replace(t\[location.hash.slice(1)\] || \"$f\");</script><meta http-equiv=\"refresh\" content=\"0; url=$f\"><a href=\"$f\">The course starts here.</a>\n"
    lappend out .nojekyll "" reference/api.json [api]
    # The Markdown files of the book ztcl.pdf, in the order of the menu.
    # tools/site.tcl of ztcl sets the book with tools/site-pdf.tcl and
    # removes this list.
    variable book
    lappend out pdf-pages.txt [join $book \n]\n
    foreach {src path} [kitpages] { lappend out $path [kitpage $src $path] }
    if {[set ports [portsFile]] ne ""} { lappend out assets/ports.json $ports }
    return $out
}

# ---- the site kit

# The static pages of docs/site of ztcl and the path of each in the site.
# The plugin writes them with the head and the header of the beetlebug
# site kit (docs/site/kit/ of ztcl), as tools/build-docs.py of ztcl did:
# the script of the saved theme, assets/kit/bb.css, and assets/kit/bb.js
# go before the first style of the page, and the header of the kit
# replaces <header class="bb-top" data-current="NAME"></header>, with the
# link NAME of the site marked.
proc z::kitpages {} {
    set out [list docs/site/index.html index.html]
    # try/ is the old shell page. In a newer ztcl it sends the reader to
    # playground/.
    if {[fm::kind docs/site/try/index.html] eq "file"} { lappend out docs/site/try/index.html try/index.html }
    foreach f [fm::files docs/site/playground] {
        if {[string match *.html $f]} { lappend out $f playground/[lindex [split $f /] end] }
    }
    return $out
}

# The links of the sub-bar, with the link CURRENT marked. The order is
# in docs/site/kit/links.tsv of ztcl, and ztk has the same file: each
# line has a name, the path in the ztcl site, the path in the ztk site,
# and the attributes of the link. A path "-" is a link of the other site
# only. A ztcl checkout with no such file has the old links.
# The link of the sub-bar to mark on the page P: the link whose path is
# the longest start of P, as Learn on a lesson of learn/, or Docs.
proc z::section {p} {
    set best Docs
    set len 0
    if {[fm::kind docs/site/kit/links.tsv] ne "file"} { return [expr {[string match reference/* $p] ? "Reference" : "Docs"}] }
    foreach line [split [fm::read docs/site/kit/links.tsv] \n] {
        if {$line eq "" || [string match #* $line]} continue
        lassign [split $line \t] name href
        if {$href eq "-" || [string match https:* $href]} continue
        if {[string match $href* $p] && [string length $href] > $len} {
            set best $name
            set len [string length $href]
        }
    }
    return $best
}

proc z::links {root current} {
    set rows {}
    if {[fm::kind docs/site/kit/links.tsv] eq "file"} {
        foreach line [split [fm::read docs/site/kit/links.tsv] \n] {
            if {$line eq "" || [string match #* $line]} continue
            lassign [split $line \t] name href - attr
            if {$href ne "-"} { lappend rows $href $name $attr }
        }
    } else {
        set rows {try/ Shell {} playground/ Playground {} reference/ Reference {title="Command reference"} overview/ Docs {class="bb-keep"}}
    }
    set links {}
    foreach {href name attr} $rows {
        if {![string match https:* $href]} { set href $root$href }
        if {$attr ne ""} { set attr " $attr" }
        set mark [expr {$name eq $current ? { aria-current="page"} : ""}]
        append links "<a href=\"$href\"$attr$mark>$name</a>"
    }
    return $links
}

# The header of the kit, with the search field of the docs pages in the
# center of the top bar.
proc z::kitheader {root current} {
    set links [links $root $current]
    set here {href="https://beetlebug.org/ztcl/"}
    set t [string trim [fm::read docs/site/kit/bb-header.html]]
    # The kit has a short menu with {{SELF}}, the link of the site, and
    # menu.js puts the whole menu in it. An older kit has the whole menu.
    set self {<a href="https://beetlebug.org/ztcl/" aria-current="page"><span class="bb-glyph" aria-hidden="true">tcl</span><span class="bb-name">ztcl</span><small>Tcl in Zig</small></a>}
    if {[string first "{{SELF}}" $t] < 0} {
        set i [string first $here $t]
        set t [string replace $t $i [expr {$i + [string length $here] - 1}] "$here aria-current=\"page\""]
    }
    set t [string map [list "{{SELF}}" $self "{{HERE_URL}}" [expr {$root eq "" ? "./" : $root}] "{{GLYPH}}" tcl "{{HERE_NAME}}" ztcl "{{LINKS}}" $links "{{REPO}}" [fm::repolink] \
        "{{SIBS}}" {<a class="bb-sib" href="https://beetlebug.org/ztk/">ztk</a>}] $t]
    set form [dict get [fm::searchparts $root] form]
    # A kit with the sub-bar has the place of the field, {{SEARCH}}. An
    # older kit gets the field after the name of the site.
    if {[string first "{{SEARCH}}" $t] >= 0} { return [string map [list "{{SEARCH}}" $form] $t] }
    set i [string first {<a class="bb-logo"} $t]
    if {$i >= 0} {
        set e [expr {[string first </a> $t $i] + 3}]
        set t "[string range $t 0 $e]\n  $form[string range $t $e+1 end]"
    }
    return $t
}

proc z::kitpage {src path} {
    set root [string repeat ../ [regexp -all / $path]]
    set text [fm::read $src]
    set head "[dict get [fm::searchparts $root] head]<script>try{var t=localStorage.getItem(\"beetlebug-theme\");if(t==\"light\"||t==\"dark\")document.documentElement.dataset.theme=t}catch(e){}</script><script src=\"https://beetlebug.org/kit/menu.js\" defer></script><link rel=\"stylesheet\" href=\"${root}assets/kit/bb.css\"><script src=\"${root}assets/kit/bb.js\" defer></script>\n"
    if {[regexp -indices {<link rel="stylesheet"|<style|</head>} $text at]} {
        set text [string replace $text [lindex $at 0] [lindex $at 0] "$head[string index $text [lindex $at 0]]"]
    }
    if {[regexp -indices {<header class="bb-top" data-current="([^"]*)"></header>} $text all name]} {
        set cur [string range $text {*}$name]
        set text [string replace $text {*}$all [kitheader $root $cur]]
    }
    return [sizes $text]
}

# Puts the size of a WebAssembly file, or of the program `ztcl`, in each
# <span data-size="FILE raw">...</span> or <span data-size="FILE gzip">...</span>
# of a static page. tools/docs/sizes.tcl writes zig-out/fm/sizes.json. A
# build with no such file, or with no FILE in it, keeps the text of the page.
proc z::sizes {text} {
    if {[fm::kind zig-out/fm/sizes.json] ne "file"} { return $text }
    set sizes [json zig-out/fm/sizes.json]
    set out ""
    set at 0
    foreach {- f k v} [regexp -all -inline -indices {<span data-size="([^" ]+) (raw|gzip)">([^<]*)</span>} $text] {
        set file [string range $text {*}$f]
        set kind [string range $text {*}$k]
        if {![dict exists $sizes $file $kind]} { continue }
        append out [string range $text $at [lindex $v 0]-1] [sizeText [dict get $sizes $file $kind]]
        set at [expr {[lindex $v 1] + 1}]
    }
    return $out[string range $text $at end]
}

# A count of bytes as a size: "508 KB" or "1.49 MB".
proc z::sizeText {bytes} {
    if {$bytes < 1000000} { return "[expr {round($bytes / 1000.0)}] KB" }
    return "[format %.2f [expr {$bytes / 1000000.0}]] MB"
}

# The sub-bar of page.html gets the links of z::links. A page of the
# page marks the link of its section (z::section).
proc z::page {page html} {
    set html [z::runNames $html]
    set root [string repeat ../ [regexp -all / [dict get $page page]]]
    # Each page gets assets/tabs.js: the menu of the programming language,
    # and the language that the search panel reads from <body data-lang>.
    if {[string first assets/tabs.js $html] < 0 && [set i [string last </body> $html]] >= 0} {
        set html "[string range $html 0 [expr {$i - 1}]]<script src=\"${root}assets/tabs.js\" defer></script>\n[string range $html $i end]"
    }
    set cur [section [dict get $page page]]
    if {[regexp -indices {<nav class="bb-links" aria-label="Site">(.*?)</nav>} $html - in]} {
        set html [string replace $html {*}$in [links $root $cur]]
    }
    return $html
}

# The hooks of Flight Manual.
proc pages {list} { z::pages $list }
proc source {page text} {
    if {[dict get $page src] eq "CHANGELOG.md"} {
        lassign [z::changelogPage [dict get $page page] [z::changelog $text]] text nav
        dict set z::clnav [dict get $page page] $nav
    }
    z::source $page $text
}
proc fence {page info text} { z::fence $page $info $text }
proc html {page body} { z::html $page $body }
proc nav {page nav} { z::nav $page $nav }
proc head {page} { z::head $page }
proc files {} { z::files }
proc page {page html} { z::page $page $html }
proc search {index} { z::search $index }
proc searchext {} { z::searchext }

# The hook search: the data of the entry of each command and subcommand
# is up to 3 examples of the section Examples of its reference page, each
# as "CODE => RESULT", with a line "---" between them, for the pane of
# the panel. The examples are the ones that tools/doc-examples.py of ztcl
# runs, so each result is checked. The shortest ones come first.
proc z::examples {body} {
    set at [string first {<h2 id="examples">} $body]
    if {$at < 0} { return "" }
    if {![regexp {<pre class="ref-ex"><code>(.*?)</code></pre>} [string range $body $at end] -> code]} { return "" }
    set out {}
    foreach {- cmd rest} [regexp -all -inline {data-cmd="([^"]*)"[^>]*>(?:<span class="ref-p">[^<]*</span>[^<]*)+</span>([^<]*)} $code] {
        set cmd [unesc $cmd]
        set res [string trim [unesc $rest]]
        if {[string length $cmd] > 120 || [llength [split $cmd \n]] > 4} { continue }
        if {[string length $res] > 80 || [string first \n $res] >= 0} { set res "" }
        lappend out [list [string length $cmd] [expr {$res eq "" ? $cmd : "$cmd => $res"}]]
    }
    join [lmap x [lrange [lsort -integer -index 0 $out] 0 2] { lindex $x 1 }] "\n---\n"
}

# The hook search, after z::examples: the data is in Tcl, the key lang
# of the index. The panel makes the same examples in C, Zig, Go, Rust,
# and JavaScript from assets/ports.json (z::portsFile), so the pane
# shows the code of the language of the menu (ztcl#2050).
proc z::search {index} {
    set examples [dict create]
    foreach p [json zig-out/fm/pages.json] {
        set x [examples [dict get $p body]]
        if {$x ne ""} { dict set examples [dict get $p page] $x }
    }
    set out {}
    foreach en [dict get $index entries] {
        if {[dict get $en kind] in {command subcommand} && [dict get $en anchor] eq "" && [dict exists $examples [dict get $en page]]} {
            dict set en data [dict get $examples [dict get $en page]]
        }
        lappend out $en
    }
    dict set index entries $out
    dict set index lang Tcl
    return $index
}

# The text of assets/ports.json, for the panel: the code of each
# language that runs one example of a command or a subcommand (the key
# one of ports.json of tools/docs/ports.tcl), with "@CODE@" in the place
# of the example. "t" is the list of the codes, each one time, and "w"
# gives for the name of each command and subcommand the number of its
# code in C, Zig, Go, Rust, and JavaScript, or -1 with no port.
proc z::portsFile {} {
    if {[fm::kind zig-out/fm/ports/ports.json] ne "file"} { return "" }
    set codes {}
    set w {}
    dict for {name e} [ztcl::json parse [fm::read zig-out/fm/ports/ports.json]] {
        if {![dict exists $e one]} continue
        dict for {where c} [dict get $e one] {
            set ns {}
            foreach key {c zig go rust js} {
                if {![dict exists $c $key]} { lappend ns -1; continue }
                set x [dict get $c $key]
                if {![dict exists $codes $x]} { dict set codes $x [dict size $codes] }
                lappend ns [dict get $codes $x]
            }
            lappend w $where [ztcl::json array {*}$ns]
        }
    }
    ztcl::json object t [ztcl::json array {*}[lmap x [dict keys $codes] { ztcl::json string $x }]] w [ztcl::json object {*}$w]
}

# The hook searchext: a query hook sends phrases of the clock to the
# command clock. The default preview of the panel shows the example of a
# command and its result, in the language of the menu (the data file
# assets/ports.json).
proc z::searchext {} {
    return [dict create script {
namespace eval ztcl::search {}
proc ztcl::search::query {q} {
    regsub -nocase {^(current|the) (time|date)$|^(now|today|date)$} [string trim $q] clock
}
fm::find::hook query ztcl::search::query
# The examples of the ztcl site are Tcl: the pane of a command on the
# search page runs them ("Run it here").
set fm::panel::runHere 1

# The examples of a command in the language of the menu (ztcl#2050):
# the code of its port in that language from assets/ports.json
# (z::portsFile), with each example of the data in the place of @CODE@,
# as a string literal.
namespace eval ztcl::ports {
    variable text ""
    variable d ""
}
proc ztcl::ports::load {t} { variable text $t }
proc ztcl::ports::data {r lang} {
    variable text
    variable d
    set i [lsearch -exact {C Zig Go Rust JavaScript} $lang]
    if {$i < 0 || $text eq ""} { return "" }
    if {$d eq ""} { set d [ztcl::json parse $text] }
    set where [dict get $r title]
    if {![dict exists $d w $where]} { return "" }
    set n [lindex [dict get $d w $where] $i]
    if {$n < 0} { return "" }
    set code [lindex [dict get $d t] $n]
    set out {}
    foreach x [split [string map [list "\n---\n" \x1f] [dict get $r data]] \x1f] {
        regexp {^(.*?)(?: => (.*))?$} $x -> tcl res
        set c [string map [list {"@CODE@"} [lit $tcl]] $code]
        lappend out [expr {$res eq "" ? $c : "$c => $res"}]
    }
    join $out "\n---\n"
}
# TEXT as a string literal of C, Zig, Go, Rust, and JavaScript, as
# tools/docs/ports.tcl writes it.
proc ztcl::ports::lit {text} {
    set out "\""
    foreach ch [split $text ""] {
        switch -- $ch {
            "\\" { append out "\\\\" }
            "\"" { append out "\\\"" }
            "\n" { append out "\\n" }
            "\t" { append out "\\t" }
            "\r" { append out "\\r" }
            default {
                scan $ch %c c
                append out [expr {$c < 32 || $c == 127 ? [format "\\x%02x" $c] : $ch}]
            }
        }
    }
    return "$out\""
}
set fm::panel::langData ztcl::ports::data

} data {{assets/ports.json ztcl::ports::load}}]
}
