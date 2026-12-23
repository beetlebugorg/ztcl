# jit-fuzz: seed 50261987, mode jit-default, compute limit 2000000, memory limit 147798, stress 0, first failed allocation 38
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a -9223372036854775808; set b 7; set c 1; set d no; set e -17; set f -13; 
proc p0 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d no; set e 4294967296; set f no; 
  set c [lindex $a $d]
  try {
    incr d
    set f [apply {{a {b 2}} {
      set d [string index $c 0]
      try {
        set f [expr {-2}]
      } on error {m o} {puts "t1e $m [dict get $o -errorcode]"} on 3 {} {puts t1b} on 4 {} {puts t1c}
    }} [expr {($b < ($d != 10))}]]
  } on error {m o} {puts "t2e $m [dict get $o -errorcode]"} on 3 {} {puts t2b} on 4 {} {puts t2c} finally {puts t2f}
  incr c
  puts [expr {9223372036854775808}]
  set c { 12 }
  if {$c <= 9223372036854775806} {error oops}
  puts [expr {($d eq ($c ne (9 % 4611686018427387904)))}]
  return [list $l $s $e]
}
proc p1 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e -1; set f 7; 
  set c $f
  if {$f >= 1} {return [llength $e]}
  set e [apply {{a {b 2}} {
    lappend l {1 2 3}
  }} {1 2 3}]
  for {set i3 29} {$i3 > 0} {incr i3 -1} {
    set f [p0 [expr {2147483647}] -9223372036854775808]
  }
  foreach {a a b} $e {
    set w4 0; while {$w4 < 4} {incr w4; {
      for {set i5 0} {$i5 < 3} {incr i5} {
        set e [lindex $l end-1]
        set d [string index $a $d]
        lassign $b c d c
        incr c
      }
      if {(($e != $c ? $e : 7) * int(17))} {error {two words}}
    }}
  }
  try {
    if {$c >= 9223372036854775806} {error x {custom info} {A B C}}
    set b [dict get $dd k0]
    for {set i6 43} {$i6 > 0} {incr i6 -1} {
      eval "set d $d"
      set p [expr {(+$i6 << 49)}]
      lappend l 007
    }
  } on error {m o} {puts "t7e $m [dict get $o -errorcode]"} on 3 {} {puts t7b} on 4 {} {puts t7c}
  set a [incr a -8]
  dict set dd {k 3} $f
  return [list $l $s $c]
}
proc p2 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e -2147483648; set f 1.5; 
  set c [incr b -9223372036854775808]
  dict set a k2 2.0
  set a [string index $b 3]
  set f [expr {$b > -9223372036854775808}]
  global g0 g1; incr g0; set e $g1
  set d 2147483648
  return [list $l $s [list no 2.0]]
}
proc p3 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set f 9223372036854775807; 
  uplevel #0 {incr ::tc}
  for {set i8 0} {$i8 < 28} {incr i8} {
    set f [expr {$f eq -17}]
    for {set i9 0} {$i9 < 3} {incr i9} {
      if {(($a && -1e-5) && (1e300 && $d))} {
        set d [incr b 4294967295]
        set b $e
      } else {
        puts [expr {sqrt(+($b >= $i9 ? "10" : -13))}]
      }
    }
    if {sqrt($i8)} {
      if {$a <= -2} {
        set b [llength $l]
      } else {
        set a [llength $c]
      }
    }
    lappend l [llength $a]
  }
  if {$f < -1} {
    if {$a < $d} {return $d}
    set p [expr {(((4611686018427387904 ^ 4294967296) != 1.5) | ($f << 23))}]
    set d [string index $c 6]
  } elseif {$c != -2147483649} {
    set a [expr {("abc" eq "abc")}]
  }
  set c 1
  set c [expr {$c > $b}]
  puts "v $f"
  if {$d != 4294967296} {
    incr f $e
  }
  set c [lassign $l c e]
  set e [apply {{a {b 2}} {
    incr c
  }} 0.1]
  return [list $l $s $b]
}
set rc [catch {p0 [expr {$d}] $f} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 {x y z w} 2.0 {a b}} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 2 {a {b c}} 0 2147483647} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 [list 3037000500 -1e-5] $c 3.0e2 9223372036854775807} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 $a [llength $d]} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 9223372036854775806 [list -9223372036854775809 -2] [llength $f]} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 -2 $e $e [list -7 -9223372036854775808]} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 {} [expr {$f}] $b $c} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"
p3 $a 3.0e2 9223372036854775807 $d

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 28
#   mem: 292030
#   output:
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 21
#   mem: 290312
#   output:
#   
