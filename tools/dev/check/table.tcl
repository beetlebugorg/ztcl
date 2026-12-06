# SPDX-License-Identifier: BSD-2-Clause
#
# The table of the checks of ztcl: the one list that the gate, CI, and a
# developer run (./dev check, tools/dev/check.tcl).
#
# An area is a group of checks with the paths that they test. A change
# of a file in the paths of an area runs the checks of that area. CI
# runs each area as one job. The paths of an area are its globs and each
# file that one of its Zig roots reaches through @import and @embedFile.
#
#   area NAME -roots ZIG... -globs GLOB... -ci KEY...
#
# -ci names the outputs of the job `changes` of ci.yml that the area
# turns on, until the workflows call ./dev check themselves.
#
# A check is one shell command that passes with exit status 0:
#
#   check NAME AREA ?-needs WORDS? ?-uses CHECKS? ?-limit SECS? COMMAND
#
# -needs   what the machine must have, else the check is a skip: linux,
#          chrome, markdown, perf, or a program on the PATH.
# -uses    the checks that make a file that this check reads. A skip of
#          one of them skips this check too.
# -limit   the time limit in seconds (default 3600).
#
# In a command, %C is the prefix of the memory cap, %L the folder of the
# logs, %Z the runner as a tool, %B the browser, and %P the Python.
#
# The order of the checks matters: a build in another mode replaces
# zig-out/bin/ztcl, so the checks that need a Debug runner come before
# the builds of the release modes.

namespace eval dev::check {
    set runner src/cli/main.zig

    # ---- The areas --------------------------------------------------------

