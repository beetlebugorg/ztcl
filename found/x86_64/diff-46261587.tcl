# jit-fuzz: seed 46261587, mode jit-default, compute limit 2000000, memory limit 206989, stress 0, first failed allocation 39
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set b -3; set c -0; set d 7; set e 1; set f -3; 
proc p0 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a 6; set b 4611686018427387904; set c -2147483648; set d 20; set e 1; set f 8; 
  set f [expr {$d ne $c}]
  set b [dict size $dd]
  return [list $l $s 1e3]
}
proc p1 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e 2147483648; set f -2147483648; 
  if {(($a << 28) - ($e <= $f ? $e : $e))} {return $d}
  for {set i1 0} {$i1 < 15} {incr i1} {
    lappend l $b 0
    set a [lset l 3 [expr {bool(1e300)}]]
  }
  set b [apply {{a {b 2}} {
    set w2 0; while {$w2 < 35} {incr w2; {
      set d [apply {{a {b 2}} {
        incr f
        puts [list $e $p]
      }} $a]
      set c 5
      try {
        incr e -9223372036854775809
      } on error {m o} {puts "t3e $m [dict get $o -errorcode]"} on 3 {} {puts t3b} on 4 {} {puts t3c}
    }}
  }} $f]
}
proc p2 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d 0.1; set e 9223372036854775807; set f -1; 
  unset -nocomplain b
  incr a
  incr f
  incr f
  set e [p0]
  set e {a b}
  set c [dict get $dd k2]
}
proc p3 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a 4611686018427387904; set c 4611686018427387904; set d 007; set e -9223372036854775809; set f 4294967296; 
  set b $c
  if {$e >= $c} {return -code return up}
  set a [string length $d]
  set f [p2 {a {b c}} $c [list true { 12 }]]
  return [list $l $s {x y z w}]
}
proc p4 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c 0; set d 9223372036854775807; set e 7; 
  set b 0.1
  puts [expr {$f}]
  set a [string index $a 7]
  puts [list $b $p]
  return [list $l $s [expr {$f}]]
}
proc p5 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d -18; set e 4294967295; 
  set f [expr {"007"}]
  if {[string length $b] > 0} {return -code break}
  set c [p3]
  uplevel 1 {set g0 [expr {$g0 + 1}]}
  for {set i4 0} {$i4 < 4} {incr i4} {
    set a [dict size $dd]
    set c [incr a 4294967295]
  }
  foreach {b} {-1e-5 1e3 -0.0 -2147483648 -9223372036854775807 9223372036854775808 {x y z w}} {
    lappend l 1e308
  }
  lappend l $c [list {x y z w} 14]
  return [list $l $s [llength $f]]
}
set rc [catch {
    set f -16
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    lappend l 9
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 -2147483649 $d $c 1} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 $a $f $d} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 $a} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p5 [list -2 {x y z w}] $a $c} m]; puts "r5 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 1e308 -2147483648 $f {1 2 3}} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 -2147483648 [llength $a] $e} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 [llength $b]} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p5 $d -2147483649 4294967296} m]; puts "r5 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 220
#   mem: 407709
#   output:
#   top 0 -16
#   top 0 1 2 3 9
#   r0 0 {1 2 3} {} 1e3
#   r1 0 1
#   r2 1 can't read "a": no such variable
#   rec TCL LOOKUP VARNAME a
#   rei can't read "a": no such variable
#   r3 1 expected integer but got "a {b c}"
#   rec TCL VALUE INTEGER
#   rei expected integer but got "a {b c}"
#   r4 1 can't read "a": no such variable
#   rec TCL LOOKUP VARNAME a
#   rei can't read "a": no such variable
#   r5 1 can't read "a": no such variable
#   rec TCL LOOKUP VARNAME a
#   rei can't read "a": no such variable
#   r0 0 {1 2 3} {} 1e3
#   r1 1 can't use floating-point value as operand of "<<"
#   rec ARITH DOMAIN {floating-point value}
#   rei can't use floating-point value as operand of "<<"
#   r2 1 can't read "a": no such variable
#   rec TCL LOOKUP VARNAME a
#   rei can't read "a": no such variable
#   r3 1 expected integer but got "a {b c}"
#   rec TCL VALUE INTEGER
#   rei expected integer but got "a {b c}"
#   r4 1 can't read "f": no such variable
#   rec TCL READ VARNAME
#   rei can't read "f": no such variable
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 219
#   mem: 403445
#   output:
#   top 0 -16
#   top 0 1 2 3 9
#   r0 0 {1 2 3} {} 1e3
#   r1 0 1
#   r2 1 can't read "a": no such variable
#   rec TCL LOOKUP VARNAME a
#   rei can't read "a": no such variable
#   r3 1 expected integer but got "a {b c}"
#   rec TCL VALUE INTEGER
#   rei expected integer but got "a {b c}"
#   r4 1 can't read "a": no such variable
#   rec TCL LOOKUP VARNAME a
#   rei can't read "a": no such variable
#   r5 1 can't read "a": no such variable
#   rec TCL LOOKUP VARNAME a
#   rei can't read "a": no such variable
#   r0 0 {1 2 3} {} 1e3
#   r1 1 can't use floating-point value as operand of "<<"
#   rec ARITH DOMAIN {floating-point value}
#   rei can't use floating-point value as operand of "<<"
#   r2 1 can't read "a": no such variable
#   rec TCL LOOKUP VARNAME a
#   rei can't read "a": no such variable
#   r3 1 expected integer but got "a {b c}"
#   rec TCL VALUE INTEGER
#   rei expected integer but got "a {b c}"
#   r4 1 can't read "f": no such variable
#   rec TCL READ VARNAME
#   rei can't read "f": no such variable
#   
