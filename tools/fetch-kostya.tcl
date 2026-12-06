# SPDX-License-Identifier: BSD-2-Clause
#
# Downloads the benchmark files of kostya/benchmarks into .kostya/ and
# prints the path.
#
#   zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/fetch-kostya.tcl
#
# The commit is pinned. The folder is ignored by git. The files are MIT
# licensed and stay outside the repository.

source [file join [file dirname [file normalize [info script]]] lib fetch.tcl]
set commit 5bc68b3705fddd0fdb16b8748c4f2c73e1032a43
set dest [file join [fetch::root [info script]] .kostya]
set stamp [file join $dest COMMIT]
set have ""
if {[file isfile $stamp]} {
    set f [open $stamp]
    set have [string trimright [read $f] \n]
    close $f
}
if {$have ne $commit} {
    file delete -force $dest
    file mkdir $dest
    fetch::untar https://github.com/kostya/benchmarks/archive/$commit.tar.gz $dest \
        --wildcards */brainfuck/* */base64/*
    set f [open $stamp w]
    puts $f $commit
    close $f
}
puts $dest
