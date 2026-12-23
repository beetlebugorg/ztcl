# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The store of finished builds: the programs of zig-out/bin that Main
# check builds for each commit of main, as an artifact of its run. The
# name of the artifact has the platform and the hash of the build inputs
# (dev::check::inputsHash), so a commit that changes no build input, such
# as a change of a page or of a Tcl tool, has the build of its parent.
# `./dev store fetch` puts the build of HEAD into zig-out/bin of a new
# worktree in place of a compile.

namespace eval dev::store {}

dev::command store {
    The store of finished builds of main, by the hash of the build inputs.
}

# The platform of this host in the name of an artifact: linux-x86_64,
# macos-aarch64, windows-x86_64.
proc dev::store::platform {} {
    set os [string tolower [lindex $::tcl_platform(os) 0]]
    if {$os eq "darwin"} { set os macos }
    set cpu [string tolower $::tcl_platform(machine)]
    if {$cpu in {amd64 x86_64 intel64}} { set cpu x86_64 }
    if {$cpu in {arm64 aarch64}} { set cpu aarch64 }
    return $os-$cpu
}

# The name of the artifact of the build of HEAD for PLATFORM.
proc dev::store::name {{platform ""}} {
    if {$platform eq ""} { set platform [platform] }
    return ztcl-build-$platform-[dev::check::inputsHash]
}

# OWNER/REPO of origin.
proc dev::store::slug {} {
    set url [dev::git remote get-url origin]
    if {![regexp {github\.com[:/]+([^/]+/[^/]+)/?$} $url -> slug]} {
        dev::fail "store: origin is no repository of GitHub: $url"
    }
    return [regsub {\.git$} $slug ""]
}

# The run of the build to take, from the lines "RUN BRANCH HEADREPO REPO
# EXPIRED" of the artifacts with the name, newest first: only a run on
# main of the repository itself, so a pull request from a fork never
# gives its program. "" when there is none.
proc dev::store::pick {lines} {
    foreach line [split $lines \n] {
        lassign $line run branch head repo expired
        if {$run eq "" || $expired ne "false" || $branch ne "main" || $head ne $repo} continue
        return $run
    }
    return ""
}

dev::sub store key {
    Print the name of the artifact of the build of HEAD: the platform and
    the hash of the build inputs. Main check uploads its build with this
    name.
} {
    -platform "" "the platform, such as linux-x86_64 (default: this host)"
} {
    puts [dev::store::name $platform]
}

dev::sub store fetch {
    Put the build of HEAD from the store into zig-out/bin: the programs
    that Main check built for a commit of main with the same build
    inputs. Fails when the store has no such build; then build with
    `zig build`. It needs gh. The build is the one of HEAD: a change of
    src/ that is not committed is not in it.
} {
    -dir "zig-out/bin" "the folder of the programs"
} {
    set name [dev::store::name]
    set slug [dev::store::slug]
    set t0 [clock milliseconds]
    set jq {.artifacts[] | "\(.workflow_run.id) \(.workflow_run.head_branch) \(.workflow_run.head_repository_id) \(.workflow_run.repository_id) \(.expired)"}
    if {[catch {exec gh api "repos/$slug/actions/artifacts?name=$name&per_page=30" --jq $jq} lines]} {
        dev::fail "store: gh: $lines"
    }
    set run [dev::store::pick $lines]
    if {$run eq ""} { dev::fail "store: no build $name: build with zig build" }
    # gh run download stops at a file that is there: load into a new
    # folder, then move each file.
    set dir [dev::path $dir]
    set tmp $dir.store-[pid]
    file delete -force $tmp
    file mkdir $tmp $dir
    if {[catch {exec gh run download $run -R $slug -n $name -D $tmp 2>@1} err]} {
        file delete -force $tmp
        dev::fail "store: download of $name: $err"
    }
    foreach f [glob -nocomplain -directory $tmp *] {
        file delete -force [file join $dir [file tail $f]]
        file rename $f [file join $dir [file tail $f]]
    }
    file delete -force $tmp
    if {$::tcl_platform(platform) eq "unix"} {
        foreach f [glob -nocomplain -directory $dir -types f *] { file attributes $f -permissions u+x }
    }
    puts "store: $name in $dir ([expr {([clock milliseconds] - $t0) / 1000.0}] s)"
}
