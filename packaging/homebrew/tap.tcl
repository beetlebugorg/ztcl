# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Writes Formula/ztcl.rb for a version into a checkout of the tap
# (beetlebugorg/homebrew-tap). The tap writes its formula itself
# (scripts/write-formula.sh there), so this script is for a run by hand.
#
#   tclsh packaging/homebrew/tap.tcl <version> <dist folder> <tap folder>
#
# The version is the tag with no v (1.0.0-beta.12). The dist folder has
# the archives of the release.

if {[llength $argv] != 3} {
    puts stderr "usage: tap.tcl <version> <dist> <tap>"
    exit 2
}
lassign $argv version dist tap
set repo beetlebugorg/ztcl
if {[info exists ::env(GITHUB_REPOSITORY)] && $::env(GITHUB_REPOSITORY) ne ""} {
    set repo $::env(GITHUB_REPOSITORY)
}
set here [file dirname [file normalize [info script]]]
set releases "https://github.com/$repo/releases/download/v$version"

proc sha {file} {
    return [lindex [exec sha256sum $file] 0]
}
proc archive {dist version target} {
    return [file join $dist ztcl-$version-$target.tar.gz]
}

set map [list @VERSION@ $version @RELEASES@ $releases \
    @SHA_AARCH64_MACOS@ [sha [archive $dist $version aarch64-macos]] \
    @SHA_X86_64_MACOS@ [sha [archive $dist $version x86_64-macos]] \
    @SHA_AARCH64_LINUX@ [sha [archive $dist $version aarch64-linux-musl]] \
    @SHA_X86_64_LINUX@ [sha [archive $dist $version x86_64-linux-musl]]]

set in [open [file join $here ztcl.rb.in]]
set text [read $in]
close $in
file mkdir [file join $tap Formula]
set out [open [file join $tap Formula ztcl.rb] w]
puts -nonewline $out [string map $map $text]
close $out
