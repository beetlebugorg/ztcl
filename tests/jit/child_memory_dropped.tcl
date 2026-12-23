# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# jit-diff-flags: --allow interp --gc on
#
# The script of danslaughter2 (ztcl#2630). A child makes 11 or 12 MB, drops
# all of it, and ends its script. It holds next to nothing then, so a limit
# of 8 MB must not stop it. An old pointer in a frame of the caller of the
# child kept the dropped values, and that depends on the place of the frame:
# more locals in the caller move it, so each script runs in eight layouts.
# The original Tcl has no memory limit, so the expected output is written by
# hand.

proc under {i} { return [expr {![catch {$i eval {}} res] || $res ne "memory limit exceeded"}] }

# Another child makes and drops 10 MB under a limit of 5 MB, so ztcl collects.
proc collect {} {
    set h [interp create -safe]
    interp limit $h memory -value 5000000 -command {}
    for {set q 0} {$q < 100} {incr q} {
        catch {$h eval {apply {{} { set l {}; for {set k 0} {$k < 100} {incr k} { lappend l [string repeat x 1000] } }}}}
    }
    for {set n 0} {$n < 6 && ![under $h]} {incr n} {}
    interp delete $h
}

# Small values for the places of the dropped ones: strings appended to, locals, and calls 60 deep.
set small {
    apply {{} {
        for {set q 0} {$q < 8} {incr q} { set s [string repeat x 100]; append s y; unset s }
        set deep {{f n} {
            lassign {} a b c d e g h i j k l m o p q r s t u v w x y z
            list $n $n $n $n $n $n $n $n $n $n $n $n $n $n $n $n $n $n $n $n $n $n $n $n $n $n $n $n $n $n $n $n
            if {$n} { apply $f $f [expr {$n - 1}] }
        }}
        apply $deep $deep 60
    }}
}

# 1 when the child I is under 8 MB in one of six looks.
proc look {i} {
    for {set n 0} {$n < 6} {incr n} {
        interp limit $i memory -value 64000000
        catch {$i eval $::small}
        collect
        interp limit $i memory -value 8000000
        if {[under $i]} { return 1 }
    }
    return 0
}
set body {
    set i [interp create -safe]
    interp limit $i memory -value 64000000
    set code [catch {$i eval $script} res opts]
    set ok [look $i]
    interp delete $i
    return $ok
}
set scripts {
    "an array dropped"   {foreach c {a b c d e f g h i j k l} { set l($c) [string repeat $c 900000] }; array unset l}
    "a string dropped"   {set s {}; for {set i 0} {$i < 12000} {incr i} { append s [string repeat x 1000] }; unset s}
    "nothing dropped"    {set a 1}
}
foreach {name script} $scripts {
    set stopped($name) 0
    foreach more {0 1 2 3 4 5 8 11} {
        set locals ""
        for {set n 0} {$n < $more} {incr n} { append locals "set more$n $n\n" }
        proc once {script} $locals$body
        for {set r 0} {$r < 2} {incr r} { if {![once $script]} { incr stopped($name) } }
    }
    puts "$name: $stopped($name) of 16 children stopped"
}
