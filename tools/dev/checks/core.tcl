# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The checks of the area core: the `ztcl` program, its unit tests, its command
# line, and the parts of src/ with their own tests (docs/dev/dev-tool.md).
#
#   check NAME AREA ?-needs WORDS? ?-uses CHECKS? ?-limit SECS? BODY
#
# A body is Tcl with the procs of tools/dev/check/api.tcl. The CLI checks
# of the `ztcl` program are in core-cli.tcl, and the fuzzers and the protocol
# checks in core-fuzz.tcl.

namespace eval dev::check {

# The Debug `ztcl` program builds. Its size is a metric.
check build core {
    set exe [runner]
    metric size [expr {[file size $exe] / 1024}] KiB
}

# The Zig files have the format of zig fmt.
check fmt core -limit 600 {
    zig fmt --check build.zig src
}

# Each BSD-2-Clause header has the line "Copyright (c) 2026 Jeremy
# Collins" before its SPDX line (tools/copyright.tcl).
check copyright core {
    sh [shellQuote [runner]] --allow file,channels,exec --tclsh tools/copyright.tcl
}

# The hook of Claude Code (tools/claude/guard.tcl) denies the calls that
# break a rule and lets the others go, also with a long command.
check guard core {
    set exe [runner]
    sh [shellQuote $exe] --allow file,channels,exec --tclsh tests/claude/guard.tcl [shellQuote $exe]
}

# The fail line of a check with failed cases names the cases.
check fail-line core {
    sh [shellQuote [runner]] --allow file,channels,exec --tclsh tests/dev/fail-line.tcl
}

# Standard output and standard error in one file, and a shared standard input.
check std-files core {
    set exe [runner]
    sh [shellQuote $exe] --allow file,channels,exec --tclsh tests/dev/std-files.tcl [shellQuote $exe]
}

# The program of the suite stays a build with the C API in a full run,
# and the suite refuses one without it.
check check-runner core {
    sh [shellQuote [runner]] --allow file,channels --tclsh tests/dev/check-runner.tcl
    sh [shellQuote [runner]] --allow file,channels,exec,env --tclsh tests/dev/check-lanes.tcl
}

# The compare of a run of the suite with no JIT and one with the JIT.
check suite-compare core {
    sh [shellQuote [runner]] --allow file,channels --tclsh tests/dev/suite-compare.tcl
}

# The compare of two records of the suite of the Windows nightly run.
check new-fails core {
    sh [shellQuote [runner]] --allow file,channels --tclsh tests/dev/new-fails.tcl
}

# The fast lander (./dev lander, ztcl#2408) on a test repo with a bare
# origin: the lands, the skips, the union of the test imports, the freeze.
check lander core {
    sh [shellQuote [runner]] --allow file,channels,exec,env,clock --tclsh tests/dev/lander.tcl
}

# ./dev start on a test repo with a bare origin: the names of its
# branches, KIND/NUMBER-WHAT-CHANGES, and the work of an issue it finds.
check dev-start core {
    sh [shellQuote [runner]] --allow file,channels,exec,env,clock --tclsh tests/dev/start.tcl
}

# The Docs proof of the lander: two failed runs of one tip of a branch
# start no more runs, also when main moves.
check docs-proof core {
    sh [shellQuote [runner]] --allow file,channels,exec --tclsh tests/dev/docs-proof.tcl
}

# The store of finished builds: the platform and the name of a build.
check store core {
    sh [shellQuote [runner]] --allow file,channels,exec,env --tclsh tests/dev/store.tcl
}

# The issues of the commits of a land: "Closes #N" and "Closes REPO#N" of
# the repo of the work (ztcl#2527).
check land-issues core {
    sh [shellQuote [runner]] --allow file,channels,exec,env --tclsh tests/dev/land-issues.tcl
}

# The lander says why it skips a branch: on its issues, else on its tip.
check say-skip core {
    sh [shellQuote [runner]] --allow file,channels,exec --tclsh tests/dev/say-skip.tcl
}

# The changelog tool: the print and a release leave out an entry with
# the line <!-- notes: no -->, and the release moves its file too.
check changelog core {
    sh [shellQuote [runner]] --allow file,channels,exec --tclsh tests/dev/changelog.tcl
}

# The failure lines of a check that fails on main too: a branch that makes
# the failure worse, such as a file more over its limit, stops the land.
check land-fails core {
    sh [shellQuote [runner]] --allow file,channels,exec --tclsh tests/dev/land-fails.tcl
}

# The dev tool loads: it sources each file of tools/dev/ at its start, so
# a script there that runs on its own breaks each ./dev command
# (2026-12-19).
check dev-load core {
    sh [shellQuote [file join [pwd] dev]] help
}

# The proof that a split of Zig files only moves code finds each kind of
# loss.
check split-check core {
    sh [shellQuote [runner]] --allow file,channels,exec,env --tclsh tests/dev/split-check.tcl
}

# The size of each Zig file of src/: 2,000 lines, or the row of
# tools/build/file-size.tsv (ztcl#537).
check file-size core {
    sh [shellQuote [runner]] --allow file,channels --tclsh tools/build/file-size.tcl
}

# The packages, the C sources, the dynamic libraries, and the start of the
# Debug `ztcl` program against ci/bloat.txt, and the test of that tool
# (tools/bloat.tcl, ztcl#188).
check bloat core -needs git {
    set z [shellQuote [runner]]
    set tool "$z --allow file,channels,exec,env --tclsh"
    sh -cases $tool tests/bloat.tcl
    sh -cases $tool tools/bloat.tcl deps
    if {$::tcl_platform(platform) eq "unix"} {
        sh -cases $tool tools/bloat.tcl libs $z
        sh -cases $tool tools/bloat.tcl start debug $z
    }
}

# The review marks of the ledger: the lines "Reviewer:" and "Review:" of
# a land (ztcl#2522).
check ledger-reviews core {
    sh [shellQuote [runner]] --allow file,channels --tclsh tests/dev/ledger-reviews.tcl
}

# ./dev retro: the counts of the events and the rules of a proposal
# (ztcl#2523).
check retro core {
    sh [shellQuote [runner]] --allow file,channels --tclsh tests/dev/retro.tcl
}

# ./dev suite pages -platforms: how the runs of several platforms combine
# (ztcl#2610).
check suite-combine core {
    sh [shellQuote [runner]] --allow file,channels --tclsh tests/dev/suite-combine.tcl
}

# The records of a run of the suite keep a test with a name above ASCII
# whole on Linux and macOS (ztcl#2610).
check suite-record core {
    sh [shellQuote [runner]] --allow file,channels,exec --tclsh tests/dev/suite-record.tcl
}

# The check of the artifact suite-pages before its files go into the tree.
check pages-artifact core {
    sh [shellQuote [runner]] --allow file,channels --tclsh tests/dev/pages-artifact.tcl
}

# The AVR compiler (src/avr/): each script of tests/avr/ gives the same
# output on the fake board in Tcl and in the simulator of each chip.
check avr core {
    sh [shellQuote [runner]] --allow file,channels,interp,package --tclsh tests/avr/run.tcl
}

# The Tcl OS (ztcl#2440): the image for the Pi Zero 2 W boots in QEMU
# raspi3b and prints its banner and the output of tests/tclos/hello.tcl
# on the UART (tools/tclos/qemu.tcl, 30 seconds at most).
check tclos core -needs {qemu-system-aarch64} {
    set out [dev::path .dev out tclos]
    step "build the image"
    zig build tclos -Dtclos-qemu-exit=true -p $out
    step "boot it in QEMU"
    ztcl tools/tclos/qemu.tcl [file join $out tclos pizero2w kernel8.img]
}

# The framebuffer of the Tcl OS (ztcl#2440): the image draws the test
# pattern of src/tclos.zig, and the screendump of QEMU raspi3b has
# the same pixels (tools/tclos/qemu-fb.tcl, 30 seconds at most).
check tclos-fb core -needs {qemu-system-aarch64} {
    set out [dev::path .dev out tclos-fb]
    step "build the image"
    zig build tclos -Dtclos-fb-test=true -p $out
    step "boot it and take a picture"
    sh [shellQuote [runner]] --allow file,channels,exec,env,event --tclsh tools/tclos/qemu-fb.tcl [shellQuote [file join $out tclos pizero2w kernel8.img]]
}

# The SD card of the Tcl OS (ztcl#2573): the image attaches the card,
# reads a known block, and detaches the card, three times, in QEMU
# raspi3b (tools/tclos/qemu-sd.tcl, 30 seconds at most for each card).
check tclos-sd core -needs {qemu-system-aarch64} {
    set out [dev::path .dev out tclos-sd]
    step "build the image"
    zig build tclos -Dtclos-sd-test=true -Dtclos-qemu-exit=true -p $out
    step "boot it with a card"
    ztcl tools/tclos/qemu-sd.tcl [file join $out tclos pizero2w kernel8.img]
}

# A program for Linux on core 2 of the Tcl OS gets its memory, and gives it
# back, in QEMU raspi3ap (tools/tclos/qemu-linux.tcl, 60 seconds at most).
check tclos-linux core -needs {qemu-system-aarch64} {
    set out [dev::path .dev out tclos-linux]
    step "build the image"
    zig build tclos -Dtclos-linux-test=true -Dtclos-qemu-exit=true -p $out
    step "run the program in it"
    ztcl tools/tclos/qemu-linux.tcl [file join $out tclos pizero2w kernel8.img]
}

# The gate of main (./dev gate, ztcl#2408) on a test repo: red, the
# freeze of the lander, and green.
check gate core {
    sh [shellQuote [runner]] --allow file,channels,exec,env,event --tclsh tests/dev/gate.tcl
}

# The queues of the workers (./dev queue, ztcl#2408), with a fake gh.
check queue core {
    sh [shellQuote [runner]] --allow file,channels,exec,env --tclsh tests/dev/queue.tcl
}

# The rules of the coordinator (./dev coord, ztcl#2408), with a fake gh.
check coord core {
    sh [shellQuote [runner]] --allow file,channels,exec,env --tclsh tests/dev/coord.tcl
}

# The separation of the branches in flight (./dev sep, ztcl#2497), on a
# small repository of its own.
check sep core {
    sh [shellQuote [runner]] --allow file,channels,exec,env --tclsh tests/dev/sep.tcl
}

# The unit tests of the `ztcl` program.
check unit core {
    zigTests [zig build test --summary all]
}

# Each test of src/ runs in a program of `zig build test`, or has a reason
# in tools/build/dead-tests.tsv (ztcl#2588). The programs are those of the
# check unit, so the build compiles nothing after it.
check dead-tests core -uses unit {
    set tool "[shellQuote [runner]] --allow file,channels,exec,env --tclsh"
    sh -cases $tool tests/dev/dead-tests.tcl
    file delete -force zig-out/test-names
    zig build test-names
    sh -cases $tool tools/build/dead-tests.tcl
}

# The cases of ztcl::template, in the `ztcl` program and in tclsh 8.6 when the
# host has one: with render, compile, and build, and in a standalone
# file of build with no ztcl::template.
check template core {
    set exe [runner]
    set f [file join [tmp template] cases.tcl]
    sh -cases $exe --allow file,channels,package --tclsh tests/template/run.tcl -emit $f
    sh $exe $f
    case "standalone file" ok
    if {[auto_execok tclsh8.6] ne ""} {
        sh tclsh8.6 $f
        case "standalone file in tclsh 8.6" ok
    }
}

# The cases of the Tcl unit tests (tests/unit/) in tclsh 8.6, when the
# host has one. A case gives the result of tclsh, or has -ztcl or
# -notclsh (src/testhost.zig).
check unit-tclsh core {
    if {[auto_execok tclsh8.6] eq ""} {
        case "tclsh 8.6" skip
        return
    }
    sh tclsh8.6 tools/suite/unit-tclsh.tcl tests/unit
    case "tclsh 8.6" ok
}

# The unit tests with the precise GC.
check unit-gc core {
    zigTests [zig build test -Dgc-precise=true --summary all]
}

# A getOrPut makes an entry with an undefined value. A `try` before the value is
# set leaves that entry in the table when the memory ends, and a later walk reads
# it (ztcl#2613). The tables of the files in `gone` are dropped with the error.
check getorput core {
    set gone {compact.zig markdown/block.zig search/read.zig search/segment.zig}
    foreach f [split [exec git ls-files src] \n] {
        if {![string match *.zig $f] || [string range $f 4 end] in $gone} continue
        set lines [split [dev::read $f] \n]
        for {set i 0} {$i < [llength $lines]} {incr i} {
            if {![regexp {const (\w+) = .*getOrPut\w*\(} [lindex $lines $i] - g]} continue
            for {set k [expr {$i + 1}]} {$k < $i + 12} {incr k} {
                set l [lindex $lines $k]
                if {[regexp {\m(errdefer|catch|test|t\.expect|testing)\M} $l]} break
                if {[regexp {\mtry\M} $l]} {case $f:[expr {$k + 1}] fail "a try before the value of $g is set"; break}
                if {[string match "*$g.value_ptr.\\* =*" $l]} break
            }
        }
    }
    case "each getOrPut" ok
}

# The unit tests in a build with no JIT.
check unit-nojit core {
    zigTests [zig build test -Djit=false --summary all]
}

# The map of the areas knows each named module: each @import("NAME")
# with no path has an entry in tools/dev/lib/paths.tcl, and each entry
# is a file. A file that only an unknown name reaches selects too few
# areas, so ./dev merge would run too few checks.
check area-map core {
    dict for {name file} [::dev::paths::unknownNames] {
        case $name fail "$file imports it: add it to named or external in tools/dev/lib/paths.tcl"
    }
    dict for {name file} $::dev::paths::named {
        if {![file isfile $file]} {case $name fail "named module $name: no file $file"}
    }
    case names ok
}

# The module map of src/: its tests, and the counts of imports and of
# cycles. The map is an artifact.
check modmap core {
    zig test tools/build/modmap.zig
    set out [zig run tools/build/modmap.zig -- --only summary,areas,cycles]
    set md [file join [tmp map] modmap.md]
    dev::write $md $out
    artifact $md "the module map"
    if {[regexp {Imports between files[^|]*\| (\d+)} $out - n]} {metric imports $n}
    if {[regexp {Cycles \(components[^|]*\| (\d+)} $out - n]} {metric cycles $n "" -better low}
}

# ztcl::cdp drives a headless Chrome or Chromium: a page, JavaScript, the
# events of the console, a screenshot, the input events, the window size, the waits, and a close (tests/cdp-smoke.tcl).
check cdp core -needs chrome -limit 120 {
    set r [prog [runner] --allow file,channels,socket,package,clock,event,exec --tclsh tests/cdp-smoke.tcl [tmp cdp] [chrome]]
    want status [dict get $r code] 0
    set want {{eval Hi hello} {promise 42} {exception 1 ZTCL CDP EXCEPTION} {console 1} {png 1} {key ab} {mouse 1} {viewport 321x222} {clip 1} {waitfor 1 0 0} {protocol 1 ZTCL CDP ERROR} done}
    foreach line [split [string trim [dict get $r out]] \n] w $want {
        want $line $line $w
    }
}

# A -chromium or -chrome path with a space is one path (#2387). The path
# does not exist, so the start fails, and its error names the whole path.
check browser-path core {
    set d [tmp browser-path]
    set bad "$d/no such/Google Chrome"
    dev::write $d/a.tcl [string map [list @BAD@ [list $bad]] {
        package require ztcl::browser
        set bad @BAD@
        ztcl::browser configure -chromium $bad -poolsize 1 -starttimeout 5000
        catch {ztcl::browser open about:blank} m
        puts [expr {[string first "couldn't execute \"$bad\"" $m] >= 0}]
        catch {ztcl::cdp::launch -chrome $bad} m
        puts [expr {[string first "couldn't execute \"$bad\"" $m] >= 0}]
    }]
    set r [prog [runner] --allow file,channels,socket,package,clock,event,exec,env --tclsh $d/a.tcl]
    want "browser and cdp" [dict get $r out] "1\n1"
}

# A browser that ends before its port gives its reason at once, and its
# profile goes. The browser here is a shell script. Not on Windows, which
# has no watcher.
check cdp-reason core {
    if {$::tcl_platform(platform) eq "windows"} {return}
    set d [tmp cdp-reason]
    dev::write $d/fake "#!/bin/sh\necho >&2\necho 'no display here' >&2\nexit 1\n"
    file attributes $d/fake -permissions 0755
    dev::write $d/a.tcl {
        package require ztcl::cdp
        rename ::ztcl::cdp::TempDir ::made
        proc ::ztcl::cdp::TempDir {} {set ::profile [::made]}
        set t [clock milliseconds]
        catch {ztcl::cdp launch -chrome [lindex $argv 0]} m o
        puts "$m | [dict get $o -errorcode] | [expr {[clock milliseconds] - $t < 20000}]"
        for {set i 0} {[file exists $profile] && $i < 100} {incr i} {after 50}
        puts [file exists $profile]
    }
    set r [prog [runner] --allow file,channels,socket,package,clock,event,exec --tclsh $d/a.tcl $d/fake]
    want reason [dict get $r out] "the browser ended with no debug port: no display here | ZTCL CDP LAUNCH | 1\n0"
}

# A browser of ztcl::cdp launch ends, and its profile goes, when ztcl
# ends with no close: by exit, an uncaught error, SIGTERM, SIGHUP, or
# SIGKILL (#2456). Not on Windows, which has no watcher.
check cdp-exit core -needs chrome -limit 300 {
    if {$::tcl_platform(platform) eq "windows"} {return}
    set d [tmp cdp-exit]
    dev::write $d/a.tcl {
        package require ztcl::cdp
        lassign $argv info chrome mode
        set b [ztcl::cdp launch -chrome $chrome]
        set f [open $info.new w]
        puts $f "[set ${b}(pid)] [set ${b}(profile)]"
        close $f
        file rename $info.new $info
        switch $mode {
            exit {exit 0}
            error {error "an error with no catch"}
            default {vwait forever}
        }
    }
    foreach mode {exit error TERM HUP KILL} {
        set info $d/info-$mode
        set p [exec [runner] --allow file,channels,socket,package,clock,event,exec --tclsh $d/a.tcl $info [chrome] $mode >/dev/null 2>/dev/null &]
        set end [expr {[clock milliseconds] + 60000}]
        while {![file exists $info] && [clock milliseconds] < $end} {after 100}
        if {![file exists $info]} {
            catch {exec kill -KILL $p}
            want "$mode start" 0 1
            continue
        }
        set fd [open $info]
        lassign [gets $fd] cpid profile
        close $fd
        if {$mode in {TERM HUP KILL}} {exec kill -$mode $p}
        # The browser ends and the watcher deletes the profile.
        set end [expr {[clock milliseconds] + 20000}]
        while {[clock milliseconds] < $end} {
            if {[catch {exec kill -0 $cpid}] && ![file exists $profile]} break
            after 100
        }
        set alive [expr {![catch {exec kill -0 $cpid}]}]
        if {$alive} {catch {exec kill -KILL $cpid}}
        want "$mode browser and profile" "$alive [file exists $profile]" "0 0"
    }
}

# ztcl::browser on a pool of three browsers, against pages that the test
# serves on the loopback address: the page commands, a failed expect,
# reuse, isolation, the replacement of a killed browser, pages at once,
# and the stop of an idle extra (tests/browser-smoke.tcl).
check browser core -needs chrome -limit 180 {
    set r [prog [runner] --allow file,channels,socket,package,clock,event,exec --tclsh tests/browser-smoke.tcl [tmp browser] [chrome]]
    want status [dict get $r code] 0
    set want {{pool 3} {title Home} {text Saved} {in Saved} {in-text Saved} {in-miss 1 1} {in-kind 1 -in works only with the kind text} {console saved} {key Hello Ann} {eval 42} {shot 1}
        {fail 1 ZTCL BROWSER TIMEOUT 1 1} {url 1} {reuse 3 6 0} {replace 1 3 -1} {parallel Slow Slow Slow 1}
        {idle 1} {stop 0} done}
    foreach line [split [string trim [dict get $r out]] \n] w $want {
        want $line $line $w
    }
}

# The tool ztcl_browse of `ztcl debug --mcp` on pages of the loopback
# address: the text, the tree, the console, a screenshot, a click, a key,
# the network policy, and a page that writes lines like those of the tool
# (tests/mcp-browse.tcl).
check mcp-browse core -needs chrome -limit 300 {
    sh -cases CHROME=[shellQuote [chrome]] [shellQuote [runner]] --allow interp,file,channels,socket,package,clock,event,exec,env --tclsh tests/mcp-browse.tcl [shellQuote [file normalize [runner]]]
}

# The test language of ztcl::browser (test, page, parallel, suite,
# report) on a pool of three browsers: a pass, a fail with its
# screenshot and console lines, the close of a page after an error,
# parallel in source order, the time limit of a test, the JSON report,
# a pool that grows under 8 tests at once, the queue and -max of
# parallel, the violations of a Content-Security-Policy, and the exit
# code of suite (tests/browser-dsl.tcl).
check browser-dsl core -needs chrome -limit 180 {
    set r [prog [runner] --allow file,channels,socket,package,clock,event,exec --tclsh tests/browser-dsl.tcl [tmp browser-dsl] [chrome]]
    want status [dict get $r code] 0
    set n 0
    foreach line [split [string trim [dict get $r out]] \n] {
        if {![regexp {^check (\S+) (\d)} $line - name ok]} continue
        incr n
        want $name $line "check $name 1"
    }
    want count $n 24
    want done [lindex [split [string trim [dict get $r out]] \n] end] done
}

# A script runs, and its output comes between the lines of the shell.
check script core {
    set z [runner]
    want "bench/sum.tcl" [dict get [prog $z bench/sum.tcl] out] 499999500000
    set h [file join [tmp h] h.tcl]
    dev::write $h "puts hello\n"
    want "the order of the output" [dict get [prog sh -c "echo first; '$z' '$h'; echo last"] out] "first\nhello\nlast"
}

# The `ztcl` program with the JIT is not much slower than with no JIT in a
# Debug build: a build in Debug must stay usable.
check debug-jit-speed core {
    set z [runner]
    set f [file join [tmp alloc] alloc.tcl]
    dev::write $f {
        proc f {n} {
            set l {}
            for {set i 0} {$i < $n} {incr i} {
                lappend l [string repeat x [expr {$i % 40}]]
            }
            llength $l
        }
        for {set k 0} {$k < 20} {incr k} { f 5000 }
    }
    set jit [ms {prog $z $f}]
    set nojit [ms {prog $z --no-jit $f}]
    metric jit $jit ms
    metric nojit $nojit ms
    expect $jit <= [expr {3 * $nojit}] "the run with the JIT lasts more than 3 times the run with no JIT"
}

# The TUIs: each tool drives a program on a pseudo-terminal through
# ztcl::vt and prints a line for each case.
foreach {name tool allow} {
    observe-tui observe-tui.tcl file,channels,exec,event,clock
    shell-tui shell-tui.tcl exec,channels,file,clock,env,event
    allow-tui allow-tui.tcl exec,channels,file,clock,env,event
    lineedit-tui lineedit-tui.tcl exec,channels,file,clock,env,event
} {
    check $name core -about "The $name tool drives the program on a pseudo-terminal and checks the screens." [string map [list @TOOL@ $tool @ALLOW@ $allow] {
        set z [file normalize [runner]]
        sh -cases [shellQuote $z] --allow @ALLOW@ --tclsh tools/test/@TOOL@ [shellQuote $z]
    }]
}

# The Markdown parser passes the CommonMark spec, and its fuzzer runs.
check markdown-spec markdown {
    sh -cases [shellQuote [runner]] --allow file,channels,exec,env --tclsh tools/test/markdown-spec.tcl
    zig build markdown-fuzz -- --count 50000
    metric fuzz-cases 50000 "" -better high
}

# The SQLite package builds from a fresh cache, with sqlite3.c at the
# root of the package.
check sqlite-fresh sqlite -limit 900 {
    set tmp [tmp fresh]
    # Zig takes the folder of the packages only relative to the build root.
    set pkg .dev/pkg-fresh
    file delete -force $pkg
    set out [sh env ZIG_GLOBAL_CACHE_DIR=$tmp/cache ZIG_LOCAL_PKG_DIR=$pkg [env DEV_CAP] \
        zig build sqlite-smoke -Dmod-sqlite=true --summary line]
    regexp {\.sqlite = .*?\.hash = "([^"]+)"} [dev::read build.zig.zon] - hash
    set ok [file exists $pkg/$hash/sqlite3.c]
    file delete -force $pkg
    if {!$ok} {fail "no sqlite3.c at the root of the package $hash"}
    case "the package $hash" ok
}

}
