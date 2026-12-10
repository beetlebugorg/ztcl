# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Loads ztcl.wasm in a headless browser and runs one script through the
# raw exports.
#
#   zig-out/bin/ztcl --allow file,channels,exec,socket,package,clock,event --tclsh tests/web/wasm-smoke.tcl zig-out/lib/ztcl.wasm

source [file join [file dirname [file normalize [info script]]] .. .. tools lib webtest.tcl]
set wasm [webtest::url [lindex $argv 0]]
set page [webtest::start]

browser suite {
    page $page {
        test "ztcl.wasm runs a script" {
            set r [js "
                const { instance } = await WebAssembly.instantiateStreaming(fetch('$wasm'), {});
                const x = instance.exports;
                const text = (ptr, len) => new TextDecoder().decode(new Uint8Array(x.memory.buffer, ptr, len));
                const h = x.ztcl_new();
                const src = new TextEncoder().encode('puts hello; expr {6 * 7}');
                const p = x.ztcl_alloc(src.length);
                new Uint8Array(x.memory.buffer, p, src.length).set(src);
                const rc = x.ztcl_eval(h, p, src.length);
                return JSON.stringify(\[rc, text(x.ztcl_result_ptr(h), x.ztcl_result_len(h)), text(x.ztcl_output_ptr(h), x.ztcl_output_len(h))\]);
            "]
            if {$r ne {[0,"42","hello\n"]}} {error "wasm check failed $r"}
        }
    }
}
