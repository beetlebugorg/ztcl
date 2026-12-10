# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# ./dev suite pages: writes the pages of the Tcl 8.6.16 suite results
# (docs/dev/suite.md, docs/dev/suite-tests.tsv, docs/dev/suite-counts.tsv)
# from the logs of two suite runs, then calls the writers of
# suite/compat.tcl for docs/compatibility.md, docs/site/compat.json, and
# the chart of docs/site/index.html.
#
# How the page is made:
#
# 1. DIR has files.tsv and tests.tsv (the run with no JIT), files-jit.tsv
#    and tests-jit.tsv (the run with the JIT), and meta (date, commit,
#    optimize). With -run, the command makes DIR with two runs of
#    `./dev suite run -all`, one after the other: the http tests of the
#    two runs use the same local port.
# 2. tools/suite/suite-buckets.tsv puts each test that does not pass into a
#    bucket. The first rule that matches a test is its bucket: a kind
#    (skip, fail, unreached, or *), a glob for `file/test name`, a
#    regular expression for the detail, the bucket, and the reason. A
#    test with no rule is in the bucket `untriaged`.
# 3. The page has the totals, the buckets, the reasons, the tests that
#    block the bucket `internals`, the tests with a different result in
#    the JIT run, each file, and each test that does not pass.
#
# The files of the run have one record for each test: a name can repeat
# in a file, so the second record of a name gets the suffix " (2)".

namespace eval dev::pages {
    variable buckets {
        bug "A bug in ztcl"
        feature "A missing feature or option"
        message "An error message or -errorcode differs"
        internals "Needs Tcl internals (C test commands, memory debugging)"
        design "Absent by design"
        platform "Platform only"
        tcl "Skipped by tclsh too (knownBug, emptyTest, and others)"
        untriaged "Not triaged yet"
    }
    # The name of a C test command in the detail of a test.
    variable testcmd {^(test[a-z0-9]+|memory|Tcltest|TcltestPackage|procbodytest|pkga?u?a\.soRequired|teststaticpkg(_8\.x)?|drainEventQueue|applylambda|testWithLimit|testCPUID|hasIsoLocale)$}
    variable nocmd {invalid command name "(test[a-z0-9]+)"|^code [^:]*: (test[a-z0-9]+): .* has no stand-in}
}

# The lines of a file with no final newline.
proc dev::pages::lines {path} {
    set text [dev::read $path]
    if {[string index $text end] eq "\n"} {set text [string range $text 0 end-1]}
    split $text \n
}

# The rows of a file of the tools folder with tabs: the lines that are not
# empty and do not start with "#", each split at the tabs.
proc dev::pages::rows {path} {
    set rows {}
    foreach line [lines $path] {
        if {[string trim $line] eq "" || [string index $line 0] eq "#"} continue
        lappend rows [split $line \t]
    }
    return $rows
}

# The integer with a comma at each group of 3 digits.
proc dev::pages::commas {n} {
    regsub -all {(\d)(?=(\d{3})+$)} $n {\1,}
}

