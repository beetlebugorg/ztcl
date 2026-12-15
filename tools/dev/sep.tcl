# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# ./dev sep: the separation of the work in flight, as air traffic control
# keeps planes apart. Two branches that change the same code are close;
# the lander takes them one at a time, so close branches mean rebases,
# conflicts, and skips. The tool gives the distance of each pair of live
# branches, the pairs closer than a minimum, and an order to land them.
#
# The footprint of a branch is the set of the items that its diff from
# the merge base changes. An item is FILE:NAME, where NAME is the
# function, proc, or test of the hunk header of git; a hunk with no name
# is FILE:?. Each item has a weight 1 + log2(1 + H), where H is the
# number of other live branches that change the same file: a hot file,
# such as src/vm.zig, counts more.
#
# The distance of two branches A and B, from 0 (the same code) to 1 (no
# code in common):
#
#   shared = sum of w over the items in A and B
#          + 0.125 * sum of w over the other items of A and of B in a
#            file that the other branch also changes (0.25 on the mean)
#   d(A,B) = 1 - shared / min(W(A), W(B))
#
# where W is the sum of the weights of a footprint. The smaller branch
# decides, because a small change inside a big one conflicts as surely as
# two big ones. Two branches closer than the minimum (-min, 0.5) are a
# loss of separation: one waits for the other, or one owner takes both.
#
#   ./dev sep                 the live branches land/* and wip/* of origin
#   ./dev sep -refs {A B}     the given refs
#   ./dev sep -json           the footprints, the distances, and the order
#   ./dev sep order           an order to land them: the branch with the
#                             most conflicts goes last
namespace eval dev::sep {}

