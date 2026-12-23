# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Checks the commit of a release tag before the release workflow builds it.
# tools/release/tag.tcl makes that commit on top of main: its one parent is
# a commit of main (on its first-parent line), and it adds the files of tools/release/bindings.tcl and changes
# no other file. A tag made another way, such as on a release branch,
# fails here, and the release builds nothing.
#
#   tclsh tools/release/check-tag.tcl TAG ?MAIN?
#
# MAIN is the ref of main, origin/main by default. The checkout must have
# the history of the tag and of main (fetch-depth 0).
# Exit status: 0 for a good tag, 1 for a bad one, 2 for a wrong call.

if {[llength $argv] < 1 || [llength $argv] > 2} {
    puts stderr "usage: tclsh tools/release/check-tag.tcl TAG ?MAIN?"
    exit 2
}
lassign $argv tag main
if {$main eq ""} { set main origin/main }
cd [file dirname [file dirname [file dirname [file normalize [info script]]]]]
source tools/release/bindings.tcl

proc bad {msg} {
    puts stderr "check-tag: $msg"
    exit 1
}
proc git {args} {
    if {[catch {exec git {*}$args} out]} { bad "git [lindex $args 0] failed: $out" }
    return [string trim $out]
}

set commit [git rev-parse --verify $tag^{commit}]
set parents [lrange [git rev-list --parents -n 1 $commit] 1 end]
if {[llength $parents] != 1} { bad "the commit $commit of $tag has [llength $parents] parents, and the commit of tools/release/tag.tcl has one" }
set parent [lindex $parents 0]
# On the first-parent line of main: a commit in the middle of a branch that
# landed as a merge is an ancestor of main, and was never main itself.
if {$parent ni [split [git rev-list --first-parent $main] \n]} {
    bad "the parent $parent of the commit of $tag is not on $main: make the tag from main with tools/release/tag.tcl"
}
set want [lsort [lmap f [releaseBindings] {list A $f}]]
set have [lsort [lmap l [split [git diff-tree -r --no-renames --name-status $parent $commit] \n] {split $l \t}]]
if {$have ne $want} {
    bad "the commit $commit of $tag changes [join [lmap e $have {join $e " "}] {, }]; the commit of tools/release/tag.tcl adds only [join [releaseBindings] {, }]"
}
puts "check-tag: $tag is $commit: its parent $parent is on $main, and it adds only the generated files"
