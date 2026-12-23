# jit-fuzz: seed 31283032, mode jit-default, compute limit 2000000, memory limit 200906, stress 32, first failed allocation 15
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a 3; set b 0b101; set c 2; set d -1; set e -0.0; 
proc p0 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b -2147483649; set c -14; set d 9223372036854775806; set e -2; 
  set e $g0
  uplevel #0 {incr ::tc}
  puts "v $c"
  puts "v $b"
  if {[string length $b] > 2} {
    set a 1
    set d [lindex $d end-1]
    set b 4294967296
  }
  unset b
  return [list $l $s $f]
}
proc p1 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b -9223372036854775809; set c 9223372036854775806; set d -7; set e -9223372036854775809; set f 2147483648; 
  lset l 2147483647 1e300
  set c [dict get $dd k1]
  set p [expr {(4611686018427387904 / -2147483648)}]
  try {
    global g0 g1; incr g0; set c $g1
  } on error {m o} {puts "t1e $m [dict get $o -errorcode]"} on 3 {} {puts t1b} on 4 {} {puts t1c}
  set a [incr d 3037000500]
  lassign $l e c
}
proc p2 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e {a {b c}}; 
  for {set i2 0} {$i2 < 45} {incr i2} {
    set d [dict exists $dd k2]
    set d [apply {{a {b 2}} {
      set q [expr {($e + ($e + ($f << 4)))}]
    }} -0.0]
    puts [list $c $p]
    incr f
  }
  set a [apply {{a {b 2}} {
    set a [lassign $b f c b]
    if {$a != 2147483647} {error oops}
    set q [expr {$f}]
  }} [list 1e3 3.0e2]]
  return [list $l $s [llength $f]]
}
proc p3 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b 4611686018427387904; set c -12; set d 0b101; set e 7; set f 2; 
  set e [expr {-2}]
  set f $d
  set p [expr {double(-2)}]
  set p [expr {+-$c}]
  trace add variable d write {apply {{n1 n2 op} {incr ::tc}}}
  set p [expr {(bool(($c - $c)) | ($c >= 4611686018427387904 ? (9223372036854775807 / 9223372036854775807) : "10"))}]
  for {set i3 0} {$i3 < 7} {incr i3} {
    trace add variable c read {apply {{n1 n2 op} {upvar 1 $n1 x; set x 1000}}}
    for {set i4 0} {$i4 < 5} {incr i4} {
      if {$a == $i3} continue
      if {$e > -2147483649} break
      if {$i3 >= $c} {
        puts "v $d"
      } else {
        incr c $a
      }
    }
    set f $a
    set f [expr {$i3 > 2}]
  }
  uplevel #0 {incr ::tc}
  set p [expr {($b != ((-2147483648 <= $b) ** 3))}]
  return [list $l $s $a]
}
proc p4 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a 11; set b 19; set c 18; set d -20; set e -2147483648; set f 4611686018427387904; 
  dict incr dd k2
  set p [expr {(wide($b) << 20)}]
  eval [list set d [expr {!(-9 + -8)}]]
  dict incr dd k0
  if {$a > $f} {
    puts [list $e $l]
    set a $e
  } elseif {($a != -3 ? -$a : $d)} {
    dict set dd k0 {a b}
    set b $d
  } else {
    set b [p3 [expr {($a != bool($c))}]]
    set rc [catch {
      set b [incr a 7]
      lset a $a $f
      lappend l $f -9223372036854775808
    } m]; puts "c5 $rc $m"; if {$rc == 1} {puts "c5ec $::errorCode"; puts "c5ei [lindex [split $::errorInfo \n] 0]"}
  }
  puts [expr {((($c >= $d ? $a : 7) != "1e3") || ((1e308 & $e) / ($c > $a)))}]
  set e [lindex $c 9223372036854775806]
  return [list $l $s -9223372036854775807]
}
set rc [catch {
    set d [dict get $dd {k 3}]
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 -2147483648} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 3037000500} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 -1 $e [llength $a] -2} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 -1} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 [expr {((-4 >= $e) + ($c + $a))}]} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 $e} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 {x y z w} $d [llength $a] [list 6 { 12 }]} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 [expr {$a}]} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 202
#   mem: 400576
#   output:
#   top 1 key "k 3" not known in dictionary
#   topec TCL LOOKUP DICT {k 3}
#   topei key "k 3" not known in dictionary
#   r0 1 can't read "g0": no such variable
#   rec TCL READ VARNAME
#   rei can't read "g0": no such variable
#   r1 1 list index out of range
#   rec TCL OPERATION LSET BADINDEX
#   rei list index out of range
#   r2 1 can't read "e": no such variable
#   rec TCL READ VARNAME
#   rei can't read "e": no such variable
#   r3 0 {1 2 3} {} -1
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 88
#   mem: 388937
#   output:
#   top 1 key "k 3" not known in dictionary
#   topec TCL LOOKUP DICT {k 3}
#   topei key "k 3" not known in dictionary
#   r0 1 can't read "g0": no such variable
#   rec TCL READ VARNAME
#   rei can't read "g0": no such variable
#   r1 1 list index out of range
#   rec TCL OPERATION LSET BADINDEX
#   rei list index out of range
#   r2 1 can't read "e": no such variable
#   rec TCL READ VARNAME
#   rei can't read "e": no such variable
#   
