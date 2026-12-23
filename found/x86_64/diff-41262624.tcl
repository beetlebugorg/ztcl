# jit-fuzz: seed 41262624, mode tier2-default, compute limit 2000000, memory limit 164401, stress 0, first failed allocation 14
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a -16; set b -9223372036854775807; set c 9223372036854775808; set d -9223372036854775809; set e 1; set f 4611686018427387904; 
proc p0 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a 7; set c 9223372036854775808; set d 1e308; set e -9223372036854775809; set f {1 2 3}; 
  set b -9223372036854775808
  set e [llength $l]
  set f 7
  if {$c > -2} {error x {custom info} {A B C}}
  switch -exact -- $f {
    0 {
      set c [expr {$b + 9}]
    }
    default {
      lassign $b c b
    }
  }
  return [list $l $s [llength $e]]
}
proc p1 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b 4294967295; set c 9223372036854775807; set d 4294967295; set e -1e-5; 
  set b [lindex $l end]
  set a [string length $f]
  set c [p0]
  set e $g0
  set d [expr {(-1 >= 2.0)}]
  set d 2
  set q [expr {((($c - 6) ne 4294967295) >= (-2147483649 ** 4))}]
  return [list $l $s [llength $d]]
}
proc p2 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d 5; set e 9223372036854775807; set f 0; 
  if {$a} {return -code 7 seven}
  upvar 1 g0 u; set c [info exists u]
  lappend l [list -0 2147483647] 1e3
  if {$f != -9223372036854775808} {return 6}
  switch -exact -- $f {
    {a b} {
      if {$a != $c} {
        set d $e
        upvar 1 g0 u; set f [info exists u]
        set a [dict exists $dd k0]
      } elseif {((-2147483648 | "+5") % (12 + "0x10"))} {
        incr a
        if {-12} {error oops}
      }
    }
    1e3 {
      set w1 0; while {$w1 < 36} {incr w1; {
        unset e
        puts [expr {(-13 + double($w1))}]
        set d [string length $d]
      }}
      append s -14 -2147483649 9223372036854775808
    }
  }
  return [list $l $s -20]
}
proc p3 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e -1; set f 19; 
  dict set a k0 $f
  set e [append s $b 0]
  return [list $l $s [expr {double((13 & 0.1))}]]
}
proc p4 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e 2147483647; set f 4294967296; 
  set c [string length $b]
  if {$a >= 9223372036854775807} {error oops}
  set f [dict exists $dd k2]
  set b {1 2 3}
  set f [dict get $dd k1]
  if {$a < -9223372036854775808} {return $e}
  if {$f > 4294967296} {return [expr {($e >= $a ? (1e308 % $e) : (-8 + $c))}]}
  foreach {b b a} $b {
    global g0 g1; incr g0; set a $g1
    set c [expr {($e / ($e - $f))}]
  }
  return [list $l $s $c]
}
set rc [catch {p0} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 $c $b [list -1 {a {b c}}] $a} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 [expr {4}] 4294967295 -2 $e} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 $c 3037000500 9223372036854775807 [list true {1 2 3}]} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 [llength $b] 4294967295 $c [expr {(($c eq $a) + ($d < 9223372036854775806))}]} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 64
#   mem: 324147
#   output:
#   r0 1 x
#   rec A B C
#   rei custom info
#   r1 1 can't read "f": no such variable
#   rec TCL READ VARNAME
#   rei can't read "f": no such variable
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 64
#   mem: 324115
#   output:
#   r0 1 x
#   rec A B C
#   rei custom info
#   r1 1 can't read "f": no such variable
#   rec TCL READ VARNAME
#   rei can't read "f": no such variable
#   
