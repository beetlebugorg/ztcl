# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# ./dev suite table: writes docs/dev/compatibility.md, one row for each test
# file of tools/suite/suite-scope.tsv, from two logs of `./dev suite run -all -out`.
#
# The full log is a run with the test commands of src/cli/testcmds.zig
# (`ztcl --test-commands`). The plain log is a run without them
# (`./dev suite run -plain`). The
# column "Stand-in" is the difference in passes.
#
# tools/suite/suite-scope.tsv has the scope, the reason, and the test count of
# each file. The total of a file is the larger of that count and the tests
# that ran. A test that did not pass or fail is blocked: a false constraint
# stopped it, or the file stopped before it.

dev::sub suite table {
    Write docs/dev/compatibility.md from a full log and a plain log of
    `suite run -out`.
} {
    -out  "" "the file to write (default: the output)"
    full  "" "the log of the run with the suite runner"
    plain "" "the log of the run with the default `ztcl` program"
} {
    set text [dev::pages::table $full $plain]
    if {$out eq ""} {puts -nonewline $text} else {dev::write $out $text}
}

namespace eval dev::pages {
    variable scopeNames {in "In scope" decide "Optional or host" na "Cannot apply"}
    variable tableHead {# Compatibility with the Tcl 8.6.16 tests

This page lists each of the 152 test files of Tcl 8.6.16. `./dev suite table` makes it from a run of `tools/suite.sh -a`. The repository has no copy of the tests.

## How to read the counts

- **Total** is the number of tests in the file. `tools/suite/suite-count.tcl` counts the `test` calls in a safe tclsh, and a text search counts the test lines. The table uses the larger count, or the count of tests that ran if that is larger.
- **Pass** and **Fail** are results of ztcl with the stand-in `tools/suite/tcltest.tcl`, on the suite runner.
- **Stand-in** is the part of Pass that needs a test command of `tools/build/suite_cmds.zig`. These commands call real ztcl code. They are only in the suite runner, and the library and the default runner do not have them.
- **Blocked** is Total minus Pass minus Fail. A blocked test did not run, so it is not a pass. A false constraint blocked it, or the file stopped before it (`unreached`).
- **Blocked by** gives the largest constraints and their counts. Tcl also skips some of these, for example `knownBug` and `emptyTest`.

## Scopes

- **In scope:** the language and the core commands.
- **Optional or host:** tests of commands that the default interpreter omits. `clock`, `package`, `interp`, channels, `file`, `socket`, `exec`, `thread`, and the event loop are optional capabilities that the suite turns on. The suite stays offline: `socket` has the `loopback` policy, and `exec` runs only programs of a fixed list in the root folder of the test file. The `tclsh` of the tests is the ztcl runner. ztcl has no `http` package yet.
- **Cannot apply:** tests of the C API through the `test*` commands of the Tcl test binary, and tests for Windows or macOS only.

## Totals

| Scope | Files | Total | Pass | Stand-in | Fail | Blocked | Pass rate | Rate with no stand-in |
|---|---|---|---|---|---|---|---|---|
}
}

# The text of the page.
proc dev::pages::table {full plain} {
    variable scopeNames
    variable tableHead
    set scope [dict create]
    foreach c [rows [dev::path tools suite suite-scope.tsv]] {
        lassign $c name sc count why
        dict set scope $name [list $sc [int $count] $why]
    }
    set runs [dict create]
    set reasons [dict create]
    foreach line [lines $full] {
        set c [split $line \t]
        if {[llength $c] == 4 && [lindex $c 1] eq "skipped"} {
            dict lappend reasons [lindex $c 0] [list [int [lindex $c 3]] [lindex $c 2]]
        } elseif {[llength $c] == 5} {
            dict set runs [lindex $c 0] [list [int [lindex $c 1]] [int [lindex $c 2]] [int [lindex $c 3]] [lindex $c 4]]
        }
    }
    set missing [lsort [concat \
        [lmap f [dict keys $runs] {if {[dict exists $scope $f]} continue; set f}] \
        [lmap f [dict keys $scope] {if {[dict exists $runs $f]} continue; set f}]]]
    if {[llength $missing]} {dev::fail "files without a scope or a run: [join $missing { }]"}
    set plainRuns [dict create]
    foreach line [lines $plain] {
        set c [split $line \t]
        if {[llength $c] == 5} {dict set plainRuns [lindex $c 0] [int [lindex $c 1]]}
    }
    set rows [dict create in {} decide {} na {}]
    foreach name [lsort [dict keys $scope]] {
        lassign [dict get $scope $name] sc count why
        lassign [dict get $runs $name] p x s rc
        set total [expr {max($count, $p + $x + $s)}]
        set blocked [expr {$total - $p - $x}]
        set top [lrange [lsort -command byCount [get $reasons $name {}]] 0 2]
        set cons [join [lmap r $top {
            lassign $r n w
            if {[string first | $w] >= 0 || [string length $w] >= 40} continue
            string cat `$w` " " $n
        }] ", "]
        set unreached [expr {$total - $p - $x - $s}]
        if {$unreached} {
            if {$cons ne ""} {append cons ", "}
            append cons "unreached $unreached"
        }
        dict lappend rows $sc [list $name $total $p $x $blocked $cons $why [expr {max($p - [get $plainRuns $name 0], 0)}]]
    }
    set text $tableHead
    set grand {0 0 0 0 0 0}
    foreach sc {in decide na} {
        set r [dict get $rows $sc]
        set sums {}
        foreach i {1 2 3 4 7} {
            set n 0
            foreach v $r {incr n [lindex $v $i]}
            lappend sums $n
        }
        lassign $sums t p x b st
        set grand [lmap g $grand v [list [llength $r] $t $p $x $b $st] {expr {$g + $v}}]
        set rate [expr {$t ? 100.0 * $p / $t : 0}]
        set bare [expr {$t ? 100.0 * ($p - $st) / $t : 0}]
        append text "| [dict get $scopeNames $sc] | [llength $r] | $t | $p | $st | $x | $b | [format %.1f $rate] % | [format %.1f $bare] % |\n"
    }
    lassign $grand nf t p x b st
    set rate [expr {100.0 * $p / $t}]
    set bare [expr {100.0 * ($p - $st) / $t}]
    append text "| **All** | **$nf** | **$t** | **$p** | **$st** | **$x** | **$b** | **[format %.1f $rate] %** | **[format %.1f $bare] %** |\n"
    foreach sc {in decide na} {
        append text "\n## [dict get $scopeNames $sc]\n\n| File | Total | Pass | Stand-in | Fail | Blocked | Blocked by | Reason |\n|---|---|---|---|---|---|---|---|\n"
        foreach v [dict get $rows $sc] {
            lassign $v name t p x b cons why st
            append text "| `$name` | $t | $p | $st | $x | $b | $cons | $why |\n"
        }
    }
    return $text
}
