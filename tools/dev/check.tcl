# SPDX-License-Identifier: BSD-2-Clause
#
# ./dev check: the checks of ztcl, from the one table of
# tools/dev/check/table.tcl.
#
#   ./dev check run                        each check: the gate
#   ./dev check run -changed origin/main   the checks of the changed areas
#   ./dev check run unit fmt               two checks
#   ./dev check run -area wasm             the checks of one area
#   ./dev check list                       each check with its area
#   ./dev check why src/vm.zig             the areas of a file, and why
#
# A check passes when its command exits with 0. The output of a check
# goes to LOGS/NAME.log, and the run prints one line for each check:
#
#   ok    unit             212 s
#   FAIL  shell-table      0 s   src/shell/reference.txt differs
#   skip  web-demos        no Chrome: give -chrome PATH or set CHROME
#
# The last line is `check: N ok, N failed, N skipped`, and the exit
# status is 1 when a check failed. A skip is never silent: the last line
# names it. A check that leaves a folder in the temp folder fails too.
#
# A changed file selects areas by these rules, in this order:
#
# 1. A deep file selects each area: the build, the workflows, the dev
#    tool, and each Zig file that more than 60% of the roots reach.
# 2. A quiet file selects no area: text for people, plans, other tools.
# 3. A file in the paths of an area selects that area.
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
    variable deepShare 0.6
    variable quiet {
        LICENSE licenses/** .gitignore .gitattributes .mcp.json
        AGENTS.md CLAUDE.md PROCESS.md WRITING.md DISCUSSIONS.md
        .github/ISSUE_TEMPLATE/** .github/DISCUSSION_TEMPLATE/**
        docs/dev/** specs/** ci/runner/** bench/** tools/bench*
        tools/vm-guest/** tools/vm-image-verify/**
    }
}

# Declares an area of the table.
proc dev::check::area {name args} {
    variable areas
    set a [dict create roots {} globs {} ci {}]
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

# ---- The areas of a change --------------------------------------------

# The deep Zig files: those that more than deepShare of the roots reach.
proc dev::check::deepFiles {} {
    variable areas
    variable deepShare
    set roots [lsort -unique [concat {*}[lmap {n a} $areas {dict get $a roots}]]]
    set count [dict create]
    foreach r $roots {
        foreach f [dict keys [dev::paths::reach $r]] {dict incr count $f}
    }
    set limit [expr {$deepShare * [llength $roots]}]
    dict filter $count script {f n} {expr {$n > $limit}}
}

# The areas that one file selects, as a dict: area -> the reason.
proc dev::check::areasOf {file deepFiles} {
    variable areas
    variable deep
    variable quiet
    set why ""
    if {[set g [dev::paths::matchGlob $deep $file]] ne ""} {
        set why "deep ($g)"
    } elseif {[dict exists $deepFiles $file]} {
        set why "deep (most roots reach it)"
    } elseif {[dev::paths::matchGlob $quiet $file] ne ""} {
        return {}
    }
    set out [dict create]
    dict for {name a} $areas {
        if {$why ne ""} {
            dict set out $name $why
            continue
        }
        foreach root [dict get $a roots] {
            if {[dict exists [dev::paths::reach $root] $file]} {
                dict set out $name [dev::paths::chain $root $file]
                break
            }
        }
        if {![dict exists $out $name] && [set g [dev::paths::matchGlob [dict get $a globs] $file]] ne ""} {
            dict set out $name "glob $g"
        }
    }
    if {[dict size $out] == 0} {
        return [dict map {name a} $areas {string cat "in no path"}]
    }
    return $out
}

# The areas that the changes since `base` select: area -> the reason.
# An unknown base selects each area.
proc dev::check::changedAreas {base} {
    variable areas
    if {[catch {dev::git cat-file -e $base^{commit}}]} {
        return [dict map {name a} $areas {string cat "no commit $base"}]
    }
    set deepFiles [deepFiles]
    set out [dict create]
    foreach file [split [dev::git diff --name-only $base HEAD] \n] {
        dict for {name why} [areasOf $file $deepFiles] {
            if {![dict exists $out $name]} {dict set out $name "$file: $why"}
        }
    }
    return $out
}


# ---- The subcommands -------------------------------------------------

dev::sub check run {
    Run checks and print one line for each. With no name, no -area, and
    no -changed, it runs each check: the gate before a merge.
} {
    -area    ""      "run the checks of these areas (a list, such as {core docs})"
    -changed ""      "run the checks of the areas that the changes since this commit select"
    -skip    ""      "do not run these checks, nor the checks that use their output"
    -stop    flag    "stop at the first failed check"
    -ui      log     "the front end: log (one line for each check) or none"
    -cap     8G      "the memory cap of a heavy step; none for no cap"
    -python  python3 "the Python of the site build, with markdown-it-py"
    -chrome  ""      "the Chrome or Chromium of the checks in a browser"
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
        if {[llength $areas] == 0} {puts "check: no area changed"; return}
    }
    set run [lmap n $all {
        if {[llength $names] && $n ni $names} continue
        if {[llength $areas] && [dict get $::dev::check::checks $n area] ni $areas} continue
        set n
    }]
    # The record of the run: the events and the log of each check.
    set logs [dev::events::start check [lrange $::argv 2 end] $ui]
    if {$changed ne ""} {
        dict for {a why} $selected {dev::events::emit note $a "area  [format %-16s $a] $why"}
    }
    foreach n $run {dev::events::emit plan $n [dict get $::dev::check::checks $n area]}
    set capWords ""
    if {$cap ne "none" && $::tcl_platform(os) eq "Linux"} {
        set capWords "systemd-run --user --scope -q -p MemoryMax=$cap -p MemorySwapMax=0 --"
        if {[dev::check::shell "$capWords true"]} {
            dev::events::emit note "" "note: no memory cap: systemd-run cannot make a user scope here"
            set capWords ""
        }
    }
    set ctx [dict create logs $logs python $python cap $capWords chrome [dev::check::chromePath $chrome]]
    cd [dev::path]
    set results [dict create]
    foreach n $skip {dict set results $n skip}
    set left 0
    foreach n $run {
        if {$n in $skip} continue
        set before [dev::check::tmpDirs]
        set state [dev::check::runOne $n $ctx $results]
        dict set results $n $state
        foreach d [dict keys [dev::check::tmpDirs]] {
            if {[dict exists $before $d]} continue
            dev::events::emit note $n [format "FAIL  %-16s %s left %s" tmp $n $d]
            incr left
        }
        if {$state eq "fail" && $stop} break
    }
    set ok [llength [dict keys [dict filter $results value ok]]]
    set fail [expr {[llength [dict keys [dict filter $results value fail]]] + $left}]
    set skipped [lmap n [dict keys [dict filter $results value skip]] {if {$n in $skip} continue; set n}]
    set tail [expr {[llength $skipped] ? " ([join $skipped {, }])" : ""}]
    dev::events::emit note "" "check: $ok ok, $fail failed, [llength $skipped] skipped$tail"
    dev::events::finish $ok $fail [llength $skipped]
    if {$fail} {exit 1}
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
    set why [dev::check::areasOf $file [dev::check::deepFiles]]
    if {[dict size $why] == 0} {puts "$file selects no area (quiet)."}
    dict for {a r} $why {puts [format "%-8s %s" $a $r]}
}

dev::sub check select {
    For the job `changes` of ci.yml: print the areas that the changes
    since -base select, and write KEY=true or KEY=false for each output
    of the job to -github. A pull request runs each job whose paths
    changed; a push to main skips `quick`, because `test` covers it.
} {
    -base   ""   "the commit to compare HEAD with; none runs each area"
    -full   flag "select each area (the schedule, a full run by hand)"
    -pr     flag "the run is a pull request"
    -github ""   "the file of the outputs of the job"
} {
    set areas $::dev::check::areas
    if {$full || $base eq ""} {
        set selected [dict map {a v} $areas {string cat "full run"}]
    } else {
        set selected [dev::check::changedAreas $base]
    }
    set keys {}
    dict for {a v} $areas {
        set state [expr {[dict exists $selected $a] ? "run   [dict get $selected $a]" : "skip"}]
        puts [format "%-8s %s" $a $state]
        foreach k [dict get $v ci] {
            if {[dict exists $selected $a] && !($k eq "quick" && !$pr && !$full)} {
                dict set keys $k true
            } elseif {![dict exists $keys $k]} {
                dict set keys $k false
            }
        }
    }
    if {$github ne ""} {
        dev::write $github [join [lmap {k v} $keys {string cat $k = $v}] \n]\n -append
    }
}
