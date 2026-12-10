# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The nightly counts of the Tcl suites, for the job compat-nightly of
# .github/workflows/bench-nightly.yml.
#
#   zig-out/bin/ztcl --allow file,channels,exec,clock --tclsh tools/suite/compat-nightly.tcl collect --out FILE TAG:MODE:FILES.tsv ...
#   zig-out/bin/ztcl --allow file,channels,exec,clock --tclsh tools/suite/compat-nightly.tcl compare --dir DIR --out FILE
#   zig-out/bin/ztcl --allow file,channels --tclsh tools/suite/compat-nightly.tcl selftest
#
# The tool runs in tclsh 8.6 too, for the jobs of CI that have no ztcl.
#
# `collect` reads the `-o` files of tools/suite.sh, one for each Tcl tag
# and mode (interp or jit), and writes one TSV file for the night: lines
# of `# key value`, then `tag<TAB>mode<TAB>file<TAB>pass<TAB>fail<TAB>skip`,
# with a line of the file `TOTAL` for each tag and mode.
#
# `compare` reads the files of DIR in the order of their names and
# writes the body of the issue to FILE when the last night passes fewer
# tests than the night before in a file of a tag and a mode that both
# nights ran. The counts do not depend on the machine, so one night is
# enough. It prints the count of such files; FILE is empty when it is 0.

set root [file dirname [file dirname [file dirname [file normalize [info script]]]]]

# The value of KEY in the dict D, or DEFAULT (dict getdef is Tcl 9).
proc getdef {d key default} {
    if {[dict exists $d $key]} {return [dict get $d $key]}
    return $default
}

proc die {msg} {
    puts stderr $msg
    exit 1
}

proc readlines {path} {
    set f [open $path]
    set data [read $f]
    close $f
    return [split $data \n]
}

proc writefile {path text} {
    set f [open $path w]
    puts -nonewline $f $text
    close $f
}

# The pass, fail, and skip counts of each file of a `-o` file, as a dict.
proc read_suite {path} {
    set out {}
    foreach line [readlines $path] {
        set parts [split $line \t]
        if {[llength $parts] >= 4 && [lindex $parts 1] ne "skipped" && [string is digit -strict [lindex $parts 1]]} {
            dict set out [lindex $parts 0] [list [scan [lindex $parts 1] %d] [scan [lindex $parts 2] %d] [scan [lindex $parts 3] %d]]
        }
    }
    return $out
}

proc collect {out files} {
    global root
    set rows {}
    foreach spec $files {
        set i [string first : $spec]
        set j [string first : $spec $i+1]
        set tag [string range $spec 0 $i-1]
        set mode [string range $spec $i+1 $j-1]
        set path [string range $spec $j+1 end]
        set counts [read_suite $path]
        set tot {0 0 0}
        foreach name [lsort -ascii [dict keys $counts]] {
            lassign [dict get $counts $name] p f s
            lappend rows [list $tag $mode $name $p $f $s]
            set tot [list [expr {[lindex $tot 0] + $p}] [expr {[lindex $tot 1] + $f}] [expr {[lindex $tot 2] + $s}]]
        }
        lappend rows [list $tag $mode TOTAL {*}$tot]
    }
    catch {exec git -C $root rev-parse HEAD} commit
    set text "# commit [string trim $commit]\n"
    append text "# date [clock format [clock seconds] -format %Y-%m-%dT%H:%M:%SZ -timezone UTC]\n"
    foreach r $rows {append text [join $r \t]\n}
    writefile $out $text
    foreach r $rows {
        if {[lindex $r 2] eq "TOTAL"} {
            puts "[lindex $r 0] [lindex $r 1]: pass [lindex $r 3] fail [lindex $r 4] skip [lindex $r 5]"
        }
    }
}

