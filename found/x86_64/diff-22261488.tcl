# jit-fuzz: seed 22261488, mode jit-t0, compute limit 2000000, memory limit 171780, stress 0, first failed allocation 8
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a 17; set b 11; set c no; set d {1 2 3}; set e -17; set f 1e308; 
proc p0 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a 7; set b 14; set c { 12 }; set d 0; set e 2147483648; set f 4294967295; 
  dict incr dd k0
  set b [expr {(9223372036854775808 > $e)}]
  dict incr b k1
  set b [string index $b $b]
  append s [expr {(wide("true") eq -4294967296)}] -20
  set f [expr {$e & 2}]
  if {$e < $f} {return -code 7 seven}
  return [list $l $s [list -1 { 12 }]]
}
proc p1 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d -1; set e 8; set f 4294967295; 
  set c 4611686018427387904
  set e [lindex $c end]
  puts [list $f $p]
  return [list $l $s 4294967295]
}
proc p2 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a 1; set b -2147483649; set c 2; set d 1e308; set e 9223372036854775806; set f 2147483648; 
  if {$f > 1} {return -code error -errorcode {MY CODE} coded}
  if {($f * (2147483648 > $e))} {
    puts "v $a"
    switch $b {
      -1e-5 {
        set b $a
      }
      -1e-5 {
        incr c $e
      }
      default {
        set c [llength $c]
      }
    }
    append c [expr {$f}]
  } else {
    append c 16
    if {$a > $a} {
      set c [p0]
      puts [list $f $l]
      set w1 0; while {$w1 < 20} {incr w1; {
        set f [expr {$d | $w1}]
      }}
    } elseif {$a != $c} {
      uplevel 1 [list set g1 $f]
    } else {
      incr f
      set b {}
    }
  }
  set c [expr {$f < $b}]
  foreach {b f} $a {
    puts [list $e $l]
    foreach {b d c} {9223372036854775807} {
      set b [expr {((($e / 3037000500) / (0.1 == $c)) + 1e300)}]
      foreach {c f e} {{a b} {} 0b101} {
        break
        if {$e > $c} break
        set c [p1 [expr {($d >= $c ? ($d > $a) : ($f - $e))}] [llength $e]]
        incr c $e
      }
      set a [incr f 3037000500]
      set p [expr {$d}]
    }
    if {$a != 2} break
    set d [lindex $a 3]
  }
  incr b
  set f [string index $b 3]
  set c $d
  puts [expr {($e ** 4)}]
  return [list $l $s 9223372036854775808]
}
proc p3 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set f 9223372036854775808; 
  set rc [catch {
    foreach {b a d} {3037000500 3037000500 {} 2.0 {x y z w} 2 2147483648 {} 7 0x10 007 007 9223372036854775807 -2147483648 14 19 -9223372036854775808 0b101 2} {
      set b [expr {$a | 8}]
      if {$d >= $c} {
        set c [lassign $l d a]
        lassign $l a e
        uplevel 1 {set g0 [expr {$g0 + 1}]}
      } elseif {($c ** 3)} {
        incr a 20
        lappend a $e {}
      }
    }
    set d [expr {(wide(($g0 * $b)) ? -14 : ($a % 3037000500))}]
    set f [string length $d]
  } m]; puts "c2 $rc $m"; if {$rc == 1} {puts "c2ec $::errorCode"; puts "c2ei [lindex [split $::errorInfo \n] 0]"}
  foreach {f b} {{a b} 9223372036854775808 {a {b c}} -2 7 {a b} -18 2 no 9 6 1e308 {} { 12 } -2147483649 1e3 -2 {a b} -2147483649 +5 -2147483649 9223372036854775807 {1 2 3}} {
    incr b $b
    incr c
    set rc [catch {
      set e [expr {$e || 9223372036854775806}]
      if {$a != -2} {
        append s [expr {sqrt(($d > -12))}] $c
        set b [lassign $b a e]
        set f [dict exists $a k1]
      } elseif {(-9223372036854775809 * ($b || 2147483647))} {
        uplevel 1 {set g0 [expr {$g0 + 1}]}
        lappend l [llength $a] $d
      } else {
        set e [append s $c $d -8]
        set d [incr d 0]
      }
    } m]; puts "c3 $rc $m"; if {$rc == 1} {puts "c3ec $::errorCode"; puts "c3ei [lindex [split $::errorInfo \n] 0]"}
  }
  set rc [catch {
    set f [incr d -1]
    global g0 g1; incr g0; set a $g1
    for {set i5 0} {$i5 < 18} {incr i5} {
      set w6 0; while {$w6 < 2} {incr w6; {
        incr d $c
        puts [expr {((($w6 & $f) == ($c % $f)) << 14)}]
        lappend l $a [list -0 12]
      }}
      set rc [catch {
        set d [dict exists $dd k1]
        append a $c 0x10
        incr b
      } m]; puts "c7 $rc $m"; if {$rc == 1} {puts "c7ec $::errorCode"; puts "c7ei [lindex [split $::errorInfo \n] 0]"}
      if {+$i5} {
        unset a
        lappend l $f
        incr e 0
      } else {
        incr d
        set a [expr {$d > -2}]
      }
      dict set dd k0 [expr {$a}]
    }
  } m]; puts "c4 $rc $m"; if {$rc == 1} {puts "c4ec $::errorCode"; puts "c4ei [lindex [split $::errorInfo \n] 0]"}
  set c [lindex $d $a]
  return [list $l $s [llength $d]]
}
set rc [catch {p0} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 -16 4294967295} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 2147483647 4611686018427387904 [llength $a] { 12 }} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 $e -17} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 $e [llength $d] +5 17} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 60
#   mem: 331797
#   output:
#   r0 1 missing value to go with key
#   rec TCL VALUE DICTIONARY
#   rei missing value to go with key
#   r1 1 can't read "p": no such variable
#   rec TCL READ VARNAME
#   rei can't read "p": no such variable
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 60
#   mem: 336061
#   output:
#   r0 1 missing value to go with key
#   rec TCL VALUE DICTIONARY
#   rei missing value to go with key
#   r1 1 can't read "p": no such variable
#   rec TCL READ VARNAME
#   rei can't read "p": no such variable
#   
