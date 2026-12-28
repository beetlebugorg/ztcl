# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Builds and runs the smoke test of the module sqlite as a machine with
# no copy of the SQLite package does (ztcl#1247): with a new global
# cache of Zig and a new folder of packages (zig-pkg-fresh, in the
# project: a package such as ghostty needs its folder under the build
# root). Zig fetches the zip of build.zig.zon and checks its hash.
#
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/test/sqlite-fresh.tcl
#
# ZIG names the compiler (zig by default). The new cache compiles each
# step again, so the run is slow (about 3 minutes). Run it in the root
# folder of the project.
#
# `zig fetch URL` (Zig 0.17.0) keeps the top folder of the zip in the
# archive that it puts in the cache, under the hash of the package with
# no top folder. A build that unpacks that archive gets another hash, so
# a cache that `zig fetch` filled is no proof of the hash.

source [file join [file dirname [file dirname [file normalize [info script]]]] lib run.tcl]
set zig [expr {[info exists ::env(ZIG)] && $::env(ZIG) ne "" ? $::env(ZIG) : "zig"}]
set ::env(ZIG_LOCAL_PKG_DIR) zig-pkg-fresh
proc finish {tmp code {msg {}}} {
    file delete -force $tmp zig-pkg-fresh
    if {$msg ne ""} {puts $msg}
    exit $code
}
# The build runner of Zig 0.17.0 (maker.exe) at times stops on Windows
# with "Segmentation fault at address 0xffffffffffffffff" and the exit
# status 3, with no stack trace, in 2 of 25 full CI runs (Q260). On a Mac
# it stopped at 0xaaaaaaaaaaaaaaaa with the status 139, right after it
# began to fetch two packages. build.zig has no code of its own in the
# runner on this path, so the fault is in Zig. On that fault the build
# starts again, once, with a new cache and a new folder of packages, so
# the second build is a fresh one too. A crash of the smoke test itself
# gets no second build: the runner then lives and prints its summary.
# The rule goes by the status and the summary, and the text of the fault
# only says which: a fault on the Mac in the full run of 765f25fd got no
# second build, and the line of the status shows why the next time.
#
# One cause is known (2026-12-28, Zig 0.17.0 and 0.17.1): two packages need the
# package aro. The first has it as lazy, from deps.files.ghostty.org, and the
# second needs it now, from codeberg.org. Zig then fetches it from the second
# address. When that server does not answer, Zig loses the error and reads
# the path of a package that is not there (createDependenciesSource in
# Maker/Fetch.zig). `zig build --fetch=all` needs each package from the
# start, so it takes the first address, and the build after it finds aro. The
# hash is checked in the same way. Windows builds without it: one lazy package
# of ghostty has two names that differ only in case, and Zig cannot unpack it
# there.
proc build {zig} {
    set tmp [run::tmpdir sqlite-fresh]
    set ::env(ZIG_GLOBAL_CACHE_DIR) $tmp
    if {$::tcl_platform(platform) ne "windows"} {
        lassign [run::capture $zig build --fetch=all] rc out
        if {$out ne ""} {puts $out}
        puts "the fetch ended with the status $rc"
        flush stdout
        if {$rc != 0} {return [list $rc $out $tmp]}
    }
    lassign [run::capture $zig build sqlite-smoke -Dmod-sqlite=true --summary line] rc out
    if {$out ne ""} {puts $out}
    puts "the build ended with the status $rc"
    flush stdout
    return [list $rc $out $tmp]
}
lassign [build $zig] rc out tmp
if {$rc != 0 && ([string match "*exited with code 3:*maker*" $out] ||
        (($rc == 139 || [string match "*Segmentation fault at address*" $out]) &&
         ![string match "*Build Summary*" $out]))} {
    puts "the build runner of Zig stopped with a fault: one more fresh build"
    flush stdout
    file delete -force $tmp zig-pkg-fresh
    lassign [build $zig] rc out tmp
}
if {$rc != 0} {finish $tmp $rc}
# The hash of the package sqlite in build.zig.zon.
set hash ""
set inSqlite 0
foreach line [split [run::read build.zig.zon] \n] {
    if {[string first ".sqlite = " $line] >= 0} {set inSqlite 1}
    if {$inSqlite && [regexp {\.hash = "(.*)"} $line - h]} {set hash $h; break}
}
if {![file isfile zig-pkg-fresh/$hash/sqlite3.c]} {
    finish $tmp 1 "FAIL: no sqlite3.c at the root of the package $hash"
}
finish $tmp 0 "ok: the package $hash"
