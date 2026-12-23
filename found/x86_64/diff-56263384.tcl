# jit-fuzz: seed 56263384, mode jit-t0, compute limit 2000000, memory limit 142808, stress 0, first failed allocation 33
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a { 12 }; set c 0; set d -2147483648; set e -2; 
proc p0 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a 0; set b 2147483647; set c 9223372036854775806; set d {}; set e -2; set f 3037000500; 
  if {$e < $b} {error x {custom info} {A B C}}
  set p [expr {double(1.5)}]
  set e [expr {$e && $b}]
  set d [expr {$c ne $c}]
  set rc [catch {
    puts [expr {($a / (($c <= $a ? $b : $c) + 20))}]
    set d 12
    set q [expr {(int($d) << 32)}]
  } m]; puts "c1 $rc $m"; if {$rc == 1} {puts "c1ec $::errorCode"; puts "c1ei [lindex [split $::errorInfo \n] 0]"}
  set d [lindex $b end+1]
}
proc p1 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a -1; set b -9223372036854775808; set c 1e308; set d 4294967295; set e 4294967295; set f 4611686018427387904; 
  set f [lindex $b end+1]
  set q [expr {9223372036854775806}]
  set d [expr {$e + $a}]
  set a [incr c 9223372036854775807]
  set a [string index $a end]
  set c $f
  set q [expr {(-9223372036854775809 * (($c ne $b) + ($b / -1)))}]
  set b [p0]
  set a {x y z w}
  return [list $l $s $e]
}
proc p2 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d 19; set e 7; set f -2; 
  set a [incr d 0]
  for {set i2 0} {$i2 < 41} {incr i2} {
    dict incr dd {k 3} 0
    set c [lindex $a $i2]
    global g0 g1; incr g0; set e $g1
    rename p1 p1_r; set c [info commands p1*]; rename p1_r p1
  }
  set b [incr e -9223372036854775808]
  return [list $l $s {a {b c}}]
}
proc p3 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b -2147483649; set c -18; set d 4294967296; set e 0; set f 4611686018427387904; 
  set c [p0]
  for {set i3 0} {$i3 < 30} {incr i3} {
    set w4 0; while {$w4 < 1} {incr w4; {
      if {[string length $b] > 0} continue
      rename p1 p1_r; set a [info commands p1*]; rename p1_r p1
      if {$e <= $b} {
        set d $f
      }
      foreach {d} $d {
        set a [expr {$f ^ -1}]
        set c [lassign $b d e a]
      }
    }}
  }
  if {$f == $f} {return -code 7 seven}
  puts [expr {"true"}]
  lappend a -0.0
  puts [list $d $p]
  set f $b
  set f $e
  set e [expr {$f | -1}]
  return [list $l $s 2147483647]
}
proc p4 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b 2.0; set d -10; set e -2147483649; set f -12; 
  incr b 17
  append a 2147483647 $d {x y z w}
  try {
    set c [expr {$c + 7}]
  } on error {m o} {puts "t5e $m [dict get $o -errorcode]"} on 3 {} {puts t5b} on 4 {} {puts t5c}
  foreach {b e c} $c {
    lappend a $d
    set c [p0]
  }
  set b [string index $c 4294967295]
  unset d
  upvar 1 g0 u; set a [info exists u]
  set b [dict get $dd k1]
  if {(-17 - ($e ** 4))} {
    dict incr dd {k 3}
    for {set i6 0} {$i6 < 22} {incr i6} {
      continue
      if {((0 && 9223372036854775808) ^ ("0x10" + -18))} {
        puts "v $e"
      } else {
        dict incr dd k1 -9223372036854775808
      }
      append s $d [expr {(("0x10" ne $i6) eq "true")}]
    }
  } else {
    incr d 2147483647
  }
  return [list $l $s 9223372036854775806]
}
set rc [catch {
    lappend a [llength $c]
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 true $d -8} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 -2} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 [list 9 abc] $a 1.5} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 {a {b c}}} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"
p0

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 24
#   mem: 277888
#   output:
#   top 0 12 1
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 24
#   mem: 282152
#   output:
#   top 0 12 1
#   
