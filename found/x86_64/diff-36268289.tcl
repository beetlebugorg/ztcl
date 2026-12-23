# jit-fuzz: seed 36268289, mode jit-t0, compute limit 2000000, memory limit 206140, stress 0, first failed allocation 5
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a -1; set b -2147483649; set c 2147483647; set d 2147483648; set e 0; set f 4294967296; 
proc p0 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c 2147483647; set d 4294967295; set e -2147483649; 
  set e [dict get $dd k0]
  dict incr dd k1 1
  incr b
  foreach {c a a} {-13 -9223372036854775807 1e3 -2 {1 2 3} -9223372036854775807 -0 007 15 007 {a {b c}} -2 -9223372036854775808 3037000500 -9223372036854775809 { 12 } -2147483649 -13 2147483647 19 1e300} {
    set b [expr {$d | $e}]
  }
  return [list $l $s -0]
}
proc p1 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b 2147483647; set c 16; set d -10; set e 4611686018427387904; set f 9223372036854775808; 
  set rc [catch {
    lappend a -2
    trace add variable d write {apply {{n1 n2 op} {incr ::tc}}}
  } m]; puts "c1 $rc $m"; if {$rc == 1} {puts "c1ec $::errorCode"; puts "c1ei [lindex [split $::errorInfo \n] 0]"}
  switch -exact -- $e {
    14 {
      set b [expr {((9 / ($f > 2)) < (("007" ^ $b) - 7))}]
      set e [llength $a]
    }
    {a {b c}} {
      for {set i2 29} {$i2 > 0} {incr i2 -1} {
        if {((4611686018427387904 >= $d) > ("a b" == $i2))} {return -code error bad}
        lappend l $a $e
        lappend b $i2
        set c [string index $d 4294967296]
      }
      set a [list 0b101 3.0e2]
    }
    9223372036854775806 {
      append s [expr {((9223372036854775808 + $d) | +$a)}]
      set d [p0 $d 9223372036854775808]
    }
  }
  return [list $l $s [list 1e308 -0]]
}
proc p2 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a 20; set b -9223372036854775808; set c 4294967296; set d -10; set e 1; set f 4611686018427387904; 
  set f [expr {$c + $b}]
  rename expr _expr_s; proc expr args {tailcall _expr_s {*}$args}
    eval "set d $e"
    append c $a $f
  rename expr {}; rename _expr_s expr
  set rc [catch {
    if {$e == $f} {return $f}
    foreach {d} {-1 0.1 -10 1e3 2147483648 9223372036854775807 -0 -5} {
      if {[string length $a] > 0} continue
      set d [apply {{a {b 2}} {
        global g0 g1; incr g0; set c $g1
        incr d 2
        lset b 0 $d
      }} 9223372036854775808]
      set w4 0; while {$w4 < 0} {incr w4; {
        incr d
        if {$d >= $c} break
        incr e
        set c 2
      }}
      set b [incr d -2147483649]
    }
  } m]; puts "c3 $rc $m"; if {$rc == 1} {puts "c3ec $::errorCode"; puts "c3ei [lindex [split $::errorInfo \n] 0]"}
  set d [string length $d]
  append s $e {} $b
}
proc p3 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d 9223372036854775808; set e -1; set f 2; 
  upvar 1 g0 u; set b [info exists u]
  set b [string length $b]
  if {(($f == $c) >= 9223372036854775807)} {
    set a [dict exists $dd {k 3}]
    switch -exact -- $d {
      14 {
        incr d
      }
      default {
        set f 2147483648
        puts "v $b"
      }
    }
    eval [list set f [expr {!"abc"}]]
  } elseif {(($b eq $d) + (9223372036854775808 + "abc"))} {
    set rc [catch {
      set d [dict exists $dd k1]
      set f $c
    } m]; puts "c5 $rc $m"; if {$rc == 1} {puts "c5ec $::errorCode"; puts "c5ei [lindex [split $::errorInfo \n] 0]"}
  }
  set f [expr {(7 >= ($f / $f))}]
  set w6 0; while {$w6 < 27} {incr w6; {
    incr a
    lappend l $c
    set f [lindex $l $a]
  }}
  if {$f != -9223372036854775807} {
    global g0 g1; incr g0; set d $g1
    set q [expr {-2}]
  }
  return [list $l $s -0]
}
set rc [catch {p0 { 12 } [llength $e]} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 1} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 -7} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 [expr {(($d & 1) & 0)}] [expr {3.0e2}]} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 $e} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 0b101} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 149
#   mem: 403173
#   output:
#   r0 0 {1 2 3} {} -0
#   c1 0 
#   r1 0 {1 2 3} {} {1e308 -0}
#   c3 0 
#   r2 0 1-9223372036854775808
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 148
#   mem: 398909
#   output:
#   r0 0 {1 2 3} {} -0
#   c1 0 
#   r1 0 {1 2 3} {} {1e308 -0}
#   c3 0 
#   r2 0 1-9223372036854775808
#   
