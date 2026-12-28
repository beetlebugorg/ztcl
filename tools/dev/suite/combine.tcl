# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# ./dev suite pages -platforms DIR: combines the runs of the Tcl suites on
# several platforms (ztcl#2610).
#
# DIR has one folder for each platform, for example linux-x86_64, with the
# files of one run: files.tsv, tests.tsv, files-jit.tsv, tests-jit.tsv for
# Tcl 8.6.16, the same names with a 9 for Tcl 9.1.0, and meta. A platform
# can leave out a suite, but one platform has to have it. meta has the lines date, commit, optimize,
# platform, and version. All runs are of one commit and one version.
#
# On each platform, a test has one state. A test that does not pass gets
# its bucket from the rules of tools/suite/ (dev::pages::bucketOf):
#
#   fail   it fails, or its file stopped before it
#   open   it is skipped, but its bucket says that it applies
#   pass   it passes
#   na     its bucket says that it does not apply on this platform
#
# The first state of this list that a platform has is the combined state.
# So a test passes when it passes on each platform where it applies, and a
# test with the state `na` on each platform does not apply. The combined
# record is the record of the first platform with that state; for `na`, a
# test that ran and failed comes before a skip. The files of
# the combination have the form of one run, so the writers of the pages
# read them as one run.

namespace eval dev::pages {
    # The runs of the page: suite (8 or 9) -> the rows of the platforms,
    # the tests that fail on one platform only, and the reasons of the
    # tests that run nowhere. It is empty for a run of one platform.
    variable platforms {}
    # The platform of the checks that compare a run with the floors of
    # docs/dev/suite-counts*.tsv.
    variable floorPlatform linux-x86_64
    # The states, the one that wins first.
    variable states {fail open pass na}
}

# The lines of a meta file as a dict.
proc dev::pages::loadMeta {path} {
    set meta [dict create]
    foreach line [lines $path] {
        set i [string first \t $line]
        if {$i < 0} {dict set meta $line ""} else {dict set meta [string range $line 0 $i-1] [string range $line $i+1 end]}
    }
    return $meta
}

# Whether two commits are the same: one can be a short form of the other.
proc dev::pages::sameCommit {a b} {
    set n [expr {min([string length $a], [string length $b])}]
    expr {$n >= 7 && [string range $a 0 $n-1] eq [string range $b 0 $n-1]}
}

# The runs in the folder dir: platform -> {dir FOLDER meta DICT}, in the
# order of the names. Runs that do not go together are an error.
proc dev::pages::loadRuns {dir} {
    set runs [dict create]
    set first {}
    foreach d [lsort [glob -nocomplain -directory $dir -types d *]] {
        set name [file tail $d]
        if {![file exists [file join $d meta]]} {dev::fail "suite pages: no meta in $d"}
        set meta [loadMeta [file join $d meta]]
        foreach k {date commit optimize platform version} {
            if {[get $meta $k ""] eq ""} {dev::fail "suite pages: $name/meta has no $k"}
        }
        if {[dict get $meta platform] ne $name} {
            dev::fail "suite pages: the folder $name has a run of [dict get $meta platform]"
        }
        # Each commit is checked against the longest so far: a short one
        # first agrees with two long ones that differ after it.
        if {$first eq ""} {set first $meta}
        if {![sameCommit [dict get $first commit] [dict get $meta commit]]} {
            dev::fail "suite pages: the runs are of different commits: [dict get $first platform] [dict get $first commit], $name [dict get $meta commit]"
        }
        if {[dict get $first version] ne [dict get $meta version]} {
            dev::fail "suite pages: the runs are of different versions: [dict get $first platform] [dict get $first version], $name [dict get $meta version]"
        }
        if {[string length [dict get $meta commit]] > [string length [dict get $first commit]]} {set first $meta}
        dict set runs $name [dict create dir $d meta $meta]
    }
    if {![dict size $runs]} {dev::fail "suite pages: no folder of a platform in $dir"}
    return $runs
}

# Whether a bucket is of the tests that apply.
proc dev::pages::applies {bucket} {
    expr {$bucket in {bug feature message untriaged}}
}

