#!/usr/bin/env tclsh
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Runs zig-out/bin/ztcl.wasm under wasmtime with the arguments of
# zig-out/bin/ztcl, so `./dev suite run -runner tools/wasm/wasi-run.tcl` runs the
# suite under WASI. The file is executable and runs with `tclsh` of the
# PATH, which is ztcl or tclsh 8.6.
#
# The current folder is the preopen `/`. Each argument that is the
# absolute path of a file or a folder gets a preopen of its folder at
# the same path, so the `ztcl` program opens it by its absolute path. The
# runner picks the preopen with the longest prefix of the path.
#
# Wasmtime limits the native stack of wasm code to 512 KiB by default.
# The interpreter can use 5 MiB (`max_native`), so the limit is 8 MiB.
#
# `--component` as the first argument runs the command component of
# WASI 0.3.2, zig-out/bin/ztcl.component.wasm, in place of the preview 1
# module.
#
# `WASMTIME` names the wasmtime binary, `ZTCL_WASM` the module, and
# `ZTCL_COMPONENT` the component. The script needs the capabilities file,
# channels, exec, and env.

proc envOr {name default} {
    expr {[info exists ::env($name)] && $::env($name) ne "" ? $::env($name) : $default}
}
set here [file dirname [file dirname [file normalize [info script]]]]
set args $argv
set wasm [envOr ZTCL_WASM [file join $here .. zig-out bin ztcl.wasm]]
if {[lindex $args 0] eq "--component"} {
    set args [lrange $args 1 end]
    set wasm [envOr ZTCL_COMPONENT [file join $here .. zig-out bin ztcl.component.wasm]]
}
set dirs {}
foreach a $args {
    if {[string index $a 0] ne "/"} continue
    if {[file isdirectory $a]} {
        set d $a
    } elseif {[file exists $a]} {
        set d [file dirname $a]
    } else {
        set d ""
    }
    if {$d ne "" && $d ne "/" && $d ni $dirs} {lappend dirs $d}
}
set pre {--dir .::/}
foreach d $dirs {lappend pre --dir ${d}::$d}
if {[catch {
    exec [envOr WASMTIME wasmtime] run -W max-wasm-stack=8388608 {*}$pre $wasm {*}$args <@stdin >@stdout 2>@stderr
} - opts]} {
    set ec [dict get $opts -errorcode]
    if {[lindex $ec 0] eq "CHILDSTATUS"} {exit [lindex $ec 2]}
    if {[lindex $ec 0] eq "CHILDKILLED"} {exit 143}
    puts stderr [dict get $opts -errorinfo]
    exit 127
}
exit 0
