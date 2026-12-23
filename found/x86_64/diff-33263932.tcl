# jit-fuzz: seed 33263932, mode jit-default, compute limit 2000000, memory limit 134114, stress 0, first failed allocation 32
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a -8; set b -1; set c {}; set e -0.0; set f -17; 
proc p0 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b 3037000500; set c 2147483648; set d -1e-5; set e 4294967296; set f 7; 
  set f [expr {([string length $c] > 0 ? "+5" : ($e + ($c / $a)))}]
  unset -nocomplain e
  switch $a {
    007 {
      set l [list $a 3.0e2 17 [expr {$d}]]
    }
    -9223372036854775809 {
      set rc [catch {
        set e [yield $f]
        incr d
        set f [expr {$e & $e}]
      } m]; puts "c1 $rc $m"; if {$rc == 1} {puts "c1ec $::errorCode"; puts "c1ei [lindex [split $::errorInfo \n] 0]"}
      incr f -2
    }
    default {
      incr b $d
    }
  }
  unset -nocomplain d
  dict incr b k2 9223372036854775807
  lappend b $f abc
  return [list $l $s $e]
}
proc p1 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set f 4611686018427387904; 
  set d 4294967296
  set a [expr {(((((-2147483649 + 2) * ("no" - $c)) ? $a : $d) - "true") + ($a <= (-1e-5 > 2147483648)))}]
  set f [expr {(-0.0 ne $c)}]
  lappend b [expr {($a && ($g0 < -1e-5))}] [expr {"007"}]
  eval [list set c [expr {(-9223372036854775809 + (-12 ne 9223372036854775806))}]]
  set a [yield $a]
  return [list $l $s $b]
}
proc p2 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c -3; set d 20; set e -9223372036854775809; set f -2; 
  if {$d > 7} {return [llength $d]}
  unset -nocomplain f
  set b [expr {$a + $c}]
  return [list $l $s $f]
}
proc p3 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c -1e-5; set d 6; set e 20; set f 4611686018427387904; 
  set a [string index $f $c]
  for {set i2 0} {$i2 < 38} {incr i2} {
    set f [lindex $l 0]
    append c [expr {("+5" ^ (4294967295 >= $f))}]
  }
  set c [expr {$c == $e}]
  lassign $l e d
  if {$a == $c} {
    lset a end {x y z w}
    if {$a <= $e} {error oops}
    for {set i3 0} {$i3 < 41} {incr i3} {
      incr f
      lappend c $b $i3
    }
  }
  puts [expr {($a ** 4)}]
  lappend a [expr {$f}]
  set a [lindex $c $f]
  set f [expr {($c ? 4611686018427387904 : $c)}]
}
proc p4 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d -10; set e {a {b c}}; set f 4294967295; 
  set rc [catch {
    global g0 g1; incr g0; set d $g1
    trace add variable e write {apply {{n1 n2 op} {incr ::tc}}}
    dict incr b k2
  } m]; puts "c4 $rc $m"; if {$rc == 1} {puts "c4ec $::errorCode"; puts "c4ei [lindex [split $::errorInfo \n] 0]"}
  if {$c < $c} {
    foreach {d} $d {
      dict incr dd {k 3} -1
      set c [p0 $f]
      incr d
    }
    switch -exact -- $e {
      -10 {
        set c [incr e -9223372036854775807]
        global g0 g1; incr g0; set c $g1
      }
      -0 {
        incr c $e
      }
      5 {
        unset f
        eval {incr a}
      }
      default {
        incr d
      }
    }
    puts "v $a"
  }
  set c [expr {max(("1e3" >= ~$f), $c)}]
  set e [expr {$b - $f}]
  incr e 2
  puts [list $c $l]
  if {$a >= -5} {return [expr {-9223372036854775807}]}
  incr a $b
  for {set i5 0} {$i5 < 48} {incr i5} {
    lset b $c -9223372036854775808
    lappend a [llength $d]
  }
  return [list $l $s $e]
}
set rc [catch {p0 {a b}} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 $c [list 1e300 1e308] $d 0.1} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 16 [list 19 1e3]} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 $c 3037000500} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 007 {} 007} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 1} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 $d 13 2.0 $b} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 9223372036854775808 $e} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 {1 2 3} [list 7 9223372036854775807]} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 $e $d -0.0} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 19
#   mem: 269328
#   output:
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 19
#   mem: 273624
#   output:
#   
