# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# ./dev suite pages: writes the pages of the results of the Tcl 8.6.16
# suite and the Tcl 9.1.0 suite. From the logs of the runs, it writes
# docs/dev/suite.md, docs/dev/suite-tests.tsv, docs/dev/suite-counts.tsv,
# docs/dev/suite9-tests.tsv, and docs/dev/suite-counts-9.tsv. Then it calls
# the writers of suite/compat.tcl for docs/compatibility.md,
# docs/site/compat.json, the chart of docs/site/index.html, and the
# sentence with the two pass rates in README.md, docs/faq.md, and
# docs/language.md.
#
# How the page is made:
#
# 1. DIR has files.tsv and tests.tsv (the run with no JIT), files-jit.tsv
#    and tests-jit.tsv (the run with the JIT), and meta (date, commit,
#    optimize). files9.tsv, tests9.tsv, files9-jit.tsv, and tests9-jit.tsv
#    are the same runs of the Tcl 9.1.0 suite. With -run, the command
#    makes DIR with four runs of `./dev suite run -all`, one after the
#    other: the http tests of the runs use the same local port. With
#    -platforms, the command makes DIR from the runs of several platforms
#    (suite/combine.tcl).
# 2. tools/suite/suite-buckets.tsv puts each test that does not pass into a
#    bucket. The first rule that matches a test is its bucket: a kind
#    (skip, fail, unreached, or *), a glob for `file/test name`, a
#    regular expression for the detail, the bucket, and the reason. A
#    test with no rule is in the bucket `untriaged`. For the Tcl 9.1.0
#    suite, the rules of tools/suite/suite9-buckets.tsv come first, then
#    the rules of suite-buckets.tsv. tools/suite/suite9-scope.tsv has the
#    test count of each file of Tcl 9.1.0.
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
# The rules of the release rel (8 or 9). For 9, the rules of
# tools/suite/suite9-buckets.tsv come first.
proc dev::pages::rules {{rel 8}} {
    variable buckets
    set rules {}
    set names [expr {$rel == 9 ? {suite9-buckets.tsv suite-buckets.tsv} : {suite-buckets.tsv}}]
    foreach name $names {
        set n 0
        foreach line [lines [dev::path tools suite $name]] {
            incr n
            if {[string index $line 0] eq "#" || [string trim $line] eq ""} continue
            set c [split $line \t]
            if {[llength $c] != 5 || ![dict exists $buckets [lindex $c 3]]} {
                dev::fail "$name:$n: bad rule"
            }
            lappend rules $c
        }
    }
    return $rules
}

# The name of the platform of this host, for example linux-x86_64.
proc dev::pages::host {} {
    set os [switch -glob -- $::tcl_platform(os) {Darwin {set - macos} Windows* {set - windows} default {string tolower $::tcl_platform(os)}}]
    set cpu [string map {amd64 x86_64 aarch64 arm64} [string tolower $::tcl_platform(machine)]]
    return $os-$cpu
}