# The state of a test on one platform, with its record: {state kind
# detail}. rec is the record {kind detail}, or empty for a test with no
# record. file is the count of the file {pass fail skip status}. A test
# with no record in a file that ended has no state: the platform does not
# have the test.
proc dev::pages::stateOf {rules fname name rec file} {
    if {$rec eq ""} {
        lassign $file p x s rc
        if {$p + $x + $s > 0 || $rc eq "0"} return
        set detail "the file stopped before the test, status $rc"
        # A file for another platform (the bucket `platform`) does not stop
        # there with an error, so a stop is a failure of its own platform.
        if {[lindex [bucketOf $rules unreached $fname/$name "status $rc"] 0] in {internals design tcl}} {
            return [list na skip $detail]
        }
        return [list fail fail $detail]
    }
    lassign $rec kind detail
    if {$kind eq "pass"} {return [list pass pass $detail]}
    if {![applies [lindex [bucketOf $rules $kind $fname/$name $detail] 0]]} {
        return [list na $kind $detail]
    }
    return [list [expr {$kind eq "fail" ? "fail" : "open"}] $kind $detail]
}

# Fails when the records of a run do not agree with the counts of a file
# that ended: a record that is missing would hide a failure.
proc dev::pages::checkRecords {p files tests} {
    set n [dict create]
    dict for {key rec} $tests {add n [list [lindex $key 0] [lindex $rec 0]] 1}
    dict for {f c} $files {
        lassign $c pass fail skip
        if {$pass + $fail + $skip == 0} continue
        set have [lmap k {pass fail skip} {get $n [list $f $k] 0}]
        if {$have ne [list $pass $fail $skip]} {
            dev::fail "suite pages: the run of $p has the counts $pass $fail $skip for $f, and records for [join $have]"
        }
    }
}

# The tests of the platform p with a record for each test that its files
# did not reach. states is from combine.
proc dev::pages::withStops {p tests states} {
    dict for {key per} $states {
        if {[dict exists $per $p] && ![dict exists $tests $key]} {
            dict set tests $key [list [expr {[dict get $per $p] eq "fail" ? "fail" : "skip"}] "the file stopped before the test"]
        }
    }
    return $tests
}

# Combines the runs of one suite in one mode. data is platform -> {files
# tests}, from loadFiles and loadTests. The result is a dict: files and
# tests, in the same form; states, {file name} -> platform -> state.
proc dev::pages::combine {rules data} {
    variable states
    set names {}
    set keys [dict create]
    dict for {p d} $data {
        lassign $d files tests
        set have [lsort [dict keys $files]]
        if {$names eq ""} {
            set names $have
            set from $p
        } elseif {$have ne $names} {
            set odd [concat [lmap f $names {if {$f in $have} continue; set f}] [lmap f $have {if {$f in $names} continue; set f}]]
            dev::fail "suite pages: the runs of $from and $p have different test files: [join $odd {, }]"
        }
        foreach k [dict keys $tests] {dict set keys $k 1}
    }
    set files [dict create]
    foreach f $names {
        set rc 0
        dict for {p d} $data {
            set r [lindex [dict get [lindex $d 0] $f] 3]
            if {$rc eq "0"} {set rc $r}
        }
        dict set files $f [dict create pass 0 fail 0 skip 0 rc $rc]
    }
    set out [dict create]
    set all [dict create]
    foreach key [lsort [dict keys $keys]] {
        lassign $key fname name
        set best {}
        set rank 99
        dict for {p d} $data {
            lassign $d pf pt
            set st [stateOf $rules $fname $name [get $pt $key {}] [get $pf $fname {0 0 0 0}]]
            if {$st eq ""} continue
            dict set all $key $p [lindex $st 0]
            set r [lsearch -exact $states [lindex $st 0]]
            if {$r < $rank || ($r == $rank && [lindex $st 0] eq "na" && [lindex $best 1] eq "skip" && [lindex $st 1] eq "fail")} {
                set rank $r
                set best $st
            }
        }
        if {$best eq ""} continue
        lassign $best - kind detail
        dict set out $key [list $kind $detail]
        if {[dict exists $files $fname]} {dict set files $fname $kind [expr {[dict get $files $fname $kind] + 1}]}
    }
    set files [dict map {f c} $files {dict values $c}]
    return [dict create files $files tests $out states $all]
}

# The tests that fail on one platform and on no other one, as {platform
# file name detail}. A suite with one platform has none.
proc dev::pages::onlyFails {data states} {
    if {[dict size $data] < 2} return
    set out {}
    dict for {key per} $states {
        set bad [dict keys [dict filter $per value fail]]
        if {[llength $bad] != 1} continue
        set p [lindex $bad 0]
        set tests [lindex [dict get $data $p] 1]
        lappend out [list $p {*}$key [lindex [get $tests $key {fail {the file stopped before the test}}] 1]]
    }
    lsort $out
}

