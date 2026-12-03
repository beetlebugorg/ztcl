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
#   --graph         print the lane, the weights, the time, and the needs
#                   of each check, and stop
#   --only A,B,...  run only these checks (with -j 2 or more, and their
#                   needs)
#   --skip A,B,...  do not run these checks
#   -j N            run checks at the same time, with a sum of CPU
#                   weights of N or less (default: from the count of
#                   cores and the memory budget; 1 runs the checks one
#                   at a time in the order of the table)
#   --mem GB        the memory budget of the checks that run at the same
#                   time (default: the available memory less 2 GB)
#   --shard K/N     run only part K (from 0) of N parts of the checks
#   --work DIR      the folder of the copies of the tree for the lanes
#                   (default: ztcl-gate/NAME in $XDG_CACHE_HOME or
#                   ~/.cache)
#   --times FILE    the times of the checks (default tools/gate-times.tsv)
#   --times-from OUT  write tools/gate-times.tsv again from the `ok`
#                   lines of the output OUT of a run, and stop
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
# With -j 1 the checks run in the order of the table, in the tree. The
# order has a reason: a build of the runner in another mode replaces
# zig-out/bin/ztcl, so the checks that need a Debug runner follow a Debug
# build. The cap uses systemd-run when the machine has it (AGENTS.md).
#
# With -j 2 or more, tools/gate-sched.tcl starts the checks: a check
# starts when its needs (the table `needs`) passed and the budgets of CPU
# and memory permit (the table `weights`). A check that builds the
# runner in another mode, or files that other checks read, runs in a
# lane: a copy of the files of git in the folder of --work, with its own
# zig-out and the Zig cache of the tree (the table `lanes`). The checks
# in the tree thus always see a Debug zig-out/bin/ztcl. The gate prints
# a line with the time of the run when each check ends, and at the end
# the lines of all checks in the order of the table. The file
# DIR/status.txt has the state of the run, and a terminal on stderr
# shows it on one line. %N in a command is the CPU weight of the check:
# the count of its parts that run at one time (doc-examples by shards,
# the suites by test file, and the pages of site in browsers).
#
# --shard K/N splits the checks for N machines or N trees. Each part has
# the needs of its checks, so a build can run in more than one part.
# The split uses the times of tools/gate-times.tsv, so it is the same on
# each machine.

source [file join [file dirname [file normalize [info script]]] gate-sched.tcl]

