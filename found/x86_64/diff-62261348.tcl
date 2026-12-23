# jit-fuzz: seed 62261348, mode jit-default, compute limit 2000000, memory limit 214757, stress 0, first failed allocation 31
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a -9223372036854775808; set b -9223372036854775809; set c 3037000500; set d -2147483649; set e 7; 
proc p0 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e {a b}; set f 2; 
  set q [expr {$b}]
  for {set i1 0} {$i1 < 15} {incr i1} {
    set w2 0; while {$w2 < 3} {incr w2; {
      if {[string length $b] > 3} continue
    }}
    switch -exact -- $c {
      007 {
        set f [dict get $dd k2]
        set b [list 4294967295 $i1 [expr {((9223372036854775806 & 11) % +"1e3")}] no]
      }
      default {
        incr d $a
        global g0 g1; incr g0; set d $g1
      }
    }
    dict incr dd k0
    puts [expr {((([string length $b] > 0 ? -6 : 3037000500) < 1e300) / 4294967295)}]
  }
  foreach {a} $f {
    uplevel 1 [list set g1 $f]
  }
  set c $f
  return [list $l $s {x y z w}]
}
proc p1 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c 3037000500; set d -9; set f -9223372036854775809; 
  set rc [catch {
    set q [expr {((([string length $d] > 0 ? 0 : 1e308) && (-18 + $f)) == (bool(0) ^ ($e > -9223372036854775808 ? -1 : $d)))}]
    incr d
  } m]; puts "c3 $rc $m"; if {$rc == 1} {puts "c3ec $::errorCode"; puts "c3ei [lindex [split $::errorInfo \n] 0]"}
  set e [yield $c]
  set p [expr {($c - (($f * $d) % +$a))}]
  set e [p0 $d $d 4294967296 -17]
  set a [dict exists $dd {k 3}]
  set c [llength $c]
  switch -exact -- $c {
    -11 {
      for {set i4 0} {$i4 < 24} {incr i4} {
        append s -9223372036854775807 007 $d
        global g0 g1; incr g0; set c $g1
        dict set dd k0 -2147483649
        set c [dict get $dd {k 3}]
      }
      set e [dict get $dd {k 3}]
    }
  }
  rename p0 p0_r; set d [info commands p0*]; rename p0_r p0
  rename p0 p0_r; set d [info commands p0*]; rename p0_r p0
}
proc p2 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e -9223372036854775809; set f 0; 
  set b [list 9223372036854775807 -9223372036854775809 3]
  lappend b 2147483647 $f
  append c 0 1e3
  if {$f <= $e} {
    set rc [catch {
      set d 2.0
      set w6 0; while {$w6 < 11} {incr w6; {
        append s [expr {$c}] 9223372036854775807 [llength $a]
      }}
      set e 2147483647
    } m]; puts "c5 $rc $m"; if {$rc == 1} {puts "c5ec $::errorCode"; puts "c5ei [lindex [split $::errorInfo \n] 0]"}
    set a $b
    set q [expr {($d <= ($b ** 0))}]
  }
  set q [expr {(($a / ("+5" || $d)) << 28)}]
  return [list $l $s 0b101]
}
proc p3 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b -2147483648; set c 20; set d 4611686018427387904; set e {x y z w}; set f 3037000500; 
  if {(1 != ($b + $e))} {
    if {$f <= $e} {error {two words}}
    dict set dd k2 18
  } elseif {$f <= 9223372036854775806} {
    set b [lindex $c $f]
    if {$c < $d} {
      lset l -9223372036854775809 [list 2147483647 0x10]
    } elseif {$d < $d} {
      set q [expr {$b}]
    } else {
      foreach {a} $d {
        set e [expr {$b % 9223372036854775806}]
      }
      set b 9223372036854775806
    }
  } else {
    incr f $b
    set f 1
  }
  if {$d <= $e} {return -code ok fine}
  puts "v $d"
  lappend c $d
  set w7 0; while {$w7 < 24} {incr w7; {
    foreach {d d e} {} {
      if {$e == 4611686018427387904} continue
      set w8 0; while {$w8 < 6} {incr w8; {
        incr a 7
        global g0 g1; incr g0; set b $g1
      }}
      unset f
    }
  }}
  set c [string index $e 4]
  return [list $l $s 0]
}
proc p4 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a 16; set c no; set d -13; set e -12; set f -9223372036854775808; 
  set f [incr a -8]
  if {$a == $d} {
    incr d 0
    set b [list $f -10 $a]
  }
  set e [dict get $dd k1]
  set rc [catch {
    set f $e
    set e [dict get $dd k2]
  } m]; puts "c9 $rc $m"; if {$rc == 1} {puts "c9ec $::errorCode"; puts "c9ei [lindex [split $::errorInfo \n] 0]"}
  try {
    foreach {e a b} {0 3037000500 -0 3037000500 3.0e2 -12 2147483648} {
      set a [dict size $dd]
    }
  } on error {m o} {puts "t10e $m [dict get $o -errorcode]"} on 3 {} {puts t10b} on 4 {} {puts t10c} finally {puts t10f}
  puts [expr {$f}]
}
proc p5 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d 1e300; set e 7; set f 4294967296; 
  foreach {b b} $f {
    if {1} {error {two words}}
    uplevel 1 {set g0 [expr {$g0 + 1}]}
  }
  set p [expr {(-2.0 < ((2 << 12) ^ 2147483648))}]
  set l [list 4294967295]
  set w11 0; while {$w11 < 4} {incr w11; {
    switch -exact -- $e {
      3.0e2 {
        set c [p2 -2 {a b} $w11 $w11]
      }
      default {
        set c [llength $b]
        set d [incr b -17]
      }
    }
    set a 4294967296
    global g0 g1; incr g0; set a $g1
  }}
  set b [expr {$e % -3}]
  set b [llength $l]
  append a [list 4294967295 0]
  set b [p0 -1 -2147483648 [list -8 5] -2147483649]
  if {$e <= $f} {return 1}
}
set rc [catch {
    set w12 0; while {$w12 < 38} {incr w12; {
      append c $w12 $w12
      set w13 0; while {$w13 < 4} {incr w13; {
        set f $g0
      }}
    }}
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 -2 1.5 {x y z w} [llength $c]} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 [list 3.0e2 2]} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 {a b} abc {a b} $f} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 [list -1e-5 1e3]} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p5 [expr {((-2 < -1) || $b)}] { 12 } 15} m]; puts "r5 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 3.0e2 -18 [llength $e] [expr {($a != (2.0 < $d))}]} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 [list -2 2]} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 $d 7 [list 007 1] $b} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 $a} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p5 2.0 -2147483648 $a} m]; puts "r5 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 97
#   mem: 419350
#   output:
#   top 1 invalid command name "
#         append c $w12 $w12
#         set w13 0; while {$w13 < 4} {incr w13; {
#           set f $g0
#         }}
#       "
#   topec TCL LOOKUP COMMAND {
#         append c $w12 $w12
#         set w13 0; while {$w13 < 4} {incr w13; {
#           set f $g0
#         }}
#       }
#   topei invalid command name "
#   r0 1 invalid command name "
#         if {[string length $b] > 3} continue
#       "
#   rec TCL LOOKUP COMMAND {
#         if {[string length $b] > 3} continue
#       }
#   rei invalid command name "
#   c3 1 can't read "e": no such variable
#   c3ec TCL READ VARNAME
#   c3ei can't read "e": no such variable
#   r1 1 yield can only be called in a coroutine
#   rec TCL COROUTINE ILLEGAL_YIELD
#   rei yield can only be called in a coroutine
#   r2 1 can't read "f": no such variable
#   rec TCL LOOKUP VARNAME f
#   rei can't read "f": no such variable
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 98
#   mem: 419350
#   output:
#   top 1 invalid command name "
#         append c $w12 $w12
#         set w13 0; while {$w13 < 4} {incr w13; {
#           set f $g0
#         }}
#       "
#   topec TCL LOOKUP COMMAND {
#         append c $w12 $w12
#         set w13 0; while {$w13 < 4} {incr w13; {
#           set f $g0
#         }}
#       }
#   topei invalid command name "
#   r0 1 invalid command name "
#         if {[string length $b] > 3} continue
#       "
#   rec TCL LOOKUP COMMAND {
#         if {[string length $b] > 3} continue
#       }
#   rei invalid command name "
#   c3 1 can't read "e": no such variable
#   c3ec TCL READ VARNAME
#   c3ei can't read "e": no such variable
#   r1 1 yield can only be called in a coroutine
#   rec TCL COROUTINE ILLEGAL_YIELD
#   rei yield can only be called in a coroutine
#   r2 1 can't read "f": no such variable
#   rec TCL LOOKUP VARNAME f
#   rei can't read "f": no such variable
#   
