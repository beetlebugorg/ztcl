# TCL_GLOBAL_ONLY of a variable: tests/cext/cxglob.c.
load $dir/cxglob.so
proc try {script} {
    set rc [catch {uplevel 1 $script} msg]
    puts "  $rc: $msg"
}
proc note {args} { puts "  trace $args level [info level] from [lindex [info level -1] 0]" }

puts {a local variable of the same name}
set v global
proc p {} {
    set v local
    try {cxglob get g v {}}
    try {cxglob set g v {} new}
    try {cxglob set ga v {} er}
    try {cxglob get {} v {}}
    puts "$v $::v"
    cxglob set {} v {} mine
    puts "$v $::v"
    cxglob unset g v {}
    puts "$v [info exists ::v]"
}
p

puts {no local variable}
proc q {} {
    cxglob set g made {} 1
    cxglob set g arr k 2
    puts "[info locals] $::made $::arr(k)"
    try {cxglob get g arr k}
    try {cxglob get g none {}}
    try {cxglob get g arr none}
    try {cxglob unset g none {}}
    try {cxglob set g arr {} 1}
}
q

puts {in a namespace}
namespace eval n {
    variable v inner
    cxglob set g v {} outer
    puts "$v $::v"
    puts [cxglob get g v {}]
}

puts traces
trace add variable v {read write unset} note
trace add variable arr {read write unset} note
proc r {} {
    set here 1
    cxglob set g v {} 5
    cxglob get g v {}
    cxglob set g arr k 6
    cxglob set {} ::v {} 7
    cxglob unset g v {}
    cxglob unset g arr {}
    puts [info locals]
}
r
set v 1
trace add variable v write {error denied ;#}
proc s {} { try {cxglob set g v {} 2} }
s
# The trace uses the frame of the caller, and the call goes on.
set w 1
trace add variable w write {apply {args {upvar 1 mine m; set m 9; global other; set other [info level]}}}
proc t {} {
    set mine 1
    cxglob set g w {} 2
    puts "$mine $::w $::other [info level]"
}
t
