# SPDX-License-Identifier: BSD-2-Clause
#
# Downloads a Tcl source release into .tcl-src/<tag> and prints the path.
#
#   zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/fetch-tcl.tcl [tag]
#
# The default tag is core-8-6-16. The folder is ignored by git.

source [file join [file dirname [file normalize [info script]]] lib fetch.tcl]
set tag [expr {$argc > 0 ? [lindex $argv 0] : "core-8-6-16"}]
set root [fetch::root [info script]]
set dest [file join $root .tcl-src $tag]
if {![file isdirectory [file join $dest tests]]} {
    file mkdir $dest
    fetch::untar https://github.com/tcltk/tcl/archive/refs/tags/$tag.tar.gz $dest
}
puts $dest
