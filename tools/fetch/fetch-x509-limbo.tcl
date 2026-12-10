# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Downloads limbo.json of x509-limbo and checks its SHA-256. Prints the
# path of the file.
#
#   zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/fetch/fetch-x509-limbo.tcl [DIR]
#   zig build tls-x509-test -- "$(zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/fetch/fetch-x509-limbo.tcl)"
#
# The default folder is zig-out/limbo. The file is from a fixed commit of
# github.com/C2SP/x509-limbo (Apache-2.0). The repository has no copy of
# it.

source [file join [file dirname [file dirname [file normalize [info script]]]] lib fetch.tcl]
set dir [expr {$argc > 0 ? [lindex $argv 0] : [file join [fetch::root [info script]] zig-out limbo]}]
file mkdir $dir
set dir [file normalize $dir]
set url https://raw.githubusercontent.com/C2SP/x509-limbo/b12423782a88abead01141fa6582254e3eb49e74/limbo.json
set sum 56799cefd65fc9e0bdb9cb0f97fce6734533b45df3de4fc17fdc7b7b79654fca
set f [file join $dir limbo.json]
if {![fetch::sumok $f $sum]} {
    if {[catch {fetch::download $url $f.part}]} {
        puts stderr "cannot fetch limbo.json"
        exit 1
    }
    if {![fetch::sumok $f.part $sum]} {
        puts stderr "the SHA-256 of limbo.json does not match"
        file delete $f.part
        exit 1
    }
    file rename -force $f.part $f
}
puts $f
