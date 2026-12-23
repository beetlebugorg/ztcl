# jit-fuzz: seed 33292840, mode tier2-default, compute limit 2000000, memory limit 178720, stress 0, first failed allocation 8
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set b 9223372036854775807; set c -10; set d -1; set e 18; set f -8; 
proc p0 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c 4611686018427387904; set d 11; set e 9223372036854775808; set f -2; 
  if {$b <= 6} {error {two words}}
  set c [llength $c]
  if {(-3 + (2.0 << 15))} {
    try {
      set p [expr {($f < 9223372036854775807)}]
      set w1 0; while {$w1 < 17} {incr w1; {
        lappend a [list 7 {x y z w}]
        set d [lindex $l 0]
        if {$a <= $w1} break
      }}
    } on error {m o} {puts "t2e $m [dict get $o -errorcode]"} on 3 {} {puts t2b} on 4 {} {puts t2c} finally {puts t2f}
    set f [lset l 3 1e3]
    dict set a k0 [list 8 +5]
  }
  set a [expr {$c & -3}]
  set w3 0; while {$w3 < 34} {incr w3; {
    if {$e == -1} {return $w3}
    append a true -10 $w3
  }}
  for {set i4 43} {$i4 > 0} {incr i4 -1} {
    switch -exact -- $a {
      -2 {
        set d [dict exists $a k0]
        incr a
      }
      { 12 } {
        if {5} {return $a}
        lassign $b f e b
      }
      default {
        set d [llength $b]
        global g0 g1; incr g0; set f $g1
      }
    }
  }
  set w5 0; while {$w5 < 26} {incr w5; {
    lappend b [llength $e] [llength $e]
    lappend b [list -15 -12]
    set f [string length $w5]
  }}
  set d [string length $b]
  set b $d
  return [list $l $s 1e3]
}
proc p1 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c 4294967296; set d true; set e 1; set f 9223372036854775808; 
  for {set i6 0} {$i6 > 0} {incr i6 -1} {
    if {$i6 >= 0} {
      uplevel 1 [list set g1 $d]
      foreach {c e e} {-1e-5} {
        set f [dict size $dd]
        set c [lindex $a -1]
        set c {1 2 3}
      }
      set w7 0; while {$w7 < 1} {incr w7; {
        uplevel #0 {incr ::tc}
      }}
    }
  }
  set e [expr {([string length $e] > 0 ? $f : ($e > -9223372036854775809))}]
  append a [expr {9223372036854775807}] [llength $e] {x y z w}
  foreach {b e} $d {
    dict set dd k1 007
    set p [expr {($e % (($b % $b) == ($e >= 9223372036854775807)))}]
    set f [llength $b]
    puts [expr {$f}]
  }
  set q [expr {((-$f eq ($d * 2147483648)) != (("007" == $e) ** 1))}]
  set f $c
  for {set i8 0} {$i8 < 30} {incr i8} {
    if {$f != $b} continue
    foreach {f} $a {
      dict set dd k0 abc
      set f [yield $b]
    }
    foreach {d c d} {{} -8} {
      set d [llength $a]
      set d -1
    }
    if {[string length $c] > 2} {return -code error -errorcode {MY CODE} coded}
  }
  set e $a
  return [list $l $s $a]
}
proc p2 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b no; set c -17; set d -13; set e 2; set f -0.0; 
  puts [expr {($a ^ ($f != (9223372036854775807 eq $d)))}]
  incr f 7
  puts [list $f $s]
  lappend l $e [list 1e300 0]
  foreach {a} $f {
    set f 2147483648
  }
  set f { 12 }
  set d [llength $d]
  return [list $l $s $b]
}
proc p3 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c 4611686018427387904; 
  foreach {d} {0.1 1e308 -2147483649 -15 {} 2147483647 {1 2 3} -9223372036854775809 0x10 2147483648 -2147483648 007 -1 15 -2} {
    set a [llength $b]
    if {$c == 20} continue
    switch -exact -- $f {
      {a {b c}} {
        set b [list 0b101 $a $d -0]
        set f [dict get $a k1]
      }
      2 {
        incr c 1
        unset d
      }
      default {
        incr b $f
        set f [string length $d]
      }
    }
  }
  set e [p1 $b 4294967295]
  set a $f
  set rc [catch {
    switch $f {
      9 {
        set p [expr {(($e >= ($e + $e)) - ~(9223372036854775806 <= $c))}]
      }
      0 {
        set b [append s 2147483647 $a]
        eval {incr b}
      }
      007 {
        set a [dict exists $a k2]
        append s 8 $b
      }
      default {
        set e [incr e -2147483648]
      }
    }
    set d $b
    set f [p0 [expr {(sqrt("a b") | 1)}] $c]
  } m]; puts "c9 $rc $m"; if {$rc == 1} {puts "c9ec $::errorCode"; puts "c9ei [lindex [split $::errorInfo \n] 0]"}
  return [list $l $s -2]
}
proc p4 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c -6; set e -4; set f 2147483647; 
  lappend c 11
  set e [llength $c]
  if {$d <= $d} {return -code continue}
  set f [string length $b]
  puts [list $a $dd]
  set e [expr {("no" / (($b <= "") + !$f))}]
  return [list $l $s $f]
}
proc p5 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b -5; set c -19; set d { 12 }; set e -9223372036854775808; set f 3037000500; 
  set a [apply {{a {b 2}} {
    puts [expr {$f}]
    if {(($d / 2147483647) >= (-0.0 ** 4))} {
      set a [p1 [list 0x10 0b101] [llength $a]]
    }
  }} $a]
  set a [expr {$f % -2147483648}]
  puts "v $b"
  if {$a > -2147483648} {return -code break}
  set rc [catch {
    set f $g0
    set a [dict size $a]
  } m]; puts "c10 $rc $m"; if {$rc == 1} {puts "c10ec $::errorCode"; puts "c10ei [lindex [split $::errorInfo \n] 0]"}
  dict set a k2 {1 2 3}
  if {$e < $f} {return [llength $c]}
  return [list $l $s [expr {(($f eq -9223372036854775807) != 2)}]]
}
set rc [catch {p0 $c [expr {"no"}]} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 $d 9223372036854775807} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 -2 $c} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 [list 9223372036854775806 -2]} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p5 [expr {$a}]} m]; puts "r5 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 [llength $a] $c} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 $a [llength $a]} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 $d [expr {-9223372036854775809}]} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 -0} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p5 -14} m]; puts "r5 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 41
#   mem: 353556
#   output:
#   r0 1 can't use floating-point value as operand of "<<"
#   rec ARITH DOMAIN {floating-point value}
#   rei can't use floating-point value as operand of "<<"
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 41
#   mem: 353588
#   output:
#   r0 1 can't use floating-point value as operand of "<<"
#   rec ARITH DOMAIN {floating-point value}
#   rei can't use floating-point value as operand of "<<"
#   
