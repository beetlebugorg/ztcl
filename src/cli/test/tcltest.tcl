# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# The tcltest of `ztcl test` (src/cli/testcmd.zig): the commands of the
# package tcltest that the test files of a project use, in an
# interpreter with no capability.
#
# `test` has both forms of tcltest: `test NAME DESC ?CONSTRAINTS? BODY
# RESULT`, and `test NAME DESC ?-option value ...?` with -constraints,
# -setup, -body, -cleanup, -result, -returnCodes, -match (exact, glob,
# or regexp), -output, and -errorOutput. A failed test prints the
# report of tcltest. After the file, the `ztcl` program reads the counts from
# ::tcltest::numTests and prints them in the form of tcltest:
#   tests/foobar.test:  Total 3  Passed 2  Skipped 0  Failed 1
# `cleanupTests` is there for the files that call it.

namespace eval ::tcltest {
    variable numTests [dict create Total 0 Passed 0 Skipped 0 Failed 0]
    variable constraints [dict create]
    variable matchers [dict create exact {string equal} glob {string match} regexp {regexp --}]
    variable out ""
    variable err ""
    namespace export test testConstraint cleanupTests customMatch configure verbose
}

proc ::tcltest::Count {key} {
    variable numTests
    dict incr numTests $key
}

proc ::tcltest::testConstraint {name {value {}}} {
    variable constraints
    if {[llength [info level 0]] == 2} {
        if {![dict exists $constraints $name]} { return 0 }
        return [dict get $constraints $name]
    }
    dict set constraints $name [expr {$value ? 1 : 0}]
    return [dict get $constraints $name]
}

proc ::tcltest::customMatch {mode script} {
    variable matchers
    dict set matchers $mode $script
    return
}

proc ::tcltest::configure {args} { return }
proc ::tcltest::verbose {args} { return }

# True when each constraint of the list holds.
proc ::tcltest::Allowed {list} {
    foreach c $list {
        set not [string match !* $c]
        set c [string trimleft $c !]
        set on [testConstraint $c]
        if {$not} { set on [expr {!$on}] }
        if {!$on} { return 0 }
    }
    return 1
}

# puts during a test with -output or -errorOutput: the text goes to a
# buffer of the test.
proc ::tcltest::Puts {args} {
    variable out
    variable err
    set nl \n
    if {[lindex $args 0] eq "-nonewline"} {
        set nl ""
        set args [lrange $args 1 end]
    }
    switch [llength $args] {
        1 { set ch stdout; set text [lindex $args 0] }
        2 { lassign $args ch text }
        default { return -code error {wrong # args: should be "puts ?-nonewline? ?channelId? string"} }
    }
    switch -- $ch {
        stdout { append out $text $nl }
        stderr { append err $text $nl }
        default { ::tcltest::RealPuts {*}[expr {$nl eq "" ? "-nonewline" : ""}] $ch $text }
    }
    return
}

proc ::tcltest::Same {mode want got} {
    variable matchers
    if {![dict exists $matchers $mode]} {
        return -code error "bad -match \"$mode\": must be [join [lsort [dict keys $matchers]] {, }]"
    }
    return [{*}[dict get $matchers $mode] $want $got]
}

proc ::tcltest::Report {name desc lines} {
    puts "\n==== $name $desc FAILED"
    foreach line $lines { puts $line }
    puts "==== $name FAILED\n"
}

proc ::tcltest::test {name desc args} {
    set o [dict create -constraints {} -setup {} -body {} -cleanup {} -result {} \
        -returnCodes {ok return} -match exact]
    if {[llength $args] && [string match -* [lindex $args 0]]} {
        if {[llength $args] % 2} {
            return -code error "wrong # args: should be \"test name description ?-option value ...?\""
        }
        foreach {k v} $args {
            if {$k ni {-constraints -setup -body -cleanup -result -returnCodes -match -output -errorOutput}} {
                return -code error "bad option \"$k\": must be -body, -cleanup, -constraints, -errorOutput, -match, -output, -result, -returnCodes, or -setup"
            }
            dict set o $k $v
        }
    } else {
        switch [llength $args] {
            2 { lassign $args body result; set c {} }
            3 { lassign $args c body result }
            default { return -code error "wrong # args: should be \"test name description ?constraints? body result\"" }
        }
        dict set o -constraints $c
        dict set o -body $body
        dict set o -result $result
    }
    Count Total
    if {![Allowed [dict get $o -constraints]]} {
        Count Skipped
        return
    }
    variable out ""
    variable err ""
    set capture [expr {[dict exists $o -output] || [dict exists $o -errorOutput]}]
    if {$capture} {
        rename ::puts ::tcltest::RealPuts
        proc ::puts {args} { ::tcltest::Puts {*}$args }
    }
    set failed {}
    try {
        if {[catch {uplevel 1 [dict get $o -setup]} msg]} {
            lappend failed "---- Test setup failed:" $msg
        } else {
            set code [catch {uplevel 1 [dict get $o -body]} got]
            set codes {}
            foreach c [dict get $o -returnCodes] {
                lappend codes [dict get {ok 0 error 1 return 2 break 3 continue 4} $c]
            }
            if {$code ni $codes} {
                lappend failed "---- Test completed with the code $code, and the expected codes are $codes" "---- Result was:" $got
            } elseif {![Same [dict get $o -match] [dict get $o -result] $got]} {
                lappend failed "---- Result was:" $got "---- Result should have been ([dict get $o -match] matching):" [dict get $o -result]
            }
        }
        if {[catch {uplevel 1 [dict get $o -cleanup]} msg]} {
            lappend failed "---- Test cleanup failed:" $msg
        }
    } finally {
        if {$capture} {
            rename ::puts {}
            rename ::tcltest::RealPuts ::puts
        }
    }
    if {[dict exists $o -output] && ![Same [dict get $o -match] [dict get $o -output] $out]} {
        lappend failed "---- Output was:" $out "---- Output should have been ([dict get $o -match] matching):" [dict get $o -output]
    }
    if {[dict exists $o -errorOutput] && ![Same [dict get $o -match] [dict get $o -errorOutput] $err]} {
        lappend failed "---- Error output was:" $err "---- Error output should have been ([dict get $o -match] matching):" [dict get $o -errorOutput]
    }
    if {[llength $failed]} {
        Count Failed
        Report $name $desc $failed
    } else {
        Count Passed
    }
    return
}

proc ::tcltest::cleanupTests {args} { return }

namespace import ::tcltest::*

# A test file of Tcl starts with package require tcltest (#2388). The
# version is the one of the tcltest of tclsh.
package provide tcltest [expr {[string index [info tclversion] 0] >= 9 ? "2.6.0" : "2.5.9"}]
