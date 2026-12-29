# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# ./dev check: the checks of ztcl, from the one table of
# tools/dev/check/table.tcl.
#
#   ./dev check run                        each check: the gate
#   ./dev check run -changed origin/main   the checks of the changed areas
#   ./dev check run unit fmt               two checks
#   ./dev check run -area wasm             the checks of one area
#   ./dev check run -jobs 3                three checks at the same time
#   ./dev check list                       each check with its area
#   ./dev check why src/vm.zig             the areas of a file, and why
#
# A check passes when its command exits with 0. The output of a check
# goes to LOGS/NAME.log, and the run prints one line for each check:
#
#   ok    unit             212 s
#   FAIL  refdoc-lint      2 s   docs/reference/append.tcl: no summary
#   skip  web-demos        no Chrome: give -chrome PATH or set CHROME
#
# The last line is `check: N ok, N failed, N skipped`, and the exit
# status is 1 when a check failed. A skip is never silent: the last line
# names it. A check that leaves a folder in the temp folder fails too.
#
# A changed file selects areas by these rules, in this order:
#
# 1. A deep file selects each area: the build, the workflows, and the
#    dev tool.
# 2. A quiet file selects no area: text for people, plans, other tools.
#    A file of `loud` is not quiet: a check reads it, such as the pass
#    counts of the suite in docs/dev/.
# 3. A file in the paths of an area selects that area: a Zig file that
#    a root of the area reaches, or a file of its globs.
# 4. A file in no path selects each area, so a path that the table
#    forgets makes more checks run, never fewer.

dev::command check "Run the checks of ztcl: the gate, CI, and a change."

namespace eval dev::check {
    # name -> {roots globs ci}, in the order of the table.
    variable areas [dict create]
    # name -> {area needs uses limit command}, in the order of the table.
    variable checks [dict create]

