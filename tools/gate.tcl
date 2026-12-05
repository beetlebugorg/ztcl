# SPDX-License-Identifier: BSD-2-Clause
#
# The gate of the coordinator: each check that a change must pass before
# its merge (PROCESS.md).
#
#   ln -sf ztcl zig-out/bin/tclsh
#   zig-out/bin/tclsh tools/gate.tcl ?OPTION ...?
#
#   --logs DIR      the folder of the logs (default: gate-logs in the tree)
#   --list          print the name and the command of each check, and stop
#   --only A,B,...  run only these checks
#   --skip A,B,...  do not run these checks, nor the checks that use
#                   their output, such as wasi-smoke for wasi
#   --cap SIZE      the memory cap of a heavy step (default 8G; `none` for no cap)
#   --python PATH   the Python of the site build, with markdown-it-py
#                   (default python3)
#   --chrome PATH   the Chrome or Chromium of the checks in a browser
#                   (default: $CHROME, or the first of google-chrome,
#                   chromium, and chromium-browser on the PATH)
#   --stop          stop at the first failed check
#   --timeout SECS  the time limit of a check with no limit of its own
#                   (default 3600)
#
# Run it at the top of a tree, with a runner of any build: the gate
# builds the tree itself. A check is one shell command. It passes when
# the command exits with 0. The output of a check goes to DIR/NAME.log,
# and the gate prints one line for each check:
#
#   ok    unit            212 s
#   FAIL  shell-table     0 s   src/shell/reference.txt differs
#   skip  site            no markdown_it in python3
#   FAIL  wasm-shell      600 s timeout after 600 s
#
# Each check has a time limit: its own in `limits`, or the one of
# --timeout. Past it, the gate stops the process of the check and each
# process under it, first with TERM and after 5 s with KILL, and the
# check fails. A hang then costs the limit of one check, and the run
# goes on.
#
# After each check, the gate lists the folders of the user that the check
# left in the temp folder (TMPDIR, or /tmp): a line `FAIL  tmp NAME`
# names each one with its size, and the gate counts one failure for it.
#
# The last line is `gate: N ok, N failed, N skipped`, and the exit status
# is 1 when a check failed. A check that needs a program that the machine
# does not have (node, python with markdown-it-py, wasm-tools, perf with a
# counter of instructions, Chrome, Linux) is a skip,
# and the last line names it, so a skip is never silent.
#
# docs/dev/ci-steps.tsv names the check of the gate for each step of CI,
# or why the gate cannot run it; the check ci-steps fails when a step of
# CI has no row there (ztcl#1289).
#
# Run it with the runner under the name `tclsh`, as above. A program of
# `exec` gets no variable of the environment from `ztcl`, and the tools
# of the checks need HOME, PATH, and the variables of the user bus. With
# the name `tclsh`, the runner has the capabilities of tclsh, and each
# check has the environment of the shell.
#
# The order has a reason: a build of the runner in another mode replaces
# zig-out/bin/ztcl, so the checks that need a Debug runner follow a Debug
# build. The cap uses systemd-run when the machine has it (AGENTS.md).

namespace eval gate {
    variable logs gate-logs
    variable cap 8G
    variable python python3
    variable chrome ""
    variable only {}
    variable skip {}
    variable stop 0
    variable list 0
    variable results {}
    variable timeout 3600
    # The time limits in seconds of the checks that differ from the
    # default: the suites and the long builds take more, and the checks
    # of the wasm libraries in Node take about a second each.
    variable limits {
        suite-8.6 7200  suite-8.6-jit 7200  suite-9.1 7200  suite-9.1-jit 7200
        jit-diff 7200  windows 7200
        wasm-host 600  wasm-web 600  wasm-shell 600  help 600  fmt 600
        diff-tclsh 60  sqlite-fresh 900
    }
    variable seq 0
}

