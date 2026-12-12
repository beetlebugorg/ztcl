# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Tags a release. The Go and Rust files of the bindings and the C header
# are not in git on main (ztcl#2365): bindgen makes them from the model
# of the C API. A program that gets the Go module or the Rust crate from
# the repository reads the tree of the tag, so the tag points to a commit
# with these files. The commit is not on main.
#
#   tclsh tools/release/tag.tcl VERSION
#
# The tool runs in a clean checkout of main at origin/main:
#
# 1. `zig build bindgen` writes the files.
# 2. A commit on top of main, with no branch, adds them.
# 3. The tag vVERSION names that commit, and the push sends only the tag.
#    .github/workflows/release.yml runs on the tag.
# 4. The checkout goes back to main.

proc run {args} {
    puts "\$ [join $args]"
    exec {*}$args >@ stdout 2>@ stderr
}

proc out {args} { string trim [exec {*}$args] }

if {[llength $argv] != 1} {
    puts stderr "usage: tclsh tools/release/tag.tcl VERSION"
    exit 2
}
set version [string trimleft [lindex $argv 0] v]
set tag v$version
cd [file dirname [file dirname [file dirname [file normalize [info script]]]]]

if {[out git status --porcelain --untracked-files=no] ne ""} {
    puts stderr "tag: the tree has changes: commit or stash them first"
    exit 1
}
if {[out git rev-parse --abbrev-ref HEAD] ne "main"} {
    puts stderr "tag: the checkout is not on main"
    exit 1
}
run git fetch -q origin main
if {[out git rev-parse HEAD] ne [out git rev-parse origin/main]} {
    puts stderr "tag: main is not at origin/main"
    exit 1
}
if {![catch {exec git rev-parse -q --verify refs/tags/$tag}]} {
    puts stderr "tag: the tag $tag exists"
    exit 1
}

set files {include/ztcl.h bindings/go/ztcl/ztcl.go bindings/rust/ztcl/src/lib.rs}
run zig build bindgen
run git checkout -q --detach
try {
    run git add -f {*}$files
    run git commit -q -m "ztcl $version: the generated bindings" -m "The Go and Rust files of the bindings and the C header, which are not on main (ztcl#2365)."
    run git tag $tag
    run git push origin refs/tags/$tag
} finally {
    run git checkout -q main
}
puts "tag: pushed $tag"
