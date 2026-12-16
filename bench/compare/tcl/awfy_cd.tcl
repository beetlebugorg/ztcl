# Are We Fast Yet: CD. The collision detector of aircraft over 200
# frames: each frame puts the motion of each aircraft into the voxels of
# a grid, and tests each pair of motions in a voxel for an intersection.
# The red-black tree is a TclOO class with its nodes in arrays, and a
# vector is a Tcl list of numbers. The collision detector and the
# simulator are TclOO classes. The result is the count of collisions:
# 4305 for 100 aircraft.
# A port of CD of the Are We Fast Yet suite (Marr, Daloze, and Mössenböck, DLS 2016).
# License: MIT, see licenses/awfy-MIT.txt.
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

set iterations [expr {$argc > 0 ? [lindex $argv 0] : 1}]
set numAircraft [expr {$argc > 1 ? [lindex $argv 1] : 100}]

# Vectors: {x y} and {x y z}.
proc v2plus {a b} {
    lassign $a ax ay
    lassign $b bx by
    list [expr {$ax + $bx}] [expr {$ay + $by}]
}
proc v2minus {a b} {
    lassign $a ax ay
    lassign $b bx by
    list [expr {$ax - $bx}] [expr {$ay - $by}]
}
proc compareNumbers {a b} {
    if {$a == $b} { return 0 }
    if {$a < $b} { return -1 }
    return 1
}
proc compareVector2D {a b} {
    set result [compareNumbers [lindex $a 0] [lindex $b 0]]
    if {$result} { return $result }
    return [compareNumbers [lindex $a 1] [lindex $b 1]]
}
proc compareCallSign {a b} {
    expr {$a == $b ? 0 : $a < $b ? -1 : 1}
}
proc v3plus {a b} {
    lassign $a ax ay az
    lassign $b bx by bz
    list [expr {$ax + $bx}] [expr {$ay + $by}] [expr {$az + $bz}]
}
proc v3minus {a b} {
    lassign $a ax ay az
    lassign $b bx by bz
    list [expr {$ax - $bx}] [expr {$ay - $by}] [expr {$az - $bz}]
}
proc v3dot {a b} {
    lassign $a ax ay az
    lassign $b bx by bz
    expr {$ax * $bx + $ay * $by + $az * $bz}
}
proc v3squaredMagnitude {a} { v3dot $a $a }
proc v3magnitude {a} { expr {sqrt([v3squaredMagnitude $a])} }
proc v3times {a amount} {
    lassign $a ax ay az
    list [expr {$ax * $amount}] [expr {$ay * $amount}] [expr {$az * $amount}]
}

