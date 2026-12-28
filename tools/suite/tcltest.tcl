# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# A small stand-in for the tcltest package, for the test files of Tcl.
#
# Run it before a test file, and run tools/suite/tcltest-end.tcl after it:
#   ztcl --keep-going --scripts tools/suite/tcltest.tcl path/to/tcl/tests/set.test \
#       tools/suite/tcltest-end.tcl
#
# It has `test` (both forms), `testConstraint`, `customMatch`, and
# `cleanupTests`. It checks -output and -errorOutput. The check of the
# constraints follows the three forms of tcltest: a Tcl expression, an
# expression of names, and a list of names. A test that cannot run
# counts as skipped, with the reason in tt_why.

# The platform constraints have the values of tcltest 2.5.9 on Linux.
# Constraints for features that ztcl lacks (exec, files, memory) stay
# false, and those tests count as blocked.
set tt_pass 0
set tt_fail 0
set tt_skip 0
if {![info exists tt_verbose]} { set tt_verbose 0 }
# With tt_record set, each test also prints one line:
# `tt<TAB>kind<TAB>name<TAB>detail`. The detail of a skip is the
# constraint. The detail of a failure is the start of the result.
# When the result or the code differs, it is `code G/W: got | want:
# result`, with G the code of the body and W the expected codes.
# A character above ASCII in the name or the detail is written as
# \uXXXX: the runs of Linux and macOS have LANG=C, so the encoding of
# stdout is iso8859-1, and Tcl 9.1 stops a line at the first character
# outside it (icu-normalize-nfc-2 of icu.test, ztcl#2610).
if {![info exists tt_record]} { set tt_record 0 }
proc tt_ascii {s} {
    if {[string is ascii $s]} { return $s }
    set out ""
    foreach c [split $s ""] {
        scan $c %c n
        if {$n < 0x80} {
            append out $c
        } elseif {$n <= 0xFFFF} {
            append out [format \\u%04X $n]
        } else {
            append out [format \\U%08X $n]
        }
    }
    return $out
}
proc tt_note {kind {why {}} {name {}} {detail {}}} {
    global tt_pass tt_fail tt_skip tt_why tt_record
    if {$tt_record} {
        if {$kind eq "skip"} { set detail $why }
        set detail [string range [string map {\t { } \n { } \r { }} $detail] 0 299]
        catch {tt_puts stdout [tt_ascii "tt\t$kind\t$name\t$detail"]}
    }
    switch -- $kind {
        pass { incr tt_pass }
        fail { incr tt_fail }
        default {
            incr tt_skip
            if {[info exists tt_why($why)]} { incr tt_why($why) } else { set tt_why($why) 1 }
        }
    }
}

