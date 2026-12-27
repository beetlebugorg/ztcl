# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The checks of the area wasm: the WebAssembly libraries, their sizes,
# the JavaScript of web/, the demos of the Web APIs in a browser, the npm
# package, the AOT code of wasm, and the point procs (docs/dev/dev-tool.md).

namespace eval dev::check {

# The wasm libraries: the library, with threads, with the shell, with the
# host APIs, and the core of the enclave.
check wasm-build wasm {
    zig build install wasm wasm-threads wasm-shell wasm-host enclave-core
}

# The size of each library, raw and with gzip: a graph over the runs.
measure wasm-size wasm -uses wasm-build {
    foreach f [lsort [glob zig-out/lib/*.wasm]] {
        set name [file rootname [file tail $f]]
        set data [dev::readBinary $f]
        metric $name [expr {[string length $data] / 1024}] KiB
        metric $name-gzip [expr {[string length [zlib gzip $data -level 9]] / 1024}] KiB
    }
}

# The Node.js tests of the libraries: each one prints a line for each case.
foreach {name limit about command} {
    wasm-smoke 3600 "The library loads in Node.js and runs a script."
        {zig-out/bin/ztcl --allow file,channels,exec,socket,package,clock,event --tclsh tests/web/wasm-smoke.tcl zig-out/lib/ztcl.wasm}
    wasm-host 600 "The commands of the host library, with fake hosts."
        {node tests/web/wasm-host.mjs zig-out/lib/ztcl.wasm zig-out/lib/ztcl-host.wasm}
    wasm-web 600 "web/ztcl.mjs and the Node.js example."
        {node tests/web/wasm-web.mjs zig-out/lib/ztcl.wasm}
    wasm-recursion 600 "An endless recursion gives an error of Tcl, and no RangeError."
        {node tests/web/wasm-recursion.mjs zig-out/lib/ztcl.wasm zig-out/lib/ztcl-host.wasm}
    wasm-mem 600 "The memory of the library stays flat, and a big script keeps its result."
        {node tests/web/wasm-mem.mjs zig-out/lib/ztcl.wasm}
    wasm-tensor 600 "ztcl::tensor in each wasm library has the bits of the native runner."
        {node tests/web/wasm-tensor.mjs zig-out/bin/ztcl zig-out/lib/ztcl.wasm zig-out/lib/ztcl-host.wasm zig-out/lib/ztcl-shell.wasm}
    wasm-shell 600 "The shell of the site, through web/ztcl-shell.mjs."
        {zig-out/bin/ztcl --allow file,channels,exec,socket,package,clock,event --tclsh tests/web/wasm-shell.tcl zig-out/lib/ztcl-shell.wasm}
    wasm-typeset 3600 "The typesetter in wasm makes the PDFs of the native runner."
        {zig-out/bin/ztcl --allow file,channels,exec,socket,package,clock,event --tclsh tests/web/wasm-typeset.tcl zig-out/lib/ztcl.wasm zig-out/lib/ztcl-shell.wasm}
    wasm-screen 600 "ztcl::screen capture -command in the host library, with a fake getDisplayMedia."
        {node tests/web/wasm-screen.mjs zig-out/lib/ztcl-host.wasm}
    web-api 3600 "The commands web:: of the host library with a fake navigator.serial."
        {node tests/web/web-api.mjs zig-out/lib/ztcl.wasm zig-out/lib/ztcl-host.wasm}
    web-groups 3600 "The Tcl wrappers of the groups of web:: and the demo scripts, with fake device APIs."
        {node tests/web/web-groups.mjs zig-out/lib/ztcl-host.wasm}
    web-websocket 600 "web::new and the browser backend of ztcl::websocket with a fake WebSocket."
        {node tests/web/websocket.mjs zig-out/lib/ztcl-host.wasm}
    wasm-threads 3600 "The threads of the wasm library in Node.js."
        {node tests/web/wasm-threads.mjs node}
} {
    check $name wasm -uses wasm-build -needs node -limit $limit -about $about "sh -cases $command"
}

# The demo pages of the Web APIs in a headless Chromium with fake device
# APIs, with a picture of each page.
check web-demos wasm -uses wasm-build -needs chrome {
    zig build wasm-host
    sh -cases DEV_SHOTS=[tmp shots] [shellQuote [runner]] --allow file,channels,socket,package,clock,event,exec --tclsh tools/docs/web-demos.tcl [shellQuote [chrome]]
}

# The threads of the wasm library in a browser.
check wasm-threads-browser wasm -uses wasm-build -needs chrome {
    sh -cases CHROME=[shellQuote [chrome]] node tests/web/wasm-threads.mjs browser
}

# A script with no end in a browser: on the page, in a worker, and in a thread.
check wasm-recursion-browser wasm -uses wasm-build -needs chrome {
    sh -cases CHROME=[shellQuote [chrome]] node tests/web/wasm-recursion-browser.mjs
}

# The npm package builds, and its tests pass in Node.js, in a browser,
# and from a CDN layout.
check npm wasm -uses wasm-build -needs chrome {
    sh node npm/build.mjs
    sh -cases CHROME=[shellQuote [chrome]] node npm/test/run.mjs node browser cdn
    set out [sh "cd zig-out/npm && npm pack --dry-run 2>&1"]
    if {[regexp {package size:\s+([\d.]+) (\w+)} $out - n unit]} {metric package-size $n $unit}
}

# The AOT code of wasm: the bundle, a sweep of the compute limit, the GC
# stress, the suite, the recursion, and the fuzzer.
check wasm-aot wasm -needs chrome {
    zig build install wasm wasm-aot
    step "the bundle"
    sh node tests/web/wasm-bundle.mjs zig-out/bin/ztcl zig-out/lib/ztcl.wasm
    set scripts [concat [glob tests/jit/*.tcl] [glob tests/mem/*.tcl]]
    step "the sweep"
    sh node tests/web/wasm-aot.mjs --quiet --sweep 4 {*}$scripts {*}[glob bench/*.tcl]
    step "the GC stress"
    sh node tests/web/wasm-aot.mjs --quiet --gc-stress 7 {*}$scripts
    step "the suite"
    sh -cases node tests/web/wasm-aot-suite.mjs
    step "the recursion"
    sh node tests/web/wasm-aot-recursion.mjs
    sh -cases CHROME=[shellQuote [chrome]] node tests/web/wasm-recursion-browser.mjs aot
    step "the fuzzer"
    sh [shellQuote [runner]] --allow file,channels,exec --tclsh tools/fuzz/wasm-aot-fuzz.tcl -n 100 -k 2
}

# The point procs in wasm agree with the native Program.run, bit for bit.
check wasm-point wasm -needs node {
    zig build install point-rt wasm-simd
    sh -cases [shellQuote [runner]] --allow file,channels,exec --tclsh tools/jit/point-wasm-diff.tcl
    zig build point-wasm-fuzz -- --count 300
    sh -cases node tests/web/wasm-point.mjs zig-out/lib/ztcl-simd.wasm
}


# Each command `web::` of ztcl-host.wasm has an entry in the command
# reference (#2540). It is in this file, after wasm-build, which it uses.
check ref-coverage-web docs -uses wasm-build -needs node {
    ztcl tools/docs/ref-coverage.tcl -wasm zig-out/lib/ztcl-host.wasm
}
}
