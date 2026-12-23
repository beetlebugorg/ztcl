# jit-fuzz: seed 55262558, mode tier2-default, compute limit 2000000, memory limit 174549, stress 32, first failed allocation 31
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a -1; set b -2147483649; set c 2147483648; set d 4611686018427387904; set f -2; 
proc p0 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c no; set d 0; set e -20; set f -4; 
  set c [incr d -2]
  set f [dict size $dd]
  dict set a k0 -1
  puts [expr {($b + $c)}]
  incr a $e
  set e [expr {$b}]
  set e $c
}
proc p1 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e 9223372036854775808; set f -9223372036854775809; 
  set d { 12 }
  set d [expr {(((12 - $e) ne $b) & ($b < 4611686018427387904 ? 0.1 : ($e != 5 ? $c : -2147483649)))}]
  set d [yield $c]
  set c [llength $l]
}
proc p2 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a -9223372036854775808; set b -20; set c -9223372036854775809; set d {1 2 3}; set e 3037000500; 
  puts [list $c $dd]
  puts [expr {(((-1 ne $d) != ($e * "10")) != ($f >= -2 ? $a : (4611686018427387904 + $d)))}]
  foreach {c b} {{a {b c}}} {
    if {$f < $d} {
      set c [p1 0x10 [list -1 10] 1e300 7]
      set a [list $e [llength $b] [expr {(($d < -20) - 0.1)}]]
    }
    puts [list $d $s]
    set c 3.0e2
    puts "v $b"
  }
  set p [expr {11}]
  incr f -2147483649
  set d [llength $c]
  incr d -2147483648
}
proc p3 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c 0; set d 0; set e 9223372036854775807; set f 1; 
  set c -2147483648
  if {"007"} {error x {custom info} {A B C}}
  return [list $l $s $c]
}
proc p4 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b 0; set c 2147483647; set d 2147483648; set e 3037000500; set f -9223372036854775807; 
  incr b 9223372036854775806
  set d [dict get $a k2]
  set b 2147483647
  set e $g0
  if {$f != 3037000500} {return $b}
  append s true 0b101
  if {$e <= -9223372036854775808} {
    for {set i1 0} {$i1 < 19} {incr i1} {
      if {$i1 <= $a} {return -code continue}
      switch $e {
        2 {
          set a [expr {($b >= $a ? ($c ne (1e308 - $a)) : $a)}]
        }
        default {
          set a [p2]
        }
      }
    }
  } elseif {$a >= $d} {
    set a [string length $e]
  } else {
    set e [incr e 16]
    set e [string index $f 4]
  }
}
set rc [catch {p0 [expr {(wide(-2147483648) - -2)}] 7} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 0.1 [llength $e] -0 4611686018427387904} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 {a {b c}} 3037000500} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 [expr {(($d eq 1e308) || ($e / 3037000500))}]} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 $d $c} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 [list 0x10 {x y z w}] true { 12 } true} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 [llength $b] -9223372036854775808} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 $b} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 72
#   mem: 345441
#   output:
#   r0 1 missing value to go with key
#   rec TCL VALUE DICTIONARY
#   rei missing value to go with key
#   r1 1 can't read "e": no such variable
#   rec TCL LOOKUP VARNAME e
#   rei can't read "e": no such variable
#   -9223372036854775809 {k0 1}
#   r2 1 can't read "f": no such variable
#   rec TCL READ VARNAME
#   rei can't read "f": no such variable
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 93
#   mem: 346447
#   output:
#   r0 1 missing value to go with key
#   rec TCL VALUE DICTIONARY
#   rei missing value to go with key
#   r1 1 can't read "e": no such variable
#   rec TCL LOOKUP VARNAME e
#   rei can't read "e": no such variable
#   -9223372036854775809 {k0 1}
#   r2 1 can't read "f": no such variable
#   rec TCL READ VARNAME
#   rei can't read "f": no such variable
#   r3 1 x
#   rec A B C
#   rei custom info
#   r4 1 can't read "e": no such variable
#   
