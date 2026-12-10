# Markdown to HTML: headings, paragraphs, lists, code blocks, block
# quotes, emphasis, code spans, and links, with HTML escapes. The input
# is 400 generated documents from a fixed generator. Prints the size and
# a checksum of the HTML and the first document.
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

set seed 42
proc rnd {n} {
    global seed
    set seed [expr {($seed * 1103515245 + 12345) % 2147483648}]
    return [expr {($seed >> 16) % $n}]
}
set vocab {the a of interpreter list value string script command proc
    namespace event channel byte buffer queue stack parse token number
    test result error loop index range map filter <tag> & "quoted"}
proc words {n} {
    global vocab
    set out {}
    for {set i 0} {$i < $n} {incr i} {
        set w [lindex $vocab [rnd [llength $vocab]]]
        switch [rnd 12] {
            0 { set w "*$w*" }
            1 { set w "**$w**" }
            2 { set w "`$w`" }
            3 { set w "\[$w\](https://example.org/[rnd 1000])" }
        }
        lappend out $w
    }
    return [join $out " "]
}
proc document {k} {
    set d "# Document $k\n\n"
    for {set s 0} {$s < 6} {incr s} {
        append d "## Section $s: [words 3]\n\n"
        switch [rnd 4] {
            0 {
                for {set i 0} {$i < 1 + [rnd 5]} {incr i} { append d "- [words [expr {3 + [rnd 8]}]]\n" }
                append d "\n"
            }
            1 { append d "```\nset x \[list [words 3]\]\nputs \"<\$x>\"\n```\n\n" }
            2 { append d "> [words [expr {8 + [rnd 10]}]]\n> [words 5]\n\n" }
        }
        append d "[words [expr {20 + [rnd 40]}]]\n[words [expr {10 + [rnd 20]}]]\n\n"
    }
    return $d
}

proc escape {s} { string map {& &amp; < &lt; > &gt; \" &quot;} $s }

# The inline forms of one line of text.
proc inline {s} {
    set out ""
    # Code spans first: their text has no other forms.
    foreach {all pre code} [regexp -all -inline {([^`]*)(?:`([^`]*)`)?} $s] {
        if {$all eq ""} continue
        set t [escape $pre]
        regsub -all {\*\*([^*]+)\*\*} $t {<strong>\1</strong>} t
        regsub -all {\*([^*]+)\*} $t {<em>\1</em>} t
        regsub -all {\[([^\]]+)\]\(([^)]+)\)} $t {<a href="\2">\1</a>} t
        append out $t
        if {$code ne ""} { append out "<code>[escape $code]</code>" }
    }
    return $out
}

proc convert {text} {
    set html ""
    set para {}
    set mode ""
    set flush {
        if {[llength $para]} { append html "<p>[inline [join $para " "]]</p>\n"; set para {} }
        if {$mode eq "ul"} { append html "</ul>\n" }
        if {$mode eq "quote"} { append html "</blockquote>\n" }
        set mode ""
    }
    set lines [split $text \n]
    set n [llength $lines]
    for {set i 0} {$i < $n} {incr i} {
        set line [lindex $lines $i]
        if {[string match "```*" $line]} {
            eval $flush
            append html "<pre><code>"
            while {[incr i] < $n && ![string match "```*" [set l [lindex $lines $i]]]} {
                append html [escape $l] \n
            }
            append html "</code></pre>\n"
        } elseif {[regexp {^(#{1,6}) (.*)$} $line -> hs title]} {
            eval $flush
            set h [string length $hs]
            append html "<h$h>[inline $title]</h$h>\n"
        } elseif {[regexp {^- (.*)$} $line -> item]} {
            if {$mode ne "ul"} { eval $flush; append html "<ul>\n"; set mode ul }
            append html "<li>[inline $item]</li>\n"
        } elseif {[regexp {^> ?(.*)$} $line -> q]} {
            if {$mode ne "quote"} { eval $flush; append html "<blockquote>\n"; set mode quote }
            lappend para $q
        } elseif {[string trim $line] eq ""} {
            eval $flush
        } else {
            if {$mode ne ""} { eval $flush }
            lappend para $line
        }
    }
    eval $flush
    return $html
}

set docs {}
for {set k 0} {$k < 400} {incr k} { lappend docs [document $k] }
set total 0
set sum 0
foreach d $docs {
    set h [convert $d]
    incr total [string length $h]
    foreach c [split [string range $h 0 999] ""] { set sum [expr {($sum * 31 + [scan $c %c]) % 1000000007}] }
}
puts "html bytes $total, checksum $sum"
puts [convert [lindex $docs 0]]
