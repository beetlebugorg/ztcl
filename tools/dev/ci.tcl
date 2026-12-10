# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# ./dev ci: the steps of CI around ./dev check (docs/dev/dev-tool.md).
#
#   ./dev ci ztk         downloads the ztk of the newest release to .dev/ztk
#   ./dev ci history     gets the records of the past runs from the branch
#                        dev-runs, so the graphs and sparklines have history
#   ./dev ci publish     draws the report of the newest run, adds it to the
#                        summary of the job, and pushes it to dev-runs
#
# The branch dev-runs has no common history with main. It holds one commit:
# runs/ID/ for each kept run (the report of ./dev report and the records),
# and runs/index.tsv. Each publish makes the commit again with the new run
# and the runs of the newest 30 builds (one build is one run of the
# workflow), and pushes it with --force-with-lease, so the branch does not
# grow. The pictures of a summary are raw URLs of
# the branch, and the panel of the site reads the runs from there too.

dev::command ci "The steps of CI: get ztk, get the history, publish a run."

namespace eval dev::ci {
    variable raw https://raw.githubusercontent.com
}

dev::sub ci ztk {
    Download the ztk of the newest release to .dev/ztk/ztk, with gh.
} {
    -repo beetlebugorg/ztk "the repository of ztk"
} {
    set dir [dev::path .dev ztk]
    file delete -force $dir
    file mkdir $dir
    set arch [expr {$::tcl_platform(machine) in {aarch64 arm64} ? "aarch64" : "x86_64"}]
    set os [expr {$::tcl_platform(os) eq "Darwin" ? "macos" : "linux-musl"}]
    exec gh release download -R $repo -p "ztk-*-$arch-$os.tar.gz" -D $dir >@stdout 2>@stderr
    set tar [lindex [glob $dir/*.tar.gz] 0]
    exec tar -xzf $tar -C $dir
    set ztk [lindex [glob $dir/*/ztk $dir/ztk] 0]
    if {$ztk ne "$dir/ztk"} {file rename $ztk $dir/ztk}
    puts "ci: [exec $dir/ztk --version]"
}

# Clones the branch dev-runs into .dev/dev-runs, or makes it empty.
proc dev::ci::branch {repo branch} {
    set dir [dev::path .dev dev-runs]
    file delete -force $dir
    set url https://github.com/$repo.git
    # A folder is a local repository, for a test of the publish.
    if {[file isdirectory $repo]} {
        set url $repo
    } elseif {[info exists ::env(GITHUB_TOKEN)]} {
        set url https://x-access-token:$::env(GITHUB_TOKEN)@github.com/$repo.git
    }
    if {[catch {exec git clone -q --depth 1 --branch $branch $url $dir 2>@1}]} {
        exec git init -q $dir
        exec git -C $dir remote add origin $url
        exec git -C $dir checkout -q --orphan $branch
    }
    return $dir
}

dev::sub ci history {
    Get the records of the past runs from the branch dev-runs into
    .dev/runs, so the graphs of a report have history.
} {
    -repo   beetlebugorg/ztcl "the repository"
    -branch dev-runs          "the branch of the runs"
} {
    set dir [dev::ci::branch $repo $branch]
    set n 0
    foreach f [glob -nocomplain $dir/runs/*/run/events.tsv] {
        set id [file tail [file dirname [file dirname $f]]]
        file mkdir [dev::path .dev runs $id]
        file copy -force $f [dev::path .dev runs $id events.tsv]
        incr n
    }
    puts "ci: $n past runs"
}

dev::sub ci publish {
    Draw the report of the newest run, add its summary to the summary of
    the job, and push it to the branch dev-runs.
} {
    -repo   beetlebugorg/ztcl "the repository"
    -branch dev-runs          "the branch of the runs"
    -keep   30                "the count of builds that the branch keeps"
    -label  ""                "a label of the run, such as the area of the job"
    -ztk    ""                "the ztk program (default: .dev/ztk/ztk, then the PATH)"
} {
    set id [string trim [dev::read [dev::path .dev runs latest]]]
    if {$ztk eq "" && [file executable [dev::path .dev ztk ztk]]} {set ztk [dev::path .dev ztk ztk]}
    set base "$::dev::ci::raw/$repo/$branch/runs/$id"
    set out [dev::path .dev report]
    exec [info nameofexecutable] [dev::path tools dev.tcl] report -run $id -out $out -base $base -ztk $ztk >@stdout 2>@stderr
    if {[info exists ::env(GITHUB_STEP_SUMMARY)]} {
        dev::write $::env(GITHUB_STEP_SUMMARY) [dev::read $out/summary.md] -append
    }
    set sha [expr {[info exists ::env(GITHUB_SHA)] ? $::env(GITHUB_SHA) : [dev::git rev-parse HEAD]}]
    set ref [expr {[info exists ::env(GITHUB_REF_NAME)] ? $::env(GITHUB_REF_NAME) : [dev::git rev-parse --abbrev-ref HEAD]}]
    set build [expr {[info exists ::env(GITHUB_RUN_ID)] ? $::env(GITHUB_RUN_ID) : $id}]
    set done [lindex [lsearch -inline -index 1 [dev::events::read $id] done] 3]
    set line [join [list $id $build $sha $ref $label {*}$done] \t]
    # Two jobs can publish at the same time: the push takes the commit
    # that this job read as its lease, and a refused push starts again.
    for {set try 1} {$try <= 5} {incr try} {
        set dir [dev::ci::branch $repo $branch]
        set lease [expr {[catch {exec git -C $dir rev-parse HEAD} h] ? "" : $h}]
        dev::ci::add $dir $id $out $line $keep
        set git [list git -C $dir -c user.name=ztcl-ci -c user.email=ztcl-ci@users.noreply.github.com]
        exec {*}$git checkout -q --orphan publish
        exec {*}$git add -A
        exec {*}$git commit -q -m "The runs of the dev tool, newest $id"
        if {![catch {exec {*}$git push -q --force-with-lease=$branch:$lease origin publish:$branch 2>@1} msg]} {
            puts "ci: published $id to $branch"
            return
        }
        puts "ci: push $try refused: $msg"
        after [expr {1000 * $try}]
    }
    dev::fail "the push to $branch failed"
}

# Adds the report of run `id` to the clone of dev-runs, with its line in
# runs/index.tsv, and removes the runs of the builds after the newest
# `keep` builds. A build is one run of the workflow, with a job for each
# area.
proc dev::ci::add {dir id out line keep} {
    file mkdir $dir/runs
    file delete -force $dir/runs/$id
    file copy $out $dir/runs/$id
    set lines [list $line]
    if {[file exists $dir/runs/index.tsv]} {
        foreach l [split [string trim [dev::read $dir/runs/index.tsv]] \n] {
            if {$l ne "" && [lindex [split $l \t] 0] ne $id} {lappend lines $l}
        }
    }
    set lines [lsort -decreasing -index 0 [lmap l $lines {split $l \t}]]
    set builds {}
    foreach l $lines {
        if {[lindex $l 1] ni $builds} {lappend builds [lindex $l 1]}
    }
    set kept [lrange $builds 0 [expr {$keep - 1}]]
    set out {}
    foreach l $lines {
        if {[lindex $l 1] in $kept} {
            lappend out [join $l \t]
        } else {
            file delete -force $dir/runs/[lindex $l 0]
        }
    }
    dev::write $dir/runs/index.tsv [join $out \n]\n
}
