# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Runs the examples of the reference pages of the modules.
#
#   zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/docs/doc-examples.tcl RUNNER ?--exec-env NAME=value ...? ?--jobs N? ?--shard I/N? ?--reference? ?--pages? docs/modules/NAME.md ...
#
# --jobs N runs N parts at the same time, each in its own process. 0 is
# one part for each core.
#
# --shard I/N runs part I of N (I from 0): the units are the entries of
# the command reference, the lessons, and the examples of the pages, in
# their order, and part I runs each unit whose number modulo N is I. The
# N parts together run each unit once, so CI runs them on more than one
# machine.
#
# On Windows, a program of exec gets only the variables of --exec-env,
# and an example with a socket or a temporary file needs SystemRoot,
# TEMP, and TMP. Give them two times: to the `ztcl` program of this tool
# (`ztcl --exec-env SystemRoot=C:Windows ...`), for the examples that
# this tool starts, and after RUNNER, for the examples that
# tools/refdoc.tcl starts.
#
# The blocks of `<!-- session -->` of a page run in order, as one
# script: each block gets the procs and the variables of the session
# blocks before it, and `<!-- session: SETUP -->` runs the line SETUP
# before its block. The ```text block after a session block is the
# output of that block alone. The site does the same in the page
# (docs/site/live.js).
#
# An example is a ```tcl block that follows a line `<!-- run -->` or
# `<!-- run: FLAGS -->`. The script runs each example in its own runner
# process, with the FLAGS before the script, in a new empty folder. When
# a ```text block follows the example, the output of the run must equal
# that block. The script exits with 1 when an example fails or its
# output differs. The flag `native` goes to no runner:
# `<!-- run: native -->` marks an example that needs a command of the
# native build, such as `coroutine`, so the page shows it as plain code.
#
# A lesson of the Learn course (docs/learn/NN-slug.md) runs as one
# script: its checkpoint, then each code box (`<!-- define -->`) and each
# Run link in the order of the page. A Run link is
# [`command`](run: "result"). The result of the command must equal the
# title of the link, or the message of its error when the title starts
# with "error: ". A step that expects "error: compute limit reached" runs
# alone after the checkpoint, with the compute limit of the shell of the
# site. A Run link with no title must not fail. `--reference` also runs
# the examples of each entry of the command reference
# (tools/docs/reference.tcl). The files of the page (`<!-- file: NAME -->`)
# are in the folder of the run. `<!-- checkpoint: FLAGS -->` gives FLAGS
# to the `ztcl` program, for a lesson that needs a capability.
#
# `--pages` adds each page of docs/ that has a mark of this tool, and
# each lesson, so a page with a new example needs no list. The pages of
# docs/dev/ are for the authors of ztcl and stay out.
#
# A ```console block that follows a line `<!-- console -->` or
# `<!-- console: WORDS -->` shows commands and their output. A line that
# starts with "$ " is a command, and the lines below it are its output,
# with stderr. The commands run in order, in one new folder: `ztcl ...`,
# `./PROGRAM ...`, and `cat FILE`, which writes the lines below it as
# FILE. Two spaces and `#` start a note of the page. A word of WORDS is
# the name of a script, such as `sum.tcl`: the last ```tcl block above
# the console block is that file. Or it is `NAME=`, such as `mem=`: the
# number after it differs from host to host, so each number is right.
# A line `...` of the output stands for any lines, or for none.
#
# The capability exec starts RUNNER. The parts of a page are found with
# string searches: a Tcl regular expression with a greedy and a
# non-greedy part has one preference for the whole expression, so the
# patterns of the Python form of this tool do not carry over.

source [file join [file dirname [file dirname [file normalize [info script]]]] docs reference.tcl]

namespace eval docex {
    variable root $::reference::root
    # The count of the folders and the files of this run.
    variable serial 0
}

proc docex::writefile {path text} {
    file mkdir [file dirname $path]
    set f [open $path w]
    fconfigure $f -encoding utf-8 -translation lf
    puts -nonewline $f $text
    close $f
}

# A new path in .zig-cache for a script, a folder, or an error file.
proc docex::temp {suffix} {
    variable root
    variable serial
    return [file join $root .zig-cache "doc-examples-[pid]-[incr serial]$suffix"]
}

