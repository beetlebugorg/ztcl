# A seeded fuzzer of the command caches (ztcl#2469). Random steps
# define, rename, delete, import, alias, and shadow commands, make and
# destroy TclOO objects, start and end coroutines, and add traces. After
# each step the probes call each name from fixed sites, so a site cache
# that outlives a change gives another output. The output equals the
# output of tclsh 8.6, and a build with -Dcheck-caches checks each hit.
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# jit-diff-flags: --allow interp

set seed [expr {$argc > 0 ? [lindex $argv 0] : 2469}]
set steps [expr {$argc > 1 ? [lindex $argv 1] : 400}]

proc rnd {n} {
    set ::seed [expr {($::seed * 1103515245 + 12345) % 2147483648}]
    return [expr {($::seed >> 8) % $n}]
}
proc pick {list} { lindex $list [rnd [llength $list]] }

namespace eval a {}
namespace eval b {}
namespace eval b::c {}
set names {f g h a::f a::g b::f b::g b::c::f ::f Obj1 oo::Obj9 a::my}
set ver 0
set objs {}
set coros {}
set tv 0

oo::class create C {
    variable n
    constructor {} { set n 0 }
    method m {} { incr n; return "m$n" }
    method probe {} {
        set out {}
        foreach w {f g h my} {
            if {[catch {$w} r]} { set r "E:[lindex [split $r \"] 1]" }
            lappend out $r
        }
        lappend out [catch {f} r] $r [catch {g} r] $r [catch {my m} r] $r
        return $out
    }
}
oo::class create D {
    superclass C
    method m {} { return "D[next]" }
}

proc probe {} {
    set out {}
    lappend out [catch {f} r] $r [catch {g} r] $r [catch {h} r] $r
    lappend out [catch {a::f} r] $r [catch {b::f} r] $r [catch {Obj1} r] $r
    foreach w $::names {
        if {[catch {$w} r]} { set r "E" }
        lappend out $r
    }
    return $out
}
namespace eval a {
    proc probe {} {
        set out {}
        lappend out [catch {f} r] $r [catch {g} r] $r [catch {h} r] $r
        lappend out [catch {c::f} r] $r [catch {my} r] $r [catch {Obj1} r] $r
        foreach w {f g h c::f b::f} {
            if {[catch {$w} r]} { set r "E" }
            lappend out $r
        }
        return $out
    }
}
namespace eval b::c {
    proc probe {} {
        set out {}
        lappend out [catch {f} r] $r [catch {g} r] $r
        return $out
    }
}

proc gen {tag} {
    yield "$tag-start"
    while 1 { yield "$tag-[f]" }
}

proc step {i} {
    global names ver objs coros tv did
    set did {}
    switch [rnd 14] {
        0 - 1 {
            set n [pick $names]
            incr ver
            lappend did proc $n [catch {proc $n {} [list return "$n.$ver"]}]
        }
        2 {
            # A rename of an import (a::f, a::g) is left out: an import
            # of an import shares the command of its origin here, and
            # Tcl keeps a chain of imports.
            set from [pick [lsearch -all -inline -not -regexp $names {^a::[fg]$}]]
            set to [pick [concat $names {{}}]]
            lappend did rename $from $to [catch {rename $from $to}]
        }
        3 {
            set p [pick {{} ::b {::b ::b::c} ::b::c}]
            lappend did path $p
            namespace eval a [list namespace path $p]
        }
        4 {
            namespace eval b {namespace export *}
            set n [pick {f g}]
            lappend did import $n [catch {namespace eval a [list namespace import -force ::b::$n]}]
        }
        5 {
            set n [pick $names]
            set t [pick {f g a::f b::g}]
            lappend did alias $n $t [catch {interp alias {} $n {} list alias.$t}]
        }
        6 {
            lappend objs [[pick {C D}] new]
            lappend did new
        }
        7 {
            if {[llength $objs]} {
                set k [rnd [llength $objs]]
                [lindex $objs $k] destroy
                lappend did destroy $k
                set objs [lreplace $objs $k $k]
            }
        }
        8 {
            if {[llength $objs] && [rnd 2]} {
                lappend did objdefine [catch {oo::objdefine [pick $objs] method m {} [list return "own$ver"]}]
            } else {
                incr ver
                lappend did define
                if {[rnd 2]} {
                    oo::define C method m {} [list return "c$ver"]
                } else {
                    oo::define D method m {} "return d$ver\[next\]"
                }
            }
        }
        9 {
            set c co[incr ver]
            lappend did coroutine [catch {coroutine $c gen $c} r]
            lappend coros $c
        }
        10 {
            if {[llength $coros]} {
                set c [pick $coros]
                lappend did resume
                if {[catch {$c} r]} { set coros [lsearch -all -inline -not $coros $c] }
            }
        }
        11 {
            if {[rnd 2]} {
                trace add variable ::tv write {apply {args {}}}
            } else {
                foreach t [trace info variable ::tv] { trace remove variable ::tv {*}$t }
            }
            incr tv
            lappend did trace
        }
        12 {
            lappend did Obj1 [catch {Obj1 destroy}] [catch {oo::class create Obj1 {method x {} {}}}]
        }
        13 {
            set n [pick {a::x b::c}]
            lappend did nsdelete $n [catch {namespace delete $n}]
            namespace eval b::c {}
            proc b::c::probe {} {
                set out {}
                lappend out [catch {f} r] $r [catch {g} r] $r
                return $out
            }
        }
    }
}

for {set i 0} {$i < $steps} {incr i} {
    step $i
    set line [list $i $did [probe] [a::probe] [b::c::probe]]
    foreach o [lrange $objs 0 3] {
        if {[catch {$o probe} r]} { set r "E" }
        lappend line $r
    }
    foreach c [lrange $coros 0 1] {
        if {[catch {$c} r]} { set r "E" }
        lappend line $r
    }
    puts $line
}
puts "objects [llength $objs] coroutines [llength $coros]"
