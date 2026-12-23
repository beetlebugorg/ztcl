# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The settings of the lander on one host (ztcl#2408). They are not in git:
# the file $DEV_LANDER, else ~/.config/ztcl-dev/lander.tcl, holds a dict:
#
#   work    the folder of the worktrees, the locks, the freeze files, and
#           the skip records (default .dev/lander of this tree)
#   events  the events log: one line "HH:MM KIND REPO ..." for each start,
#           land, skip, and gate (default WORK/lander-events.log)
#   next    the name of the next release, for the comment on an issue:
#           one name for all repositories, or a dict repo -> name
#           (default "the next release")
#   repos   name -> checkout: the repositories that the lander serves
#           (default: this tree as "ztcl")
#   ignore  a list of {REPO BRANCH}: branches that never land
#   identity
#           "NAME <EMAIL>": the author and the committer of each commit that
#           lands (default "": no check)
#   agents  the start of the names of the GitHub Apps of the agents, such as
#           "beetlebug-". The author of a commit can be such an agent too,
#           with the owner as the co-author (default "": no agent)
#   signatures
#           "soft": warn of each commit of a branch that GitHub does not
#           call signed by an agent (tools/dev/lander/signatures.tcl);
#           the branch lands all the same (default "": no check)
#   committer
#           the account on GitHub of the committer of each commit of an
#           agent, the owner; with signatures soft, another committer
#           gives a warning (default "": no check of the committer)
#
# A missing key takes its default. dev::lander::setting NAME gives a value.

namespace eval dev::lander {
    variable settings {}
    variable settingsTime ""
}

proc dev::lander::settingsFile {} {
    global env
    if {[info exists env(DEV_LANDER)] && $env(DEV_LANDER) ne ""} { return $env(DEV_LANDER) }
    if {[info exists env(HOME)]} { return [file join $env(HOME) .config ztcl-dev lander.tcl] }
    return ""
}

proc dev::lander::loadSettings {} {
    variable settings
    variable settingsTime
    set work [file join [dev::path] .dev lander]
    set s [dict create work $work events "" next "the next release" \
        repos [dict create ztcl [dev::path]] ignore {} identity "" agents "" signatures "" committer ""]
    set f [settingsFile]
    set settingsTime ""
    if {$f ne "" && [file exists $f]} {
        set settingsTime [file mtime $f]
        set got [string trim [dev::read $f]]
        if {[catch {dict size $got}]} { dev::fail "lander: $f is not a dict" }
        set s [dict merge $s $got]
    }
    if {[dict get $s events] eq ""} {
        dict set s events [file join [dict get $s work] lander-events.log]
    }
    set settings $s
    file mkdir [dict get $s work]
    return $s
}

# A setting. A change of the settings file takes effect at the next
# read, so a lander that runs for days sees a new `next` at once.
proc dev::lander::setting {name} {
    variable settings
    variable settingsTime
    if {$settings eq ""} {
        loadSettings
    } else {
        set f [settingsFile]
        set t [expr {$f ne "" && [file exists $f] ? [file mtime $f] : ""}]
        if {$t ne $settingsTime} { loadSettings }
    }
    dict get $settings $name
}

# The checkout of a repository that the lander serves.
proc dev::lander::checkout {repo} {
    set repos [setting repos]
    if {![dict exists $repos $repo]} {
        dev::fail "lander: no repository $repo in the settings ([join [dict keys $repos] {, }])"
    }
    file normalize [dict get $repos $repo]
}

# The OWNER/NAME of a checkout on GitHub, from the URL of origin.
proc dev::lander::slug {repo} {
    set url [exec git -C [checkout $repo] remote get-url origin]
    if {![regexp {github\.com[:/]([^/]+/[^/.]+?)(\.git)?/?$} $url -> s]} {
        dev::fail "lander: origin of $repo is not on GitHub: $url"
    }
    return $s
}

# Adds a line to the events log: "HH:MM KIND REPO TEXT".
proc dev::lander::event {kind repo text} {
    set line [string trimright "[clock format [clock seconds] -format %H:%M] $kind $repo $text"]
    dev::write [setting events] $line\n a
    puts $line
}

# A file of the work folder.
proc dev::lander::workFile {args} {
    file join [setting work] {*}$args
}

# The name of the next release of a repository: the key `next` is one
# name, or a dict repo -> name with "the next release" for a missing repo.
# A name that is already a tag of the repository is a release that went
# out: a name that ends in a number goes up to one past the highest tag
# with the same start, and another name gives "the next release". So the
# comment on an issue never names a release that does not have the change.
proc dev::lander::nextOf {repo} {
    set n [setting next]
    if {[llength $n] > 1 && [llength $n] % 2 == 0} {
        if {![dict exists $n $repo]} { return "the next release" }
        set n [dict get $n $repo]
    }
    if {[catch {checkout $repo} dir]} { return $n }
    set c [dict create dir $dir]
    # The tags of origin, not of the checkout: a fetch of main does not
    # bring a new tag, so the checkout can miss the tag of a release.
    if {![regexp {^(.*?)(\d+)$} $n -> head num]} {
        if {[git $c ls-remote --tags origin refs/tags/$n] ne ""} { return "the next release" }
        return $n
    }
    # The highest tag HEAD<number>: a release number with no tag below it
    # (a skipped release) does not stop the count.
    foreach line [split [git $c ls-remote --tags origin refs/tags/$head*] \n] {
        if {[regexp "refs/tags/[string map {. \.} $head](\\d+)\$" $line -> t] && $t >= $num} {
            set num [expr {$t + 1}]
        }
    }
    return $head$num
}