# The 1-based line of the character at index `at`.
proc docex::line_of {text at} {
    return [expr {[regexp -all \n [string range $text 0 $at-1]] + 1}]
}

# True when `text` has `literal` at index `at`.
proc docex::has {text at literal} {
    return [expr {[string range $text $at [expr {$at + [string length $literal] - 1}]] eq $literal}]
}

# A code block that starts at `at` with "```" and a word of letters,
# digits, and `_`, and ends at the first "```\n". With `lang`, the word
# must be that text. Gives the body and the index after the block, or an
# empty list.
proc docex::fence {text at {lang ""}} {
    if {![has $text $at "```"]} { return {} }
    set nl [string first \n $text $at]
    if {$nl < 0} { return {} }
    set word [string range $text $at+3 $nl-1]
    if {$lang ne "" ? $word ne $lang : ![regexp {^\w*$} $word]} { return {} }
    set end [string first "```\n" $text $nl+1]
    if {$end < 0} { return {} }
    return [list [string range $text $nl+1 $end-1] [expr {$end + 4}]]
}

# A comment `<!-- NAME -->` or `<!-- NAME: FLAGS -->` at `at`, then a
# newline. The flags have no `>`. Gives the flags (or the text `-none-`
# with no flags) and the index after the newline, or an empty list.
proc docex::comment {text at name} {
    set head "<!-- $name"
    if {![has $text $at $head]} { return {} }
    set i [expr {$at + [string length $head]}]
    if {[has $text $i " -->\n"]} { return [list -none- [expr {$i + 5}]] }
    if {![has $text $i ": "]} { return {} }
    set end [string first " -->\n" $text $i+2]
    if {$end < 0} { return {} }
    set flags [string range $text $i+2 $end-1]
    if {[string first > $flags] >= 0} { return {} }
    return [list $flags [expr {$end + 5}]]
}

# Writes the files of a page (`<!-- file: NAME -->`) in the folder.
proc docex::files {cwd text} {
    set pos 0
    while {[set at [string first "<!-- file: " $text $pos]] >= 0} {
        set pos [expr {$at + 1}]
        set end [string first " -->\n" $text $at]
        if {$end < 0} continue
        set name [string range $text $at+11 $end-1]
        if {![regexp {^\S+$} $name]} continue
        set block [fence $text [expr {$end + 5}]]
        if {![llength $block]} continue
        writefile [file join $cwd $name] [lindex $block 0]
        set pos [lindex $block 1]
    }
}

# A Tcl word in double quotes with the same text.
proc docex::tcl_string {text} {
    return "\"[string map [list \\ \\\\ \" \\\" \$ \\\$ \[ \\\[ \] \\\] \n \\n] $text]\""
}

