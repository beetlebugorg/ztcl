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

# The bindings component of the WASI 0.3 bindings, which the build makes
# with witgen (ztcl#2365), is valid.
check wasi-bindings wasi -needs wasm-tools {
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

# The device examples (examples/wasm/device/) in Rust, C, Zig, and Go
# give the output of their expected.txt with fake devices. The page
# docs/modules/wasm-device.md shows each source (ztcl#2541). Go runs when
# the go command is on PATH; its runtime reads the clock of WASI.
check device-examples wasi -needs cargo {
    set z [file normalize [runner]]
    set rust [wasmRust]
    set go [expr {[auto_execok go] ne ""}]
    if {!$go} {case go skip "no go command"}
    foreach {n cap} {battery device position location motion sensors sound audio} {
        set d examples/wasm/device/$n
        step $n
        sh ${rust}cargo build --release --target wasm32-unknown-unknown --manifest-path $d/Cargo.toml
        sh cd $d && zig cc -target wasm32-wasi -mexec-model=reactor -O2 -Wno-c23-extensions main.c -o c.wasm
        sh cd $d && zig build-exe main.zig -target wasm32-freestanding -fno-entry -rdynamic -O ReleaseSmall -femit-bin=zig.wasm
        set langs {rust c zig}
        if {$go} {
            sh cd $d && GOOS=wasip1 GOARCH=wasm go build -buildmode=c-shared -o go.wasm main.go
            lappend langs go
        }
        foreach lang $langs {
            set allow package,file,channels,event,$cap[expr {$lang eq "go" ? ",clock" : ""}]
            set r [prog $z --allow $allow --fake-device $d/host.tcl $lang]
            want "$n $lang" [dict get $r out] [string trimright [dev::read $d/expected.txt] \n]
        }
    }
}

# The component example in Rust and Zig gives the output of its
# expected.txt, and the host checks each component against plugin.wit
# (ztcl#202).
check component-example wasi -needs {cargo wasm-tools} {
    set z [file normalize [runner]]
    set d examples/wasm/component
    set o [file join [env DEV_RUN] component]
    file mkdir $o
    sh [wasmRust]cargo build --locked --release --target wasm32-unknown-unknown --manifest-path $d/Cargo.toml --target-dir $o/rust
    sh wasm-tools component new $o/rust/wasm32-unknown-unknown/release/component_plugin.wasm -o $o/rust.wasm
    sh zig build-exe $d/main.zig -target wasm32-freestanding -fno-entry -rdynamic -O ReleaseSmall -femit-bin=$o/core.wasm
    sh wasm-tools component embed --world plugin $d/plugin.wit $o/core.wasm -o $o/embed.wasm
    sh wasm-tools component new $o/embed.wasm -o $o/zig.wasm
    foreach lang {rust zig} {
        set r [prog $z --allow file,channels --tclsh $d/host.tcl $o/$lang.wasm]
        want $lang [dict get $r out] [string trimright [dev::read $d/expected.txt] \n]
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
