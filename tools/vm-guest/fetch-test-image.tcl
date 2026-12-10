# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Downloads the test-signed guest image release of the latest build of
# main (the artifact vm-image-test of the workflow VM guest) into DIR, and
# checks it with the verifier of ztcl in a test-key build:
#
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/vm-guest/fetch-test-image.tcl DIR
#
# The release has manifest.json, manifest.json.sig (the test key, name
# ztcl-guest-test), and arm64-Image, arm64-root.img, x86_64-bzImage, and
# x86_64-root.img. `ztcl::vm image install DIR` takes it in a build with
# -Dvm-test-key. REPO names the repository and BRANCH the branch (default
# main). Needs gh (signed in) and Zig.

set here [file dirname [file normalize [info script]]]
source $here/../lib/run.tcl
source $here/../lib/vmg.tcl
if {[llength $argv] != 1} {vmg::die "usage: fetch-test-image.tcl DIR" 2}
set dir [file normalize [lindex $argv 0]]
set repo [vmg::env REPO beetlebugorg/ztcl]
set branch [vmg::env BRANCH main]
lassign [run::go gh run list -R $repo --workflow vm-guest.yml --branch $branch --status success --limit 1 --json databaseId -q {.[0].databaseId}] rc run
if {$run eq ""} {vmg::die "no successful VM guest run on $branch"}
file mkdir $dir
vmg::must gh run download -R $repo $run -n vm-image-test -D $dir
set top [file dirname [file dirname $here]]
cd $top
vmg::must zig build vm-image-verify -Dvm-test-key -- $dir
puts "test image of run $run in $dir"
