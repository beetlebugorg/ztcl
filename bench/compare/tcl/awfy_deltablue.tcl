# Are We Fast Yet: DeltaBlue. The incremental constraint solver of
# Freeman-Benson, Maloney, and Borning. A chain of equality constraints
# and a projection of scale constraints are solved and changed. Each
# variable, constraint, and plan is a TclOO object. A strength is its
# number: a smaller number is stronger. The result is 1 when each check
# of the chain test and the projection test passes.
# A port of DeltaBlue of the Are We Fast Yet suite (Marr, Daloze, and Mössenböck, DLS 2016).
# License: terms of Mario Wolczko, see licenses/awfy-wolczko.txt.
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

set iterations [expr {$argc > 0 ? [lindex $argv 0] : 3}]
set innerIterations [expr {$argc > 1 ? [lindex $argv 1] : 1000}]

namespace eval Strength {
    variable ABSOLUTE_STRONGEST -10000
    variable REQUIRED -800
    variable STRONG_PREFERRED -600
    variable PREFERRED -400
    variable STRONG_DEFAULT -200
    variable DEFAULT 0
    variable WEAK_DEFAULT 500
    variable ABSOLUTE_WEAKEST 10000
    proc stronger {a b} { expr {$a < $b} }
    proc weaker {a b} { expr {$a > $b} }
    proc weakest {a b} { if {[weaker $b $a]} { return $b }; return $a }
}

# The directions of a binary constraint.
set NONE 0
set FORWARD 1
set BACKWARD 2

oo::class create Variable {
    variable value constraints determinedBy walkStrength stay mark
    constructor {{v 0}} {
        set value $v
        set constraints {}
        set determinedBy {}
        set walkStrength $::Strength::ABSOLUTE_WEAKEST
        set stay 1
        set mark 0
    }
    method value {} { return $value }
    method setValue {v} { set value $v }
    method constraints {} { return $constraints }
    method determinedBy {} { return $determinedBy }
    method setDeterminedBy {c} { set determinedBy $c }
    method walkStrength {} { return $walkStrength }
    method setWalkStrength {s} { set walkStrength $s }
    method stay {} { return $stay }
    method setStay {s} { set stay $s }
    method mark {} { return $mark }
    method setMark {m} { set mark $m }
    method addConstraint {c} { lappend constraints $c }
    method removeConstraint {c} {
        set constraints [lsearch -all -inline -exact -not $constraints $c]
        if {$determinedBy eq $c} { set determinedBy {} }
    }
}

oo::class create AbstractConstraint {
    variable strength
    constructor {s} { set strength $s }
    method strength {} { return $strength }
    method isInput {} { return 0 }
    method addConstraint {planner} {
        my addToGraph
        $planner incrementalAdd [self]
    }
    method destroyConstraint {planner} {
        if {[my isSatisfied]} { $planner incrementalRemove [self] }
        my removeFromGraph
    }
    method inputsKnown {mark} {
        foreach v [my inputs] {
            if {!([$v mark] == $mark || [$v stay] || [$v determinedBy] eq {})} {
                return 0
            }
        }
        return 1
    }
    method satisfy {mark planner} {
        my chooseMethod $mark
        if {[my isSatisfied]} {
            foreach i [my inputs] { $i setMark $mark }
            set out [my getOutput]
            set overridden [$out determinedBy]
            if {$overridden ne {}} { $overridden markUnsatisfied }
            $out setDeterminedBy [self]
            if {![$planner addPropagate [self] $mark]} {
                error "Cycle encountered"
            }
            $out setMark $mark
        } else {
            set overridden {}
            if {$strength == $::Strength::REQUIRED} {
                error "Could not satisfy a required constraint"
            }
        }
        return $overridden
    }
}

oo::class create BinaryConstraint {
    superclass AbstractConstraint
    variable strength v1 v2 direction
    constructor {var1 var2 s planner} {
        next $s
        set v1 $var1
        set v2 $var2
        set direction $::NONE
    }
    method isSatisfied {} { expr {$direction != $::NONE} }
    method addToGraph {} {
        $v1 addConstraint [self]
        $v2 addConstraint [self]
        set direction $::NONE
    }
    method removeFromGraph {} {
        if {$v1 ne {}} { $v1 removeConstraint [self] }
        if {$v2 ne {}} { $v2 removeConstraint [self] }
        set direction $::NONE
    }
    method chooseMethod {mark} {
        if {[$v1 mark] == $mark} {
            if {[$v2 mark] != $mark && [Strength::stronger $strength [$v2 walkStrength]]} {
                return [set direction $::FORWARD]
            }
            return [set direction $::NONE]
        }
        if {[$v2 mark] == $mark} {
            if {[$v1 mark] != $mark && [Strength::stronger $strength [$v1 walkStrength]]} {
                return [set direction $::BACKWARD]
            }
            return [set direction $::NONE]
        }
        # Neither variable is marked, so there is a choice.
        if {[Strength::weaker [$v1 walkStrength] [$v2 walkStrength]]} {
            if {[Strength::stronger $strength [$v1 walkStrength]]} {
                return [set direction $::BACKWARD]
            }
            return [set direction $::NONE]
        }
        if {[Strength::stronger $strength [$v2 walkStrength]]} {
            return [set direction $::FORWARD]
        }
        return [set direction $::NONE]
    }
    method inputs {} {
        if {$direction == $::FORWARD} { return [list $v1] }
        return [list $v2]
    }
    method markUnsatisfied {} { set direction $::NONE }
    method getOutput {} {
        if {$direction == $::FORWARD} { return $v2 }
        return $v1
    }
    method recalculate {} {
        if {$direction == $::FORWARD} {
            set ihn $v1
            set out $v2
        } else {
            set ihn $v2
            set out $v1
        }
        $out setWalkStrength [Strength::weakest $strength [$ihn walkStrength]]
        $out setStay [$ihn stay]
        if {[$out stay]} { my execute }
    }
}

