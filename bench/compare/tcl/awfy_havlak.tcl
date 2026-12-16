# Are We Fast Yet: Havlak. The loop recognition of Havlak on a control
# flow graph of 5213 basic blocks: a depth first numbering, the back
# edges, and a union find over the nodes. The blocks, the edges, the
# loops, and the nodes of the union find are TclOO objects with accessor
# methods, as in the suite. A set and a vector are Tcl lists, and an
# identity dictionary is a Tcl dict. The result for the inner count 1 is
# 1605 loops and 5213 blocks. The suite searches the loops 50 more times
# with a new loop graph each time; these searches do not change the
# result, and the third argument gives their count (5 by default, to keep
# the time of tclsh short).
# A port of Havlak of the Are We Fast Yet suite (Marr, Daloze, and Mössenböck, DLS 2016).
# License: MIT, see licenses/awfy-MIT.txt.
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

set iterations [expr {$argc > 0 ? [lindex $argv 0] : 1}]
set innerIterations [expr {$argc > 1 ? [lindex $argv 1] : 1}]
set findLoopIterations [expr {$argc > 2 ? [lindex $argv 2] : 5}]
# The count of the outer loop trees of the graph: 10 in the suite. A
# smaller count gives a smaller graph, with no result of the suite to
# check: the program then prints its result, for a compare with tclsh.
set parLoops [expr {$argc > 3 ? [lindex $argv 3] : 10}]

set UNVISITED 2147483647
set MAXNONBACKPREDS [expr {32 * 1024}]

oo::class create BasicBlock {
    variable name inEdges outEdges
    constructor {n} {
        set name $n
        set inEdges {}
        set outEdges {}
    }
    method getInEdges {} { return $inEdges }
    method getOutEdges {} { return $outEdges }
    method getNumPred {} { return [llength $inEdges] }
    method addOutEdge {to} { lappend outEdges $to }
    method addInEdge {from} { lappend inEdges $from }
    method customHash {} { return $name }
}

oo::class create BasicBlockEdge {
    variable from to
    constructor {cfg fromName toName} {
        set from [$cfg createNode $fromName]
        set to [$cfg createNode $toName]
        $from addOutEdge $to
        $to addInEdge $from
        $cfg addEdge [self]
    }
}

oo::class create ControlFlowGraph {
    variable startNode basicBlockMap numNodes edgeList
    constructor {} {
        set startNode {}
        set basicBlockMap {}
        set numNodes 0
        set edgeList {}
    }
    destructor {
        foreach e $edgeList { $e destroy }
        dict for {n bb} $basicBlockMap { $bb destroy }
    }
    method createNode {name} {
        if {[dict exists $basicBlockMap $name]} {
            set node [dict get $basicBlockMap $name]
        } else {
            set node [BasicBlock new $name]
            dict set basicBlockMap $name $node
            # The size of a vector is the last index plus 1.
            if {$name >= $numNodes} { set numNodes [expr {$name + 1}] }
        }
        if {[my getNumNodes] == 1} {
            set startNode $node
        }
        return $node
    }
    method addEdge {edge} { lappend edgeList $edge }
    method getNumNodes {} { return $numNodes }
    method getStartBasicBlock {} { return $startNode }
    # The blocks in the order of their names.
    method getBasicBlocks {} {
        set r {}
        for {set i 0} {$i < $numNodes} {incr i} {
            lappend r [dict get $basicBlockMap $i]
        }
        return $r
    }
}

