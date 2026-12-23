# jit-fuzz: seed 43304082, mode jit-default, compute limit 2000000, memory limit 192183, stress 32, first failed allocation 10
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a 4611686018427387904; set b 4294967295; set c -9223372036854775809; set d -9223372036854775809; set e -9; set f -2147483649; 
proc p0 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e 9223372036854775806; set f 2147483648; 
  incr f -9223372036854775809
  set f [yield $f]
  if {[string length $c] > 1} {return -code continue}
  set f [append s { 12 }]
  puts [expr {!(($d << 58) - $d)}]
  return [list $l $s 16]
}
proc p1 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c {x y z w}; set e 0; set f 2147483647; 
  dict set dd {k 3} [expr {$a}]
  foreach {e f} $c {
    uplevel 1 [list set g1 $d]
    foreach {b b d} $c {
      set a [expr {(-15 >= -2147483649)}]
      set f [expr {min(2.0, (7 & (-2147483648 & $a)))}]
    }
    break
    set f [dict size $a]
  }
  set b [list {} 4611686018427387904]
  set rc [catch {
    set f [string length $e]
    puts [expr {(-($b && $f) & 9223372036854775808)}]
  } m]; puts "c1 $rc $m"; if {$rc == 1} {puts "c1ec $::errorCode"; puts "c1ei [lindex [split $::errorInfo \n] 0]"}
  global g0 g1; incr g0; set d $g1
  if {$c <= $c} {
    lappend l 9223372036854775806
    unset -nocomplain e
  } elseif {(($c >= "no") - (-2147483649 % $f))} {
    set b [llength $a]
    upvar #0 g1 u; set a [info exists u]
  }
  upvar 1 s u; set f [info exists u]
  foreach {b} $b {
    set a [expr {(((1e300 + $d) % $d) | ($d > ($d == 4294967295 ? $d : $e)))}]
    puts [expr {$e}]
    global g0 g1; incr g0; set a $g1
    set e [dict exists $dd k0]
  }
  for {set i2 0} {$i2 < 47} {incr i2} {
    set e [expr {wide(min($b, $f))}]
    set a [apply {{a {b 2}} {
      set a [incr a 7]
      set a -1
    }} 2.0]
    global g0 g1; incr g0; set a $g1
  }
}
set rc [catch {
    lset l $b [expr {max($e, +2)}]
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    incr f $a
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    puts "v $f"
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 $f $e {a {b c}} $d} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 $d $b} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 $e 1.5 1e308 $d} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 [expr {(-9223372036854775808 + -9223372036854775807)}] [list {a b} -9223372036854775808]} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 56
#   mem: 351310
#   output:
#   top 1 list index out of range
#   topec TCL OPERATION LSET BADINDEX
#   topei list index out of range
#   top 0 4611686016279904255
#   v 4611686016279904255
#   top 0 
#   r0 1 yield can only be called in a coroutine
#   rec TCL COROUTINE ILLEGAL_YIELD
#   rei yield can only be called in a coroutine
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 56
#   mem: 371958
#   output:
#   top 1 list index out of range
#   topec TCL OPERATION LSET BADINDEX
#   topei list index out of range
#   top 0 4611686016279904255
#   v 4611686016279904255
#   top 0 
#   r0 1 yield can only be called in a coroutine
#   rec TCL COROUTINE ILLEGAL_YIELD
#   rei yield can only be called in a coroutine
#   