# The version of ztcl in build.zig.zon.
proc dev::pages::version {} {
    if {![regexp {\.version = "([^"]+)"} [dev::read [dev::path build.zig.zon]] - v]} {dev::fail "build.zig.zon: no version"}
    return $v
}

# Whether the version a is older than b. A version is 1.2.3 or
# 1.2.3-beta.4, and a beta is older than its release.
proc dev::pages::older {a b} {
    set keys [lmap v [list $a $b] {
        if {[scan $v %d.%d.%d-beta.%d x y z n] < 4} {set n 1000000}
        scan $v %d.%d.%d x y z
        list $x $y $z $n
    }]
    foreach i [lindex $keys 0] j [lindex $keys 1] {
        if {$i != $j} {return [expr {$i < $j}]}
    }
    return 0
}

# Fails when the pages are of an older version than the newest release. tags
# has the tags v*, the newest first, and json is docs/site/compat.json.
proc dev::pages::checkAge {tags json} {
    set tag [lindex [lsearch -all -inline -regexp $tags {^v[0-9]+\.[0-9]+\.[0-9]+(-beta\.[0-9]+)?$}] 0]
    if {$tag eq ""} {dev::fail "suite pages: no tag v*, so the last release is not known"}
    set have "a run with no version"
    set old 1
    if {[regexp {"version": "([^"]+)"} $json - have]} {
        set old [older $have [string range $tag 1 end]]
    }
    if {$old} {
        dev::fail "suite pages: the results of the suites are of $have, and the last release is $tag: run the suites on each platform, then ./dev suite pages -platforms"
    }
    puts "the results of the suites are of $have, and the last release is $tag"
}

# The files of a release (8 or 9): the suffix of the logs, the scope, the
# record of the tests, and the record of the counts.
proc dev::pages::files {rel} {
    if {$rel == 9} {
        return {log 9 scope suite9-scope.tsv tests suite9-tests.tsv counts suite-counts-9.tsv}
    }
    return {log "" scope suite-scope.tsv tests suite-tests.tsv counts suite-counts.tsv}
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

# Writes docs/dev/suite-tests.tsv, docs/dev/suite-counts.tsv, and
# docs/dev/suite.md from the logs in the folder d. With rel 9, it writes
# docs/dev/suite9-tests.tsv and docs/dev/suite-counts-9.tsv, and no page.
proc dev::pages::suiteMd {d {rel 8} {lower 0}} {
    variable buckets
    variable platforms
    set meta [loadMeta [file join $d meta]]
    set fs [files $rel]
    set lg [dict get $fs log]
    set rules [rules $rel]
    set scope [dict create]
    foreach c [rows [dev::path tools suite [dict get $fs scope]]] {
        lassign $c name sc count why
        dict set scope $name [list $sc [int $count] $why]
    }
    set files [loadFiles [file join $d files$lg.tsv]]
    set jfiles [loadFiles [file join $d files$lg-jit.tsv]]
    set tests [loadTests [file join $d tests$lg.tsv]]
    set jtests [loadTests [file join $d tests$lg-jit.tsv]]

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
    if {$rel == 8} {
        set out [page $meta $names $tot $jtot $btot $reasons $blocked $diffs $rowsOut $fails $skips]
        dev::write [dev::path docs dev suite.md] [join $out \n]\n
    }
    set text "# file\ttest\tinterpreter\tjit\tbucket\tdetail\n"
    foreach r $tsv {
        append text [join [lrange $r 0 4] \t] \t [cell [lindex $r 5] 200] \n
    }
    dev::write [dev::path docs dev [dict get $fs tests]] $text
    # The counts that the checks of the suite compare: the floors. A floor
    # only goes up (ztcl#2365). A count under its floor keeps the floor,
    # so the check fails until a change fixes the drop. With -lower, a
    # count can go down, for a test that left the suite.
    # The checks run on one platform, so the floors of combined runs are the
    # counts of the platform floorPlatform. With no run of it, they stay.
    set floors {}
    if {[dict size $platforms]} {
        set floors [dict get $platforms $rel floors]
        if {$floors eq ""} return
    }
    set path [dev::path docs dev [dict get $fs counts]]
    set old {}
    if {!$lower && [file exists $path]} {
        foreach line [split [dev::read $path] \n] {
            if {$line eq "" || [string index $line 0] eq "#"} continue
            lassign [split $line \t] f p jp
            dict set old $f [list $p $jp]
        }
    }
    set text "# file\tpass\tjit pass\n"
    set sum 0
    set jsum 0
    foreach r $rowsOut {
        set p [lindex $r 3]
        set jp [lindex $r 7]
        if {$floors ne ""} {lassign [get $floors [lindex $r 0] {0 0}] p jp}
        if {[dict exists $old [lindex $r 0]]} {
            lassign [dict get $old [lindex $r 0]] op ojp
            if {[string is integer -strict $op] && $op > $p} {set p $op}
            if {[string is integer -strict $ojp] && [string is integer -strict $jp] && $ojp > $jp} {set jp $ojp}
        }
        incr sum $p
        if {[string is integer -strict $jp]} {incr jsum $jp}
        append text [lindex $r 0] \t $p \t $jp \n
    }
    append text total \t $sum \t $jsum \n
    dev::write $path $text
}

dev::sub suite pages {
    Write the pages of the results of the Tcl 8.6.16 suite and the Tcl
    9.1.0 suite: docs/dev/suite.md, docs/dev/suite-tests.tsv,
    docs/dev/suite-counts.tsv, docs/dev/suite9-tests.tsv,
    docs/dev/suite-counts-9.tsv, docs/compatibility.md,
    docs/site/compat.json, the chart of docs/site/index.html, and the pass
    rates in README.md, docs/faq.md, and docs/language.md. The counts are
    floors: a floor only goes up. Only the nightly job runs this command
    and commits the files; a change does not edit them. With -run, run
    both suites first, with and without the JIT. Build the runner first:
    zig build -Dcext=true (the Debug `ztcl` program with the C API).
} {
    -dir      ""            "the folder of the logs (default with -run: a new folder in the temp folder)"
    -platforms ""           "the folder with one folder of logs for each platform; the pages show the combined results"
    -check    flag          "write nothing: fail when the pages are of an older version than the newest tag v*"
    -run      flag          "run all files of both suites with the suite runners, without and with the JIT, into the folder"
    -j        1             "with -run, the count of files that run at one time; 0 is one for each core"
    -optimize Debug         "the optimize mode of the build, for the page"
    -lower    flag          "let a floor of docs/dev/suite-counts*.tsv go down, for a test that left the suite"
} {
    if {$check} {
        dev::pages::checkAge [dev::git tag --list v* --sort=-creatordate] [dev::read [dev::path docs site compat.json]]
        return
    }
    set ::dev::pages::platforms {}
    if {$platforms ne ""} {
        if {$run || $dir ne ""} {dev::fail "suite pages: -platforms goes with no -dir and no -run"}
        set dir [string trim [exec mktemp -d [dev::tmpRoot]/ztcl-suite-run.XXXXXX]]
        try {
            dev::pages::combineRuns $platforms $dir
        } on error {msg opts} {
            file delete -force $dir
            return -options $opts $msg
        }
    } elseif {$run} {
        if {$dir eq ""} {
            set tmp [dev::tmpRoot]
            set dir [string trim [exec mktemp -d $tmp/ztcl-suite-run.XXXXXX]]
        }
        file mkdir $dir
        set x [expr {$::tcl_platform(platform) eq "windows" ? ".exe" : ""}]
        set runner [dev::path zig-out bin ztcl$x]
        set runner9 $runner
        # The runs go one after the other: the http tests of the runs use
        # the same local port. `sh` starts ./dev, as Windows starts no
        # shell script on its own (ztcl#2610).
        foreach {tag run extra suffix} [list \
                core-8-6-16 $runner {} {} core-8-6-16 $runner -jit -jit \
                core-9-1-0 $runner9 {} 9 core-9-1-0 $runner9 -jit 9-jit] {
            catch {exec sh [dev::path dev] suite run -all -pipeline 1 -j $j -tag $tag {*}$extra -runner $run \
                -out $dir/files$suffix.tsv -records $dir/tests$suffix.tsv > $dir/out$suffix.txt 2>@1}
            puts "$tag$extra: [lindex [split [string trimright [dev::read $dir/out$suffix.txt]] \n] end]"
        }
        dev::write [file join $dir meta] "date\t[clock format [clock seconds] -format %Y-%m-%d -timezone :UTC]\ncommit\t[string trim [dev::git rev-parse --short HEAD]]\noptimize\t$optimize\nplatform\t[dev::pages::host]\nversion\t[dev::pages::version]\n"
    } elseif {$dir eq ""} {
        dev::fail "suite pages: give -dir, -platforms, or -run"
    } elseif {![file exists [file join $dir meta]]} {
        dev::fail "suite pages: no meta in $dir"
    }
    # The run of Tcl 9.1.0 goes first: the page of 8.6.16 reads its counts.
    if {[file exists [file join $dir files9.tsv]]} {dev::pages::suiteMd $dir 9 $lower}
    dev::pages::suiteMd $dir 8 $lower
    set data [dev::pages::compatMd]
    dev::pages::chart $data [dev::path docs site index.html]
    dev::pages::rates $data
    puts "logs: $dir"
}
