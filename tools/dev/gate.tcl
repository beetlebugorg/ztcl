# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# ./dev gate: the gate of main (ztcl#2408). The fast lander lands with no
# compile; the gate compiles and tests main at its newest commit.
#
#   ./dev gate once REPO   one run on origin/main of a repository
#   ./dev gate watch       a run on each repository every hour, and every
#                          10 min while a main is red
#
# A run makes the worktree WORK/gate-REPO at origin/main and runs the steps
# of the repository (the table below) with the cache WORK/cache-REPO. A
# missing file of the cache is no fault of main: the run tries once more
# with a fresh cache. A failed run of GitHub on the same commit makes the
# gate red too, for the workflows of dev::gate::workflows only. Red:
# WORK/freeze-REPO gets the failures, the lander lands only land/fix-*
# branches, and the events log gets RED. Green: the freeze goes, and the
# events log gets GREEN.
#
# The settings of the lander (lander/settings.tcl) apply, and one more key:
# `wrap`, a command prefix for the steps, such as a slot of the host that
# limits the builds at once (default: none).

namespace eval dev::gate {
    # repo -> the steps, each a shell command in the worktree.
    variable steps [dict create]
}

proc dev::gate::steps {repo list} {
    variable steps
    dict set steps $repo $list
}

dev::gate::steps ztcl {
    {zig fmt --check build.zig src}
    {zig build -Dcext=true}
    {zig build test}
    {zig build -Dtarget=x86_64-windows-gnu -p zig-out/cross-windows}
    {zig build -Dtarget=aarch64-macos -p zig-out/cross-macos}
    {zig build wasm wasm-threads wasm-shell wasm-host wasm-aot}
    {zig build -Dtarget=wasm32-wasi -p zig-out/cross-wasi}
    {./dev check run edge-size}
    {./dev check run jit-diff suite-9.1-all}
}
# One Debug `ztcl` program with the C API (-Dcext=true) serves jit-diff
# and the Tcl 9.1 suite: no check compiles a program of its own
# (ztcl#2507). The unit tests are a test binary of their own.
# The JIT and the interpreter give the same results on tests/jit/ (rule 10
# of AGENTS.md): a change of the interpreter (src/interp/) once broke a test of the JIT,
# and no check of the lander ran it, because the area of the JIT does not
# cover the core (#2460, 2026-12-15).
#
# The WebAssembly builds of ztcl run too: a change of the core for the
# folder of the process once broke them with each native step green
# (2026-12-14).
# Each wasm target builds: the gate built only `wasm`, and three changes
# broke `wasm-threads` and `wasm-aot` for a day (2026-12-15).
#
# The edge runtimes fit their rows of tools/bench/size-budget.tsv: the
# check builds three small runtimes (ztcl#1391).
#
# Each repository also builds for Windows and macOS from Linux, in its own
# prefix: a change for Linux once broke the Windows build of ztk for hours,
# with each Linux check green (ztk#2397, 2026-12-14).
#
# ztk: the C ABI and the Go and Rust bindings build too (a change of the API
# once broke them with a green gate, 2026-12-12).
dev::gate::steps ztk {
    {zig build}
    {zig build test}
    {zig build wasm}
    {zig build libztk bindings}
    {cd bindings/go && PKG_CONFIG_PATH=$PWD/../../zig-out/lib/pkgconfig go vet ./...}
    {cd bindings/rust && ZTK_LIB_DIR=$PWD/../../zig-out/lib cargo build -q --tests}
    {zig build -Dtarget=x86_64-windows-gnu -p zig-out/cross-windows}
    {zig build -Dtarget=aarch64-macos -p zig-out/cross-macos}
}

# The steps of a repository: the key `steps` of the settings (repo ->
# steps) first, else the table. "" when it has none.
proc dev::gate::stepsOf {repo} {
    variable steps
    set own {}
    catch {set own [dev::lander::setting steps]}
    if {[dict exists $own $repo]} { return [dict get $own $repo] }
    if {[dict exists $steps $repo]} { return [dict get $steps $repo] }
    return ""
}

# The shell command of the steps of a repository, with the cache CACHE.
proc dev::gate::command {repo cache} {
    set parts [list "export ZIG_LOCAL_CACHE_DIR=$cache"]
    foreach s [stepsOf $repo] { lappend parts "($s)" }
    join $parts " && "
}

# Runs the steps; gives {exit-code log-text}.
proc dev::gate::runSteps {repo wt cache log} {
    set wrap {}
    catch {set wrap [dev::lander::setting wrap]}
    set rc [catch {exec {*}$wrap sh -c "cd [list $wt] && [command $repo $cache]" > $log 2>@1}]
    return $rc
}

# The names of the failed runs of GitHub on the commit SHA of main.
proc dev::gate::githubFails {repo sha} {
    if {[catch {dev::lander::slug $repo} slug]} { return "" }
    if {[catch {exec gh run list -R $slug -b main -L 20 --json headSha,name,conclusion  -q ".\[\]|select(.headSha==\"$sha\" and .conclusion==\"failure\")|.name" 2>@1} out]} { return "" }
    set counted [workflows $repo]
    set bad {}
    foreach name [split [string trim $out] \n] {
        if {$name ne "" && $name in $counted} { lappend bad $name }
    }
    join [lsort -unique $bad] ,
}

# The workflows of GitHub whose failure on main makes the gate red: the
# key `workflows` of the settings (repo -> names), else Main check and
# Docs. A workflow that a person starts by hand to test something, such
# as a run on desktop stacks, does not count.
proc dev::gate::workflows {repo} {
    set own {}
    catch {set own [dev::lander::setting workflows]}
    if {[dict exists $own $repo]} { return [dict get $own $repo] }
    return {{Main check} Docs}
}

