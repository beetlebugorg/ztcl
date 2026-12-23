# jit-fuzz: seed 65261628, mode jit-t0, compute limit 2000000, memory limit 147742, stress 0, first failed allocation 5
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a 2147483648; set d -13; set f -13; 
proc p0 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b -9223372036854775808; set c {x y z w}; set d 1; set e 17; set f 18; 
  if {$b != $c} {
    set b [expr {$c ^ -2}]
  } else {
    incr d 9223372036854775808
    set f [string length $b]
  }
  set e [lindex $d 4]
  global g0 g1; incr g0; set d $g1
  foreach {d} {12 -0 4294967295 -12 1e300 0b101 -19 1 3.0e2 4294967295 4611686018427387904 -2147483649 1e3 0x10 -9223372036854775807 4611686018427387904 { 12 } {x y z w}} {
    if {$b < $e} {return -code 1 one}
    lset a $a [expr {($c != ("a b" > 7))}]
    set e [lindex $b $d]
  }
  return [list $l $s $b]
}
proc p1 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d 16; set e 4; set f 17; 
  set d [lset l -9223372036854775808 2.0]
  if {$b <= $c} {
    set f [expr {3037000500}]
    lappend l $d
    puts [expr {sqrt(((((9223372036854775806 eq "10") ne ($b - $a)) ? 4294967295 : $c) | -9223372036854775807))}]
  } else {
    foreach {c} {9223372036854775807 0 { 12 } +5 1 -2147483649} {
      dict set dd k0 14
    }
  }
  if {$e == 9223372036854775806} {
    dict incr dd k1 -1
    append s $e
  }
  trace add variable f write {apply {{n1 n2 op} {incr ::tc}}}
  set d $a
  set d [lindex $d $b]
  set c [dict size $dd]
  lassign $l e c
  upvar 1 a u; set a [info exists u]
  return [list $l $s true]
}
proc p2 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b -2147483648; set c -15; set d 4611686018427387904; set e true; 
  set a [expr {$b + $e}]
  dict incr dd k2
  set f [string length $c]
  if {[string length $d] > 3} {return -code continue}
  if {$b < $a} {error msg {} {MY ERR}}
  set f $e
  puts [expr {+~($b << 5)}]
  global g0 g1; incr g0; set d $g1
  set a [lassign $a b f]
  return [list $l $s 1e308]
}
set rc [catch {
    dict incr dd k2
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    switch $a {
      -0 {
        set p [expr {double(($c - (1 > $d)))}]
      }
      default {
        append c $a $f
        dict set dd k1 [list -0 9223372036854775806]
      }
    }
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 4294967295} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 $a $e 3.0e2} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 1} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 1} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 {a b} [expr {wide($c)}] [expr {~-1}]} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 -1} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 28
#   mem: 290536
#   output:
#   top 0 k0 1 k2 1
#   top 0 k0 1 k2 1 k1 {-0 9223372036854775806}
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 28
#   mem: 294832
#   output:
#   top 0 k0 1 k2 1
#   top 0 k0 1 k2 1 k1 {-0 9223372036854775806}
#   
