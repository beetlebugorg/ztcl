# jit-fuzz: seed 50265724, mode jit-t0, compute limit 2000000, memory limit 204377, stress 0, first failed allocation 1
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a 7; set b -1; set c -9223372036854775809; set d 2147483648; set e 1; set f 4611686018427387904; 
proc p0 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d 4294967296; set e 2.0; set f -2; 
  append a $e -9223372036854775807 4294967295
  set c {1 2 3}
  set rc [catch {
    puts [list $e $l]
  } m]; puts "c1 $rc $m"; if {$rc == 1} {puts "c1ec $::errorCode"; puts "c1ei [lindex [split $::errorInfo \n] 0]"}
  eval {incr f}
  return [list $l $s $b]
}
proc p1 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e -9223372036854775807; set f 0x10; 
  incr b
  set f [expr {$d}]
  for {set i2 0} {$i2 < 11} {incr i2} {
    break
  }
  set d 0x10
  puts [list $a $l]
  set f [dict exists $a {k 3}]
  set d [expr {max(($d | ($b - 2.0)), +$f)}]
  set e [expr {$d != 2147483647}]
  return [list $l $s $b]
}
proc p2 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a 4; set b -10; set c 1; set d 2; set e -9223372036854775808; set f -4; 
  set b [llength $b]
  set c $f
  foreach {c b} $c {
    set a $b
    puts [expr {(($e / (9223372036854775808 || -3)) eq "0x10")}]
    unset d
    set c [lindex $l $d]
  }
  set rc [catch {
    lappend b +5
  } m]; puts "c3 $rc $m"; if {$rc == 1} {puts "c3ec $::errorCode"; puts "c3ei [lindex [split $::errorInfo \n] 0]"}
  if {$c == $d} {
    puts [list $d $dd]
    if {$b >= $a} {return [expr {(sqrt(2) eq ($a | 9))}]}
    set e [expr {9223372036854775807}]
  } elseif {$b <= 16} {
    for {set i4 0} {$i4 < 12} {incr i4} {
      set c [dict get $dd k0]
    }
    set d [p1 $b 8 [expr {((1 eq $e) eq (2 ne $c))}] [expr {$d}]]
  }
  for {set i5 0} {$i5 < 47} {incr i5} {
    upvar 1 g0 u; set c [info exists u]
  }
  set c [p0 $c abc 1]
  return [list $l $s $e]
}
proc p3 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d 7; set e 3; set f 2147483648; 
  set e [apply {{a {b 2}} {
    for {set i6 0} {$i6 < 17} {incr i6} {
      set f $i6
      set rc [catch {
        set p [expr {(($b > $a ? ($e ** 3) : ($e eq "no")) - (($i6 << 32) > 16))}]
      } m]; puts "c7 $rc $m"; if {$rc == 1} {puts "c7ec $::errorCode"; puts "c7ei [lindex [split $::errorInfo \n] 0]"}
      if {4294967295} break
    }
    set a [expr {~(($d ne $a) eq $b)}]
  }} [list 007 12]]
  set b [p2]
  switch -exact -- $f {
    1e300 {
      set a [p0 { 12 } $e true]
      incr f
    }
    3.0e2 {
      set b [expr {$c + $f}]
    }
    -3 {
      append s [expr {(($d eq $d) eq 4611686018427387904)}] $a
    }
    default {
      append s -6 [expr {$e}] 2.0
      lappend l [list 1 1e300] -9223372036854775808
    }
  }
  for {set i8 0} {$i8 < 24} {incr i8} {
    dict incr dd k1
    puts [expr {$e}]
    set f $i8
  }
  set c [expr {(-1 || ((-9223372036854775807 - $b) || ($d != $f ? -0.0 : $d)))}]
  set a -19
  return [list $l $s [expr {($f == $a ? ($e / $b) : $a)}]]
}
proc p4 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b 20; set c -10; set d -0.0; set e 4294967296; set f -14; 
  set c [string index $b 9223372036854775808]
  if {((-9223372036854775807 << 55) <= $c)} {
    incr d $a
    set b [incr a -2147483648]
  }
  set p [expr {(max((17 || "no"), $d) != (($b - $a) ^ !2))}]
  incr e
  set f $d
  puts [expr {$b}]
  return [list $l $s [llength $b]]
}
set rc [catch {
    switch $c {
      -9223372036854775809 {
        set p [expr {$e}]
      }
      20 {
        incr d
      }
    }
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 no -4 -9223372036854775809} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 [expr {sqrt($e)}] $b $b 0} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 $a $e [expr {$e}]} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 abc} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 $d -8 $d} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 1e3 [expr {2}] $e $a} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 [list {a b} 007] $c $f} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 -10} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 109
#   mem: 399731
#   output:
#   top 0 1
#   2.0 {1 2 3}
#   c1 0 
#   r0 0 {1 2 3} {} -4
#   1.0 {1 2 3}
#   r1 1 can't use floating-point value as operand of "|"
#   rec ARITH DOMAIN {floating-point value}
#   rei can't use floating-point value as operand of "|"
#   0
#   r2 1 can't read "d": no such variable
#   rec TCL READ VARNAME
#   rei can't read "d": no such variable
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 109
#   mem: 404027
#   output:
#   top 0 1
#   2.0 {1 2 3}
#   c1 0 
#   r0 0 {1 2 3} {} -4
#   1.0 {1 2 3}
#   r1 1 can't use floating-point value as operand of "|"
#   rec ARITH DOMAIN {floating-point value}
#   rei can't use floating-point value as operand of "|"
#   0
#   r2 1 can't read "d": no such variable
#   rec TCL READ VARNAME
#   rei can't read "d": no such variable
#   
