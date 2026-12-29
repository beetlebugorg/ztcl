# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The procs of a check body: the contract of a check (docs/dev/dev-tool.md).
#
# ./dev check exec NAME runs the body of one check in the namespace
# dev::ck, in a child of the run. Its output is the log of the check. A
# proc that records a finding prints one line `##dev KIND ARGS`, a Tcl
# list, which the parent (run.tcl) reads from the log as it comes:
#
#   step TEXT                    a part of the check starts
#   metric NAME VALUE UNIT BETTER a number, with low or high as better
#   case NAME STATE DETAIL       one test case: ok, fail, or skip
#   shot PATH TITLE              a picture that the check made
#   artifact PATH TITLE          any other file that the check made
#   fail REASON                  the reason of the failure
#
# A failure is an error with the code DEVFAIL. Any other error fails the
# check too, with its message as the reason.
#
# The parent gives the context in the environment: DEV_RUN (the folder of
# the run), DEV_CHECK (the name), DEV_CAP (the words of the memory cap),
# and DEV_CHROME.

namespace eval dev::ck {
    variable failed 0
    # The names of the failed cases, for the fail line of the check.
    variable failedNames {}
}

proc dev::ck::env {name {default ""}} {
    expr {[info exists ::env($name)] ? $::env($name) : $default}
}

proc dev::ck::record {kind args} {
    puts "##dev [list $kind {*}$args]"
    flush stdout
}

# ---- The records ------------------------------------------------------

proc dev::ck::step {text} {record step $text}

proc dev::ck::metric {name value {unit ""} args} {
    set better low
    if {[llength $args] == 2 && [lindex $args 0] eq "-better"} {set better [lindex $args 1]}
    record metric $name $value $unit $better
}

proc dev::ck::case {name state {detail ""}} {
    variable failed
    variable failedNames
    if {$state ni {ok fail skip}} {error "case $name: state $state is not ok, fail, or skip"}
    if {$state eq "fail"} {
        incr failed
        lappend failedNames $name
    }
    record case $name $state $detail
}

proc dev::ck::shot {path {title ""}} {record shot [file normalize $path] $title}

proc dev::ck::artifact {path {title ""}} {record artifact [file normalize $path] $title}

proc dev::ck::fail {reason} {
    record fail $reason
    return -code error -errorcode DEVFAIL $reason
}

# ---- The helpers --------------------------------------------------------

# Runs a shell command. Its output goes to the log as it comes, and the
# proc gives the last 64 KiB of it. A failure fails the check with the
# last line of the output, unless -nofail: then the variable status is 1
# after a failure, and 0 after a pass. With -cases, each line of ok,
# FAIL, or skip is a case (see cases).
proc dev::ck::sh {args} {
    set nofail 0
    set withCases 0
    while {[lindex $args 0] in {-nofail -cases}} {
        set args [lassign $args flag]
        if {$flag eq "-nofail"} {set nofail 1} else {set withCases 1}
    }
    set command [join $args " "]
    puts "\$ $command"
    flush stdout
    set f [open |[list sh -c "$command 2>&1"] r]
    fconfigure $f -translation binary
    set out ""
    while {[gets $f line] >= 0} {
        puts $line
        append out $line \n
        if {[string length $out] > 131072} {set out [string range $out end-65535 end]}
    }
    flush stdout
    set bad [catch {close $f}]
    if {$withCases} {cases $out}
    variable status $bad
    if {$bad} {
        if {$nofail} {return $out}
        # The reason: the first line of an error or a failure, else the
        # last line of the output.
        set lines [lmap l [split [string trim $out] \n] {if {[string trim $l] eq ""} continue; set l}]
        set last [lindex $lines end]
        set i [lsearch -regexp $lines {error: |^FAIL\M}]
        if {$i >= 0} {set last [lindex $lines $i]}
        fail [expr {$last eq "" ? "exit status not 0: $command" : [string range [string trim $last] 0 119]}]
    }
    return $out
}

# Runs zig with the memory cap, and gives its output.
proc dev::ck::zig {args} {
    sh [env DEV_CAP] zig {*}[lmap a $args {shellQuote $a}]
}

proc dev::ck::shellQuote {word} {
    if {[regexp {^[A-Za-z0-9_./=:,+@%-]+$} $word]} {return $word}
    return '[string map {' '\\''} $word]'
}

