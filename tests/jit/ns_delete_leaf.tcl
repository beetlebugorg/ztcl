# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# Differential test: the destroy of an object deletes its namespace. A
# namespace with no child, no command, and no ensemble takes the fast
# path of `namespace delete`; the others take the general path. The
# results are the same in both.
oo::class create C {
    variable a b
    constructor {} { set a 1; set b 2 }
    method ns {} { namespace current }
    method get {} { list $a $b }
}
set o [C new]
set ns [$o ns]
puts [$o get]
$o destroy
puts [list [namespace exists $ns] [info exists ${ns}::a] [info commands $o]]

# An unset trace on a variable of the object runs at the destroy.
set log {}
set o [C new]
set ns [$o ns]
trace add variable ${ns}::a unset [list apply {{n i op} {lappend ::log $op}}]
$o destroy
puts $log

# A link to a variable of the object reads nothing after the destroy.
set o [C new]
set ns [$o ns]
upvar #0 ${ns}::b lb
puts $lb
$o destroy
puts [catch {set lb} m]
puts [info exists lb]

# A command in the namespace of the object.
set o [C new]
set ns [$o ns]
proc ${ns}::helper {} { return h }
puts [${ns}::helper]
$o destroy
puts [list [namespace exists $ns] [info commands ${ns}::helper]]

# A child namespace of the object.
set o [C new]
set ns [$o ns]
namespace eval ${ns}::sub { variable z 3 }
$o destroy
puts [list [namespace exists ${ns}::sub] [info exists ${ns}::sub::z]]

# An ensemble of the namespace of the object.
set o [C new]
set ns [$o ns]
namespace eval $ns {
    proc one {} { return 1 }
    namespace export one
    namespace ensemble create -command ::ensOfObj
}
puts [ensOfObj one]
$o destroy
puts [info commands ::ensOfObj]

# A delete of the namespace ends the object.
set o [C new]
set ns [$o ns]
namespace delete $ns
puts [info commands $o]

# Many objects, made and destroyed in turns.
set keep {}
for {set i 0} {$i < 300} {incr i} {
    set x [C new]
    if {$i % 3 == 0} { lappend keep $x } else { $x destroy }
}
set sum 0
foreach x $keep { incr sum [lindex [$x get] 1] }
puts "[llength $keep] $sum"
foreach x $keep { $x destroy }

# A namespace that is no object keeps the general path.
namespace eval plain { variable v 1 }
namespace delete plain
puts [list [namespace exists plain] [info exists plain::v]]

# A destroy from the destructor of another object.
oo::class create Owner {
    variable kid
    constructor {} { set kid [C new] }
    destructor { $kid destroy }
    method kid {} { return $kid }
}
set w [Owner new]
set k [$w kid]
$w destroy
puts [info commands $k]