namespace eval gate {
    variable logs gate-logs
    variable cap 8G
    variable python python3
    variable chrome ""
    variable only {}
    variable skip {}
    variable stop 0
    variable list 0
    variable graph 0
    variable results {}
    variable timeout 3600
    variable jobs ""
    variable mem ""
    variable shard ""
    variable work ""
    variable timesFile tools/gate-times.tsv
    variable timesFrom ""
    # The time limits in seconds of the checks that differ from the
    # default: the suites and the long builds take more, and the checks
    # of the wasm libraries in Node take about a second each.
    variable limits {
        suite-8.6 7200  suite-8.6-jit 7200  suite-9.1 7200  suite-9.1-jit 7200
        jit-diff 7200  windows 7200
        wasm-host 600  wasm-web 600  wasm-shell 600  help 600  fmt 600
        diff-tclsh 60  sqlite-fresh 900
    }
    # The needs of each check: the checks whose output it reads. Each
    # need comes before its check in the table. A check with no row
    # builds what it reads.
    variable needs {
        ref-coverage build  doc-examples build  doc-coverage build
        shell-table build  refdoc-lint build  refdoc-selftest build
        cli-doc build  wit-doc build  help build  debug-jit-speed build
        top-shots build  observe-tui build  shell-tui build  allow-tui build
        ci-steps build  gate-sched build  script build  jit-bss build
        aot-check build  tclsh-names build  stderr build  typeset build
        usecases build  project build  debug-examples build
        tls-interop build  build-native build  strip build
        wasm-engine build  cext-engine build  device-examples build
        suite-8.6 suite-runner  suite-8.6-jit suite-runner
        suite-9.1 suite-runner  suite-nojit suite-runner
        suite-9.1-jit suite-runner
        suite-check-8.6 {suite-8.6 suite-8.6-jit}
        suite-check-9.1 {suite-9.1 suite-9.1-jit}
        jit-diff build-safe
        jit-perf build-fast  diff-tclsh build-fast  size build-fast
        wasm build  wasm-budget wasm  wasm-smoke wasm  wasm-host wasm
        wasm-web wasm  wasm-shell wasm  wasm-typeset wasm  web-api wasm
        web-groups wasm  web-demos wasm  wasm-threads wasm
        wasm-threads-browser wasm  npm wasm  wasm-aot wasm
        wasm-point build
        wasi-smoke wasi  wasi-component build
        site wasm  docs-live site
        pe-imports windows
    }
    # The lanes: the checks that run in a copy of the tree with -j 2 or
    # more. build-safe and build-fast replace zig-out/bin/ztcl with a
    # release build, `zig build -Dtarget=wasm32-wasi` installs the
    # artifacts of WASI in zig-out, and cext-wasm replaces
    # zig-out/lib/ztcl-host.wasm and zig-out/lib/libztclstubs.a.
    variable lanes {
        build-safe safe  jit-diff safe
        build-fast fast  jit-perf fast  diff-tclsh fast  size fast
        wasi wasi  wasi-smoke wasi
        cext-wasm cext-wasm
    }
    # The weights of the checks that differ from the default: cpu (the
    # count of cores, and the count of parts of a check with %N), mem
    # (GB), and quiet (the check measures time, so it runs alone at the
    # end). A check with %C has the default {cpu 2 mem 4}: one LLVM
    # compile of a release build uses 3 to 4 GB. Another check has
    # {cpu 1 mem 1}. The memory weights are estimates: the gate does not
    # measure the memory of a check.
    variable weights {
        unit {cpu 4 mem 6}  unit-gc {cpu 4 mem 6}  unit-nojit {cpu 4 mem 6}
        build-native {cpu 4 mem 8}  check-targets {cpu 4 mem 8}
        wasm {cpu 4 mem 8}  wasm-aot {cpu 2 mem 6}  wasm-point {cpu 2 mem 6}
        doc-examples {cpu 6 mem 3 split 6}
        suite-8.6 {cpu 6 mem 6 split 6}  suite-8.6-jit {cpu 6 mem 6 split 6}
        suite-9.1 {cpu 2 mem 3 split 2}  suite-9.1-jit {cpu 2 mem 3 split 2}
        suite-nojit {cpu 2 mem 3 split 2}
        site {cpu 4 mem 4 split 4}
        debug-jit-speed {quiet 1}  jit-perf {quiet 1}  size {quiet 1}
        diff-tclsh {quiet 1}
    }
    variable seq 0
}

