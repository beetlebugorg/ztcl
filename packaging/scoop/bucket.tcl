# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Writes bucket/ztcl.json for a version into a checkout of the Scoop
# bucket (beetlebugorg/scoop-bucket). The release workflow runs this
# script with tclsh.
#
#   tclsh packaging/scoop/bucket.tcl <version> <dist folder> <bucket folder>
#
# The version is the tag with no v (0.1.0-alpha). The dist folder has
# the archives of the release.

if {[llength $argv] != 3} {
    puts stderr "usage: bucket.tcl <version> <dist> <bucket>"
    exit 2
}
lassign $argv version dist bucket
set repo beetlebugorg/ztcl
if {[info exists ::env(GITHUB_REPOSITORY)] && $::env(GITHUB_REPOSITORY) ne ""} {
    set repo $::env(GITHUB_REPOSITORY)
}
set here [file dirname [file normalize [info script]]]
set releases "https://github.com/$repo/releases/download/v$version"

set sha [lindex [exec sha256sum [file join $dist ztcl-$version-x86_64-windows.zip]] 0]
set map [list @VERSION@ $version @RELEASES@ $releases @SHA_X86_64_WINDOWS@ $sha]

set in [open [file join $here ztcl.json.in]]
set text [read $in]
close $in
file mkdir [file join $bucket bucket]
set out [open [file join $bucket bucket ztcl.json] w]
puts -nonewline $out [string map $map $text]
close $out
