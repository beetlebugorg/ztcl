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

# Only a run on main of the repository itself: newest first, a run of
# a fork and of a branch come before it here.
check "pick" [dev::store::pick "11 main 99 1 false\n12 fix-x 1 1 false\n13 main 1 1 true\n14 main 1 1 false\n15 main 1 1 false"] 14
check "pick none" [dev::store::pick "11 main 99 1 false\n12 fix-x 1 1 false"] ""
check "pick empty" [dev::store::pick ""] ""
# The hash is the git hash of the list of the inputs with \n, the same
# on each system: exec writes the bytes as they are.
set want [dict create]
foreach f [dev::check::buildInputs] { dict set want $f 1 }
set lines {}
foreach line [split [exec git -C $top ls-files -s] \n] {
    if {[dict exists $want [lindex [split $line \t] 1]]} { lappend lines $line }
}
set direct [string range [exec git -C $top hash-object --stdin << [join $lines \n]] 0 15]
check "the hash of the inputs" [dev::check::inputsHash] $direct
check "slug" [regexp {^[^/]+/[^/.]+$} [dev::store::slug]] 1

if {$fails} { puts "$fails failed"; exit 1 }
puts "all passed"