oo::class create SimpleLoop {
    variable isReducible parent isRoot_ nestingLevel depthLevel \
        basicBlocks children header counter
    constructor {bb reducible} {
        set isReducible $reducible
        set parent {}
        set isRoot_ 0
        set nestingLevel 0
        set depthLevel 0
        set basicBlocks {}
        set children {}
        set counter 0
        if {$bb ne ""} { lappend basicBlocks $bb }
        set header $bb
    }
    method addNode {bb} {
        if {$bb ni $basicBlocks} { lappend basicBlocks $bb }
    }
    method addChildLoop {loop} {
        if {$loop ni $children} { lappend children $loop }
    }
    method getChildren {} { return $children }
    method getParent {} { return $parent }
    method getNestingLevel {} { return $nestingLevel }
    method isRoot {} { return $isRoot_ }
    method setParent {p} {
        set parent $p
        $parent addChildLoop [self]
    }
    method setIsRoot {} { set isRoot_ 1 }
    method setCounter {value} { set counter $value }
    method setNestingLevel {level} {
        set nestingLevel $level
        if {$level == 0} { my setIsRoot }
    }
    method setDepthLevel {level} { set depthLevel $level }
}

oo::class create LoopStructureGraph {
    variable loopCounter loops root
    constructor {} {
        set loopCounter 0
        set loops {}
        set root [SimpleLoop new {} 1]
        $root setNestingLevel 0
        $root setCounter $loopCounter
        incr loopCounter
        lappend loops $root
    }
    destructor {
        foreach l $loops { $l destroy }
    }
    method createNewLoop {bb isReducible} {
        set loop [SimpleLoop new $bb $isReducible]
        $loop setCounter $loopCounter
        incr loopCounter
        lappend loops $loop
        return $loop
    }
    method calculateNestingLevel {} {
        foreach liter $loops {
            if {![$liter isRoot]} {
                if {[$liter getParent] eq ""} {
                    $liter setParent $root
                }
            }
        }
        my calculateNestingLevelRec $root 0
    }
    method calculateNestingLevelRec {loop depth} {
        $loop setDepthLevel $depth
        foreach liter [$loop getChildren] {
            my calculateNestingLevelRec $liter [expr {$depth + 1}]
            $loop setNestingLevel [expr {max([$loop getNestingLevel], 1 + [$liter getNestingLevel])}]
        }
    }
    method getNumLoops {} { return [llength $loops] }
}

oo::class create UnionFindNode {
    variable parent bb dfsNumber loop
    constructor {} {
        set parent {}
        set bb {}
        set dfsNumber 0
        set loop {}
    }
    method initNode {b n} {
        set parent [self]
        set bb $b
        set dfsNumber $n
        set loop {}
    }
    method parent {} { return $parent }
    method findSet {} {
        set nodeList {}
        set node [self]
        while {$node ne [$node parent]} {
            set p [$node parent]
            if {$p ne [$p parent]} {
                lappend nodeList $node
            }
            set node $p
        }
        foreach iter $nodeList { $iter union $parent }
        return $node
    }
    method union {basicBlock} { set parent $basicBlock }
    method getBb {} { return $bb }
    method getLoop {} { return $loop }
    method getDfsNumber {} { return $dfsNumber }
    method setLoop {l} { set loop $l }
}

