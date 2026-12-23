# jit-fuzz: seed 70263843, mode jit-default, compute limit 2000000, memory limit 188513, stress 0, first failed allocation 33
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a {x y z w}; set b -5; set c 19; set e 4294967296; set f -2; 
proc p0 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d 2; set e 9223372036854775806; set f -2147483648; 
  set w1 0; while {$w1 < 10} {incr w1; {
    if {$b == $b} {
      set e [string length $c]
      continue
    }
  }}
  if {$a < $b} {error x {custom info} {A B C}}
  eval "set c $a"
  unset -nocomplain d
  for {set i2 0} {$i2 < 4} {incr i2} {
    lappend l [llength $a] $i2
    set rc [catch {
      set d [expr {$a + 0}]
    } m]; puts "c3 $rc $m"; if {$rc == 1} {puts "c3ec $::errorCode"; puts "c3ei [lindex [split $::errorInfo \n] 0]"}
  }
  incr c $b
  switch $b {
    3037000500 {
      set e [incr d -9223372036854775807]
      set w4 0; while {$w4 < 45} {incr w4; {
        lappend l $f
        set f [dict exists $dd k0]
        incr e -5
      }}
    }
    default {
      append s 2147483647 {a {b c}} [list 7 -2147483648]
    }
  }
  for {set i5 0} {$i5 < 5} {incr i5} {
    try {
      uplevel 1 {set g0 [expr {$g0 + 1}]}
      dict set dd {k 3} -1
      incr b
    } on error {m o} {puts "t6e $m [dict get $o -errorcode]"} on 3 {} {puts t6b} on 4 {} {puts t6c}
    for {set i7 0} {$i7 < 4} {incr i7} {
      set a [expr {$d - 4611686018427387904}]
      set e +5
      eval "set b $d"
      set d [lindex $l 14]
    }
    set a [expr {$a | -18}]
  }
  return [list $l $s $a]
}
proc p1 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a -2; set b no; set c 2; set e 9223372036854775806; set f -9223372036854775809; 
  upvar 1 g1 u; set d [info exists u]
  puts [list $a $p]
  for {set i8 0} {$i8 < 33} {incr i8} {
    set b [list]
  }
  foreach {d} $e {
    dict incr dd {k 3}
    set b [expr {bool(($d <= ($e ne 2.0)))}]
  }
  if {$a == $a} {return $e}
  set rc [catch {
    if {$c != $a} {return -code break}
    set f [dict get $a {k 3}]
    dict set a k1 $c
  } m]; puts "c9 $rc $m"; if {$rc == 1} {puts "c9ec $::errorCode"; puts "c9ei [lindex [split $::errorInfo \n] 0]"}
  puts [expr {$c}]
  set d [p0 -0 4294967296 $f]
  lassign $a c d
  return [list $l $s $d]
}
proc p2 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b 2.0; set c {x y z w}; set d -2147483649; set e 12; set f 007; 
  if {$b != 6} {return -code continue}
  set a [expr {-9223372036854775807}]
  set p [expr {($f > 7 ? ((11 || $e) - ($e & $a)) : 2)}]
  foreach {d} $f {
    uplevel 1 {set g0 [expr {$g0 + 1}]}
    switch -exact -- $f {
      -9223372036854775809 {
        incr e $d
      }
      1e300 {
        if {$c > -10} {return -code error bad}
        set f [string index $b 1]
      }
      default {
        set b [list $e $a -9223372036854775809]
      }
    }
  }
  set a [lassign $a d f c]
  set c $e
  global g0 g1; incr g0; set b $g1
  set d [dict get $dd k0]
  return [list $l $s [llength $b]]
}
set rc [catch {p0 $b $b [list -2 9223372036854775807]} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 [list 2 1e308]} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 abc [expr {1.5}] {x y z w}} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 $a} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 59
#   mem: 369932
#   output:
#   r0 1 invalid command name "
#       if {$b == $b} {
#         set e [string length $c]
#         continue
#       }
#     "
#   rec TCL LOOKUP COMMAND {
#       if {$b == $b} {
#         set e [string length $c]
#         continue
#       }
#     }
#   rei invalid command name "
#   r1 1 can't read "p": no such variable
#   rec TCL READ VARNAME
#   rei can't read "p": no such variable
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 59
#   mem: 374196
#   output:
#   r0 1 invalid command name "
#       if {$b == $b} {
#         set e [string length $c]
#         continue
#       }
#     "
#   rec TCL LOOKUP COMMAND {
#       if {$b == $b} {
#         set e [string length $c]
#         continue
#       }
#     }
#   rei invalid command name "
#   r1 1 can't read "p": no such variable
#   rec TCL READ VARNAME
#   rei can't read "p": no such variable
#   
