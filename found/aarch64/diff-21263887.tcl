# jit-fuzz: seed 21263887, mode tier2-default, compute limit 2000000, memory limit 222364, stress 0, first failed allocation 2
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a 2; set b 1; set c -2; set d -2147483649; set e 9223372036854775806; set f 3037000500; 
proc p0 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b 0; set c 0; set e -9223372036854775808; set f 7; 
  switch -exact -- $d {
    10 {
      if {"10"} {
        set a [incr a 7]
        append s no [llength $c] {1 2 3}
        set c $e
      } elseif {$a <= $f} {
        incr e 20
      }
      set e [apply {{a {b 2}} {
        if {[string length $a] > 1} {return -code error bad}
        lappend b $f
        dict set dd k1 7
      }} 4294967295]
    }
    -2 {
      if {$d < $c} {return -code 7 seven}
    }
    default {
      for {set i1 0} {$i1 < 49} {incr i1} {
        incr a
        lappend c $i1
        set d [expr {$b <= $i1}]
      }
      unset b
    }
  }
  if {$a <= $e} {error oops}
  dict incr dd k0
  eval "set b $b"
  set w2 0; while {$w2 < 36} {incr w2; {
    set e [dict get $dd k1]
    if {$c < -9223372036854775807} continue
    lappend a [expr {$d}]
    set b [string length $d]
  }}
  lset a $f [expr {(-2 != (-2 > $d))}]
  puts [expr {(($b & 4611686018427387904) ** 2)}]
  set f $e
  set c [lindex $a 1]
  return [list $l $s [llength $a]]
}
proc p1 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d 3; set e true; set f 2; 
  set c [string length $f]
  set e [expr {(((-9223372036854775808 eq $d) ^ ($e > -2147483649)) ^ $f)}]
  set c [append s $e -2147483648 $a]
  set d [expr {$c - -16}]
  try {
    switch -exact -- $d {
      -1e-5 {
        set f 7
      }
      -1e-5 {
        set c [expr {$a}]
      }
      {x y z w} {
        set e [expr {1}]
      }
    }
  } on error {m o} {puts "t3e $m [dict get $o -errorcode]"} on 3 {} {puts t3b} on 4 {} {puts t3c}
  uplevel 1 {set g0 [expr {$g0 + 1}]}
  foreach {a f e} $f {
    set e [apply {{a {b 2}} {
      set a -0
      set d [yield $b]
      set d [dict size $a]
    }} $e]
    set c [expr {abs(-($e > $d))}]
  }
  return [list $l $s $b]
}
proc p2 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c 9223372036854775808; set d 3.0e2; set e 3037000500; set f -10; 
  set d [dict exists $dd k2]
  rename p1 p1_r; set c [info commands p1*]; rename p1_r p1
  return [list $l $s $a]
}
proc p3 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a -9223372036854775808; set c 5; set d -2; set f -17; 
  incr d 2147483648
  foreach {c c d} {abc 0b101 2 {a b} { 12 } 19 {a {b c}} -2 9223372036854775808 abc 007 -0 7 -2147483648 -7} {
    set p [expr {$c}]
    set c [apply {{a {b 2}} {
      for {set i4 0} {$i4 < 1} {incr i4} {
        eval "set b $a"
      }
      set p [expr {$e}]
    }} -2147483648]
    dict incr b k0
    foreach {a a e} $a {
      if {$d > 3037000500} {
        if {(-3 < ($f eq $d))} {return -code 1 one}
        dict set dd k0 [list -0 4294967296]
      }
      set a [expr {$c | 1}]
      lappend c [list -7 no]
      set f 14
    }
  }
  incr d $c
  switch -exact -- $a {
    0.1 {
      set w5 0; while {$w5 < 25} {incr w5; {
        lappend l $w5
        append s $w5
      }}
      if {$c < $d} {return -code break}
    }
    -1 {
      set c [expr {(--0.0 != ($b - $a))}]
      upvar #0 s u; set e [info exists u]
    }
    +5 {
      lappend b $c
      for {set i6 0} {$i6 < 29} {incr i6} {
        puts "v $i6"
      }
    }
    default {
      foreach {e c} {-0.0 {a b} 13 no -9223372036854775808 -10 +5 1} {
        if {$d >= 2147483648} continue
        if {$b < $a} {return $b}
        dict set dd k0 [expr {4611686018427387904}]
      }
    }
  }
  set c [list [expr {1}] +5 9223372036854775807 4294967295]
  lappend a [expr {~-2}]
  set e [expr {$a | $c}]
  return [list $l $s -9223372036854775807]
}
proc p4 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b 4611686018427387904; set c -20; set d 2147483648; set e 2; set f 7; 
  uplevel #0 {incr ::tc}
  incr d 2147483648
  set b [string length $f]
  set c 1e308
  set f [string index $e end-1]
}
proc p5 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d -2147483649; set e 9223372036854775807; set f 1; 
  dict incr dd k1 -9223372036854775807
  set e [expr {$b}]
  incr e -2147483649
  puts "v $b"
  foreach {b b e} {true {a {b c}}} {
    set w7 0; while {$w7 < 5} {incr w7; {
      upvar #0 s u; set b [info exists u]
      switch -exact -- $c {
        2.0 {
          set e [lset l 4 [expr {($d < $a ? $f : ($w7 > "10"))}]]
        }
        7 {
          set e [p2 [list no 1e3] $d]
        }
        default {
          dict set dd k1 $w7
        }
      }
      switch $b {
        4294967295 {
          incr f $w7
          set p [expr {((($w7 >= 11 ? $c : $w7) * ($w7 || $e)) ** 3)}]
        }
      }
      set a [p4]
    }}
  }
  if {[string length $f] > 1} {return [expr {((2147483648 || "007") || (1e300 >= 20))}]}
  for {set i8 45} {$i8 > 0} {incr i8 -1} {
    foreach {e e d} $f {
      set e [llength $a]
      puts "v $f"
    }
    set c [dict size $dd]
  }
  if {$f == $f} {
    if {$e > $f} {
      set d [lindex $b $b]
      set a [expr {$e - 3037000500}]
      set d [apply {{a {b 2}} {
        dict incr b k2 2
        set c [incr c -14]
      }} [list -6 007]]
    } else {
      set d [expr {$e != $b}]
      if {$b > $f} {
        incr c
      } else {
        set q [expr {$b}]
      }
    }
    foreach {b f c} {{} 2.0 1e300 true 0.1 9223372036854775806 3037000500 -9223372036854775809 -1 0b101 0x10 abc -0 -9223372036854775807 2147483647 -1e-5 0b101 007 -1e-5 -1e-5} {
      set a [expr {$e - $e}]
      set a [p3]
    }
  } elseif {$a <= 9223372036854775807} {
    lassign $a f d
  }
  eval {incr a}
}
set rc [catch {p0 $f} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 9223372036854775807 7 1e3} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 2.0 2.0} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p5 $d $a $c} m]; puts "r5 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 $d} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 0x10 abc $d} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 -1 $b} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p5 $b $b [list 2.0 007]} m]; puts "r5 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 84
#   mem: 411286
#   output:
#   r0 1 can't read "d": no such variable
#   rec TCL READ VARNAME
#   rei can't read "d": no such variable
#   r1 1 can't use non-numeric string as operand of "-"
#   rec ARITH DOMAIN {non-numeric string}
#   rei can't use non-numeric string as operand of "-"
#   r2 0 {1 2 3} {} 2.0
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 84
#   mem: 431934
#   output:
#   r0 1 can't read "d": no such variable
#   rec TCL READ VARNAME
#   rei can't read "d": no such variable
#   r1 1 can't use non-numeric string as operand of "-"
#   rec ARITH DOMAIN {non-numeric string}
#   rei can't use non-numeric string as operand of "-"
#   r2 0 {1 2 3} {} 2.0
#   