# Gives the path of a program that zig build writes: PATH with .exe on
# Windows.
proc dev::ck::exe {path} {
    expr {$::tcl_platform(platform) eq "windows" ? "$path.exe" : $path}
}

# Builds the `ztcl` program in a mode, one time in each run, and gives its path.
# debug is the `ztcl` program of zig-out, a build with the C API
# (-Dcext=true): the suite and jit-diff use it. safe and
# fast go to .dev/out/MODE, so a release build replaces no file that
# another check reads. The stamp keeps the time and the size of the
# program: when another check installed a `ztcl` of its own there, as
# `zig build install` with no -Dcext=true does in zig-out, it builds the
# program again. Each lane of a run (check/lanes.tcl) is a tree of its
# own, with its own programs, so it has a stamp of its own.
proc dev::ck::runner {{mode debug}} {
    set exe [exe ztcl]
    set stamp [file join [env DEV_RUN] .built-$mode[env DEV_LANE]]
    switch -- $mode {
        debug {set prefix [dev::path zig-out]; set opt -Dcext=true}
        safe {set prefix [dev::path .dev out safe]; set opt -Doptimize=ReleaseSafe}
        fast {set prefix [dev::path .dev out fast]; set opt -Doptimize=ReleaseFast}
        default {error "runner: no mode $mode (debug, safe, fast)"}
    }
    set path [file join $prefix bin $exe]
    if {![file exists $stamp] || [dev::read $stamp] ne [programStamp $path]} {
        step "build the $mode `ztcl` program"
        zig build {*}$opt -p $prefix
        dev::write $stamp [programStamp $path]
    }
    return $path
}

# The time and the size of a program, or "none".
proc dev::ck::programStamp {path} {
    if {![file exists $path]} {return none}
    return "[file mtime $path] [file size $path]"
}

# Runs the Debug `ztcl` program as a tclsh with files, channels, and exec.
proc dev::ck::ztcl {args} {
    sh [shellQuote [runner]] --allow file,channels,exec --tclsh {*}[lmap a $args {shellQuote $a}]
}