# The text of a table cell: no bar, no backquote, and at most n characters.
proc dev::pages::cell {s {n 90}} {
    set s [string map [list | \\| ` '] $s]
    if {[string length $s] <= $n} {return $s}
    return [string range $s 0 [expr {$n - 4}]]...
}

# The part of an integer field that is a decimal number.
proc dev::pages::int {s} {
    scan $s %d v
    return $v
}

# The rules of tools/suite/suite-buckets.tsv: {kind glob regexp bucket reason}.
proc dev::pages::rules {} {
    variable buckets
    set n 0
    set rules {}
    foreach line [lines [dev::path tools suite suite-buckets.tsv]] {
        incr n
        if {[string index $line 0] eq "#" || [string trim $line] eq ""} continue
        set c [split $line \t]
        if {[llength $c] != 5 || ![dict exists $buckets [lindex $c 3]]} {
            dev::fail "suite-buckets.tsv:$n: bad rule"
        }
        lappend rules $c
    }
    return $rules
}

# The bucket and the reason of a test.
proc dev::pages::bucketOf {rules kind path detail} {
    foreach rule $rules {
        lassign $rule k glob rx bucket why
        if {$k ne "*" && $k ne $kind} continue
        if {![string match $glob $path]} continue
        if {$rx ne "" && ![regexp -- $rx $detail]} continue
        return [list $bucket $why]
    }
    return [list untriaged ""]
}

# The file counts of a run: file -> {pass fail skip status}.
proc dev::pages::loadFiles {path} {
    set runs {}
    foreach line [lines $path] {
        set c [split $line \t]
        if {[llength $c] == 5} {
            dict set runs [lindex $c 0] [list [int [lindex $c 1]] [int [lindex $c 2]] [int [lindex $c 3]] [lindex $c 4]]
        }
    }
    return $runs
}

# The tests of a run: {file name} -> {kind detail}.
proc dev::pages::loadTests {path} {
    set tests {}
    foreach line [lines $path] {
        set c [split $line \t]
        if {[llength $c] < 3} continue
        lassign $c fname kind name
        set detail [join [lrange $c 3 end] \t]
        set key [list $fname $name]
        set n 1
        while {[dict exists $tests $key]} {
            incr n
            set key [list $fname "$name ($n)"]
        }
        dict set tests $key [list $kind $detail]
    }
    return $tests
}

# The test command that blocks a test of the bucket internals.
proc dev::pages::blocker {kind fname detail} {
    variable testcmd
    variable nocmd
    if {$kind eq "skip"} {
        foreach w [split [regsub -all {[\s&|!()]+} $detail \u0000] \u0000] {
            if {[string match expr:* $w]} {set w [string range $w 5 end]}
            if {[regexp -- $testcmd $w]} {return $w}
        }
    }
    if {[regexp -inline -- $nocmd $detail] ne ""} {
        lassign [regexp -inline -- $nocmd $detail] - a b
        return [expr {$a ne "" ? $a : $b}]
    }
    return "(other, $fname)"
}

# Compares two items {n field...}: the larger n first, then the fields.
proc dev::pages::byCount {a b} {
    set d [expr {[lindex $b 0] - [lindex $a 0]}]
    if {$d != 0} {return [expr {$d < 0 ? -1 : 1}]}
    foreach x [lrange $a 1 end] y [lrange $b 1 end] {
        set c [string compare $x $y]
        if {$c != 0} {return $c}
    }
    return 0
}

# Compares two reasons {bucket reason n}: by bucket, the larger n, the reason.
proc dev::pages::byReason {a b} {
    lassign $a b1 w1 n1
    lassign $b b2 w2 n2
    set c [string compare $b1 $b2]
    if {$c != 0} {return $c}
    if {$n1 != $n2} {return [expr {$n1 > $n2 ? -1 : 1}]}
    string compare $w1 $w2
}

# Adds n to the count of a key of a dict.
proc dev::pages::add {varname key n} {
    upvar 1 $varname d
    if {[dict exists $d $key]} {incr n [dict get $d $key]}
    dict set d $key $n
}

# The value of a key of a dict, or a default.
proc dev::pages::get {d key default} {
    expr {[dict exists $d $key] ? [dict get $d $key] : $default}
}

# Writes docs/dev/suite.md, docs/dev/suite-tests.tsv, and
# docs/dev/suite-counts.tsv from the logs in the folder d.
proc dev::pages::suiteMd {d} {
    variable buckets
    set meta [dict create]
    foreach line [lines [file join $d meta]] {
        set i [string first \t $line]
        if {$i < 0} {dict set meta $line ""} else {dict set meta [string range $line 0 $i-1] [string range $line $i+1 end]}
    }
    set rules [rules]
    set scope [dict create]
    foreach c [rows [dev::path tools suite suite-scope.tsv]] {
        lassign $c name sc count why
        dict set scope $name [list $sc [int $count] $why]
    }
    set files [loadFiles [file join $d files.tsv]]
    set jfiles [loadFiles [file join $d files-jit.tsv]]
    set tests [loadTests [file join $d tests.tsv]]
    set jtests [loadTests [file join $d tests-jit.tsv]]

    set names [lsort -unique [concat [dict keys $files] [dict keys $scope]]]
    set per [dict create]
    foreach name $names {dict set per $name {}}
    dict for {key v} $tests {
        lassign $key fname name
        if {[dict exists $per $fname]} {dict lappend per $fname [list $name {*}$v]}
    }
    set tsv {}
    set rowsOut {}
    set tot [dict create total 0 pass 0 fail 0 skip 0 unreached 0]
    set jtot [dict create pass 0 fail 0 skip 0]
    set btot [dict create]
    foreach {b m} $buckets {dict set btot $b 0}
    set reasons [dict create]
    set fails [dict create]
    set skips [dict create]
    set diffs {}
    set blocked [dict create]
    foreach fname $names {
        lassign [get $scope $fname {in 0 {}}] sc count why
        lassign [get $files $fname {0 0 0 absent}] p x s rc
        lassign [get $jfiles $fname {0 0 0 absent}] jp jx js jrc
        set ran [expr {$p + $x + $s}]
        set total [expr {max($count, $ran)}]
        set unreached [expr {$total - $ran}]
        foreach {k v} [list total $total pass $p fail $x skip $s unreached $unreached] {add tot $k $v}
        foreach {k v} [list pass $jp fail $jx skip $js] {add jtot $k $v}
        if {$unreached} {
            lassign [bucketOf $rules unreached $fname/* "status $rc"] b bw
            add btot $b $unreached
            add reasons [list $b $bw] $unreached
            dict lappend skips $fname [list "(file stopped early, status $rc)" $unreached $b $bw]
        }
        set sk [dict create]
        foreach t [lsort -index 0 [dict get $per $fname]] {
            lassign $t name kind detail
            set jk [lindex [get $jtests [list $fname $name] {absent {}}] 0]
            if {$jk ne $kind} {lappend diffs [list $fname $name $kind $jk]}
            if {$kind eq "pass"} {
                lappend tsv [list $fname $name $kind $jk "" ""]
                continue
            }
            lassign [bucketOf $rules $kind $fname/$name $detail] b bw
            add btot $b 1
            add reasons [list $b $bw] 1
            if {$b eq "internals"} {add blocked [blocker $kind $fname $detail] 1}
            lappend tsv [list $fname $name $kind $jk $b $detail]
            if {$kind eq "fail"} {
                dict lappend fails $fname [list $name $b $bw $detail]
            } else {
                add sk [list $detail $b $bw] 1
            }
        }
        set items [lmap {k n} $sk {list $n {*}$k}]
        foreach it [lsort -command byCount $items] {
            lassign $it n detail b bw
            dict lappend skips $fname [list $detail $n $b $bw]
        }
        lappend rowsOut [list $fname $sc $total $p $x $s $unreached $jp $jx $js]
    }
    set out [page $meta $names $tot $jtot $btot $reasons $blocked $diffs $rowsOut $fails $skips]
    dev::write [dev::path docs dev suite.md] [join $out \n]\n
    set text "# file\ttest\tinterpreter\tjit\tbucket\tdetail\n"
    foreach r $tsv {
        append text [join [lrange $r 0 4] \t] \t [cell [lindex $r 5] 200] \n
    }
    dev::write [dev::path docs dev suite-tests.tsv] $text
    # The counts that the scheduled CI run compares.
    set text "# file\tpass\tjit pass\n"
    foreach r $rowsOut {append text [lindex $r 0] \t [lindex $r 3] \t [lindex $r 7] \n}
    append text total \t [dict get $tot pass] \t [dict get $jtot pass] \n
    dev::write [dev::path docs dev suite-counts.tsv] $text
}

dev::sub suite pages {
    Write the pages of the suite results: docs/dev/suite.md,
    docs/dev/suite-tests.tsv, docs/dev/suite-counts.tsv,
    docs/compatibility.md, docs/site/compat.json, and the chart of
    docs/site/index.html. With -run, run the suite first, with and without
    the JIT. Build the `ztcl` program first: zig build -Doptimize=ReleaseSafe
    suite-runner.
} {
    -dir      ""            "the folder of the logs (default with -run: a new folder in the temp folder)"
    -run      flag          "run all files with the suite runner, without and with the JIT, into the folder"
    -optimize ReleaseSafe   "the optimize mode of the build, for the page"
} {
    if {$run} {
        if {$dir eq ""} {
            set tmp [expr {[info exists ::env(TMPDIR)] ? $::env(TMPDIR) : "/tmp"}]
            set dir [string trim [exec mktemp -d $tmp/ztcl-suite-run.XXXXXX]]
        }
        file mkdir $dir
        set runner [dev::path zig-out bin ztcl-suite[expr {$::tcl_platform(platform) eq "windows" ? ".exe" : ""}]]
        # The two runs go one after the other: the http tests of the two runs
        # use the same local port.
        foreach {mode extra suffix} {plain {} {} jit -jit -jit} {
            catch {exec [dev::path dev] suite run -all {*}$extra -runner $runner \
                -out $dir/files$suffix.tsv -records $dir/tests$suffix.tsv > $dir/out$suffix.txt 2>@1}
            puts [lindex [split [string trimright [dev::read $dir/out$suffix.txt]] \n] end]
        }
        dev::write [file join $dir meta] "date\t[clock format [clock seconds] -format %Y-%m-%d -timezone :UTC]\ncommit\t[string trim [dev::git rev-parse --short HEAD]]\noptimize\t$optimize\n"
    } elseif {$dir eq ""} {
        dev::fail "suite pages: give -dir or -run"
    } elseif {![file exists [file join $dir meta]]} {
        dev::fail "suite pages: no meta in $dir"
    }
    dev::pages::suiteMd $dir
    set data [dev::pages::compatMd]
    dev::pages::chart $data [dev::path docs site index.html]
    puts "logs: $dir"
}
