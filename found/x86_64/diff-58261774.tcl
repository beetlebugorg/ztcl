# jit-fuzz: seed 58261774, mode jit-t0, compute limit 2000000, memory limit 155615, stress 0, first failed allocation 26
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a -9223372036854775809; set b -5; set c 2147483648; set d -2; 
proc p0 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d -8; set e 2; set f abc; 
  foreach {e b} {+5 9223372036854775807 {a b} 2147483647 -14 9223372036854775806 -0 007 007 -2147483648 -18 -1e-5 2 {a {b c}} 2 { 12 } {x y z w} -9223372036854775808 {a {b c}} {a b} 0.1 10 3.0e2} {
    foreach {f a} $e {
      dict incr b k0 5
      switch -exact -- $c {
        true {
          incr b 18
          incr e $c
        }
        -1e-5 {
          dict incr b k2
          append c +5 $a 3037000500
        }
        -18 {
          set f [dict exists $dd {k 3}]
        }
        default {
          break
        }
      }
    }
    break
    lassign $a c e
    incr e
  }
  set b [incr c -9223372036854775807]
  append a $b
  if {$d != $c} {error oops}
  switch $f {
    9223372036854775808 {
      if {9223372036854775806} {
        set f [expr {$d - 8}]
        set f $g0
        set e $a
      }
    }
    1e3 {
      puts [list $b $p]
    }
    default {
      puts "v $c"
    }
  }
  set e [dict size $dd]
  eval "set f $f"
  return [list $l $s 1]
}
proc p1 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c 9223372036854775807; set d 7; set f -2147483648; 
  set d [p0 {a b} $b 1]
  if {$b > $f} {return [expr {($a - +-1)}]}
  lset l 2 0x10
  incr e -9
  return [list $l $s [expr {(abs($f) | (0 | $f))}]]
}
proc p2 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b -0; set c 4294967295; set d 9223372036854775808; set e -18; set f 1; 
  set b [dict get $a k2]
  if {$a != $d} {return -2}
  eval [list set d [list 2.0 {1 2 3}]]
  set c [llength $b]
  set d [dict size $dd]
  return [list $l $s [list 2147483648 11]]
}
set rc [catch {p0 $d [expr {$a}] 8} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 14 -0.0} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 2} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 2 [llength $a] [expr {((-1 + $f) - $f)}]} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 { 12 } $c} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 $d} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 45
#   mem: 308283
#   output:
#   r0 1 missing value to go with key
#   rec TCL VALUE DICTIONARY
#   rei missing value to go with key
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 38
#   mem: 307037
#   output:
#   r0 1 missing value to go with key
#   rec TCL VALUE DICTIONARY
#   rei missing value to go with key
#   
