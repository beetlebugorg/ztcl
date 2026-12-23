# jit-fuzz: seed 35279867, mode jit-default, compute limit 2000000, memory limit 193699, stress 32, first failed allocation 39
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a -20; set c 7; set d -1; set e 10; set f 9223372036854775806; 
proc p0 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b 3037000500; set c -18; set d 4611686018427387904; set e 7; set f {a b}; 
  puts [list $f $l]
  set e [string length $a]
  set c [string length $e]
  append s {x y z w} $b
}
proc p1 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d 2147483648; set e 2147483648; set f -2; 
  upvar #0 l u; set e [info exists u]
  incr d
  dict incr dd k1 9223372036854775806
  lset l 16 { 12 }
  set b [list $e]
  for {set i1 0} {$i1 < 41} {incr i1} {
    set c [string index $f end]
    set c [lindex $b 4294967295]
    if {$d != -16} {
      if {$c > $a} {return -code return up}
      incr a $i1
    } else {
      if {(!13 / 4294967296)} continue
    }
    set d [expr {1e308}]
  }
  append a $e $b
  switch -exact -- $b {
    1.5 {
      puts [expr {($f <= (($f >= 2) | ("no" > 4294967295)))}]
    }
    5 {
      incr e 9223372036854775806
      set w2 0; while {$w2 < 47} {incr w2; {
        append a 0b101
        append a $b {1 2 3}
      }}
    }
    4611686018427387904 {
      set c [list [llength $d]]
      try {
        set q [expr {($a * -12)}]
        puts "v $a"
        lappend b 2 $g0
      } on error {m o} {puts "t3e $m [dict get $o -errorcode]"} on 3 {} {puts t3b} on 4 {} {puts t3c}
    }
    default {
      if {$f != 4294967295} {
        set c [llength $c]
      }
      set d $e
    }
  }
  return [list $l $s $d]
}
proc p2 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a 9223372036854775808; set b -1; set c -2147483649; set d 12; set e 9223372036854775808; set f -17; 
  for {set i4 0} {$i4 < 37} {incr i4} {
    set a 2.0
    incr d $d
    for {set i5 0} {$i5 < 6} {incr i5} {
      break
      try {
        puts "v $d"
        incr b
      } on error {m o} {puts "t6e $m [dict get $o -errorcode]"} on 3 {} {puts t6b} on 4 {} {puts t6c} finally {puts t6f}
      if {$i4 > $i5} {return -code error bad}
    }
  }
  lappend l $c { 12 }
  uplevel 1 [list set g1 $b]
  lset a 11 $b
  set a [yield $d]
  global g0 g1; incr g0; set e $g1
  if {$f == $d} {error x {custom info} {A B C}}
  for {set i7 0} {$i7 < 26} {incr i7} {
    lappend b [list { 12 } 0.1]
  }
  for {set i8 0} {$i8 < 38} {incr i8} {
    break
  }
}
proc p3 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e 2147483648; set f 2; 
  set b [dict size $dd]
  set a 2147483647
  return [list $l $s [list -0 true]]
}
proc p4 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b -15; set e 2147483647; set f -2147483649; 
  set c 2147483647
  set b [list $g0]
  set c [string index $b end-1]
  incr b $f
  lappend a -3
  unset -nocomplain b
  if {$e > -1} {
    dict incr b k0
    foreach {e e} {1e308 {} 1.5 2 0 2147483648 -12 007 -9223372036854775809 -9223372036854775809 2147483648 4 2147483647 2.0 abc 0b101 2147483648 1 4611686018427387904 2 { 12 } -20 -8 -0 2147483647} {
      set b [incr a 6]
      lappend l +5
      rename lset _lset_s; proc lset args {tailcall _lset_s {*}$args}
        set f [expr {$d | 4294967296}]
        set p [expr {0}]
      rename lset {}; rename _lset_s lset
    }
    if {$d > $b} {
      set w9 0; while {$w9 < 20} {incr w9; {
        lset l $d $d
      }}
    }
  }
}
proc p5 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b -9223372036854775808; set c 2147483648; set d 4611686018427387904; set e -9223372036854775808; set f 9223372036854775806; 
  puts [expr {($b != 2147483648 ? 1 : 3037000500)}]
  if {$a != $c} {
    set l [list]
    set a {a b}
    if {$f == $b} {
      rename string _string_s; proc string args {tailcall _string_s {*}$args}
        puts [expr {abs(-2147483649)}]
        set c [p1 -2147483649 $c $d]
      rename string {}; rename _string_s string
      switch -exact -- $c {
        2.0 {
          set p [expr {(+($e + $a) > double(($f <= $d ? $c : 1.5)))}]
          set b [expr {sqrt(~~16)}]
        }
      }
    }
  }
  return [list $l $s 3.0e2]
}
set rc [catch {p0 [list -2147483648 1e300]} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 $e 2147483648 [llength $f]} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 [expr {bool(($d | $a))}] [list true no] $d [llength $b]} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p5 -9223372036854775808} m]; puts "r5 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 -2147483649} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 0x10 $c [expr {((-2147483649 % $c) / ($f != 3037000500))}]} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 abc [llength $c] 0b101 7} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p5 1e3} m]; puts "r5 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 63
#   mem: 380073
#   output:
#   {a b} {1 2 3}
#   r0 0 x y z w3037000500
#   r1 1 list index out of range
#   rec TCL OPERATION LSET BADINDEX
#   rei list index out of range
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 63
#   mem: 375777
#   output:
#   {a b} {1 2 3}
#   r0 0 x y z w3037000500
#   r1 1 list index out of range
#   rec TCL OPERATION LSET BADINDEX
#   rei list index out of range
#   
