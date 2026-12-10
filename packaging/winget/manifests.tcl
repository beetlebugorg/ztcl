# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Writes the three winget manifests of a version into a folder with the
# layout of microsoft/winget-pkgs. The release workflow runs this script
# with tclsh.
#
#   <out>/manifests/b/beetlebugorg/ztcl/<version>/beetlebugorg.ztcl.yaml
#   <out>/manifests/b/beetlebugorg/ztcl/<version>/beetlebugorg.ztcl.installer.yaml
#   <out>/manifests/b/beetlebugorg/ztcl/<version>/beetlebugorg.ztcl.locale.en-US.yaml
#
#   tclsh packaging/winget/manifests.tcl <version> <dist folder> <out folder>
#
# The version is the tag with no v (0.1.0-alpha). The dist folder has
# the archives of the release. winget wants the hash in capital letters.

if {[llength $argv] != 3} {
    puts stderr "usage: manifests.tcl <version> <dist> <out>"
    exit 2
}
lassign $argv version dist out
set repo beetlebugorg/ztcl
if {[info exists ::env(GITHUB_REPOSITORY)] && $::env(GITHUB_REPOSITORY) ne ""} {
    set repo $::env(GITHUB_REPOSITORY)
}
set here [file dirname [file normalize [info script]]]
set releases "https://github.com/$repo/releases/download/v$version"

set sha [string toupper [lindex [exec sha256sum [file join $dist ztcl-$version-x86_64-windows.zip]] 0]]
set dir [file join $out manifests b beetlebugorg ztcl $version]
set map [list @VERSION@ $version @RELEASES@ $releases @SHA_X86_64_WINDOWS@ $sha]

file mkdir $dir
foreach {src dst} {
    version.yaml.in beetlebugorg.ztcl.yaml
    installer.yaml.in beetlebugorg.ztcl.installer.yaml
    locale.en-US.yaml.in beetlebugorg.ztcl.locale.en-US.yaml
} {
    set in [open [file join $here $src]]
    set text [read $in]
    close $in
    set o [open [file join $dir $dst] w]
    puts -nonewline $o [string map $map $text]
    close $o
}
puts $dir