# Runs a program with no shell, and gives a dict: out, err, and code. The
# output has no last newline. Options: -in TEXT (the standard input), -dir
# DIR (the folder, also of a program ./NAME), -env {NAME VALUE ...}, and
# -merge 1 (stderr goes to out, as 2>&1).
proc dev::ck::prog {args} {
    set opts [dict create -in "" -dir "" -env {} -merge 0]
    while {[string match -* [lindex $args 0]]} {
        set args [lassign $args k v]
        dict set opts $k $v
    }
    if {[string match ./* [lindex $args 0]] && [dict get $opts -dir] ne ""} {
        lset args 0 [file join [file normalize [dict get $opts -dir]] [string range [lindex $args 0] 2 end]]
    }
    set redirect [expr {[dict get $opts -merge] ? "2>@1" : "2>"}]
    set errFile [file join [env DEV_RUN] [env DEV_CHECK].err]
    set here [pwd]
    if {[dict get $opts -dir] ne ""} {cd [dict get $opts -dir]}
    set saved [array get ::env]
    foreach {k v} [dict get $opts -env] {set ::env($k) $v}
    set code [catch {
        if {[dict get $opts -merge]} {
            exec {*}$args << [dict get $opts -in] 2>@1
        } else {
            exec {*}$args << [dict get $opts -in] 2> $errFile
        }
    } out opt]
    array unset ::env
    array set ::env $saved
    cd $here
    if {$code} {
        set ec [dict get $opt -errorcode]
        set code [expr {[lindex $ec 0] eq "CHILDSTATUS" ? [lindex $ec 2] : [lindex $ec 0] eq "CHILDKILLED" ? "killed" : 127}]
        if {$code eq 127} {set out ""}
        regsub {\n?child process exited abnormally$} $out "" out
    }
    set err [expr {[file exists $errFile] ? [string trimright [dev::read $errFile] \n] : ""}]
    file delete $errFile
    dict create out $out err $err code $code
}

# A case that compares two texts: ok when they are equal.
proc dev::ck::want {name got want} {
    if {$got eq $want} {
        puts "ok   $name"
        case $name ok
    } else {
        puts "FAIL $name\n  got:  $got\n  want: $want"
        case $name fail "got [string range $got 0 79], want [string range $want 0 79]"
    }
}

# A case that is ok when the text matches the glob pattern.
proc dev::ck::match {name text pattern} {
    if {[string match $pattern $text]} {
        puts "ok   $name"
        case $name ok
    } else {
        puts "FAIL $name\n  text: $text\n  pattern: $pattern"
        case $name fail "no match of $pattern"
    }
}

# Records a case for each line of a test program that starts with ok,
# FAIL, or skip, such as "ok: name" or "FAIL name: got 1". Gives the
# count of the failed cases.
proc dev::ck::cases {out} {
    set n 0
    foreach line [split $out \n] {
        if {![regexp {^(ok|FAIL|skip|SKIP)\M[:]?\s+(.+)$} $line - word rest]} continue
        set state [dict get {ok ok FAIL fail skip skip SKIP skip} $word]
        set name [string trim [lindex [split $rest :] 0]]
        if {$state eq "fail"} {incr n}
        case $name $state [string trim [join [lrange [split $rest :] 1 end] :]]
    }
    return $n
}

# The milliseconds of a script.
proc dev::ck::ms {script} {
    set t [clock milliseconds]
    uplevel 1 $script
    expr {[clock milliseconds] - $t}
}

proc dev::ck::expect {a op b message} {
    if {![expr "\$a $op \$b"]} {fail "$message: $a $op $b is false"}
}

# Fails when the file does not have this text, and keeps the new text.
proc dev::ck::same {path text} {
    set want [expr {[file exists $path] ? [dev::read $path] : ""}]
    if {$want eq $text} return
    set new [file join [tmp new] [file tail $path]]
    dev::write $new $text
    artifact $new "the new text of $path"
    sh -nofail diff -u [shellQuote $path] [shellQuote $new]
    fail "$path is not the same: the new text is $new"
}

# A new folder of the check in the folder of the run.
proc dev::ck::tmp {name} {
    set d [file join [env DEV_RUN] [env DEV_CHECK] $name]
    file delete -force $d
    file mkdir $d
    return $d
}

proc dev::ck::chrome {} {env DEV_CHROME}

# Reads the counts of the test runner of zig from `zig build test
# --summary all`: N passed; N skipped; N failed.
proc dev::ck::zigTests {out} {
    foreach {- n kind} [regexp -all -inline {(\d+)(?:/\d+)? (?:tests )?(passed|skipped|failed)} [lindex [regexp -inline {Build Summary:[^\n]*} $out] 0]] {
        metric tests-$kind $n "" -better [expr {$kind eq "passed" ? "high" : "low"}]
    }
}

# The count of inputs that a fuzzer reports, such as "12345 inputs".
proc dev::ck::inputs {out} {
    if {[regexp {(\d+) (inputs|cases|runs|iterations|programs)} $out - n]} {
        metric inputs $n "" -better high
    }
}

# The counts of passed and failed vectors that a test of vectors reports.
proc dev::ck::vectors {out} {
    foreach {- n kind} [regexp -all -inline {(\d+) (passed|failed|skipped)} $out] {
        metric vectors-$kind $n "" -better [expr {$kind eq "passed" ? "high" : "low"}]
    }
}

# The fail line of a check with failed cases: the count and the names of
# the first 5, such as "2 cases failed: fCmd.test, socket.test".
proc dev::ck::failLine {n names} {
    set line "$n cases failed: [join [lrange $names 0 4] {, }]"
    if {[llength $names] > 5} {append line ", and [expr {[llength $names] - 5}] more"}
    return $line
}

# Runs the body of one check, and exits 0 when it passes.
proc dev::ck::main {name body} {
    variable failed
    variable failedNames
    cd [dev::path]
    # A body that ends with return, such as a skip, gives code 2 and no
    # -errorcode: it is no failure.
    if {[catch {namespace eval ::dev::ck $body} msg opts] == 1} {
        if {[dict get $opts -errorcode] ne "DEVFAIL"} {
            puts [dict get $opts -errorinfo]
            record fail [string range [lindex [split $msg \n] 0] 0 119]
        }
        exit 1
    }
    if {$failed} {
        record fail [failLine $failed $failedNames]
        exit 1
    }
    exit 0
}
