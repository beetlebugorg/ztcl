# jit-fuzz: seed 23261619, mode jit-t0, compute limit 2000000, memory limit 202950, stress 32, first failed allocation 37
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a -16; set b -15; set c 9223372036854775807; set d -9223372036854775808; set e -2147483648; set f 7; 
proc p0 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d -12; set e 2.0; set f 4294967296; 
  set a [expr {$e + $c}]
  foreach {d f c} {1e308 -1 0} {
    lset l 9223372036854775807 $d
  }
  lappend l $b
  set f [string length $a]
  foreach {b b b} {-2147483648 {x y z w} 4294967296 9223372036854775807 {a b} {1 2 3} -13 abc 9223372036854775807 {x y z w} +5 007} {
    foreach {e b e} {0.1 0x10} {
      set q [expr {(((2147483647 < -2) ^ $c) ** 4)}]
      eval "set c $f"
      set f [lassign $l d f]
    }
    set c [expr {$b / $c}]
    if {$d} continue
  }
  set b [incr e 1]
  switch -exact -- $e {
    7 {
      try {
        set d [expr {$d + $b}]
        set c [lassign $l c e]
      } on error {m o} {puts "t1e $m [dict get $o -errorcode]"} on 3 {} {puts t1b} on 4 {} {puts t1c}
    }
  }
  set f [yield $d]
}
proc p1 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a -2; set b 1.5; set c 3037000500; set d 2147483648; set e 2147483648; set f 18; 
  lset l $c $e
  uplevel #0 {incr ::tc}
  puts "v $f"
  set d $b
  foreach {d e} {-9223372036854775809 -9223372036854775808 -2147483648 9223372036854775808 0 0b101 -1e-5 -19 +5 007 0b101 {} -9223372036854775807 4294967295 1e3 6 -0 -9223372036854775809 abc -6 -7 1e300} {
    break
  }
  dict incr b k1 1
  set b [expr {0}]
  lappend c [list 2147483647 20]
  for {set i2 0} {$i2 < 27} {incr i2} {
    set rc [catch {
      lappend b {}
      set f [string length $e]
    } m]; puts "c3 $rc $m"; if {$rc == 1} {puts "c3ec $::errorCode"; puts "c3ei [lindex [split $::errorInfo \n] 0]"}
    set p [expr {(+($d * $i2) ne (bool(16) >= 3.0e2))}]
    incr d 9223372036854775807
    if {$i2 <= $b} {return -code 1 one}
  }
  return [list $l $s [llength $d]]
}
proc p2 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e {a {b c}}; set f 2147483647; 
  append a $b [expr {1e308}] 4294967296
  for {set i4 25} {$i4 > 0} {incr i4 -1} {
    set a [lassign $a a b]
    set e [p1]
    set a [p0 $i4 -0 -9223372036854775808]
    set d [dict get $dd k0]
  }
  uplevel #0 {incr ::tc}
  lappend a $g0
  set c [lset l $e [llength $d]]
  lappend l -12
  return [list $l $s $a]
}
proc p3 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b abc; set d -1; set e 1e308; set f 14; 
  set e [expr {($f % $f)}]
  switch -exact -- $d {
    true {
      set q [expr {((($b < $b ? $e : $c) ne $b) || (abs($d) - (4294967296 | -9223372036854775809)))}]
    }
    4294967296 {
      puts "v $d"
    }
    true {
      set q [expr {$c}]
    }
  }
  set d [dict exists $a k1]
  lassign $a c c
  return [list $l $s -16]
}
set rc [catch {p0 0 1e3 [llength $a]} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 $e $d 0b101 -20} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 $f} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 2.0 [list {} 6] [expr {-16}]} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 $e -9223372036854775808 $f no} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 $b} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 111
#   mem: 401820
#   output:
#   r0 1 bad index "9223372036854775807": must be integer?[+-]integer? or end?[+-]integer?
#   rec TCL VALUE INDEX
#   rei bad index "9223372036854775807": must be integer?[+-]integer? or end?[+-]integer?
#   r1 1 list index out of range
#   rec TCL OPERATION LSET BADINDEX
#   rei list index out of range
#   r2 1 list index out of range
#   rec TCL OPERATION LSET BADINDEX
#   rei list index out of range
#   r3 0 {1 2 3} {} -16
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 93
#   mem: 400029
#   output:
#   r0 1 bad index "9223372036854775807": must be integer?[+-]integer? or end?[+-]integer?
#   rec TCL VALUE INDEX
#   rei bad index "9223372036854775807": must be integer?[+-]integer? or end?[+-]integer?
#   r1 1 list index out of range
#   rec TCL OPERATION LSET BADINDEX
#   rei list index out of range
#   r2 1 list index out of range
#   rec TCL OPERATION LSET BADINDEX
#   rei list index out of range
#   