# The head dict and the counts dict {tag\tmode\tname {p f s}} of a night.
proc read_night {path} {
    set head {}
    set vals {}
    foreach line [readlines $path] {
        if {[string match "# *" $line]} {
            set rest [string range $line 2 end]
            set i [string first " " $rest]
            if {$i < 0} {dict set head $rest ""} else {dict set head [string range $rest 0 $i-1] [string range $rest $i+1 end]}
        } elseif {$line ne ""} {
            lassign [split $line \t] tag mode name p f s
            dict set vals "$tag\t$mode\t$name" [list [scan $p %d] [scan $f %d] [scan $s %d]]
        }
    }
    return [list $head $vals]
}

# The keys whose pass count fell, as {key before now}. A key of BEFORE
# that AFTER lacks, in a tag and a mode that AFTER ran, counts as 0.
proc drops {before after} {
    set ran {}
    dict for {k v} $after {
        lassign [split $k \t] t m
        dict set ran "$t\t$m" 1
    }
    set out {}
    foreach key [lsort -ascii [dict keys $before]] {
        lassign [split $key \t] t m
        if {![dict exists $ran "$t\t$m"]} continue
        set p [lindex [dict get $before $key] 0]
        set q [expr {[dict exists $after $key] ? [lindex [dict get $after $key] 0] : 0}]
        if {$q < $p} {lappend out [list $key $p $q]}
    }
    return $out
}

proc compare {dir out} {
    set files [lsort -ascii [glob -nocomplain -directory $dir *.tsv]]
    set body {}
    set found {}
    if {[llength $files] >= 2} {
        lassign [read_night [lindex $files end-1]] h1 v1
        lassign [read_night [lindex $files end]] h2 v2
        set found [drops $v1 $v2]
        if {[llength $found]} {
            set n1 [file rootname [file tail [lindex $files end-1]]]
            set n2 [file rootname [file tail [lindex $files end]]]
            lappend body "The Tcl suites of $n2 pass fewer tests than those of $n1:" "" \
                "| Tag | Mode | File | Before | Now |" "|---|---|---|---|---|"
            foreach f $found {
                lassign $f key p q
                lassign [split $key \t] tag mode name
                lappend body "| $tag | $mode | `$name` | $p | $q |"
            }
            set c1 [getdef $h1 commit ""]
            set c2 [getdef $h2 commit ""]
            lappend body "" "The commits: [string range $c1 0 7]..[string range $c2 0 7]." "" \
                "The job compat-nightly of .github/workflows/bench-nightly.yml writes this issue, and closes it on the first night with no drop."
        }
    }
    writefile $out [expr {[llength $body] ? "[join $body \n]\n" : ""}]
    puts [llength $found]
}

proc keys {l} {lmap x $l {lindex [split [lindex $x 0] \t] 2}}

proc selftest {} {
    set a [dict create "core-9-1-0\tinterp\texpr.test" {10 1 0} "core-9-1-0\tinterp\tTOTAL" {10 1 0}]
    if {[drops $a $a] ne ""} {error "same night"}
    set b [dict create "core-9-1-0\tinterp\texpr.test" {9 2 0} "core-9-1-0\tinterp\tTOTAL" {9 2 0}]
    if {[keys [drops $a $b]] ne {TOTAL expr.test}} {error "drop"}
    # A file that went missing counts as 0; a tag that did not run is no drop.
    set c [dict create "core-9-1-0\tinterp\tTOTAL" {10 1 0}]
    if {[keys [drops $a $c]] ne {expr.test}} {error "missing"}
    if {[drops $a [dict create "core-8-6-17\tinterp\tTOTAL" {1 0 0}]] ne ""} {error "tag"}
    puts "ok: the rule of compare"
}

proc opt {name} {
    global argv
    set i [lsearch -exact $argv $name]
    if {$i < 0 || $i + 1 >= [llength $argv]} {die "missing $name"}
    return [lindex $argv $i+1]
}

switch -- [lindex $argv 0] {
    collect {
        set out [opt --out]
        set rest [lrange $argv 1 end]
        set i [lsearch -exact $rest --out]
        collect $out [lreplace $rest $i $i+1]
    }
    compare {compare [opt --dir] [opt --out]}
    selftest {selftest}
    default {die "usage: compat-nightly.tcl collect|compare|selftest"}
}