# The text of a string as Python shows it, for the messages of a failure.
proc docex::repr {text} {
    set q '
    if {[string first ' $text] >= 0 && [string first \" $text] < 0} { set q \" }
    set out ""
    foreach c [split $text ""] {
        scan $c %c code
        if {$c eq "\\"} {
            append out \\\\
        } elseif {$c eq $q} {
            append out \\$q
        } elseif {$c eq "\n"} {
            append out \\n
        } elseif {$c eq "\r"} {
            append out \\r
        } elseif {$c eq "\t"} {
            append out \\t
        } elseif {$code < 32 || $code == 127} {
            append out [format \\x%02x $code]
        } else {
            append out $c
        }
    }
    return $q$out$q
}

# Runs the `ztcl` program with the flags and the script in the folder `cwd`.
# Gives a dict of `code`, `stdout`, and `stderr`. With no script, the
# flags are the whole command. With `join`, stdout has both texts.
proc docex::run {runner flags script cwd {join 0}} {
    # The pages show the paths of a root with the POSIX rules, such as
    # /docs, so a root on Windows uses those rules too.
    if {$::tcl_platform(platform) eq "windows" && "--root" in $flags && "--root-paths" ni $flags} {
        lappend flags --root-paths posix
    }
    set errfile [temp .err]
    set here [pwd]
    cd $cwd
    if {$script ne ""} { lappend flags $script }
    set to [expr {$join ? "2>@1" : [list 2> $errfile]}]
    set failed [catch {exec -keepnewline $runner {*}$flags {*}$to} out opts]
    cd $here
    # The runner writes UTF-8, and exec reads in the system encoding,
    # which follows the locale: iso8859-1 with no LANG.
    if {[encoding system] ne "utf-8"} {
        set out [encoding convertfrom utf-8 [encoding convertto [encoding system] $out]]
    }
    set err ""
    if {[file exists $errfile]} {
        set err [reference::readfile $errfile]
        file delete $errfile
    }
    set code 0
    if {$failed} {
        set code [lindex [dict get $opts -errorcode] 2]
        if {$code eq ""} {
            set code 1
            if {$err eq ""} { set err $out }
        }
        # exec adds this line to the output of a child that failed.
        regsub {child process exited abnormally\n?$} $out {} out
    }
    return [dict create code $code stdout [string map [list \r\n \n] $out] stderr [string map [list \r\n \n] $err]]
}

# Runs a script text in a new folder with the files of the page.
proc docex::run_text {runner flags script_text page_text {extra {}}} {
    set script [temp .tcl]
    writefile $script $script_text
    set cwd [temp .d]
    file mkdir $cwd
    if {$page_text ne ""} { files $cwd $page_text }
    set r [run $runner [concat $flags $extra] $script $cwd]
    file delete -force $cwd
    file delete $script
    return $r
}

# Runs the session blocks of a page (`<!-- session -->` or
# `<!-- session: SETUP -->`) in order, as one script that grows by one
# block at each step: the setup line, then the block. The output of a
# block is the output of its step less the output of the step before.
# Gives {count fail}.
proc docex::session {runner page text} {
    set count 0
    set fail 0
    set prefix ""
    set before ""
    set pos 0
    while {[set at [string first "<!-- session" $text $pos]] >= 0} {
        set pos [expr {$at + 1}]
        set c [comment $text $at session]
        if {![llength $c]} continue
        set block [fence $text [lindex $c 1] tcl]
        if {![llength $block]} continue
        lassign $block body next
        set has_want 0
        set want ""
        foreach skip {0 1} {
            if {$skip && ![has $text $next \n]} break
            set t [fence $text [expr {$next + $skip}] text]
            if {[llength $t]} {
                set has_want 1
                set want [lindex $t 0]
                set next [lindex $t 1]
                break
            }
        }
        set pos $next
        incr count
        set line [line_of $text $at]
        set setup [expr {[lindex $c 0] eq "-none-" ? "" : "[lindex $c 0]\n"}]
        set script $prefix$setup$body
        set r [run_text $runner {} $script $text]
        set out [dict get $r stdout]
        if {[dict get $r code] != 0} {
            puts "FAIL $page:$line: session: exit [dict get $r code]: [string trim [dict get $r stderr]] [string trim $out]"
            return [list $count 1]
        }
        if {[string range $out 0 [string length $before]-1] ne $before} {
            puts "FAIL $page:$line: session: the output of the blocks before it changed"
            return [list $count 1]
        }
        set mine [string range $out [string length $before] end]
        if {$has_want && $mine ne $want} {
            puts "FAIL $page:$line: session: output\n${mine}want\n$want"
            set fail 1
        }
        set prefix $script
        set before $out
    }
    return [list $count $fail]
}

# True when the lines `got` are the lines `want`, where a line `...` of
# `want` stands for any lines, or for none.
proc docex::same {got want} {
    set i 0
    foreach w $want {
        if {$w eq "..."} {
            set rest [lrange $want $i+1 end]
            for {set k $i} {$k <= [llength $got]} {incr k} {
                if {[same [lrange $got $k end] $rest]} { return 1 }
            }
            return 0
        }
        if {$i >= [llength $got] || [lindex $got $i] ne $w} { return 0 }
        incr i
    }
    return [expr {$i == [llength $got]}]
}

# Runs a ```console block with the words of its mark. `above` is the
# text of the page before the block. Gives the text of the failure, or
# an empty text.
proc docex::console {runner words body above} {
    set cwd [temp .d]
    file mkdir $cwd
    set any {}
    foreach w $words {
        if {[string index $w end] eq "="} {
            lappend any $w
            continue
        }
        set at [string last "\n```tcl\n" $above]
        if {$at < 0} { file delete -force $cwd; return "no tcl block above for $w" }
        writefile [file join $cwd $w] [lindex [fence $above [expr {$at + 1}] tcl] 0]
    }
    set fail ""
    foreach part [lrange [split [string map [list "\n$ " \x1f] "\n$body"] \x1f] 1 end] {
        set nl [string first \n $part]
        if {$nl < 0} { set nl [string length $part] }
        set command [string range $part 0 $nl-1]
        set want [string trimright [string range $part $nl+1 end] \n]
        regsub {\s\s+#.*$} $command {} words
        set args [lassign [regexp -all -inline {\S+} $words] program]
        if {$program eq "cat" && [llength $args] == 1} {
            writefile [file join $cwd [lindex $args 0]] $want\n
            continue
        }
        if {$program eq "ztcl"} {
            set program $runner
        } elseif {[string range $program 0 1] eq "./"} {
            set program [file join $cwd [string range $program 2 end]]
        } else {
            set fail "cannot run \"$command\""
            break
        }
        set r [run $program $args {} $cwd 1]
        set got [string trimright [dict get $r stdout] \n]
        foreach w $any {
            foreach v {got want} { set $v [regsub -all "\\m$w\\d+" [set $v] "${w}N"] }
        }
        if {![same [split $got \n] [split $want \n]]} {
            set fail "$ $command\n$got\nwant\n$want"
            break
        }
    }
    file delete -force $cwd
    return $fail
}

# The pages of docs/ with a mark, and the lessons.
proc docex::marked {{dir docs}} {
    variable root
    set out {}
    foreach path [lsort [glob -nocomplain -directory [file join $root $dir] *]] {
        set name $dir/[file tail $path]
        if {[file isdirectory $path]} {
            if {$name ne "docs/dev"} { lappend out {*}[marked $name] }
        } elseif {[file extension $name] eq ".md"} {
            if {$dir eq "docs/learn" || [regexp -line {^<!-- (run|session|console|checkpoint)( -->|: )} [reference::readfile $path]]} {
                lappend out $name
            }
        }
    }
    return $out
}

# The steps of a page in order: a list of {start code} for a code box
# (`<!-- define -->`), and {start command} or {start command title} for
# a Run link.
proc docex::steps {text} {
    set out {}
    set pos 0
    set define "<!-- define -->\n"
    while 1 {
        set a [string first $define $text $pos]
        set b [string first "\[`" $text $pos]
        if {$a < 0 && $b < 0} break
        if {$b < 0 || ($a >= 0 && $a < $b)} {
            set block [fence $text [expr {$a + [string length $define]}] tcl]
            if {![llength $block]} { set pos [expr {$a + 1}]; continue }
            lappend out [list $a [lindex $block 0]]
            set pos [lindex $block 1]
            continue
        }
        set pos [expr {$b + 1}]
        set tick [string first ` $text $b+2]
        if {$tick < 0 || $tick == $b + 2} continue
        set cmd [string range $text $b+2 $tick-1]
        if {![has $text $tick "`\](run:"]} continue
        set i [expr {$tick + 7}]
        if {[has $text $i ")"]} {
            lappend out [list $b $cmd]
            set pos [expr {$i + 1}]
            continue
        }
        if {![has $text $i " \""]} continue
        # The title: each character that is no `"` and no backslash, or a
        # backslash and one character.
        set j [expr {$i + 2}]
        set n [string length $text]
        set title ""
        while {$j < $n} {
            set c [string index $text $j]
            if {$c eq "\""} break
            if {$c eq "\\"} {
                if {$j + 1 >= $n} break
                append title [string index $text $j+1]
                incr j 2
                continue
            }
            append title $c
            incr j
        }
        if {![has $text $j "\")"]} continue
        lappend out [list $b $cmd $title]
        set pos [expr {$j + 2}]
    }
    return $out
}

# Runs the steps of a lesson. Gives the count of steps and 1 on a failure.
proc docex::lesson {runner page text} {
    set head ""
    set flags {}
    set pos 0
    while {[set at [string first "<!-- checkpoint" $text $pos]] >= 0} {
        set pos [expr {$at + 1}]
        set c [comment $text $at checkpoint]
        if {![llength $c]} continue
        set block [fence $text [lindex $c 1] tcl]
        if {![llength $block]} continue
        set head [lindex $block 0]
        if {[lindex $c 0] ne "-none-"} { set flags [regexp -all -inline {\S+} [lindex $c 0]] }
        break
    }
    set script [list $head]
    set steps {}
    set limited {}
    foreach s [steps $text] {
        set line [line_of $text [lindex $s 0]]
        set cmd [lindex $s 1]
        if {[llength $s] > 2 && [lindex $s 2] eq "error: compute limit reached"} {
            # The limit stops the whole script, so this step runs alone,
            # after the checkpoint, with the compute limit of the shell.
            lappend limited [list $line $cmd]
            continue
        }
        lappend steps [list $line {*}[lrange $s 1 end]]
        lappend script "set ::__s [tcl_string $cmd]\nset ::__c \[catch {uplevel #0 \$::__s} ::__v\]\nputs -nonewline \"\\x1f\$::__c\\x1f\$::__v\\x1e\"\n"
    }
    set r [run_text $runner $flags [join $script \n] $text]
    # The results: each `\x1f CODE \x1f VALUE \x1e` of the output.
    set got {}
    set out [dict get $r stdout]
    set pos 0
    while {[set a [string first \x1f $out $pos]] >= 0} {
        set pos [expr {$a + 1}]
        set b [string first \x1f $out $a+1]
        if {$b < 0} break
        set code [string range $out $a+1 $b-1]
        if {![regexp {^\d+$} $code]} continue
        set e [string first \x1e $out $b+1]
        if {$e < 0} break
        lappend got [list $code [string range $out $b+1 $e-1]]
        set pos [expr {$e + 1}]
    }
    if {[dict get $r code] != 0 || [llength $got] != [llength $steps]} {
        puts "FAIL $page: exit [dict get $r code], [llength $got] of [llength $steps] steps ran: [string trim [dict get $r stderr]]"
        return [list [llength $steps] 1]
    }
    set fail 0
    foreach l $limited {
        lassign $l line cmd
        set r [run_text $runner $flags "$head\n$cmd\n" "" {--compute 10000000}]
        if {[string first "compute limit reached" "[dict get $r stderr][dict get $r stdout]"] < 0} {
            puts "FAIL $page:$line: [repr $cmd] did not stop at the compute limit: [string trim [dict get $r stderr]]"
            set fail 1
        }
    }
    foreach s $steps g $got {
        lassign $g code value
        set line [lindex $s 0]
        set cmd [lindex $s 1]
        set has_want [expr {[llength $s] > 2}]
        set want [lindex $s 2]
        if {$has_want && [string range $want 0 6] eq "error: "} {
            set ok [expr {$code eq "1" && $value eq [string range $want 7 end]}]
        } else {
            set ok [expr {$code eq "0" && (!$has_want || $value eq $want)}]
        }
        if {!$ok} {
            puts "FAIL $page:$line: [repr $cmd] gave [expr {$code eq "1" ? "an error" : "the result"}] [repr $value], want [expr {$has_want ? [repr $want] : "None"}]"
            set fail 1
        }
    }
    return [list [expr {[llength $steps] + [llength $limited]}] $fail]
}

# Runs the examples of each entry of the command reference, one script
# for each entry, with the flags of the entry. tools/refdoc.tcl runs the
# examples of an entry in the Tcl format.
# 1 when the next unit belongs to this shard (--shard I/N).
proc docex::mine {} {
    variable shard
    variable unit
    set m [expr {$unit % [lindex $shard 1] == [lindex $shard 0]}]
    incr unit
    return $m
}

proc docex::reference {runner} {
    set count 0
    set fail 0
    # The entries in the Tcl format. One refdoc.tcl runs them all: each
    # start of refdoc.tcl loads each file of docs/reference/.
    set names {}
    foreach e [reference::parse] {
        if {![mine]} continue
        if {[dict exists $e format] && [dict get $e format] == 2} {
            lappend names [dict get $e name]
            continue
        }
        if {[dict exists $e cap] && ![dict exists $e flags]} continue
        set text [reference::markdown $e 1]
        set flags {}
        if {[dict exists $e flags] && [dict get $e flags] ne ""} { lappend flags [dict get $e flags] }
        if {[dict exists $e tcl]} { lappend flags "--tcl [dict get $e tcl]" }
        if {[llength $flags]} { set text "<!-- checkpoint: [join $flags " "] -->\n```tcl\n```\n$text" }
        lassign [lesson $runner "[dict get $e file]:[dict get $e line] [dict get $e name]" $text] n bad
        incr count $n
        if {$bad} { set fail 1 }
    }
    if {[llength $names]} {
        lassign [reference::refdoc check $runner {*}$names] code out
        set out [string map [list \r\n \n] $out]
        # refdoc.tcl prints the failures at its end, before the count.
        set at [expr {[string range $out 0 4] eq "FAIL " ? 0 : [string first "\nFAIL " $out] + 1}]
        set shown [expr {[string range $out $at $at+4] eq "FAIL "}]
        if {$shown} {
            puts [string trimright [regsub -line {^\d+ examples and errors.*$} [string range $out $at end] {}]]
        }
        if {[regexp -line {^(\d+) examples and errors} $out -> n]} {
            incr count $n
        } else {
            set code 1
        }
        if {$code != 0} {
            set fail 1
            if {!$shown} { puts "FAIL docs/reference: refdoc.tcl check: [string range $out end-2000 end]" }
        }
    }
    return [list $count $fail]
}

# Runs the parts of the arguments `rest` in `jobs` processes at the same
# time, and joins their reports. Gives 1 when a part fails.
proc docex::parallel {jobs runner rest} {
    lassign {0 1} si sn
    if {[lindex $rest 0] eq "--shard"} {
        if {![regexp {^(\d+)/(\d+)$} [lindex $rest 1] -> si sn] || $sn < 1 || $si >= $sn} {
            puts "bad shard \"[lindex $rest 1]\": should be I/N with 0 <= I < N"
            return 2
        }
        set rest [lrange $rest 2 end]
    }
    set env_flags {}
    foreach pair $::reference::exec_env { lappend env_flags --exec-env $pair }
    set pipes {}
    for {set k 0} {$k < $jobs} {incr k} {
        # Part SI of SN is the parts SI, SI + SN, ... of SN * JOBS.
        set part [expr {$si + $k * $sn}]/[expr {$sn * $jobs}]
        set cmd [list [reference::runner] --allow file,channels,exec {*}$env_flags --tclsh [file normalize [info script]] $runner {*}$env_flags --shard $part {*}$rest 2>@1]
        set ch [open |$cmd r]
        fconfigure $ch -encoding utf-8
        lappend pipes $part $ch
    }
    set count 0
    set fail 0
    foreach {part ch} $pipes {
        set out [string trimright [read $ch]]
        set failed [catch {close $ch}]
        set lines [split $out \n]
        if {[regexp {^(\d+) examples, } [lindex $lines end] -> n]} {
            incr count $n
            set lines [lrange $lines 0 end-1]
        } else {
            puts "FAIL part $part gave no count"
            set failed 1
        }
        if {[llength $lines]} { puts [join $lines \n] }
        if {$failed} { set fail 1 }
    }
    puts "$count examples, [expr {$fail ? "a failure" : "all pass"}]"
    return $fail
}

proc docex::main {argv} {
    variable root
    if {[llength $argv] < 1} {
        puts "usage: ztcl --allow file,channels,exec --tclsh tools/docs/doc-examples.tcl RUNNER ?--exec-env NAME=value ...? ?--jobs N? ?--shard I/N? ?--reference? ?--pages? PAGE ..."
        return 2
    }
    set runner [file normalize [lindex $argv 0]]
    # On Windows the program has the extension .exe.
    if {[file isfile $runner.exe]} { set runner $runner.exe }
    set pages [lrange $argv 1 end]
    # --exec-env NAME=value: a variable for the programs that
    # tools/refdoc.tcl starts for the entries in the Tcl format.
    while {[lindex $pages 0] eq "--exec-env" && [llength $pages] > 1} {
        lappend ::reference::exec_env [lindex $pages 1]
        set pages [lrange $pages 2 end]
    }
    if {[lindex $pages 0] eq "--jobs"} {
        set jobs [lindex $pages 1]
        if {![regexp {^\d+$} $jobs]} {
            puts "bad job count \"$jobs\": should be 0 or more"
            return 2
        }
        if {$jobs == 0 && [catch {exec nproc} jobs] && [catch {exec sysctl -n hw.ncpu} jobs]} { set jobs 4 }
        set pages [lrange $pages 2 end]
        if {$jobs > 1} { return [parallel $jobs $runner $pages] }
    }
    variable shard {0 1}
    variable unit 0
    if {[lindex $pages 0] eq "--shard"} {
        if {![regexp {^(\d+)/(\d+)$} [lindex $pages 1] -> si sn] || $sn < 1 || $si >= $sn} {
            puts "bad shard \"[lindex $pages 1]\": should be I/N with 0 <= I < N"
            return 2
        }
        set shard [list $si $sn]
        set pages [lrange $pages 2 end]
    }
    set fail 0
    set count 0
    set i [lsearch -exact $pages --reference]
    if {$i >= 0} {
        set pages [lreplace $pages $i $i]
        lassign [reference $runner] count fail
    }
    set i [lsearch -exact $pages --pages]
    if {$i >= 0} { set pages [lsort -unique [concat [lreplace $pages $i $i] [marked]]] }
    foreach page $pages {
        set text [string map [list \r\n \n] [reference::readfile $page]]
        if {([string first "<!-- checkpoint" $text] >= 0 || [string first "/learn/" $page] >= 0) && [mine]} {
            lassign [lesson $runner $page $text] n bad
            incr count $n
            if {$bad} { set fail 1 }
        }
        set pos 0
        while {[set at [string first "<!-- run" $text $pos]] >= 0} {
            set pos [expr {$at + 1}]
            set c [comment $text $at run]
            if {![llength $c]} continue
            set block [fence $text [lindex $c 1] tcl]
            if {![llength $block]} continue
            lassign $block body next
            # A ```text block after the example, with one empty line
            # between them at most, is the output.
            set has_want 0
            set want ""
            foreach skip {0 1} {
                if {$skip && ![has $text $next \n]} break
                set t [fence $text [expr {$next + $skip}] text]
                if {[llength $t]} {
                    set has_want 1
                    set want [lindex $t 0]
                    set next [lindex $t 1]
                    break
                }
            }
            set pos $next
            if {![mine]} continue
            incr count
            set line [line_of $text $at]
            set given [expr {[lindex $c 0] ne "-none-"}]
            set flags {}
            if {$given} {
                foreach f [regexp -all -inline {\S+} [lindex $c 0]] {
                    if {$f ne "native"} { lappend flags $f }
                }
            }
            set script [temp .tcl]
            writefile $script $body
            set cwd [temp .d]
            file mkdir $cwd
            files $cwd $text
            # An example of ztcl::typeset or ztcl::pdf gets the fonts that
            # it names and the files of its folder, as the page gives
            # them to it (docs/site/live.js).
            if {(!$given || [lindex $c 0] eq "") && [regexp {ztcl::(typeset|pdf)} $body]} {
                foreach font [lsort -unique [regexp -all -inline {book/fonts/[\w.-]+\.ttf} $body]] {
                    set dest [file join $cwd $font]
                    file mkdir [file dirname $dest]
                    file copy -force [file join $root $font] $dest
                }
                set flags [list --allow channels,file --root $cwd]
            }
            set r [run $runner $flags $script $cwd]
            file delete -force $cwd
            file delete $script
            if {[dict get $r code] != 0} {
                puts "FAIL $page:$line: exit [dict get $r code]: [string trim [dict get $r stderr]]"
                set fail 1
            } elseif {$has_want && [dict get $r stdout] ne $want} {
                puts "FAIL $page:$line: output\n[dict get $r stdout]want\n$want"
                set fail 1
            }
        }
    }
    foreach page $pages {
        set text [string map [list \r\n \n] [reference::readfile $page]]
        set pos 0
        while {[set at [string first "<!-- console" $text $pos]] >= 0} {
            set pos [expr {$at + 1}]
            set c [comment $text $at console]
            if {![llength $c]} continue
            set block [fence $text [lindex $c 1] console]
            if {![llength $block] || ![mine]} continue
            incr count
            set words [expr {[lindex $c 0] eq "-none-" ? {} : [regexp -all -inline {\S+} [lindex $c 0]]}]
            set bad [console $runner $words [lindex $block 0] [string range $text 0 $at-1]]
            if {$bad ne ""} {
                puts "FAIL $page:[line_of $text $at]: $bad"
                set fail 1
            }
        }
        if {[string first "<!-- session" $text] < 0 || ![mine]} continue
        lassign [session $runner $page $text] n bad
        incr count $n
        if {$bad} { set fail 1 }
    }
    puts "$count examples, [expr {$fail ? "a failure" : "all pass"}]"
    return $fail
}

exit [docex::main $argv]