# The workflows of `workflows` whose last finished run on main failed,
# whatever commit it ran on; "" when each passed or GitHub gives no
# answer. A cancelled run does not count: a newer push cancels a Docs run.
# The lander reads it before each pass, so a red main stops the lands in
# minutes, not at the next round of the gate.
proc dev::gate::lastFails {repo} {
    # The tests of the lander give the answer of GitHub here.
    if {[info exists ::env(DEV_LAST_FAILS)]} { return $::env(DEV_LAST_FAILS) }
    if {[catch {dev::lander::slug $repo} slug]} { return "" }
    set bad {}
    foreach name [workflows $repo] {
        if {[catch {exec gh run list -R $slug -b main -w $name -L 10 --json status,conclusion  -q {[.[]|select(.status=="completed" and .conclusion!="cancelled" and .conclusion!="skipped")][0].conclusion} 2>@1} out]} continue
        if {[string trim $out] eq "failure"} { lappend bad $name }
    }
    join $bad ,
}

# One run. Gives 1 when main is green.
proc dev::gate::once {repo} {
    set src [dev::lander::checkout $repo]
    set wt [dev::lander::workFile gate-$repo]
    set log [dev::lander::workFile gate-$repo.log]
    set freeze [dev::lander::workFile freeze-$repo]
    if {[stepsOf $repo] eq ""} { dev::fail "gate: no steps for $repo" }
    set lock [dev::land::lock [dev::lander::workFile gatelock-$repo] "gate $repo"]
    try {
        exec git -C $src fetch -q origin 2>@1
        catch {exec git -C $src worktree remove --force $wt 2>@1}
        exec git -C $src worktree add -q --detach $wt origin/main 2>@1
        # The packages of the main checkout: a package fetched again can
        # differ (a fresh fetch of the SQLite zip in a build on this host
        # keeps its top folder, so its hash does not match). The build
        # fetches only what is missing.
        if {[file isdirectory $src/zig-pkg]} {
            catch {exec cp -a $src/zig-pkg $wt/ 2>@1}
        }
        set full [exec git -C $wt rev-parse HEAD]
        set sha [string range $full 0 9]
        dev::lander::event GATE $repo "$sha start"
        set t0 [clock seconds]
        set rc [runSteps $repo $wt [dev::lander::workFile cache-$repo] $log]
        if {$rc && [string first FileNotFound [dev::read $log]] >= 0} {
            set fresh [dev::lander::workFile cache-$repo-fresh]
            set rc [runSteps $repo $wt $fresh $log]
            file delete -force $fresh
        }
        set bad [githubFails $repo $full]
        if {$bad ne ""} {
            set rc 1
            dev::write $log "GitHub runs failed on $sha: $bad\n" a
        }
        set m [expr {([clock seconds] - $t0) / 60}]
        if {!$rc} {
            file delete -force $freeze
            dev::lander::event GREEN $repo "$sha $m"
            return 1
        }
        set lines [lsearch -all -inline -regexp [split [dev::read $log] \n] {error:|failed|FAIL}]
        dev::write $freeze "main $sha of $repo is red ([clock format [clock seconds] -format %H:%M])\n[join [lrange $lines 0 29] \n]\n"
        dev::lander::event RED $repo "$sha $m [string range [lindex $lines 0] 0 149]"
        return 0
    } finally {
        catch {exec git -C $src worktree remove --force $wt 2>@1}
        file delete -force $lock
    }
}

# The commit of main on the remote of a repository, or "" when the remote
# does not answer.
proc dev::gate::head {repo} {
    set src [dev::lander::checkout $repo]
    if {[catch {exec git -C $src ls-remote origin refs/heads/main} out]} { return "" }
    return [lindex $out 0]
}

dev::command gate {
    Compile and test main; a red main stops the lands but land/fix-*.
}

dev::sub gate once {
    One run of the gate on origin/main of a repository.
} {
    repo "" "the repository, a name of the settings of the lander"
} {
    if {![dev::gate::once $repo]} { dev::fail "gate: main of $repo is red" }
}

dev::sub gate watch {
    A run on each repository of the settings with gate steps every hour,
    and every 10 min while a main is red (only the red repositories, and
    within -poll seconds of a new commit on a red main).
} {
    -every 3600 "the seconds between two rounds while each main is green"
    -redwait 600 "the seconds between two rounds while a main is red"
    -poll 60 "the seconds between two looks at a red main for a new commit"
    -once flag "one round, then stop"
} {
    # A red main holds every land of its repository, so a round while a
    # main is red runs only the red repositories, and a new commit on a red
    # main (the fix) starts its run within -poll seconds. A full round still
    # runs each hour.
    set red {}
    set full 0
    while 1 {
        if {[llength $red] && [clock seconds] - $full < $every} {
            set repos $red
        } else {
            set repos [dict keys [dev::lander::setting repos]]
            set full [clock seconds]
        }
        set red {}
        foreach repo $repos {
            if {[dev::gate::stepsOf $repo] eq ""} continue
            if {[catch {dev::gate::once $repo} green]} {
                dev::lander::event ERROR $repo "gate: [lindex [split $green \n] 0]"
                set green 1
            }
            if {!$green} { lappend red $repo }
        }
        if {$once} break
        if {![llength $red]} { after [expr {$every * 1000}]; continue }
        set heads [lmap repo $red { dev::gate::head $repo }]
        set end [expr {[clock seconds] + $redwait}]
        while {[clock seconds] < $end} {
            after [expr {$poll * 1000}]
            if {[lmap repo $red { dev::gate::head $repo }] ne $heads} break
        }
    }
}
