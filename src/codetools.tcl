# The module ztcl::code: tools to read, search, edit, and test a source
# tree, with short output. `ztcl code SCRIPT` runs a script with these
# commands on the path of the global namespace and prints the result of
# each command. docs/modules/code.md has the commands.
#
# The rules of the output:
# - A line of a file shows as `N<tab>TEXT`, as in `cat -n`.
# - A change shows as `FILE:A-B +ADDED -REMOVED`, with the line range of
#   the new text.
# - A long list stops at a limit, and its last line gives the count of
#   the rest and the option that shows them.
# - An error message gives the lines that the caller needs for the next
#   try: the places of a text that is not unique, or the first line that
#   differs when no text matches.
#
# Files are read and written as UTF-8 with no change of line ends, so a
# CRLF file keeps its CRs. A file with a NUL byte in its first 8,000
# bytes is binary: a search skips it and an edit gives an error.
#
# The file list of a search comes from `git ls-files` when `exec` exists
# and the folder is in a git work tree. Otherwise a walk of the folders
# skips the folders whose names start with a dot and the build folders
# of `skip_dirs`.
#
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

namespace eval ::ztcl::code {
    variable skip_dirs {zig-out zig-cache .zig-cache node_modules target build dist __pycache__}
    # The longest line of a search result. A longer line shows as a
    # window around the match.
    variable width 160
    # A file larger than this is skipped by a search unless a path names it.
    variable max_size 4000000

    namespace export grep def outline show replace edit lines insert write sub run files tree digest help
    namespace ensemble create -subcommands {grep def outline show replace edit lines insert write sub run files tree digest help script}
}

# ---------------------------------------------------------------- errors

proc ::ztcl::code::Fail {msg args} {
    return -code error -level 2 -errorcode [list ZTCL CODE {*}$args] $msg
}

# Splits ARGS into the options of SPEC and the other words. SPEC is a
# dict of option names and their defaults. An option with the default
# `flag` is a flag: 0, or 1 when it is in ARGS. Each other option has
# a value. `--` ends the options. Sets `opt` in the caller to the dict
# of values and gives the other words.
proc ::ztcl::code::Opts {usage spec words} {
    upvar 1 opt opt
    set opt {}
    dict for {k v} $spec {
        dict set opt $k [expr {$v eq "flag" ? 0 : $v}]
    }
    set rest {}
    set n [llength $words]
    for {set i 0} {$i < $n} {incr i} {
        set w [lindex $words $i]
        if {$w eq "--"} {
            lappend rest {*}[lrange $words [expr {$i + 1}] end]
            break
        }
        if {[string index $w 0] eq "-" && [string length $w] > 1 && [dict exists $spec $w]} {
            if {[dict get $spec $w] eq "flag"} {
                dict set opt $w 1
            } else {
                incr i
                if {$i >= $n} {
                    Fail "$w needs a value: $usage" USAGE
                }
                if {[dict get $spec $w] eq "list"} {
                    dict lappend opt $w [lindex $words $i]
                } else {
                    dict set opt $w [lindex $words $i]
                }
            }
            continue
        }
        if {[string index $w 0] eq "-" && [string length $w] > 1 && ![string is integer -strict $w]} {
            Fail "unknown option \"$w\": $usage" USAGE
        }
        lappend rest $w
    }
    if {[dict exists $opt -glob] && [dict get $opt -glob] eq "list"} {
        dict set opt -glob {}
    }
    return $rest
}

# ------------------------------------------------------------- file I/O

proc ::ztcl::code::Read {path} {
    if {![file isfile $path]} {
        if {[file exists $path]} {
            Fail "$path is not a file" NOTFILE
        }
        Fail "no file $path" NOFILE
    }
    set ch [open $path r]
    fconfigure $ch -encoding utf-8 -translation lf
    set data [read $ch]
    close $ch
    return $data
}

proc ::ztcl::code::Binary {data} {
    expr {[string first \0 [string range $data 0 7999]] >= 0}
}

# Reads a text file for an edit.
proc ::ztcl::code::ReadText {path} {
    set data [Read $path]
    if {[Binary $data]} {
        Fail "$path is a binary file" BINARY
    }
    return $data
}

proc ::ztcl::code::Write {path data} {
    set dir [file dirname $path]
    if {![file isdirectory $dir]} {
        file mkdir $dir
    }
    set ch [open $path w]
    fconfigure $ch -encoding utf-8 -translation lf
    puts -nonewline $ch $data
    close $ch
}

# The count of lines of DATA. A last line with no line end counts.
proc ::ztcl::code::LineCount {data} {
    if {$data eq ""} {
        return 0
    }
    set n [regexp -all \n $data]
    if {[string index $data end] ne "\n"} {
        incr n
    }
    return $n
}

# The line number of the character at index I of DATA.
proc ::ztcl::code::LineAt {data i} {
    expr {[regexp -all \n [string range $data 0 [expr {$i - 1}]]] + 1}
}

# Writes a number with commas between the groups of three digits.
proc ::ztcl::code::Num {n} {
    set s ""
    while {[string length $n] > 3} {
        set s ,[string range $n end-2 end]$s
        set n [string range $n 0 end-3]
    }
    return $n$s
}

# N and WORD, with an `s` on WORD when N is not 1.
proc ::ztcl::code::Count {n word} {
    return "[Num $n] $word[expr {$n == 1 ? "" : "s"}]"
}

# The text of a change: `FILE:A-B +ADDED -REMOVED`. A is the first line
# of the new text. A change that removes lines and adds none is `FILE:A
# -REMOVED`.
proc ::ztcl::code::Hunk {path first added removed} {
    if {$added == 0} {
        return "$path:$first -$removed"
    }
    set last [expr {$first + $added - 1}]
    set range [expr {$first == $last ? $first : "$first-$last"}]
    return "$path:$range +$added -$removed"
}

# ------------------------------------------------------------ file lists

proc ::ztcl::code::HaveExec {} {
    expr {[llength [info commands ::exec]] > 0}
}

# The files below the folders and the files of PATHS. A named file is in
# the list even when git ignores it.
proc ::ztcl::code::FileList {paths} {
    if {[llength $paths] == 0} {
        set paths [list .]
    }
    set out {}
    set dirs {}
    foreach p $paths {
        if {[file isfile $p]} {
            lappend out $p
        } elseif {[file isdirectory $p]} {
            lappend dirs $p
        } else {
            Fail "no file or folder $p" NOFILE
        }
    }
    if {[llength $dirs] == 0} {
        return $out
    }
    if {[HaveExec] && ![catch {exec git ls-files -z -co --exclude-standard -- {*}$dirs 2>@1} list]} {
        foreach f [split [string trimright $list \0] \0] {
            # A deleted file of the index stays in the list until a commit.
            if {$f ne "" && [file isfile $f]} {
                lappend out $f
            }
        }
        return $out
    }
    foreach d $dirs {
        Walk $d out
    }
    return $out
}

proc ::ztcl::code::Walk {dir var} {
    upvar 1 $var out
    variable skip_dirs
    foreach f [lsort [glob -nocomplain -directory $dir -types f *]] {
        lappend out [Clean $f]
    }
    foreach d [lsort [glob -nocomplain -directory $dir -types d *]] {
        set t [file tail $d]
        if {[string index $t 0] eq "." || $t in $skip_dirs} {
            continue
        }
        Walk $d out
    }
}

