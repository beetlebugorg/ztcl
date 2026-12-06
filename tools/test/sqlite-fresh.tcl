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
set tmp [run::tmpdir sqlite-fresh]
set ::env(ZIG_GLOBAL_CACHE_DIR) $tmp
set ::env(ZIG_LOCAL_PKG_DIR) zig-pkg-fresh
proc finish {tmp code {msg {}}} {
    file delete -force $tmp zig-pkg-fresh
    if {$msg ne ""} {puts $msg}
    exit $code
}
set rc [run::inherit $zig build sqlite-smoke -Dmod-sqlite=true --summary line]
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
