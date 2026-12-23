# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Tests of the store of finished builds (tools/dev/store.tcl): the
# platform of a host in the name of a build, and the name itself.
#
# Use: ztcl --allow file,channels,exec,env --tclsh tests/dev/store.tcl

set top [file dirname [file dirname [file dirname [file normalize [info script]]]]]
namespace eval dev { variable embedded 1 }
source [file join $top tools dev.tcl]
foreach f [concat [lsort [glob -directory [file join $top tools dev lib] *.tcl]] \
        [lsort [glob -directory [file join $top tools dev] *.tcl]]] {
    uplevel #0 [list source $f]
}
set fails 0

proc check {name got want} {
    if {$got ne $want} {
        puts "FAIL $name: got {$got}, want {$want}"
        incr ::fails
    } else {
        puts "ok   $name"
    }
}

array set old [array get tcl_platform]
foreach {os machine want} {
    Linux x86_64 linux-x86_64
    Linux aarch64 linux-aarch64
    Darwin arm64 macos-aarch64
    {Windows NT} amd64 windows-x86_64
} {
    set tcl_platform(os) $os
    set tcl_platform(machine) $machine
    check "platform $os $machine" [dev::store::platform] $want
}
array set tcl_platform [array get old]

set name [dev::store::name linux-x86_64]
check "name" [regexp {^ztcl-build-linux-x86_64-[0-9a-f]{16}$} $name] 1
check "name of this host" [string match ztcl-build-[dev::store::platform]-* [dev::store::name]] 1
check "same inputs, same name" [dev::store::name linux-x86_64] $name

check "slug" [regexp {^[^/]+/[^/.]+$} [dev::store::slug]] 1

if {$fails} { puts "$fails failed"; exit 1 }
puts "all passed"
