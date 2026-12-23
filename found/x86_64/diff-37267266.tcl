# jit-fuzz: seed 37267266, mode tier2-entry, compute limit 2000000, memory limit 161367, stress 0, first failed allocation 26
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a 17; set b -2147483648; set c 4294967296; set d -2; set e {a b}; set f -2147483648; 
proc p0 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b -9223372036854775807; set d -0.0; set e 9223372036854775808; set f 0; 
  set b -1
  set f [expr {$c & -20}]
  set e -1
  set f [apply {{a {b 2}} {
    set c [lindex $l 0]
  }} [llength $c]]
  set d $b
  puts "v $d"
  lassign $b f e
  set a [expr {$d}]
  incr d
  return [list $l $s 2]
}
proc p1 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a 2147483648; set c 1; set d 7; set f -2; 
  unset -nocomplain b
  for {set i1 0} {$i1 < 21} {incr i1} {
    if {$d != $d} break
  }
  set b [incr e 9223372036854775806]
  set c [yield $d]
  trace add variable c unset {apply {{n1 n2 op} {incr ::tc 100}}}
  dict set a k0 {a {b c}}
  set d $a
  upvar 1 g0 u; set e [info exists u]
  incr c -1
  return [list $l $s $b]
}
proc p2 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b -9223372036854775809; set c 0; set e {1 2 3}; set f -2147483649; 
  set c [lindex $d 0]
  if {[string length $a] > 3} {
    set b [string length $f]
    dict incr dd k1 4294967295
    set a [dict exists $a k2]
  } else {
    set rc [catch {
      if {$b == $e} {
        set p [expr {((max(2147483647, 9223372036854775808) / !-8) || ($b << 57))}]
        upvar 1 g1 u; set a [info exists u]
      }
    } m]; puts "c2 $rc $m"; if {$rc == 1} {puts "c2ec $::errorCode"; puts "c2ei [lindex [split $::errorInfo \n] 0]"}
    if {$e == $b} {error msg {} {MY ERR}}
  }
  if {$b < -9223372036854775808} {
    set p [expr {((($e * $f) ^ 2.0) == 9223372036854775807)}]
  } else {
    set d [string index $c 0]
    for {set i3 1} {$i3 > 0} {incr i3 -1} {
      dict incr dd {k 3} 4294967295
      set c [string index $d 4]
      set w4 0; while {$w4 < 3} {incr w4; {
        set e [incr d 4611686018427387904]
      }}
      if {$f} {return $f}
    }
  }
  return [list $l $s 2147483648]
}
proc p3 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c 4; set d 2147483647; set e 4294967295; set f 2; 
  set c [expr {$b > $f}]
  set b [append s $f 3 -9223372036854775808]
  foreach {e} $e {
    incr b
    incr d
    set e [incr c 2]
  }
  set f +5
  set e abc
  if {$d < $a} {error x {custom info} {A B C}}
  return [list $l $s [expr {(-3 && ($a && -1))}]]
}
proc p4 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c 3037000500; set d 7; set e 0; set f 2; 
  if {$e < 8} {error msg {} {MY ERR}}
  set e [llength $a]
  set f [llength $l]
  set b [string index $a 0]
  set e [string length $c]
  set c [llength $a]
  set a [dict exists $dd k1]
  for {set i5 0} {$i5 < 9} {incr i5} {
    set f -9
    if {($c << 52)} {
      if {$i5 == $a} {error msg {} {MY ERR}}
    } elseif {$i5 < $i5} {
      set a [expr {((($f ne 9223372036854775808) > +$b) < (bool($c) || $b))}]
    }
    set a [expr {(1.5 <= (($f & $b) != ($a >= 1e300)))}]
  }
}
set rc [catch {
    lset a end+1 [expr {($b eq (~(2 * $c) ? -2147483648 : 5))}]
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 $b} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 $a} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 -1 $e} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 [expr {($c == -10)}] -9223372036854775809} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 {a b}} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 1e3} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 abc 4294967296} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 10 [llength $b]} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 45
#   mem: 309478
#   output:
#   top 0 17 1
#   r0 1 can't read "c": no such variable
#   rec TCL READ VARNAME
#   rei can't read "c": no such variable
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 45
#   mem: 317838
#   output:
#   top 0 17 1
#   r0 1 can't read "c": no such variable
#   rec TCL READ VARNAME
#   rei can't read "c": no such variable
#   