# The reasons of the tests that run on no platform: {count reason}, the
# largest count first. data is platform -> {files tests}.
proc dev::pages::skipReasons {rules tests data} {
    set n [dict create]
    dict for {key rec} $tests {
        lassign $rec kind detail
        if {$kind ne "skip"} continue
        set ran 0
        dict for {p d} $data {
            if {[lindex [get [lindex $d 1] $key skip] 0] ne "skip"} {set ran 1}
        }
        if {$ran} continue
        set why [lindex [bucketOf $rules $kind [join $key /] $detail] 1]
        add n [expr {$why eq "" ? "no rule: $detail" : $why}] 1
    }
    lsort -command byCount [lmap {why c} $n {list $c $why}]
}

# The tests that fail on a platform where a rule says that they do not
# apply, and that pass in the combination: {count platform reason}.
proc dev::pages::exempt {rules tests data} {
    set n [dict create]
    dict for {p d} $data {
        dict for {key rec} [lindex $d 1] {
            lassign $rec kind detail
            if {$kind ne "fail" || [lindex [get $tests $key skip] 0] ne "pass"} continue
            add n [list $p [lindex [bucketOf $rules $kind [join $key /] $detail] 1]] 1
        }
    }
    lsort -command byCount [lmap {k c} $n {list $c {*}$k}]
}

# The row of a run: a dict with total, pass, fail, skip, and apply. count
# is the test count of the suite. A test that applies is outside the
# buckets that do not apply. states is {file name} -> state.
proc dev::pages::platformRow {rules count files tests} {
    set c [dict create pass 0 fail 0 skip 0]
    set apply 0
    set seen [dict create]
    dict for {key rec} $tests {
        lassign $rec kind detail
        dict incr c $kind
        dict incr seen [lindex $key 0]
        if {$kind eq "pass" || [applies [lindex [bucketOf $rules $kind [join $key /] $detail] 0]]} {incr apply}
    }
    # The tests that a file did not reach count as skipped tests.
    set total 0
    dict for {f n} $count {
        set ran [get $seen $f 0]
        incr total [expr {max($n, $ran)}]
        if {$n > $ran} {
            dict incr c skip [expr {$n - $ran}]
            if {[applies [unreachedBucket $rules $f]]} {incr apply [expr {$n - $ran}]}
        }
    }
    dict merge [dict create total $total apply $apply] $c
}

# The pass counts of the platform of the floors: file -> {pass jit-pass}.
# base and jit are platform -> {files tests} of the two modes. It is empty
# when that platform has no run.
proc dev::pages::floorsOf {base jit} {
    variable floorPlatform
    if {![dict exists $base $floorPlatform]} return
    set jf [lindex [dict get $jit $floorPlatform] 0]
    dict map {f c} [lindex [dict get $base $floorPlatform] 0] {list [lindex $c 0] [lindex [get $jf $f 0] 0]}
}

# Writes the combined run of the runs in dir into the folder out, and sets
# the variable platforms for the page.
proc dev::pages::combineRuns {dir out} {
    variable platforms
    set runs [loadRuns $dir]
    set platforms [dict create]
    foreach {rel lg} {8 "" 9 9} {
        set rules [rules $rel]
        set count [dict create]
        foreach c [rows [dev::path tools suite [dict get [files $rel] scope]]] {dict set count [lindex $c 0] [int [lindex $c 2]]}
        foreach mode {"" -jit} {
            set data [dict create]
            dict for {p run} $runs {
                set d [dict get $run dir]
                set have [lmap n [list files$lg.tsv tests$lg.tsv files$lg-jit.tsv tests$lg-jit.tsv] {if {![file exists [file join $d $n]]} continue; set n}]
                if {![llength $have]} continue
                if {[llength $have] < 4} {dev::fail "suite pages: the run of $p has only [join $have {, }]"}
                set pf [loadFiles [file join $d files$lg$mode.tsv]]
                # An empty list gives a green page with no result.
                if {![dict size $pf]} {dev::fail "suite pages: the run of $p has no test file in files$lg$mode.tsv"}
                set pt [loadTests [file join $d tests$lg$mode.tsv]]
                checkRecords $p$mode $pf $pt
                dict set data $p [list $pf $pt]
            }
            if {![dict size $data]} {dev::fail "suite pages: no platform has files$lg.tsv"}
            set all [combine $rules $data]
            set text ""
            dict for {f c} [dict get $all files] {append text [join [list $f {*}$c] \t] \n}
            dev::write [file join $out files$lg$mode.tsv] $text
            set text ""
            dict for {key rec} [dict get $all tests] {
                append text [join [list [lindex $key 0] [lindex $rec 0] [lindex $key 1] [lindex $rec 1]] \t] \n
            }
            dev::write [file join $out tests$lg$mode.tsv] $text
            if {$mode ne ""} {
                set jpass 0
                dict for {f c} [dict get $all files] {incr jpass [lindex $c 0]}
                dict set platforms $rel jpass $jpass
                dict set platforms $rel floors [floorsOf $base $data]
                continue
            }
            set base $data
            set table [dict create]
            dict for {p d} $data {
                dict set table $p [platformRow $rules $count [lindex $d 0] [withStops $p [lindex $d 1] [dict get $all states]]]
            }
            dict set table Combined [platformRow $rules $count [dict get $all files] [dict get $all tests]]
            dict set platforms $rel [dict create rows $table \
                only [onlyFails $data [dict get $all states]] \
                exempt [exempt $rules [dict get $all tests] $data] \
                skips [skipReasons $rules [dict get $all tests] $data]]
        }
    }
    set metas [lmap {p run} $runs {dict get $run meta}]
    set text "date\t[lindex [lsort [lmap m $metas {dict get $m date}]] end]\n"
    append text "commit\t[string range [dict get [lindex $metas 0] commit] 0 7]\n"
    append text "optimize\t[join [lsort -unique [lmap m $metas {dict get $m optimize}]] {, }]\n"
    append text "version\t[dict get [lindex $metas 0] version]\n"
    append text "platform\t[join [dict keys $runs] {, }]\n"
    dev::write [file join $out meta] $text
}