# The commands that a child interpreter also gets.
set tt_script {
# A proc needs its namespace, as in Tcl.
namespace eval tcltest {}
array set tt_cons {
    unix 1 unixOnly 1 notRoot 1 tcl 1 wideIs64bit 1 longIs64bit 1
    ieeeFloatingPoint 1 eformat 1 emptyTest 0 knownBug 0 nonPortable 0
    userInteraction 0 win 0 winOnly 0 mac 0 longIs32bit 0 wideIs32bit 0
    bug-1773040 0 testevalex 0 testobj 0 testexprlong 0 testexprstring 0
    unixOrPc 1 macOrPc 0 macOrUnix 1 unixOrWin 1 macOrWin 0 pc 0 nt 0 root 0
    tempNotPc 1 tempNotWin 1 tempNotMac 1 tempNotUnix 0
    unixCrash 0 winCrash 1 pcCrash 1 macCrash 1
    nonBlockFiles 1 asyncPipeClose 1
}

# A constraint for a command is true only when ztcl has the command.
set tt_cons(socket) [llength [info commands socket]]

set tt_cons(exec) [llength [info commands exec]]
# The `tclsh` of the tests is the `ztcl` program, through the script
# `ztclsh` of tools/dev/suite.tcl. `stdio` is true when a pipeline to it
# opens. `unixExecs` is true when the host has the programs that
# tcltest looks for. A file can name another program in tt_interpreter.
proc tcltest::interpreter {args} {
    if {[info exists ::tt_interpreter]} {return $::tt_interpreter}
    return /ztclsh
}
set tt_cons(stdio) 0
set tt_cons(unixExecs) 0
if {$tt_cons(exec) && [llength [info commands file]] && [file exists /ztclsh]} {
    catch {
        set tt_f [open "|[list [tcltest::interpreter]]" w]
        puts $tt_f exit
        close $tt_f
        set tt_cons(stdio) 1
    }
    catch {
        foreach tt_p {cat echo sh wc sleep fgrep ps chmod mkdir} {
            exec sh -c "command -v $tt_p"
        }
        set tt_cons(unixExecs) 1
    }
}

proc tcltest::testConstraint {name args} {
    global tt_cons
    # The leak tests (constraint memory) compare `memory info` before and
    # after a loop. The suite runner gives the live bytes of the heap
    # there, and that count depends on the heap layout: the JIT, the
    # records, and the length of the temp folder path change which of
    # these tests pass (ztcl#634). So the constraint stays false, and the
    # tests count as skipped with the bucket design.
    if {$name eq "memory"} { return 0 }
    # The tests with notWsl are unix tests of the permissions of files.
    # tclsh skips them on Windows, so on a Windows host they stay off
    # here too, where `unix` is on.
    if {$name eq "notWsl" && [info exists ::tt_host] && $::tt_host eq "windows"} { return 0 }
    if {[llength $args] > 0} {
        set tt_cons($name) [lindex $args 0]
        set ::tcltest::testConstraints($name) [lindex $args 0]
    }
    if {[info exists tt_cons($name)]} { return $tt_cons($name) }
    return 0
}

# The value of one named constraint. An unknown name is false.
proc tt_con {c} {
    global tt_cons
    return [expr {[info exists tt_cons($c)] && $tt_cons($c)}]
}

# Gives the first constraint that stops a test, or an empty string.
proc tt_blocked {constraints} {
    global tt_cons
    if {[string match {*[$\[]*} $constraints]} {
        if {[catch {uplevel #0 [list expr $constraints]} ok] || !$ok} {
            return "expr:$constraints"
        }
        return {}
    }
    if {[regexp {[^.:_a-zA-Z0-9 \n\r\t]} $constraints]} {
        regsub -all {[.\w]+} $constraints {[tt_con &]} e
        if {[catch {expr $e} ok] || !$ok} { return "expr:$constraints" }
        return {}
    }
    foreach c $constraints {
        if {![tt_con $c]} { return $c }
    }
    return {}
}

proc tt_skip {why {name {}}} { tt_note skip $why $name }

# The match modes. `customMatch` adds a mode.
array set tt_match {exact {string equal} glob {string match} regexp {regexp --}}
# The checks and the messages follow customMatch and test of
# library/tcltest/tcltest.tcl.
proc tcltest::customMatch {mode script} {
    if {![info complete $script]} {
        return -code error "invalid customMatch script; can't evaluate after completion"
    }
    set ::tt_match($mode) $script
}
proc tt_same {mode want got} {
    global tt_match
    return [uplevel #0 $tt_match($mode) [list $want $got]]
}

# Takes the place of `puts` while a test checks its output.
rename puts tt_puts
set tt_capture 0
set tt_stack {}
set tt_out {}
set tt_err {}
proc puts {args} {
    global tt_capture tt_out tt_err
    if {!$tt_capture} { return [tt_puts {*}$args] }
    set nl \n
    if {[lindex $args 0] eq "-nonewline"} {
        set nl {}
        set args [lrange $args 1 end]
    }
    switch [llength $args] {
        1 { set ch stdout; set text [lindex $args 0] }
        2 { lassign $args ch text }
        default { error {wrong # args: should be "puts ?-nonewline? ?channelId? string"} }
    }
    switch -- $ch {
        stdout { append tt_out $text $nl }
        stderr { append tt_err $text $nl }
        default { error "can not find channel named \"$ch\"" }
    }
    return
}

# Tests that hang on a bug of ztcl on one host, with the issue of the
# bug: a hang stops the whole file, so the counts of the file go away.
# Each one is skipped there with the reason `hang:ISSUE`. tools/dev/suite.tcl
# sets tt_host (tcl_platform names unix on each host).
array set tt_hangs {
    windows {}
}
if {![info exists tt_host]} { set tt_host unix }

proc tcltest::test {name desc args} {
    global tt_verbose tt_match tt_capture tt_out tt_err tt_hangs tt_host tt_only
    # One of the parts of a file: the other parts count the other tests.
    if {[info exists tt_only] && ![string match $tt_only $name]} return
    if {[info exists tt_hangs($tt_host)] && [dict exists $tt_hangs($tt_host) $name]} {
        tt_skip hang:[dict get $tt_hangs($tt_host) $name] $name
        return
    }
    # Tests filename-11.17.7 and 11.17.8 make a link, which the jail
    # forbids. The body stops before `file delete nonexistent`, so the
    # folder stays in globTest. Remove it before the next glob test.
    if {$name eq "filename-11.18"} {
        catch {file delete -force [file join globTest nonexistent]}
    }
    set constraints {}
    set setup {}
    set cleanup {}
    set match exact
    set codes {ok return}
    set body {}
    set result {}
    set ecode *
    # The option form: the first argument starts with "-", or there is
    # one argument. One argument is a list of options and values. Each
    # value is then the concat of its words in the caller, as in tcltest.
    if {[string match -* [lindex $args 0]] || [llength $args] <= 1} {
        set opts $args
        if {[llength $args] == 1} {
            set opts {}
            foreach {k v} [lindex $args 0] {
                lappend opts $k [uplevel 1 [list ::concat $v]]
            }
        }
        if {[llength $opts] % 2} {
            return -code error "missing value for option \"[lindex $opts end]\""
        }
        foreach {k v} $opts {
            switch -- $k {
                -constraints { set constraints $v }
                -setup { set setup $v }
                -body { set body $v }
                -cleanup { set cleanup $v }
                -result { set result $v }
                -returnCodes { set codes $v }
                -errorCode { set ecode $v }
                -match { set match $v }
                -output { set want_out $v }
                -errorOutput { set want_err $v }
                default {
                    return -code error "bad option \"$k\": must be -body, -cleanup, -constraints, -errorCode, -errorOutput, -match, -output, -result, -returnCodes, or -setup"
                }
            }
        }
        # An -errorCode with no error in -returnCodes expects an error.
        if {$ecode ne "*" && "error" ni $codes && 1 ni $codes} { set codes 1 }
    } elseif {[llength $args] == 3} {
        lassign $args constraints body result
    } elseif {[llength $args] == 2} {
        lassign $args body result
    } else {
        return -code error {wrong # args: should be "test name desc ?options?"}
    }
    set why [tt_blocked $constraints]
    if {$why ne ""} { tt_skip $why $name; return }
    if {![info exists tt_match($match)]} {
        set sorted [lsort [array names tt_match]]
        return -code error "bad -match value \"$match\": must be [join [lrange $sorted 0 end-1] {, }], or [lindex $sorted end]"
    }
    if {$tt_verbose > 1} { puts "RUN $name" }
    set t [list setup $setup cleanup $cleanup result $result codes $codes ecode $ecode match $match]
    if {[info exists want_out]} { lappend t want_out $want_out }
    if {[info exists want_err]} { lappend t want_err $want_err }
    # The test runs in the frame of the caller. Four lists and `RunTest`
    # give the body the levels of `info frame` of tcltest. `tailcall`
    # ends this frame first, so the body has one proc frame above it.
    # testguard of the suite runner gives each test the same compute
    # units: a test that reaches the limit fails alone. It calls
    # `RunTest` and adds no level, so `info frame` of the body is the
    # same.
    set run [list ::tcltest::RunTest $name $body $t]
    if {[llength [info commands ::testguard]]} {
        set run [list ::testguard -onlimit [list ::tt_limit $name $t] {*}$run]
    }
    tailcall uplevel 0 [list uplevel 0 [list uplevel 0 [list uplevel 0 $run]]]
}

# The end of a test that reached the compute limit.
proc tt_limit {name t msg} {
    tt_finish $name $t 1 $msg [list -code 1 -level 0 -errorcode {ZTCL SUITE COMPUTE} -errorinfo $msg]
}

proc tcltest::RunTest {name script t} {
    if {![tt_setup $name $t]} return
    set code [catch {uplevel 1 $script} actualAnswer opts]
    tt_finish $name $t $code $actualAnswer $opts
    return
}

# Runs the setup of a test in the frame of the test. Gives 0 when the
# setup fails.
proc tt_setup {name t} {
    global tt_verbose tt_capture tt_out tt_err tt_stack
    # A test in the body of a test keeps the capture of the outer test.
    foreach v {tt_capture tt_out tt_err} { if {![info exists $v]} { set $v {} } }
    lappend tt_stack [list $tt_capture $tt_out $tt_err]
    set tt_out {}
    set tt_err {}
    set tt_capture [expr {[dict exists $t want_out] || [dict exists $t want_err]}]
    # A test with no -output in a test that checks its output writes to
    # the output of the outer test, as with the real outputChannel.
    if {!$tt_capture && [lindex $tt_stack end 0] == 1} {
        set tt_capture 1
        lset tt_stack end end+1 inherit
    }
    set setup_code [catch {uplevel 2 [dict get $t setup]} setup_msg setup_opts]
    # tcltest::Skip in the setup skips the test, and its cleanup runs.
    if {$setup_code == 1 && [dict get $setup_opts -errorcode] eq "BYPASS-SKIPPED-TEST"} {
        set tt_capture 0
        catch {uplevel 2 [dict get $t cleanup]}
        tt_pop $name {}
        tt_skip $setup_msg $name
        return 0
    }
    if {$setup_code == 1} {
        set tt_capture 0
        tt_note fail {} $name "setup: $setup_msg"
        if {$tt_verbose} { puts "FAIL $name: setup: $setup_msg" }
        catch {uplevel 2 [dict get $t cleanup]}
        tt_pop $name "Test setup failed:\n$setup_msg"
        return 0
    }
    return 1
}

# Runs the cleanup of a test in the frame of the test, and counts the
# test.
proc tt_finish {name t code actual opts} {
    global tt_verbose tt_match tt_capture tt_out tt_err
    dict with t {}
    # tcltest::Skip in the body skips the test, and its cleanup runs.
    if {$code == 1 && [dict get $opts -errorcode] eq "BYPASS-SKIPPED-TEST"} {
        catch {uplevel 2 $cleanup}
        set tt_capture 0
        tt_pop $name {}
        tt_skip $actual $name
        return
    }
    set ecode_ok 1
    if {$code == 1 && ![string match $ecode [dict get $opts -errorcode]]} { set ecode_ok 0 }
    set clean_code [catch {uplevel 2 $cleanup} clean_msg]
    set tt_capture 0
    set code_ok 0
    foreach c $codes {
        switch -- $c {
            ok - normal { set c 0 }
            error { set c 1 }
            return { set c 2 }
            break { set c 3 }
            continue { set c 4 }
        }
        if {$c == $code} { set code_ok 1 }
    }
    # A match command that gives no boolean fails the test, as in tcltest.
    set match_err ""
    if {[catch {tt_same $match $result $actual} same]} {
        set match_err $same
        set same 0
    } elseif {![string is boolean -strict $same]} {
        set match_err "expected boolean value but got \"$same\""
        set same 0
    }
    set out_ok 1
    if {[info exists want_out] && ([catch {tt_same $match $want_out $tt_out} out_ok] || ![string is boolean -strict $out_ok])} {
        set out_ok 0
    }
    set err_ok 1
    if {[info exists want_err] && ([catch {tt_same $match $want_err $tt_err} err_ok] || ![string is boolean -strict $err_ok])} {
        set err_ok 0
    }
    if {$code_ok && $ecode_ok && $same && $out_ok && $err_ok && $clean_code != 1} {
        tt_note pass {} $name
    } else {
        if {$clean_code == 1} {
            set detail "cleanup: $clean_msg"
        } elseif {!$code_ok || !$same} {
            set want [lsort -unique [string map {ok 0 normal 0 error 1 return 2 break 3 continue 4} $codes]]
            set detail "code $code/[join $want ,]: [string range $actual 0 139] | want: [string range $result 0 139]"
        } elseif {!$ecode_ok} {
            set detail "errorcode: [dict get $opts -errorcode]"
        } else {
            set detail "output: $tt_out$tt_err"
        }
        tt_note fail {} $name $detail
        if {$tt_verbose} {
            puts "FAIL $name: code $code"
            puts "  got:  $actual"
            puts "  want: $result"
            if {$clean_code == 1} { puts "  cleanup: $clean_msg" }
            if {!$out_ok} { puts "  output: $tt_out" }
            if {!$err_ok} { puts "  errorOutput: $tt_err" }
        }
        if {$clean_code == 1} {
            set report "Test cleanup failed:\n$clean_msg"
        } elseif {$match_err ne ""} {
            set report "---- Error testing result: $match_err"
        } else {
            set report "---- Result was:\n$actual\n---- Result should have been ($match matching):\n$result"
        }
        if {!$code_ok} {
            set msg [lindex {{Test completed normally} {Test generated error} {Test generated return exception} {Test generated break exception} {Test generated continue exception}} $code]
            if {$msg eq ""} { set msg "Test generated exception" }
            append report "\n---- $msg; Return code was: $code\n---- Return code should have been one of: $codes"
        }
        tt_pop $name $report
        return
    }
    tt_pop $name {}
}

# Gives back the capture of the outer test. A failed test in the body of
# another test writes the report of tcltest (library/tcltest/tcltest.tcl,
# test) to the output of the outer test.
proc tt_pop {name report} {
    global tt_capture tt_out tt_err tt_stack
    if {![info exists tt_stack] || ![llength $tt_stack]} return
    set inner_out $tt_out
    set inner_err $tt_err
    lassign [lindex $tt_stack end] tt_capture tt_out tt_err inherit
    set tt_stack [lrange $tt_stack 0 end-1]
    if {$inherit eq "inherit"} {
        append tt_out $inner_out
        append tt_err $inner_err
    }
    if {$report ne "" && [llength $tt_stack]} {
        puts "\n==== $name FAILED\n$report\n==== $name FAILED\n"
    }
}

proc tcltest::cleanupTests {args} {
    if {[info exists ::tt_child]} return
    global tt_pass tt_fail tt_skip
    puts "pass $tt_pass fail $tt_fail skip $tt_skip"
}
proc tcltest::loadTestedCommands {args} {}
# A query of one folder gives the folder of the run, as tcltest gives
# its option: winFCmd.test builds its long paths on
# [tcltest::configure -tmpdir] (#2612).
proc tcltest::configure {args} {
    if {[llength $args] == 1 && [lindex $args 0] in {-tmpdir -testdir -workingdir}} {
        return $::tcltest::tt_dir
    }
}
# The accessors of the options of tcltest, for tcltest.test. They keep
# their value in a variable of the namespace, as tcltest does. The real
# package runs in the child interpreters of that file.
proc tcltest::verbose {{level ""}} {
    variable verbose
    if {[llength [info level 0]] == 2} {
        # AcceptVerbose of tcltest.tcl.
        set levelMap {l list p pass b body s skip t start e error l line m msec u usec}
        set re "^([join [dict values $levelMap] |])\$"
        set level [lrange $level 0 end]
        if {[llength $level] == 1 && ![regexp $re $level]} {
            set level [string map $levelMap [split $level {}]]
        }
        set verbose [lmap v $level {if {![regexp $re $v]} continue; set v}]
    }
    return $verbose
}
proc tcltest::match {{p ""}} {
    variable match
    if {[llength [info level 0]] == 2} {set match $p}
    return $match
}
# Skips the test that runs, from its setup or its body, with the reason.
proc tcltest::Skip {reason} {
    return -code error -errorcode BYPASS-SKIPPED-TEST $reason
}
proc tcltest::skip {{p ""}} {
    variable skip
    if {[llength [info level 0]] == 2} {set skip $p}
    return $skip
}
proc tcltest::debug {{level ""}} {
    variable debug
    if {[llength [info level 0]] == 2} {set debug $level}
    return $debug
}
set tcltest::match *
set tcltest::skip {}
set tcltest::debug 0
set tcltest::outputChannel stdout
set tcltest::errorChannel stderr
set tcltest::outputFile stdout
set tcltest::errorFile stderr
foreach tt_k {output error} {
    proc tcltest::${tt_k}Channel {{filename ""}} [string map [list KIND $tt_k] {
        variable KINDChannel
        if {[llength [info level 0]] == 1} {return $KINDChannel}
        if {$KINDChannel ni {stdout stderr}} {close $KINDChannel}
        if {$filename in {stdout stderr}} {
            set KINDChannel $filename
        } else {
            set KINDChannel [open $filename a]
        }
        return $KINDChannel
    }]
    proc tcltest::${tt_k}File {{filename ""}} [string map [list KIND $tt_k] {
        variable KINDFile
        if {[llength [info level 0]] == 2} {
            set KINDFile $filename
            KINDChannel $filename
        }
        return $KINDFile
    }]
}
# The debug output of a test file goes nowhere.
proc tcltest::DebugPuts {level string} {}
# The variables of tcltest that test files read. testSingleFile is true
# by default, as in tcltest: macOSXLoad.test turns it off while it
# sources load.test and unload.test, then restores it.
set tcltest::verbose {body error}
set tcltest::testSingleFile true

}
# On Windows each file gets the platform constraints of tcltest on
# Windows, as tclsh does there: unix 0 and win 1, so the tests of POSIX
# are skipped (#2422). Its child interpreters get them too.
if {$tcl_platform(platform) eq "windows" || ([info exists tt_platform] && $tt_platform eq "windows")} {
    append tt_script {
array set tt_cons {
    unix 0 unixOnly 0 win 1 winOnly 1 pc 1 nt 1 mac 0
    unixOrPc 1 macOrPc 1 macOrUnix 0 unixOrWin 1 macOrWin 1
    tempNotPc 0 tempNotWin 0 tempNotMac 1 tempNotUnix 1
    unixCrash 1 winCrash 0 pcCrash 0 macCrash 1
}
}
}
eval $tt_script
# `RunTest` again, with its body in this file, so that `info frame`
# gives its lines in tcltest.tcl, as in tcltest.
proc tcltest::RunTest {name script t} {
    if {![tt_setup $name $t]} return
    set code [catch {uplevel 1 $script} actualAnswer opts]
    tt_finish $name $t $code $actualAnswer $opts
    return
}
# The stand-in `interp`, for a `ztcl` program with no `interp` capability:
# `interp alias {} name {} target ?arg ...?` makes a proc that calls the
# target. Other subcommands are errors.
if {[llength [info commands interp]] == 0} {
    proc interp {sub args} {
        if {$sub ne "alias" || [llength $args] < 4} {
            error "interp $sub is not supported"
        }
        set target [lrange $args 3 end]
        proc [lindex $args 1] args "return \[uplevel 1 \[list $target {*}\$args\]\]"
        return [lindex $args 1]
    }
}

# The file helpers of tcltest, for a `ztcl` program with the `file` capability.
# Each path is inside the root folder of the `ztcl` program.
set tt_files {
    # The folder at the start, as tcltest keeps it: a `cd` of a test
    # does not move the files of makeFile and makeDirectory
    # (encoding-4.1 of Tcl 9.1 makes its files after a `cd`).
    namespace eval tcltest {}
    if {![info exists ::tcltest::tt_dir]} { set ::tcltest::tt_dir [pwd] }
    proc tcltest::temporaryDirectory {args} { return $::tcltest::tt_dir }
    proc tcltest::testsDirectory {args} { return $::tcltest::tt_dir }
    proc tcltest::workingDirectory {args} { return $::tcltest::tt_dir }
    # tcltest::normalizeMsg of Tcl 8.6.16 (library/tcltest/tcltest.tcl).
    proc tcltest::normalizeMsg {msg} {
        regsub "\n$" [string tolower $msg] "" msg
        set msg [string map [list "\n\n" "\n"] $msg]
        return [string map [list "\n\}" "\}"] $msg]
    }
    proc tcltest::makeFile {contents name {dir {}}} {
        if {$dir eq ""} { set dir $::tcltest::tt_dir }
        set path [file join $dir $name]
        set f [open $path w]
        fconfigure $f -translation lf
        # tcltest 2.5 of Tcl 9 writes UTF-8 whatever the system encoding
        # (makeFile in library/tcltest/tcltest.tcl).
        if {[package vsatisfies [info tclversion] 9.0-]} {
            fconfigure $f -profile tcl8 -encoding utf-8
        }
        if {[string index $contents end] ne "\n"} { append contents \n }
        puts -nonewline $f $contents
        close $f
        return $path
    }
    proc tcltest::removeFile {name {dir {}}} {
        if {$dir eq ""} { set dir $::tcltest::tt_dir }
        file delete -force [file join $dir $name]
        return
    }
    proc tcltest::makeDirectory {name {dir {}}} {
        if {$dir eq ""} { set dir $::tcltest::tt_dir }
        set path [file join $dir $name]
        file mkdir $path
        return $path
    }
    proc tcltest::removeDirectory {name {dir {}}} {
        if {$dir eq ""} { set dir $::tcltest::tt_dir }
        file delete -force [file join $dir $name]
        return
    }
    proc tcltest::viewFile {name {dir {}}} {
        if {$dir eq ""} { set dir $::tcltest::tt_dir }
        set f [open [file join $dir $name]]
        set text [read -nonewline $f]
        close $f
        return $text
    }
}
if {[llength [info commands file]]} { eval $tt_files }

# The commands that test files call around the tests.
set tt_tcltestVer 2.5.9
if {[llength [info commands package]] == 0} {
    proc package {args} { return 8.6 }
} else {
    # tcltest of Tcl 9.1 is 2.6.0.
    if {$::tcl_version >= 9} {
        set tt_tcltestVer 2.6.0
    } else {
        set tt_tcltestVer 2.5.9
    }
    package provide Tcl [info patchlevel]
    package provide tcltest $tt_tcltestVer
    # tcltest.test runs the real package in a child: the script that
    # tools/dev/suite.tcl copied to the library folder.
    if {[file readable /usr/lib/tcl8.6/tcltest/tcltest.tcl]} {
        package ifneeded tcltest $tt_tcltestVer {source -encoding utf-8 /usr/lib/tcl8.6/tcltest/tcltest.tcl}
    }
}
set tcl_library /usr/lib/tcl8.6
# The variables that tclsh sets for a script with no arguments.
set argv {}
set argc 0
set auto_path {}

# Loads the test commands into a child. Its counts go to this file.
proc tcltest::loadIntoChildInterpreter {child args} {
    interp eval $child [list set ::tt_child 1]
    interp eval $child [list set ::tt_verbose $::tt_verbose]
    interp eval $child {set ::auto_path {}; set ::argv {}; set ::argc 0}
    interp eval $child $::tt_script
    if {[interp eval $child {llength [info commands file]}]} { interp eval $child $::tt_files }
    interp alias $child tt_note {} tt_note
    interp eval $child [list catch [list package provide tcltest $::tt_tcltestVer]]
    interp eval $child {catch {package provide Tcl [info patchlevel]}}
    interp eval $child {namespace eval tcltest {namespace export *}; namespace import ::tcltest::*}
    return
}

# The test commands are in the namespace tcltest, as in Tcl. A test
# file imports them.
namespace eval tcltest {namespace export *}
namespace import ::tcltest::*
