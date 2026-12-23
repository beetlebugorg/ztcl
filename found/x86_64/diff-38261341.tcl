# jit-fuzz: seed 38261341, mode jit-default, compute limit 2000000, memory limit 164870, stress 0, first failed allocation 30
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a 9223372036854775808; set b 3037000500; set c 9223372036854775806; set d 13; set e -9223372036854775807; set f {}; 
proc p0 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b { 12 }; set d 0x10; set e 2147483647; 
  set e [llength $a]
  set e 7
  lappend c [llength $c] [llength $a]
  set b -2147483649
  set a [dict get $dd k2]
  return [list $l $s 11]
}
proc p1 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e 12; set f 9; 
  set d [p0 $f]
  global g0 g1; incr g0; set a $g1
  set q [expr {$e}]
  set c [llength $c]
  incr d 4611686018427387904
}
proc p2 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e 2147483648; 
  set f [p0 $c]
  try {
    global g0 g1; incr g0; set a $g1
    dict set dd k2 {x y z w}
  } on error {m o} {puts "t1e $m [dict get $o -errorcode]"} on 3 {} {puts t1b} on 4 {} {puts t1c}
  incr b $c
  set b [expr {((("+5" / -9) % ($f + $d)) & -2147483648)}]
  if {max(((($f < $f ? $c : $d) ^ $f) ? $e : $e), -2147483649)} {
    incr e 4294967296
  }
  if {((4611686018427387904 & $d) || ($f > 7))} {
    set b [lassign $b e d]
    set d [expr {$b & $a}]
  } elseif {$f < 1} {
    set q [expr {wide(!4294967295)}]
    if {$d != $a} {error msg {} {MY ERR}}
  } else {
    set b [expr {((2 || 1e300) ^ ((1.5 > 1.5) != (1e300 - $e)))}]
  }
  switch $f {
    -9223372036854775807 {
      if {$b < 7} {return -code 7 seven}
      if {((-1 == $d) ^ min($d, $e))} {
        incr c $c
      } else {
        set b [llength $l]
        lassign $l d d f
      }
    }
    default {
      lappend c $e $g0
    }
  }
  return [list $l $s {a b}]
}
proc p3 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c -9223372036854775808; set d -13; set e 7; set f 9223372036854775807; 
  incr e $c
  set a [expr {!abs($d)}]
  for {set i2 0} {$i2 < 15} {incr i2} {
    switch $a {
      -1 {
        dict set a k0 $f
      }
      default {
        incr c -9
        lset l end+1 -2
      }
    }
    if {$a < $e} {error msg {} {MY ERR}}
  }
  if {$a <= $a} {
    set b [incr a 3037000500]
    set c [lindex $d end-1]
    incr a -2147483649
  } else {
    for {set i3 19} {$i3 > 0} {incr i3 -1} {
      if {[string length $a] > 2} {error {two words}}
      switch $a {
        2147483647 {
          set f [incr f 9223372036854775808]
          set c [lassign $b d a d]
        }
        default {
          lset b end-1 $c
        }
      }
    }
    set c $e
  }
  incr b -9223372036854775807
  set f [apply {{a {b 2}} {
    dict incr b k2
    puts "v $c"
  }} -0]
  set f -15
}
set rc [catch {p0 $c} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 $b $a [expr {(($b - $c) / (" 12 " < $c))}] $a} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 true $e 3037000500 [expr {$a}]} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 $a [list 1.5 4294967295]} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 +5} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 0x10 [expr {$c}] $d $d} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 $c -2147483648 [list 9223372036854775808 9] true} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 $d -2} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 68
#   mem: 323488
#   output:
#   r0 1 can't read "c": no such variable
#   rec TCL READ VARNAME
#   rei can't read "c": no such variable
#   r1 1 can't read "c": no such variable
#   rec TCL READ VARNAME
#   rei can't read "c": no such variable
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 68
#   mem: 319192
#   output:
#   r0 1 can't read "c": no such variable
#   rec TCL READ VARNAME
#   rei can't read "c": no such variable
#   r1 1 can't read "c": no such variable
#   rec TCL READ VARNAME
#   rei can't read "c": no such variable
#   
