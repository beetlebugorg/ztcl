# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Checks the form of command text on the pages of the docs site.
#
# The rules are in the section "Commands in the docs" of
# docs/dev/reference.md in ztcl and of WRITING.md in ztk. The check reads
# each Markdown page of docs/ and the pages of the site at the top of the
# repository (TOP). It skips docs/dev/, docs/references/, and the task
# lists.
#
# The check splits a page into fenced blocks and text. In the text it
# also skips each code span, each link target, and each HTML tag. It
# prints one line for each fault, FILE:LINE: TEXT, and exits with 1 when
# it finds a fault.
#
#   zig-out/bin/ztcl --allow file,channels --tclsh tools/doc-style.tcl [ROOT]

set ROOT [expr {$argc > 0 ? [file normalize [lindex $argv 0]] : [file dirname [file dirname [file normalize [info script]]]]}]
set SKIP_DIRS {dev references tasks}
# The Markdown files at the top of the repository that are pages of the
# site. The change log is history, so its old text keeps its old form.
set TOP {README.md SECURITY.md CONTRIBUTING.md}
# A command name with a namespace of the two projects.
set NS {(?:ztcl|ztk|web|tkdnd)::[A-Za-z_][\w:]*[A-Za-z0-9_]}
# The words that the last column of a table of options or commands must
# not use: the column is "Description".
set LAST_COLUMN {{What it does} Meaning Use Summary}
set FIRST_COLUMN {Option Argument Name Command Subcommand Flag Flags Options}
set faults 0
set REL ""

proc say {n msg} {
    global faults REL
    incr faults
    puts "$REL:$n: $msg"
}

# Compares two paths part by part, as a path object sorts them.
proc pathcmp {a b} {
    set pa [file split $a]
    set pb [file split $b]
    foreach x $pa y $pb {
        if {$x eq "" && $y eq ""} break
        set c [string compare $x $y]
        if {$c} {return $c}
    }
    return [expr {[llength $pa] - [llength $pb]}]
}

proc rglob {dir} {
    set out [glob -nocomplain -directory $dir -types f *.md]
    foreach d [glob -nocomplain -directory $dir -types d *] {
        lappend out {*}[rglob $d]
    }
    return $out
}

proc pages {} {
    global ROOT SKIP_DIRS TOP
    set files [rglob [file join $ROOT docs]]
    foreach n $TOP {
        if {[file isfile [file join $ROOT $n]]} {lappend files [file join $ROOT $n]}
    }
    set out {}
    foreach f [lsort -command pathcmp $files] {
        set rel [string range $f [string length $ROOT]+1 end]
        set parts [lrange [file split $rel] 0 end-1]
        set skip 0
        foreach p $parts {if {$p in $SKIP_DIRS} {set skip 1}}
        if {!$skip} {lappend out [list $f $rel]}
    }
    return $out
}

