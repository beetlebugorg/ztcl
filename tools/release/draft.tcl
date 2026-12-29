# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# The checks of a draft release that tools/release/sign.tcl and
# tools/release/publish.tcl share. The file that sources this one has the
# proc `die MESSAGE`, which ends the run.

# The two kinds of release that the owner signs: ztcl itself, and with
# --image the guest image of ztcl::vm (docs/dev/vm-image.md). A dict of:
# version, the form of VERSION; tag; manifest, the second signed file;
# workflow, which makes the draft and waits; environment, whose reviewer
# approves; and publish, the options of `gh release edit`.
proc kindOf {image version} {
    if {$image} {
        return [dict create version {^[1-9][0-9]*(\.[0-9]+)*$} tag vm-image-v$version manifest manifest.json \
            workflow vm-image-release.yml environment vm-release publish {--prerelease --latest=false}]
    }
    dict create version {^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$} tag v$version manifest ztcl-runtimes-$version.json \
        workflow release.yml environment release publish --latest
}

# The counter of the manifest of a guest image. The manifest must be of the
# image `ztcl-guest` and of VERSION: the test key signs another name, and a
# manifest of another version does not belong to the tag.
proc imageCounter {file version} {
    set f [open $file]
    set head [read $f 300]
    close $f
    if {![regexp {^\{"format":1,"name":"([^"]*)","version":"([^"]*)","counter":([1-9][0-9]*),} $head -> name v n]} { die "[file tail $file] does not begin as a manifest of a guest image" }
    if {$name ne "ztcl-guest"} { die "the manifest is of the image $name, not of ztcl-guest" }
    if {$v ne $version} { die "the manifest is of the version $v, not of $version" }
    return $n
}

proc run {args} {
    puts "\$ [join $args]"
    if {[catch {exec {*}$args >@ stdout 2>@ stderr} err]} { die "failed: [lindex $args 0] [lindex $args 1]" }
}

proc gh {args} {
    if {[catch {exec gh {*}$args} out]} { die "gh [lrange $args 0 1] failed: $out" }
    return [string trim $out]
}
proc onMain {repo c} { expr {[gh api repos/$repo/compare/$c...main --jq .status] in {identical ahead}} }
# With tags/ before the name, a branch of the same name does not count.
proc tagCommit {repo tag} {
    set c [string trim [exec gh api repos/$repo/commits/tags/$tag --jq .sha]]
    if {![regexp {^[0-9a-f]{40}$} $c]} { error "no commit: $c" }
    return $c
}

# Each file of the folder DL but the signatures must have a build
# attestation of the workflow WORKFLOW for the tag at COMMIT.
proc attested {dl repo tag commit workflow} {
    foreach f [lsort [glob -directory $dl -tails *]] {
        if {[string match *.sig $f]} continue
        if {[catch {exec gh attestation verify $dl/$f -R $repo \
                --signer-workflow $repo/.github/workflows/$workflow \
                --source-ref refs/tags/$tag --source-digest $commit \
                --deny-self-hosted-runners 2>@1} out]} {
            die "$f has no build attestation of $workflow at $commit: [string trim $out]"
        }
    }
    puts "each file of $tag was built by $workflow at $commit"
}

# Each name in SHA256SUMS must be a file of this version, so the signature
# of one release fits no other one. The processor or the system stands right
# behind the version: a file of 1.0.0-beta.29 is no file of 1.0.0.
proc fitsVersion {name version} {
    set v [string map {. {\.}} $version]
    set target {(aarch64|x86_64)-(linux|macos|windows)(-gnu|-musl)?}
    regexp "^((lib)?ztcl(8\\.6)?-$v-($target|wasm)(\\.symbols)?\\.(tar\\.gz|zip)|ztcl-runtime-$v-(((sdk|speech)-)?$target|docs)\\.gz|ztcl-runtimes-$v\\.json)\$" $name
}
proc namesFit {dl version} {
    set ch [open $dl/SHA256SUMS]
    set text [string trim [read $ch]]
    close $ch
    foreach line [split $text \n] {
        set name [string range $line 66 end]
        if {![fitsVersion $name $version]} { die "SHA256SUMS names $name, which is no file of ztcl $version" }
    }
}

# The draft can change after the download. GitHub gives the sha256 of each
# file of a release, so the tools compare the names and the digests of the
# draft with the files that they checked. The tag can move too, and then
# the source archives of the release and `go get` take another commit
# while each file stays the same, so the tools read the tag again each
# time.
proc sha256 {f} {
    foreach cmd {{sha256sum} {shasum -a 256}} {
        if {![catch {exec {*}$cmd < $f} out]} { return [lindex $out 0] }
    }
    die "no sha256sum or shasum for $f"
}
proc filesOf {dir {pattern *}} {
    lsort [lmap f [glob -nocomplain -directory $dir -tails $pattern] {string cat $f " sha256:" [sha256 $dir/$f]}]
}
# An error goes to the caller, which may have to make a draft again: no `gh`
# of this file here, as it ends the tool.
proc assetsOf {repo tag} {
    lsort [split [exec gh release view $tag -R $repo --json assets --jq {.assets[] | "\(.name) \(.digest)"}] \n]
}
# 1 when the release has the files WANT, and no others but those with a
# name in IGNORE, and the tag is at COMMIT. No answer of GitHub gives 0.
proc sameDraft {repo tag commit want when {ignore {}}} {
    if {[catch {
        set have [lmap l [assetsOf $repo $tag] {if {[lindex $l 0] in $ignore} continue; set l}]
        set now [tagCommit $repo $tag]
    } err]} {
        puts stderr "release: $when, GitHub did not say what is in the release: $err"
        return 0
    }
    if {$now ne $commit} {
        puts stderr "release: $when, the tag $tag is at $now, and the files are from $commit"
        return 0
    }
    if {$have eq $want} { return 1 }
    foreach l $have { if {$l ni $want} { puts stderr "release: $when, the release has $l" } }
    foreach l $want { if {$l ni $have} { puts stderr "release: $when, the release lacks $l" } }
    return 0
}
