# jit-fuzz: seed 32265658, mode jit-default, compute limit 2000000, memory limit 220445, stress 0, first failed allocation 5
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set b 4294967295; set c 4294967295; set d -9223372036854775807; set e -5; set f 17; 
proc p0 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b 2147483648; set c -9223372036854775808; set d -9223372036854775807; set e -2; 
  global g0 g1; incr g0; set b $g1
  puts [expr {(-2 ** 0)}]
  set c [lindex $d -9223372036854775807]
  set p [expr {((abs($b) >= sqrt($a)) / ($d * "no"))}]
  if {$d >= $c} {
    set c [expr {$d ne $a}]
    puts [expr {(((0.1 ** 4) ** 2) + !bool(-9223372036854775809))}]
  } elseif {1.5} {
    set a [lset l 4 [llength $b]]
    foreach {b} {3037000500 no abc -1 1e308 9223372036854775807 no 9223372036854775807 0b101 007 4611686018427387904 2 0x10 1 2147483647} {
      if {[string length $e] > 0} {error oops}
      incr b $a
      if {(($d != 9223372036854775808 ? 2.0 : $f) - -1e-5)} {
        set f [llength $b]
      } elseif {$e < -1} {
        set b [llength $c]
      } else {
        set f [expr {int($d)}]
        puts [expr {((($d + $c) | -9223372036854775808) + ($e & (8 != " 12 ")))}]
      }
    }
  }
  set e [incr b 4611686018427387904]
  set q [expr {((($f & 1) == (-11 ** 3)) / -18)}]
  lset l $d 0b101
  return [list $l $s [list abc 4294967296]]
}
proc p1 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b 7; set c -9223372036854775807; set d 2147483647; set e 2147483647; 
  set w1 0; while {$w1 < 5} {incr w1; {
    set f [lindex $b end+1]
    set f [p0 [list {a b} {}]]
    if {(0 + ($a || $f))} {
      set a [dict get $dd {k 3}]
      if {$d != $w1} continue
    } elseif {$c <= 0} {
      puts [list $b $p]
      set rc [catch {
        set a [dict get $dd k0]
        dict set dd k1 -0.0
        lset a 9223372036854775808 [expr {4611686018427387904}]
      } m]; puts "c2 $rc $m"; if {$rc == 1} {puts "c2ec $::errorCode"; puts "c2ei [lindex [split $::errorInfo \n] 0]"}
    } else {
      set rc [catch {
        lappend c $w1 $f
        set d [lset l 0 $f]
        set a [string length $d]
      } m]; puts "c3 $rc $m"; if {$rc == 1} {puts "c3ec $::errorCode"; puts "c3ei [lindex [split $::errorInfo \n] 0]"}
      eval "set f $d"
    }
    if {$c != -4} continue
  }}
  lappend c [expr {"no"}]
  set b [yield $c]
  return [list $l $s [llength $a]]
}
proc p2 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d 19; set e -9223372036854775807; set f -15; 
  lassign $a f e a
  set d [incr f 0]
  set c [incr e -8]
  if {$e >= 18} {error oops}
  foreach {e f} $d {
    set f $d
    lappend c $a
    if {$e == -9223372036854775807} break
    dict set dd k0 $e
  }
  set e $f
  set a [lassign $l d e]
  set p [expr {(($e >= -$a) << 51)}]
  switch -exact -- $d {
    -5 {
      lassign $l e b
      incr a
    }
    true {
      incr f $a
    }
    -4 {
      if {(($b || $f) - ($b ^ -0.0))} {return 1e3}
    }
  }
}
proc p3 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e -1; 
  lappend a $f
  set q [expr {(+4611686018427387904 != $a)}]
  upvar 1 a u; set f [info exists u]
  if {(($b << 34) - ("10" == $d))} {
    rename set _set_s; proc set args {tailcall _set_s {*}$args}
      set f [string index $a $a]
    rename set {}; rename _set_s set
  } else {
    set q [expr {((("abc" || $a) < (2 > "true")) eq -($f << 50))}]
  }
  set w4 0; while {$w4 < 9} {incr w4; {
    if {3037000500} {
      set c [list [list 4294967296 {a {b c}}]]
      try {
        incr f
      } on error {m o} {puts "t5e $m [dict get $o -errorcode]"} on 3 {} {puts t5b} on 4 {} {puts t5c} finally {puts t5f}
      set w6 0; while {$w6 < 4} {incr w6; {
        incr e
      }}
    } else {
      set e no
    }
  }}
  return [list $l $s [list 0x10 0]]
}
proc p4 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b -20; set c 3037000500; set d 2147483648; set e 4294967296; 
  set a [lset l 1 $d]
  if {$c == 0} {return -code continue}
  set c [expr {3.0e2}]
  incr f $f
  upvar 1 s u; set c [info exists u]
  set d [incr e -9223372036854775807]
  switch -exact -- $a {
    {x y z w} {
      set c [p1 [expr {(4294967295 % $a)}]]
      append s $d [list 9 9223372036854775808] $c
    }
  }
  return [list $l $s $f]
}
set rc [catch {
    dict incr dd k1 -9223372036854775808
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    set a [lset l end+1 19]
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 [list -0 2.0]} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 $a} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 $a $a 7} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 no -2147483649 $c $d} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 $a} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 [llength $c]} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 [expr {int(("0x10" ne $b))}] $a $a} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 1e308 1 {} 1e308} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 105
#   mem: 433574
#   output:
#   top 0 k0 1 k1 -9223372036854775808
#   top 0 1 2 3 19
#   1
#   r0 1 bad index "-9223372036854775807": must be integer?[+-]integer? or end?[+-]integer?
#   rec TCL VALUE INDEX
#   rei bad index "-9223372036854775807": must be integer?[+-]integer? or end?[+-]integer?
#   r1 1 invalid command name "
#       set f [lindex $b end+1]
#       set f [p0 [list {a b} {}]]
#       if {(0 + ($a || $f))} {
#         set a [dict get $dd {k 3}]
#         if {$d != $w1} continue
#       } elseif {$c <= 0} {
#         puts [list $b $p]
#         set rc [catch {
#           set a [dict get $dd k0]
#           dict set dd k1 -0.0
#           lset a 9223372036854775808 [expr {4611686018427387904}]
#         } m]; puts "c2 $rc $m"; if {$rc == 1} {puts "c2ec $::errorCode"; puts "c2ei [lindex [split $::errorInfo \n] 0]"}
#       } else {
#         set rc [catch {
#           lappend c $w1 $f
#           set d [lset l 0 $f]
#           set a [string length $d]
#         } m]; puts "c3 $rc $m"; if {$rc == 1} {puts "c3ec $::errorCode"; puts "c3ei [lindex [split $::errorInfo \n] 0]"}
#         eval "set f $d"
#       }
#       if {$c != -4} continue
#     "
#   rec TCL LOOKUP COMMAND {
#       set f [lindex $b end+1]
#       set f [p0 [list {a b} {}]]
#       if {(0 + ($a || $f))} {
#         set a [dict get $dd {k 3}]
#         if {$d != $w1} continue
#       } elseif {$c <= 0} {
#         puts [list $b $p]
#         set rc [catch {
#           set a [dict get $dd k0]
#           dict set dd k1 -0.0
#           lset a 9223372036854775808 [expr {4611686018427387904}]
#         } m]; puts "c2 $rc $m"; if {$rc == 1} {puts "c2ec $::errorCode"; puts "c2ei [lindex [split $::errorInfo \n] 0]"}
#       } else {
#         set rc [catch {
#           lappend c $w1 $f
#           set d [lset l 0 $f]
#           set a [string length $d]
#         } m]; puts "c3 $rc $m"; if {$rc == 1} {puts "c3ec $::errorCode"; puts "c3ei [lindex [split $::errorInfo \n] 0]"}
#         eval "set f $d"
#       }
#       if {$c != -4} continue
#     }
#   rei invalid command name "
#   r2 0 
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 118
#   mem: 439880
#   output:
#   top 0 k0 1 k1 -9223372036854775808
#   top 0 1 2 3 19
#   1
#   r0 1 bad index "-9223372036854775807": must be integer?[+-]integer? or end?[+-]integer?
#   rec TCL VALUE INDEX
#   rei bad index "-9223372036854775807": must be integer?[+-]integer? or end?[+-]integer?
#   r1 1 invalid command name "
#       set f [lindex $b end+1]
#       set f [p0 [list {a b} {}]]
#       if {(0 + ($a || $f))} {
#         set a [dict get $dd {k 3}]
#         if {$d != $w1} continue
#       } elseif {$c <= 0} {
#         puts [list $b $p]
#         set rc [catch {
#           set a [dict get $dd k0]
#           dict set dd k1 -0.0
#           lset a 9223372036854775808 [expr {4611686018427387904}]
#         } m]; puts "c2 $rc $m"; if {$rc == 1} {puts "c2ec $::errorCode"; puts "c2ei [lindex [split $::errorInfo \n] 0]"}
#       } else {
#         set rc [catch {
#           lappend c $w1 $f
#           set d [lset l 0 $f]
#           set a [string length $d]
#         } m]; puts "c3 $rc $m"; if {$rc == 1} {puts "c3ec $::errorCode"; puts "c3ei [lindex [split $::errorInfo \n] 0]"}
#         eval "set f $d"
#       }
#       if {$c != -4} continue
#     "
#   rec TCL LOOKUP COMMAND {
#       set f [lindex $b end+1]
#       set f [p0 [list {a b} {}]]
#       if {(0 + ($a || $f))} {
#         set a [dict get $dd {k 3}]
#         if {$d != $w1} continue
#       } elseif {$c <= 0} {
#         puts [list $b $p]
#         set rc [catch {
#           set a [dict get $dd k0]
#           dict set dd k1 -0.0
#           lset a 9223372036854775808 [expr {4611686018427387904}]
#         } m]; puts "c2 $rc $m"; if {$rc == 1} {puts "c2ec $::errorCode"; puts "c2ei [lindex [split $::errorInfo \n] 0]"}
#       } else {
#         set rc [catch {
#           lappend c $w1 $f
#           set d [lset l 0 $f]
#           set a [string length $d]
#         } m]; puts "c3 $rc $m"; if {$rc == 1} {puts "c3ec $::errorCode"; puts "c3ei [lindex [split $::errorInfo \n] 0]"}
#         eval "set f $d"
#       }
#       if {$c != -4} continue
#     }
#   rei invalid command name "
#   r2 0 
#   r3 1 can't read "f": no such variable
#   rec TCL READ VARNAME
#   rei can't read "f": no such variable
#   
