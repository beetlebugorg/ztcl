# jit-fuzz: seed 59267874, mode jit-default, compute limit 2000000, memory limit 151098, stress 32, first failed allocation 36
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a -2147483649; set b -9223372036854775808; set c 4611686018427387904; set d 2; set e 4611686018427387904; 
proc p0 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c -2147483649; set d 2147483648; set f 10; 
  set f -14
  for {set i1 13} {$i1 > 0} {incr i1 -1} {
    set b [list]
    upvar 1 g0 u; set e [info exists u]
  }
  upvar 1 g0 u; set d [info exists u]
  unset -nocomplain d
}
proc p1 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b {1 2 3}; set c 9223372036854775806; set d -9223372036854775809; set e 0; set f -1; 
  dict set dd k1 0x10
  if {$b != 0} {
    lappend l [expr {((-6 || -9223372036854775807) >= (-2147483648 - 7))}]
  } else {
    puts [expr {((("007" << 32) % ($f * $e)) & int(($d != $e)))}]
  }
  set rc [catch {
    try {
      switch $b {
        -0.0 {
          incr e
          set c [expr {$f && $a}]
        }
        -18 {
          set d [dict size $a]
        }
      }
      trace add variable d write {apply {{n1 n2 op} {incr ::tc}}}
    } on error {m o} {puts "t3e $m [dict get $o -errorcode]"} on 3 {} {puts t3b} on 4 {} {puts t3c}
  } m]; puts "c2 $rc $m"; if {$rc == 1} {puts "c2ec $::errorCode"; puts "c2ei [lindex [split $::errorInfo \n] 0]"}
  set c [string index $d 0]
  upvar #0 a u; set a [info exists u]
  set rc [catch {
    if {$b != 19} {
      incr b 0
      eval {incr b}
    } elseif {$b > $b} {
      set a [append a $d]
    }
  } m]; puts "c4 $rc $m"; if {$rc == 1} {puts "c4ec $::errorCode"; puts "c4ei [lindex [split $::errorInfo \n] 0]"}
  return [list $l $s { 12 }]
}
proc p2 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b 3037000500; set c -3; set d 2147483648; set e 4294967295; set f -9223372036854775809; 
  set b [string index $b 3037000500]
  set c [string length $d]
  set e -9223372036854775809
  set f 1.5
  set w5 0; while {$w5 < 16} {incr w5; {
    set rc [catch {
      global g0 g1; incr g0; set f $g1
      switch $c {
        2 {
          set c [expr {$a}]
        }
      }
      if {$w5 < 9223372036854775806} {
        incr b -2
        global g0 g1; incr g0; set b $g1
      }
    } m]; puts "c6 $rc $m"; if {$rc == 1} {puts "c6ec $::errorCode"; puts "c6ei [lindex [split $::errorInfo \n] 0]"}
    set c [expr {$a eq $e}]
    set c [lassign $a d a]
    if {$a > $w5} {
      set b $g0
    }
  }}
  upvar 1 g0 u; set f [info exists u]
  dict set dd k0 $f
  lassign $b d f b
  puts "v $d"
  return [list $l $s $d]
}
proc p3 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b -2147483649; set c 9223372036854775808; set d -9223372036854775807; set e 1; set f 1; 
  set q [expr {($e != $c ? min((-17 << 20), ($c != 0 ? $c : $c)) : ($f << 21))}]
  uplevel 1 {set g0 [expr {$g0 + 1}]}
  puts "v $a"
  eval "set d $d"
  return [list $l $s $e]
}
proc p4 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e 17; set f 4294967296; 
  set a 4294967295
  set w7 0; while {$w7 < 48} {incr w7; {
    set d {x y z w}
    set a [apply {{a {b 2}} {
      set q [expr {$d}]
      for {set i8 33} {$i8 > 0} {incr i8 -1} {
        uplevel #0 {incr ::tc}
      }
      set e [apply {{a {b 2}} {
        lset l end-1 -9223372036854775808
        if {11} {return [list 2147483648 -13]}
        lappend l [list -5 1e3]
      }} 2147483648]
    }} $c]
    if {[string length $e] > 1} {return -16}
  }}
  set b $e
  lset b 3 2.0
  return [list $l $s { 12 }]
}
proc p5 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c 4294967296; set e 9223372036854775807; set f -2147483648; 
  for {set i9 0} {$i9 < 0} {incr i9} {
    set e [incr c 9223372036854775807]
    lappend l 007 [expr {($f - ($c >= $a))}]
    lset a 2147483648 [llength $d]
  }
  global g0 g1; incr g0; set d $g1
  set b [lassign $b a b d]
  for {set i10 0} {$i10 < 39} {incr i10} {
    if {$i10 >= -9223372036854775807} break
    if {$a < -9223372036854775809} {
      if {(4294967296 ? ($e && 9223372036854775808) : -$f)} continue
      append s [expr {4611686018427387904}] [expr {((-2 == $e) >= ~$c)}] $i10
    } else {
      set f [incr f 3037000500]
    }
  }
  dict set a k1 {}
  eval [list set d +5]
  puts [expr {(-2147483648 * $c)}]
  if {$d != $a} {
    if {[string length $d] > 0} {
      lappend l 0.1
      trace add variable a write {apply {{n1 n2 op} {incr ::tc}}}
    }
    lassign $a f a d
    set rc [catch {
      set rc [catch {
        set c [p0 $f]
        eval [list set d 2147483648]
      } m]; puts "c12 $rc $m"; if {$rc == 1} {puts "c12ec $::errorCode"; puts "c12ei [lindex [split $::errorInfo \n] 0]"}
    } m]; puts "c11 $rc $m"; if {$rc == 1} {puts "c11ec $::errorCode"; puts "c11ei [lindex [split $::errorInfo \n] 0]"}
  }
  return [list $l $s $b]
}
set rc [catch {
    set c [incr d 3037000500]
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    set c [expr {-2}]
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    set rc [catch {
      set d [dict exists $dd k2]
      for {set i14 0} {$i14 < 29} {incr i14} {
        lappend c [list 0 7]
        set e [expr {wide("0x10")}]
        if {$d <= $f} break
        set a [p3 [llength $e]]
      }
      unset -nocomplain d
    } m]; puts "c13 $rc $m"; if {$rc == 1} {puts "c13ec $::errorCode"; puts "c13ei [lindex [split $::errorInfo \n] 0]"}
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 -9223372036854775807} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 $a} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 [llength $b]} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 2147483647} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 [llength $c] [llength $b] -9223372036854775808 $b} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p5 [llength $e]} m]; puts "r5 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 -9223372036854775807} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 -4} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 3037000500} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 1e3} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 3037000500 [llength $d] [llength $b] $e} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p5 [llength $e]} m]; puts "r5 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"
p3 -9223372036854775807

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 33
#   mem: 294440
#   output:
#   top 0 3037000502
#   top 0 -2
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 43
#   mem: 298704
#   output:
#   top 0 3037000502
#   top 0 -2
#   
