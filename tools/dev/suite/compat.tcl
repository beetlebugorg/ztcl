# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The pages of the compatibility of ztcl with the Tcl 8.6.16 suite and the
# Tcl 9.1.0 suite, written by ./dev suite pages (suite/pages.tcl calls
# these procs after it writes docs/dev/suite-tests.tsv and
# docs/dev/suite9-tests.tsv):
#
#   docs/compatibility.md   the totals, the results, and the open tests by
#                           area and by file
#   docs/site/compat.json   the same counts, in the shape of
#                           docs/dev/compat-chart.md
#   docs/site/index.html    the chart between the markers
#                           `compat-chart:start` and `compat-chart:end`
#
# Each test goes into one result: pass, one of the open buckets (bug,
# feature, message, untriaged), or one of the buckets that do not apply
# (internals, tcl, platform, design). A test that did not run because its
# file stopped early has no line in suite-tests.tsv. Its count is the test
# count of tools/suite/suite-scope.tsv minus the lines of the file, and the first
# rule of kind `unreached` or `*` in tools/suite/suite-buckets.tsv, with no
# regular expression, gives its bucket. tools/suite/suite-areas.tsv gives the
# area of each file of Tcl 8.6.16.
#
# The two suites use the same rule for the pass rate: the tests that pass,
# divided by the tests that apply. For Tcl 9.1.0, the record is
# docs/dev/suite9-tests.tsv, the scope is tools/suite/suite9-scope.tsv,
# and the rules of tools/suite/suite9-buckets.tsv come before the rules of
# suite-buckets.tsv. The page has its totals and its files.

namespace eval dev::pages {
    # Key, label, group, meaning. The order is the order of the chart.
    variable results {
        pass "Pass" pass "The test passes."
        bug "Bug" open "A bug in ztcl."
        feature "Missing feature" open "ztcl does not have the command or the option yet."
        message "Message differs" open "The error message or the `-errorcode` differs from Tcl."
        untriaged "Not triaged" open "No rule of `tools/suite/suite-buckets.tsv` matches the test yet."
        internals "Tcl internals" na "The test needs a C test command or the memory debugger of the Tcl test binary."
        tcl "Skipped by tclsh too" na "tclsh 8.6.16 on Linux skips the test too, for example `knownBug` and `emptyTest`."
        platform "Other platform" na "The test is for Windows or macOS, or needs a property of the host."
        design "Absent by design" na "The test checks a part of Tcl that ztcl leaves out on purpose, such as the bytecode assembler."
    }
    variable issues "https://github.com/beetlebugorg/ztcl/issues?q=is%3Aissue%20is%3Aopen%20label%3A%22area%3A%20Compatibility%22"
}

proc dev::pages::pct {a b} {
    if {$b} {return "[format %.1f [expr {100.0 * $a / $b}]] %"}
    return -
}

