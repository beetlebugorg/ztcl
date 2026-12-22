# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Writes the size of each WebAssembly file of a folder, and of the `ztcl`
# program of a release, as JSON for the numbers of the front page
# (docs/site/index.html). The plugin of the site (docs/site/fm/ztcl.tcl,
# z::sizes) puts them in the page, so the page always has the sizes of the
# files that a reader gets.
#
#   zig-out/bin/ztcl --allow file,channels --tclsh tools/docs/sizes.tcl zig-out/lib zig-out/fm/sizes.json ?PROGRAM?
#
# The result is an object: {"ztcl.wasm": {"raw": BYTES, "gzip": BYTES}}.
# gzip is at level 9. PROGRAM is the `ztcl` program for x86-64 Linux of a
# release archive, and its key is "ztcl". The deploy gives it. A program of
# zig-out/bin has another size, so tools/docs/site.tcl gives none.

if {[llength $argv] ni {2 3}} {
    puts stderr "usage: sizes.tcl DIR OUT ?PROGRAM?"
    exit 2
}
lassign $argv dir out program
set files [concat {*}[lmap path [lsort [glob -nocomplain -directory $dir *.wasm]] {list [file tail $path] $path}]]
if {$program ne ""} {lappend files ztcl $program}
set rows {}
foreach {name path} $files {
    set f [open $path rb]
    set data [read $f]
    close $f
    lappend rows "\"$name\": {\"raw\": [string length $data], \"gzip\": [string length [zlib gzip $data -level 9]]}"
}
set f [open $out w]
puts $f "{[join $rows ", "]}"
close $f