# A path with no leading `./`.
proc ::ztcl::code::Clean {path} {
    while {[string match ./* $path]} {
        set path [string range $path 2 end]
    }
    return $path
}

# True when PATH matches one of the patterns of GLOBS. A pattern with no
# `/` matches the tail of the path, and a pattern with a `/` matches the
# full path. An empty list matches each path.
proc ::ztcl::code::GlobMatch {globs path} {
    if {[llength $globs] == 0} {
        return 1
    }
    foreach g $globs {
        foreach p [split $g ,] {
            if {[string first / $p] >= 0} {
                if {[string match $p $path]} {
                    return 1
                }
            } elseif {[string match $p [file tail $path]]} {
                return 1
            }
        }
    }
    return 0
}

# ----------------------------------------------------------------- search

# The regular expression of a search. A literal PATTERN gets escapes.
proc ::ztcl::code::Pattern {pattern re word nocase} {
    if {!$re} {
        set pattern [regsub -all {[][\\.^$*+?(){}|]} $pattern {\\&}]
    }
    if {$word} {
        set pattern "\\m(?:$pattern)\\M"
    }
    if {$nocase} {
        set pattern "(?i)$pattern"
    }
    return $pattern
}

# A line of a search result: the text with no white space at the ends,
# or a window around the match when the line is long.
proc ::ztcl::code::Excerpt {line pattern} {
    variable width
    set line [string trim $line]
    if {[string length $line] <= $width} {
        return $line
    }
    set at 0
    if {[regexp -indices -- $pattern $line m]} {
        set at [lindex $m 0]
    }
    set from [expr {max(0, $at - $width / 3)}]
    set to [expr {$from + $width - 1}]
    set s [string range $line $from $to]
    if {$from > 0} {
        set s "...$s"
    }
    if {$to < [string length $line] - 1} {
        append s ...
    }
    return $s
}

proc ::ztcl::code::grep {args} {
    set usage "grep PATTERN ?PATH ...? ?-re? ?-w? ?-i? ?-glob G? ?-c N? ?-n MAX? ?-files?"
    set words [Opts $usage {-re flag -w flag -i flag -glob list -c 0 -n 60 -files flag} $args]
    if {[llength $words] == 0} {
        Fail $usage USAGE
    }
    set paths [lassign $words pattern]
    set re [Pattern $pattern [dict get $opt -re] [dict get $opt -w] [dict get $opt -i]]
    if {[catch {regexp -- $re ""} msg]} {
        Fail "bad pattern: $msg" PATTERN
    }
    set ctx [dict get $opt -c]
    set max [dict get $opt -n]
    set lit [expr {![dict get $opt -re] && ![dict get $opt -i]}]
    variable max_size
    set hits 0
    set nfiles 0
    set shown 0
    set out {}
    foreach f [FileList $paths] {
        if {![GlobMatch [dict get $opt -glob] $f]} {
            continue
        }
        if {[file size $f] > $max_size && $f ni $paths} {
            continue
        }
        if {[catch {Read $f} data]} {
            continue
        }
        # A fast test of the full text before the split into lines.
        if {$lit ? [string first $pattern $data] < 0 : ![regexp -- $re $data]} {
            continue
        }
        if {[Binary $data]} {
            continue
        }
        set lines [split $data \n]
        set found [lsearch -all -regexp $lines $re]
        if {[llength $found] == 0} {
            continue
        }
        incr nfiles
        incr hits [llength $found]
        if {[dict get $opt -files]} {
            lappend out "$f [llength $found]"
            continue
        }
        if {$shown >= $max} {
            continue
        }
        lappend out $f
        set last -1
        foreach i $found {
            if {$shown >= $max} {
                break
            }
            set from [expr {max($last + 1, $i - $ctx)}]
            if {$ctx > 0 && $last >= 0 && $from > $last + 1} {
                lappend out "  --"
            }
            for {set j $from} {$j <= min($i + $ctx, [llength $lines] - 1)} {incr j} {
                if {$j <= $last} {
                    continue
                }
                set mark [expr {$j == $i || $j in $found ? ":" : "-"}]
                lappend out "  [expr {$j + 1}]$mark [Excerpt [lindex $lines $j] $re]"
                if {$mark eq ":"} {
                    incr shown
                }
                set last $j
            }
        }
    }
    if {$hits == 0} {
        return "no match"
    }
    set sum "[Count $hits hit] in [Count $nfiles file]"
    if {![dict get $opt -files] && $shown < $hits} {
        append sum ", [Num $shown] shown: -n for more, -files for the counts"
    }
    lappend out $sum
    join $out \n
}

proc ::ztcl::code::files {args} {
    set usage "files ?PATH ...? ?-glob G? ?-n MAX?"
    set paths [Opts $usage {-glob list -n 200} $args]
    set max [dict get $opt -n]
    set out {}
    set n 0
    foreach f [FileList $paths] {
        if {[GlobMatch [dict get $opt -glob] $f]} {
            incr n
            if {$n <= $max} {
                lappend out $f
            }
        }
    }
    if {$n > $max} {
        lappend out "[Num [expr {$n - $max}]] more files: -n for more"
    }
    join $out \n
}

# The folders below PATH to the depth DEPTH, with the count of files of
# each folder and its subfolders.
proc ::ztcl::code::tree {args} {
    set usage "tree ?PATH? ?-depth N?"
    set words [Opts $usage {-depth 2} $args]
    if {[llength $words] > 1} {
        Fail $usage USAGE
    }
    set root [Clean [expr {[llength $words] ? [lindex $words 0] : "."}]]
    set depth [dict get $opt -depth]
    set counts [dict create]
    set top 0
    foreach f [FileList [list $root]] {
        set rel [Clean $f]
        if {$root ne "." && [string first $root/ $rel] == 0} {
            set rel [string range $rel [string length $root/] end]
        }
        set parts [lrange [file split $rel] 0 end-1]
        if {[llength $parts] == 0} {
            incr top
        }
        for {set k 1} {$k <= min($depth, [llength $parts])} {incr k} {
            dict incr counts [join [lrange $parts 0 [expr {$k - 1}]] /]
        }
    }
    set out [list "$root [Count $top file] here"]
    foreach d [lsort [dict keys $counts]] {
        set level [llength [split $d /]]
        lappend out "[string repeat "  " $level][lindex [split $d /] end]/ [Num [dict get $counts $d]]"
    }
    join $out \n
}

# --------------------------------------------------------------- outline

# The rules of the outline of each language: a list of regular
# expressions, each with the name in its first group. `Lang` gives the
# language of a file, and the end of an entry comes from the braces,
# the indent, or the next heading.
namespace eval ::ztcl::code {
    variable rules {
        zig {
            {^\s*(?:pub\s+)?(?:export\s+|extern\s+|inline\s+|noinline\s+)?fn\s+(\w+)}
            {^\s*(?:pub\s+)?const\s+(\w+)\s*=\s*(?:packed\s+|extern\s+)?(?:struct|enum|union|opaque)\y}
            {^\s*(?:pub\s+)?const\s+(\w+)\s*=\s*error\s*\{}
            {^\s*test\s+"([^"]*)"}
            {^\s*test\s+(\w+)\s*\{}
        }
        tcl {
            {^\s*proc\s+(\S+)}
            {^\s*namespace\s+eval\s+(\S+)}
            {^\s*(?:::)?oo::class\s+create\s+(\S+)}
            {^\s*(?:method|constructor|destructor)\s*(\S*)}
            {^\s*command\s+(\S+)\s*\{}
        }
        py {
            {^\s*(?:async\s+)?def\s+(\w+)}
            {^\s*class\s+(\w+)}
        }
        js {
            {^\s*(?:export\s+)?(?:default\s+)?(?:async\s+)?function\s*\*?\s*(\w+)}
            {^\s*(?:export\s+)?(?:default\s+)?class\s+(\w+)}
            {^\s*(?:export\s+)?(?:const|let|var)\s+(\w+)\s*=\s*(?:async\s*)?(?:function\y|\([^)]*\)\s*=>|\w+\s*=>)}
            {^\s+(?:static\s+)?(?:async\s+)?(?:get\s+|set\s+)?(?!(?:if|for|while|switch|catch|return|function)\y)(\w+)\s*\([^)]*\)\s*\{\s*$}
        }
        c {
            {^(?:static\s+|inline\s+|extern\s+)*[A-Za-z_][\w \t\*]*?\**\y(\w+)\s*\([^;]*$}
            {^(?:typedef\s+)?(?:struct|union|enum)\s+(\w+)\s*\{}
        }
        go {
            {^func\s+(?:\([^)]*\)\s*)?(\w+)}
            {^type\s+(\w+)}
        }
        rs {
            {^\s*(?:pub(?:\([^)]*\))?\s+)?(?:async\s+)?(?:unsafe\s+)?fn\s+(\w+)}
            {^\s*(?:pub(?:\([^)]*\))?\s+)?(?:struct|enum|trait|union|mod)\s+(\w+)}
            {^\s*impl(?:<[^>]*>)?\s+(.+?)\s*\{}
        }
        sh {
            {^\s*(?:function\s+)?([A-Za-z_][\w-]*)\s*\(\)\s*\{?}
        }
        md {
            {^(#{1,6})\s+(.*)}
        }
    }
}

proc ::ztcl::code::Lang {path} {
    switch -glob -- [string tolower [file extension $path]] {
        .zig {return zig}
        .tcl - .tk - .test - .tm {return tcl}
        .py {return py}
        .js - .mjs - .cjs - .ts - .tsx - .jsx {return js}
        .c - .h - .cc - .cpp - .hpp - .m {return c}
        .go {return go}
        .rs {return rs}
        .sh - .bash {return sh}
        .md - .markdown {return md}
    }
    return ""
}

# The count of `{` minus the count of `}` of LINE outside strings and
# comments, by the rules of LANG.
proc ::ztcl::code::Braces {lang line} {
    switch -- $lang {
        tcl {
            regsub -all {\\.} $line "" line
        }
        default {
            # A Zig line of a multiline string.
            if {$lang eq "zig" && [regexp {^\s*\\\\} $line]} {
                return 0
            }
            regsub -all {\\.} $line "" line
            regsub -all {"[^"]*"|'[^']*'|`[^`]*`} $line "" line
            regsub {//.*$} $line "" line
            if {$lang eq "sh"} {
                regsub {(^|\s)#.*$} $line "" line
            }
        }
    }
    set n [string length $line]
    expr {($n - [string length [string map {\{ ""} $line]]) - ($n - [string length [string map {\} ""} $line]])}
}

# The entries of the outline of DATA as a list of dicts: `name`,
# `first`, `last` (line numbers), `level` (the nesting), and `text` (the
# first line). An unknown language gives an empty list.
proc ::ztcl::code::Outline {path data} {
    variable rules
    set lang [Lang $path]
    if {$lang eq ""} {
        return {}
    }
    set res [dict get $rules $lang]
    set lines [split $data \n]
    set n [LineCount $data]
    set entries {}
    # The open entries: indexes of `entries`, with the depth of the
    # braces before each one opened.
    set open {}
    set depth 0
    set fence 0
    for {set i 0} {$i < $n} {incr i} {
        set line [lindex $lines $i]
        if {$lang eq "md"} {
            if {[regexp {^\s*(```|~~~)} $line]} {
                set fence [expr {!$fence}]
                continue
            }
            if {$fence || ![regexp {^(#{1,6})\s+(.*)} $line -> hashes title]} {
                continue
            }
            set lvl [string length $hashes]
            # A heading ends each open heading of its level or a deeper one.
            while {[llength $open] && [lindex $open end 1] >= $lvl} {
                dict set entries [lindex $open end 0] last $i
                set open [lrange $open 0 end-1]
            }
            set k [dict size $entries]
            dict set entries $k [dict create name [string trim $title] first [expr {$i + 1}] last $n level [llength $open] text $line]
            lappend open [list $k $lvl]
            continue
        }
        if {$lang eq "py"} {
            if {[string trim $line] ne "" && ![string match "#*" [string trim $line]]} {
                regexp {^\s*} $line ind
                set ind [string length $ind]
                while {[llength $open] && [lindex $open end 1] >= $ind} {
                    dict set entries [lindex $open end 0] last [LastCode $lines $i]
                    set open [lrange $open 0 end-1]
                }
            }
            foreach r $res {
                if {[regexp -- $r $line -> name]} {
                    regexp {^\s*} $line ind
                    set k [dict size $entries]
                    dict set entries $k [dict create name $name first [expr {$i + 1}] last $n level [llength $open] text $line]
                    lappend open [list $k [string length $ind]]
                    break
                }
            }
            continue
        }
        set hit ""
        foreach r $res {
            if {[regexp -- $r $line -> name]} {
                set hit $name
                break
            }
        }
        set delta [Braces $lang $line]
        if {$hit ne ""} {
            set k [dict size $entries]
            dict set entries $k [dict create name $hit first [expr {$i + 1}] last [expr {$i + 1}] level [llength $open] text $line]
            if {$delta > 0} {
                lappend open [list $k $depth]
            } elseif {[string first \{ $line] < 0 && ![regexp {[;\}]\s*$} $line]} {
                # The brace of the body is on a later line, as in a C
                # function with its brace on the next line, or a Zig
                # function with its parameters on several lines.
                lappend open [list $k $depth pending]
            }
        }
        set depth [expr {$depth + $delta}]
        # A pending entry opens at its first brace, or ends at a `;`.
        if {[llength $open] && [llength [lindex $open end]] == 3 && $hit eq ""} {
            if {$delta > 0} {
                lset open end [lrange [lindex $open end] 0 1]
            } elseif {[regexp {;\s*$} $line] || $i - [dict get $entries [lindex $open end 0] first] > 40} {
                set open [lrange $open 0 end-1]
                continue
            }
        }
        while {[llength $open] && [llength [lindex $open end]] == 2 && $depth <= [lindex $open end 1]} {
            dict set entries [lindex $open end 0] last [expr {$i + 1}]
            set open [lrange $open 0 end-1]
        }
    }
    foreach o $open {
        dict set entries [lindex $o 0] last $n
    }
    dict values $entries
}

# The line number of the last line with text before index I of LINES.
proc ::ztcl::code::LastCode {lines i} {
    for {set j [expr {$i - 1}]} {$j >= 0} {incr j -1} {
        if {[string trim [lindex $lines $j]] ne ""} {
            return [expr {$j + 1}]
        }
    }
    return $i
}

proc ::ztcl::code::OutlineText {path data {full 0}} {
    set out {}
    foreach e [Outline $path $data] {
        set text [string trim [dict get $e text]]
        set text [regsub {\s*\{\s*$} $text ""]
        if {!$full && [string length $text] > 110} {
            set text "[string range $text 0 106]..."
        }
        set first [dict get $e first]
        set last [dict get $e last]
        set range [expr {$first == $last ? $first : "$first-$last"}]
        lappend out "[string repeat "  " [dict get $e level]]$range $text"
    }
    return $out
}

proc ::ztcl::code::outline {args} {
    set usage "outline FILE ?FILE ...? ?-full?"
    set paths [Opts $usage {-full flag} $args]
    if {[llength $paths] == 0} {
        Fail $usage USAGE
    }
    set out {}
    foreach p $paths {
        set data [ReadText $p]
        if {[Lang $p] eq ""} {
            Fail "no outline rules for $p: the languages are zig, tcl, py, js, c, go, rs, sh, and md" LANG
        }
        set body [OutlineText $p $data [dict get $opt -full]]
        if {[llength $paths] > 1} {
            lappend out "$p [Count [LineCount $data] line]"
            foreach l $body {
                lappend out "  $l"
            }
        } else {
            lappend out "$p [Count [LineCount $data] line]" {*}$body
        }
    }
    join $out \n
}

# The entries of the outline of PATH whose name is NAME. A name with a
# dot, such as `Interp.init`, also needs the name of an outer entry.
proc ::ztcl::code::Find {path data name} {
    set parts [split $name .]
    set want [lindex $parts end]
    set outer [lrange $parts 0 end-1]
    # Outline parses each line of the file. First test only the lines
    # with the name: a file where no rule of a definition gives the name
    # on such a line has no definition of it.
    variable rules
    set lang [Lang $path]
    if {$lang ne "md" && [dict exists $rules $lang]} {
        set hit 0
        foreach line [lsearch -all -inline -glob [split $data \n] *[string map {* \\* ? \\? [ \\[ \\ \\\\} $want]*] {
            foreach r [dict get $rules $lang] {
                if {[regexp -- $r $line -> n] && ($n eq $want || [namespace tail $n] eq $want)} {
                    set hit 1
                    break
                }
            }
            if {$hit} break
        }
        if {!$hit} {
            return {}
        }
    }
    set entries [Outline $path $data]
    set found {}
    set stack {}
    foreach e $entries {
        set stack [lrange $stack 0 [expr {[dict get $e level] - 1}]]
        set n [dict get $e name]
        lappend stack $n
        if {$n ne $want && [namespace tail $n] ne $want} {
            continue
        }
        set ok 1
        foreach o $outer {
            if {$o ni [lrange $stack 0 end-1]} {
                set ok 0
            }
        }
        if {$ok} {
            lappend found $e
        }
    }
    return $found
}

# ------------------------------------------------------------------ show

# The text of lines FIRST to LAST of LINES, with numbers. A file with CR
# LF line ends keeps each CR in LINES for an edit, and the text drops it.
proc ::ztcl::code::Numbered {lines first last} {
    set out {}
    for {set i $first} {$i <= $last} {incr i} {
        lappend out "$i\t[string trimright [lindex $lines [expr {$i - 1}]] \r]"
    }
    join $out \n
}

# Parses a range: `A-B`, `A+N`, `A`, `-N` (the last N lines), or `A-`
# (to the end). Gives a list of the first and the last line.
proc ::ztcl::code::Range {spec n} {
    if {[regexp {^(\d+)-(\d+)$} $spec -> a b]} {
    } elseif {[regexp {^(\d+)\+(\d+)$} $spec -> a c]} {
        set b [expr {$a + $c - 1}]
    } elseif {[regexp {^(\d+)-$} $spec -> a]} {
        set b $n
    } elseif {[regexp {^-(\d+)$} $spec -> c]} {
        set a [expr {max(1, $n - $c + 1)}]
        set b $n
    } elseif {[regexp {^\d+$} $spec]} {
        set a $spec
        set b [expr {$a + 39}]
    } else {
        return {}
    }
    list [expr {max(1, $a)}] [expr {min($n, $b)}]
}

proc ::ztcl::code::show {args} {
    set usage "show FILE ?RANGE|NAME ...? ?-n MAX?"
    set words [Opts $usage {-n 300} $args]
    if {[llength $words] == 0} {
        Fail $usage USAGE
    }
    set specs [lassign $words path]
    set data [Read $path]
    if {[Binary $data]} {
        Fail "$path is a binary file of [Num [file size $path]] bytes" BINARY
    }
    set lines [split $data \n]
    set n [LineCount $data]
    if {[llength $specs] == 0} {
        set specs [list 1-$n]
    }
    set max [dict get $opt -n]
    set out {}
    foreach spec $specs {
        set r [Range $spec $n]
        if {[llength $r] == 0} {
            set found [Find $path $data $spec]
            if {[llength $found] == 0} {
                set near {}
                foreach e [Outline $path $data] {
                    if {[string match -nocase *[lindex [split $spec .] end]* [dict get $e name]]} {
                        lappend near "[dict get $e first] [regsub {\s*\{\s*$} [string trim [dict get $e text]] ""]"
                    }
                }
                set msg "no entry $spec in the outline of $path"
                if {[llength $near]} {
                    append msg ". Near names:\n" [join [lrange $near 0 9] \n]
                }
                Fail $msg NONAME
            }
            if {[llength $found] > 1} {
                set l {}
                foreach e $found {
                    lappend l "[dict get $e first]-[dict get $e last] [string trim [dict get $e text]]"
                }
                # Each entry shows, in order: the caller asked for the name.
                if {[llength $found] > 4} {
                    Fail "$spec is [llength $found] entries of $path:\n[join $l \n]" AMBIGUOUS
                }
            }
            set r {}
            foreach e $found {
                lappend r [list [dict get $e first] [dict get $e last]]
            }
        } else {
            set r [list $r]
        }
        foreach pair $r {
            lassign $pair a b
            if {$a > $n} {
                Fail "$path has [Num $n] lines" RANGE
            }
            if {$b - $a + 1 > $max} {
                lappend out [Numbered $lines $a [expr {$a + $max - 1}]]
                lappend out "... [Num [expr {$b - $a + 1 - $max}]] more lines: show $path [expr {$a + $max}]-$b"
            } else {
                lappend out [Numbered $lines $a $b]
            }
        }
    }
    join $out \n
}

# The definitions of NAME in the tree: the entries of the outlines of
# the files that have NAME as a word.
proc ::ztcl::code::def {args} {
    set usage "def NAME ?PATH ...? ?-glob G?"
    set words [Opts $usage {-glob list -show flag} $args]
    if {[llength $words] == 0} {
        Fail $usage USAGE
    }
    set paths [lassign $words name]
    set word [lindex [split $name .] end]
    set re [Pattern $word 0 1 0]
    set out {}
    foreach f [FileList $paths] {
        if {[Lang $f] eq "" || ![GlobMatch [dict get $opt -glob] $f]} {
            continue
        }
        if {[catch {Read $f} data] || [string first $word $data] < 0 || ![regexp -- $re $data] || [Binary $data]} {
            continue
        }
        foreach e [Find $f $data $name] {
            set first [dict get $e first]
            set last [dict get $e last]
            set range [expr {$first == $last ? $first : "$first-$last"}]
            if {[dict get $opt -show]} {
                lappend out "$f:$range" [Numbered [split $data \n] $first $last]
            } else {
                lappend out "$f:$range [string trim [regsub {\s*\{\s*$} [dict get $e text] ""]]"
            }
        }
    }
    if {[llength $out] == 0} {
        return "no definition of $name"
    }
    join $out \n
}

# ----------------------------------------------------------------- edits

# The indexes of each place of OLD in DATA.
proc ::ztcl::code::Places {data old} {
    set at {}
    set i 0
    set len [string length $old]
    while {[set j [string first $old $data $i]] >= 0} {
        lappend at $j
        set i [expr {$j + max(1, $len)}]
    }
    return $at
}

# The message for an OLD that is not in DATA: the lines of the file that
# match OLD with other white space, or the first line of OLD that has no
# match after the lines that match.
proc ::ztcl::code::Miss {path data old} {
    set flines [split $data \n]
    set olines [split [string trim $old \n] \n]
    set want {}
    foreach l $olines {
        lappend want [string trim $l]
    }
    set have {}
    foreach l $flines {
        lappend have [string trim $l]
    }
    set first [lindex $want 0]
    set best 0
    set at -1
    foreach i [lsearch -all -exact $have $first] {
        set k 0
        while {$k < [llength $want] && [lindex $have [expr {$i + $k}]] eq [lindex $want $k]} {
            incr k
        }
        if {$k > $best} {
            set best $k
            set at $i
        }
    }
    if {$at < 0} {
        # No line equals the first line of OLD: look for the longest line
        # of OLD that is in the file.
        foreach l $want {
            if {[string length $l] < 8} {
                continue
            }
            set i [lsearch -exact $have $l]
            if {$i >= 0} {
                return "the text is not in $path. Its line \"$l\" is at line [expr {$i + 1}]:\n[Numbered $flines [expr {max(1, $i - 1)}] [expr {min([llength $flines], $i + 3)}]]"
            }
        }
        return "the text is not in $path, and no line of it is in $path"
    }
    set a [expr {$at + 1}]
    if {$best == [llength $want]} {
        set b [expr {$at + $best}]
        return "the text is not in $path. Lines $a-$b have the text with other white space:\n[Numbered $flines $a $b]"
    }
    set fl [expr {$at + $best + 1}]
    return "the text is not in $path. Its first [expr {$best == 1 ? "line matches" : "$best lines match"}] at line $a, and its line [expr {$best + 1}] differs from line $fl:\n  text: [lindex $olines $best]\n[Numbered $flines $fl [expr {min([llength $flines], $fl + 1)}]]"
}

# Gives the changes of DATA for the pairs of OLD and NEW texts of PAIRS
# as a list of `INDEX LENGTH NEW` items, sorted by index. ALL is true
# for a change of each place of an OLD text.
proc ::ztcl::code::Changes {path data pairs all} {
    set changes {}
    foreach {old new} $pairs {
        if {$old eq ""} {
            Fail "the old text is empty: use insert or write" USAGE
        }
        set at [Places $data $old]
        if {[llength $at] == 0} {
            Fail [Miss $path $data $old] NOMATCH
        }
        if {[llength $at] > 1 && !$all} {
            set ls {}
            foreach i $at {
                lappend ls [LineAt $data $i]
            }
            Fail "the text is at [llength $at] places of $path: lines [join $ls {, }]. Give more text, or use -all." AMBIGUOUS
        }
        foreach i $at {
            lappend changes [list $i [string length $old] $new]
        }
    }
    set changes [lsort -integer -index 0 $changes]
    set end -1
    foreach c $changes {
        if {[lindex $c 0] < $end} {
            Fail "two old texts overlap at line [LineAt $data [lindex $c 0]] of $path" OVERLAP
        }
        set end [expr {[lindex $c 0] + [lindex $c 1]}]
    }
    return $changes
}

# Applies CHANGES to DATA. Sets the variable HUNKS of the caller to the
# list of the changes as `FIRST ADDED REMOVED`, with line numbers of the
# new text, and gives the new text.
proc ::ztcl::code::Apply {data changes} {
    upvar 1 hunks hunks
    set hunks {}
    set out {}
    set pos 0
    set shift 0
    foreach c $changes {
        lassign $c i len new
        append out [string range $data $pos [expr {$i - 1}]]
        set old [string range $data $i [expr {$i + $len - 1}]]
        set first [expr {[LineAt $data $i] + $shift}]
        set removed [LineSpan $data $i $old]
        set added [LineSpan "$out$new[string range $data [expr {$i + $len}] end]" [string length $out] $new]
        lappend hunks [list $first $added $removed]
        set shift [expr {$shift + $added - $removed}]
        append out $new
        set pos [expr {$i + $len}]
    }
    append out [string range $data $pos end]
    return $out
}

# The count of lines that a text of TEXT at index I of DATA touches. A
# text that ends with a line end touches the lines up to that line end.
proc ::ztcl::code::LineSpan {data i text} {
    if {$text eq ""} {
        return 0
    }
    set n [regexp -all \n $text]
    if {[string index $text end] ne "\n"} {
        incr n
    }
    return $n
}

proc ::ztcl::code::Report {path hunks} {
    set out {}
    foreach h $hunks {
        lappend out [Hunk $path {*}$h]
    }
    join $out \n
}

proc ::ztcl::code::replace {args} {
    set usage "replace FILE OLD NEW ?-all?"
    set words [Opts $usage {-all flag} $args]
    if {[llength $words] != 3} {
        Fail $usage USAGE
    }
    lassign $words path old new
    set data [ReadText $path]
    set changes [Changes $path $data [list $old $new] [dict get $opt -all]]
    set data [Apply $data $changes]
    Write $path $data
    Report $path $hunks
}

proc ::ztcl::code::edit {args} {
    set usage "edit FILE {OLD NEW ?OLD NEW ...?}"
    set words [Opts $usage {-all flag} $args]
    if {[llength $words] != 2 || [llength [lindex $words 1]] % 2 != 0 || [llength [lindex $words 1]] == 0} {
        Fail $usage USAGE
    }
    lassign $words path pairs
    set data [ReadText $path]
    set changes [Changes $path $data $pairs [dict get $opt -all]]
    set data [Apply $data $changes]
    Write $path $data
    Report $path $hunks
}

# TEXT as whole lines: with a line end at the end, or empty.
proc ::ztcl::code::AsLines {text} {
    if {$text ne "" && [string index $text end] ne "\n"} {
        append text \n
    }
    return $text
}

# The index of the start of line LINE of DATA, or the length of DATA
# for the line after the last line.
proc ::ztcl::code::LineStart {data line} {
    set i 0
    for {set k 1} {$k < $line} {incr k} {
        set j [string first \n $data $i]
        if {$j < 0} {
            return [string length $data]
        }
        set i [expr {$j + 1}]
    }
    return $i
}

proc ::ztcl::code::lines {args} {
    set usage "lines FILE FIRST LAST TEXT ?-expect OLD?"
    set words [Opts $usage {-expect ""} $args]
    if {[llength $words] != 4} {
        Fail $usage USAGE
    }
    lassign $words path a b text
    set data [ReadText $path]
    set n [LineCount $data]
    if {![string is integer -strict $a] || ![string is integer -strict $b] || $a < 1 || $b < $a - 1 || $b > $n} {
        Fail "bad range $a-$b: $path has [Num $n] lines" RANGE
    }
    set i [LineStart $data $a]
    set j [LineStart $data [expr {$b + 1}]]
    set old [string range $data $i [expr {$j - 1}]]
    set expect [dict get $opt -expect]
    if {$expect ne "" && [string first [string trim $expect] $old] < 0} {
        Fail "lines $a-$b of $path do not have the text of -expect:\n[Numbered [split $data \n] $a $b]" EXPECT
    }
    # The last line of a file with no line end keeps that form.
    set new [AsLines $text]
    if {$j == [string length $data] && [string index $data end] ne "\n" && $old ne ""} {
        set new [string trimright $new \n]
    }
    set data "[string range $data 0 [expr {$i - 1}]]$new[string range $data $j end]"
    Write $path $data
    Hunk $path $a [LineSpan $data $i $new] [expr {$b - $a + 1}]
}

proc ::ztcl::code::insert {args} {
    set usage "insert FILE LINE TEXT"
    set words [Opts $usage {} $args]
    if {[llength $words] != 3} {
        Fail $usage USAGE
    }
    lassign $words path at text
    set data [ReadText $path]
    set n [LineCount $data]
    if {$at eq "end"} {
        set at [expr {$n + 1}]
    }
    if {![string is integer -strict $at] || $at < 1 || $at > $n + 1} {
        Fail "bad line $at: $path has [Num $n] lines" RANGE
    }
    set i [LineStart $data $at]
    set new [AsLines $text]
    if {$i == [string length $data] && $data ne "" && [string index $data end] ne "\n"} {
        set new \n$new
        append data ""
    }
    set data "[string range $data 0 [expr {$i - 1}]]$new[string range $data $i end]"
    Write $path $data
    Hunk $path $at [LineSpan $data $i [string trimleft $new \n]] 0
}

proc ::ztcl::code::write {args} {
    set usage "write FILE TEXT"
    set words [Opts $usage {} $args]
    if {[llength $words] != 2} {
        Fail $usage USAGE
    }
    lassign $words path text
    set had [file exists $path]
    if {$had} {
        set old [Read $path]
        set removed [LineCount $old]
    }
    Write $path $text
    set n [LineCount $text]
    if {!$had} {
        return "$path: new, [Count $n line]"
    }
    return "$path: [Count $n line], was [Num $removed]"
}

proc ::ztcl::code::sub {args} {
    set usage "sub OLD NEW ?PATH ...? ?-re? ?-w? ?-i? ?-glob G? ?-dry?"
    set words [Opts $usage {-re flag -w flag -i flag -glob list -dry flag} $args]
    if {[llength $words] < 2} {
        Fail $usage USAGE
    }
    set paths [lassign $words old new]
    set re [Pattern $old [dict get $opt -re] [dict get $opt -w] [dict get $opt -i]]
    if {[catch {regexp -- $re ""} msg]} {
        Fail "bad pattern: $msg" PATTERN
    }
    # A literal NEW text has no `&` or `\N` of regsub.
    if {![dict get $opt -re]} {
        set new [string map {\\ \\\\ & \\&} $new]
    }
    set lit [expr {![dict get $opt -re] && ![dict get $opt -i]}]
    set out {}
    set total 0
    set nfiles 0
    set writes {}
    foreach f [FileList $paths] {
        if {![GlobMatch [dict get $opt -glob] $f]} {
            continue
        }
        if {[catch {Read $f} data]} {
            continue
        }
        if {$lit ? [string first $old $data] < 0 : ![regexp -- $re $data]} {
            continue
        }
        if {[Binary $data]} {
            continue
        }
        set lines [split $data \n]
        set changed {}
        set count 0
        foreach i [lsearch -all -regexp $lines $re] {
            set l [lindex $lines $i]
            incr count [regsub -all -- $re $l $new l]
            lset lines $i $l
            lappend changed [expr {$i + 1}]
        }
        if {$count == 0} {
            continue
        }
        incr total $count
        incr nfiles
        lappend writes $f [join $lines \n]
        if {[dict get $opt -dry]} {
            lappend out "$f $count"
            foreach i [lrange $changed 0 9] {
                lappend out "  $i: [Excerpt [lindex $lines [expr {$i - 1}]] {.}]"
            }
            if {[llength $changed] > 10} {
                lappend out "  ... [Num [expr {[llength $changed] - 10}]] more lines"
            }
        } else {
            set ls [lrange $changed 0 11]
            lappend out "$f $count: lines [join $ls {, }][expr {[llength $changed] > 12 ? ", ..." : ""}]"
        }
    }
    if {$total == 0} {
        return "no match"
    }
    if {![dict get $opt -dry]} {
        foreach {f data} $writes {
            Write $f $data
        }
    }
    lappend out "[Count $total change] in [Count $nfiles file][expr {[dict get $opt -dry] ? ", no file written: -dry" : ""}]"
    join $out \n
}

# -------------------------------------------------------------------- run

# The lines of the output of a program, with no terminal escapes and
# with only the text after the last CR of each line.
proc ::ztcl::code::CleanOutput {text} {
    regsub -all {\x1b\[[0-9;?]*[A-Za-z]|\x1b\][^\x07]*\x07|\x1b[()][A-Z0-9]} $text "" text
    set out {}
    foreach l [split $text \n] {
        set l [string trimright $l \r]
        set k [string last \r $l]
        if {$k >= 0} {
            set l [string range $l [expr {$k + 1}] end]
        }
        lappend out $l
    }
    while {[llength $out] && [string trim [lindex $out end]] eq ""} {
        set out [lrange $out 0 end-1]
    }
    return $out
}

# The lines of KEEP with each run of equal lines as one line with a
# count.
proc ::ztcl::code::Squeeze {lines} {
    set out {}
    set prev ""
    set count 0
    foreach l [concat $lines [list \x00end]] {
        if {$l eq $prev && $count > 0} {
            incr count
            continue
        }
        if {$count > 1} {
            lappend out "$prev (x$count)"
        } elseif {$count == 1} {
            lappend out $prev
        }
        set prev $l
        set count 1
    }
    return $out
}

proc ::ztcl::code::run {args} {
    set usage "run ?-keep RE? ?-c N? ?-tail N? ?-all? ?-ask QUESTION? ?-cd DIR? COMMAND ?ARG ...?"
    if {![HaveExec]} {
        Fail "run needs the capability exec" CAPABILITY
    }
    # The options end at the first word that is not an option.
    set opts {}
    while {[llength $args] && [string index [lindex $args 0] 0] eq "-"} {
        set w [lindex $args 0]
        if {$w eq "--"} {
            set args [lrange $args 1 end]
            break
        }
        if {$w eq "-all"} {
            lappend opts $w
            set args [lrange $args 1 end]
            continue
        }
        if {$w ni {-keep -c -tail -cd -ask} || [llength $args] < 2} {
            Fail "unknown option \"$w\": $usage" USAGE
        }
        lappend opts $w [lindex $args 1]
        set args [lrange $args 2 end]
    }
    Opts $usage {-keep "" -c 2 -tail "" -all flag -cd "" -ask ""} $opts
    if {[llength $args] == 0} {
        Fail $usage USAGE
    }
    # One word with a space is a shell command line.
    if {[llength $args] == 1 && [regexp {\s} [lindex $args 0]]} {
        set args [list sh -c [lindex $args 0]]
    }
    set here [pwd]
    if {[dict get $opt -cd] ne ""} {
        cd [dict get $opt -cd]
    }
    set t0 [expr {[llength [info commands ::clock]] ? [clock milliseconds] : 0}]
    set code [catch {exec {*}$args 2>@1 << {}} text opts2]
    cd $here
    set status 0
    if {$code} {
        set ec [dict get $opts2 -errorcode]
        if {[lindex $ec 0] eq "CHILDSTATUS"} {
            set status [lindex $ec 2]
            regsub {\n?child process exited abnormally$} $text "" text
        } elseif {[lindex $ec 0] eq "CHILDKILLED"} {
            set status "killed [lindex $ec 2]"
        } else {
            return "error: $text"
        }
    }
    set lines [CleanOutput $text]
    set n [llength $lines]
    set head "exit $status, [Count $n line]"
    if {$t0} {
        append head ", [format %.1f [expr {([clock milliseconds] - $t0) / 1000.0}]]s"
    }
    if {[dict get $opt -all]} {
        return [join [concat [list $head] [Squeeze $lines]] \n]
    }
    # The full output of a long run goes to a log for a later grep or show.
    set log ""
    if {$n > 25 || [dict get $opt -ask] ne ""} {
        set log [SaveLog [join $lines \n]\n]
        append head ", log $log"
    }
    if {[dict get $opt -ask] ne ""} {
        if {$n <= 25} {
            return [join [concat [list $head] $lines] \n]
        }
        set t1 [expr {$t0 ? [clock milliseconds] : 0}]
        if {[catch {set via [lindex [Backend] 0]; Ask [dict get $opt -ask] "Command: $args\nExit status: $status\n\n[join $lines \n]"} answer]} {
            append head "\n(no digest: $answer)"
        } else {
            if {$t0} {
                append head ", $via [format %.1f [expr {([clock milliseconds] - $t1) / 1000.0}]]s"
            }
            return "$head\n$answer"
        }
    }
    set keep [dict get $opt -keep]
    set ctx [dict get $opt -c]
    set tail [dict get $opt -tail]
    if {$tail eq ""} {
        set tail [expr {$status == 0 ? 5 : 20}]
    }
    if {$keep eq "" && $status != 0} {
        set keep {(?i)\m(error|fail(ed|ure)?|panic(ked)?|fatal|exception|traceback|assert(ion)?|expected|segmentation)\M|^FAIL}
    }
    set pick {}
    if {$keep ne ""} {
        foreach i [lsearch -all -regexp $lines $keep] {
            for {set j [expr {max(0, $i - 1)}]} {$j <= min($n - 1, $i + $ctx)} {incr j} {
                dict set pick $j 1
            }
        }
    }
    for {set j [expr {max(0, $n - $tail)}]} {$j < $n} {incr j} {
        dict set pick $j 1
    }
    set out [list $head]
    set last -1
    set shown 0
    foreach j [lsort -integer [dict keys $pick]] {
        if {$shown >= 120} {
            lappend out "... more lines: -all, or -keep RE"
            break
        }
        if {$j > $last + 1} {
            lappend out "  [expr {$last == -1 ? "[Num $j] lines" : "[Num [expr {$j - $last - 1}]] lines"}]"
        }
        lappend out [lindex $lines $j]
        set last $j
        incr shown
    }
    join [Squeeze $out] \n
}

# -------------------------------------------------------------- the logs

# The folder of the logs of `run`: `ztcl-code` in the git folder, which
# git does not track, or in the folder of temporary files.
proc ::ztcl::code::LogDir {} {
    variable logdir
    if {[info exists logdir]} {
        return $logdir
    }
    set dir ""
    if {[HaveExec] && ![catch {exec git rev-parse --git-dir 2>@1} g] && [file isdirectory $g]} {
        set dir [Clean $g/ztcl-code]
    } else {
        set dir /tmp/ztcl-code
    }
    file mkdir $dir
    set logdir $dir
}

# Writes TEXT to the next log of `run` and gives its path. The folder
# keeps the 20 newest logs.
proc ::ztcl::code::SaveLog {text} {
    set dir [LogDir]
    set nums {}
    foreach f [glob -nocomplain -directory $dir run-*.log] {
        if {[regexp {run-(\d+)\.log$} $f -> k]} {
            lappend nums $k
        }
    }
    set nums [lsort -integer $nums]
    set next [expr {[llength $nums] ? [lindex $nums end] + 1 : 1}]
    foreach k [lrange $nums 0 end-19] {
        file delete $dir/run-$k.log
    }
    set path $dir/run-$next.log
    Write $path $text
    return $path
}

# -------------------------------------------------------------- the model

namespace eval ::ztcl::code {
    # The URL of a chat endpoint of a model server, such as llama-server,
    # for the backend `http`. ZTCL_CODE_LLM sets it.
    variable llm_url http://127.0.0.1:8080/v1/chat/completions
    # The model of each backend. ZTCL_CODE_MODEL sets the model of the
    # backend in use. An empty model is the default of the program.
    variable llm_models {claude claude-sonnet-5-5 codex "" http ""}
    # The most characters of text that go to the model: the start and the
    # end of a longer text go, with a mark between them.
    variable llm_chars 240000
    variable llm_system {You read the output of tools for a coding agent and answer its question in few words. The agent pays for each word that you write, so give only the answer. Use only facts that are in the text. Copy file paths, line numbers, test names, error messages, and identifiers exactly. Do not guess a cause or a fix that the text does not show. If the text does not answer the question, write "not in the text". Use a list when there is more than one item. Do not repeat the question, do not quote code that the agent already has, and do not describe what passed unless the agent asks.}
}

proc ::ztcl::code::Env {name} {
    if {[array exists ::env] && [info exists ::env($name)] && $::env($name) ne ""} {
        return $::env($name)
    }
    return ""
}

proc ::ztcl::code::OnPath {prog} {
    expr {[HaveExec] && ![catch {exec sh -c "command -v $prog" 2>@1}]}
}

# The backend of the model and its model: `claude` (claude -p), `codex`
# (codex exec), or `http` (a chat endpoint). ZTCL_CODE_LLM picks `http`,
# and ZTCL_CODE_AGENT picks a backend by name. Otherwise the backend is
# the CLI of the agent that runs the tool: `claude` when CLAUDECODE is
# set or `claude` is on the PATH, then `codex`, then `http`.
proc ::ztcl::code::Backend {} {
    variable llm_url
    variable llm_models
    variable backend
    if {[info exists backend]} {
        return $backend
    }
    if {[Env ZTCL_CODE_LLM] ne ""} {
        set llm_url [Env ZTCL_CODE_LLM]
        set kind http
    } elseif {[Env ZTCL_CODE_AGENT] ne ""} {
        set kind [Env ZTCL_CODE_AGENT]
        if {$kind ni {claude codex http}} {
            Fail "ZTCL_CODE_AGENT must be claude, codex, or http: $kind" LLM
        }
    } elseif {[Env CLAUDECODE] ne "" || [OnPath claude]} {
        set kind claude
    } elseif {[OnPath codex]} {
        set kind codex
    } else {
        set kind http
    }
    set model [dict get $llm_models $kind]
    if {[Env ZTCL_CODE_MODEL] ne ""} {
        set model [Env ZTCL_CODE_MODEL]
    }
    set backend [list $kind $model]
}

# Posts BODY to the http URL and gives the status and the body of the
# reply.
proc ::ztcl::code::Post {url body} {
    if {![regexp {^http://([^/:]+)(?::([0-9]+))?(/.*)?$} $url -> host port path]} {
        Fail "the model URL must be http://HOST:PORT/PATH: $url" LLM
    }
    if {$port eq ""} {
        set port 80
    }
    if {$path eq ""} {
        set path /
    }
    if {[llength [info commands ::socket]] == 0} {
        Fail "the backend http needs the capability socket" CAPABILITY
    }
    if {[catch {socket $host $port} s]} {
        Fail "no model server at $host:$port ($s). Start llama-server, or set ZTCL_CODE_LLM." LLM
    }
    try {
        fconfigure $s -translation binary
        set data [encoding convertto utf-8 $body]
        puts -nonewline $s "POST $path HTTP/1.1\r\nHost: $host\r\nContent-Type: application/json\r\nContent-Length: [string length $data]\r\nConnection: close\r\n\r\n$data"
        flush $s
        if {![regexp {^HTTP/1\.[01] ([0-9]{3})} [gets $s] -> status]} {
            Fail "the model server gave no HTTP status line" LLM
        }
        set length -1
        set chunked 0
        while {[gets $s line] >= 0} {
            set line [string trimright $line \r]
            if {$line eq ""} {
                break
            }
            regexp -nocase {^content-length:\s*([0-9]+)} $line -> length
            if {[regexp -nocase {^transfer-encoding:\s*chunked} $line]} {
                set chunked 1
            }
        }
        if {$chunked} {
            set out ""
            while {1} {
                # The size comes from the network, so it must never be the text
                # of an expression: expr runs a [command] in its text.
                if {![regexp {^\s*([0-9A-Fa-f]{1,8})\s*(?:;.*)?$} [gets $s] -> hex]} {
                    Fail "the model server sent a chunk with no size" LLM
                }
                scan $hex %llx size
                if {$size == 0} {
                    break
                }
                append out [read $s $size]
                gets $s
            }
        } elseif {$length >= 0} {
            set out [read $s $length]
        } else {
            set out [read $s]
        }
        return [list $status [encoding convertfrom utf-8 $out]]
    } finally {
        close $s
    }
}

proc ::ztcl::code::AskHttp {model system user maxtok} {
    variable llm_url
    if {[catch {package require ztcl::json}]} {
        Fail "the backend http needs the module ztcl::json" LLM
    }
    set J ztcl::json
    set msgs [$J array \
        [$J object role [$J string system] content [$J string $system]] \
        [$J object role [$J string user] content [$J string $user]]]
    set fields [list messages $msgs temperature [$J number 0] max_tokens [$J number $maxtok] \
        chat_template_kwargs [$J object enable_thinking [$J bool false]]]
    if {$model ne ""} {
        lappend fields model [$J string $model]
    }
    lassign [Post $llm_url [$J object {*}$fields]] status reply
    if {$status != 200} {
        Fail "the model server gave the status $status: [string range $reply 0 300]" LLM
    }
    if {[catch {$J get $reply choices 0 message content} answer]} {
        Fail "the reply of the model server has no message: [string range $reply 0 300]" LLM
    }
    return $answer
}

# Runs the program of an agent CLI with TEXT on stdin, in a folder with
# no project files, so the program reads no CLAUDE.md or AGENTS.md of
# the tree.
proc ::ztcl::code::AskCli {argv text} {
    if {![HaveExec]} {
        Fail "the backend [lindex $argv 0] needs the capability exec" CAPABILITY
    }
    set here [pwd]
    cd /tmp
    set code [catch {exec {*}$argv << $text 2>@1} out]
    cd $here
    if {$code} {
        Fail "[lindex $argv 0] failed: [string range $out 0 400]" LLM
    }
    return $out
}

# The answer of the model of the backend to QUESTION about TEXT.
proc ::ztcl::code::Ask {question text {words 60}} {
    variable llm_chars
    variable llm_system
    lassign [Backend] kind model
    if {[string length $text] > $llm_chars} {
        set half [expr {$llm_chars / 2}]
        set cut [expr {[string length $text] - 2 * $half}]
        set text "[string range $text 0 [expr {$half - 1}]]\n\[... [Num $cut] characters left out ...\]\n[string range $text end-[expr {$half - 1}] end]"
    }
    set user "<text>\n$text\n</text>\n\nQuestion: $question\nAnswer in $words words or fewer."
    switch -- $kind {
        claude {
            set argv [list claude -p --system-prompt $llm_system --tools "" --strict-mcp-config --no-session-persistence --output-format text]
            if {$model ne ""} {
                lappend argv --model $model
            }
            set answer [AskCli $argv $user]
        }
        codex {
            set out /tmp/ztcl-code-codex-[pid].txt
            set argv [list codex exec --skip-git-repo-check --ephemeral -s read-only -o $out]
            if {$model ne ""} {
                lappend argv -m $model
            }
            lappend argv -
            AskCli $argv "$llm_system\n\n$user"
            set answer [Read $out]
            file delete $out
        }
        http {
            set answer [AskHttp $model $llm_system $user [expr {$words * 4 + 64}]]
        }
    }
    regsub -all {<think>.*?</think>} $answer "" answer
    string trim $answer
}

proc ::ztcl::code::digest {args} {
    set usage "digest ?-q QUESTION? ?-words N? TEXT"
    set words [Opts $usage {-q "" -words 60} $args]
    if {[llength $words] != 1} {
        Fail $usage USAGE
    }
    set q [dict get $opt -q]
    if {$q eq ""} {
        set q "Summarize the text: what ran, what failed, and where."
    }
    Ask $q [lindex $words 0] [dict get $opt -words]
}

# ------------------------------------------------------------------- help

proc ::ztcl::code::help {} {
    return {grep PAT ?PATH..? ?-re -w -i -glob G -c N -n MAX -files?  search; literal unless -re
def NAME ?PATH..?  ?-show?    definitions of NAME (a.b = b inside a)
outline FILE ..   ?-full?     definitions with line ranges
show FILE ?A-B|A+N|A|-N|NAME ..?   lines with numbers
files ?PATH..? ?-glob G?      the files of the tree (git ls-files)
tree ?PATH? ?-depth N?        folders with counts of files
replace FILE OLD NEW ?-all?   change one exact text
edit FILE {OLD NEW ..}        several changes, all or none
lines FILE A B TEXT ?-expect T?   replace lines A-B (TEXT "" deletes)
insert FILE LINE|end TEXT     insert before LINE
write FILE TEXT               make or replace a file
sub OLD NEW ?PATH..? ?-re -w -i -glob G -dry?   change in many files
run ?-keep RE -c N -tail N -all -ask Q -cd DIR? CMD ..  run; short output, log
digest ?-q QUESTION? ?-words N? TEXT   ask a cheap model about TEXT
A change prints FILE:A-B +ADDED -REMOVED. A command error stops the script.}
}

# ----------------------------------------------------------------- script

# Runs TEXT one command at a time at the global level, with the commands
# of the module on the path of the global namespace. Prints the result
# of each command at once, unless the result is empty or the command is
# one of `quiet`: a command of variables, definitions, or control. An
# error stops the script.
# The cost of each command (#2521): one line of `cost.tsv` in the folder
# `ztcl-code` of the shared git folder, with the time, the command, the
# bytes of its output, and its run time in microseconds. The line keeps
# no text of the command or of its output. Outside a git folder, or with
# no `exec`, nothing is written. `./dev ledger tools` reads the file.
proc ::ztcl::code::Cost {word bytes us} {
    variable costfile
    if {![info exists costfile]} {
        set costfile ""
        if {[HaveExec] && ![catch {exec git rev-parse --git-common-dir 2>@1} g] && [file isdirectory $g]} {
            catch {
                file mkdir [file join $g ztcl-code]
                set costfile [file join $g ztcl-code cost.tsv]
            }
        }
    }
    if {$costfile eq "" || ![regexp {^[A-Za-z][A-Za-z0-9_:-]*$} $word]} {
        return
    }
    catch {
        set f [open $costfile a]
        puts $f [join [list [expr {[Now] / 1000000}] $word $bytes $us] \t]
        close $f
    }
}

# The clock in microseconds, or 0 in an interp with no capability clock.
proc ::ztcl::code::Now {} {
    if {[llength [info commands ::clock]]} {
        return [clock microseconds]
    }
    return 0
}

# Runs the command of the words ARGV, prints its result, and notes its cost.
proc ::ztcl::code::one {argv} {
    set t0 [Now]
    set r [uplevel #0 $argv]
    set n 0
    if {$r ne ""} {
        puts $r
        set n [expr {[string length $r] + 1}]
    }
    Cost [lindex $argv 0] $n [expr {[Now] - $t0}]
    return
}

proc ::ztcl::code::script {text} {
    namespace eval :: {namespace path [lsort -unique [concat [namespace path] ::ztcl::code]]}
    set quiet {set unset incr append lappend proc namespace package variable global upvar array dict lassign foreach for while if cd source puts}
    set cmd ""
    foreach line [split $text \n] {
        append cmd $line \n
        if {![info complete $cmd]} {
            continue
        }
        set word ""
        if {[string trim $cmd] ne "" && ![string match "#*" [string trimleft $cmd]]} {
            catch {set word [lindex $cmd 0]}
        }
        set t0 [Now]
        set r [uplevel #0 $cmd]
        set n 0
        if {$r ne "" && $word ni $quiet} {
            puts $r
            set n [expr {[string length $r] + 1}]
        }
        if {$word ni $quiet} {
            Cost $word $n [expr {[Now] - $t0}]
        }
        set cmd ""
    }
    if {[string trim $cmd] ne ""} {
        Fail "the script has an open brace, quote, or bracket" USAGE
    }
    return
}

package provide ztcl::code 0.1
