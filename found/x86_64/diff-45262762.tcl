# jit-fuzz: seed 45262762, mode tier2-default, compute limit 2000000, memory limit 164762, stress 0, first failed allocation 23
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a 4294967296; set d 11; set e -19; set f 2147483648; 
proc p0 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c -9223372036854775807; set d -2; 
  set c [llength $b]
  try {
    puts [list $c $p]
    if {$c < $c} {error oops}
    set b [incr f 0]
  } on error {m o} {puts "t1e $m [dict get $o -errorcode]"} on 3 {} {puts t1b} on 4 {} {puts t1c}
  set w2 0; while {$w2 < 31} {incr w2; {
    set f [expr {$w2 ne 15}]
    set d [expr {$w2 + 2}]
    set d [dict size $a]
    eval "set e $d"
  }}
  if {$d} {return -code ok fine}
  lset b 5 $f
  set b [yield $f]
  incr d 2147483648
  return [list $l $s $c]
}
proc p1 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a -2; set b +5; set d 4294967295; 
  unset f
  set f [expr {$e eq 1}]
  lappend a true $g0
  return [list $l $s {1 2 3}]
}
proc p2 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e 2; 
  incr d -4
  set e [llength $e]
  dict set dd {k 3} [expr {(11 == $c)}]
  set a [expr {$f eq $a}]
  set d [p0 -9223372036854775809 $e]
  set f 4294967295
  return [list $l $s $d]
}
set rc [catch {
    set a [string index $b -13]
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    set a 2
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 -2147483648 $b} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 [expr {($e != -1 ? ($a >= 4294967296 ? $e : -9223372036854775807) : (4294967296 && "true"))}] [llength $c] [list 4 0b101] 1e3} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 [llength $e] 2} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 [llength $c] -2 -14 [llength $e]} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"
p0 [list 1 -2] {1 2 3}

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 68
#   mem: 321611
#   output:
#   top 1 can't read "b": no such variable
#   topec TCL LOOKUP VARNAME b
#   topei can't read "b": no such variable
#   top 0 2
#   r0 1 can't read "b": no such variable
#   rec TCL LOOKUP VARNAME b
#   rei can't read "b": no such variable
#   r1 1 can't unset "f": no such variable
#   rec TCL UNSET VARNAME
#   rei can't unset "f": no such variable
#   r2 1 can't read "c": no such variable
#   rec TCL LOOKUP VARNAME c
#   rei can't read "c": no such variable
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 69
#   mem: 329971
#   output:
#   top 1 can't read "b": no such variable
#   topec TCL LOOKUP VARNAME b
#   topei can't read "b": no such variable
#   top 0 2
#   r0 1 can't read "b": no such variable
#   rec TCL LOOKUP VARNAME b
#   rei can't read "b": no such variable
#   r1 1 can't unset "f": no such variable
#   rec TCL UNSET VARNAME
#   rei can't unset "f": no such variable
#   r2 1 can't read "c": no such variable
#   rec TCL LOOKUP VARNAME c
#   rei can't read "c": no such variable
#   