# The checks: name, a word for what it needs (or {}), and the command.
# %L is the folder of the logs, %P the Python, %Z the runner as a tool,
# %C the prefix of the memory cap, and %B the browser. The word of what a
# check needs is `linux`, `chrome`, `markdown`, `perf`, or the name of a
# program on the PATH, or a list of these words. cext-wasm is last: it builds zig-out/lib/ztcl-host.wasm
# with C packages.
proc gate::checks {} {
    set z {zig-out/bin/ztcl --allow file,channels,exec --tclsh}
    return [string map [list %Z $z] {
        build           {}      {%C zig build}
        fmt             {}      {zig fmt --check build.zig src}
        unit            {}      {%C zig build test}
        unit-gc         {}      {%C zig build test -Dgc-precise=true}
        unit-nojit      {}      {%C zig build test -Djit=false}
        ref-coverage    {}      {%Z tools/ref-coverage.tcl zig-out/bin/ztcl}
        doc-examples    {}      {%Z tools/doc-examples.tcl zig-out/bin/ztcl --reference docs/modules/vt.md docs/modules/watch.md docs/modules/device.md docs/modules/location.md docs/modules/motion.md docs/i18n.md docs/debug/slow.md docs/learn/*.md}
        doc-coverage    {}      {%Z tools/doc-coverage.tcl zig-out/bin/ztcl}
        shell-table     {}      {%Z tools/reference.tcl shell-table | diff - src/shell/reference.txt}
        refdoc-lint     {}      {zig-out/bin/ztcl --allow interp,file,channels,exec --tclsh tools/refdoc.tcl lint}
        refdoc-selftest {}      {zig-out/bin/ztcl --allow interp,file,channels,exec --tclsh tools/refdoc.tcl selftest}
        cli-doc         {}      {zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/cli-doc.tcl zig-out/bin/ztcl | diff - docs/cli.md}
        wit-doc         {}      {zig-out/bin/ztcl --allow file,channels --tclsh tools/wit-doc.tcl --check}
        help            {}      {sh tests/help.sh "$PWD/zig-out/bin/ztcl"}
        debug-jit-speed {}      {sh tests/debug-jit-speed.sh zig-out/bin/ztcl}
        top-shots       {}      {rm -rf %L/top-shots && zig-out/bin/ztcl top --shots %L/top-shots && diff -r %L/top-shots docs/images/observe}
        observe-tui     {}      {zig-out/bin/ztcl --allow file,channels,exec,event,clock --tclsh tools/observe-tui.tcl "$PWD/zig-out/bin/ztcl"}
        shell-tui       {}      {zig-out/bin/ztcl --allow exec,channels,file,clock,env,event --tclsh tools/shell-tui.tcl "$PWD/zig-out/bin/ztcl"}
        allow-tui       {}      {zig-out/bin/ztcl --allow exec,channels,file,clock,env,event --tclsh tools/allow-tui.tcl "$PWD/zig-out/bin/ztcl"}
        ci-steps        {}      {zig-out/bin/ztcl --allow file,channels --tclsh tools/ci-steps.tcl check}
        modmap          {}      {zig test tools/modmap.zig && zig run tools/modmap.zig -- --only summary,areas,cycles > %L/modmap.md}
        script          {}      {test "$(zig-out/bin/ztcl bench/sum.tcl)" = 499999500000 && printf 'puts hello\n' > %L/h.tcl && test "$({ echo first; zig-out/bin/ztcl %L/h.tcl; echo last; } | tr '\n' ' ')" = "first hello last "}
        jit-probe       {}      {%C zig build jit-probe}
        jit-bss         linux   {size -A zig-out/bin/ztcl | awk '$1 == ".bss.ztcl_jit" {s = $2} END {print ".bss.ztcl_jit", s + 0; exit !(s >= 268435456)}'}
        aot-check       {}      {%C tools/aot-check.sh}
        aot-build       {}      {%C zig build -Daot-region --prefix %L/aot && tools/aot-build.sh %L/aot/bin/ztcl $(ls tests/jit/*.tcl | grep -v -e /depth.tcl -e /direct_call.tcl)}
        tclsh-names     {}      {sh tests/tclsh-names.sh}
        stderr          {}      {sh tests/stderr.sh}
        image-writers   {linux mksquashfs} {tests/image-writers.sh}
        ztinit          linux   {tests/ztinit.sh}
        typeset         {}      {%Z tools/doc-examples.tcl zig-out/bin/ztcl docs/modules/typeset.md && tests/typeset.sh zig-out/bin/ztcl}
        usecases        {}      {tests/usecases.sh zig-out/bin/ztcl}
        markdown-spec   {}      {tools/markdown-spec.sh && %C zig build markdown-fuzz -- --count 50000}
        proc-fuzz       {}      {%C zig build proc-fuzz -- --seconds 60 --seed "$(date -u +%Y%m%d)" --no-tclsh}
        project         {}      {tests/project.sh zig-out/bin/ztcl}
        debug-examples  {}      {tests/debug-examples.sh zig-out/bin/ztcl}
        tls-wycheproof  {}      {%C zig build tls-wycheproof -Doptimize=ReleaseSafe -- "$(tools/fetch-wycheproof.sh)"}
        tls-x509        {}      {%C zig build tls-x509-test -Doptimize=ReleaseSafe -- "$(tools/fetch-x509-limbo.sh)" && %C zig build x509-fuzz -- --seconds 60}
        virtio-fuzz     linux   {%C zig build virtio-fuzz -- --seconds 30}
        dns-fuzz        {}      {%C zig build dns-fuzz -- --seconds 30}
        tls-interop     openssl {tools/tls-interop.sh --quick client}
        build-native    {}      {%C zig build install runtimes && sh tests/build-native.sh %L/app}
        strip           {}      {tests/strip.sh}
        targets         {}      {sh tests/targets.sh}
        cext            tclsh8.6 {%C zig build install test-cext-native -Dcext=true -p %L/cext && TCLSH=tclsh8.6 tools/cext/check.sh %L/cext/bin/ztcl && python3 -I tools/cext/coverage.py --check}
        libztcl         tclsh8.6 {%C zig build install -Dcext=true -p %L/kit-ztcl && %C zig build libztcl && TCLSH=tclsh8.6 tools/libztcl/check.sh && TCLSH=tclsh8.6 tools/libztcl/tclsh.sh && zig build libztcl --prefix %L/kit && TCLSH=tclsh8.6 tools/libztcl/kit.sh %L/kit %L/kit-ztcl/bin/ztcl}
        wasm-engine     {}      {%C zig build wasm-fuzz -- -seed 1 -count 300 && tests/wasm/run.sh}
        wasm-spec       wasm-tools {sh tests/wasm-spec.sh %L/wasm-spec}
        cext-engine     tclsh8.6 {%C zig build cext-stubs && TCLSH=tclsh8.6 tools/cext/engine-check.sh}
        device-examples cargo   {sh tests/device-examples.sh %L/device}
        suite-runner    {}      {%C zig build -Doptimize=ReleaseSafe suite-runner}
        suite-8.6       {}      {%C tools/suite.sh -a -r "$PWD/zig-out/bin/ztcl-suite" -o %L/suite-8.6.tsv}
        suite-8.6-jit   {}      {%C tools/suite.sh -a -j -r "$PWD/zig-out/bin/ztcl-suite" -o %L/suite-8.6-jit.tsv}
        suite-9.1       {}      {%C tools/suite.sh -t core-9-1-0 -r "$PWD/zig-out/bin/ztcl-suite" -o %L/suite-9.1.tsv}
        suite-nojit     {}      {%C tools/suite.sh -n -t core-8-6-16 -r "$PWD/zig-out/bin/ztcl-suite" | tee %L/suite-nojit.txt | tail -3 && awk '$1 == "total" { found = 1; ok = ($3 >= 19241) } END { exit !(found && ok) }' %L/suite-nojit.txt}
        suite-9.1-jit   {}      {%C tools/suite.sh -t core-9-1-0 -j -r "$PWD/zig-out/bin/ztcl-suite" -o %L/suite-9.1-jit.tsv}
        suite-check-8.6 {}      {%Z tools/suite-check.tcl %L/suite-8.6.tsv %L/suite-8.6-jit.tsv}
        suite-check-9.1 {}      {%Z tools/suite-check.tcl %L/suite-9.1.tsv %L/suite-9.1-jit.tsv docs/dev/suite-counts-9.tsv}
        build-safe      {}      {%C zig build -Doptimize=ReleaseSafe}
        jit-diff        {}      {%C tools/jit-diff.sh}
        build-fast      {}      {%C zig build -Doptimize=ReleaseFast}
        jit-perf        perf    {%C tools/jit-perf.sh --check off}
        diff-tclsh      tclsh8.6 {python3 -I tools/diff-tclsh.py -r "$PWD/zig-out/bin/ztcl" -t tclsh8.6 -n 200 -s 1}
        sqlite-fresh    {}      {%C sh tools/sqlite-fresh.sh}
        size            {}      {sh tools/size-gate.sh}
        check-targets   {}      {%C zig build check-targets}
        wasm            {}      {%C zig build install wasm wasm-threads wasm-shell wasm-host enclave-core}
        wasm-budget     {}      {python3 -I tools/wasm-budget.py zig-out/lib}
        wasm-smoke      node    {node tools/wasm-smoke.mjs zig-out/lib/ztcl.wasm}
        wasm-host       node    {node tools/wasm-host.mjs zig-out/lib/ztcl.wasm zig-out/lib/ztcl-host.wasm}
        wasm-web        node    {node tools/wasm-web.mjs zig-out/lib/ztcl.wasm}
        wasm-shell      node    {node tools/wasm-shell.mjs zig-out/lib/ztcl-shell.wasm}
        wasm-typeset    node    {node tools/wasm-typeset.mjs zig-out/lib/ztcl.wasm zig-out/lib/ztcl-shell.wasm}
        web-api         node    {node tools/web-api.mjs zig-out/lib/ztcl.wasm zig-out/lib/ztcl-host.wasm}
        web-groups      node    {node tools/web-groups.mjs zig-out/lib/ztcl-host.wasm}
        web-demos       chrome  {node tools/web-demos.mjs "%B"}
        wasm-threads    node    {node tools/wasm-threads.mjs node}
        wasm-threads-browser chrome {CHROME="%B" node tools/wasm-threads.mjs browser}
        npm             chrome  {node npm/build.mjs && CHROME="%B" node npm/test/run.mjs node browser cdn && (cd zig-out/npm && npm pack --dry-run)}
        wasm-aot        node    {%C zig build install wasm wasm-aot && node tools/wasm-bundle.mjs zig-out/bin/ztcl zig-out/lib/ztcl.wasm && node tools/wasm-aot.mjs --quiet --sweep 4 tests/jit/*.tcl tests/mem/*.tcl bench/*.tcl && node tools/wasm-aot.mjs --quiet --gc-stress 7 tests/jit/*.tcl tests/mem/*.tcl && node tools/wasm-aot-suite.mjs && tools/wasm-aot-fuzz.sh -n 100 -k 2}
        wasm-point      node    {%C zig build install point-rt wasm-simd && tools/point-wasm-diff.sh && %C zig build point-wasm-fuzz -- --count 300 && node tools/wasm-point.mjs zig-out/lib/ztcl-simd.wasm}
        wasi            {}      {%C zig build -Dtarget=wasm32-wasi}
        wasi-smoke      wasmtime {tools/wasi-smoke.sh}
        wit             wasm-tools {for d in wit wit/host wit/device; do wasm-tools component wit "$d" > /dev/null || exit 1; done}
        wasi-bindings   wasm-tools {%C zig build witgen && git diff --exit-code src/wasi/p3.zig && %C zig build wasi-bindings && wasm-tools validate --features component-model,cm-async zig-out/bin/wasi-bindings.component.wasm}
        wasi-p3         wasmtime {sh tests/wasi-p3.sh %L/wasi-p3}
        wasi-component  wasm-tools {%C zig build wasi-component && wasm-tools validate --features component-model,cm-async zig-out/bin/ztcl.component.wasm && tools/wasi-component.sh}
        doc-style       {}      {python3 tools/doc-style.py}
        site            markdown {rm -rf %L/site && %P tools/build-docs.py %L/site && sh tests/site.sh %L/site}
        docs-live       chrome  {node tools/docs-live.mjs %L/site "%B"}
        windows         {}      {rm -rf %L/windows && %C zig build -Dtarget=x86_64-windows -p %L/windows}
        pe-imports      {}      {python3 -I tools/pe-imports.py %L/windows/bin/ztcl.exe}
        cext-wasm       tclsh8.6 {%C zig build cext-stubs wasm-host -Dcext-wasm=true && TCLSH=tclsh8.6 tools/cext/wasm-check.sh}
    }]
}

# The checks that run a file that another check makes, and the checks
# that make it. When one of these is skipped, the check is skipped too:
# it would test a file of an older run, or no file (ztcl#1434). `build`
# is not here: the checks after it use the runner that a tree has.
proc gate::uses {name} {
    set uses {
        wasi-smoke      wasi
        suite-8.6       suite-runner
        suite-8.6-jit   suite-runner
        suite-9.1       suite-runner
        suite-nojit     suite-runner
        suite-9.1-jit   suite-runner
        suite-check-8.6 {suite-8.6 suite-8.6-jit}
        suite-check-9.1 {suite-9.1 suite-9.1-jit}
        jit-diff        build-safe
        jit-perf        build-fast
        wasm-budget     wasm
        wasm-smoke      wasm
        wasm-host       wasm
        wasm-web        wasm
        wasm-shell      wasm
        wasm-typeset    wasm
        web-api         wasm
        web-groups      wasm
        web-demos       wasm
        wasm-threads    wasm
        wasm-threads-browser wasm
        npm             wasm
        docs-live       site
        pe-imports      windows
    }
    if {[dict exists $uses $name]} { return [dict get $uses $name] }
    return {}
}

# Gives the reason of a skip, or "" when the machine has what a check
# needs.
proc gate::missing {need} {
    variable python
    switch -- $need {
        {} { return "" }
        linux {
            if {$::tcl_platform(os) ne "Linux"} { return "needs Linux" }
        }
        chrome {
            if {[chromePath] eq ""} { return "no Chrome: give --chrome PATH or set CHROME" }
        }
        markdown {
            if {[shell "$python -c 'import markdown_it'"]} { return "no markdown_it in $python" }
        }
        perf {
            # jit-perf counts the user instructions with perf of Linux;
            # macOS and Windows have no such counter.
            if {[shell "command -v perf"]} { return "no counter of instructions: no perf on the PATH" }
            if {[shell "perf stat -x, -e instructions:u true 2>&1 | grep -q '^\[0-9\]'"]} { return "no counter of instructions: perf counts no instructions:u here" }
        }
        default {
            if {[shell "command -v $need"]} { return "no $need on the PATH" }
        }
    }
    return ""
}

# The browser of the checks in Chrome: --chrome, $CHROME, or the first
# Chrome or Chromium on the PATH. Gives "" when there is none.
proc gate::chromePath {} {
    variable chrome
    if {$chrome ne ""} { return $chrome }
    if {[info exists ::env(CHROME)] && $::env(CHROME) ne ""} { return $::env(CHROME) }
    foreach b {google-chrome chromium chromium-browser} {
        if {![catch {exec sh -c "command -v $b"} p]} { return $p }
    }
    return ""
}

# Runs a shell command. Gives 1 when it
# fails. The output goes to the file `log`, or nowhere when it is "".
proc gate::shell {command {log ""}} {
    if {$log eq ""} { set log /dev/null }
    return [catch {exec sh -c $command > $log 2>@1}]
}

# Runs a check in the background with the time limit `limit` in
# seconds. Gives ok, fail, or timeout. The shell around the command
# writes its exit status to a file of the logs when the command ends,
# and the gate looks for the file each half second.
proc gate::timed {command log limit} {
    variable logs
    variable seq
    set status [file join $logs .status-[pid]-[incr seq]]
    file delete $status $status.tmp
    set script {sh -c "$1" > "$2" 2>&1; echo $? > "$3.tmp"; mv "$3.tmp" "$3"}
    set top [exec sh -c $script gate $command $log $status &]
    set end [expr {[clock milliseconds] + 1000 * $limit}]
    while {![file exists $status]} {
        if {[clock milliseconds] >= $end} {
            stopTree $top
            file delete $status $status.tmp
            return timeout
        }
        after 500
    }
    set f [open $status r]
    set code [string trim [read $f]]
    close $f
    file delete $status
    return [expr {$code eq "0" ? "ok" : "fail"}]
}

# The process `pid` and each process under it, parents first.
proc gate::tree {pid} {
    set all [list $pid]
    if {![catch {exec pgrep -P $pid} kids]} {
        foreach k [split $kids \n] {
            if {$k ne ""} { lappend all {*}[tree $k] }
        }
    }
    return $all
}

# Stops a check: TERM to each process of its tree, and KILL to each one
# that is still there after 5 s.
proc gate::stopTree {pid} {
    set all [tree $pid]
    foreach p $all { catch {exec kill -TERM $p} }
    for {set i 0} {$i < 10} {incr i} {
        set left {}
        foreach p $all { if {![catch {exec kill -0 $p}]} { lappend left $p } }
        if {![llength $left]} return
        after 500
    }
    foreach p $left { catch {exec kill -KILL $p} }
}

# The prefix of the memory cap: systemd-run when the machine has it and
# it can make a scope.
proc gate::capPrefix {} {
    variable cap
    if {$cap eq "none"} { return "" }
    variable capWords
    if {![info exists capWords]} {
        set capWords "systemd-run --user --scope -q -p MemoryMax=$cap -p MemorySwapMax=0 --"
        if {[shell "$capWords true"]} {
            puts "note: no memory cap, because systemd-run cannot make a user scope here"
            set capWords ""
        }
    }
    return $capWords
}

# The last line of a log that is not empty, cut to 70 characters.
proc gate::lastLine {path} {
    if {[catch {open $path r} f]} { return "" }
    fconfigure $f -encoding utf-8
    set last ""
    foreach line [split [read $f] \n] {
        set line [string trim $line]
        if {$line ne ""} { set last $line }
    }
    close $f
    return [string range $last 0 69]
}

# True when the check `name` is skipped in this run: by --skip, by a
# need of the machine, or through a check whose output it uses.
proc gate::skipped {name} {
    variable skip
    variable results
    if {$name in $skip} { return 1 }
    if {[dict exists $results $name] && [dict get $results $name] eq "skip"} { return 1 }
    foreach u [uses $name] {
        if {[skipped $u]} { return 1 }
    }
    return 0
}

proc gate::run {name need command} {
    variable logs
    variable python
    variable results
    variable timeout
    variable limits
    # A check can need several things: the first that is missing names
    # the skip.
    set why ""
    foreach u [uses $name] {
        if {[skipped $u]} {
            set why "uses the output of $u, which was skipped"
            break
        }
    }
    foreach n $need {
        if {$why ne ""} break
        set why [missing $n]
    }
    if {$why ne ""} {
        puts [format "skip  %-16s %s" $name $why]
        lappend results $name skip
        return 1
    }
    set command [string map [list %L $logs %P $python %C [capPrefix] %B [chromePath]] $command]
    set log [file join $logs $name.log]
    set start [clock seconds]
    set limit $timeout
    if {[dict exists $limits $name]} { set limit [dict get $limits $name] }
    set state [timed $command $log $limit]
    set secs [expr {[clock seconds] - $start}]
    if {$state eq "timeout"} {
        puts [format "FAIL  %-16s %d s   timeout after %d s" $name $secs $limit]
        lappend results $name fail
        return 0
    }
    if {$state eq "fail"} {
        puts [format "FAIL  %-16s %d s   %s" $name $secs [lastLine $log]]
        lappend results $name fail
        return 0
    }
    puts [format "ok    %-16s %d s" $name $secs]
    lappend results $name ok
    return 1
}

# The folders of the user in the temp folder: a dict of path and 1.
proc gate::tmpDirs {} {
    set root /tmp
    if {[info exists ::env(TMPDIR)] && $::env(TMPDIR) ne ""} { set root $::env(TMPDIR) }
    set me $::tcl_platform(user)
    set out {}
    foreach d [glob -nocomplain -types d -directory $root *] {
        # The folder of the sockets of `ztcl observe` for each user
        # (src/observe.zig) stays by design.
        if {[regexp {^ztcl-[0-9]+$} [file tail $d]]} continue
        # Chromium makes folders of its own in the temp folder, also with
        # the profile of a test, and a run can leave them. A tool cannot
        # move them, so the check skips them, and only them.
        if {[string match org.chromium.Chromium.* [file tail $d]]} continue
        # npm and playwright turn on the compile cache of Node with their own
        # folder in the temp folder, which no setting of the environment
        # moves. It is a cache of Node, not a leftover of a check.
        if {[file tail $d] eq "node-compile-cache"} continue
        set owner ""
        catch {set owner [file attributes $d -owner]}
        if {$owner eq $me} { dict set out $d 1 }
    }
    return $out
}

# The size in MB of a folder, or ? when du fails.
proc gate::sizeMB {dir} {
    if {[catch {exec du -sm $dir 2>/dev/null} r]} { return ? }
    return [lindex $r 0]
}

proc gate::usage {} {
    puts stderr "usage: gate.tcl ?--logs DIR? ?--list? ?--only A,B? ?--skip A,B? ?--cap SIZE|none? ?--python PATH? ?--chrome PATH? ?--stop? ?--timeout SECS?"
    return 2
}

proc gate::main {argv} {
    variable logs
    variable cap
    variable python
    variable only
    variable skip
    variable stop
    variable list
    variable results
    variable timeout
    for {set i 0} {$i < [llength $argv]} {incr i} {
        set a [lindex $argv $i]
        switch -- $a {
            --list { set list 1 }
            --stop { set stop 1 }
            --logs - --only - --skip - --cap - --python - --chrome - --timeout {
                if {$i + 1 >= [llength $argv]} { return [usage] }
                set v [lindex $argv [incr i]]
                switch -- $a {
                    --logs { set logs $v }
                    --only { set only [split $v ,] }
                    --skip { set skip [split $v ,] }
                    --cap { set cap $v }
                    --python { set python $v }
                    --chrome { variable chrome; set chrome $v }
                    --timeout {
                        if {![string is integer -strict $v] || $v < 1} { return [usage] }
                        set timeout $v
                    }
                }
            }
            default { return [usage] }
        }
    }
    set names {}
    foreach {name need command} [checks] { lappend names $name }
    foreach n [concat $only $skip] {
        if {$n ni $names} {
            puts stderr "gate.tcl: no check \"$n\": --list gives the names"
            return 2
        }
    }
    if {$list} {
        foreach {name need command} [checks] { puts [format "%-16s %s" $name $command] }
        return 0
    }
    if {![info exists ::env(PATH)]} {
        puts stderr "gate.tcl: no environment: run it with the runner under the name tclsh (see the top of this file)"
        return 2
    }
    if {![file exists build.zig]} {
        puts stderr "gate.tcl: run it at the top of a tree"
        return 2
    }
    set logs [file normalize $logs]
    file mkdir $logs
    set left {}
    foreach {name need command} [checks] {
        if {[llength $only] && $name ni $only} continue
        if {$name in $skip} continue
        set before [tmpDirs]
        set passed [run $name $need $command]
        foreach d [dict keys [tmpDirs]] {
            if {[dict exists $before $d]} continue
            puts [format "FAIL  %-16s %s left %s (%s MB)" tmp $name $d [sizeMB $d]]
            lappend left $name
        }
        if {!$passed && $stop} break
    }
    set ok 0; set fail 0; set skipped {}
    foreach {name state} $results {
        switch -- $state {
            ok { incr ok }
            fail { incr fail }
            skip { lappend skipped $name }
        }
    }
    if {[llength $left]} {
        incr fail
    }
    set tail ""
    if {[llength $skipped]} { set tail " ([join $skipped {, }])" }
    puts "gate: $ok ok, $fail failed, [llength $skipped] skipped$tail"
    return [expr {$fail > 0}]
}

exit [gate::main $argv]
