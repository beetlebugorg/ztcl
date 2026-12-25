# A loop that reads a list by its counter, and changes the list, the
# counter, or the end of the loop through another name of the variable.

proc shorter {n short link} {
    set l [lrepeat $n 7]
    if {$link} {upvar 0 l b}
    set past 0
    for {set i 0} {$i < $n} {incr i} {
        set x [lindex $l $i]
        if {$i == 3000} {set b $short}
        if {$i > 3000 && $x ne {}} {incr past}
    }
    return "$past [llength $l]"
}
foreach link {0 0 1 1 0} {puts "shorter $link: [shorter 4000 [list a b] $link]"}

proc other {n data link} {
    set l [lrepeat $n 7]
    if {$link eq "i"} {upvar 0 i j} elseif {$link eq "n"} {upvar 0 n j}
    set past 0
    set done 0
    for {set i 0} {$i < $n} {incr i} {
        set x [lindex $l $i]
        if {$i < 0 || $i >= 4000} {if {$x ne {}} {incr past}}
        if {$i == 3000 && $done == 0} {
            set done 1
            set j [lindex $data 0]
        }
    }
    return "$past $i $n"
}
set less [list [expr {-40}] a]
set more [list [expr {4000 + 40}] a]
puts "no link: [other 4000 $less -]"
puts "no link: [other 4000 $less -]"
puts "counter: [other 4000 $less i]"
puts "end: [other 4000 $more n]"
puts "no link: [other 4000 $more -]"

# The same at the top level, where a loop finds each variable by its name.
set n 4000
set l [lrepeat $n 7]
set short [list a b]
upvar 0 l b
set past 0
for {set i 0} {$i < $n} {incr i} {
    set x [lindex $l $i]
    if {$i == 3000} {set b $short}
    if {$i > 3000 && $x ne {}} {incr past}
}
puts "top level: $past [llength $l]"

# Two variables of a compiled loop get one value.
set v 0
set w 0
for {set r 0} {$r < 4} {incr r} {
    if {$r == 2} {
        unset w
        upvar 0 v w
    }
    set v 0
    set w 0
    for {set i 0} {$i < 4000} {incr i} {incr v; incr w}
    puts "two names $r: $v $w"
}