oo::class create HavlakLoopFinder {
    variable nonBackPreds backPreds number maxSize header type last nodes cfg lsg
    constructor {c l} {
        set nonBackPreds {}
        set backPreds {}
        set number {}
        set maxSize 0
        set header {}
        set type {}
        set last {}
        set nodes {}
        set cfg $c
        set lsg $l
    }
    destructor {
        foreach n $nodes { $n destroy }
    }
    method isAncestor {w v} {
        return [expr {$w <= $v && $v <= [lindex $last $w]}]
    }
    method doDFS {currentNode current} {
        [lindex $nodes $current] initNode $currentNode $current
        dict set number $currentNode $current
        set lastId $current
        foreach target [$currentNode getOutEdges] {
            if {[dict get $number $target] == $::UNVISITED} {
                set lastId [my doDFS $target [expr {$lastId + 1}]]
            }
        }
        lset last $current $lastId
        return $lastId
    }
    method initAllNodes {} {
        foreach bb [$cfg getBasicBlocks] {
            dict set number $bb $::UNVISITED
        }
        my doDFS [$cfg getStartBasicBlock] 0
    }
    method identifyEdges {size} {
        for {set w 0} {$w < $size} {incr w} {
            lset header $w 0
            lset type $w BB_NONHEADER
            set nodeW [[lindex $nodes $w] getBb]
            if {$nodeW eq ""} {
                lset type $w BB_DEAD
            } else {
                my processEdges $nodeW $w
            }
        }
    }
    method processEdges {nodeW w} {
        if {[$nodeW getNumPred] > 0} {
            foreach nodeV [$nodeW getInEdges] {
                set v [dict get $number $nodeV]
                if {$v != $::UNVISITED} {
                    if {[my isAncestor $w $v]} {
                        lset backPreds $w end+1 $v
                    } elseif {$v ni [lindex $nonBackPreds $w]} {
                        lset nonBackPreds $w end+1 $v
                    }
                }
            }
        }
    }
    method findLoops {} {
        if {[$cfg getStartBasicBlock] eq ""} {
            return
        }
        set size [$cfg getNumNodes]
        set nonBackPreds {}
        set backPreds {}
        set number {}
        if {$size > $maxSize} {
            set header [lrepeat $size {}]
            set type [lrepeat $size {}]
            set last [lrepeat $size {}]
            set nodes [lrepeat $size {}]
            set maxSize $size
        }
        for {set i 0} {$i < $size} {incr i} {
            lappend nonBackPreds {}
            lappend backPreds {}
            lset nodes $i [UnionFindNode new]
        }
        my initAllNodes
        my identifyEdges $size
        lset header 0 0

        for {set w [expr {$size - 1}]} {$w >= 0} {incr w -1} {
            set nodePool {}
            set nodeW [[lindex $nodes $w] getBb]
            if {$nodeW ne ""} {
                my stepD $w nodePool
                set workList $nodePool
                if {[llength $nodePool] != 0} {
                    lset type $w BB_REDUCIBLE
                }
                set k 0
                while {$k < [llength $workList]} {
                    set x [lindex $workList $k]
                    incr k
                    set nonBackSize [llength [lindex $nonBackPreds [$x getDfsNumber]]]
                    if {$nonBackSize > $::MAXNONBACKPREDS} {
                        return
                    }
                    my stepEProcessNonBackPreds $w nodePool workList $x
                }
                if {[llength $nodePool] > 0 || [lindex $type $w] eq "BB_SELF"} {
                    set loop [$lsg createNewLoop $nodeW [expr {[lindex $type $w] ne "BB_IRREDUCIBLE"}]]
                    my setLoopAttributes $w $nodePool $loop
                }
            }
        }
    }
    method stepEProcessNonBackPreds {w poolVar workVar x} {
        upvar 1 $poolVar nodePool $workVar workList
        foreach iter [lindex $nonBackPreds [$x getDfsNumber]] {
            set y [lindex $nodes $iter]
            set ydash [$y findSet]
            set d [$ydash getDfsNumber]
            if {![my isAncestor $w $d]} {
                lset type $w BB_IRREDUCIBLE
                if {$d ni [lindex $nonBackPreds $w]} {
                    lset nonBackPreds $w end+1 $d
                }
            } elseif {$d != $w} {
                if {$ydash ni $nodePool} {
                    lappend workList $ydash
                    lappend nodePool $ydash
                }
            }
        }
    }
    method setLoopAttributes {w nodePool loop} {
        set nw [lindex $nodes $w]
        $nw setLoop $loop
        foreach node $nodePool {
            lset header [$node getDfsNumber] $w
            $node union $nw
            if {[$node getLoop] ne ""} {
                [$node getLoop] setParent $loop
            } else {
                $loop addNode [$node getBb]
            }
        }
    }
    method stepD {w poolVar} {
        upvar 1 $poolVar nodePool
        foreach v [lindex $backPreds $w] {
            if {$v != $w} {
                lappend nodePool [[lindex $nodes $v] findSet]
            } else {
                lset type $w BB_SELF
            }
        }
    }
}

