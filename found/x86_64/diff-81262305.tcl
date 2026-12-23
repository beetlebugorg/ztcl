# jit-fuzz: seed 81262305, mode tier2-default, compute limit 2000000, memory limit 158888, stress 0, first failed allocation 7
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set b 15; set c 2147483647; set d 0b101; set e 11; set f 2147483647; 
proc p0 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c -1; set d -2; set e 6; set f 2147483648; 
  global g0 g1; incr g0; set f $g1
  set f [dict exists $dd k1]
  return [list $l $s [list 0x10 1e300]]
}
proc p1 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e 9223372036854775806; set f 4611686018427387904; 
  set d [expr {$f | $a}]
  incr c 9223372036854775806
  set c $d
  set w1 0; while {$w1 < 8} {incr w1; {
    set e [p0 $a [expr {$d}]]
    if {min($d, (-4 + 14))} break
    lappend l $a
  }}
  puts [expr {(-2147483648 & -18)}]
  if {[string length $d] > 0} {
    set e [expr {$a != $e}]
    set a [lindex $a -9]
  }
  lappend a $f
}
set rc [catch {
    set d [lindex $a 3]
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    set p [expr {"10"}]
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    set d 1.5
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 no abc} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 $f 0x10 $b $d} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 -9223372036854775807 [expr {double((4294967296 | -3))}]} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 $d [list +5 -0.0] [expr {$e}] $e} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 57
#   mem: 304974
#   output:
#   top 1 can't read "a": no such variable
#   topec TCL LOOKUP VARNAME a
#   topei can't read "a": no such variable
#   top 0 10
#   top 0 1.5
#   r0 0 {1 2 3} {} {0x10 1e300}
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 58
#   mem: 313334
#   output:
#   top 1 can't read "a": no such variable
#   topec TCL LOOKUP VARNAME a
#   topei can't read "a": no such variable
#   top 0 10
#   top 0 1.5
#   r0 0 {1 2 3} {} {0x10 1e300}
#   
