# The delete of the namespace of an object drops it from each namespace
# path that names it, and the delete of other objects leaves each path.
oo::class create C {
    method ns {} { namespace current }
}
set objs {}
for {set i 0} {$i < 20} {incr i} { lappend objs [C new] }
set target [[lindex $objs 5] ns]
namespace eval q {}
namespace eval q [list namespace path [list :: $target]]
puts [string map [list $target T] [namespace eval q {namespace path}]]
foreach o [lrange $objs 0 4] { $o destroy }
puts [string map [list $target T] [namespace eval q {namespace path}]]
[lindex $objs 5] destroy
puts [string map [list $target T] [namespace eval q {namespace path}]]
foreach o [lrange $objs 6 end] { $o destroy }
puts [string map [list $target T] [namespace eval q {namespace path}]]
proc p {} {
    set o [C new]
    namespace eval ::r [list namespace path [$o ns]]
    $o destroy
    namespace eval ::r {namespace path}
}
namespace eval r {}
puts [p]
