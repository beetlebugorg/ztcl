# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Reports the size of each built-in module and checks the budget.
#
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/bench/size-report.tcl [--check] [--quick] [--plant BYTES] [--out DIR] [--no-wasm] [--edge]
#
# The script builds the `ztcl` program with -Dbatteries=core, with full, and with
# full and each module off, each with -Dstrip=true. The size of a module
# is the full size minus the size without it. The row "table" is the rest:
# the full size minus the core size minus the sum of the modules. The
# script also builds ztcl.wasm (ReleaseSmall) with the modules and with
# -Dbatteries=core.
#
# It writes size.md (Markdown) and size.tsv to DIR (the default is
# zig-out/size). --check compares the numbers with the goals in
# tools/bench/size-budget.tsv and writes a warning when:
#   - the full `ztcl` program is above 6,850,000 bytes (x86-64 Linux only),
#   - a module is more than 10 % above its row,
#   - ztcl.wasm with modules is above 1,600,000 bytes, or the wasm build
#     with no module is above 1,000,000 bytes.
# The sizes are goals, not gates: a row over its goal does not fail the
# job. Add --strict to exit with 1 when a row is over its goal.
# --quick builds only the core and the full `ztcl` program and the wasm files,
# with no row for each module: 2 builds of the `ztcl` program in place of 16.
# --plant BYTES adds that many bytes of data to the test module hello,
# to show the warning.
#
# --edge builds only the edge runtimes (zig build edge-runtimes, ztcl#1387)
# and compares the size of each one with its row edge-TARGET. The row is a
# ceiling: with --check, the script exits with 1 when a runtime is 1 byte
# larger. A change that makes a runtime larger on purpose changes the row,
# with the reason in the note.
#
# On macOS, the size of a `ztcl` program is the sum of the sizes of its sections
# (`size -m`). The file of a Mach-O binary grows in pages of 16 KiB on
# arm64, so the difference of two file sizes is 0 or a whole page.
# The variable SIZE_JOBS (the default is 4) is the count of builds that
# start at one time.

