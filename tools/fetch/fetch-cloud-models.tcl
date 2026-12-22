# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Downloads the API model files of tools/gen/cloud-models/SOURCES and checks
# the SHA-256 of each file. It stops at the first file that does not match.
# Prints the folder.
#
#   zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/fetch/fetch-cloud-models.tcl [DIR]
#
# The default folder is zig-out/cloud-models. DIR/SERVICE has the files of
# one service, as tools/gen/cloud-models.tcl reads them. The files are from
# one release of github.com/boto/botocore (Apache-2.0). The repository has
# no copy of them.

source [file join [file dirname [file dirname [file normalize [info script]]]] lib fetch.tcl]
set root [fetch::root [info script]]
set dir [expr {$argc > 0 ? [lindex $argv 0] : [file join $root zig-out cloud-models]}]
file mkdir $dir
set dir [file normalize $dir]
set f [open [file join $root tools gen cloud-models SOURCES] r]
set sources [split [string trim [read $f]] \n]
close $f
foreach line $sources {
    if {[string match #* $line]} continue
    lassign $line service name url sum
    file mkdir [file join $dir $service]
    set f [file join $dir $service $name]
    if {[fetch::sumok $f $sum]} continue
    if {[catch {fetch::download $url $f.part}]} {
        puts stderr "cannot fetch $service/$name"
        exit 1
    }
    if {![fetch::sumok $f.part $sum]} {
        puts stderr "the SHA-256 of $service/$name does not match"
        file delete $f.part
        exit 1
    }
    file rename -force $f.part $f
}
puts $dir