# A red-black tree. A node is an integer, and 0 is no node. The fields of
# the nodes are arrays of the object. `put` gives the old value, or {}
# for a new key.
oo::class create RedBlackTree {
    variable root next cmp key value left right parent color
    constructor {compare} {
        set root 0
        set next 0
        set cmp $compare
        array set key {}
        array set value {}
        array set left {}
        array set right {}
        array set parent {}
        array set color {}
    }
    method treeMinimum {x} {
        while {$left($x) != 0} { set x $left($x) }
        return $x
    }
    method successor {x} {
        if {$right($x) != 0} { return [my treeMinimum $right($x)] }
        set y $parent($x)
        while {$y != 0 && $x == $right($y)} {
            set x $y
            set y $parent($y)
        }
        return $y
    }
    method put {k v} {
        lassign [my treeInsert $k $v] isNewEntry x oldValue
        if {!$isNewEntry} { return $oldValue }
        while {$x != $root && $color($parent($x)) eq "red"} {
            if {$parent($x) == $left($parent($parent($x)))} {
                set y $right($parent($parent($x)))
                if {$y != 0 && $color($y) eq "red"} {
                    set color($parent($x)) black
                    set color($y) black
                    set color($parent($parent($x))) red
                    set x $parent($parent($x))
                } else {
                    if {$x == $right($parent($x))} {
                        set x $parent($x)
                        my leftRotate $x
                    }
                    set color($parent($x)) black
                    set color($parent($parent($x))) red
                    my rightRotate $parent($parent($x))
                }
            } else {
                set y $left($parent($parent($x)))
                if {$y != 0 && $color($y) eq "red"} {
                    set color($parent($x)) black
                    set color($y) black
                    set color($parent($parent($x))) red
                    set x $parent($parent($x))
                } else {
                    if {$x == $left($parent($x))} {
                        set x $parent($x)
                        my rightRotate $x
                    }
                    set color($parent($x)) black
                    set color($parent($parent($x))) red
                    my leftRotate $parent($parent($x))
                }
            }
        }
        set color($root) black
        return {}
    }
    method remove {k} {
        set z [my findNode $k]
        if {$z == 0} { return {} }
        if {$left($z) == 0 || $right($z) == 0} {
            set y $z
        } else {
            set y [my successor $z]
        }
        if {$left($y) != 0} {
            set x $left($y)
        } else {
            set x $right($y)
        }
        if {$x != 0} {
            set parent($x) $parent($y)
            set xParent $parent($x)
        } else {
            set xParent $parent($y)
        }
        if {$parent($y) == 0} {
            set root $x
        } elseif {$y == $left($parent($y))} {
            set left($parent($y)) $x
        } else {
            set right($parent($y)) $x
        }
        if {$y != $z} {
            if {$color($y) eq "black"} { my removeFixup $x $xParent }
            set parent($y) $parent($z)
            set color($y) $color($z)
            set left($y) $left($z)
            set right($y) $right($z)
            if {$left($z) != 0} { set parent($left($z)) $y }
            if {$right($z) != 0} { set parent($right($z)) $y }
            if {$parent($z) != 0} {
                if {$left($parent($z)) == $z} {
                    set left($parent($z)) $y
                } else {
                    set right($parent($z)) $y
                }
            } else {
                set root $y
            }
        } elseif {$color($y) eq "black"} {
            my removeFixup $x $xParent
        }
        set v $value($z)
        unset key($z) value($z) left($z) right($z) parent($z) color($z)
        return $v
    }
    method get {k} {
        set node [my findNode $k]
        if {$node == 0} { return {} }
        return $value($node)
    }
    # The keys and the values in the order of the keys, as one flat list.
    method entries {} {
        set r {}
        if {$root == 0} { return $r }
        set current [my treeMinimum $root]
        while {$current != 0} {
            lappend r $key($current) $value($current)
            set current [my successor $current]
        }
        return $r
    }
    method findNode {k} {
        set current $root
        while {$current != 0} {
            set comparisonResult [{*}$cmp $k $key($current)]
            if {!$comparisonResult} { return $current }
            if {$comparisonResult < 0} {
                set current $left($current)
            } else {
                set current $right($current)
            }
        }
        return 0
    }
    method treeInsert {k v} {
        set y 0
        set x $root
        while {$x != 0} {
            set y $x
            set comparisonResult [{*}$cmp $k $key($x)]
            if {$comparisonResult < 0} {
                set x $left($x)
            } elseif {$comparisonResult > 0} {
                set x $right($x)
            } else {
                set oldValue $value($x)
                set value($x) $v
                return [list 0 0 $oldValue]
            }
        }
        set z [incr next]
        set key($z) $k
        set value($z) $v
        set left($z) 0
        set right($z) 0
        set color($z) red
        set parent($z) $y
        if {$y == 0} {
            set root $z
        } elseif {[{*}$cmp $k $key($y)] < 0} {
            set left($y) $z
        } else {
            set right($y) $z
        }
        return [list 1 $z {}]
    }
    method leftRotate {x} {
        set y $right($x)
        set right($x) $left($y)
        if {$left($y) != 0} { set parent($left($y)) $x }
        set parent($y) $parent($x)
        if {$parent($x) == 0} {
            set root $y
        } elseif {$x == $left($parent($x))} {
            set left($parent($x)) $y
        } else {
            set right($parent($x)) $y
        }
        set left($y) $x
        set parent($x) $y
        return $y
    }
    method rightRotate {y} {
        set x $left($y)
        set left($y) $right($x)
        if {$right($x) != 0} { set parent($right($x)) $y }
        set parent($x) $parent($y)
        if {$parent($y) == 0} {
            set root $x
        } elseif {$y == $left($parent($y))} {
            set left($parent($y)) $x
        } else {
            set right($parent($y)) $x
        }
        set right($x) $y
        set parent($y) $x
        return $x
    }
    method removeFixup {x xParent} {
        while {$x != $root && ($x == 0 || $color($x) eq "black")} {
            if {$x == $left($xParent)} {
                set w $right($xParent)
                if {$color($w) eq "red"} {
                    set color($w) black
                    set color($xParent) red
                    my leftRotate $xParent
                    set w $right($xParent)
                }
                if {($left($w) == 0 || $color($left($w)) eq "black") &&
                    ($right($w) == 0 || $color($right($w)) eq "black")} {
                    set color($w) red
                    set x $xParent
                    set xParent $parent($x)
                } else {
                    if {$right($w) == 0 || $color($right($w)) eq "black"} {
                        set color($left($w)) black
                        set color($w) red
                        my rightRotate $w
                        set w $right($xParent)
                    }
                    set color($w) $color($xParent)
                    set color($xParent) black
                    if {$right($w) != 0} { set color($right($w)) black }
                    my leftRotate $xParent
                    set x $root
                    set xParent $parent($x)
                }
            } else {
                set w $left($xParent)
                if {$color($w) eq "red"} {
                    set color($w) black
                    set color($xParent) red
                    my rightRotate $xParent
                    set w $left($xParent)
                }
                if {($right($w) == 0 || $color($right($w)) eq "black") &&
                    ($left($w) == 0 || $color($left($w)) eq "black")} {
                    set color($w) red
                    set x $xParent
                    set xParent $parent($x)
                } else {
                    if {$left($w) == 0 || $color($left($w)) eq "black"} {
                        set color($right($w)) black
                        set color($w) red
                        my leftRotate $w
                        set w $left($xParent)
                    }
                    set color($w) $color($xParent)
                    set color($xParent) black
                    if {$left($w) != 0} { set color($left($w)) black }
                    my rightRotate $xParent
                    set x $root
                    set xParent $parent($x)
                }
            }
        }
        if {$x != 0} { set color($x) black }
    }
}