source [file join [file dirname [file dirname [file normalize [info script]]]] lib run.tcl]
set here [file dirname [file dirname [file normalize [info script]]]]
set top [file dirname $here]
set check 0
set strict 0
set quick 0
set plant 0
set out [file join $top zig-out size]
set wasm 1
set edge 0
while {[llength $argv]} {
    set argv [lassign $argv o]
    switch -- $o {
        --check {set check 1}
        --strict {set check 1; set strict 1}
        --quick {set quick 1}
        --plant {set argv [lassign $argv plant]}
        --out {set argv [lassign $argv out]}
        --no-wasm {set wasm 0}
        --edge {set edge 1}
        default {puts stderr "unknown option $o"; exit 2}
    }
}
file mkdir $out
cd $top
proc env {name default} {expr {[info exists ::env($name)] && $::env($name) ne "" ? $::env($name) : $default}}
# The modules of build.zig: the rows of `all_modules`.
set mods {}
set inMods 0
foreach line [split [run::read build.zig] \n] {
    if {[string first "const all_modules = " $line] == 0} {set inMods 1}
    if {$inMods} {
        if {[regexp {\.name = "([^"]*)"} $line - m]} {lappend mods $m}
        if {[string first "\};" $line] == 0} break
    }
}
if {$quick} {set mods {}}
# ztcl gives no host name in tcl_platform: `uname` does.
set uname [exec uname -sm]
set exe [expr {[regexp {^(MINGW|MSYS|CYGWIN|Windows)} $uname] ? "ztcl.exe" : "ztcl"}]
set darwin [string match Darwin* $uname]
proc sizeOf {path} {
    if {$::darwin && ![string match *.wasm $path]} {
        set total 0
        foreach l [split [exec size -m $path] \n] {
            if {[regexp {^\s*Section\s+\S+\s+(\d+)} $l - n]} {incr total $n}
        }
        return $total
    }
    file size $path
}
# The rows of size-budget.tsv: the bytes of each name.
proc budgets {} {
    set rows [dict create]
    foreach line [split [run::read $::here/bench/size-budget.tsv] \n] {
        if {$line eq "" || [string index $line 0] eq "#"} continue
        lassign [split $line \t] name bytes
        if {$name ne "row"} {dict set rows $name $bytes}
    }
    return $rows
}
# Prints the lines, and adds them to the summary of a CI job.
proc summary {title lines} {
    puts [join $lines \n]
    if {[env GITHUB_STEP_SUMMARY ""] eq ""} return
    set f [open $::env(GITHUB_STEP_SUMMARY) a]
    puts $f "### $title\n\n[join $lines \n]\n"
    close $f
}
# The report of the edge runtimes. Gives 1 when each one fits its row.
proc edgeReport {} {
    if {[catch {::exec zig build edge-runtimes -Dsize-plant=$::plant --prefix $::out/edge >& $::out/edge.log}]} {
        puts stderr "the build of the edge runtimes failed:\n[run::read $::out/edge.log]"
        exit 1
    }
    set budget [budgets]
    set md [list "| Runtime | Bytes | Row | Difference | Status |" "|---|---:|---:|---:|---|"]
    set over {}
    foreach path [lsort [glob $::out/edge/lib/ztcl/runtime-edge/*/ztcl*]] {
        set name edge-[file tail [file dirname $path]]
        set bytes [file size $path]
        if {![dict exists $budget $name]} {
            puts stderr "size: no row $name in tools/bench/size-budget.tsv"
            exit 1
        }
        set row [dict get $budget $name]
        set ok [expr {$bytes <= $row}]
        if {!$ok} {lappend over $name}
        lappend md [format {| %s | %d | %d | %+d | %s |} $name $bytes $row [expr {$bytes - $row}] [expr {$ok ? "ok" : "over"}]]
    }
    summary "Size of the edge runtimes" $md
    if {[llength $over]} {puts stderr "size: over the row: [join $over {, }]"}
    expr {![llength $over]}
}
if {$edge} {exit [expr {![edgeReport] && $check}]}
proc build {name args} {
    set cmd [list ::exec zig build -Doptimize=ReleaseFast -Dstrip=true -Dsize-plant=$::plant --prefix $::out/$name {*}$args]
    if {[catch {{*}$cmd >& $::out/$name.log}]} {
        puts stderr "the build $name failed:"
        puts stderr [run::read $::out/$name.log]
        exit 1
    }
    sizeOf $::out/$name/bin/$::exe
}
# Start each build in the background first, SIZE_JOBS at a time, so that
# the builds run in parallel. The builds below then find their files in
# the Zig cache. A failed build fails again below, with its log.
set jobs [env SIZE_JOBS 4]
set started 0
set pids {}
proc waitAll {} {
    foreach ch $::pids {catch {close $ch}}
    set ::pids {}
}
proc start {name args} {
    lappend ::pids [open |[list zig build {*}$args >& $::out/$name.log] w]
    incr ::started
    if {$::started % $::jobs == 0} waitAll
}
# The flags are the ones of `build`, -Doptimize=ReleaseFast with them: a
# build with other flags is a different build, and the builds below then
# start again with no cache (ztcl#1294).
set common [list -Doptimize=ReleaseFast -Dstrip=true -Dsize-plant=$plant]
start core {*}$common --prefix $out/core -Dbatteries=core
start full {*}$common --prefix $out/full -Dbatteries=full
foreach m $mods {
    start no-$m {*}$common --prefix $out/no-$m -Dbatteries=full -Dmod-$m=false
}
if {$wasm} {
    start wasm wasm -Dsize-plant=$plant --prefix $out/wasm
    start wasm-core wasm -Dbatteries=core --prefix $out/wasm-core
}
waitAll
set core [build core -Dbatteries=core]
set full [build full -Dbatteries=full]
set rows [list [list core $core] [list full $full]]
set rest [expr {$full - $core}]
foreach m $mods {
    set without [build no-$m -Dbatteries=full -Dmod-$m=false]
    lappend rows [list $m [expr {$full - $without}]]
    set rest [expr {$rest - ($full - $without)}]
}
if {!$quick} {lappend rows [list table $rest]}
if {$wasm} {
    foreach {n args dir} [list wasm {} wasm wasm-core {-Dbatteries=core} wasm-core] {
        if {[catch {::exec zig build wasm -Dsize-plant=$plant {*}$args --prefix $out/$dir >& $out/$n.log}]} {
            puts stderr [run::read $out/$n.log]
            exit 1
        }
    }
    lappend rows [list wasm [sizeOf $out/wasm/lib/ztcl.wasm]] [list wasm-core [sizeOf $out/wasm-core/lib/ztcl.wasm]]
}
set f [open $out/size.tsv w]
puts $f "row\tbytes"
foreach r $rows {puts $f [join $r \t]}
close $f
# The table and the check.
set target $uname
array set budget [budgets]
set md {}
lappend md "| Row | Bytes | Budget | Limit (+10 %) | Status |" "|---|---:|---:|---:|---|"
set bad 0
foreach r $rows {
    lassign $r name b
    set lim ""
    set st ""
    if {$name eq "full"} {
        set lim 6850000
        if {$target ne "Linux x86_64"} {set lim ""}
    } elseif {$name eq "wasm"} {
        set lim 1600000
    } elseif {$name eq "wasm-core"} {
        set lim 1000000
    } elseif {$name ne "core" && [info exists budget($name)]} {
        set lim [expr {int($budget($name) * 1.1)}]
    }
    if {$lim ne ""} {
        set st [expr {$b <= $lim ? "ok" : "over"}]
        if {$st eq "over"} {set bad 1}
    }
    lappend md [format {| %s | %d | %s | %s | %s |} $name $b [expr {[info exists budget($name)] ? $budget($name) : ""}] $lim $st]
}
set f [open $out/size.md w]
puts $f [join $md \n]
close $f
summary "Size of the `ztcl` program and the modules ($target)" $md
set rc [expr {$check && $bad}]
if {$check && $rc} {
    if {[info exists ::env(GITHUB_ACTIONS)] && $::env(GITHUB_ACTIONS) ne ""} {
        puts "::warning title=Size::a row is over its size goal (see the job summary)"
    }
    puts stderr "size: a row is over its goal"
    if {$strict} {exit 1}
}
exit 0
