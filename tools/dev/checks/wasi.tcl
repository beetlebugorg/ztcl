# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The checks of the area wasi: the `ztcl` program as a WASI program and as a
# component, the WIT files, the bindings that witgen makes, and the device
# examples in Rust (docs/dev/dev-tool.md).

namespace eval dev::check {

# The `ztcl` program builds for wasm32-wasi.
check wasi wasi {
    # zig-out/bin/ztcl.wasm: the smoke tests read it there, and it
    # replaces no file of the native `ztcl` program.
    zig build -Dtarget=wasm32-wasi
    metric size [expr {[file size zig-out/bin/ztcl.wasm] / 1024}] KiB
}

# The WASI runner runs scripts in wasmtime.
check wasi-smoke wasi -uses wasi -needs wasmtime {
    sh -cases [shellQuote [runner]] --allow file,channels,exec,env --tclsh tools/wasm/wasi-smoke.tcl
}

# The WIT files of wit/ parse.
check wit wasi -needs wasm-tools {
    foreach d {wit wit/host wit/device} {
        sh wasm-tools component wit $d > /dev/null
        case $d ok
    }
}

# witgen makes src/wasi/p3.zig again with no change, and the bindings
# component is valid.
check wasi-bindings wasi -needs wasm-tools {
    zig build witgen
    sh git diff --exit-code src/wasi/p3.zig
    case "src/wasi/p3.zig has no change" ok
    zig build wasi-bindings
    sh wasm-tools validate --features component-model,cm-async zig-out/bin/wasi-bindings.component.wasm
    case "the bindings component is valid" ok
}

# The WASI 0.3 spike, with each kind of lift, imports stdout and prints
# its line in wasmtime.
check wasi-p3 wasi -needs {wasmtime wasm-tools} {
    set d [file join [env DEV_RUN] wasi-p3]
    foreach lift {sync callback} {
        step "lift $lift"
        zig build wasi-spike -Dwasi-lift=$lift --prefix $d/$lift
        set c $d/$lift/bin/wasi-spike.component.wasm
        sh wasm-tools validate --features component-model,cm-async $c
        match "$lift: the stdout import" [sh wasm-tools component wit $c] "*import wasi:cli/stdout@0.3.2*"
        match "$lift: the output" [dict get [prog timeout 10 wasmtime run $c] out] "ztcl: a WASI 0.3.2 stream*"
    }
}

# The `ztcl` program as a WASI component: valid, and it runs scripts in wasmtime.
check wasi-component wasi -needs {wasm-tools wasmtime} {
    zig build wasi-component
    sh wasm-tools validate --features component-model,cm-async zig-out/bin/ztcl.component.wasm
    metric size [expr {[file size zig-out/bin/ztcl.component.wasm] / 1024}] KiB
    sh -cases [shellQuote [runner]] --allow file,channels,exec,env --tclsh tools/wasm/wasi-component.tcl
}

# The device examples in Rust give the output of their expected.txt with
# fake devices.
check device-examples wasi -needs cargo {
    set z [file normalize [runner]]
    set rust [wasmRust]
    foreach {n cap} {battery device position location motion sensors sound audio} {
        set d examples/wasm/device-rust/$n
        step $n
        sh ${rust}cargo build --release --target wasm32-unknown-unknown --manifest-path $d/Cargo.toml
        set r [prog $z --allow package,file,channels,event,$cap --fake-device $d/host.tcl]
        want $n [dict get $r out] [string trimright [dev::read $d/expected.txt] \n]
    }
}

}

# The prefix of a shell command that runs a Rust with the standard
# library of wasm32-unknown-unknown: "" for the cargo on PATH, or PATH
# with a folder of rustup first. Homebrew's Rust has no such library and
# takes no target, so a Mac uses rustup there (keg-only, off PATH).
proc dev::ck::wasmRust {} {
    set dirs [list ""]
    set r [auto_execok rustup]
    if {$r ne ""} {lappend dirs [file dirname [lindex $r 0]]}
    lappend dirs /opt/homebrew/opt/rustup/bin /usr/local/opt/rustup/bin
    if {[info exists ::env(HOME)]} {lappend dirs [file join $::env(HOME) .cargo bin]}
    foreach dir $dirs {
        if {$dir ne "" && ![file executable [file join $dir rustc]]} continue
        set pre [expr {$dir eq "" ? "" : "PATH=[shellQuote $dir]:\$PATH "}]
        set out [sh -nofail "${pre}rustc --print target-libdir --target wasm32-unknown-unknown"]
        set lib [lindex [split [string trim $out] \n] end]
        if {[llength [glob -nocomplain -directory $lib libstd-*.rlib]]} {return $pre}
    }
    fail "no Rust has the standard library of wasm32-unknown-unknown: install rustup and run `rustup target add wasm32-unknown-unknown` (on macOS: brew install rustup; rustup toolchain install stable --target wasm32-unknown-unknown)"
}