# The name of the item of a hunk header: the function, proc, or test.
proc dev::sep::itemName {ctx} {
    if {[regexp {\m(?:fn|proc)\s+([A-Za-z_][\w:.]*)} $ctx -> n]} { return $n }
    if {[regexp {\mtest\s+"([^"]*)"} $ctx -> n]} { return "test $n" }
    if {[regexp {\m(?:const|var)\s+([A-Za-z_]\w*)\s*=} $ctx -> n]} { return $n }
    if {[regexp {^\s*(dev::sub\s+\S+\s+\S+)} $ctx -> n]} { return $n }
    return ?
}

# The items of the diff of a ref from its merge base with BASE, as a dict
# item -> 1.
proc dev::sep::footprint {dir base ref} {
    set mb [string trim [exec git -C $dir merge-base $base $ref]]
    set items {}
    set file ""
    foreach l [split [exec git -C $dir diff -U0 --no-color $mb $ref] \n] {
        if {[regexp {^\+\+\+ (?:b/)?(.*)$} $l -> f]} {
            set file [expr {$f eq "/dev/null" ? "" : $f}]
        } elseif {[regexp {^--- (?:a/)?(.*)$} $l -> f] && $f ne "/dev/null"} {
            set file $f
        } elseif {$file ne "" && [regexp {^@@ [^@]* @@ ?(.*)$} $l -> ctx]} {
            dict set items "$file:[itemName $ctx]" 1
        }
    }
    return $items
}

proc dev::sep::fileOf {item} { return [string range $item 0 [expr {[string last : $item] - 1}]] }

# The weight of each file: 1 + log2(1 + the other branches of the file).
proc dev::sep::weights {prints} {
    set count {}
    dict for {ref items} $prints {
        set seen {}
        foreach it [dict keys $items] { dict set seen [fileOf $it] 1 }
        foreach f [dict keys $seen] { dict incr count $f }
    }
    set w {}
    dict for {f n} $count { dict set w $f [expr {1.0 + log(double($n))/log(2.0)}] }
    return $w
}

proc dev::sep::total {items w} {
    set s 0.0
    foreach it [dict keys $items] { set s [expr {$s + [dict get $w [fileOf $it]]}] }
    return $s
}

# The distance of two footprints, and the shared items, as {d shared}.
proc dev::sep::distance {a b w} {
    set wa [total $a $w]; set wb [total $b $w]
    if {$wa == 0 || $wb == 0} { return [list 1.0 {}] }
    set shared 0.0; set names {}
    set filesB {}
    foreach it [dict keys $b] { dict set filesB [fileOf $it] 1 }
    set filesA {}
    foreach it [dict keys $a] { dict set filesA [fileOf $it] 1 }
    foreach it [dict keys $a] {
        set f [fileOf $it]
        if {[dict exists $b $it]} {
            set shared [expr {$shared + [dict get $w $f]}]
            lappend names $it
        } elseif {[dict exists $filesB $f]} {
            set shared [expr {$shared + 0.125 * [dict get $w $f]}]
        }
    }
    foreach it [dict keys $b] {
        set f [fileOf $it]
        if {![dict exists $a $it] && [dict exists $filesA $f]} {
            set shared [expr {$shared + 0.125 * [dict get $w $f]}]
        }
    }
    set d [expr {1.0 - $shared / min($wa, $wb)}]
    if {$d < 0} { set d 0.0 }
    return [list [format %.2f $d] $names]
}

# The live refs of origin: land/* and wip/*.
proc dev::sep::liveRefs {dir} {
    set out {}
    foreach l [split [exec git -C $dir for-each-ref --format=%(refname:short) refs/remotes/origin/land refs/remotes/origin/wip] \n] {
        if {$l ne ""} { lappend out $l }
    }
    return $out
}

# The footprints, the weights, and the pairs, as a dict.
proc dev::sep::measure {dir base refs} {
    set prints {}
    foreach r $refs {
        if {[catch {footprint $dir $base $r} items]} { continue }
        if {[dict size $items]} { dict set prints $r $items }
    }
    set w [weights $prints]
    set pairs {}
    set rs [dict keys $prints]
    for {set i 0} {$i < [llength $rs]} {incr i} {
        for {set j [expr {$i + 1}]} {$j < [llength $rs]} {incr j} {
            set a [lindex $rs $i]; set b [lindex $rs $j]
            lassign [distance [dict get $prints $a] [dict get $prints $b] $w] d names
            lappend pairs [list $a $b $d $names]
        }
    }
    return [dict create prints $prints weights $w pairs [lsort -real -index 2 $pairs]]
}

# An order to land: the branch with the least closeness to the others
# first, so that a branch that many others touch lands last and its
# rebase sees the others.
proc dev::sep::order {m min} {
    set close {}
    foreach r [dict keys [dict get $m prints]] { dict set close $r 0.0 }
    foreach p [dict get $m pairs] {
        lassign $p a b d
        if {$d < $min} {
            dict set close $a [expr {[dict get $close $a] + (1.0 - $d)}]
            dict set close $b [expr {[dict get $close $b] + (1.0 - $d)}]
        }
    }
    set list {}
    dict for {r c} $close { lappend list [list $r $c] }
    set out {}
    foreach e [lsort -real -index 1 [lsort -index 0 $list]] { lappend out [lindex $e 0] }
    return $out
}

proc dev::sep::json {m min} {
    set q {s {return "\"[string map {\\ \\\\ \" \\\" \n \\n} $s]\""}}
    set parts {}
    dict for {r items} [dict get $m prints] {
        set its {}
        foreach it [dict keys $items] { lappend its [apply $q $it] }
        lappend parts "[apply $q $r]: \[[join $its ,]\]"
    }
    set pairs {}
    foreach p [dict get $m pairs] {
        lassign $p a b d names
        set ns {}
        foreach n $names { lappend ns [apply $q $n] }
        lappend pairs "{\"a\": [apply $q $a], \"b\": [apply $q $b], \"d\": $d, \"lost\": [expr {$d < $min ? "true" : "false"}], \"shared\": \[[join $ns ,]\]}"
    }
    set ord {}
    foreach r [order $m $min] { lappend ord [apply $q $r] }
    return "{\"min\": $min, \"footprints\": {[join $parts ,]}, \"pairs\": \[[join $pairs ,]\], \"order\": \[[join $ord ,]\]}"
}

dev::sub sep "" {
    The distance of each pair of live branches (land/* and wip/* of
    origin) by the code that they change, and each pair closer than the
    minimum: a loss of separation. Exit code 1 when there is one.
} {
    -refs "" "the refs to measure, in place of the live branches"
    -base origin/main "the base of each branch"
    -min 0.5 "the separation minimum, from 0 to 1"
    -json flag "print the footprints, the pairs, and the order as JSON"
} {
    set dir [pwd]
    set refs [expr {$refs ne "" ? $refs : [dev::sep::liveRefs $dir]}]
    set m [dev::sep::measure $dir $base $refs]
    if {$json} { puts [dev::sep::json $m $min]; return }
    set lost 0
    foreach p [dict get $m pairs] {
        lassign $p a b d names
        if {$d >= $min} { continue }
        incr lost
        set show [lrange $names 0 2]
        if {[llength $names] > 3} { lappend show "+[expr {[llength $names] - 3}]" }
        puts "sep: $d $a $b ([join $show {, }])"
    }
    puts "sep: [dict size [dict get $m prints]] branches, $lost below $min"
    if {$lost} { exit 1 }
}

dev::sub sep order {
    An order to land the live branches: the branch closest to the others
    goes last, so its rebase sees them.
} {
    -refs "" "the refs to order, in place of the live branches"
    -base origin/main "the base of each branch"
    -min 0.5 "the separation minimum, from 0 to 1"
} {
    set dir [pwd]
    set refs [expr {$refs ne "" ? $refs : [dev::sep::liveRefs $dir]}]
    foreach r [dev::sep::order [dev::sep::measure $dir $base $refs] $min] { puts $r }
}