# The bucket of the tests of a file that did not run.
proc dev::pages::unreachedBucket {rules fname} {
    foreach rule $rules {
        lassign $rule kind glob rx bucket
        if {$kind in {unreached *} && [string match $glob $fname/*] && $rx eq ""} {return $bucket}
    }
    return untriaged
}

# Compares {name open apply}: the lowest pass rate first, so the worst
# file is at the top; then the larger open, then the name. A row with no
# test that applies goes last.
proc dev::pages::byRate {a b} {
    lassign $a na oa aa
    lassign $b nb ob ab
    if {($aa == 0) != ($ab == 0)} {return [expr {$aa == 0 ? 1 : -1}]}
    if {$aa > 0} {
        set d [expr {double($aa - $oa) / $aa - double($ab - $ob) / $ab}]
        if {$d != 0} {return [expr {$d < 0 ? -1 : 1}]}
    }
    set d [expr {$ob - $oa}]
    if {$d != 0} {return [expr {$d < 0 ? -1 : 1}]}
    string compare $na $nb
}

# JSON text of a value in the layout of Python json.dump(indent=1).
# A value is {s TEXT}, {n NUMBER}, {a {VALUE...}}, or {o {KEY VALUE...}}.
proc dev::pages::json {v {depth 0}} {
    lassign $v type body
    set pad [string repeat " " [expr {$depth + 1}]]
    switch $type {
        s {
            set s [string map [list \\ \\\\ \" \\\" \n \\n \r \\r \t \\t \b \\b \f \\f] $body]
            set r ""
            foreach ch [split $s ""] {
                scan $ch %c c
                if {$c >= 0x20 && $c <= 0x7f} {
                    append r $ch
                } elseif {$c > 0xffff} {
                    set c [expr {$c - 0x10000}]
                    append r [format {\u%04x\u%04x} [expr {0xd800 + ($c >> 10)}] [expr {0xdc00 + ($c & 0x3ff)}]]
                } else {
                    append r [format {\u%04x} $c]
                }
            }
            return \"$r\"
        }
        n {return $body}
        a {
            if {![llength $body]} {return "\[\]"}
            return "\[\n$pad[join [lmap e $body {json $e [expr {$depth + 1}]}] ",\n$pad"]\n[string repeat " " $depth]\]"
        }
        o {
            if {![llength $body]} {return "\{\}"}
            set items [lmap {k e} $body {string cat [json [list s $k]] ": " [json $e [expr {$depth + 1}]]}]
            return "\{\n$pad[join $items ",\n$pad"]\n[string repeat " " $depth]\}"
        }
    }
}

# Counts the tests of each file of the release rel (8 or 9) by result:
# file -> result -> count.
proc dev::pages::countResults {{rel 8}} {
    variable results
    set fs [files $rel]
    set rules [rules $rel]
    set zero [dict create]
    foreach {k l g m} $results {dict set zero $k 0}
    set scope [dict create]
    foreach c [rows [dev::path tools suite [dict get $fs scope]]] {dict set scope [lindex $c 0] [int [lindex $c 2]]}
    set per [dict create]
    dict for {f n} $scope {dict set per $f $zero}
    foreach c [rows [dev::path docs dev [dict get $fs tests]]] {
        set fname [lindex $c 0]
        set bucket [lindex $c 4]
        if {![dict exists $per $fname]} {dict set per $fname $zero}
        set k [expr {[lindex $c 2] eq "pass" ? "pass" : ($bucket ne "" ? $bucket : "untriaged")}]
        dict set per $fname $k [expr {[dict get $per $fname $k] + 1}]
    }
    dict for {fname n} $scope {
        set ran [tcl::mathop::+ {*}[dict values [dict get $per $fname]]]
        if {$n > $ran} {
            set k [unreachedBucket $rules $fname]
            dict set per $fname $k [expr {[dict get $per $fname $k] + $n - $ran}]
        }
    }
    return $per
}

# The applicable count and the open count of a dict of results.
proc dev::pages::summary {c} {
    set open 0
    foreach k {bug feature message untriaged} {incr open [dict get $c $k]}
    list [expr {[dict get $c pass] + $open}] $open
}

# The totals of a dict of results of each file: a dict with files, total,
# apply (the tests that apply), na, pass, open, and the count of each
# result.
proc dev::pages::totals {per} {
    variable results
    set tot [dict create files [dict size $per]]
    foreach {k l g m} $results {
        set n 0
        dict for {f c} $per {incr n [dict get $c $k]}
        dict set tot $k $n
    }
    set total 0
    foreach {k l g m} $results {incr total [dict get $tot $k]}
    set na 0
    foreach k {internals tcl platform design} {incr na [dict get $tot $k]}
    set open 0
    foreach k {bug feature message untriaged} {incr open [dict get $tot $k]}
    dict merge $tot [dict create total $total apply [expr {$total - $na}] na $na open $open]
}

# The lines of the section of the Tcl 9.1.0 suite of docs/compatibility.md.
proc dev::pages::section9 {per t} {
    variable results
    set used [lmap k {bug feature message untriaged} {if {![dict get $t $k] && $k eq "untriaged"} continue; set k}]
    set label [dict create]
    foreach {k l g m} $results {dict set label $k $l}
    set heads [join [lmap k $used {dict get $label $k}] " | "]
    set dashes [string repeat "--:|" [llength $used]]
    set out {}
    lappend out "## Tcl 9.1.0" ""
    lappend out "ztcl runs the test suite of Tcl 9.1.0 with `--tcl 9.1`: [dict get $t files] files with [commas [dict get $t total]] tests. The results and the rule of the pass rate are the same as for Tcl 8.6.16. [commas [dict get $t na]] of the tests do not apply to ztcl. Of the [commas [dict get $t apply]] tests that apply, [commas [dict get $t pass]] pass ([pct [dict get $t pass] [dict get $t apply]]) and [commas [dict get $t open]] are open. \[suite9-tests.tsv\](https://github.com/beetlebugorg/ztcl/blob/main/docs/dev/suite9-tests.tsv) has one line for each test." ""
    lappend out "| Tests | Count | Share of all tests |" "|---|--:|--:|"
    lappend out "| All tests | [commas [dict get $t total]] | 100 % |"
    lappend out "| Tests that apply | [commas [dict get $t apply]] | [pct [dict get $t apply] [dict get $t total]] |"
    lappend out "| Pass | [commas [dict get $t pass]] | [pct [dict get $t pass] [dict get $t total]] |"
    lappend out "| Open | [commas [dict get $t open]] | [pct [dict get $t open] [dict get $t total]] |"
    lappend out "| Do not apply | [commas [dict get $t na]] | [pct [dict get $t na] [dict get $t total]] |" ""
    lappend out "The table has the files of Tcl 9.1.0 with an open test, with the lowest pass rate first." ""
    lappend out "| File | Apply | Pass | $heads | Pass % |" "|---|--:|--:|${dashes}--:|"
    set rows [lsort -command byRate [lmap {f c} $per {lassign [summary $c] ap op; list $f $op $ap}]]
    foreach r $rows {
        lassign $r f op app
        if {!$op} continue
        set c [dict get $per $f]
        lappend out "| `$f` | [commas $app] | [commas [dict get $c pass]] | [join [lmap k $used {commas [dict get $c $k]}] " | "] | [pct [dict get $c pass] $app] |"
    }
    lappend out ""
    return $out
}

# Writes docs/compatibility.md and docs/site/compat.json, and returns the
# data of the chart, as a dict.
proc dev::pages::compatMd {} {
    variable results
    variable issues
    set area [dict create]
    foreach c [rows [dev::path tools suite suite-areas.tsv]] {dict set area [lindex $c 0] [lindex $c 1]}
    set per [countResults]
    set missing [lsort [lmap f [dict keys $per] {if {[dict exists $area $f]} continue; set f}]]
    if {[llength $missing]} {dev::fail "tools/suite/suite-areas.tsv has no area for [join $missing {, }]"}
    set open {bug feature message untriaged}
    set na {internals tcl platform design}
    set label [dict create]
    foreach {k l g m} $results {dict set label $k $l}
    set tot [dict create]
    foreach {k l g m} $results {
        set n 0
        dict for {f c} $per {incr n [dict get $c $k]}
        dict set tot $k $n
    }
    set total [tcl::mathop::+ {*}[dict values $tot]]
    set nap 0
    foreach k $na {incr nap [dict get $tot $k]}
    set applicable [expr {$total - $nap}]
    set opened 0
    foreach k $open {incr opened [dict get $tot $k]}
    set npass [dict get $tot pass]
    set t9 {}
    if {[file exists [dev::path docs dev suite9-tests.tsv]]} {
        set per9 [countResults 9]
        set t9 [totals $per9]
    }

    set areas [dict create]
    dict for {f c} $per {
        set a [dict get $area $f]
        if {![dict exists $areas $a]} {
            dict set areas $a [dict merge [dict create files 0] [dict map {k v} $c {set v 0}]]
        }
        set x [dict get $areas $a]
        dict incr x files
        dict for {k v} $c {dict incr x $k $v}
        dict set areas $a $x
    }
    set areaRows [lsort -command byRate [lmap {n a} $areas {lassign [summary $a] ap op; list $n $op $ap}]]
    set fileRows [lsort -command byRate [lmap {f c} $per {lassign [summary $c] ap op; list $f $op $ap}]]
    set used [lmap k $open {if {![dict get $tot $k] && $k eq "untriaged"} continue; set k}]

    set run {}
    set m [regexp -inline {Run on (\S+) at commit `([0-9a-f]+)`(?:, version ([^\s,]+))?} [dev::read [dev::path docs dev suite.md]]]
    if {$m ne ""} {
        set run [list date [lindex $m 1] commit [lindex $m 2]]
        if {[lindex $m 3] ne ""} {lappend run version [lindex $m 3]}
    }

    # The data of the chart.
    set res {}
    set resJson {}
    foreach {k l g m} $results {
        if {[dict get $tot $k] || $k ne "untriaged"} {
            lappend res [dict create key $k label $l group $g count [dict get $tot $k]]
            lappend resJson [list o [list key [list s $k] label [list s $l] group [list s $g] count [list n [dict get $tot $k]]]]
        }
    }
    set areaData {}
    set areaJson {}
    foreach r $areaRows {
        set n [lindex $r 0]
        set a [dict get $areas $n]
        lassign [summary $a] app op
        lappend areaData [dict create name $n open $op]
        set counts [lmap k $used {list $k [list n [dict get $a $k]]}]
        lappend areaJson [list o [list name [list s $n] files [list n [dict get $a files]] applicable [list n $app] pass [list n [dict get $a pass]] open [list n $op] counts [list o [concat {*}$counts]]]]
    }
    set runJson [list o [concat {*}[lmap {k v} $run {list $k [list s $v]}]]]
    set also {}
    set alsoJson {}
    if {[llength $t9]} {
        lappend also [dict create suite {Tcl 9.1.0} total [dict get $t9 total] applicable [dict get $t9 apply] pass [dict get $t9 pass]]
        lappend alsoJson [list o [list suite {s {Tcl 9.1.0}} files [list n [dict get $t9 files]] total [list n [dict get $t9 total]] applicable [list n [dict get $t9 apply]] pass [list n [dict get $t9 pass]]]]
    }
    set data [list o [list \
        suite {s {Tcl 8.6.16}} files [list n [dict size $per]] total [list n $total] \
        applicable [list n $applicable] pass [list n $npass] run $runJson \
        page {s compatibility/} results [list a $resJson] areas [list a $areaJson] \
        also [list a $alsoJson]]]
    dev::write [dev::path docs site compat.json] [json $data]\n

    set out {}
    set when ""
    if {[llength $run]} {set when " The run is from [dict get $run date], at commit `[dict get $run commit]`[expr {[dict exists $run version] ? ", version [dict get $run version]" : ""}]."}
    lappend out "# Compatibility" ""
    lappend out "ztcl runs the test suite of Tcl 8.6.16: [dict size $per] files with [commas $total] tests.$when [commas $nap] of the tests do not apply to ztcl. Of the [commas $applicable] tests that apply, [commas $npass] pass ([pct $npass $applicable]) and [commas $opened] are open." ""
    if {[llength $t9]} {
        lappend out "ztcl also runs the test suite of Tcl 9.1.0: [dict get $t9 files] files with [commas [dict get $t9 total]] tests. Of the [commas [dict get $t9 apply]] tests that apply, [commas [dict get $t9 pass]] pass ([pct [dict get $t9 pass] [dict get $t9 apply]]). \[Tcl 9.1.0\](#tcl-910) has its totals and its files." ""
        lappend out "| Suite | Tests | Apply | Pass | Pass rate |" "|---|--:|--:|--:|--:|"
        lappend out "| Tcl 8.6.16 | [commas $total] | [commas $applicable] | [commas $npass] | [pct $npass $applicable] |"
        lappend out "| Tcl 9.1.0 | [commas [dict get $t9 total]] | [commas [dict get $t9 apply]] | [commas [dict get $t9 pass]] | [pct [dict get $t9 pass] [dict get $t9 apply]] |" ""
        lappend out "The pass rate is the count of the tests that pass, divided by the count of the tests that apply." ""
        if {[exemptText] ne ""} {lappend out [exemptText] ""}
    }
    lappend out {*}[platformSection]
    lappend out "A test is open when it applies and does not pass. Each open test is a bug, a missing feature, or a message that differs." ""
    lappend out "## Totals" "" "| Tests | Count | Share of all tests |" "|---|--:|--:|"
    lappend out "| All tests | [commas $total] | 100 % |"
    lappend out "| Tests that apply | [commas $applicable] | [pct $applicable $total] |"
    lappend out "| Pass | [commas $npass] | [pct $npass $total] |"
    lappend out "| Open | [commas $opened] | [pct $opened $total] |"
    lappend out "| Do not apply | [commas $nap] | [pct $nap $total] |" ""
    lappend out "## What each result means" "" "| Result | Applies | Meaning | Tests |" "|---|---|---|--:|"
    foreach {k l g m} $results {
        if {[dict get $tot $k] || $k ne "untriaged"} {
            lappend out "| $l | [expr {$g eq "na" ? "No" : "Yes"}] | $m | [commas [dict get $tot $k]] |"
        }
    }
    set heads [join [lmap k $used {dict get $label $k}] " | "]
    set dashes [string repeat "--:|" [llength $used]]
    lappend out "" "## Open tests by area" ""
    lappend out "Each test file has one area in `tools/suite/suite-areas.tsv`. The table has the areas with the lowest pass rate first." ""
    lappend out "| Area | Files | Apply | Pass | $heads | Pass % |" "|---|--:|--:|--:|${dashes}--:|"
    foreach r $areaRows {
        set n [lindex $r 0]
        set a [dict get $areas $n]
        set app [lindex [summary $a] 0]
        lappend out "| $n | [dict get $a files] | [commas $app] | [commas [dict get $a pass]] | [join [lmap k $used {commas [dict get $a $k]}] " | "] | [pct [dict get $a pass] $app] |"
    }
    lappend out "" "## Open tests by file" ""
    lappend out "The table has the files with the lowest pass rate first, so the worst file is at the top. A file with no test that applies has a dash in the column Pass % and comes last." ""
    lappend out "| File | Area | Apply | Pass | $heads | Pass % |" "|---|---|--:|--:|${dashes}--:|"
    foreach r $fileRows {
        set f [lindex $r 0]
        set c [dict get $per $f]
        set app [lindex [summary $c] 0]
        lappend out "| `$f` | [dict get $area $f] | [commas $app] | [commas [dict get $c pass]] | [join [lmap k $used {commas [dict get $c $k]}] " | "] | [pct [dict get $c pass] $app] |"
    }
    lappend out ""
    if {[llength $t9]} {lappend out {*}[section9 $per9 $t9]}
    lappend out "## Each test" ""
    lappend out "\[The suite results\](https://github.com/beetlebugorg/ztcl/blob/main/docs/dev/suite.md) list each test that does not pass, with its result and the rule of its bucket. \[suite-tests.tsv\](https://github.com/beetlebugorg/ztcl/blob/main/docs/dev/suite-tests.tsv) has one line for each test." ""
    lappend out "The \[issues with the label `area: Compatibility`\]($issues) track the work on the open tests." ""
    lappend out "## Run the suite" ""
    lappend out "The repository has no copy of the tests. `./dev suite run` fetches the Tcl source at the tag `core-8-6-16`. Build the `ztcl` program, then run all files:" ""
    lappend out "```sh" "zig build -Dcext=true" "./dev suite run -tag core-8-6-16 -all -j 0" "```" ""
    lappend out "The default tag `core-9-1-0` runs the suite of Tcl 9.1.0, with the test commands of the C API:" ""
    lappend out "```sh" "zig build -Dcext=true" "./dev suite run -all -j 0" "```" ""
    lappend out "To make this page again, run `./dev suite pages -run`. It runs both suites with and without the JIT, and then writes this page and the pages of the suite results."
    dev::write [dev::path docs compatibility.md] [join $out \n]\n
    return [dict create total $total applicable $applicable pass $npass suite {Tcl 8.6.16} \
        page compatibility/ results $res areas $areaData also $also]
}
