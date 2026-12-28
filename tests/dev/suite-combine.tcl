# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Tests of ./dev suite pages -platforms (tools/dev/suite/combine.tcl,
# ztcl#2610): the state of a test from its results on each platform, and
# the runs that do not go together.
#
# Use: ztcl --allow file,channels --tclsh tests/dev/suite-combine.tcl

set top [file dirname [file dirname [file dirname [file normalize [info script]]]]]
namespace eval dev {
    proc sub {args} {}
    proc fail {msg} {return -code error $msg}
    proc path {args} {file join $::top {*}$args}
    proc read {p} {
        set f [open $p r]
        fconfigure $f -encoding utf-8 -translation lf
        try {::read $f} finally {close $f}
    }
    # Keeps each file in memory: the test writes nothing.
    proc write {p text args} {set ::wrote([file tail $p]) $text}
}
foreach f {pages combine page compat} {source [file join $top tools dev suite $f.tcl]}

set fails 0
proc check {name got want} {
    if {$got ne $want} {
        puts "FAIL $name: got {$got}, want {$want}"
        incr ::fails
    } else {
        puts "ok   $name"
    }
}

# The rules of the test: {kind glob regexp bucket reason}.
set rules {
    {skip * ^(win|unix)$ platform {another platform}}
    {skip * ^testobj$ internals {a C test command}}
    {skip * ^icu$ feature {the ICU bridge}}
    {fail * chcp platform {a program of the host}}
    {unreached capi.test/* {} internals {the C API}}
    {unreached win.test/* {} platform {Windows only}}
}

# The combined record of the test a.test/t. args is platform and result: a
# record {kind detail}, "none" for no record, "stop" for a file that
# stopped before it.
proc one {args} {
    set data {}
    foreach {p r} $args {
        set tests {}
        set file {1 0 0 0}
        if {$r eq "stop"} {
            set file {0 0 0 139}
        } elseif {$r ne "none"} {
            dict set tests {a.test t} $r
        }
        dict set data $p [list [dict create a.test $file] $tests]
    }
    set c [dev::pages::combine $::rules $data]
    return [list [dict values [dict get $c tests]] [lrange [dict get $c files a.test] 0 2]]
}
set pass {pass {}}

check pass-all [one linux $pass mac $pass win $pass] {{{pass {}}} {1 0 0}}
check fail-first [one linux {fail bad} mac $pass win $pass] {{{fail bad}} {0 1 0}}
check fail-last [one linux $pass mac $pass win {fail bad}] {{{fail bad}} {0 1 0}}
check fail-over-skip [one linux {skip win} win {fail bad}] {{{fail bad}} {0 1 0}}
check pass-over-skip [one linux {skip win} mac {skip win} win $pass] {{{pass {}}} {1 0 0}}
check skip-all [one linux {skip testobj} mac {skip testobj}] {{{skip testobj}} {0 0 1}}
check skip-reason [one linux {skip win} mac {skip testobj}] {{{skip win}} {0 0 1}}
# A skip of a missing feature applies, so a pass of another platform does
# not hide it.
check skip-open [one linux $pass mac {skip icu}] {{{skip icu}} {0 0 1}}
check skip-untriaged [one linux $pass mac {skip other}] {{{skip other}} {0 0 1}}
check fail-over-open [one linux {skip icu} mac {fail bad}] {{{fail bad}} {0 1 0}}
# A failure that a rule puts in a bucket that does not apply.
check fail-na [one linux $pass win {fail {no chcp}}] {{{pass {}}} {1 0 0}}
check fail-na-only [one linux {fail {no chcp}}] {{{fail {no chcp}}} {0 1 0}}
check fail-na-over-skip [one linux {skip win} win {fail {no chcp}} mac {skip win}] {{{fail {no chcp}}} {0 1 0}}
# A test that a platform does not have, and a file that stopped.
check none [one linux $pass win none] {{{pass {}}} {1 0 0}}
check stop [one linux $pass win stop] {{{fail {the file stopped before the test, status 139}}} {0 1 0}}
check stop-status [lindex [dict get [dev::pages::combine $rules [dict create \
    linux {{a.test {1 0 0 0}} {}} win {{a.test {0 0 0 139}} {}}]] files a.test] 3] 139

proc state {f kind file} {lindex [dev::pages::stateOf $::rules $f t $kind $file] 0}
check stop-capi [state capi.test {} {0 0 0 139}] na
check stop-platform [state win.test {} {0 0 0 139}] fail
check end-status [state a.test {} {5 1 0 1}] {}

# The rules of the tree: a failure of a file for Windows on Windows is not
# in a bucket that does not apply.
proc state2 {rules f kind detail} {
    lindex [dev::pages::stateOf $rules $f t [list $kind $detail] {1 0 0 0}] 0
}
foreach rel {8 9} {
    set tree [dev::pages::rules $rel]
    foreach {f skip} {winFile.test win registry.test win macOSXFCmd.test macosxFileAttr} {
        check tree-$rel-$f [list [state2 $tree $f fail bad] [state2 $tree $f skip $skip]] {fail na}
    }
}

# Files of the test that differ, and the tests that fail on one platform.
check files-differ [catch {dev::pages::combine $rules {
    linux {{a.test {1 0 0 0}} {}} win {{a.test {1 0 0 0} b.test {1 0 0 0}} {}}}} msg] 1
check files-differ-msg $msg "suite pages: the runs of linux and win have different test files: b.test"
set data {
    linux {{a.test {1 0 0 0}} {{a.test t} {fail x} {a.test u} {fail y} {a.test w} {skip win}}}
    win {{a.test {1 0 0 0}} {{a.test t} {fail x} {a.test u} {pass {}} {a.test w} {fail z}}}
}
set c [dev::pages::combine $rules $data]
check only [dev::pages::onlyFails $data [dict get $c states]] {{linux a.test u y} {win a.test w z}}
check only-one [dev::pages::onlyFails [dict remove $data win] [dict get $c states]] {}

# A stop is a failure in the row of its platform too, as in the combined row.
set data {
    linux {{a.test {2 0 0 0}} {{a.test t} {pass {}} {a.test u} {pass {}}}}
    mac {{a.test {0 0 0 139}} {{a.test t} {pass {}}}}
}
set c [dev::pages::combine $rules $data]
check stops [dict get [dev::pages::platformRow $rules {a.test 2} {} \
    [dev::pages::withStops mac [lindex [dict get $data mac] 1] [dict get $c states]]] fail] 1

# Only a test that ran on no platform is in the table of the reasons.
set data {
    linux {{} {{a.test t} {skip icu} {a.test u} {skip win} {a.test v} {pass {}}}}
    win {{} {{a.test t} {pass {}} {a.test u} {skip unix} {a.test v} {fail {no chcp}}}}
}
set tests {{a.test t} {skip icu} {a.test u} {skip win} {a.test v} {pass {}}}
check skips [dev::pages::skipReasons $rules $tests $data] {{1 {another platform}}}
check exempt [dev::pages::exempt $rules $tests $data] {{1 win {a program of the host}}}

# The count of these tests next to the pass rates: also when it is 0, and
# not for one platform.
set rowsOf {linux {} win {} Combined {}}
set dev::pages::platforms [dict create 8 {rows {linux {} Combined {}} exempt {}} 9 [dict create rows $rowsOf exempt {{3 win a} {2 win b}}]]
check exempt-text [string match "*(Tcl 9.1.0: 5)*" [dev::pages::exemptText]] 1
dict set dev::pages::platforms 9 exempt {}
check exempt-zero [string match "*(Tcl 9.1.0: 0)*" [dev::pages::exemptText]] 1
set dev::pages::platforms {}
check exempt-one [dev::pages::exemptText] {}

# The counts of a file and its records.
set files {a.test {1 1 0 0} b.test {0 0 0 139}}
check records-ok [catch {dev::pages::checkRecords win $files {{a.test t} {pass {}} {a.test u} {fail x} {b.test t} {pass {}}}}] 0
check records-cut [catch {dev::pages::checkRecords win $files {{a.test t} {pass {}}}} msg] 1
check records-msg $msg "suite pages: the run of win has the counts 1 1 0 for a.test, and records for 1 0 0"

# The row of a platform: the tests that a file did not reach are skipped.
check row [dev::pages::platformRow $rules {a.test 5} {} {
    {a.test t} {pass {}} {a.test u} {fail bad} {a.test v} {skip win} {a.test w} {skip icu}}] \
    {total 5 apply 4 pass 1 fail 1 skip 3}

# The floors are the counts of the platform of the checks only.
set base {linux-x86_64 {{a.test {5 1 2 0}} {}} win {{a.test {9 0 0 0}} {}}}
set jit {linux-x86_64 {{a.test {4 2 2 0}} {}} win {{a.test {9 0 0 0}} {}}}
check floors [dev::pages::floorsOf $base $jit] {a.test {5 4}}
check floors-none [dev::pages::floorsOf [dict remove $base linux-x86_64] $jit] {}

# The meta files. The folders are in a folder of the build.
proc metas {args} {
    set dir [file join $::top zig-out suite-combine-test]
    file delete -force $dir
    foreach {name commit version} $args {
        file mkdir [file join $dir $name]
        # With the line ends of dev::write, as dev::read above reads them.
        set f [open [file join $dir $name meta] w]
        fconfigure $f -translation lf
        puts $f "date\t2026-12-22\ncommit\t$commit\noptimize\tDebug\nplatform\t[string trimleft $name =]\nversion\t$version"
        close $f
    }
    try {
        dict keys [dev::pages::loadRuns $dir]
    } on error msg {
        string map [list $dir DIR] $msg
    } finally {
        file delete -force $dir
    }
}
check runs [metas win abcdef0123 1.0 linux abcdef01 1.0] {linux win}
check runs-commit [metas linux abcdef01 1.0 win abcdef02 1.0] \
    "suite pages: the runs are of different commits: linux abcdef01, win abcdef02"
check runs-version [metas linux abcdef01 1.0 win abcdef01 1.1] \
    "suite pages: the runs are of different versions: linux 1.0, win 1.1"
check runs-name [metas =linux abcdef01 1.0] "suite pages: the folder =linux has a run of linux"
check runs-key [metas linux {} 1.0] "suite pages: linux/meta has no commit"
check runs-none [metas] "suite pages: no folder of a platform in DIR"
# A short commit first agrees with two long ones that differ after it,
# so each one is checked against the longest so far.
set c1 abcdef01[string repeat 1 32]
set c2 abcdef01[string repeat 2 32]
check runs-mixed [metas linux abcdef01 1.0 mac $c1 1.0 win $c2 1.0] \
    "suite pages: the runs are of different commits: mac $c1, win $c2"
check runs-mixed-long-first [metas linux $c1 1.0 mac abcdef01 1.0 win $c2 1.0] \
    "suite pages: the runs are of different commits: linux $c1, win $c2"
check runs-short-and-long [metas linux abcdef01 1.0 mac $c1 1.0 win abcdef0111 1.0] {linux mac win}

# A run whose list of test files is empty gives no green page.
proc emptyRun {} {
    set dir [file join $::top zig-out suite-combine-empty]
    file delete -force $dir
    file mkdir [file join $dir linux]
    set f [open [file join $dir linux meta] w]
    fconfigure $f -translation lf
    puts $f "date\t2026-12-22\ncommit\tabcdef01\noptimize\tDebug\nplatform\tlinux\nversion\t1.0"
    close $f
    foreach n {files.tsv tests.tsv files-jit.tsv tests-jit.tsv} {close [open [file join $dir linux $n] w]}
    try {
        dev::pages::combineRuns $dir [file join $dir out]
        return combined
    } on error msg {
        return $msg
    } finally {
        file delete -force $dir
    }
}
check runs-empty [emptyRun] "suite pages: the run of linux has no test file in files.tsv"
check commit-short [dev::pages::sameCommit b736e655 b736e6556c1d2e3f] 1
check commit-other [dev::pages::sameCommit b736e655 b736e654] 0
check commit-too-short [dev::pages::sameCommit b736 b736e655] 0

# The age of the pages.
check age-ok [catch {dev::pages::checkAge {v1.1.0 v1.0.0} {"version": "1.1.0"}}] 0
check age-old [catch {dev::pages::checkAge {v1.1.0 v1.0.0} {"version": "1.0.0"}} msg] 1
check age-old-msg [string match "*are of 1.0.0, and the last release is v1.1.0:*" $msg] 1
check age-none [catch {dev::pages::checkAge {v1.1.0} {"date": "x"}}] 1
check age-newer [catch {dev::pages::checkAge {v1.0.0-beta.9} {"version": "1.0.0-beta.10"}}] 0
check age-beta [catch {dev::pages::checkAge {vm-image-v4 v1.0.0-beta.10} {"version": "1.0.0-beta.9"}}] 1
check age-final [catch {dev::pages::checkAge {v1.0.0} {"version": "1.0.0-beta.10"}}] 1
check age-no-tag [catch {dev::pages::checkAge {} {"version": "1.1.0"}}] 1

if {$fails} {
    puts "$fails failed"
    exit 1
}
puts "all passed"
