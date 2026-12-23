# jit-fuzz: seed 57261761, mode tier2-default, compute limit 2000000, memory limit 215214, stress 0, first failed allocation 26
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a 1e3; set b 2147483647; set e 2147483647; set f {a b}; 
proc p0 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d {x y z w}; set e 2147483648; set f 3037000500; 
  set f [llength $b]
  set f [expr {$b + 2147483648}]
  lappend a $b 4611686018427387904
  set a $b
}
proc p1 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e 1; set f -1; 
  incr b 4294967296
  set d [dict get $dd k2]
  eval [list set f $b]
  lappend l 007
  set e [expr {((-$c <= bool($c)) != $d)}]
  incr f -2147483649
  if {("007" ** 2)} {
    set c [list $a no]
  } else {
    set e [expr {$f + $d}]
    incr d $d
  }
  set a [p0 $f 0 $b]
  dict incr b k2
}
proc p2 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set f 18; 
  puts "v $a"
  set e [expr {-($c < $a)}]
  if {$f <= $b} {return -code return up}
  if {[string length $a] > 3} {return -code 7 seven}
  trace add variable d unset {apply {{n1 n2 op} {incr ::tc 100}}}
  for {set i1 24} {$i1 > 0} {incr i1 -1} {
    set c [list -17 $b [list -9223372036854775809 2147483648] $b]
    dict set dd k2 $e
  }
  incr a
  return [list $l $s [expr {$a}]]
}
proc p3 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b -9223372036854775807; set c -9223372036854775807; set d -2147483649; set e -2147483648; set f -9223372036854775809; 
  lappend l +5
  for {set i2 0} {$i2 < 20} {incr i2} {
    set b [expr {$e <= 4294967296}]
  }
  lset l 5 [expr {1.5}]
  set f [expr {(($d < 2147483647 ? ($a & $d) : ~$b) - (($e - $d) ne (9223372036854775808 <= 16)))}]
  set e [yield $e]
  lassign $l b d
}
proc p4 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a 9223372036854775808; set b 2; set c -2147483649; set d 4294967296; set e 6; set f 9223372036854775807; 
  incr e
  puts [expr {$d}]
  switch -exact -- $c {
    1 {
      lappend a $d
    }
    default {
      lappend b [list 2 13]
      switch -exact -- $d {
        9223372036854775808 {
          incr b -10
        }
        -9223372036854775808 {
          incr d 4611686018427387904
          if {$f >= $d} {return [list 2 -9223372036854775809]}
        }
        0 {
          puts "v $d"
        }
        default {
          set d [incr d -2]
          set e [incr b 9223372036854775807]
        }
      }
    }
  }
  set b [expr {$a || 4294967296}]
  try {
    incr f
  } on error {m o} {puts "t3e $m [dict get $o -errorcode]"} on 3 {} {puts t3b} on 4 {} {puts t3c} finally {puts t3f}
  for {set i4 0} {$i4 < 48} {incr i4} {
    set w5 0; while {$w5 < 4} {incr w5; {
      set e [lindex $c $d]
      set d [expr {($w5 == (-2147483649 != $b))}]
      set c no
    }}
    uplevel 1 [list set g1 $i4]
  }
  if {[string length $f] > 0} {return 0.1}
}
proc p5 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c 3037000500; set d 2147483647; set e 7; set f 9223372036854775808; 
  foreach {a f f} {9223372036854775806 3.0e2 2147483647 2147483648 -18} {
    lappend b 1e308
    if {$e < 2} {return -code break}
    set a [lset l 3 $a]
    if {$d < $c} {error {two words}}
  }
  set a -1e-5
  set rc [catch {
    switch $f {
      9223372036854775807 {
        incr c $f
        lset l 2 [expr {($a ne bool($c))}]
      }
      10 {
        set c 7
      }
    }
    puts [list $f $l]
    set a [string length $d]
  } m]; puts "c6 $rc $m"; if {$rc == 1} {puts "c6ec $::errorCode"; puts "c6ei [lindex [split $::errorInfo \n] 0]"}
  set d [string length $d]
  set c 2.0
  return [list $l $s [llength $f]]
}
set rc [catch {
    set rc [catch {
      puts [list $d $p]
      set b [p5 4294967296]
    } m]; puts "c7 $rc $m"; if {$rc == 1} {puts "c7ec $::errorCode"; puts "c7ei [lindex [split $::errorInfo \n] 0]"}
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    set w8 0; while {$w8 < 13} {incr w8; {
      for {set i9 0} {$i9 > 0} {incr i9 -1} {
        set q [expr {($a ? ($c * ($c eq $a)) : ("abc" || 1.5))}]
      }
      dict set dd k0 {1 2 3}
      switch -exact -- $b {
        2147483647 {
          set e [incr e 0]
        }
        3037000500 {
          incr c
        }
        {a b} {
          incr e $b
          uplevel 1 {set g0 [expr {$g0 + 1}]}
        }
        default {
          set a [incr d -9223372036854775808]
          set e [append c [expr {$e}] $w8 $d]
        }
      }
      lset a 0 $w8
    }}
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    set rc [catch {
      set c [apply {{a {b 2}} {
        lassign $a f e
      }} [llength $a]]
      set a [expr {$f == $a}]
    } m]; puts "c10 $rc $m"; if {$rc == 1} {puts "c10ec $::errorCode"; puts "c10ei [lindex [split $::errorInfo \n] 0]"}
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 9223372036854775808 $a $b} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 13 $f 0b101 {a {b c}}} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 3.0e2 $f $a [list -9223372036854775808 -9223372036854775808]} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p5 $e} m]; puts "r5 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 $b $a -6} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 [list 8 2.0] abc $f 2.0} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 20 $a 2147483647 $f} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p5 true} m]; puts "r5 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 209
#   mem: 420748
#   output:
#   c7 1 can't read "d": no such variable
#   c7ec TCL LOOKUP VARNAME d
#   c7ei can't read "d": no such variable
#   top 0 
#   top 1 invalid command name "
#         for {set i9 0} {$i9 > 0} {incr i9 -1} {
#           set q [expr {($a ? ($c * ($c eq $a)) : ("abc" || 1.5))}]
#         }
#         dict set dd k0 {1 2 3}
#         switch -exact -- $b {
#           2147483647 {
#             set e [incr e 0]
#           }
#           3037000500 {
#             incr c
#           }
#           {a b} {
#             incr e $b
#             uplevel 1 {set g0 [expr {$g0 + 1}]}
#           }
#           default {
#             set a [incr d -9223372036854775808]
#             set e [append c [expr {$e}] $w8 $d]
#           }
#         }
#         lset a 0 $w8
#       "
#   topec TCL LOOKUP COMMAND {
#         for {set i9 0} {$i9 > 0} {incr i9 -1} {
#           set q [expr {($a ? ($c * ($c eq $a)) : ("abc" || 1.5))}]
#         }
#         dict set dd k0 {1 2 3}
#         switch -exact -- $b {
#           2147483647 {
#             set e [incr e 0]
#           }
#           3037000500 {
#             incr c
#           }
#           {a b} {
#             incr e $b
#             uplevel 1 {set g0 [expr {$g0 + 1}]}
#           }
#           default {
#             set a [incr d -9223372036854775808]
#             set e [append c [expr {$e}] $w8 $d]
#           }
#         }
#         lset a 0 $w8
#       }
#   topei invalid command name "
#   c10 0 0
#   top 0 
#   r0 0 0
#   r1 1 expected integer but got "a b"
#   rec TCL VALUE INTEGER
#   rei expected integer but got "a b"
#   v 3.0e2
#   r2 2 up
#   r3 1 list index out of range
#   rec TCL OPERATION LSET BADINDEX
#   rei list index out of range
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 209
#   mem: 425012
#   output:
#   c7 1 can't read "d": no such variable
#   c7ec TCL LOOKUP VARNAME d
#   c7ei can't read "d": no such variable
#   top 0 
#   top 1 invalid command name "
#         for {set i9 0} {$i9 > 0} {incr i9 -1} {
#           set q [expr {($a ? ($c * ($c eq $a)) : ("abc" || 1.5))}]
#         }
#         dict set dd k0 {1 2 3}
#         switch -exact -- $b {
#           2147483647 {
#             set e [incr e 0]
#           }
#           3037000500 {
#             incr c
#           }
#           {a b} {
#             incr e $b
#             uplevel 1 {set g0 [expr {$g0 + 1}]}
#           }
#           default {
#             set a [incr d -9223372036854775808]
#             set e [append c [expr {$e}] $w8 $d]
#           }
#         }
#         lset a 0 $w8
#       "
#   topec TCL LOOKUP COMMAND {
#         for {set i9 0} {$i9 > 0} {incr i9 -1} {
#           set q [expr {($a ? ($c * ($c eq $a)) : ("abc" || 1.5))}]
#         }
#         dict set dd k0 {1 2 3}
#         switch -exact -- $b {
#           2147483647 {
#             set e [incr e 0]
#           }
#           3037000500 {
#             incr c
#           }
#           {a b} {
#             incr e $b
#             uplevel 1 {set g0 [expr {$g0 + 1}]}
#           }
#           default {
#             set a [incr d -9223372036854775808]
#             set e [append c [expr {$e}] $w8 $d]
#           }
#         }
#         lset a 0 $w8
#       }
#   topei invalid command name "
#   c10 0 0
#   top 0 
#   r0 0 0
#   r1 1 expected integer but got "a b"
#   rec TCL VALUE INTEGER
#   rei expected integer but got "a b"
#   v 3.0e2
#   r2 2 up
#   r3 1 list index out of range
#   rec TCL OPERATION LSET BADINDEX
#   rei list index out of range
#   
