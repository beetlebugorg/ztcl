# The host of the examples of examples/wasm-vm: it runs a WebAssembly
# module with the import family `vm` of ztcl::wasm::host.
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
#   ztcl --allow vm,file,channels --tclsh host.tcl MODULE.wasm ?GUESTDIR?
#
# With GUESTDIR, each guest boots GUESTDIR/bzImage and GUESTDIR/agent.cpio
# (tools/vm-guest). Without it, each guest boots the image ztcl-guest of
# the store. The module gives only -memory and -cpus. The host gives the
# module one more import, env.print(ptr, len), for its output.
package require ztcl::wasm::host

lassign $argv file dir
if {$file eq ""} {
    puts stderr "usage: host.tcl MODULE.wasm ?GUESTDIR?"
    exit 2
}
if {$dir ne ""} {
    set boot [list -kernel $dir/bzImage -initrd $dir/agent.cpio -cmdline "rdinit=/sbin/agent quiet"]
} else {
    set boot {-image ztcl-guest}
}

proc print {ptr len} {
    puts -nonewline [ztcl::wasm memory $::w string $ptr $len]
}

set w [ztcl::wasm::host instantiate [ztcl::wasm load $file] \
    -grant [list vm [list -fixed $boot -options {-memory -cpus} -guests 1 -timeout 10000]] \
    -imports {env {print print}}]
# A module of TinyGo sets up its runtime in _initialize.
if {"_initialize" in [lmap {name kind type} [ztcl::wasm exports $w] {set name}]} {
    ztcl::wasm call $w _initialize
}
set code [ztcl::wasm call $w run]
ztcl::wasm::host delete $w
exit $code
