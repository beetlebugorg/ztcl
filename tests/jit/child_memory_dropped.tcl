# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# jit-diff-flags: --allow interp --gc on
#
# A child makes 12 MB and drops all of it, and then gets a limit of 8 MB
# (ztcl#2630, the case of danslaughter2). It holds next to nothing, so its
# next script must run. Before the fix that script stopped at its start: the
# dropped values still counted, as no collection had run since the drop.
#
# The collector takes each word that looks like an address for one, so by
# chance a child can still keep its old values, and so can the next child in
# the same memory. The script thus makes 6 children of a kind, each with
# another size, and one that runs on is enough: before the fix none did. The
# original Tcl has no memory limit, so the expected output is written by hand.

set scripts {
    "an array dropped"  {for {set i 0} {$i < $n} {incr i 1000} { set l($i) [string repeat x 1000000] }; array unset l}
    "a string dropped"  {set s {}; for {set i 0} {$i < $n} {incr i} { append s [string repeat x 1000] }; unset s}
    "a list dropped"    {set l {}; for {set i 0} {$i < $n} {incr i} { lappend l [string repeat x 1000] }; unset l}
    "a dict dropped"    {set d {}; for {set i 0} {$i < $n} {incr i} { dict set d $i [string repeat x 1000] }; unset d}
    "nothing dropped"   {set a 1}
}
foreach {name script} $scripts {
    set ran 0
    foreach n {10000 11000 12000 13000 14000 15000} {
        set i [interp create -safe]
        interp limit $i memory -value 64000000
        $i eval "set n $n; $script"
        interp limit $i memory -value 8000000
        if {![catch {$i eval {set b 2}}]} { incr ran }
        interp delete $i
    }
    puts "$name: [expr {$ran ? "the next script ran" : "no child ran on"}]"
}
# What a child still holds counts: this one must stop.
set i [interp create -safe]
interp limit $i memory -value 64000000
$i eval {set s [string repeat x 12000000]; set n 0}
interp limit $i memory -value 8000000
puts "a string held: [catch {$i eval {incr n}} m] $m"
interp delete $i
