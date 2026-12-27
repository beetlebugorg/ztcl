# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The checks of the area targets: the programs of ztcl build for each
# target, the stripped builds, the page of the targets, the sizes, and
# the build for Windows (docs/dev/dev-tool.md).

namespace eval dev::check {

# ztcl build makes a program with a payload for the host and for each
# runtime target. The Windows programs import only the system DLLs.
check build-native targets {
    # Two compiles at once fit the memory cap of a check (8 GB): each
    # LLVM compile of the program takes 3 to 4 GB (ztcl#2358).
    zig build -j2 install runtimes
    set z [file normalize [runner]]
    set d [tmp app]
    file mkdir $d/data
    dev::write $d/main.tcl "puts \"hello from \[file tail \[info script\]\] \$argv\"\nsource \[file join \[file dirname \[info script\]\] lib.tcl\]\n"
    dev::write $d/lib.tcl "set f \[open //zipfs:/app/data/msg.txt\]\nputs \[gets \$f\]\nclose \$f\n"
    dev::write $d/data/msg.txt "a file in the payload\n"
    want "a build for the host" [dict get [prog -dir $d $z build -o hello --embed lib.tcl --embed data main.tcl] code] 0
    want "the program runs" [dict get [prog -dir $d ./hello a b] out] "hello from main.tcl a b\na file in the payload"
    metric program-size [expr {[file size $d/hello] / 1024}] KiB
    foreach t {x86_64-linux aarch64-linux x86_64-macos aarch64-macos x86_64-windows aarch64-windows} {
        set r [prog -dir $d $z build --target $t -o hello-$t --embed lib.tcl --embed data main.tcl]
        want "a build for $t" [dict get $r code] 0
    }
    sh -cases [shellQuote $z] --allow file,channels --tclsh tools/pe-imports.tcl $d/hello-x86_64-windows $d/hello-aarch64-windows
    if {[auto_execok qemu-aarch64] ne ""} {
        want "the arm64 program runs in qemu" [lindex [split [dict get [prog -dir $d qemu-aarch64 ./hello-aarch64-linux x] out] \n] 0] "hello from main.tcl x"
    }
}

# ztcl build --strip leaves out the features that a script does not use,
# and --check and --profile find the ones that it needs.
check strip targets {
    sh -cases [shellQuote [runner]] --allow file,channels,exec,env --tclsh tests/strip.tcl [shellQuote [file normalize [runner]]]
}

# The stripped build compiles with each feature of src/features_table.zig
# left out: a Debug build of the host, 27 s on Windows after a change of
# src/. A land runs it; the check strip, which runs the stripped
# programs, waits for the night.
check strip-compile targets {
    set names [lsort -unique [lmap {- n} [regexp -all -inline {\.name = "([a-z0-9_]+)"} [dev::read src/features_table.zig]] {set n}]]
    if {![llength $names]} {fail "no feature in src/features_table.zig"}
    zig build -Ddrop=[join $names ,] -p [file join [env DEV_RUN] strip-compile]
}

# The edge runtimes build, run a program, and name the parts that they do
# not have (ztcl#1387).
check edge targets {
    sh -cases [shellQuote [runner]] --allow file,channels,exec,env --tclsh tests/edge.tcl [shellQuote [file normalize [runner]]]
}

# Each edge runtime fits its row of tools/bench/size-budget.tsv (ztcl#1391).
check edge-size targets {
    sh [shellQuote [runner]] --allow file,channels,exec,env --tclsh tools/bench/size-report.tcl --edge --check
}

# docs/targets.md has a row for each runtime target of build.zig, and the
# row says tier 1 when the target has a JIT backend in src/jit.zig.
check targets targets {
    regexp {const runtime_targets = [^\{]*\{ ([^\}]*) \};} [dev::read build.zig] - list
    set targets [string map {\" "" , ""} $list]
    if {![llength $targets]} {fail "no runtime_targets in build.zig"}
    regexp {pub const backend =(.*?);\n} [dev::read src/jit.zig] - backend
    set jit [lmap {- a o} [regexp -all -inline {arch == \.([a-z0-9_]+) and builtin\.os\.tag == \.([a-z]+)\)} $backend] {string cat $a - $o}]
    set page [dev::read docs/targets.md]
    foreach t $targets {
        if {![regexp -line "^\\| `$t` \\|.*$" $page row]} {
            case $t fail "docs/targets.md has no row"
            continue
        }
        set tier1 [string match "*| tier 1*" $row]
        if {($t in $jit) == $tier1} {
            case $t ok [expr {$tier1 ? "tier 1" : ""}]
        } else {
            case $t fail [expr {$tier1 ? "no JIT, and the row says tier 1" : "a JIT, and the row does not say tier 1"}]
        }
    }
    metric targets [llength $targets]
}

# Each script of bench/size/ ends in 10 s in the ReleaseFast `ztcl` program.
check size targets {
    set z [runner fast]
    foreach f [lsort [glob bench/size/*.tcl]] {
        set name [file rootname [file tail $f]]
        set r ""
        set t [ms {set r [prog timeout 15 $z $f]}]
        metric ms-$name $t ms
        if {[dict get $r code] ne "0"} {
            case $name fail "no result in 15 s"
        } elseif {$t > 10000} {
            case $name fail "$t ms, limit 10000 ms"
        } else {
            case $name ok "$t ms ([dict get $r out])"
        }
    }
}

# The `ztcl` program compiles for each target of the matrix.
check check-targets targets {
    zig build check-targets
}

# The `ztcl` program builds for Windows, and imports only the system DLLs.
check windows targets -limit 7200 {
    set d [file join [env DEV_RUN] windows]
    file delete -force $d
    zig build -Dtarget=x86_64-windows -p $d
    metric size [expr {[file size $d/bin/ztcl.exe] / 1024}] KiB
    sh -cases [shellQuote [file normalize [runner]]] --allow file,channels --tclsh tools/pe-imports.tcl $d/bin/ztcl.exe
}

}
