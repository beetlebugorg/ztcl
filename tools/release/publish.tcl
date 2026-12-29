# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# Publishes the draft of a release, when the owner has signed it. The job
# "publish" of .github/workflows/release.yml runs it after the owner has
# approved the run. It is the one place that makes a release public. With
# --image it publishes the guest image vm-image-vVERSION as a pre-release,
# for the job "publish" of vm-image-release.yml.
#
#   tclsh tools/release/publish.tcl ?--image? VERSION COMMIT ?--repo OWNER/NAME?
#
# 1. The environment `release` (`vm-release` of an image) must have a required
#    reviewer. GitHub makes an environment that a workflow names, with no
#    rule in it, and lets the job through at once.
# 2. The tag vVERSION must be at COMMIT, the commit of the run, and the
#    release must be a draft.
# 3. It downloads the files of the draft. Each one needs a build
#    attestation of release.yml for this tag at COMMIT, so the signed
#    files of another release do not pass. SHA256SUMS.sig and
#    ztcl-runtimes-VERSION.json.sig must be signatures of the owner, and
#    each file must match SHA256SUMS (tools/release/verify.zig). Each
#    name in SHA256SUMS must be a file of VERSION. Of an image,
#    manifest.json is the signed manifest and names the version, and the
#    verifier of ztcl checks the image too.
# 4. It publishes the draft as the latest release. It compares the files
#    of the release and the tag with what it checked, before and after.
#    After a difference, the release is a draft again.
#
# It needs gh with a token that can write the release, and zig.
# Exit status: 0 on success, 1 on a failed check, 2 on a wrong call.

set root [file dirname [file dirname [file dirname [file normalize [info script]]]]]
cd $root
source $root/tools/release/draft.tcl

set work ""
proc cleanup {} { if {$::work ne ""} { catch {file delete -force $::work} } }
proc die {msg} {
    puts stderr "publish.tcl: $msg"
    cleanup
    exit 1
}

set repo beetlebugorg/ztcl
set image [expr {[lindex $argv 0] eq "--image"}]
if {$image} { set argv [lrange $argv 1 end] }
if {[llength $argv] == 4 && [lindex $argv 2] eq "--repo"} { set repo [lindex $argv 3]; set argv [lrange $argv 0 1] }
lassign $argv version commit
set kind [kindOf $image $version]
if {[llength $argv] != 2 || ![regexp [dict get $kind version] $version] || ![regexp {^[0-9a-f]{40}$} $commit]} {
    puts stderr "usage: tclsh tools/release/publish.tcl ?--image? VERSION COMMIT ?--repo OWNER/NAME?"
    exit 2
}
set tag [dict get $kind tag]
set environment [dict get $kind environment]

set n [gh api repos/$repo/environments/$environment --jq {[.protection_rules[]? | select(.type == "required_reviewers") | .reviewers[]?] | length}]
if {![string is integer -strict $n] || $n < 1} { die "the environment `$environment` has no required reviewer, so nobody approved this run" }

if {[catch {tagCommit $repo $tag} now]} { die "cannot read the commit of $tag: $now" }
if {$now ne $commit} { die "the tag $tag is at $now, and this run is of $commit" }
if {[gh release view $tag -R $repo --json isDraft -q .isDraft] ne "true"} { die "the release $tag is not a draft" }

set work [string trim [exec mktemp -d]]
set dl $work/dl
file mkdir $dl
run gh release download $tag -R $repo -D $dl
set manifest [dict get $kind manifest]
foreach f [list SHA256SUMS $manifest] {
    if {![file isfile $dl/$f]} { die "the draft has no $f" }
    if {![file isfile $dl/$f.sig]} { die "the draft has no $f.sig: run tools/release/sign.tcl $version[expr {$image ? { --image} : {}}], then run this job again" }
}
attested $dl $repo $tag $commit [dict get $kind workflow]
run zig run tools/release/verify.zig -- $dl
if {$image} {
    imageCounter $dl/$manifest $version
    run zig build vm-image-verify -- $dl
} else {
    namesFit $dl $version
}

set checked [filesOf $dl]
if {![sameDraft $repo $tag $commit $checked "before the publish"]} { die "the draft $tag is not what was checked: it stays a draft" }
run gh release edit $tag -R $repo --draft=false {*}[dict get $kind publish]
if {![sameDraft $repo $tag $commit $checked "after the publish"]} {
    if {[catch {exec gh release edit $tag -R $repo --draft=true} err]} {
        die "the release $tag is PUBLISHED and is not what was checked, and it did not go back to a draft: make it a draft by hand now ($err)"
    }
    die "the published release $tag is not what was checked: it is a draft again"
}
puts "published $tag"
cleanup