set MIN_X 0
set MIN_Y 0
set MAX_X 1000
set MAX_Y 1000
set MIN_Z 0
set MAX_Z 10
set PROXIMITY_RADIUS 1
set GOOD_VOXEL_SIZE [expr {$PROXIMITY_RADIUS * 2}]
set horizontal [list $GOOD_VOXEL_SIZE 0]
set vertical [list 0 $GOOD_VOXEL_SIZE]

# A motion is {callsign posOne posTwo}.
proc isInVoxel {voxel motion} {
    global MIN_X MIN_Y MAX_X MAX_Y GOOD_VOXEL_SIZE PROXIMITY_RADIUS
    lassign $voxel vX vY
    if {$vX > $MAX_X || $vX < $MIN_X || $vY > $MAX_Y || $vY < $MIN_Y} {
        return 0
    }
    lassign $motion callsign init fin
    set vS $GOOD_VOXEL_SIZE
    set r [expr {$PROXIMITY_RADIUS / 2.0}]
    set x0 [lindex $init 0]
    set xv [expr {[lindex $fin 0] - $x0}]
    set y0 [lindex $init 1]
    set yv [expr {[lindex $fin 1] - $y0}]
    # With no motion on an axis, the suite divides by 0 and gets an
    # infinity or a NaN. The test of the range is then true only when the
    # test of no motion is true, so only that test runs here.
    if {$xv == 0} {
        set inX [expr {$vX <= $x0 + $r && $x0 - $r <= $vX + $vS}]
    } else {
        set lowX [expr {($vX - $r - $x0) / $xv}]
        set highX [expr {($vX + $vS + $r - $x0) / $xv}]
        if {$xv < 0} {
            set tmp $lowX
            set lowX $highX
            set highX $tmp
        }
        set inX [expr {($lowX <= 1 && 1 <= $highX) || ($lowX <= 0 && 0 <= $highX) ||
                       (0 <= $lowX && $highX <= 1)}]
    }
    if {!$inX} { return 0 }
    if {$yv == 0} {
        set inY [expr {$vY <= $y0 + $r && $y0 - $r <= $vY + $vS}]
    } else {
        set lowY [expr {($vY - $r - $y0) / $yv}]
        set highY [expr {($vY + $vS + $r - $y0) / $yv}]
        if {$yv < 0} {
            set tmp $lowY
            set lowY $highY
            set highY $tmp
        }
        set inY [expr {($lowY <= 1 && 1 <= $highY) || ($lowY <= 0 && 0 <= $highY) ||
                       (0 <= $lowY && $highY <= 1)}]
    }
    if {!$inY} { return 0 }
    return [expr {$xv == 0 || $yv == 0 ||
                  ($lowY <= $highX && $highX <= $highY) ||
                  ($lowY <= $lowX && $lowX <= $highY) ||
                  ($lowX <= $lowY && $highY <= $highX)}]
}

