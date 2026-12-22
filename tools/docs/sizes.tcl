# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Writes the size of each WebAssembly file of a folder as JSON, for the
# numbers of the front page (docs/site/index.html). The plugin of the
# site (docs/site/fm/ztcl.tcl, z::sizes) puts them in the page, so the
# page always has the sizes of the files that the site serves.
#
#   zig-out/bin/ztcl --allow file,channels --tclsh tools/docs/sizes.tcl zig-out/lib zig-out/fm/sizes.json
#
# The result is an object: {"ztcl.wasm": {"raw": BYTES, "gzip": BYTES}}.
# gzip is at level 9.

if {[llength $argv] != 2} {
    puts stderr "usage: sizes.tcl DIR OUT"
    exit 2
}
lassign $argv dir out
set rows {}
foreach path [lsort [glob -nocomplain -directory $dir *.wasm]] {
    set f [open $path rb]
    set data [read $f]
    close $f
    lappend rows "\"[file tail $path]\": {\"raw\": [string length $data], \"gzip\": [string length [zlib gzip $data -level 9]]}"
}
set f [open $out w]
puts $f "{[join $rows ", "]}"
close $f
