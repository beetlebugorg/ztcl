# jit-fuzz: seed 46267437, mode jit-t0, compute limit 2000000, memory limit 171624, stress 0, first failed allocation 14
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a 2.0; set b 2; set c 4294967296; set d 2.0; set e 4294967295; set f 7; 
proc p0 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d -9223372036854775807; set e -9223372036854775808; set f -1; 
  uplevel #0 {incr ::tc}
  set e [expr {$e % $a}]
  try {
    set b [append s 11]
    puts [expr {max(2.0, (2147483648 && $d))}]
    incr b
  } on error {m o} {puts "t1e $m [dict get $o -errorcode]"} on 3 {} {puts t1b} on 4 {} {puts t1c} finally {puts t1f}
  set b [expr {(~-3 + $c)}]
  set c [string index $b $e]
  for {set i2 0} {$i2 < 11} {incr i2} {
    for {set i3 0} {$i3 < 1} {incr i3} {
      set d $c
      set f [expr {($i2 eq (($e && $c) && (9223372036854775808 ne $i2)))}]
      dict incr b k0
      try {
        incr a 7
        set a [expr {($i2 eq (sqrt($i2) || (1e308 != $i3)))}]
      } on error {m o} {puts "t4e $m [dict get $o -errorcode]"} on 3 {} {puts t4b} on 4 {} {puts t4c} finally {puts t4f}
    }
    set d [lassign $l a d]
    set c [expr {$a <= $e}]
    incr c 9223372036854775807
  }
  upvar #0 g0 u; set e [info exists u]
  try {
    lappend l [expr {$f}]
    set a [llength $b]
  } on error {m o} {puts "t5e $m [dict get $o -errorcode]"} on 3 {} {puts t5b} on 4 {} {puts t5c}
  set c [lindex $b 0]
}
proc p1 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a 0x10; set b -6; set c -9223372036854775809; set e 14; set f -20; 
  if {$b > $e} {return [expr {-4}]}
  incr c -6
  incr d 18
  return [list $l $s 0.1]
}
proc p2 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d -13; set f 3037000500; 
  set f [string length $a]
  set a [expr {((max($e, "0x10") % ($c % "no")) ne (1.5 && ~-9223372036854775808))}]
  foreach {c} {-13 3037000500 1 2147483647 -2147483648 2147483648 {1 2 3} 2 0.1} {
    lassign $l f e f
    for {set i6 6} {$i6 > 0} {incr i6 -1} {
      foreach {e a f} $d {
        if {$a <= 7} {return +5}
      }
      uplevel 1 {set g0 [expr {$g0 + 1}]}
      lappend a -11
      set q [expr {(((2147483647 && -10) + $b) ? -9223372036854775809 : (1e300 ** 4))}]
    }
    for {set i7 0} {$i7 < 6} {incr i7} {
      rename p1 p1_r; set a [info commands p1*]; rename p1_r p1
      incr c $c
    }
    if {((-0.0 || $d) > ~$a)} {error msg {} {MY ERR}}
  }
  return [list $l $s true]
}
proc p3 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b 7; set d -9; set e -1e-5; set f 3037000500; 
  uplevel #0 {incr ::tc}
  set b [append s [llength $c] {x y z w} $f]
  set a [apply {{a {b 2}} {
    set rc [catch {
      set q [expr {$f}]
    } m]; puts "c8 $rc $m"; if {$rc == 1} {puts "c8ec $::errorCode"; puts "c8ei [lindex [split $::errorInfo \n] 0]"}
  }} no]
  set p [expr {$d}]
  eval [list set d 9223372036854775806]
  set w9 0; while {$w9 < 14} {incr w9; {
    rename p2 p2_r; set e [info commands p2*]; rename p2_r p2
    if {$f >= 4294967296} {
      if {(-2147483649 != $c)} {
        append a $c [list 0b101 1e308] -1
        set a [lindex $l $w9]
      } else {
        lassign $l a c
        incr b 3037000500
      }
      puts [list $e $s]
    } elseif {(max($w9, $w9) ** 2)} {
      set f [dict exists $dd k0]
      unset -nocomplain a
    }
  }}
  set b [yield $b]
  set a [dict get $dd {k 3}]
}
set rc [catch {p0 $d [expr {$b}]} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 1 $b -1e-5} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 $a} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 no [llength $f]} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 [expr {int(($d == $b))}] {a b} 4611686018427387904} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 [expr {int(("007" eq 11))}]} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 69
#   mem: 340780
#   output:
#   r0 1 can't use floating-point value as operand of "%"
#   rec ARITH DOMAIN {floating-point value}
#   rei can't use floating-point value as operand of "%"
#   r1 0 {1 2 3} {} 0.1
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 61
#   mem: 337701
#   output:
#   r0 1 can't use floating-point value as operand of "%"
#   rec ARITH DOMAIN {floating-point value}
#   rei can't use floating-point value as operand of "%"
#   r1 0 {1 2 3} {} 0.1
#   