oo::class create LoopTesterApp {
    variable cfg lsg
    constructor {} {
        set cfg [ControlFlowGraph new]
        set lsg [LoopStructureGraph new]
        $cfg createNode 0
    }
    destructor {
        $cfg destroy
        $lsg destroy
    }
    method buildDiamond {start} {
        set bb0 $start
        BasicBlockEdge new $cfg $bb0 [expr {$bb0 + 1}]
        BasicBlockEdge new $cfg $bb0 [expr {$bb0 + 2}]
        BasicBlockEdge new $cfg [expr {$bb0 + 1}] [expr {$bb0 + 3}]
        BasicBlockEdge new $cfg [expr {$bb0 + 2}] [expr {$bb0 + 3}]
        return [expr {$bb0 + 3}]
    }
    method buildConnect {start end} {
        BasicBlockEdge new $cfg $start $end
    }
    method buildStraight {start n} {
        for {set i 0} {$i < $n} {incr i} {
            my buildConnect [expr {$start + $i}] [expr {$start + $i + 1}]
        }
        return [expr {$start + $n}]
    }
    method buildBaseLoop {from} {
        set header [my buildStraight $from 1]
        set diamond1 [my buildDiamond $header]
        set d11 [my buildStraight $diamond1 1]
        set diamond2 [my buildDiamond $d11]
        set footer [my buildStraight $diamond2 1]
        my buildConnect $diamond2 $d11
        my buildConnect $diamond1 $header
        my buildConnect $footer $from
        set footer [my buildStraight $footer 1]
        return $footer
    }
    method main {numDummyLoops findLoopIterations parLoops pparLoops ppparLoops} {
        my constructSimpleCFG
        my addDummyLoops $numDummyLoops
        my constructCFG $parLoops $pparLoops $ppparLoops
        my findLoops $lsg
        for {set i 0} {$i < $findLoopIterations} {incr i} {
            set g [LoopStructureGraph new]
            my findLoops $g
            $g destroy
        }
        $lsg calculateNestingLevel
        return [list [$lsg getNumLoops] [$cfg getNumNodes]]
    }
    method constructCFG {parLoops pparLoops ppparLoops} {
        set n 2
        for {set parlooptrees 0} {$parlooptrees < $parLoops} {incr parlooptrees} {
            $cfg createNode [expr {$n + 1}]
            my buildConnect 2 [expr {$n + 1}]
            incr n
            for {set i 0} {$i < $pparLoops} {incr i} {
                set top $n
                set n [my buildStraight $n 1]
                for {set j 0} {$j < $ppparLoops} {incr j} {
                    set n [my buildBaseLoop $n]
                }
                set bottom [my buildStraight $n 1]
                my buildConnect $n $top
                set n $bottom
            }
            my buildConnect $n 1
        }
    }
    method addDummyLoops {numDummyLoops} {
        for {set dummyloop 0} {$dummyloop < $numDummyLoops} {incr dummyloop} {
            my findLoops $lsg
        }
    }
    method findLoops {loopStructure} {
        set finder [HavlakLoopFinder new $cfg $loopStructure]
        $finder findLoops
        $finder destroy
    }
    method constructSimpleCFG {} {
        $cfg createNode 0
        my buildBaseLoop 0
        $cfg createNode 1
        BasicBlockEdge new $cfg 0 2
    }
}

proc verifyResult {result innerIterations} {
    set expect [dict create 15000 {46602 5213} 1500 {6102 5213} 150 {2052 5213} 15 {1647 5213} 1 {1605 5213}]
    if {![dict exists $expect $innerIterations]} {
        error "Havlak: no result for $innerIterations; the result is $result"
    }
    return [expr {$result eq [dict get $expect $innerIterations]}]
}

proc benchmark {innerIterations findLoopIterations parLoops} {
    set app [LoopTesterApp new]
    set result [$app main $innerIterations $findLoopIterations $parLoops 10 5]
    $app destroy
    return $result
}

for {set i 0} {$i < $iterations} {incr i} {
    set result [benchmark $innerIterations $findLoopIterations $parLoops]
    if {$parLoops == 10 && ![verifyResult $result $innerIterations]} { error "Havlak: wrong result $result" }
}
puts "Havlak [lindex $result 0] [lindex $result 1] ok"
