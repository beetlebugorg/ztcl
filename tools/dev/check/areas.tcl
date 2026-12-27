# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The areas of the checks of ztcl (./dev check, tools/dev/check.tcl). The
# checks of each area are in tools/dev/checks/AREA*.tcl.
#
# An area is a group of checks with the paths that they test. A change
# of a file in the paths of an area runs the checks of that area. CI
# runs each area as one job. The paths of an area are its globs and each
# file that one of its Zig roots reaches through @import and @embedFile.
#
#   area NAME -roots ZIG... -globs GLOB... -skip GLOB... -match {GLOB RE ...} -ci KEY...
#
# -match selects the area for a file of GLOB whose text matches the
# regular expression RE, or that the change deletes.
# -ci names the keys of the job `plan` of ci.yml that the area turns on
# (tools/dev/check/plan.tcl). A file that matches -skip is not in the
# globs of the area: it can still be in its roots.
#
namespace eval dev::check {
    set runner src/cli/main.zig

    area core -ci test \
        -roots [list $runner src/ztcl.zig src/shell_tests.zig src/capi.zig tools/boot/ztinit.zig] \
        -globs {src/**/*.zig src/**/*.tcl tools/**/*.zig tests/** packaging/**
                tools/*.tcl tools/build/dead-tests.* tools/bench/*.tcl tools/bench/size-* tools/docs/*.tcl tools/fetch/* tools/claude/* tools/dev/lander.tcl tools/dev/lander/* tools/dev/gate.tcl tools/dev/queue.tcl tools/dev/coord.tcl tools/dev/sep.tcl
                tools/fuzz/*.tcl tools/gen/*.tcl tools/jit/*.tcl tools/suite/*.tcl tools/test/*.tcl
                tools/tsan/*.tcl tools/wasm/*.tcl tools/avr/*.tcl bench/sum.tcl
                ci/bloat.txt ci/start.tcl} \
        -skip {tests/site.tcl tools/*/markdown-* tools/test/tls-interop.tcl
               src/html/** tests/html5lib/** tools/test/html5lib.zig tools/gen/html-entities.tcl
               tools/fuzz/html-fuzz.zig tools/bench/html-bench.zig
               tools/fetch/fetch-wycheproof.tcl tools/fetch/fetch-x509-limbo.tcl tools/test/sqlite-fresh.tcl}
    area docs -ci {docs doc_examples} \
        -roots [list $runner src/wasm.zig src/wasm_shell.zig] \
        -globs {docs/** *.md changes/** examples/** tools/build/reftable.zig
                tools/*.py tools/*.tcl tools/bench/*.tcl tools/docs/* tools/fetch/*.tcl tools/fuzz/*.tcl
                tools/gen/*.tcl tools/jit/*.tcl tools/suite/*.tcl tools/test/*.tcl tools/tsan/*.tcl
                tools/wasm/*.tcl tools/doc-* tools/site-* tools/release/docs.tcl
                tests/site.tcl} \
        -skip {docs/site/** docs/references/** docs/dev/** tools/build-docs.py tools/gen/html-entities.tcl tools/docs/docs-* tools/docs/site-* tools/site-*
               tools/doc-style.tcl tests/site.tcl}
    # The pages, the site, and web/, with no roots: the checks of the site
    # in Chrome (the live examples and the accessibility, job site-chrome)
    # run for a change here, and not for each change of the runner. The
    # full run of each night runs them too.
    area pages -ci pages \
        -globs {docs/** *.md examples/** web/** tools/docs/docs-* tools/docs/site-* tools/site-*
                tools/doc-style.tcl tests/site.tcl} \
        -skip {docs/references/** docs/dev/**}
    # The website: the pages, the build of the site, and its checks in a
    # browser. A change here runs no example of the pages.
    area site -ci site \
        -roots {src/wasm.zig src/wasm_shell.zig} \
        -globs {docs/site/** docs/references/** docs/images/** tools/build-docs.py tools/docs/docs-*
                tools/docs/site-* tools/site-* tools/doc-style.tcl tools/docs-requirements.txt
                tests/site.tcl}
    # The parts with a fuzzer or a test set of their own: their programs
    # build and run only when a file that they reach changes.
    area tls -ci tls \
        -roots {src/tls/wycheproof.zig src/tls/limbo.zig src/tls/x509_fuzz.zig src/tls/interop.zig} \
        -globs {tools/fetch/fetch-wycheproof.tcl tools/fetch/fetch-x509-limbo.tcl tools/test/tls-interop.tcl}
    area virtio -ci fuzz_virtio -roots src/vm/virtio_fuzz.zig
    area dns -ci fuzz_dns -roots src/dns_fuzz.zig
    area markdown -ci markdown \
        -roots {tools/test/markdown-spec.zig tools/fuzz/markdown-fuzz.zig} \
        -globs {tools/test/markdown-spec.tcl}
    # The HTML parser is a Zig module of its own that imports only std
    # and src/bytescan.zig (build.zig, `zig build html-test`), so no other
    # root reaches it. The vector scan is in core too.
    area html -ci html \
        -roots {src/html/html.zig tools/test/html5lib.zig tools/fuzz/html-fuzz.zig tools/bench/html-bench.zig} \
        -globs {tests/html5lib/** tools/gen/html-entities.tcl src/bytescan.zig}
    area sqlite -ci sqlite -globs {build.zig.zon src/sqlite/** tools/test/sqlite-fresh.tcl}
    area suite -ci suite \
        -roots [list $runner tools/build/suite_cmds.zig] \
        -globs {tools/dev/suite.tcl tools/suite/tcltest*.tcl tools/fetch/fetch-tcl.tcl tests/tcl/**
                docs/dev/suite-counts.tsv docs/dev/suite-counts-9.tsv src/tclstub.zig src/cext_stubs.zig}
    # The JIT, the AOT code, and the job of arm64 Linux: only the files of
    # the JIT and the VM (rule 10 of AGENTS.md), with no roots, which
    # reach all of src/. The full run of each night runs them too.
    area jit -ci {jit native} \
        -globs {src/jit/** src/jit.zig src/vm.zig tests/jit/** tools/jit/jit-* tools/jit/aot-*
                tools/fuzz/jit-* bench/*.tcl}
    # The builds for other targets: Android, iOS, and the compile of each
    # target. A Zig file of src/ turns them on only when its code
    # depends on the target: a switch on the OS or the CPU, the system
    # calls, C, or threads. build.zig and build.zig.zon are deep paths,
    # which select each area. The full run of each night runs them too.
    area targets -ci code \
        -globs {packaging/** tests/targets.sh tools/bench/size-* tools/pe-* bench/size/**} \
        -match {src/**/*.zig {builtin\.(os|cpu|abi|target|link_libc)|\.os\.tag|\.cpu\.arch|native_(os|arch)|std\.(posix|os|c|Thread)\.|@cImport|extern "|callconv|asm volatile}}
    area wasm -ci {wasm wasm_compile} \
        -roots {src/wasm.zig src/wasm_shell.zig src/enclave_core.zig src/point_rt.zig
                tools/jit/point-wasm-ref.zig tools/jit/point-rt-ref.zig} \
        -globs {web/** npm/** wit/** enclave/** examples/web/** tests/web/** tests/point/**
                src/wasm_aot/** tools/wasm/wasm-* tools/bench/wasm-* bench/*.tcl
                tools/fuzz/wasm-* tools/fuzz/point-* tools/jit/point-* tools/docs/web-*}
    area wasi -ci wasi \
        -roots [list $runner src/cli/wasi_run.zig src/sys_wasi3.zig] \
        -globs {src/wasi/** wit/** tests/wasi* tools/wasm/wasi* tools/wasm/witgen/** examples/wasm/**
                tests/device-examples.sh}
    # The C packages, libztcl, and the wasm engine: only their own files.
    # Each root reached all of src/, so the area has none. The full run
    # of each night runs them too.
    area cext -ci {cext cext_wasm wasm_engine} \
        -globs {src/cext/** src/wasmrt/** src/wasm_spec.zig src/wasm_fuzz.zig src/capi.zig src/libztcl.zig
                src/api/** tools/bindgen/** include/** bindings/** tests/capi/**
                src/tclstub.zig src/cext_stubs.zig tests/cext/** tests/libztcl/** tests/wasm/**
                tests/wasm-spec.sh tools/cext/** tools/libztcl/** packaging/libztcl/**
                docs/capi/** tools/docs/capi-check.tcl}
}
