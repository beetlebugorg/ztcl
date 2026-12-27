# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Writes the doc pack of a release: the pages of `ztcl doc` as plain text
# (src/cli/doccmd.zig, ztcl#568).
#
#   zig-out/bin/ztcl --allow interp,file,channels,exec --tclsh tools/release/docs.tcl OUT
#
# OUT/index.txt has a line for each name, `NAME<TAB>FILE ?FILE?`: the
# names of the commands and their subcommands (`string range`), and the
# names of the modules. OUT/ref/ has the page of each command and each
# subcommand, from docs/reference/ through the loader of tools/refdoc.tcl.
# OUT/modules/ has the page of each module, from docs/modules/; the table
# of docs/modules/README.md gives its names. A line of text has at most 78
# columns, except in code. tools/release/runtimes.tcl packs the folder as
# the runtime `docs`.

if {[llength $argv] != 1} {
    puts stderr "usage: docs.tcl OUT"
    exit 2
}
set out [file normalize [lindex $argv 0]]
set root [file dirname [file dirname [file dirname [file normalize [info script]]]]]
cd $root
source tools/refdoc.tcl

namespace eval pack {
    variable index [dict create]
    variable width 78
    variable site [dict get [refdoc::settings] site]
}

# The text of a paragraph with no marks: `code`, *emphasis*, and the text
# of a link.
proc pack::plain {text} {
    set out ""
    set pos 0
    set re {`([^`]+)`|!?\[([^\]]*)\]\(([^)]+)\)|\*\*([^*]+)\*\*|\*([^*\s][^*]*)\*}
    while {[regexp -indices -start $pos $re $text all code link target bold em]} {
        append out [string range $text $pos [expr {[lindex $all 0] - 1}]]
        foreach {part marks} [list $code 0 $link 1 $bold 1 $em 0] {
            if {[lindex $part 0] < 0} continue
            set part [string range $text {*}$part]
            if {$marks} {set part [plain $part]}
            append out $part
        }
        set pos [expr {[lindex $all 1] + 1}]
    }
    append out [string range $text $pos end]
}

# The words of a text in lines of the width, with `first` before the first
# line and `rest` before the others.
proc pack::wrap {text {first ""} {rest ""}} {
    variable width
    set lines {}
    set line $first
    set empty 1
    foreach w [regexp -all -inline {\S+} $text] {
        if {!$empty && [string length $line] + 1 + [string length $w] > $width} {
            lappend lines $line
            set line $rest
            set empty 1
        }
        append line [expr {$empty ? "" : " "}] $w
        set empty 0
    }
    lappend lines [string trimright $line]
    join $lines \n
}

# Paragraphs split by an empty line, and lists with `- ` or `1. ` before
# each item, with `pad` before each line.
proc pack::prose {text {pad ""}} {
    set out {}
    set cur ""
    set first $pad
    set rest $pad
    foreach l [concat [split $text \n] {{}}] {
        set l [string trim $l]
        set item [regexp {^([-*]|\d+\.) +(.*)$} $l - mark body]
        if {($l eq "" || $item) && $cur ne ""} {
            lappend out [wrap [plain $cur] $first $rest] [expr {$l eq "" ? "\n\n" : "\n"}]
            set cur ""
            set first $pad
            set rest $pad
        }
        if {$item} {
            set first "$pad$mark "
            set rest $pad[string repeat " " [expr {[string length $mark] + 1}]]
            set cur $body
        } elseif {$l ne ""} {
            append cur [expr {$cur eq "" ? "" : " "}] $l
        }
    }
    string trimright [join $out ""] \n
}

proc pack::indent {text {pad "    "}} {
    join [lmap l [split $text \n] {string trimright $pad$l}] \n
}

# A row: a name, then its text in the next lines.
proc pack::row {name text} {
    return "  $name\n[prose $text "      "]"
}

# ---- The command reference ----------------------------------------------

proc pack::only {id} {
    if {[refdoc::has $id tcl]} {return " (Tcl [refdoc::get $id tcl] only)"}
    if {[refdoc::has $id ztcl]} {return " (ztcl only, since [refdoc::get $id ztcl])"}
    return ""
}

proc pack::values {id} {
    set out ""
    if {[llength [refdoc::get $id values]]} {append out " Values: [join [refdoc::get $id values] {, }]."}
    foreach c [refdoc::get $id choices] {append out "\n- [dict get $c name]: [dict get $c summary]"}
    return $out
}

proc pack::default {id} {
    if {![refdoc::has $id default]} {return ""}
    set d [refdoc::get $id default]
    if {$d eq ""} {set d empty}
    return " Default: $d."
}

proc pack::session {x kind} {
    set out ""
    if {[dict exists $x tcl]} {append out "# Tcl [dict get $x tcl] only\n"}
    if {[dict exists $x note]} {append out "# [dict get $x note]\n"}
    set mark "% "
    foreach l [split [string trimright [dict get $x code] \n] \n] {
        append out $mark $l \n
        set mark "> "
    }
    if {[dict exists $x output]} {append out [string trimright [dict get $x output] \n] \n}
    if {$kind eq "error"} {
        append out "error: [dict get $x message]\n-errorcode [dict get $x errorcode]\n"
    } elseif {[dict get $x result] ne ""} {
        append out [dict get $x result] \n
    }
    indent [string trimright $out \n]
}

proc pack::sessions {items kind} {
    join [lmap x $items {session $x $kind}] \n\n
}

# The page of the command E, or of its subcommand T.
proc pack::entry {e t} {
    variable site
    set sub [expr {$t ne $e}]
    set parts [list [join [refdoc::get $t synopsis] \n][only $t]]
    lappend parts [prose [refdoc::get $t summary]]
    set cap [refdoc::get $t capability [refdoc::get $e capability]]
    if {$cap ne ""} {lappend parts [prose "It needs the capability $cap."]}
    lappend parts DESCRIPTION [prose [refdoc::dedent [refdoc::get $t description]]]
    if {!$sub && [llength [refdoc::get $e subs]]} {
        lappend parts "SUBCOMMANDS (ztcl doc [refdoc::get $e name] SUBCOMMAND has the page of each one)"
        set rows [lmap s [refdoc::get $e subs] {row [refdoc::shown [refdoc::get $s full]][only $s] [refdoc::get $s summary]}]
        lappend parts [join $rows \n]
    }
    set rows [lmap a [refdoc::get $t args] {
        set note [expr {[refdoc::has $a optional] || [refdoc::has $a default] ? " Optional." : ""}]
        row [refdoc::get $a name] "[refdoc::get $a summary] [refdoc::get $a description]$note[default $a][values $a]"
    }]
    if {[llength $rows]} {lappend parts ARGUMENTS [join $rows \n]}
    set rows [lmap o [refdoc::get $t options] {
        set text [refdoc::dedent [refdoc::get $o description [refdoc::get $o summary]]]
        set text [row [string trimright "[refdoc::get $o name] [refdoc::get $o value]"][only $o] "$text[default $o][values $o]"]
        foreach {key kind} {examples example errors error} {
            if {[llength [refdoc::get $o $key]]} {append text \n\n [indent [sessions [refdoc::get $o $key] $kind]]}
        }
        set text
    }]
    if {[llength $rows]} {lappend parts OPTIONS [join $rows \n\n]}
    if {[refdoc::has $t returns]} {lappend parts RETURNS [prose [refdoc::dedent [refdoc::get $t returns]]]}
    if {[llength [refdoc::get $t examples]]} {
        lappend parts EXAMPLES
        if {[refdoc::has $e setup]} {
            lappend parts "Each example runs after this script:" [indent [string trim [refdoc::dedent [refdoc::get $e setup]] \n]]
        }
        lappend parts [sessions [refdoc::get $t examples] example]
    }
    if {[llength [refdoc::get $t errors]]} {
        lappend parts ERRORS [sessions [refdoc::get $t errors] error]
    } elseif {[refdoc::has $t noerrors]} {
        lappend parts ERRORS [prose [refdoc::dedent [refdoc::get $t noerrors]]]
    }
    foreach {key title} {release "TCL 8.6 AND TCL 9.1" difference "DIFFERENCES FROM TCL"} {
        if {[llength [refdoc::get $t $key]]} {
            lappend parts $title [join [lmap x [refdoc::get $t $key] {prose "- [join [regexp -all -inline {\S+} $x]]"}] \n]
        }
    }
    if {[llength [refdoc::get $t see]]} {lappend parts "SEE ALSO" [wrap [join [refdoc::get $t see] ", "]]}
    set url ${site}reference/[refdoc::slug [refdoc::get $e name]]/
    if {$sub} {append url [refdoc::slug [refdoc::get $t name]]/}
    lappend parts $url
    return [join $parts \n\n]\n
}

# ---- The module pages ---------------------------------------------------

# The cells of a line of a table, with no mark for an escaped bar.
proc pack::cells {line} {
    set line [string map [list "\\|" \x01] [string trim $line]]
    set line [regsub {^\|(.*?)\|?$} $line {\1}]
    lmap c [split $line |] {string map [list \x01 |] [string trim $c]}
}

# A table: the first cell of each row, then the other cells with the name
# of their column when there is more than one.
proc pack::table {lines} {
    set head [cells [lindex $lines 0]]
    set out {}
    foreach l [lrange $lines 2 end] {
        set c [cells $l]
        lappend out [wrap [plain [lindex $c 0]] "  " "  "]
        for {set i 1} {$i < [llength $c]} {incr i} {
            set text [lindex $c $i]
            if {$text eq ""} continue
            if {[llength $head] > 2} {set text "[lindex $head $i]: $text"}
            lappend out [wrap [plain $text] "      " "      "]
        }
    }
    join $out \n
}

# The text of a module page. `byName` has the entries of the reference,
# for the command table that the site writes at the line (commands NAME).
proc pack::module {text byName} {
    variable site
    set parts {}
    set para {}
    set lines [split $text \n]
    set drop 0
    for {set i 0} {$i <= [llength $lines]} {incr i} {
        set l [lindex $lines $i]
        set fence [regexp {^(\s*)(```+|~~~+)} $l - - mark]
        set bar [string match |* $l]
        set note [regexp {^\[//\]: # \((.*)\)\s*$} $l - what]
        set comment [string match <!--* $l]
        if {$l ne "" && !$fence && !$bar && !$note && !$comment && ![string match "#* *" $l]} {
            lappend para $l
            continue
        }
        if {[llength $para]} {
            if {![string match "Each command links to its page*" [lindex $para 0]]} {lappend parts [prose [join $para \n]]}
            set para {}
        }
        if {$fence} {
            set code {}
            while {[incr i] < [llength $lines] && ![string match $mark* [string trim [lindex $lines $i]]]} {lappend code [lindex $lines $i]}
            if {!$drop} {lappend parts [indent [join $code \n]]}
            set drop 0
        } elseif {$bar} {
            set rows [list $l]
            while {[string match |* [lindex $lines [expr {$i + 1}]]]} {lappend rows [lindex $lines [incr i]]}
            lappend parts [table $rows]
        } elseif {$note} {
            if {[lindex $what 0] eq "commands"} {
                if {![dict exists $byName [lindex $what 1]]} {error "no entry [lindex $what 1] in the reference"}
                set e [dict get $byName [lindex $what 1]]
                set items [refdoc::get $e subs]
                if {![llength $items]} {set items [list $e]}
                lappend parts [wrap "ztcl doc [refdoc::get [lindex $items 0] full] has the page of the first command, with its options, errors, and examples."]
                lappend parts [join [lmap t $items {row [join [refdoc::get $t synopsis] "\n  "] [refdoc::get $t summary]}] \n]
            }
        } elseif {$comment} {
            # The code of a helper of the site is no part of the text.
            if {[string match "<!-- helper:*" $l]} {set drop 1}
        } elseif {$l ne ""} {
            set title [plain [string trim [string trimleft $l #]]]
            # The shell of the page is only on the site.
            if {$title eq "Try it"} {
                while {[incr i] < [llength $lines] && ![string match "## *" [lindex $lines $i]]} {}
                incr i -1
                continue
            }
            lappend parts "$title\n[string repeat - [string length $title]]"
        }
    }
    join $parts \n\n
}

# ---- The pack -----------------------------------------------------------

proc pack::put {file text names} {
    variable index
    file mkdir [file dirname $::out/$file]
    refdoc::writefile $::out/$file $text
    foreach n $names {dict lappend index $n $file}
}

file delete -force $out
file mkdir $out
set byName [dict create]
foreach e [refdoc::loadall] {
    set name [refdoc::get $e name]
    dict set byName $name $e
    foreach n [refdoc::get $e names] {if {$n ne $name} {dict set byName $n $e}}
    set slug [refdoc::slug $name]
    # A command of a family, such as tsv::set, is a name of its own page and
    # not of the page of the family.
    set own [dict create]
    foreach s [refdoc::get $e subs] {
        set who [lsort -unique [list [refdoc::get $s full] [refdoc::shown [refdoc::get $s full]]]]
        foreach n $who {dict set own $n 1}
        pack::put ref/$slug.[refdoc::slug [refdoc::get $s name]].txt [pack::entry $e $s] $who
    }
    set who [lmap n [lsort -unique [list $name {*}[refdoc::get $e names]]] {if {$n ne $name && [dict exists $own $n]} continue; set n}]
    pack::put ref/$slug.txt [pack::entry $e $e] $who
}
# The names of the module pages: the first cell of the table of the
# modules, else the name of the file.
set names [dict create]
foreach l [split [refdoc::readfile docs/modules/README.md] \n] {
    if {[regexp {^\| \[`([^`]+)`\]\(([a-z0-9-]+)\.md\)} $l - name file]} {dict lappend names $file $name}
}
foreach f [lsort [glob docs/modules/*.md]] {
    set base [file rootname [file tail $f]]
    # wasm-device-intro.md is the start of a page that the site build makes.
    if {$base eq "README" || [string match *-intro $base]} continue
    set url ${pack::site}modules/$base/
    set who [expr {[dict exists $names $base] ? [dict get $names $base] : [list ztcl::[string map {- ::} $base]]}]
    if {[catch {pack::module [refdoc::readfile $f] $byName} text]} {
        puts stderr "error: $f: $text"
        exit 1
    }
    pack::put modules/$base.txt "$text\n\n$url\n" $who
}
set lines [list "# The pages of ztcl doc: NAME, a tab, and the files of its text."]
foreach n [lsort [dict keys $pack::index]] {lappend lines "$n\t[join [dict get $pack::index $n]]"}
refdoc::writefile $out/index.txt [join $lines \n]\n
puts "$out: [dict size $pack::index] names"
