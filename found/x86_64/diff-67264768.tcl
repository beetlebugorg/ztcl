# jit-fuzz: seed 67264768, mode tier2-default, compute limit 2000000, memory limit 240415, stress 32, first failed allocation 18
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a 4294967295; set b -1; set c 2147483647; set d abc; set e -9223372036854775807; set f -2; 
proc p0 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c 0b101; set d -9223372036854775808; set e -9223372036854775807; set f 2147483647; 
  set e [expr {" 12 "}]
  dict incr dd {k 3} -9223372036854775808
  append s [llength $e] [llength $c]
  return [list $l $s 2.0]
}
proc p1 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c 2147483648; set d 0; set f 2147483648; 
  set b -0.0
  lassign $a b d
  for {set i1 0} {$i1 < 6} {incr i1} {
    dict incr b {k 3}
    dict incr dd k1
    if {$f == 4294967295} break
    for {set i2 0} {$i2 < 1} {incr i2} {
      break
      set e [append a { 12 } $g0]
      for {set i3 0} {$i3 < 2} {incr i3} {
        set d [dict exists $dd k0]
        puts [expr {((-19 >= " 12 ") ** 2)}]
        set a [string length $c]
      }
    }
  }
  set a [apply {{a {b 2}} {
    try {
      if {($b <= -1 ? -9223372036854775807 : $d)} {
        puts "v $a"
        incr d $d
      }
      set a $c
      switch $e {
        0b101 {
          set a [incr e -9223372036854775809]
        }
      }
    } on error {m o} {puts "t4e $m [dict get $o -errorcode]"} on 3 {} {puts t4b} on 4 {} {puts t4c}
  }} $f]
  if {(($e + 7) ** 1)} {
    lappend c {} $e
    set l [list]
  } else {
    set rc [catch {
      dict set dd k2 [list {a {b c}} -9223372036854775807]
      if {$c > $e} {error msg {} {MY ERR}}
    } m]; puts "c5 $rc $m"; if {$rc == 1} {puts "c5ec $::errorCode"; puts "c5ei [lindex [split $::errorInfo \n] 0]"}
    incr f -18
  }
  foreach {e a} {{x y z w} 0b101 0x10} {
    set b [llength $l]
    uplevel 1 {set g0 [expr {$g0 + 1}]}
  }
  set c [llength $c]
  set c $g0
  set c [expr {$b > -9223372036854775808}]
}
proc p2 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c 20; set e 4611686018427387904; set f true; 
  try {
    for {set i6 0} {$i6 < 4} {incr i6} {
      append s abc [expr {((" 12 " & $a) eq (-1 / $i6))}]
      set f no
      set c [llength $e]
    }
    set p [expr {int(8)}]
  } on error {m o} {puts "t7e $m [dict get $o -errorcode]"} on 3 {} {puts t7b} on 4 {} {puts t7c} finally {puts t7f}
  set rc [catch {
    set d no
  } m]; puts "c8 $rc $m"; if {$rc == 1} {puts "c8ec $::errorCode"; puts "c8ei [lindex [split $::errorInfo \n] 0]"}
  set b [dict exists $dd k1]
  if {$e > $d} {return +5}
  puts "v $d"
  set c [incr b -4]
  switch $e {
    -2147483649 {
      trace add variable d read {apply {{n1 n2 op} {upvar 1 $n1 x; set x 1000}}}
      for {set i9 0} {$i9 < 42} {incr i9} {
        set f [dict exists $a k0]
        incr b $e
        append s [list {} -2] [llength $f]
      }
    }
    -2147483649 {
      set d [string length $c]
      set a $b
    }
    default {
      set c [expr {$f || $a}]
    }
  }
  foreach {a f d} {-0 2147483647} {
    try {
      puts "v $f"
    } on error {m o} {puts "t10e $m [dict get $o -errorcode]"} on 3 {} {puts t10b} on 4 {} {puts t10c} finally {puts t10f}
  }
  lappend a $g0
  return [list $l $s [list 007 15]]
}
proc p3 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a -4; set b 15; set d -9223372036854775809; set f -1; 
  set e [p0 $e 0x10]
  if {$f < $c} {
    set b [dict get $dd k1]
    try {
      set b [lassign $a c a c]
      set c [expr {((($d & "no") + (-11 && "10")) > ($b % ($a % $c)))}]
      for {set i11 22} {$i11 > 0} {incr i11 -1} {
        incr e 4294967295
        set c $g0
        if {$i11 < 9223372036854775806} break
        if {$c == 2147483648} continue
      }
    } on error {m o} {puts "t12e $m [dict get $o -errorcode]"} on 3 {} {puts t12b} on 4 {} {puts t12c}
  }
  set f [expr {$d}]
  set f 0
  puts [expr {~~(12 * $e)}]
  return [list $l $s $a]
}
proc p4 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e 1; set f -9223372036854775809; 
  puts [list $a $l]
  for {set i13 32} {$i13 > 0} {incr i13 -1} {
    unset -nocomplain f
    set c [string index $a 2]
  }
  set e [incr a 0]
  set a [expr {$c <= $f}]
  set a [incr f -18]
  if {$b != $b} {
    set b [expr {$f && -2147483648}]
    set d $f
    if {$c < $d} {return {}}
  }
  set f [llength $b]
  dict set dd k0 3037000500
  global g0 g1; incr g0; set b $g1
}
proc p5 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d {a b}; set f -2147483649; 
  set e $f
  set b [expr {-(-8 eq $f)}]
  eval "set d $f"
  set b [dict get $dd k1]
  upvar 1 l u; set c [info exists u]
  set b [string length $e]
  uplevel #0 {incr ::tc}
  return [list $l $s $e]
}
set rc [catch {
    set d [dict get $dd k1]
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    set f [lassign $b e b e]
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    set c [p2 9 -14]
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 -6 0b101} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 {a {b c}} 7} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 10 -8} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 $f $c $a 0.1} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p5 $e $f $d} m]; puts "r5 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 4294967296 {a {b c}}} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 [list -5 abc] [llength $b]} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 -2147483649 $e} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 $d [list 2 007] $e 3037000500} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p5 abc [expr {$c}] 1e3} m]; puts "r5 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 182
#   mem: 478910
#   output:
#   top 1 key "k1" not known in dictionary
#   topec TCL LOOKUP DICT k1
#   topei key "k1" not known in dictionary
#   top 0 
#   t7e divide by zero ARITH DIVZERO {divide by zero}
#   t7f
#   c8 0 no
#   v no
#   v 2147483647
#   t10f
#   top 1 can't read "g0": no such variable
#   topec TCL READ VARNAME
#   topei can't read "g0": no such variable
#   r0 0 {1 2 3} 11 2.0
#   r1 1 missing value to go with key
#   rec TCL VALUE DICTIONARY
#   rei missing value to go with key
#   t7e divide by zero ARITH DIVZERO {divide by zero}
#   t7f
#   c8 0 no
#   v no
#   v 2147483647
#   t10f
#   r2 1 can't read "g0": no such variable
#   rec TCL READ VARNAME
#   rei can't read "g0": no such variable
#   r3 1 can't read "e": no such variable
#   rec TCL READ VARNAME
#   rei can't read "e": no such variable
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 182
#   mem: 474646
#   output:
#   top 1 key "k1" not known in dictionary
#   topec TCL LOOKUP DICT k1
#   topei key "k1" not known in dictionary
#   top 0 
#   t7e divide by zero ARITH DIVZERO {divide by zero}
#   t7f
#   c8 0 no
#   v no
#   v 2147483647
#   t10f
#   top 1 can't read "g0": no such variable
#   topec TCL READ VARNAME
#   topei can't read "g0": no such variable
#   r0 0 {1 2 3} 11 2.0
#   r1 1 missing value to go with key
#   rec TCL VALUE DICTIONARY
#   rei missing value to go with key
#   t7e divide by zero ARITH DIVZERO {divide by zero}
#   t7f
#   c8 0 no
#   v no
#   v 2147483647
#   t10f
#   r2 1 can't read "g0": no such variable
#   rec TCL READ VARNAME
#   rei can't read "g0": no such variable
#   r3 1 can't read "e": no such variable
#   rec TCL READ VARNAME
#   rei can't read "e": no such variable
#   
