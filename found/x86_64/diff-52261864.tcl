# jit-fuzz: seed 52261864, mode jit-default, compute limit 2000000, memory limit 142404, stress 0, first failed allocation 14
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a -3; set c -1; set d -1; set e -2; set f -2147483649; 
proc p0 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a -16; set b 9223372036854775806; set c 2; set d -6; set e -9223372036854775808; set f 3037000500; 
  set a [incr c 9223372036854775808]
  global g0 g1; incr g0; set c $g1
  set c [lassign $b f f]
  set a [list]
  foreach {e e} $d {
    set f [expr {$b - 6}]
    foreach {b f f} {} {
      if {$f > 14} break
    }
    set b [llength $e]
  }
  lappend l [expr {(($f & $c) - ($a ne $f))}]
  set a -16
  return [list $l $s $f]
}
proc p1 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a 1; set b {a b}; set c 3037000500; set d -9223372036854775808; set e -18; set f -9; 
  set a [expr {$a + 9223372036854775807}]
  set d [expr {wide(((4611686018427387904 != -2) + sqrt(-2147483649)))}]
  set c $f
  append c -20 [llength $e]
  unset -nocomplain f
  set c [list $d {}]
  lappend l $e
  set d [append c [llength $b]]
  if {$e < $e} {error oops}
  return [list $l $s 007]
}
proc p2 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d -14; set e -2147483649; 
  switch $a {
    -9223372036854775807 {
      switch -exact -- $a {
        1 {
          uplevel #0 {incr ::tc}
        }
        default {
          puts [expr {(bool((14 > $c)) ** 2)}]
        }
      }
      upvar 1 g1 u; set d [info exists u]
    }
    default {
      dict set a k0 [list 4294967295 +5]
      set e -6
    }
  }
  set b [lindex $l -9]
  set a [apply {{a {b 2}} {
    set d {a b}
    set a +5
  }} $b]
  set a [incr d 4611686018427387904]
  set f [lassign $a a c]
  set a [string length $a]
  return [list $l $s [expr {($b < -12 ? ~$a : -1e-5)}]]
}
proc p3 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d -1; set e 12; set f 10; 
  set e [p2 [llength $a] [list -0.0 9223372036854775808]]
  set f [lassign $b c e]
  set f 1e300
  global g0 g1; incr g0; set a $g1
  puts [expr {(!"10" << 19)}]
  foreach {c c} $d {
    set b [p1]
  }
}
set rc [catch {
    set l [list $d $c]
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 $f -14} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 $f [llength $f] 16} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 [list {x y z w} 9223372036854775808] 9223372036854775806} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 $a $d 3} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 24
#   mem: 282152
#   output:
#   top 0 -1 -1
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 24
#   mem: 277888
#   output:
#   top 0 -1 -1
#   