    area core -ci {quick test code native} \
        -roots [list $runner src/ztcl.zig src/shell_tests.zig src/capi.zig tools/boot/ztinit.zig] \
        -globs {src/**/*.zig src/**/*.tcl tools/**/*.zig tests/** packaging/**
                tools/*.sh tools/*.tcl tools/size-* tools/sqlite-* tools/tls-* tools/fetch-*}
    area docs -ci {docs doc_examples} \
        -roots [list $runner src/wasm.zig src/wasm_shell.zig] \
        -globs {docs/** *.md changes/** examples/** src/shell/reference.txt
                tools/*.py tools/*.tcl tools/doc-* tools/ref* tools/site-* tools/docs-*
                tests/site.sh}
    area suite -ci suite \
        -roots [list $runner tools/suite_cmds.zig] \
        -globs {tools/dev/suite.tcl tools/tcltest*.tcl tools/fetch-tcl.sh tests/tcl/**}
    area jit -ci {jit native} \
        -roots [list $runner src/jit.zig tools/jit-fuzz.zig] \
        -globs {src/jit/** src/vm.zig tests/jit/** tools/jit-* tools/aot-*}
    area targets -ci code \
        -roots [list $runner src/ztcl.zig src/capi.zig src/libztcl.zig] \
        -globs {packaging/** tests/targets.sh tools/size-* tools/pe-*}
    area wasm -ci {wasm wasm_compile} \
        -roots {src/wasm.zig src/wasm_shell.zig src/enclave_core.zig src/point_rt.zig
                tools/point-wasm-ref.zig tools/point-rt-ref.zig} \
        -globs {web/** npm/** wit/** enclave/** examples/web/** tests/web/** tests/point/**
                src/wasm_aot/** tools/wasm* tools/web* tools/point*}
    area wasi -ci wasi \
        -roots [list $runner src/cli/wasi_run.zig src/wasi/p3.zig] \
        -globs {src/wasi/** wit/** tests/wasi* tools/wasi* tools/witgen/** examples/wasm/**
                tests/device-examples.sh}
    area cext -ci {cext cext_wasm wasm_engine} \
        -roots [list $runner src/libztcl.zig src/tclstub.zig src/cext_stubs.zig src/wasm.zig src/wasm_spec.zig src/wasm_fuzz.zig] \
        -globs {src/cext/** src/wasmrt/** tests/cext/** tests/libztcl/** tests/wasm/**
                tests/wasm-spec.sh tools/cext/** tools/libztcl/** packaging/libztcl/**}

    # ---- The checks, in the order of a full run ----------------------------

    # The Debug runner, its unit tests, and the checks that run it.
    check build           core {%C zig build}
    check fmt             core -limit 600 {zig fmt --check build.zig src}
    check unit            core {%C zig build test}
    check unit-gc         core {%C zig build test -Dgc-precise=true}
    check unit-nojit      core {%C zig build test -Djit=false}
    check ref-coverage    docs {%Z tools/ref-coverage.tcl zig-out/bin/ztcl}
    check doc-examples    docs {%Z tools/doc-examples.tcl zig-out/bin/ztcl --reference docs/modules/vt.md docs/modules/watch.md docs/modules/device.md docs/modules/location.md docs/modules/motion.md docs/i18n.md docs/debug/slow.md docs/learn/*.md}
    check doc-coverage    docs {%Z tools/doc-coverage.tcl zig-out/bin/ztcl}
    check shell-table     docs {%Z tools/reference.tcl shell-table | diff - src/shell/reference.txt}
    check refdoc-lint     docs {zig-out/bin/ztcl --allow interp,file,channels,exec --tclsh tools/refdoc.tcl lint}
    check refdoc-selftest docs {zig-out/bin/ztcl --allow interp,file,channels,exec --tclsh tools/refdoc.tcl selftest}
    check cli-doc         docs {zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/cli-doc.tcl zig-out/bin/ztcl | diff - docs/cli.md}
    check wit-doc         docs {zig-out/bin/ztcl --allow file,channels --tclsh tools/wit-doc.tcl --check}
    check help            core -limit 600 {sh tests/help.sh "$PWD/zig-out/bin/ztcl"}
    check debug-jit-speed core {sh tests/debug-jit-speed.sh zig-out/bin/ztcl}
    check top-shots       docs {rm -rf %L/top-shots && zig-out/bin/ztcl top --shots %L/top-shots && diff -r %L/top-shots docs/images/observe}
    check observe-tui     core {zig-out/bin/ztcl --allow file,channels,exec,event,clock --tclsh tools/observe-tui.tcl "$PWD/zig-out/bin/ztcl"}
    check shell-tui       core {zig-out/bin/ztcl --allow exec,channels,file,clock,env,event --tclsh tools/shell-tui.tcl "$PWD/zig-out/bin/ztcl"}
    check allow-tui       core {zig-out/bin/ztcl --allow exec,channels,file,clock,env,event --tclsh tools/allow-tui.tcl "$PWD/zig-out/bin/ztcl"}
    check modmap          core {zig test tools/modmap.zig && zig run tools/modmap.zig -- --only summary,areas,cycles > %L/modmap.md}
    check script          core {test "$(zig-out/bin/ztcl bench/sum.tcl)" = 499999500000 && printf 'puts hello\n' > %L/h.tcl && test "$({ echo first; zig-out/bin/ztcl %L/h.tcl; echo last; } | tr '\n' ' ')" = "first hello last "}
    check jit-probe       jit {%C zig build jit-probe}
    check jit-bss         jit -needs linux {size -A zig-out/bin/ztcl | awk '$1 == ".bss.ztcl_jit" {s = $2} END {print ".bss.ztcl_jit", s + 0; exit !(s >= 268435456)}'}
    check aot-check       jit {%C tools/aot-check.sh}
    check aot-build       jit {%C zig build -Daot-region --prefix %L/aot && tools/aot-build.sh %L/aot/bin/ztcl $(ls tests/jit/*.tcl | grep -v -e /depth.tcl -e /direct_call.tcl)}
    check tclsh-names     core {sh tests/tclsh-names.sh}
    check stderr          core {sh tests/stderr.sh}
    check image-writers   core -needs {linux mksquashfs} {tests/image-writers.sh}
    check ztinit          core -needs linux {tests/ztinit.sh}
    check typeset         docs {%Z tools/doc-examples.tcl zig-out/bin/ztcl docs/modules/typeset.md && tests/typeset.sh zig-out/bin/ztcl}
    check usecases        docs {tests/usecases.sh zig-out/bin/ztcl}
    check markdown-spec   core {tools/markdown-spec.sh && %C zig build markdown-fuzz -- --count 50000}
    check proc-fuzz       core {%C zig build proc-fuzz -- --seconds 60 --seed "$(date -u +%Y%m%d)" --no-tclsh}
    check project         core {tests/project.sh zig-out/bin/ztcl}
    check debug-examples  docs {tests/debug-examples.sh zig-out/bin/ztcl}
    check tls-wycheproof  core {%C zig build tls-wycheproof -Doptimize=ReleaseSafe -- "$(tools/fetch-wycheproof.sh)"}
    check tls-x509        core {%C zig build tls-x509-test -Doptimize=ReleaseSafe -- "$(tools/fetch-x509-limbo.sh)" && %C zig build x509-fuzz -- --seconds 60}
    check virtio-fuzz     core -needs linux {%C zig build virtio-fuzz -- --seconds 30}
    check dns-fuzz        core {%C zig build dns-fuzz -- --seconds 30}
    check tls-interop     core -needs openssl {tools/tls-interop.sh --quick client}
    check build-native    targets {%C zig build install runtimes && sh tests/build-native.sh %L/app}
    check strip           targets {tests/strip.sh}
    check targets         targets {sh tests/targets.sh}

    # The C packages and the wasm engine.
    check cext            cext -needs tclsh8.6 {%C zig build install test-cext-native -Dcext=true -p %L/cext && TCLSH=tclsh8.6 tools/cext/check.sh %L/cext/bin/ztcl && python3 -I tools/cext/coverage.py --check}
    check libztcl         cext -needs tclsh8.6 {%C zig build install -Dcext=true -p %L/kit-ztcl && %C zig build libztcl && TCLSH=tclsh8.6 tools/libztcl/check.sh && TCLSH=tclsh8.6 tools/libztcl/tclsh.sh && zig build libztcl --prefix %L/kit && TCLSH=tclsh8.6 tools/libztcl/kit.sh %L/kit %L/kit-ztcl/bin/ztcl}
    check wasm-engine     cext {%C zig build wasm-fuzz -- -seed 1 -count 300 && tests/wasm/run.sh}
    check wasm-spec       cext -needs wasm-tools {sh tests/wasm-spec.sh %L/wasm-spec}
    check cext-engine     cext -needs tclsh8.6 {%C zig build cext-stubs && TCLSH=tclsh8.6 tools/cext/engine-check.sh}
    check device-examples wasi -needs cargo {sh tests/device-examples.sh %L/device}

    # The Tcl suite, with the suite runner (its own binary).
    check suite-runner    suite {%C zig build -Doptimize=ReleaseSafe suite-runner}
    check suite-8.6       suite -uses suite-runner -limit 7200 {%C ./dev suite run -all -j 0 -runner "$PWD/zig-out/bin/ztcl-suite" -out %L/suite-8.6.tsv}
    check suite-8.6-jit   suite -uses suite-runner -limit 7200 {%C ./dev suite run -all -j 0 -jit -runner "$PWD/zig-out/bin/ztcl-suite" -out %L/suite-8.6-jit.tsv}
    check suite-9.1       suite -uses suite-runner -limit 7200 {%C ./dev suite run -j 0 -tag core-9-1-0 -runner "$PWD/zig-out/bin/ztcl-suite" -out %L/suite-9.1.tsv}
    check suite-nojit     suite -uses suite-runner {%C ./dev suite run -j 0 -nojit -runner "$PWD/zig-out/bin/ztcl-suite" | tee %L/suite-nojit.txt | tail -3 && awk '$1 == "total" { found = 1; ok = ($3 >= 19241) } END { exit !(found && ok) }' %L/suite-nojit.txt}
    check suite-9.1-jit   suite -uses suite-runner -limit 7200 {%C ./dev suite run -j 0 -tag core-9-1-0 -jit -runner "$PWD/zig-out/bin/ztcl-suite" -out %L/suite-9.1-jit.tsv}
    check suite-check-8.6 suite -uses {suite-8.6 suite-8.6-jit} {%Z tools/suite-check.tcl %L/suite-8.6.tsv %L/suite-8.6-jit.tsv}
    check suite-check-9.1 suite -uses {suite-9.1 suite-9.1-jit} {%Z tools/suite-check.tcl %L/suite-9.1.tsv %L/suite-9.1-jit.tsv docs/dev/suite-counts-9.tsv}

    # The release builds: each one replaces zig-out/bin/ztcl.
    check build-safe      jit {%C zig build -Doptimize=ReleaseSafe}
    check jit-diff        jit -uses build-safe -limit 7200 {%C tools/jit-diff.sh}
    check build-fast      jit {%C zig build -Doptimize=ReleaseFast}
    check jit-perf        jit -uses build-fast -needs perf {%C tools/jit-perf.sh --check off}
    check diff-tclsh      jit -needs tclsh8.6 -limit 60 {python3 -I tools/diff-tclsh.py -r "$PWD/zig-out/bin/ztcl" -t tclsh8.6 -n 200 -s 1}
    check sqlite-fresh    core -limit 900 {%C sh tools/sqlite-fresh.sh}
    check size            targets {sh tools/size-gate.sh}
    check check-targets   targets {%C zig build check-targets}

    # The wasm libraries and the web.
    check wasm            wasm {%C zig build install wasm wasm-threads wasm-shell wasm-host enclave-core}
    check wasm-budget     wasm -uses wasm {python3 -I tools/wasm-budget.py zig-out/lib}
    check wasm-smoke      wasm -uses wasm -needs node {node tools/wasm-smoke.mjs zig-out/lib/ztcl.wasm}
    check wasm-host       wasm -uses wasm -needs node -limit 600 {node tools/wasm-host.mjs zig-out/lib/ztcl.wasm zig-out/lib/ztcl-host.wasm}
    check wasm-web        wasm -uses wasm -needs node -limit 600 {node tools/wasm-web.mjs zig-out/lib/ztcl.wasm}
    check wasm-shell      wasm -uses wasm -needs node -limit 600 {node tools/wasm-shell.mjs zig-out/lib/ztcl-shell.wasm}
    check wasm-typeset    wasm -uses wasm -needs node {node tools/wasm-typeset.mjs zig-out/lib/ztcl.wasm zig-out/lib/ztcl-shell.wasm}
    check web-api         wasm -uses wasm -needs node {node tools/web-api.mjs zig-out/lib/ztcl.wasm zig-out/lib/ztcl-host.wasm}
    check web-groups      wasm -uses wasm -needs node {node tools/web-groups.mjs zig-out/lib/ztcl-host.wasm}
    check web-demos       wasm -uses wasm -needs chrome {node tools/web-demos.mjs "%B"}
    check wasm-threads    wasm -uses wasm -needs node {node tools/wasm-threads.mjs node}
    check wasm-threads-browser wasm -uses wasm -needs chrome {CHROME="%B" node tools/wasm-threads.mjs browser}
    check npm             wasm -uses wasm -needs chrome {node npm/build.mjs && CHROME="%B" node npm/test/run.mjs node browser cdn && (cd zig-out/npm && npm pack --dry-run)}
    check wasm-aot        wasm -needs node {%C zig build install wasm wasm-aot && node tools/wasm-bundle.mjs zig-out/bin/ztcl zig-out/lib/ztcl.wasm && node tools/wasm-aot.mjs --quiet --sweep 4 tests/jit/*.tcl tests/mem/*.tcl bench/*.tcl && node tools/wasm-aot.mjs --quiet --gc-stress 7 tests/jit/*.tcl tests/mem/*.tcl && node tools/wasm-aot-suite.mjs && tools/wasm-aot-fuzz.sh -n 100 -k 2}
    check wasm-point      wasm -needs node {%C zig build install point-rt wasm-simd && tools/point-wasm-diff.sh && %C zig build point-wasm-fuzz -- --count 300 && node tools/wasm-point.mjs zig-out/lib/ztcl-simd.wasm}

    # WASI.
    check wasi            wasi {%C zig build -Dtarget=wasm32-wasi}
    check wasi-smoke      wasi -uses wasi -needs wasmtime {tools/wasi-smoke.sh}
    check wit             wasi -needs wasm-tools {for d in wit wit/host wit/device; do wasm-tools component wit "$d" > /dev/null || exit 1; done}
    check wasi-bindings   wasi -needs wasm-tools {%C zig build witgen && git diff --exit-code src/wasi/p3.zig && %C zig build wasi-bindings && wasm-tools validate --features component-model,cm-async zig-out/bin/wasi-bindings.component.wasm}
    check wasi-p3         wasi -needs wasmtime {sh tests/wasi-p3.sh %L/wasi-p3}
    check wasi-component  wasi -needs wasm-tools {%C zig build wasi-component && wasm-tools validate --features component-model,cm-async zig-out/bin/ztcl.component.wasm && tools/wasi-component.sh}

    # The site.
    check doc-style       docs {python3 tools/doc-style.py}
    check site            docs -needs markdown {rm -rf %L/site && %P tools/build-docs.py %L/site && sh tests/site.sh %L/site}
    check docs-live       docs -uses site -needs chrome {node tools/docs-live.mjs %L/site "%B"}

    # Windows, and last the C packages in wasm, which build
    # zig-out/lib/ztcl-host.wasm with C packages.
    check windows         targets -limit 7200 {rm -rf %L/windows && %C zig build -Dtarget=x86_64-windows -p %L/windows}
    check pe-imports      targets -uses windows {python3 -I tools/pe-imports.py %L/windows/bin/ztcl.exe}
    check cext-wasm       cext -needs tclsh8.6 {%C zig build cext-stubs wasm-host -Dcext-wasm=true && TCLSH=tclsh8.6 tools/cext/wasm-check.sh}
}
