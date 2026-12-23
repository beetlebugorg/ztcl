# jit-fuzz: seed 24297946, mode jit-default, compute limit 2000000, memory limit 212256, stress 0, first failed allocation 2
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a {x y z w}; set c -2147483649; set d -2147483648; set e -2147483648; 
proc p0 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b -2147483648; set c -2147483649; set d 4294967296; set e 4611686018427387904; set f 2147483647; 
  if {$f >= $a} {
    set f [expr {$e || -9223372036854775808}]
    set c [expr {min($c, ($a >= $c ? (-9223372036854775809 && $b) : $d))}]
  }
  foreach {e} {{ 12 } 3037000500 13 -6 -10 -9223372036854775809 -0 007 14 0 {a b} 15} {
    if {[string length $e] > 3} {
      append a [expr {(7 ne 13)}] $c 9223372036854775807
      incr b -2147483649
    }
    set f [expr {$f == -2147483649}]
    set w1 0; while {$w1 < 5} {incr w1; {
      if {$d < $w1} {return -code error -errorcode {MY CODE} coded}
      uplevel #0 {incr ::tc}
      set d [dict exists $a {k 3}]
    }}
    set b [expr {$a}]
  }
  set w2 0; while {$w2 < 2} {incr w2; {
    upvar 1 g0 u; set a [info exists u]
  }}
  foreach {e d} {15 {a {b c}} 1e308 4294967296 -9223372036854775807 1 0.1 {a {b c}} -9223372036854775809} {
    set w3 0; while {$w3 < 6} {incr w3; {
      set f [dict size $dd]
      puts [expr {($d >= $w3 ? (($b > $b) eq $b) : ((-8 ne $b) eq (-15 ? -0.0 : $w3)))}]
    }}
  }
  set q [expr {([string length $c] > 3 ? (($c <= 3037000500) * 2.0) : int(($d ** 3)))}]
  set p [expr {(((1 || 2147483647) ** 3) > (1 && +1))}]
  dict incr dd k0 -2147483649
  for {set i4 0} {$i4 < 1} {incr i4} {
    if {$i4 >= $b} {return -1}
    lappend c $f $i4
    puts [expr {($i4 ** 2)}]
    set c [list 8 0 [llength $e]]
  }
  return [list $l $s $d]
}
proc p1 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b -12; set c 2147483648; set d -9223372036854775807; set e -14; 
  set f [string index $f end]
  if {$c != $d} {error oops}
  set f [lset l end -0.0]
  set e [apply {{a {b 2}} {
    lset b 3 $d
    dict set dd k1 $f
  }} [llength $c]]
  dict set a k1 7
  set d [p0 true]
  incr b $d
}
proc p2 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e -7; set f +5; 
  set e [dict get $dd k2]
  puts [list $c $l]
  set d [append s [list {a {b c}} {a {b c}}] [list -2147483648 {}]]
  lappend l -1
  upvar 1 g1 u; set d [info exists u]
  return [list $l $s 3.0e2]
}
proc p3 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e -9223372036854775808; set f 2147483647; 
  if {$f <= $a} {return $f}
  lappend l abc
  set e $c
  set f [p0 $b]
  if {$a >= 9223372036854775808} {
    set e [llength $l]
    append s -1
    incr d $f
  }
  set rc [catch {
    for {set i6 13} {$i6 > 0} {incr i6 -1} {
      set e [lassign $a c d b]
      break
      incr d $f
    }
  } m]; puts "c5 $rc $m"; if {$rc == 1} {puts "c5ec $::errorCode"; puts "c5ei [lindex [split $::errorInfo \n] 0]"}
  set a [lindex $b $b]
  return [list $l $s 1.5]
}
set rc [catch {
    set w7 0; while {$w7 < 34} {incr w7; {
      incr a $c
      set d [dict exists $dd k0]
      incr f
      incr c
    }}
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    trace add variable f read {apply {{n1 n2 op} {upvar 1 $n1 x; set x 1000}}}
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 $e} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 [list no no]} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 [expr {$f}] -3 $c 1e3} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 $a 0x10 $f} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 [llength $c]} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 $d} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 +5 $e 0x10 -9223372036854775808} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 0x10 [llength $d] $f} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 115
#   mem: 409339
#   output:
#   top 1 invalid command name "
#         incr a $c
#         set d [dict exists $dd k0]
#         incr f
#         incr c
#       "
#   topec TCL LOOKUP COMMAND {
#         incr a $c
#         set d [dict exists $dd k0]
#         incr f
#         incr c
#       }
#   topei invalid command name "
#   top 0 
#   r0 1 invalid command name "
#         if {$d < $w1} {return -code error -errorcode {MY CODE} coded}
#         uplevel #0 {incr ::tc}
#         set d [dict exists $a {k 3}]
#       "
#   rec TCL LOOKUP COMMAND {
#         if {$d < $w1} {return -code error -errorcode {MY CODE} coded}
#         uplevel #0 {incr ::tc}
#         set d [dict exists $a {k 3}]
#       }
#   rei invalid command name "
#   r1 1 can't read "f": no such variable
#   rec TCL READ VARNAME
#   rei can't read "f": no such variable
#   r2 1 key "k2" not known in dictionary
#   rec TCL LOOKUP DICT k2
#   rei key "k2" not known in dictionary
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 115
#   mem: 417699
#   output:
#   top 1 invalid command name "
#         incr a $c
#         set d [dict exists $dd k0]
#         incr f
#         incr c
#       "
#   topec TCL LOOKUP COMMAND {
#         incr a $c
#         set d [dict exists $dd k0]
#         incr f
#         incr c
#       }
#   topei invalid command name "
#   top 0 
#   r0 1 invalid command name "
#         if {$d < $w1} {return -code error -errorcode {MY CODE} coded}
#         uplevel #0 {incr ::tc}
#         set d [dict exists $a {k 3}]
#       "
#   rec TCL LOOKUP COMMAND {
#         if {$d < $w1} {return -code error -errorcode {MY CODE} coded}
#         uplevel #0 {incr ::tc}
#         set d [dict exists $a {k 3}]
#       }
#   rei invalid command name "
#   r1 1 can't read "f": no such variable
#   rec TCL READ VARNAME
#   rei can't read "f": no such variable
#   r2 1 key "k2" not known in dictionary
#   rec TCL LOOKUP DICT k2
#   rei key "k2" not known in dictionary
#   
