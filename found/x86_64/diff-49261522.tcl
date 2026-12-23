# jit-fuzz: seed 49261522, mode tier2-default, compute limit 2000000, memory limit 142816, stress 0, first failed allocation 17
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a 19; set b -1; set c 2147483647; set e {a {b c}}; 
proc p0 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c 15; set d -0; set e 4611686018427387904; set f 0x10; 
  set p [expr {bool(($c >= $c ? ($b eq "10") : -9223372036854775808))}]
  global g0 g1; incr g0; set e $g1
  set p [expr {-13}]
  if {$f < -12} {error msg {} {MY ERR}}
  set f [llength $f]
  set a [expr {(5 ^ 3.0e2)}]
  upvar #0 l u; set f [info exists u]
  set b [list 1.5 {}]
  set e [lindex $b 1]
  return [list $l $s $e]
}
proc p1 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b -10; set c -9223372036854775807; set e 3.0e2; set f 3037000500; 
  set c [p0 [list 3037000500 -5] $a]
  set e [dict size $dd]
  global g0 g1; incr g0; set f $g1
  set a [dict get $dd k1]
  return [list $l $s 9]
}
proc p2 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d 9223372036854775807; set e 2147483647; set f -8; 
  trace add variable c unset {apply {{n1 n2 op} {incr ::tc 100}}}
  set c [list 3037000500 {a {b c}} $g0 {a {b c}}]
  uplevel 1 [list set g1 $c]
  set a [list {a {b c}} -2147483649]
}
set rc [catch {
    set d [lindex $b 8]
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    eval [list set f $c]
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    set c [lindex $a 3]
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 -9223372036854775808 no} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 [expr {wide((9223372036854775808 <= -14))}]} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 {1 2 3} -18 -1} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 $b $a} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 {a {b c}}} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 2.0 $d [list no 1e3]} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"
p1 $f

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 35
#   mem: 277888
#   output:
#   top 0 
#   top 0 2147483647
#   top 0 
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 35
#   mem: 282152
#   output:
#   top 0 
#   top 0 2147483647
#   top 0 
#   