# The sentence for each suite with the count of the tests of exempt, for
# the place next to the pass rates. A run of one platform has none.
proc dev::pages::exemptText {} {
    variable platforms
    set out {}
    foreach {rel name} {8 "Tcl 8.6.16" 9 "Tcl 9.1.0"} {
        if {![dict exists $platforms $rel] || [dict size [dict get $platforms $rel rows]] < 3} continue
        set n 0
        foreach e [dict get $platforms $rel exempt] {incr n [lindex $e 0]}
        lappend out "$name: [commas $n]"
    }
    if {![llength $out]} return
    return "The pass count includes tests that fail on a platform where they do not apply, and pass on each other platform that runs them ([join $out {, }]). \[Platforms\](#platforms) lists them with the platform and the reason."
}

# The lines of the section "Platforms" of docs/compatibility.md.
proc dev::pages::platformSection {} {
    variable platforms
    if {![dict size $platforms]} return
    set out [list "## Platforms" ""]
    lappend out "The suites run on each platform at the same commit. A test fails in the combined row when it fails on one platform or more. It passes when it passes on each platform where it applies. It is skipped when no platform runs it, or when a platform skips it because ztcl does not have a feature." ""
    foreach {rel name} {9 "Tcl 9.1.0" 8 "Tcl 8.6.16"} {
        if {![dict exists $platforms $rel]} continue
        set d [dict get $platforms $rel]
        lappend out "### $name on each platform" ""
        lappend out "| Platform | Tests | Pass | Fail | Skip | Apply | Pass rate |" "|---|--:|--:|--:|--:|--:|--:|"
        dict for {p r} [dict get $d rows] {
            dict with r {}
            lappend out "| $p | [commas $total] | [commas $pass] | [commas $fail] | [commas $skip] | [commas $apply] | [pct $pass $apply] |"
        }
        lappend out "" "The pass rate is the share of the tests that apply. The column Fail also counts the tests that fail and do not apply. A test that a stopped file did not reach counts as a failure when another platform has it." ""
        if {[llength [dict get $d skips]]} {
            lappend out "The tests that no platform runs, by reason:" "" "| Tests | Reason |" "|--:|---|"
            foreach s [dict get $d skips] {lappend out "| [commas [lindex $s 0]] | [cell [lindex $s 1] 200] |"}
            lappend out ""
        }
        if {[llength [dict get $d exempt]]} {
            lappend out "These tests pass in the combined row, and fail on a platform where they do not apply:" "" "| Tests | Platform | Reason |" "|--:|---|---|"
            foreach e [dict get $d exempt] {lappend out "| [commas [lindex $e 0]] | [lindex $e 1] | [cell [lindex $e 2] 200] |"}
            lappend out ""
        }
        if {[dict size [dict get $d rows]] > 2} {
            if {![llength [dict get $d only]]} {
                lappend out "No test fails on one platform only." ""
            } else {
                lappend out "These tests fail on one platform only:" "" "| Platform | File | Test | Result (start) |" "|---|---|---|---|"
                foreach t [dict get $d only] {
                    lassign $t p f n detail
                    lappend out "| $p | `$f` | [cell $n 60] | [cell $detail] |"
                }
                lappend out ""
            }
        }
    }
    return $out
}