oo::class create UnaryConstraint {
    superclass AbstractConstraint
    variable strength output satisfied
    constructor {v s planner} {
        next $s
        set output $v
        set satisfied 0
        my addConstraint $planner
    }
    method isSatisfied {} { return $satisfied }
    method addToGraph {} {
        $output addConstraint [self]
        set satisfied 0
    }
    method removeFromGraph {} {
        if {$output ne {}} { $output removeConstraint [self] }
        set satisfied 0
    }
    method inputs {} { return {} }
    method chooseMethod {mark} {
        set satisfied [expr {[$output mark] != $mark
            && [Strength::stronger $strength [$output walkStrength]]}]
    }
    method markUnsatisfied {} { set satisfied 0 }
    method getOutput {} { return $output }
    method recalculate {} {
        $output setWalkStrength $strength
        $output setStay [expr {![my isInput]}]
        if {[$output stay]} { my execute }
    }
    method execute {} {}
}

oo::class create EditConstraint {
    superclass UnaryConstraint
    method isInput {} { return 1 }
}

oo::class create StayConstraint {
    superclass UnaryConstraint
}

oo::class create EqualityConstraint {
    superclass BinaryConstraint
    variable v1 v2 direction
    constructor {var1 var2 s planner} {
        next $var1 $var2 $s $planner
        my addConstraint $planner
    }
    method execute {} {
        if {$direction == $::FORWARD} {
            $v2 setValue [$v1 value]
        } else {
            $v1 setValue [$v2 value]
        }
    }
}

oo::class create ScaleConstraint {
    superclass BinaryConstraint
    variable strength v1 v2 direction scale offset
    constructor {src scl off dest s planner} {
        next $src $dest $s $planner
        set scale $scl
        set offset $off
        my addConstraint $planner
    }
    method addToGraph {} {
        $v1 addConstraint [self]
        $v2 addConstraint [self]
        $scale addConstraint [self]
        $offset addConstraint [self]
        set direction $::NONE
    }
    method removeFromGraph {} {
        if {$v1 ne {}} { $v1 removeConstraint [self] }
        if {$v2 ne {}} { $v2 removeConstraint [self] }
        if {$scale ne {}} { $scale removeConstraint [self] }
        if {$offset ne {}} { $offset removeConstraint [self] }
        set direction $::NONE
    }
    method execute {} {
        if {$direction == $::FORWARD} {
            $v2 setValue [expr {[$v1 value] * [$scale value] + [$offset value]}]
        } else {
            $v1 setValue [expr {([$v2 value] - [$offset value]) / [$scale value]}]
        }
    }
    method inputs {} {
        if {$direction == $::FORWARD} { return [list $v1 $scale $offset] }
        return [list $v2 $scale $offset]
    }
    method recalculate {} {
        if {$direction == $::FORWARD} {
            set ihn $v1
            set out $v2
        } else {
            set out $v1
            set ihn $v2
        }
        $out setWalkStrength [Strength::weakest $strength [$ihn walkStrength]]
        $out setStay [expr {[$ihn stay] && [$scale stay] && [$offset stay]}]
        if {[$out stay]} { my execute }
    }
}

oo::class create Plan {
    variable constraints
    constructor {} { set constraints {} }
    method append {c} { lappend constraints $c }
    method execute {} {
        foreach c $constraints { $c execute }
    }
}

proc strongerFirst {c1 c2} {
    set s1 [$c1 strength]
    set s2 [$c2 strength]
    if {[Strength::stronger $s1 $s2]} { return -1 }
    if {[Strength::stronger $s2 $s1]} { return 1 }
    return 0
}

