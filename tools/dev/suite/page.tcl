# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The text of docs/dev/suite.md: dev::pages::page makes the lines of the
# page from the counts that dev::pages::suiteMd (pages.tcl) collects. The
# page has the totals, the buckets, the reasons, the tests that block the
# bucket `internals`, the tests with a different result in the JIT run,
# each file, and each test that does not pass.

# The text of the page of the results, as a list of lines.
proc dev::pages::page {meta names tot jtot btot reasons blocked diffs rowsOut fails skips} {
    variable buckets
    variable platforms
    set out {}
    lappend out "# Tcl 8.6.16 suite results" ""
    lappend out "`./dev suite pages` makes this page. Do not edit it by hand. Run on [get $meta date ?] at commit `[get $meta commit ?]`[expr {[get $meta version ""] ne "" ? ", version [dict get $meta version][expr {[string first , [get $meta platform ""]] >= 0 ? ", on [dict get $meta platform]" : ""}]" : ""}], with the `ztcl` program `zig-out/bin/ztcl --test-commands` ([get $meta optimize ?]) on all [llength $names] test files. `docs/dev/suite-tests.tsv` has one line for each test." ""
    lappend out "A test is applicable when it is outside the buckets `design`, `platform`, `internals`, and `tcl`. The goal of issue 244 is a pass for each applicable test." ""
    lappend out "## Totals" "" "| Run | Total | Pass | Fail | Skip | Unreached |" "|---|---|---|---|---|---|"
    lappend out "| Interpreter | [commas [dict get $tot total]] | [commas [dict get $tot pass]] | [commas [dict get $tot fail]] | [commas [dict get $tot skip]] | [commas [dict get $tot unreached]] |"
    set jun [expr {[dict get $tot total] - [dict get $jtot pass] - [dict get $jtot fail] - [dict get $jtot skip]}]
    lappend out "| JIT (`-j`) | [commas [dict get $tot total]] | [commas [dict get $jtot pass]] | [commas [dict get $jtot fail]] | [commas [dict get $jtot skip]] | [commas $jun] |" ""
    lappend out "Unreached is the test count of `tools/suite/suite-scope.tsv` minus the tests that ran: the file stopped before them." ""
    set w9 [dev::path docs dev suite-counts-9.tsv]
    if {[file exists $w9] && [file exists [dev::path docs dev suite9-tests.tsv]]} {
        set c9 [dict create]
        foreach line [lines $w9] {
            if {[string index $line 0] eq "#" || [string trim $line] eq ""} continue
            lassign [split $line \t] n p jp
            dict set c9 $n [list [int $p] [int $jp]]
        }
        set jpass [lindex [dict get $c9 total] 1]
        if {[dict exists $platforms 9 jpass]} {set jpass [dict get $platforms 9 jpass]}
        lappend out "## Tcl 9.1.0" ""
        set t9 [totals [countResults 9]]
        lappend out "`./dev suite pages -run` runs the [dict get $t9 files] test files of Tcl 9.1.0 with `--tcl 9.1`, with and without the JIT. `docs/dev/suite9-tests.tsv` has one line for each test, and `docs/dev/suite-counts-9.tsv` has the pass count of each file. The scheduled CI run checks the counts. The counts do not compare with the counts of 8.6.16: the files differ." ""
        lappend out "| Run | Total | Apply | Pass | Pass rate |" "|---|---|---|---|---|"
        lappend out "| Interpreter | [commas [dict get $t9 total]] | [commas [dict get $t9 apply]] | [commas [dict get $t9 pass]] | [pct [dict get $t9 pass] [dict get $t9 apply]] |"
        lappend out "| JIT (`-j`) | [commas [dict get $t9 total]] | [commas [dict get $t9 apply]] | [commas $jpass] | [pct $jpass [dict get $t9 apply]] |" ""
        if {[dict size $platforms]} {
            lappend out "The counts are of the combined records of the platforms. `docs/dev/suite-counts-9.tsv` has the counts of linux-x86_64 only, for the checks." ""
        } else {
            lappend out "The pass count of the interpreter comes from the records of the tests, as on the page Compatibility. The pass count of the JIT comes from the summary line of each file. A file that stops before its summary line has no count there." ""
        }
        lappend out "A test applies when it is outside the buckets `design`, `platform`, `internals`, and `tcl`, as for 8.6.16. The rules of `tools/suite/suite9-buckets.tsv` come before the rules of `tools/suite/suite-buckets.tsv`. `tools/suite/suite9-scope.tsv` has the test count of each file." ""
        lappend out "The test commands of the C API run in the `ztcl` program of `zig build -Dcext=true`, with `--test-commands`. The stand-ins are in `src/cli/testcmds_capi.zig`." ""
        lappend out "These commands of the Tcl test binary check the internal forms of values in Tcl, which ztcl does not have. They have no stand-in, by design, and their tests stay skipped. The counts are of the run of all 176 files at commit `1e9c2a38`." ""
        lappend out "| Command | Skipped tests | What the tests check |" "|---|---|---|"
        lappend out "| `testobj` | 9,691 | The type, the reference count, and the shimmer of a Tcl_Obj: listTypes.test asserts the abstract list types of Tcl 9 (arithseries, repeatedList, reversedList, and a list with a span). ztcl has one form of a list. |"
        lappend out "| `testmsb` | 422 | TclMSB, the most significant bit of an integer, an internal function. |"
        lappend out "| `testhashsystemhash` | 299 | A hash table on the system allocator. |"
        lappend out "| `testlistrep` | 227 | The store, the span, and the slots of the list form of Tcl 9. |"
        lappend out "| `testlistapi` | 163 | The functions of the abstract list types of Tcl 9. |" ""
    }
    lappend out "## Buckets" "" "The tests of the interpreter run that do not pass, by bucket." ""
    lappend out "| Bucket | Meaning | Tests |" "|---|---|---|"
    set na 0
    foreach {b m} $buckets {
        lappend out "| `$b` | $m | [commas [dict get $btot $b]] |"
        if {$b in {design platform internals tcl}} {incr na [dict get $btot $b]}
    }
    set applicable [expr {[dict get $tot total] - $na}]
    set rate [expr {$applicable ? 100.0 * [dict get $tot pass] / $applicable : 0.0}]
    lappend out "" "Applicable tests: [commas $applicable]. Pass rate of the applicable tests: [format %.1f $rate] %." ""
    lappend out "## Reasons" ""
    lappend out "The tests of the buckets `bug`, `feature`, `message`, and `untriaged`, by the reason of their rule in `tools/suite/suite-buckets.tsv`." ""
    lappend out "| Bucket | Reason | Tests |" "|---|---|---|"
    set items [lmap {k n} $reasons {list {*}$k $n}]
    foreach it [lsort -command byReason $items] {
        lassign $it b bw n
        if {$b in {bug feature message untriaged}} {
            set why [expr {$bw eq "" ? "(no rule)" : $bw}]
            lappend out "| `$b` | [cell $why] | [commas $n] |"
        }
    }
    lappend out "" "## Internals by test command" ""
    lappend out "The tests of the bucket `internals`, by the command of the Tcl test binary that blocks them (issue 480). The path is from `tools/suite/suite-internals.tsv`: `C package` is Tcl's own test command, built as a C package on the stubs of ztcl; `runner` is a stand-in in `tools/build/suite_cmds.zig`; `design` tests check the internal layout of Tcl. The other commands are in one line, and a test with no command name is in the line of its file." ""
    lappend out "| Command | Tests | Path | What the tests check |" "|---|---|---|---|"
    set known [dict create]
    foreach r [rows [dev::path tools suite suite-internals.tsv]] {dict set known [lindex $r 0] $r}
    set rest 0
    set restCmds 0
    set items [lmap {k n} $blocked {list $n $k}]
    foreach it [lsort -command byCount $items] {
        lassign $it n k
        if {[dict exists $known $k]} {
            set r [dict get $known $k]
            lappend out "| `$k` | [commas $n] | [lindex $r 1] | [cell [lindex $r 2] 200] |"
        } elseif {[string match (other* $k]} {
            lappend out "| [string range $k 1 end-1] | [commas $n] | C package | Tests of the C API in a file of the bucket. |"
        } else {
            incr rest $n
            incr restCmds
        }
    }
    if {$rest} {
        lappend out "| [commas $restCmds] other commands | [commas $rest] | C package | Other functions of the C API, one command for each. |"
    }
    lappend out "" "## JIT differences" ""
    if {[llength $diffs]} {
        lappend out "Tests with a different result in the JIT run. `socket.test`, `io.test`, and `chanio.test` have timing tests that can change between two runs of one mode. `tools/suite.sh` runs `socket.test`, and `chanio.test` after a failure of `chan-io-36.1`, one more time and keeps the run with more passes. The leak tests of `memory` read the live bytes of the heap, and these change between two runs." ""
        lappend out "| File | Test | Interpreter | JIT |" "|---|---|---|---|"
        foreach d $diffs {
            lassign $d fname name a b
            lappend out "| $fname | [cell $name] | $a | $b |"
        }
    } else {
        lappend out "Each test has the same result in the two runs."
    }
    lappend out "" "## Files" ""
    lappend out "| File | Scope | Total | Pass | Fail | Skip | Unreached | JIT pass | JIT fail | JIT skip |" "|---|---|---|---|---|---|---|---|---|---|"
    foreach r $rowsOut {
        lappend out "| [join [list [lindex $r 0] [lindex $r 1] {*}[lmap v [lrange $r 2 end] {commas $v}]] " | "] |"
    }
    lappend out "" "## Tests that do not pass" ""
    lappend out "Each failure has its own line. Skips are grouped by the constraint that stopped them."
    foreach fname $names {
        if {![dict exists $fails $fname] && ![dict exists $skips $fname]} continue
        lappend out "" "### $fname"
        if {[dict exists $fails $fname]} {
            lappend out "" "| Test | Bucket | Result (start) |" "|---|---|---|"
            foreach f [dict get $fails $fname] {
                lassign $f name b bw detail
                lappend out "| [cell $name 40] | `$b`[expr {$bw ne "" ? ": [cell $bw 60]" : ""}] | [cell $detail] |"
            }
        }
        if {[dict exists $skips $fname]} {
            lappend out "" "| Skipped by | Tests | Bucket |" "|---|---|---|"
            foreach s [dict get $skips $fname] {
                lassign $s detail n b bw
                lappend out "| [cell $detail 60] | $n | `$b`[expr {$bw ne "" ? ": [cell $bw 80]" : ""}] |"
            }
        }
    }
    return $out
}
