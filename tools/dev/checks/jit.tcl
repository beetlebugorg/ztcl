# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The checks of the area jit: the JIT agrees with the interpreter, the
# AOT target makes the code of the JIT, and the interpreter did not slow
# down (docs/dev/dev-tool.md). The checks of a release build use the
# runner of .dev/out/MODE, so no build replaces the Debug `ztcl` program.

namespace eval dev::check {

# The probe of the JIT: each backend of this host runs its own tests.
check jit-probe jit {
    zig build jit-probe
}

# The code region of the JIT in the Debug `ztcl` program is at least 256 MiB.
check jit-bss jit -needs linux {
    set z [runner]
    set size 0
    foreach line [split [sh size -A [shellQuote $z]] \n] {
        if {[lindex $line 0] eq ".bss.ztcl_jit"} {set size [lindex $line 1]}
    }
    # LLD on aarch64 Linux puts the section in .bss: read the size of the
    # symbol (#2455).
    if {$size == 0} {
        foreach line [split [sh nm -S [shellQuote $z] | grep -F jit.mem.space] \n] {
            if {[regexp {^\S+ (\S+) \S jit\.mem\.space$} $line - hex]} {scan $hex %llx size}
        }
    }
    metric code-region [expr {$size / 1048576}] MiB -better high
    expect $size >= 268435456 "the code region of the JIT is too small"
}

# The AOT target makes the same tier 1 code as the JIT on tests/jit/,
# and two runs make the same code.
check aot-check jit {
    set out [sh [shellQuote [runner]] --allow file,channels,exec,env --tclsh tools/jit/aot-check.tcl]
    if {[regexp {(\d+) scripts, (\d+) functions checked, (\d+) failures} $out - s f bad]} {
        metric functions $f "" -better high
        metric failures $bad
    }
    if {[regexp {(\d+) bytes each} $out - b]} {metric bytes-per-instruction $b B}
}

# Each script of tests/jit/ built with ztcl build --aot gives the output
# of a build with no AOT code.
check aot-build jit -needs aot-region {
    set d [file join [env DEV_RUN] aot]
    zig build -Daot-region --prefix $d
    set scripts [lmap f [lsort [glob tests/jit/*.tcl]] {
        if {[file tail $f] in {depth.tcl direct_call.tcl}} continue
        set f
    }]
    sh -cases [shellQuote [runner]] --allow file,channels,exec,env --tclsh tools/jit/aot-build.tcl $d/bin/ztcl {*}$scripts
}

# The JIT and the interpreter give the same output, errors, compute
# units, and memory on each test script, in the Debug `ztcl` program.
check jit-diff jit -limit 7200 {
    set z [runner]
    step "compare the modes"
    set out [sh -cases [shellQuote [runner]] --allow file,channels,exec,env --tclsh tools/jit/jit-diff.tcl -r [shellQuote $z]]
    if {[regexp {(\d+) scripts} $out - n]} {metric scripts $n "" -better high}
}

# The count of user instructions of the ReleaseFast `ztcl` program with no JIT on
# puts hi and on each script of bench/: at most 1% above the baseline.
check jit-perf jit -needs perf {
    set z [runner fast]
    step "count the instructions"
    perfCases [sh -nofail [shellQuote [runner]] --allow file,channels,exec,env --tclsh tools/bench/jit-perf.tcl -r [shellQuote $z] --check off]
}

# The compile-time regression check: the full compile of each app of the
# repo (tools/bench/compile-bench.zig) uses at most 10 % more user
# instructions for each KB of input than its line of
# tools/bench/compile-base.tsv. The apps are the Tcl files of tools/, and
# zig-out/lib/ztcl.wasm when a check of the run built it. The goal of a
# whole app is 100 ms (docs/dev/speed-compile.md).
check compile-time jit -needs perf {
    set prefix [dev::path .dev out fast]
    step "build the compile benchmark"
    zig build compile-bench-exe -Doptimize=ReleaseFast -p $prefix
    set apps [list -name tools {*}[lsort [glob -nocomplain tools/*.tcl tools/*/*.tcl tools/*/*/*.tcl]]]
    if {[file exists zig-out/lib/ztcl.wasm]} {lappend apps -- zig-out/lib/ztcl.wasm}
    set out [sh -nofail [shellQuote [file join $prefix bin [exe compile-bench]]] -base tools/bench/compile-base.tsv {*}$apps]
    foreach line [split $out \n] {
        if {[regexp {^(ok|FAIL) (\S+): ([\d.]+) } $line - r name got]} {
            metric compile-$name $got
            case $name [expr {$r eq "ok" ? "ok" : "fail"}] [string range $line [string length $r]+1 end]
        }
    }
}

# Random scripts give the same output in ztcl and in tclsh 8.6. The run
# takes about 15 s; the limit has room for the build of the fast `ztcl`
# program when no check of the run built it first (7 min on 4 cores).
check diff-tclsh jit -needs tclsh8.6 -limit 900 {
    set z [runner fast]
    sh -cases [shellQuote [file normalize $z]] --allow file,channels,exec --tclsh tools/suite/diff-tclsh.tcl -r [shellQuote [file normalize $z]] -t tclsh8.6 -n 200 -s 1
}

}

# Reads the lines of tools/bench/jit-perf.tcl: NAME GOT WANT RATIO ok|FAIL. Each line
# is a case, and the count of each script a metric.
namespace eval dev::ck {}
proc dev::ck::perfCases {out} {
    foreach line [split $out \n] {
        if {[llength $line] != 5 || [lindex $line 4] ni {ok FAIL}} continue
        lassign $line name got want ratio r
        metric instructions-$name $got
        case $name [expr {$r eq "ok" ? "ok" : "fail"}] "$got, baseline $want ($ratio)"
    }
}