    variable deep {
        build.zig build.zig.zon .github/workflows/** .github/actions/**
        dev dev.cmd tools/dev.tcl tools/dev/lib/** tools/dev/check.tcl
        tools/dev/check/**
    }
    variable quiet {
        LICENSE licenses/** .gitignore .gitattributes .mcp.json
        AGENTS.md CLAUDE.md PROCESS.md WRITING.md ISSUES.md
        .github/ISSUE_TEMPLATE/**
        docs/dev/** specs/** ci/runner/** bench/** tools/bench/bench*
        tools/vm-guest/** tools/vm-image-verify/** tools/dev/land.tcl tools/dev/land/** tools/dev/start.tcl
    }
    # The files of the quiet paths that a check reads: they follow rule 3.
    # The slow checks that ./dev land leaves to the nightly gate of main
    # (check run -land): the other builds of the unit tests, the
    # fuzzers, the ports, the builds for the other targets, and the Tcl
    # suites with their ReleaseSafe runner. Each one takes more than 4
    # minutes, and a change seldom breaks it alone.
    # `./dev land -slow` runs them too.
    variable later {
        unit-gc unit-nojit sqlite-fresh proc-fuzz virtio-fuzz dns-fuzz tls-wycheproof tls-x509
        ports aot-build jit-perf build-native strip wasm-point wasm-aot windows
        suite-9.1-all suite-9.1-jit suite-9.1-pipeline
    }
    variable loud {
        docs/dev/suite-counts.tsv docs/dev/suite-counts-9.tsv bench/*.tcl bench/size/**
    }
}

# Declares an area of the table.
proc dev::check::area {name args} {
    variable areas
    set a [dict create roots {} globs {} skip {} match {} ci {}]
    foreach {opt value} $args {dict set a [string range $opt 1 end] $value}
    dict set areas $name $a
}

# Declares a check of the table.
proc dev::check::check {name area args} {
    variable areas
    variable checks
    set command [lindex $args end]
    set c [dict create area $area needs {} uses {} limit 3600 command $command about "" kind check]
    foreach {opt value} [lrange $args 0 end-1] {dict set c [string range $opt 1 end] $value}
    if {![dict exists $areas $area]} {error "check $name: no area $area"}
    foreach u [dict get $c uses] {
        if {![dict exists $checks $u]} {error "check $name: -uses $u is not a check before it"}
    }
    dict set checks $name $c
}

# A measure is a check that records metrics for the graphs, such as a
# size, and never fails: a run records its numbers, and an error of its
# body is a note.
proc dev::check::measure {name area args} {
    check $name $area -kind measure {*}$args
}

source [file join [file dirname [info script]] check areas.tcl]
# The checks of each area, in the order of the areas, then of the files.
foreach a [dict keys $::dev::check::areas] {
    set dir [file join [file dirname [info script]] checks]
    foreach f [concat [glob -nocomplain $dir/$a.tcl] [lsort [glob -nocomplain $dir/$a-*.tcl]]] {
        source $f
        # The comment above a check is its description.
        foreach {- comment name} [regexp -all -inline {((?:\n *#[^\n]*)+)\n *(?:check|measure) ([^ ]+) } \n[dev::read $f]] {
            if {![dict exists $::dev::check::checks $name]} continue
            set text [string trim [regsub -all {\n *# ?} $comment " "]]
            dict set ::dev::check::checks $name about $text
        }
    }
}
source [file join [file dirname [info script]] check run.tcl]
source [file join [file dirname [info script]] check lanes.tcl]

source [file join [file dirname [info script]] check changes.tcl]
source [file join [file dirname [info script]] check plan.tcl]

# ---- The subcommands -------------------------------------------------

dev::sub check run {
    Run checks and print one line for each. With no name, no -area, and
    no -changed, it runs each check: the gate before a land.
} {
    -area    ""      "run the checks of these areas (a list, such as {core docs})"
    -changed ""      "run the checks of the areas that the changes since this commit select"
    -skip    ""      "do not run these checks, nor the checks that use their output"
    -stop    flag    "stop at the first failed check"
    -strict  flag    "a check that skips fails the run, as in CI"
    -ui      log     "the front end: log (one line for each check) or none"
    -cap     8G      "the memory cap of a heavy step; none for no cap"
    -chrome  ""      "the Chrome or Chromium of the checks in a browser"
    -land    flag    "the checks of ./dev land: with -changed, also unit, wasm-build for a change of src/, check-targets and strip-compile for a change of src/ or build.zig, and not the checks of later"
    -slow    flag    "with -land: also the checks of later"
    -jobs    ""      "the lanes: checks that run at the same time, each lane a worktree (check/lanes.tcl); 3 with -land, else 1"
    -builds  2       "with -jobs: the most runs of zig at the same time"
    names... ""      "the checks to run, such as unit fmt"
} {
    set all [dict keys $::dev::check::checks]
    foreach n [concat $names $skip] {
        if {$n ni $all} {dev::fail "no check $n (./dev check list)"}
    }
    if {![info exists ::env(PATH)]} {
        dev::fail "no environment: run the dev tool through ./dev"
    }
    # The checks of this run, in the order of the table.
    set areas $area
    if {$changed ne ""} {
        set selected [dev::check::changedAreas $changed]
        lappend areas {*}[dict keys $selected]
        if {[llength $areas] == 0 && !$land} {
            puts "check: no area changed"
            if {![llength $names]} {dev::check::stamp}
            return
        }
    }
    set run [lmap n $all {
        if {[llength $names] && $n ni $names} continue
        if {[llength $areas] && [dict get $::dev::check::checks $n area] ni $areas} continue
        set n
    }]
    set run [dev::check::withUses $all $run]
    set later {}
    if {$land} {
        if {$changed eq ""} {dev::fail "-land needs -changed"}
        # The checks of a land: the checks of the changed areas, the unit
        # tests always, and the wasm build for a change of src/. A change
        # of src/ or of build.zig also gets the two compiles that only the
        # full run had: each target, and the stripped build (on 27 December
        # main got a fault of each).
        set must {unit}
        set files [dev::git diff --name-only $changed HEAD]
        if {[regexp -line {^src/} $files]} {lappend must wasm-build}
        if {[regexp -line {^(src/|build\.zig)} $files]} {lappend must check-targets strip-compile}
        set run [lmap n $all {
            if {!([dict get $::dev::check::checks $n area] in $areas || $n in $must)} continue
            if {[llength $names] && $n ni $names} continue
            set n
        }]
        set run [dev::check::withUses $all $run]
        if {!$slow} {
            set later [lmap n $::dev::check::later {
                if {$n ni $run || $n in $skip} continue
                lappend skip $n
                set n
            }]
        }
    }
    # The record of the run: the events and the log of each check.
    set logs [dev::events::start check [lrange $::argv 2 end] $ui]
    if {$changed ne ""} {
        dict for {a why} $selected {dev::events::emit note $a "area  [format %-16s $a] $why"}
    }
    foreach n $run {dev::events::emit plan $n [dict get $::dev::check::checks $n area]}
    if {[llength $later]} {
        dev::events::emit note "" "later: the nightly run of main runs [join $later {, }]"
    }
    set capWords ""
    if {$cap ne "none" && $::tcl_platform(os) eq "Linux"} {
        set capWords "systemd-run --user --scope -q -p MemoryMax=$cap -p MemorySwapMax=0 --"
        if {[dev::check::shell "$capWords true"]} {
            dev::events::emit note "" "note: no memory cap: systemd-run cannot make a user scope here"
            set capWords ""
        }
    }
    set ctx [dict create logs $logs cap $capWords chrome [dev::check::chromePath $chrome]]
    cd [dev::path]
    # The lanes: 3 for a land, where the tree is a new worktree of the
    # commit. A tree with changes that are not committed runs in one lane,
    # as the worktrees of the lanes have only the commit.
    if {$jobs eq ""} {set jobs [expr {$land ? 3 : 1}]}
    if {![string is integer -strict $jobs] || $jobs < 1} {dev::fail "-jobs: a number of 1 or more"}
    if {![string is integer -strict $builds] || $builds < 1} {dev::fail "-builds: a number of 1 or more"}
    if {$jobs > 1 && $::tcl_platform(platform) eq "windows"} {
        dev::events::emit note "" "note: one lane: the lanes need sh and links of a Unix host"
        set jobs 1
    }
    if {$jobs > 1 && [dev::git status --porcelain] ne ""} {
        dev::events::emit note "" "note: one lane: the tree has changes that are not committed"
        set jobs 1
    }
    set left 0
    # A temporary folder that a check leaves. Each check gets a temp
    # folder of its own as TMPDIR, so a folder that a daemon of the host
    # makes in the temp folder of the user counts for no check, as on
    # macOS (ztcl#2389). A folder counts when it still exists at the end
    # of the run, so a process of the check may remove it later.
    set ::dev::check::tmpCount 0
    if {$jobs > 1} {
        dev::events::emit note "" "lanes: $jobs, at most $builds runs of zig at the same time"
        set out [dev::check::runLanes $run $skip $ctx $jobs $builds $stop dev::check::newTmp]
        set results [dict get $out results]
        set ownTmp [dict get $out own]
    } else {
        set results [dict create]
        foreach n $skip {dict set results $n skip}
        set ownTmp [dict create]
        foreach n $run {
            if {$n in $skip} continue
            set dir [dev::check::newTmp $n]
            dict set ownTmp $dir $n
            set state [dev::check::runOne $n [dict replace $ctx tmp $dir] $results]
            dict set results $n $state
            if {$state eq "fail" && $stop} break
        }
    }
    # Each check of the plan has a result: a check with none, as when the
    # lane that ran it ended, fails. With -stop, the checks after the
    # first failure do not run.
    foreach n $run {
        if {[dict exists $results $n]} continue
        if {$stop && [llength [dict filter $results value fail]]} {
            dev::events::emit note $n "not run: -stop"
            continue
        }
        dev::events::emit end $n [list fail 0 "no result: the run lost this check"]
        dict set results $n fail
    }
    dict for {dir n} $ownTmp {
        # A failed check can keep its folder for the debug, and its
        # failure counts already.
        if {[dict exists $results $n] && [dict get $results $n] eq "fail"} {
            file delete -force $dir
            continue
        }
        foreach d [lsort [dict keys [dev::check::tmpDirs $dir]]] {
            dev::events::emit note $n [format "FAIL  %-16s %s left %s" tmp $n [file tail $d]]
            incr left
        }
        file delete -force $dir
    }
    set ok [llength [dict keys [dict filter $results value ok]]]
    set fail [expr {[llength [dict keys [dict filter $results value fail]]] + $left}]
    set skipped [lmap n [dict keys [dict filter $results value skip]] {if {$n in $skip} continue; set n}]
    set tail [expr {[llength $skipped] ? " ([join $skipped {, }])" : ""}]
    dev::events::emit note "" "check: $ok ok, $fail failed, [llength $skipped] skipped$tail"
    dev::events::finish $ok $fail [llength $skipped]
    if {$fail || ($strict && [llength $skipped])} {exit 1}
    if {![llength $names]} {dev::check::stamp}
}

# The gate stamp: after a run of the gate (all checks, an area, or
# -changed) with no failure on a clean tree, the file
# GITDIR/ztcl-gate/COMMIT records the run. The hook of Claude Code
# (tools/claude/guard.tcl) lets `gh pr merge` go only for a PR whose head
# commit has a stamp: the branch was rebased and tested before the merge.
# The checks of RUN and each check that one of them names with -uses,
# in the order of ALL: a check that reads the output of another check,
# such as ref-coverage-web of wasm-build, does not run without it.
proc dev::check::withUses {all run} {
    set want [dict create]
    set todo $run
    while {[llength $todo]} {
        set todo [lassign $todo n]
        if {[dict exists $want $n]} continue
        dict set want $n 1
        lappend todo {*}[dict get $::dev::check::checks $n uses]
    }
    return [lmap n $all {if {![dict exists $want $n]} continue; set n}]
}

# A new temp folder for the check `name` (check run).
proc dev::check::newTmp {name} {
    variable tmpCount
    set dir [file join [dev::tmpRoot] zc[pid]-[incr tmpCount]]
    file delete -force $dir
    file mkdir $dir
    return $dir
}

proc dev::check::stamp {} {
    if {[catch {exec git status --porcelain --untracked-files=no} dirty] || $dirty ne ""} {
        dev::events::emit note "" "note: no gate stamp: the tree has changes that are not committed"
        return
    }
    if {[catch {
        set sha [exec git rev-parse HEAD]
        set dir [file join [file normalize [exec git rev-parse --git-common-dir]] ztcl-gate]
        file mkdir $dir
        set ch [open [file join $dir $sha] w]
        puts $ch "[clock seconds] [lrange $::argv 2 end]"
        close $ch
    } err]} {
        dev::events::emit note "" "note: no gate stamp: $err"
        return
    }
    dev::events::emit note "" "gate stamp: [string range $sha 0 11]"
}

dev::sub check exec {
    Run the body of one check: the child of a run of ./dev check run. Its
    output is the log of the check, with the records of the check.
} {
    name "" "the check"
} {
    if {![dict exists $::dev::check::checks $name]} {dev::fail "no check $name (./dev check list)"}
    uplevel #0 [::list source [file join [dev::path tools dev check] api.tcl]]
    if {![info exists ::env(DEV_RUN)]} {
        # A run by hand: a folder of its own.
        set ::env(DEV_RUN) [dev::path .dev runs manual]
        set ::env(DEV_CHECK) $name
        file mkdir $::env(DEV_RUN)
    }
    dev::ck::main $name [dict get $::dev::check::checks $name command]
}

dev::sub check list {
    Print each check with its area and its description, in the order of a
    run.
} {
    -area "" "only the checks of this area"
} {
    dict for {name c} $::dev::check::checks {
        if {$area ne "" && [dict get $c area] ne $area} continue
        puts [string trimright [format "%-20s %-8s %s" $name [dict get $c area] [string range [dict get $c about] 0 79]]]
    }
}

dev::sub check why {
    Print the areas that one file selects, and the reason for each: the
    chain of imports from a root, or the glob.
} {
    file "" "a path from the root of the tree, such as src/vm.zig"
} {
    set why [dev::check::areasOf $file]
    if {[dict size $why] == 0} {puts "$file selects no area (quiet)."}
    dict for {a r} $why {puts [format "%-8s %s" $a $r]}
}