proc check_block {lang body line} {
    set lines [split $body \n]
    if {$lang in {bash shell shell-session sh-session zsh}} {
        say $line "a fenced block `$lang`: use `sh` for commands, or `console` for commands with output"
    }
    if {$lang eq "sh"} {
        set i 0
        foreach l $lines {
            if {[string match {$ *} $l]} {
                say [expr {$line + 1 + $i}] "a `\$ ` prompt in a `sh` block: drop the prompt, or use a `console` block for commands with output"
                break
            }
            incr i
        }
    }
    if {$lang eq "console"} {
        set first ""
        foreach l $lines {
            if {[string trim $l] ne ""} {set first $l; break}
        }
        if {![string match {$ *} $first]} {
            say [expr {$line + 1}] "a `console` block must start with a command after `\$ `"
        }
    }
    if {$lang eq "tcl"} {
        set i 0
        foreach l $lines {
            if {[regexp {#\s*(=>|->|→)} $l]} {
                say [expr {$line + 1 + $i}] "a result after `=>`, `->`, or `→`: write the result as a comment `;# RESULT`"
            }
            if {[string match "% *" $l]} {
                say [expr {$line + 1 + $i}] "a `% ` prompt in a `tcl` block: write the result as a comment `;# RESULT`"
            }
            incr i
        }
    }
}

# The first match of RE in STR that no character of the class BAD
# (a regexp for one character) comes before: a lookbehind, which Tcl
# regular expressions do not have. Gives the match, or the empty string.
proc nb_search {re bad str} {
    set pos 0
    while {[regexp -indices -start $pos $re $str ix]} {
        lassign $ix s e
        if {$s == 0 || ![regexp "^${bad}\$" [string index $str $s-1]]} {
            return [string range $str $s $e]
        }
        set pos [expr {$s + 1}]
    }
    return ""
}

# The text of a line with no code spans, link targets, or HTML tags.
proc strip_inline {text} {
    regsub -all {`[^`]*`|\]\([^)]*\)|<[^>]+>|https?://\S+} $text " "
}

proc check_text {lines line} {
    global NS LAST_COLUMN FIRST_COLUMN
    set in_comment 0
    set i -1
    foreach l $lines {
        incr i
        set n [expr {$line + $i}]
        if {[string first "<!--" $l] >= 0 && [string first "-->" $l] < 0} {set in_comment 1}
        if {$in_comment} {
            set in_comment [expr {[string first "-->" $l] < 0}]
            continue
        }
        # A link reference definition with no use, such as the markers of
        # a command table, `[//]: # (commands ztcl::pdf)`, shows nothing.
        if {[string match {\[//\]: #*} $l]} continue
        if {[regexp {^#{1,6} (.*)$} $l - h] && [regexp "^${NS}(\\s|\$)" $h]} {
            say $n "a command name in a heading: put it in code"
        }
        if {[regexp "\\\[$NS\\\]\\(" $l]} {
            say $n "a link to a command with the name as plain text: put the name in code"
        }
        set m [nb_search "${NS}(?!\[\\w`\])" {[\w/\[:.-]} [strip_inline $l]]
        if {$m ne ""} {
            say $n "the command name $m as plain text: put it in code"
        }
        # The bold label of a list item, such as "- **`exec`**: TEXT", is
        # the one place for bold code.
        set t [regsub -all {`[^`]*`} $l {`C`}]
        regsub {^[-*] \*\*[^*]+\*\*:} $t {} t
        if {[regexp {\*\*`[^`]+`\*\*} $t] || [nb_search {\*`[^`]+`\*(?!\*)} {[*\w]} $t] ne ""} {
            say $n "a code span in bold or italic: use plain code"
        }
        if {[regexp {^>\s*\[!(\w+)\]} $l - a] && $a ni {NOTE WARNING}} {
            say $n "the alert \[!$a\]: use \[!NOTE\] or \[!WARNING\]"
        }
        if {[regexp {^(>\s*)?\*\*(Note|Warning|Tip|Important|Caution)\y} $l] || [regexp {^(Note|Warning):\s} $l]} {
            say $n "a note in bold or with a label: use an alert `> \[!NOTE\]` or `> \[!WARNING\]`"
        }
        foreach {- code} [regexp -all -inline {`([^`\n]+)`} $l] {
            if {[regexp {^\S+ } $code] && [nb_search {<[a-z][\w-]*>} {[\w<]} $code] ne "" && [string first = $code] < 0} {
                say $n "a placeholder in angle brackets in `$code`: write it in capitals"
            }
            if {[regexp {\[-[\w-]+[^\]]*\]} $code]} {
                say $n "an optional part in square brackets in `$code`: use ?-option value?"
            }
        }
        # The header row of a table, and the row of dashes after it.
        if {[string index $l 0] eq "|" && $i + 1 < [llength $lines] && [regexp {^\|[-:| ]+\|\s*$} [lindex $lines $i+1]]} {
            set cells [lmap c [split [string trim [string trim $l] |] |] {string trim $c}]
            set c0 [lindex $cells 0]
            if {$c0 in {Flag Flags Options}} {
                say $n "the first column '$c0' of a table: use 'Option'"
            }
            if {$c0 in $FIRST_COLUMN && [llength $cells] > 1 && [lindex $cells end] in $LAST_COLUMN} {
                say $n "the last column '[lindex $cells end]' of a table of [string tolower $c0]s: use 'Description'"
            }
        }
    }
}

# Finds the fenced blocks of a page by lines. A block starts at a line of
# three or more backticks and ends at the next line that has the same
# backticks and then only blanks. A start with no end is plain text.
foreach pg [pages] {
    lassign $pg f rel
    set REL $rel
    set fh [open $f rb]
    fconfigure $fh -encoding utf-8
    set lines [split [read $fh] \n]
    close $fh
    set nlines [llength $lines]
    set from 0
    set i 0
    while {$i < $nlines} {
        set l [lindex $lines $i]
        set found 0
        if {[regexp {^(`{3,})(.*)$} $l - run rest]} {
            for {set k [string length $run]} {$k >= 3 && !$found} {incr k -1} {
                set fence [string range $run 0 $k-1]
                set info [string range $l $k end]
                for {set j [expr {$i + 1}]} {$j < $nlines} {incr j} {
                    set cl [lindex $lines $j]
                    if {[string first $fence $cl] == 0 && [string trim [string range $cl $k end] " \t"] eq ""} {
                        set found 1
                        break
                    }
                }
            }
        }
        if {!$found} {incr i; continue}
        check_text [lrange $lines $from $i-1] [expr {$from + 1}]
        set body [join [lrange $lines [expr {$i + 1}] $j-1] \n]
        if {$j > $i + 1} {append body \n}
        check_block [lindex [split [string trim $info] " "] 0] $body [expr {$i + 1}]
        set from [expr {$j + 1}]
        set i $from
    }
    check_text [lrange $lines $from end] [expr {$from + 1}]
}
if {$faults} {
    puts "$faults faults of form: see \"Commands in the docs\" in docs/dev/reference.md (ztcl) or WRITING.md (ztk)"
    exit 1
}
puts "ok: the command text of each page has the forms of the docs"
