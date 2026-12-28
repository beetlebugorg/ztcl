# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Checks `ztcl build --aot` (docs/dev/aot-tasks/ task 06) on each script
# of tests/jit/. The `ztcl` program must be a build of `zig build -Daot-region`.
# For each script:
#
# 1. `ztcl build --aot` gives a program with the tier 1 code of its procs
#    in the code region, and `ztcl build --no-jit` gives the same program
#    with no AOT code. The two programs must give the same stdout, stderr,
#    and exit code. ZTCL_JIT_STATS=1 gives the count of the AOT
#    functions that the program used (`aot=N`).
# 2. A build with a changed layout record (`--aot-layout`) must give the
#    same output with zero AOT functions.
# 3. The program with no AOT code must give the output of `ztcl` on the
#    script. A difference here is in the form of a program (such as the
#    path of `info script`), so it counts apart from the failures.
#
# Then a program of --aot that loops runs for half a second, and the map
# of its process must show no page that is writable and executable:
# vmmap on macOS, /proc/PID/maps on Linux.
#
# The programs go in a temp folder of about 1 GB. The script removes it
# when it ends, also after a failure. With --keep, it keeps the folder
# for a debug session and prints its path.
#
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/jit/aot-build.tcl [--keep] [runner] [script ...]

source [file join [file dirname [file dirname [file normalize [info script]]]] lib run.tcl]
set here [file dirname [file dirname [file normalize [info script]]]]
set root [file dirname $here]
set keep 0
if {[lindex $argv 0] eq "--keep"} {
    set keep 1
    set argv [lrange $argv 1 end]
}
set runner [expr {[llength $argv] ? [lindex $argv 0] : [file join $root zig-out bin ztcl]}]
set paths [lrange $argv 1 end]
set runner [file normalize $runner]
cd $root
if {![llength $paths]} {set paths [lsort [glob tests/jit/*.tcl]]}
# A `ztcl` program with no code region (a plain build, or a target with no
# region form yet) has no marker, and the check skips it.
if {[string first ztcl.aot.code.v1 [run::readBinary $runner]] < 0} {
    puts "aot-build.tcl: skipped: $runner has no code region (zig build -Daot-region, on arm64 macOS, x86-64 Linux, or arm64 Linux)"
    exit 0
}
set tmp [run::tmpdir ztcl-aot-build]
proc finish {code} {
    if {$::keep} {
        puts "aot-build.tcl: the temp folder is $::tmp"
    } else {
        file delete -force $::tmp
    }
    run::cleanup
    exit $code
}

proc flagsOf {path} {
    set flags {}
    foreach line [split [run::read $path] \n] {
        if {[regexp {^# jit-diff-flags: (.*)} $line - m]} {
            set flags [run::words $m]
            break
        }
    }
    if {"--tcl" in $flags} {return $flags}
    return [concat {--tcl 8.6} $flags]
}

# Runs a program. It gives a dict (stdout, stderr, code), the count of
# AOT functions, and the stats lines. Options: -env {NAME VALUE ...}.
proc runProg {argv {envs {}}} {
    set saved [array get ::env]
    foreach {k v} $envs {set ::env($k) $v}
    set r [run::split -timeout 300 {*}$argv]
    array unset ::env
    array set ::env $saved
    set err [split [encoding convertfrom utf-8 [dict get $r err]] \n]
    if {[lindex $err end] eq ""} {set err [lrange $err 0 end-1]}
    set stats {}
    set rest {}
    set aot ""
    foreach l $err {
        if {[string match "jit *" $l] || [string match "aot table=*" $l]} {
            lappend stats $l
            if {[regexp {\maot=([0-9]+)} $l - m]} {set aot $m}
        } else {
            lappend rest $l
        }
    }
    return [list [dict create stdout [dict get $r out] stderr $rest code [dict get $r code]] $aot $stats]
}

proc build {path out extra} {
    set rc [catch {exec $::runner build {*}$extra -o $out $path 2>@1} msg]
    return [list [expr {!$rc}] $msg]
}

# Prints the first line where two outputs differ, so that the log of a
# failure that does not come again still shows it.
proc firstDiff {want got} {
    foreach w [split $want \n] g [split $got \n] {
        if {$w ne $g} {
            puts "    expected: [string range $w 0 300]"
            puts "    found:    [string range $g 0 300]"
            return
        }
    }
}

# The layout record of the `ztcl` program with its last byte changed.
set rec [string trim [exec $runner --jit-layout]]
set skew $tmp/skew.hex
set f [open $skew w]
puts $f "[string range $rec 0 end-2][format %02x [expr {([scan [string range $rec end-1 end] %x] + 1) & 0xff}]]"
close $f

set bad 0
set form 0
set files 0
set used 0
set region 0
set most 0
foreach path $paths {
    set flags [flagsOf $path]
    # A built program has no test commands.
    if {"--test-commands" in $flags} continue
    incr files
    set allow {}
    set i [lsearch $flags --allow]
    if {$i >= 0} {set allow [list --allow [lindex $flags $i+1]]}
    set tcl [list --tcl [lindex $flags [expr {[lsearch $flags --tcl] + 1}]]]
    set a $tmp/aot
    set b $tmp/plain
    set c $tmp/skew
    lassign [build $path $a [concat --aot $tcl $allow]] ok msg
    if {!$ok} {
        puts "$path: the build with --aot failed: [string trim $msg]"
        incr bad
        continue
    }
    set nCode [expr {[regexp {aot: [0-9]+ of [0-9]+ procs, ([0-9]+) of} $msg - m] ? $m : 0}]
    incr region $nCode
    if {$nCode > $most} {set most $nCode}
    build $path $b [concat --no-jit $tcl $allow]
    build $path $c [concat --aot --aot-layout $skew $tcl $allow]
    set st {ZTCL_JIT_STATS 1}
    lassign [runProg [list $a] $st] got n stats
    lassign [runProg [list $b]] want - -
    lassign [runProg [list $c] $st] sk nk skStats
    lassign [runProg [concat [list $runner] $flags [list $path]]] ref - -
    if {$got ne $want} {
        puts "$path: the program with AOT code differs from the program without it"
        firstDiff $want $got
        incr bad
    }
    if {$sk ne $want || ($nk ne "" && $nk != 0)} {
        puts "$path: the build with a changed layout record gave other output or [expr {$nk eq "" ? "None" : $nk}] AOT functions"
        firstDiff $want $sk
        incr bad
    }
    if {"aot table=other_layout" ni $skStats} {
        puts "$path: the changed layout record was not refused: $skStats"
        incr bad
    }
    incr used [expr {$n eq "" ? 0 : $n}]
    if {$want ne $ref} {
        puts "$path: the program gives other output than ztcl on the script"
        incr form
    }
}
set wx "not checked"
# ztcl gives no host name in tcl_platform: `uname` does.
set os [exec uname -s]
if {$os in {Darwin Linux}} {
    set spin $tmp/spin.tcl
    set f [open $spin w]
    puts $f "proc spin {n} { set s 0; for {set i 0} {\$i < \$n} {incr i} { incr s }; return \$s }\nwhile 1 { spin 1000 }"
    close $f
    set prog $tmp/spin
    build $spin $prog --aot
    set ch [open |[list $prog 2>/dev/null] r]
    set pid [pid $ch]
    exec sleep 0.5
    if {$os eq "Darwin"} {
        set tool vmmap
        set v [exec vmmap $pid]
        set mapped [expr {[string first __TEXT $v] >= 0}]
        set hasWx [regexp {\] (rwx|-wx)/} $v]
    } else {
        # Each line of /proc/PID/maps has the protection of a mapping in
        # its second field, such as r-xp.
        set tool /proc/PID/maps
        set v ""
        catch {set v [run::read /proc/$pid/maps]}
        set mapped 0
        set hasWx 0
        foreach line [split $v \n] {
            if {[llength $line] > 1} {
                set q [lindex $line 1]
                if {[string first x $q] >= 0} {set mapped 1}
                if {[string first w $q] >= 0 && [string first x $q] >= 0} {set hasWx 1}
            }
        }
    }
    catch {exec kill -9 $pid}
    catch {close $ch}
    if {!$mapped} {
        set wx "$tool gave no map"
    } elseif {$hasWx} {
        puts "the program has a page that is writable and executable"
        set wx "a writable and executable page"
        incr bad
    } else {
        set wx "no writable and executable page"
    }
    set wx "${tool}: $wx"
}
puts "aot-build.tcl: $wx"
puts "aot-build.tcl: $files scripts, $used AOT functions used, $region bytes of code, at most $most in one program, $bad failures, $form scripts where a program differs from ztcl"
finish [expr {$bad != 0}]
