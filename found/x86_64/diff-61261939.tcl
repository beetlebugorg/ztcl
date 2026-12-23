# jit-fuzz: seed 61261939, mode jit-t0, compute limit 2000000, memory limit 163496, stress 0, first failed allocation 27
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a -17; set b 9223372036854775807; set c -2147483649; set d 7; set e -2; set f -2147483649; 
proc p0 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b 17; set c 4294967295; set d 5; set e -1; set f 3037000500; 
  append s -9223372036854775808 [list 4 -5]
  set b [llength $l]
  set d [expr {$d & 7}]
  incr b
  for {set i1 0} {$i1 < 35} {incr i1} {
    append s [llength $c] {1 2 3}
    if {$i1 > 8} {return [list -9223372036854775808 -9223372036854775807]}
    try {
      incr e
      puts [list $e $dd]
      incr f 7
    } on error {m o} {puts "t2e $m [dict get $o -errorcode]"} on 3 {} {puts t2b} on 4 {} {puts t2c}
  }
  incr f $a
  set w3 0; while {$w3 < 37} {incr w3; {
    uplevel 1 [list set g1 $w3]
    dict incr dd k0
    rename lset _lset_s; proc lset args {tailcall _lset_s {*}$args}
      dict set a k2 3037000500
      set e [dict size $a]
      set rc [catch {
        set e [expr {($w3 != (("10" - 1) - $a))}]
      } m]; puts "c4 $rc $m"; if {$rc == 1} {puts "c4ec $::errorCode"; puts "c4ei [lindex [split $::errorInfo \n] 0]"}
    rename lset {}; rename _lset_s lset
  }}
  set c $b
}
proc p1 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b 14; set d 9223372036854775807; set e 2147483648; set f -9223372036854775807; 
  if {$f <= -16} {
    dict incr dd k2 9223372036854775807
  }
  set d [apply {{a {b 2}} {
    set b [list 7]
    for {set i5 5} {$i5 > 0} {incr i5 -1} {
      unset -nocomplain b
      set e [llength $c]
      if {(1e300 > ~10)} continue
    }
  }} [list 14 -9223372036854775809]]
  set f 2147483647
  return [list $l $s 4611686018427387904]
}
proc p2 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e 2; set f 4611686018427387904; 
  foreach {e d e} {1e308 -5 3 8 -0 -6 2147483647 -9223372036854775809 0b101 -9223372036854775809 no 0b101} {
    set f $b
    foreach {c} {} {
      set f [dict exists $dd {k 3}]
      if {$e > -9223372036854775807} {
        set a [list $e [expr {$c}] $g0 abc]
        if {(($a <= "007") & -9223372036854775807)} continue
      } else {
        incr b $b
        set c 9
      }
      set f [lindex $l -9223372036854775808]
      if {$f >= 4611686018427387904} break
    }
    set d [lindex $a 4]
  }
  set d [expr {$f % 3037000500}]
  uplevel 1 {set g0 [expr {$g0 + 1}]}
  set d [expr {$b & $c}]
  switch -exact -- $a {
    5 {
      rename lindex _lindex_s; proc lindex args {tailcall _lindex_s {*}$args}
        set b [llength $l]
        set b [append a $e 7]
        trace add variable e write {apply {{n1 n2 op} {incr ::tc}}}
      rename lindex {}; rename _lindex_s lindex
    }
    007 {
      for {set i6 8} {$i6 > 0} {incr i6 -1} {
        puts [list $f $l]
        append c {a {b c}} [llength $d] $e
        set q [expr {!((-8 ne $f) - ("007" - $a))}]
        incr d
      }
    }
    2 {
      set d [incr e 7]
      set a $d
    }
    default {
      dict incr dd {k 3}
      puts [expr {((0 ^ $e) && $e)}]
    }
  }
  puts [expr {(-20 <= bool($b))}]
  lappend b $c $g0
  if {$e <= $a} {
    incr d $e
    set f [incr e -2147483649]
    puts "v $b"
  } else {
    uplevel 1 {set g0 [expr {$g0 + 1}]}
    set rc [catch {
      switch $a {
        -0 {
          set d [incr c -9223372036854775809]
          set c 0
        }
        -2 {
          lappend a {x y z w}
          set d [expr {$e | $b}]
        }
        default {
          incr e
          unset d
        }
      }
      set f [dict size $dd]
    } m]; puts "c7 $rc $m"; if {$rc == 1} {puts "c7ec $::errorCode"; puts "c7ei [lindex [split $::errorInfo \n] 0]"}
  }
}
proc p3 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e 9223372036854775808; set f -11; 
  set q [expr {$d}]
  set rc [catch {
    set rc [catch {
      set b [lassign $b a a]
      set a [llength $e]
      puts [expr {$b}]
    } m]; puts "c9 $rc $m"; if {$rc == 1} {puts "c9ec $::errorCode"; puts "c9ei [lindex [split $::errorInfo \n] 0]"}
    set c [expr {$d > -3}]
    incr c
  } m]; puts "c8 $rc $m"; if {$rc == 1} {puts "c8ec $::errorCode"; puts "c8ei [lindex [split $::errorInfo \n] 0]"}
  set w10 0; while {$w10 < 30} {incr w10; {
    set e [incr e 3037000500]
  }}
  return [list $l $s {a {b c}}]
}
proc p4 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e -10; 
  if {$d < $f} {
    incr b $d
  }
  set d 0x10
}
set rc [catch {p0 $c} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 [list 2 -0.0]} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 [llength $c] $e {a {b c}} $f} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 [expr {$e}] 4611686018427387904 [llength $c] [expr {7}]} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 $f [list 0x10 2] true} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 -2147483648} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 $b} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 [llength $a] [llength $b] -1e-5 $d} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 -18 [expr {$c}] 007 $c} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 $e $c -0} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 140
#   mem: 322786
#   output:
#   0 {k0 1}
#   1 {k0 1}
#   2 {k0 1}
#   3 {k0 1}
#   4 {k0 1}
#   5 {k0 1}
#   6 {k0 1}
#   7 {k0 1}
#   8 {k0 1}
#   r0 0 -9223372036854775808 -9223372036854775807
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 151
#   mem: 323919
#   output:
#   0 {k0 1}
#   1 {k0 1}
#   2 {k0 1}
#   3 {k0 1}
#   4 {k0 1}
#   5 {k0 1}
#   6 {k0 1}
#   7 {k0 1}
#   8 {k0 1}
#   r0 0 -9223372036854775808 -9223372036854775807
#   