proc putIntoMap {voxelMap voxel motion} {
    set vec [$voxelMap get $voxel]
    lappend vec $motion
    $voxelMap put $voxel $vec
}

proc recurse {voxelMap seen nextVoxel motion} {
    global horizontal vertical
    if {![isInVoxel $nextVoxel $motion]} { return }
    if {[$seen put $nextVoxel 1] ne ""} { return }
    putIntoMap $voxelMap $nextVoxel $motion
    recurse $voxelMap $seen [v2minus $nextVoxel $horizontal] $motion
    recurse $voxelMap $seen [v2plus $nextVoxel $horizontal] $motion
    recurse $voxelMap $seen [v2minus $nextVoxel $vertical] $motion
    recurse $voxelMap $seen [v2plus $nextVoxel $vertical] $motion
    recurse $voxelMap $seen [v2minus [v2minus $nextVoxel $horizontal] $vertical] $motion
    recurse $voxelMap $seen [v2plus [v2minus $nextVoxel $horizontal] $vertical] $motion
    recurse $voxelMap $seen [v2minus [v2plus $nextVoxel $horizontal] $vertical] $motion
    recurse $voxelMap $seen [v2plus [v2plus $nextVoxel $horizontal] $vertical] $motion
}

proc voxelHash {position} {
    global GOOD_VOXEL_SIZE
    lassign $position px py
    set xDiv [expr {int($px / $GOOD_VOXEL_SIZE)}]
    set yDiv [expr {int($py / $GOOD_VOXEL_SIZE)}]
    set x [expr {$GOOD_VOXEL_SIZE * $xDiv}]
    set y [expr {$GOOD_VOXEL_SIZE * $yDiv}]
    if {$px < 0} { set x [expr {$x - $GOOD_VOXEL_SIZE}] }
    if {$py < 0} { set y [expr {$y - $GOOD_VOXEL_SIZE}] }
    return [list $x $y]
}

proc drawMotionOnVoxelMap {voxelMap motion} {
    set seen [RedBlackTree new compareVector2D]
    recurse $voxelMap $seen [voxelHash [lindex $motion 1]] $motion
    $seen destroy
}

proc reduceCollisionSet {motions} {
    set voxelMap [RedBlackTree new compareVector2D]
    foreach motion $motions { drawMotionOnVoxelMap $voxelMap $motion }
    set result {}
    foreach {k v} [$voxelMap entries] {
        if {[llength $v] > 1} { lappend result $v }
    }
    $voxelMap destroy
    return $result
}

proc motionDelta {motion} {
    v3minus [lindex $motion 2] [lindex $motion 1]
}

# The point of the intersection of two motions, or {}.
proc findIntersection {m1 m2} {
    global MIN_X MIN_Y MAX_X MAX_Y MIN_Z MAX_Z PROXIMITY_RADIUS
    set init1 [lindex $m1 1]
    set init2 [lindex $m2 1]
    set vec1 [motionDelta $m1]
    set vec2 [motionDelta $m2]
    set radius $PROXIMITY_RADIUS
    set a [v3squaredMagnitude [v3minus $vec2 $vec1]]
    if {$a != 0} {
        set b [expr {2 * [v3dot [v3minus $init1 $init2] [v3minus $vec1 $vec2]]}]
        set c [expr {-$radius * $radius + [v3squaredMagnitude [v3minus $init2 $init1]]}]
        set discr [expr {$b * $b - 4 * $a * $c}]
        if {$discr < 0} { return {} }
        set v1 [expr {(-$b - sqrt($discr)) / (2 * $a)}]
        set v2 [expr {(-$b + sqrt($discr)) / (2 * $a)}]
        if {$v1 <= $v2 && (($v1 <= 1 && 1 <= $v2) || ($v1 <= 0 && 0 <= $v2) || (0 <= $v1 && $v2 <= 1))} {
            if {$v1 <= 0} {
                set v 0
            } else {
                set v $v1
            }
            set result1 [v3plus $init1 [v3times $vec1 $v]]
            set result2 [v3plus $init2 [v3times $vec2 $v]]
            set result [v3times [v3plus $result1 $result2] 0.5]
            lassign $result x y z
            if {$x >= $MIN_X && $x <= $MAX_X && $y >= $MIN_Y && $y <= $MAX_Y &&
                $z >= $MIN_Z && $z <= $MAX_Z} {
                return $result
            }
        }
        return {}
    }
    set dist [v3magnitude [v3minus $init2 $init1]]
    if {$dist <= $radius} {
        return [v3times [v3plus $init1 $init2] 0.5]
    }
    return {}
}