oo::class create Planner {
    variable currentMark
    constructor {} { set currentMark 1 }
    method newMark {} { incr currentMark }
    method incrementalAdd {c} {
        set mark [my newMark]
        set overridden [$c satisfy $mark [self]]
        while {$overridden ne {}} {
            set overridden [$overridden satisfy $mark [self]]
        }
    }
    method incrementalRemove {c} {
        set out [$c getOutput]
        $c markUnsatisfied
        $c removeFromGraph
        foreach u [my removePropagateFrom $out] {
            my incrementalAdd $u
        }
    }
    method extractPlanFromConstraints {constraints} {
        set sources {}
        foreach c $constraints {
            if {[$c isInput] && [$c isSatisfied]} { lappend sources $c }
        }
        my makePlan $sources
    }
    method makePlan {sources} {
        set mark [my newMark]
        set plan [Plan new]
        set todo $sources
        set k 0
        while {$k < [llength $todo]} {
            set c [lindex $todo $k]
            incr k
            if {[[$c getOutput] mark] != $mark && [$c inputsKnown $mark]} {
                $plan append $c
                [$c getOutput] setMark $mark
                my addConstraintsConsumingTo [$c getOutput] todo
            }
        }
        return $plan
    }
    method propagateFrom {v} {
        set todo {}
        my addConstraintsConsumingTo $v todo
        set k 0
        while {$k < [llength $todo]} {
            set c [lindex $todo $k]
            incr k
            $c execute
            my addConstraintsConsumingTo [$c getOutput] todo
        }
    }
    method addConstraintsConsumingTo {v collVar} {
        upvar 1 $collVar coll
        set determiningC [$v determinedBy]
        foreach c [$v constraints] {
            if {$c ne $determiningC && [$c isSatisfied]} { lappend coll $c }
        }
    }
    method addPropagate {c mark} {
        set todo [list $c]
        set k 0
        while {$k < [llength $todo]} {
            set d [lindex $todo $k]
            incr k
            if {[[$d getOutput] mark] == $mark} {
                my incrementalRemove $c
                return 0
            }
            $d recalculate
            my addConstraintsConsumingTo [$d getOutput] todo
        }
        return 1
    }
    method change {v newValue} {
        set editC [EditConstraint new $v $::Strength::PREFERRED [self]]
        set plan [my extractPlanFromConstraints [list $editC]]
        for {set i 0} {$i < 10} {incr i} {
            $v setValue $newValue
            $plan execute
        }
        $editC destroyConstraint [self]
    }
    method removePropagateFrom {out} {
        set unsatisfied {}
        $out setDeterminedBy {}
        $out setWalkStrength $::Strength::ABSOLUTE_WEAKEST
        $out setStay 1
        set todo [list $out]
        set k 0
        while {$k < [llength $todo]} {
            set v [lindex $todo $k]
            incr k
            foreach c [$v constraints] {
                if {![$c isSatisfied]} { lappend unsatisfied $c }
            }
            set determiningC [$v determinedBy]
            foreach c [$v constraints] {
                if {$c ne $determiningC && [$c isSatisfied]} {
                    $c recalculate
                    lappend todo [$c getOutput]
                }
            }
        }
        lsort -command strongerFirst $unsatisfied
    }
}

proc chainTest {n} {
    set planner [Planner new]
    set vars {}
    for {set i 0} {$i <= $n} {incr i} { lappend vars [Variable new] }
    for {set i 0} {$i < $n} {incr i} {
        EqualityConstraint new [lindex $vars $i] [lindex $vars $i+1] \
            $::Strength::REQUIRED $planner
    }
    StayConstraint new [lindex $vars $n] $::Strength::STRONG_DEFAULT $planner
    set editC [EditConstraint new [lindex $vars 0] $::Strength::PREFERRED $planner]
    set plan [$planner extractPlanFromConstraints [list $editC]]
    for {set i 0} {$i < 100} {incr i} {
        [lindex $vars 0] setValue $i
        $plan execute
        if {[[lindex $vars $n] value] != $i} { error "Chain test failed!" }
    }
    $editC destroyConstraint $planner
}

proc projectionTest {n} {
    set planner [Planner new]
    set dests {}
    set scale [Variable new 10]
    set offset [Variable new 1000]
    for {set i 1} {$i <= $n} {incr i} {
        set src [Variable new $i]
        set dst [Variable new $i]
        lappend dests $dst
        StayConstraint new $src $::Strength::DEFAULT $planner
        ScaleConstraint new $src $scale $offset $dst $::Strength::REQUIRED $planner
    }
    $planner change $src 17
    if {[$dst value] != 1170} { error "Projection test 1 failed!" }
    $planner change $dst 1050
    if {[$src value] != 5} { error "Projection test 2 failed!" }
    $planner change $scale 5
    for {set i 0} {$i < $n - 1} {incr i} {
        if {[[lindex $dests $i] value] != ($i + 1) * 5 + 1000} {
            error "Projection test 3 failed!"
        }
    }
    $planner change $offset 2000
    for {set i 0} {$i < $n - 1} {incr i} {
        if {[[lindex $dests $i] value] != ($i + 1) * 5 + 2000} {
            error "Projection test 4 failed!"
        }
    }
}

for {set i 0} {$i < $iterations} {incr i} {
    chainTest $innerIterations
    projectionTest $innerIterations
}
puts "DeltaBlue 1 ok"
