# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# Signs the draft of a release. It runs on the machine of the owner, with
# tclsh, zig, and gh. The release workflow makes the draft, holds no key,
# and waits for the approval of the owner. It publishes the draft only
# with this signature (tools/release/publish.tcl).
#
#   tclsh tools/release/sign.tcl VERSION ?--image? ?--key-cmd CMD? ?--dry? ?--repo OWNER/NAME?
#
# With --image it signs the draft vm-image-vVERSION of the guest image, which
# vm-image-release.yml makes: SHA256SUMS and manifest.json. The commit of the
# tag must be on main, the manifest must be of ztcl-guest and of VERSION, and
# its counter must be higher than that of each public image. The verifier of
# ztcl checks the signed image too (zig build vm-image-verify).
#
# 1. It downloads each file of the draft release vVERSION into a temp
#    folder. It shows the commit of the tag. A commit off main must be
#    the commit of tools/release/tag.tcl: its one parent on main plus the
#    bindings that `zig build bindgen` makes again here from the parent,
#    byte for byte. It stops when a file has no build attestation of
#    GitHub from release.yml at that commit (gh attestation verify). It
#    checks each file against SHA256SUMS (tools/release/verify.zig), and
#    each name in it must be a file of VERSION.
#    It runs in a git checkout of the repository with zig, for the
#    bindings.
# 2. It reads the secret key (64 hex digits) from the output of CMD, for
#    example a command of a password manager, or else asks for it on the
#    terminal with the echo off. The key stays in memory: it goes to
#    tools/release/sign-file.zig on its standard input, and is never written to
#    a file, put in a command line, or printed.
# 3. It signs SHA256SUMS and the manifest of the runtimes, and checks
#    SHA256SUMS.sig against the public key of src/cli/runtime-key.txt,
#    so a wrong key stops here.
# 4. It uploads SHA256SUMS.sig and ztcl-runtimes-VERSION.json.sig, and
#    checks that the names and the sha256 of the files of the draft are
#    those that it checked and signed, and that the tag is still at the
#    same commit. It publishes nothing: the last line has the address of
#    the run that the owner approves.
#
# --dry does everything but the upload.
# Exit status: 0 on success, 1 on a failed check, 2 on a wrong call.

set root [file dirname [file dirname [file dirname [file normalize [info script]]]]]
cd $root
source $root/tools/release/draft.tcl

proc die {msg} {
    puts stderr "sign.tcl: $msg"
    cleanup
    exit 1
}

set work ""
proc cleanup {} {
    global work
    if {$work ne ""} { catch {file delete -force $work}; catch {exec git worktree prune} }
}

# The secret key from the terminal, with the echo off.
proc ask {} {
    puts -nonewline stderr "Secret key (64 hex digits, not shown): "
    flush stderr
    exec stty -echo <@ stdin
    set rc [catch {gets stdin line} err]
    catch {exec stty echo <@ stdin}
    puts stderr ""
    if {$rc} { die "cannot read the key: $err" }
    return $line
}

set version ""
set keycmd ""
set dry 0
set image 0
set repo beetlebugorg/ztcl
set args $argv
while {[llength $args]} {
    set args [lassign $args a]
    switch -- $a {
        --dry { set dry 1 }
        --image { set image 1 }
        --key-cmd { if {![llength $args]} { set version "" ; break } ; set args [lassign $args keycmd] }
        --repo { if {![llength $args]} { set version "" ; break } ; set args [lassign $args repo] }
        default {
            if {$version ne "" || [string match -* $a]} { set version ""; break }
            set version $a
        }
    }
}
set kind [kindOf $image $version]
if {![regexp [dict get $kind version] $version]} {
    puts stderr "usage: tclsh tools/release/sign.tcl VERSION ?--image? ?--key-cmd CMD? ?--dry? ?--repo OWNER/NAME?"
    puts stderr "VERSION is the tag with no v, for example 1.0.0-beta.29, or 4 with --image."
    exit 2
}
set tag [dict get $kind tag]
set workflow [dict get $kind workflow]

set work [string trim [exec mktemp -d [expr {[info exists ::env(TMPDIR)] ? [string trimright $::env(TMPDIR) /] : "/tmp"}]/ztcl-sign.XXXXXX]]
set dl $work/dl
set bin $work/bin
file mkdir $dl $bin

# The release must be a draft.
if {[catch {exec gh release view $tag -R $repo --json isDraft -q .isDraft} draft]} { die "no release $tag in $repo: $draft" }
if {[string trim $draft] ne "true"} { die "the release $tag is not a draft" }

run gh release download $tag -R $repo -D $dl --clobber
# An earlier signature of the draft is not trusted: the run makes new ones.
foreach f [glob -nocomplain -directory $dl *.sig] { file delete $f }
set manifest [dict get $kind manifest]
if {![file isfile $dl/SHA256SUMS]} { die "the draft has no SHA256SUMS" }
if {![file isfile $dl/$manifest]} { die "the draft has no $manifest" }