oo::class create CollisionDetector {
    variable state
    constructor {} {
        set state [RedBlackTree new compareCallSign]
    }
    destructor {
        $state destroy
    }
    # An aircraft is {callsign position}. A collision is
    # {callsignA callsignB position}.
    method handleNewFrame {frame} {
        set motions {}
        set seen [RedBlackTree new compareCallSign]
        foreach aircraft $frame {
            lassign $aircraft callsign newPosition
            set oldPosition [$state put $callsign $newPosition]
            $seen put $callsign 1
            if {$oldPosition eq ""} {
                set oldPosition $newPosition
            }
            lappend motions [list $callsign $oldPosition $newPosition]
        }
        set toRemove {}
        foreach {k v} [$state entries] {
            if {[$seen get $k] eq ""} { lappend toRemove $k }
        }
        foreach e $toRemove { $state remove $e }
        $seen destroy
        set allReduced [reduceCollisionSet $motions]
        set collisions {}
        foreach reduced $allReduced {
            set n [llength $reduced]
            for {set i 0} {$i < $n} {incr i} {
                set motion1 [lindex $reduced $i]
                for {set j [expr {$i + 1}]} {$j < $n} {incr j} {
                    set motion2 [lindex $reduced $j]
                    set collision [findIntersection $motion1 $motion2]
                    if {$collision ne ""} {
                        lappend collisions [list [lindex $motion1 0] [lindex $motion2 0] $collision]
                    }
                }
            }
        }
        return $collisions
    }
}

oo::class create Simulator {
    variable aircraft
    constructor {numAircraft} {
        set aircraft {}
        for {set i 0} {$i < $numAircraft} {incr i} {
            lappend aircraft $i
        }
    }
    method simulate {time} {
        set frame {}
        set n [llength $aircraft]
        for {set i 0} {$i < $n} {incr i 2} {
            lappend frame [list [lindex $aircraft $i] \
                [list $time [expr {cos($time) * 2 + $i * 3}] 10]]
            lappend frame [list [lindex $aircraft [expr {$i + 1}]] \
                [list $time [expr {sin($time) * 2 + $i * 3}] 10]]
        }
        return $frame
    }
}

proc runCD {numAircrafts} {
    set numFrames 200
    set simulator [Simulator new $numAircrafts]
    set detector [CollisionDetector new]
    set actualCollisions 0
    for {set i 0} {$i < $numFrames} {incr i} {
        set time [expr {$i / 10.0}]
        set collisions [$detector handleNewFrame [$simulator simulate $time]]
        incr actualCollisions [llength $collisions]
    }
    $simulator destroy
    $detector destroy
    return $actualCollisions
}

proc verifyResult {actualCollisions numAircrafts} {
    set expect [dict create 1000 14484 500 14484 250 10830 200 8655 100 4305 10 390 2 42]
    if {![dict exists $expect $numAircrafts]} {
        error "CD: no result for $numAircrafts; the result is $actualCollisions"
    }
    return [expr {$actualCollisions == [dict get $expect $numAircrafts]}]
}

for {set k 0} {$k < $iterations} {incr k} {
    set result [runCD $numAircraft]
    if {![verifyResult $result $numAircraft]} { error "CD: wrong result $result" }
}
puts "CD $result ok"
