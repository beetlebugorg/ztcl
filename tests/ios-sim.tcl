# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Builds tests/ios/smoke.c against zig-out/lib/ios/SIM/libztcl-embed.a
# and runs it in an iOS Simulator: zig build ios first. It needs Xcode.
#
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tests/ios-sim.tcl [simulator name, default: the first iPhone]

source [file join [file dirname [file normalize [info script]]] .. tools lib run.tcl]
set top [file dirname [file dirname [file normalize [info script]]]]
cd $top
if {![info exists ::env(DEVELOPER_DIR)] || $::env(DEVELOPER_DIR) eq ""} {
    set ::env(DEVELOPER_DIR) /Applications/Xcode.app/Contents/Developer
}
if {[string match arm64* [lindex [run::go uname -m] 1]]} {
    set arch arm64
    set lib aarch64-ios-simulator
} else {
    set arch x86_64
    set lib x86_64-ios-simulator
}
set out [run::tmpdir ztcl-ios-sim]
proc finish {code} {
    file delete -force $::out
    run::cleanup
    exit $code
}
# The output of a command with the standard error left out.
proc sh {args} {lindex [run::go -err drop {*}$args] 1}

lassign [run::go xcrun --sdk iphonesimulator clang -target $arch-apple-ios18.0-simulator -O1 \
    -Izig-out/include tests/ios/smoke.c zig-out/lib/ios/$lib/libztcl-embed.a -o $out/smoke] rc log
if {$rc != 0} {
    puts $log
    finish $rc
}
set devices [sh xcrun simctl list devices available]
if {[llength $argv]} {
    set name [lindex $argv 0]
} else {
    set name ""
    foreach l [split $devices \n] {
        if {[regexp {^ *(iPhone[^(]*) \(} $l - n]} {
            set name [string trimright $n " "]
            break
        }
    }
}
set udid ""
foreach l [split $devices \n] {
    if {[string first "$name (" $l] >= 0 && [regexp {\(([0-9A-F-]{8,})\)} $l - id]} {
        set udid $id
        break
    }
}
if {$udid eq ""} {
    puts stderr "ios-sim.tcl: no simulator \"$name\""
    finish 1
}
set booted 0
if {![string match "*$udid*" [sh xcrun simctl list devices booted]]} {
    run::go xcrun simctl boot $udid
    set booted 1
}
puts "simulator: $name ($udid)"
set status [run::inherit xcrun simctl spawn $udid $out/smoke]
if {$booted} {run::go xcrun simctl shutdown $udid}
finish $status