# Where each file comes from. SHA256SUMS and the files are both from the
# draft, so a token that can write to the draft can change a file and
# SHA256SUMS together, and the check of SHA256SUMS still passes. Each file
# must have a build attestation of GitHub: made by the workflow of this
# repository, for the tag, at the commit of the tag, on a runner of
# GitHub. The commit must be on main. A file with no such proof stops the
# run before the key is read.
if {[catch {tagCommit $repo $tag} commit]} { die "cannot read the commit of $tag: $commit" }
puts "the tag $tag is the commit $commit"
# tools/release/tag.tcl tags a commit on top of main that adds the
# generated files of the bindings (ztcl#2365). Such a commit must have one
# parent on main and be that parent plus the files that `zig build
# bindgen` makes from it. The tool makes them again in a worktree of the
# parent, stages them as tag.tcl does, and compares the trees:
# the same tree is the same bytes in each file. A fix release made off
# main goes to main first, and this check refuses it until then.
if {![onMain $repo $commit]} {
    # An image has no generated files, so its tag is on main itself.
    if {$image} { die "the commit $commit of $tag is not on main" }
    lassign [gh api repos/$repo/git/commits/$commit --jq {.parents | map(.sha) | join(" ")}] parent extra
    if {$parent eq "" || $extra ne ""} { die "the commit $commit of $tag is not on main and has no single parent" }
    if {![onMain $repo $parent]} { die "the commit $commit of $tag is not on main, and its parent $parent is not on main" }
    puts "the commit $commit of $tag is off main; its parent $parent is on main"
    foreach c [list $parent $commit] {
        if {[catch {exec git cat-file -e $c^{commit}}]} { run git fetch -q origin $c }
    }
    set rebuild $work/rebuild
    run git worktree add -q --detach $rebuild $parent
    set here [pwd]
    try {
        cd $rebuild
        run zig build bindgen
        source $root/tools/release/bindings.tcl
        set files [releaseBindings]
        if {![llength $files]} { die "zig build bindgen at $parent wrote no file" }
        exec -ignorestderr git -c core.autocrlf=false -c core.safecrlf=false add -f {*}$files
        set made [string trim [exec git write-tree]]
    } finally {
        cd $here
        catch {exec git worktree remove --force $rebuild}
    }
    set want [string trim [exec git rev-parse $commit^{tree}]]
    if {$made ne $want} {
        die "the commit $commit of $tag is not its parent $parent plus the bindings that zig build bindgen makes from it (tree $want, made $made)"
    }
    puts "the commit $commit is its parent $parent plus [llength $files] generated files of the bindings, byte for byte"
}
attested $dl $repo $tag $commit $workflow
# A guest image replaces only one with a lower counter (src/vmstore.zig), so
# a counter that is not the highest is a mistake: nobody would get the image.
if {$image} {
    set counter [imageCounter $dl/$manifest $version]
    foreach t [split [gh api "repos/$repo/releases?per_page=100" --jq {.[] | select((.tag_name | startswith("vm-image-v")) and (.draft | not)) | .tag_name}] \n] {
        file mkdir $work/$t
        run gh release download $t -R $repo -p manifest.json -D $work/$t
        set n [imageCounter $work/$t/manifest.json [string range $t [string length vm-image-v] end]]
        if {$n >= $counter} { die "the counter $counter of $tag is not higher than the counter $n of $t" }
    }
    puts "the image ztcl-guest, version $version, counter $counter"
}

run zig build-exe tools/release/sign-file.zig -femit-bin=$bin/sign-file
run zig build-exe tools/release/verify.zig -femit-bin=$bin/verify
run $bin/verify $dl --unsigned
# The manifest of an image names its version (imageCounter below).
if {!$image} { namesFit $dl $version }

if {$keycmd ne ""} {
    if {[catch {exec sh -c $keycmd 2>@ stderr} key]} { die "the key command failed" }
} else {
    set key [ask]
}
set key [string trim $key]
if {![regexp {^[0-9a-fA-F]{64}$} $key]} { die "the key is not 64 hex digits" }

# The key goes to the signer on its standard input.
proc sign {bin file key} {
    set ch [open "|[list $bin/sign-file $file] 2>@1" r+]
    puts $ch $key
    close $ch write
    set out [read $ch]
    if {[catch {close $ch} err]} { die "the signer failed: $out" }
    puts [string trim $out]
}
sign $bin $dl/SHA256SUMS $key
sign $bin $dl/$manifest $key
set key ""

# A key that is not the key of the release stops here.
run $bin/verify $dl
if {$image} { run zig build vm-image-verify -- $dl }

set checked [filesOf $dl]

if {$dry} {
    # The draft has no signature yet, or those of a run that stopped after
    # its upload. The next run replaces them, so they do not count here.
    set sigs [list SHA256SUMS.sig $manifest.sig]
    set unsigned [lmap l $checked {if {[lindex $l 0] in $sigs} continue; set l}]
    if {![sameDraft $repo $tag $commit $unsigned "at the end of the dry run" $sigs]} { die "the draft $tag or its tag changed during the run" }
    puts "dry run: not uploaded: SHA256SUMS.sig $manifest.sig of $tag in $repo"
    cleanup
    exit 0
}
run gh release upload $tag $dl/SHA256SUMS.sig $dl/$manifest.sig -R $repo --clobber
if {![sameDraft $repo $tag $commit $checked "after the upload"]} { die "the draft $tag is not what was checked and signed: do not approve the run" }
# The address of the run that waits. With no answer, the page of the workflow.
set url https://github.com/$repo/actions/workflows/$workflow
catch {
    set u [exec gh api repos/$repo/actions/workflows/$workflow/runs?event=push&head_sha=$commit --jq {.workflow_runs[0].html_url // ""}]
    if {[string match https://* $u]} { set url $u }
}
puts "signed $tag. It is still a draft. Now approve the run: $url"
cleanup
