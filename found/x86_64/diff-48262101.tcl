# jit-fuzz: seed 48262101, mode jit-default, compute limit 2000000, memory limit 220073, stress 0, first failed allocation 5
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a 2147483648; set b -9223372036854775808; set c 0b101; set d 9223372036854775808; set f -18; 
proc p0 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b 2.0; set d 16; set e 9223372036854775807; 
  set b [expr {$d ne 4611686018427387904}]
  set d [list {a b} 2.0]
  return [list $l $s $d]
}
proc p1 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e 13; set f -1; 
  set d [incr b -2]
  set d [expr {sqrt(((4294967295 & "a b") + ("a b" < $b)))}]
  if {$a >= 1} {return [expr {$d}]}
}
proc p2 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d 4294967296; set e -1; set f -2; 
  set b [list 0b101 -1e-5 -0 0b101]
  set rc [catch {
    for {set i2 0} {$i2 < 8} {incr i2} {
      set d [expr {$i2 < 1}]
      if {$c >= 4611686018427387904} {error {two words}}
      foreach {a e} {-2} {
        set a [string index $e 4]
        set d [string length $c]
        incr d
        lset l $b [llength $b]
      }
      set d [lindex $c 0]
    }
  } m]; puts "c1 $rc $m"; if {$rc == 1} {puts "c1ec $::errorCode"; puts "c1ei [lindex [split $::errorInfo \n] 0]"}
  rename incr _incr_s; proc incr args {tailcall _incr_s {*}$args}
    uplevel #0 {incr ::tc}
    global g0 g1; incr g0; set f $g1
  rename incr {}; rename _incr_s incr
  switch -exact -- $f {
    1e308 {
      set p [expr {sqrt((4294967296 ** 1))}]
      dict incr dd k1 4294967295
    }
    8 {
      trace add variable c read {apply {{n1 n2 op} {upvar 1 $n1 x; set x 1000}}}
      lappend c [list 1e3 true] $b
    }
    -9223372036854775807 {
      if {$d > $c} {
        set q [expr {(($c * +0) << 18)}]
      }
      puts [list $d $l]
    }
    default {
      set w3 0; while {$w3 < 46} {incr w3; {
        upvar 1 s u; set d [info exists u]
        incr a $d
      }}
      for {set i4 0} {$i4 < 43} {incr i4} {
        if {$a == -9223372036854775808} break
      }
    }
  }
  set c [dict size $a]
  switch -exact -- $c {
    -0 {
      set c [lindex $b 4]
    }
    default {
      foreach {b} $d {
        if {$d <= 2} {return -code return up}
      }
    }
  }
  set f [expr {!(max(2, $a) + (7 | 4611686018427387904))}]
  set c [p1 [expr {(($a eq $f) & ($b == $a))}] [llength $a] $b {x y z w}]
  lassign $l f c e
}
proc p3 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b 1; set c -9; set d 1; set e {a b}; set f 2147483648; 
  global g0 g1; incr g0; set d $g1
  set d [expr {((($b + $e) <= ($f || 6)) && int(($e <= 1 ? "0x10" : 0)))}]
  set b 4611686018427387904
  unset c
  set l [list [list 2147483647 -2] { 12 } [list 0b101 7]]
  set d [expr {$b | $f}]
  uplevel #0 {incr ::tc}
  set b [yield $e]
  set e [expr {(((4611686018427387904 ^ -17) && ($f == $a ? $a : $e)) ne (~1.5 | $b))}]
  return [list $l $s [expr {($b + "10")}]]
}
proc p4 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e 4294967296; 
  puts "v $a"
  set e [dict size $dd]
  set d [dict get $a k0]
  set f [list -10 1.5]
  set e [append s {a b} $d [llength $d]]
  try {
    dict incr dd k0 2
    set e [expr {$d == $b}]
    dict incr b k0 6
  } on error {m o} {puts "t5e $m [dict get $o -errorcode]"} on 3 {} {puts t5b} on 4 {} {puts t5c} finally {puts t5f}
  unset a
  return [list $l $s 1e3]
}
proc p5 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a 4294967296; set c 3037000500; set e 0; set f 1; 
  incr e
  dict set dd k0 -0
  trace add variable f unset {apply {{n1 n2 op} {incr ::tc 100}}}
  return [list $l $s -2147483648]
}
set rc [catch {
    set e [lindex $c $c]
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    for {set i6 0} {$i6 < 36} {incr i6} {
      set e [list {x y z w} -6]
      set c [dict get $dd k0]
      set c [list 4294967296 $e -1e-5]
      append a true [llength $f] [llength $f]
    }
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    set w7 0; while {$w7 < 32} {incr w7; {
      if {$c <= 1} break
      set a -2
      puts "v $f"
      if {$w7 > $f} {error {two words}}
    }}
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 $a $f -2 $f} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 [llength $c] 9223372036854775808 $f} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 $e} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 [expr {$c}] [expr {(($c < 4294967296 ? -20 : 3037000500) != $b)}] [llength $e] $a} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p5} m]; puts "r5 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 -9223372036854775807 { 12 } $d $d} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 [llength $a] {1 2 3} [expr {(($e <= 1) + !$a)}]} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 -9223372036854775807} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 [expr {$b}] $f $b $e} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p5} m]; puts "r5 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 487
#   mem: 432968
#   output:
#   top 0 
#   top 0 
#   top 1 invalid command name "
#         if {$c <= 1} break
#         set a -2
#         puts "v $f"
#         if {$w7 > $f} {error {two words}}
#       "
#   topec TCL LOOKUP COMMAND {
#         if {$c <= 1} break
#         set a -2
#         puts "v $f"
#         if {$w7 > $f} {error {two words}}
#       }
#   topei invalid command name "
#   r0 0 {1 2 3} {} {{a b} 2.0}
#   r1 1 can't use non-numeric string as operand of "&"
#   rec ARITH DOMAIN {non-numeric string}
#   rei can't use non-numeric string as operand of "&"
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 478
#   mem: 424041
#   output:
#   top 0 
#   top 0 
#   top 1 invalid command name "
#         if {$c <= 1} break
#         set a -2
#         puts "v $f"
#         if {$w7 > $f} {error {two words}}
#       "
#   topec TCL LOOKUP COMMAND {
#         if {$c <= 1} break
#         set a -2
#         puts "v $f"
#         if {$w7 > $f} {error {two words}}
#       }
#   topei invalid command name "
#   r0 0 {1 2 3} {} {{a b} 2.0}
#   r1 1 can't use non-numeric string as operand of "&"
#   rec ARITH DOMAIN {non-numeric string}
#   rei can't use non-numeric string as operand of "&"
#   
