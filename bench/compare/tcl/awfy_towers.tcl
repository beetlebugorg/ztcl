# Are We Fast Yet: Towers. Moves 13 disks between three piles by the
# rules of the towers of Hanoi. A pile is a list of disk sizes with the
# top at the end. The result is the count of moves, 8191 for each run.
# A port of Towers of the Are We Fast Yet suite (Marr, Daloze, and Mössenböck, DLS 2016).
# License: MIT, see licenses/awfy-MIT.txt.
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

set iterations [expr {$argc > 0 ? [lindex $argv 0] : 300}]

proc pushDisk {disk pile} {
    global piles
    set top [lindex $piles($pile) end]
    if {$top ne {} && $disk >= $top} {
        error "Cannot put a big disk on a smaller one"
    }
    lappend piles($pile) $disk
}

proc popDiskFrom {pile} {
    global piles
    set top [lindex $piles($pile) end]
    if {$top eq {}} {
        error "Attempting to remove a disk from an empty pile"
    }
    set piles($pile) [lrange $piles($pile) 0 end-1]
    return $top
}

proc moveTopDisk {fromPile toPile} {
    global movesDone
    pushDisk [popDiskFrom $fromPile] $toPile
    incr movesDone
}

proc buildTowerAt {pile disks} {
    for {set i $disks} {$i >= 0} {incr i -1} {
        pushDisk $i $pile
    }
}

proc moveDisks {disks fromPile toPile} {
    if {$disks == 1} {
        moveTopDisk $fromPile $toPile
    } else {
        set otherPile [expr {(3 - $fromPile) - $toPile}]
        moveDisks [expr {$disks - 1}] $fromPile $otherPile
        moveTopDisk $fromPile $toPile
        moveDisks [expr {$disks - 1}] $otherPile $toPile
    }
}

proc benchmark {} {
    global piles movesDone
    array set piles {0 {} 1 {} 2 {}}
    buildTowerAt 0 13
    set movesDone 0
    moveDisks 13 0 1
    return $movesDone
}

for {set i 0} {$i < $iterations} {incr i} {
    set result [benchmark]
    if {$result != 8191} { error "Towers: wrong result $result" }
}
puts "Towers $result ok"
