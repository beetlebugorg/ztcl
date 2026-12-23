# jit-fuzz: seed 25261398, mode tier2-entry, compute limit 2000000, memory limit 176571, stress 0, first failed allocation 16
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a -17; set c -3; set d 2147483648; set e -13; set f {}; 
proc p0 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b 4; set c 9223372036854775807; set d -15; set e -9; set f -2147483648; 
  switch -exact -- $f {
    9223372036854775808 {
      set c [expr {$f ne -9223372036854775807}]
      set c [expr {-9223372036854775809}]
    }
  }
  set c [append c [list 1e300 1.5] [llength $a] 1e300]
  if {$d != -1} {return -code error -errorcode {MY CODE} coded}
  set e $c
  set l [list]
  switch $b {
    no {
      set b [string length $b]
      foreach {d} $a {
        puts [expr {(($a >= $f ? $a : ($c ** 0)) + (+$b / ($c ^ 3.0e2)))}]
      }
    }
    default {
      foreach {b b} $b {
        if {$a < 14} break
        puts "v $c"
        lset l 0 $d
        lappend l 1
      }
    }
  }
  lappend l +5
  switch -exact -- $f {
    2 {
      if {$a > -20} {
        dict set a k1 abc
        set q [expr {(([string length $b] > 1 ? (7 & 4294967295) : ($e == $a)) < ((bool(int(-3)) ? 1.5 : $f) || ($a & $f)))}]
      } else {
        set d $g0
      }
    }
  }
}
proc p1 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e 2147483648; set f 4294967295; 
  incr a
  if {$b != -9223372036854775808} {return -17}
  set rc [catch {
    rename p0 p0_r; set c [info commands p0*]; rename p0_r p0
  } m]; puts "c1 $rc $m"; if {$rc == 1} {puts "c1ec $::errorCode"; puts "c1ei [lindex [split $::errorInfo \n] 0]"}
  set b [list -0 [list true 4611686018427387904]]
  set a [list abc -2147483648]
  lassign $b e c
  set e $a
  set a [incr d -9223372036854775809]
  if {$d <= -9223372036854775807} {
    set rc [catch {
      upvar 1 s u; set f [info exists u]
    } m]; puts "c2 $rc $m"; if {$rc == 1} {puts "c2ec $::errorCode"; puts "c2ei [lindex [split $::errorInfo \n] 0]"}
    if {$b <= $f} {
      puts [expr {9223372036854775806}]
    }
  }
  return [list $l $s [expr {-1e-5}]]
}
set rc [catch {
    set c $b
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    for {set i3 34} {$i3 > 0} {incr i3 -1} {
      lappend l { 12 }
      foreach {f a} {} {
        puts [expr {((4611686018427387904 != (1e300 != 9223372036854775807)) + ("+5" - ($d > 7 ? $i3 : 2147483648)))}]
      }
      set b [apply {{a {b 2}} {
        incr a $f
        set d [expr {$c <= $d}]
      }} $f]
      set c [p1 -9223372036854775808 [llength $d] true [llength $d]]
    }
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 true no $f $f} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 -11 $f $c [expr {double(15)}]} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"
p1 10 1e300 {1 2 3} $d

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 91
#   mem: 348983
#   output:
#   top 1 can't read "b": no such variable
#   topec TCL LOOKUP VARNAME b
#   topei can't read "b": no such variable
#   top 1 can't read "f": no such variable
#   topec TCL READ VARNAME
#   topei can't read "f": no such variable
#   r0 1 can't read "a": no such variable
#   rec TCL READ VARNAME
#   rei can't read "a": no such variable
#   r1 1 expected integer but got "true"
#   rec TCL VALUE INTEGER
#   rei expected integer but got "true"
#   r0 1 can't read "a": no such variable
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 63
#   mem: 341954
#   output:
#   top 1 can't read "b": no such variable
#   topec TCL LOOKUP VARNAME b
#   topei can't read "b": no such variable
#   top 1 can't read "f": no such variable
#   topec TCL READ VARNAME
#   topei can't read "f": no such variable
#   r0 1 can't read "a": no such variable
#   rec TCL READ VARNAME
#   rei can't read "a": no such variable
#   