# The checks: name, a word for what it needs (or {}), and the command.
# %L is the folder of the logs, %P the Python, %Z the runner as a tool,
# %C the prefix of the memory cap, and %B the browser. The word of what a
# check needs is `linux`, `chrome`, `markdown`, `perf`, or the name of a
# program on the PATH. cext-wasm is last: it builds zig-out/lib/ztcl-host.wasm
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
        doc-examples    {}      {tools/shards.sh %N %L/doc-examples %Z tools/doc-examples.tcl zig-out/bin/ztcl --shard {i}/%N --reference docs/modules/vt.md docs/modules/watch.md docs/modules/device.md docs/modules/location.md docs/modules/motion.md docs/i18n.md docs/debug/slow.md docs/learn/*.md}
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
        gate-sched      {}      {zig-out/bin/ztcl --allow file,channels tests/gate-sched.tcl}
        script          {}      {test "$(zig-out/bin/ztcl bench/sum.tcl)" = 499999500000 && printf 'puts hello\n' > %L/h.tcl && test "$({ echo first; zig-out/bin/ztcl %L/h.tcl; echo last; } | tr '\n' ' ')" = "first hello last "}
        jit-probe       {}      {%C zig build jit-probe}
        jit-bss         linux   {size -A zig-out/bin/ztcl | awk '$1 == ".bss.ztcl_jit" {s = $2} END {print ".bss.ztcl_jit", s + 0; exit !(s >= 268435456)}'}
        aot-check       {}      {%C tools/aot-check.sh}
        aot-build       {}      {%C zig build -Daot-region --prefix %L/aot && tools/aot-build.sh %L/aot/bin/ztcl $(ls tests/jit/*.tcl | grep -v -e /depth.tcl -e /direct_call.tcl)}
        tclsh-names     {}      {sh tests/tclsh-names.sh}
        stderr          {}      {sh tests/stderr.sh}
        image-writers   mksquashfs {tests/image-writers.sh}
        ztinit          linux   {tests/ztinit.sh}
        typeset         {}      {%Z tools/doc-examples.tcl zig-out/bin/ztcl docs/modules/typeset.md && tests/typeset.sh zig-out/bin/ztcl}
        usecases        {}      {tests/usecases.sh zig-out/bin/ztcl}
        markdown-spec   {}      {tools/markdown-spec.sh && %C zig build markdown-fuzz -- --count 50000}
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
        suite-8.6       {}      {%C tools/suite.sh -a -P %N -r "$PWD/zig-out/bin/ztcl-suite" -o %L/suite-8.6.tsv}
        suite-8.6-jit   {}      {%C tools/suite.sh -a -j -P %N -r "$PWD/zig-out/bin/ztcl-suite" -o %L/suite-8.6-jit.tsv}
        suite-9.1       {}      {%C tools/suite.sh -t core-9-1-0 -P %N -r "$PWD/zig-out/bin/ztcl-suite" -o %L/suite-9.1.tsv}
        suite-nojit     {}      {%C tools/suite.sh -n -t core-8-6-16 -P %N -r "$PWD/zig-out/bin/ztcl-suite" | tee %L/suite-nojit.txt | tail -3 && awk '$1 == "total" { found = 1; ok = ($3 >= 19241) } END { exit !(found && ok) }' %L/suite-nojit.txt}
        suite-9.1-jit   {}      {%C tools/suite.sh -t core-9-1-0 -j -P %N -r "$PWD/zig-out/bin/ztcl-suite" -o %L/suite-9.1-jit.tsv}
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
        site            markdown {rm -rf %L/site && %P tools/build-docs.py %L/site && SITE_JOBS=%N sh tests/site.sh %L/site}
        docs-live       chrome  {node tools/docs-live.mjs %L/site "%B"}
        windows         {}      {rm -rf %L/windows && %C zig build -Dtarget=x86_64-windows -p %L/windows}
        pe-imports      {}      {python3 -I tools/pe-imports.py %L/windows/bin/ztcl.exe}
        cext-wasm       tclsh8.6 {%C zig build cext-stubs wasm-host -Dcext-wasm=true && TCLSH=tclsh8.6 tools/cext/wasm-check.sh}
    }]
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

# Starts a check in the background, in the folder `dir`. With `cache`
# not "", ZIG_LOCAL_CACHE_DIR is `cache` for the check. The shell around
# the command writes its exit status to a file of the logs when the
# command ends. Gives the record of the running check.
proc gate::start {command log dir cache limit} {
    variable logs
    variable seq
    set status [file join $logs .status-[pid]-[incr seq]]
    file delete $status $status.tmp
    set script {if [ -n "$5" ]; then ZIG_LOCAL_CACHE_DIR=$5; export ZIG_LOCAL_CACHE_DIR; fi; cd "$4" && sh -c "$1" > "$2" 2>&1; echo $? > "$3.tmp"; mv "$3.tmp" "$3"}
    set top [exec sh -c $script gate $command $log $status $dir $cache &]
    return [dict create pid $top status $status start [clock milliseconds] limit $limit log $log]
}

# Looks at a running check. Gives running, ok, fail, or timeout.
proc gate::poll {job} {
    set status [dict get $job status]
    if {![file exists $status]} {
        if {[clock milliseconds] - [dict get $job start] >= 1000 * [dict get $job limit]} {
            stopTree [dict get $job pid]
            file delete $status $status.tmp
            return timeout
        }
        return running
    }
    set f [open $status r]
    set code [string trim [read $f]]
    close $f
    file delete $status
    return [expr {$code eq "0" ? "ok" : "fail"}]
}

# The line of a result, in the form of the top of this file.
proc gate::line {name state secs detail} {
    switch -- $state {
        ok { return [format "ok    %-16s %d s" $name $secs] }
        skip { return [format "skip  %-16s %s" $name $detail] }
        default { return [format "FAIL  %-16s %d s   %s" $name $secs $detail] }
    }
}

# Notes the result of a check. With -j 1 its line goes out now. With
# more, a line with the time of the run goes out now, and the line of
# the check goes out at the end, in the order of the table.
proc gate::record {name state secs detail} {
    variable results
    variable jobs
    variable t0
    dict set results $name [list $state $secs $detail]
    set l [line $name $state $secs $detail]
    if {$jobs <= 1} {
        puts $l
    } else {
        clearStatus
        set t [expr {([clock milliseconds] - $t0) / 1000}]
        puts [format {[%02d:%02d] %s} [expr {$t / 60}] [expr {$t % 60}] $l]
    }
    flush stdout
}

# The state of the run on one line: in DIR/status.txt, and on stderr
# when stderr is a terminal.
proc gate::showStatus {order status running} {
    variable logs
    variable t0
    variable tty
    set done 0
    set failed 0
    foreach n $order {
        set s [dict get $status $n]
        if {$s in {ok fail skip}} { incr done }
        if {$s eq "fail"} { incr failed }
    }
    set now [clock milliseconds]
    set run {}
    dict for {n job} $running {
        lappend run "$n [expr {($now - [dict get $job start]) / 1000}]s"
    }
    set t [expr {($now - $t0) / 1000}]
    set text [format "gate %02d:%02d: %d/%d done, %d failed, running: %s" [expr {$t / 60}] [expr {$t % 60}] $done [llength $order] $failed [join $run {, }]]
    set f [open [file join $logs status.txt] w]
    puts $f $text
    close $f
    if {$tty} {
        puts -nonewline stderr "\r\033\[K[string range $text 0 159]"
        flush stderr
    }
}

proc gate::clearStatus {} {
    variable tty
    if {$tty} {
        puts -nonewline stderr "\r\033\[K"
        flush stderr
    }
}

# The folder of the copies of the tree: --work, or a folder of the cache
# of the user with the name and a hash of the path of the tree. The path
# stays the same from run to run, so the Zig cache finds the files of
# the last run.
proc gate::workDir {} {
    variable work
    if {$work ne ""} { return [file normalize $work] }
    set tree [pwd]
    set h 0
    foreach c [split $tree ""] { set h [expr {($h * 31 + [scan $c %c]) & 0xffffffff}] }
    if {[info exists ::env(XDG_CACHE_HOME)] && $::env(XDG_CACHE_HOME) ne ""} {
        set base $::env(XDG_CACHE_HOME)
    } else {
        set base [file join $::env(HOME) .cache]
    }
    return [file join $base ztcl-gate [format %s-%08x [file tail $tree] $h]]
}

# Makes the copy of a lane: each file of git (tracked, and untracked but
# not ignored) of the tree, with tar, which keeps the modes and the
# links, and a link to zig-pkg, the packages of Zig. Gives the folder.
proc gate::makeLane {name} {
    variable logs
    set dir [file join [workDir] lanes $name]
    file delete -force $dir
    file mkdir $dir
    set list [file join $logs .lane-$name.list]
    set f [open $list w]
    fconfigure $f -translation binary
    foreach p [split [exec git ls-files -z --cached --others --exclude-standard] \0] {
        # A file that git has but the tree does not (a file deleted and
        # not yet committed) stays out of the copy.
        if {$p ne "" && ![catch {file type $p}]} { puts -nonewline $f $p\0 }
    }
    close $f
    exec sh -c {tar --null -T "$1" -cf - | tar -C "$2" -xf -} sh $list $dir
    file delete $list
    if {[file isdirectory zig-pkg]} {
        file link -symbolic [file join $dir zig-pkg] [file normalize zig-pkg]
    }
    return $dir
}

# The count of cores and the available memory in GB of this machine.
proc gate::machine {} {
    set cores 1
    foreach c {{nproc} {getconf _NPROCESSORS_ONLN} {sysctl -n hw.ncpu}} {
        if {![catch {exec {*}$c 2>/dev/null} n] && [string is integer -strict [string trim $n]]} {
            set cores [string trim $n]
            break
        }
    }
    set gb 16
    if {![catch {open /proc/meminfo r} f]} {
        foreach l [split [read $f] \n] {
            if {[regexp {^MemAvailable:\s+([0-9]+) kB} $l -> kb]} { set gb [expr {$kb / 1048576}] }
        }
        close $f
    } elseif {![catch {exec sysctl -n hw.memsize 2>/dev/null} b] && [string is wide -strict [string trim $b]]} {
        set gb [expr {[string trim $b] * 3 / 4 / 1073741824}]
    }
    return [list $cores $gb]
}

# The weights of each check of the run, with its time, for
# tools/gate-sched.tcl.
proc gate::weightsOf {order commands times} {
    variable weights
    set info {}
    foreach n $order {
        if {[string match *%C* [dict get $commands $n]]} {
            set w {cpu 2 mem 4}
        } else {
            set w {cpu 1 mem 1}
        }
        if {[dict exists $weights $n]} { set w [dict merge $w [dict get $weights $n]] }
        if {[dict exists $times $n]} { dict set w time [dict get $times $n] }
        dict set info $n $w
    }
    return $info
}

proc gate::readFile {path} {
    set f [open $path r]
    fconfigure $f -encoding utf-8
    set text [read $f]
    close $f
    return $text
}

# Runs the checks of `order`. Gives nothing; the results are in
# `results`.
proc gate::runAll {order needsOf info} {
    variable logs
    variable python
    variable timeout
    variable limits
    variable lanes
    variable jobs
    variable mem
    variable stop
    variable t0
    set t0 [clock milliseconds]
    set needOf {}
    set commands {}
    foreach {name need command} [checks] {
        dict set needOf $name $need
        dict set commands $name $command
    }
    # The folder of each lane, and the Zig cache of the tree for it.
    set laneDir {}
    set cache ""
    if {$jobs > 1} {
        if {[info exists ::env(ZIG_LOCAL_CACHE_DIR)] && $::env(ZIG_LOCAL_CACHE_DIR) ne ""} {
            set cache [file normalize $::env(ZIG_LOCAL_CACHE_DIR)]
        } else {
            set cache [file normalize .zig-cache]
        }
        foreach n $order {
            if {[dict exists $lanes $n]} {
                set l [dict get $lanes $n]
                if {![dict exists $laneDir $l]} { dict set laneDir $l [makeLane $l] }
            }
        }
    }
    set status {}
    foreach n $order { dict set status $n pending }
    set prio [sched::priorities $order $needsOf $info $jobs]
    set running {}
    set stopped 0
    while 1 {
        set changed 0
        foreach {n st why} [sched::blocked $order $needsOf $status $jobs] {
            dict set status $n $st
            record $n $st 0 $why
            set changed 1
        }
        if {!$stopped} {
            foreach n [sched::ready $order $needsOf $info $status $prio $jobs $mem] {
                set why [missing [dict get $needOf $n]]
                if {$why ne ""} {
                    dict set status $n skip
                    record $n skip 0 $why
                    set changed 1
                    continue
                }
                set w [sched::cpu $info $n $jobs]
                set command [string map [list %L $logs %P $python %C [capPrefix] %B [chromePath] %N $w] [dict get $commands $n]]
                set limit $timeout
                if {[dict exists $limits $n]} { set limit [dict get $limits $n] }
                set dir [pwd]
                set c ""
                if {[dict exists $lanes $n] && [dict exists $laneDir [dict get $lanes $n]]} {
                    set dir [dict get $laneDir [dict get $lanes $n]]
                    set c $cache
                }
                dict set running $n [start $command [file join $logs $n.log] $dir $c $limit]
                dict set status $n running
                set changed 1
                # With -j 1, the line of the skip or the start goes out
                # before the next check starts.
                if {$jobs <= 1} break
            }
        }
        if {![dict size $running]} {
            set left 0
            foreach n $order { if {[dict get $status $n] eq "pending"} { incr left } }
            if {!$left || $stopped || !$changed} break
            continue
        }
        showStatus $order $status $running
        after 500
        dict for {n job} $running {
            set state [poll $job]
            if {$state eq "running"} continue
            dict unset running $n
            set secs [expr {([clock milliseconds] - [dict get $job start]) / 1000}]
            switch -- $state {
                timeout {
                    dict set status $n fail
                    record $n fail $secs "timeout after [dict get $job limit] s"
                }
                fail {
                    dict set status $n fail
                    record $n fail $secs [lastLine [dict get $job log]]
                }
                ok {
                    dict set status $n ok
                    record $n ok $secs ""
                }
            }
            if {$state ne "ok" && $stop} { set stopped 1 }
        }
    }
    clearStatus
    if {[file exists [file join $logs status.txt]]} { file delete [file join $logs status.txt] }
}

proc gate::usage {} {
    puts stderr "usage: gate.tcl ?--logs DIR? ?--list? ?--graph? ?--only A,B? ?--skip A,B? ?-j N? ?--mem GB? ?--shard K/N? ?--work DIR? ?--times FILE? ?--times-from OUT? ?--cap SIZE|none? ?--python PATH? ?--chrome PATH? ?--stop? ?--timeout SECS?"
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
    variable graph
    variable results
    variable timeout
    variable jobs
    variable mem
    variable shard
    variable work
    variable timesFile
    variable timesFrom
    variable needs
    variable lanes
    variable weights
    variable tty
    for {set i 0} {$i < [llength $argv]} {incr i} {
        set a [lindex $argv $i]
        switch -- $a {
            --list { set list 1 }
            --graph { set graph 1 }
            --stop { set stop 1 }
            --logs - --only - --skip - --cap - --python - --chrome - --timeout -
            -j - --mem - --shard - --work - --times - --times-from {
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
                    -j - --mem {
                        if {![string is integer -strict $v] || $v < 1} { return [usage] }
                        if {$a eq "-j"} { set jobs $v } else { set mem $v }
                    }
                    --shard {
                        if {![regexp {^([0-9]+)/([0-9]+)$} $v -> k n] || $n < 1 || $k >= $n} { return [usage] }
                        set shard [list $k $n]
                    }
                    --work { set work $v }
                    --times { set timesFile $v }
                    --times-from { set timesFrom $v }
                }
            }
            default { return [usage] }
        }
    }
    set names {}
    set commands {}
    foreach {name need command} [checks] {
        lappend names $name
        dict set commands $name $command
    }
    foreach n [concat $only $skip] {
        if {$n ni $names} {
            puts stderr "gate.tcl: no check \"$n\": --list gives the names"
            return 2
        }
    }
    sched::validate $names $needs
    dict for {n d} $needs {
        foreach x $d {
            if {[dict exists $weights $x quiet]} { error "check $n needs $x, which is quiet" }
        }
    }
    set times {}
    if {[file exists $timesFile]} { set times [sched::readTimes [readFile $timesFile]] }
    if {$timesFrom ne ""} {
        set new [sched::timesOfRun [readFile $timesFrom]]
        set f [open $timesFile w]
        puts -nonewline $f [sched::formatTimes $names [dict merge $times $new]]
        close $f
        puts "gate.tcl: wrote $timesFile with [dict size $new] times from $timesFrom"
        return 0
    }
    if {$list} {
        foreach {name need command} [checks] { puts [format "%-16s %s" $name $command] }
        return 0
    }
    lassign [machine] cores avail
    if {$mem eq ""} { set mem [expr {max(1, $avail - 2)}] }
    if {$jobs eq ""} { set jobs [expr {max(1, min($cores, $mem / 4))}] }
    # The checks of the run, in the order of the table.
    set order {}
    foreach n $names {
        if {[llength $only] && $n ni $only} continue
        if {$n in $skip} continue
        lappend order $n
    }
    # With -j 2 or more, a check of --only runs with its needs.
    if {$jobs > 1 && [llength $only]} {
        set want {}
        foreach n $order {
            foreach c [sched::closure $names $needs $n] {
                if {$c ni $skip} { dict set want $c 1 }
            }
        }
        set added {}
        set order {}
        foreach n $names {
            if {[dict exists $want $n]} {
                lappend order $n
                if {$n ni $only} { lappend added $n }
            }
        }
        if {[llength $added]} { puts "note: --only adds the needs [join $added {, }]" }
    }
    set needsOf {}
    dict for {n d} $needs {
        if {$n ni $order} continue
        set l {}
        foreach x $d { if {$x in $order} { lappend l $x } }
        dict set needsOf $n $l
    }
    set info [weightsOf $order $commands $times]
    if {[llength $shard]} {
        lassign $shard k n
        set order [sched::shard $order $needsOf $info $k $n]
    }
    if {$graph} {
        set prio [sched::priorities $order $needsOf $info $jobs]
        puts [format "%-20s %-9s %3s %3s %5s %6s  %s" check lane cpu mem quiet time needs]
        foreach n $order {
            set lane tree
            if {[dict exists $lanes $n]} { set lane [dict get $lanes $n] }
            set nd {}
            if {[dict exists $needsOf $n]} { set nd [dict get $needsOf $n] }
            puts [format "%-20s %-9s %3s %3s %5s %6s  %s" $n $lane [sched::cpu $info $n $jobs] [sched::get $info $n mem 1] [sched::get $info $n quiet 0] [sched::get $info $n time 10] [join $nd { }]]
        }
        puts "-j $jobs, memory budget $mem GB, $cores cores"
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
    set tty [expr {![catch {exec sh -c {test -t 2} 2>@stderr}]}]
    if {$jobs > 1} {
        puts "note: -j $jobs, memory budget $mem GB, [llength $order] checks"
    }
    runAll $order $needsOf $info
    set ok 0; set fail 0; set skipped {}
    foreach n $order {
        if {![dict exists $results $n]} continue
        lassign [dict get $results $n] state secs detail
        if {$jobs > 1} { puts [line $n $state $secs $detail] }
        switch -- $state {
            ok { incr ok }
            fail { incr fail }
            skip { lappend skipped $n }
        }
    }
    set tail ""
    if {[llength $skipped]} { set tail " ([join $skipped {, }])" }
    puts "gate: $ok ok, $fail failed, [llength $skipped] skipped$tail"
    return [expr {$fail > 0}]
}

# tests/gate-sched.tcl sources this file with gate_test set, for the
# tables, and runs no check.
if {![info exists ::gate_test]} { exit [gate::main $argv] }
