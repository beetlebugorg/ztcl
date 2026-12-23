# jit-fuzz: seed 43264765, mode tier2-entry, compute limit 2000000, memory limit 194369, stress 32, first failed allocation 10
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a 9223372036854775807; set b -0; set c 7; set d -6; set e 9; 
proc p0 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e 4611686018427387904; set f 4611686018427387904; 
  incr e $e
  incr f
  set d [expr {$f | 4611686018427387904}]
  set c [apply {{a {b 2}} {
    global g0 g1; incr g0; set d $g1
    lset a $d $b
    upvar 1 l u; set b [info exists u]
  }} [list -2 -9223372036854775809]]
  puts [expr {$a}]
  incr b
}
proc p1 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c -19; set d 1e300; set f 19; 
  foreach {d d f} {18 -13 2 4294967295 3037000500 -2147483648 9223372036854775808 1e308 0b101 -9223372036854775807 3037000500 0x10 abc -1 3037000500 -1e-5 abc 1 007 {x y z w} {1 2 3} 0 9223372036854775807 -1e-5} {
    global g0 g1; incr g0; set d $g1
    rename p0 p0_r; set d [info commands p0*]; rename p0_r p0
  }
  foreach {c} $b {
    for {set i1 0} {$i1 < 4} {incr i1} {
      puts [expr {(7 && ((~-9223372036854775807 ? "abc" : 3.0e2) >= ($e ^ $i1)))}]
      set w2 0; while {$w2 < 3} {incr w2; {
        lappend a $b -2147483648
        incr a $i1
      }}
    }
  }
  return [list $l $s $e]
}
proc p2 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a 9223372036854775808; set b -9223372036854775809; set c 0; set e 2147483647; set f -9223372036854775809; 
  rename lset _lset_s; proc lset args {tailcall _lset_s {*}$args}
    set b +5
    lset a $d 007
  rename lset {}; rename _lset_s lset
  if {$d == $a} {
    upvar #0 a u; set f [info exists u]
    for {set i3 45} {$i3 > 0} {incr i3 -1} {
      incr d -1
      set e [expr {$c != -9223372036854775807}]
      if {$i3 > $i3} break
      if {[string length $f] > 1} {
        puts [list $d $dd]
      }
    }
  }
  set b [lindex $l -1]
  set c [llength $a]
  return [list $l $s {}]
}
proc p3 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b -2147483648; set c { 12 }; set e -9223372036854775807; set f 9223372036854775808; 
  set f [expr {$d == $d}]
  uplevel #0 {incr ::tc}
  if {$a < $b} {return -code error bad}
  set e [expr {$d}]
  return [list $l $s [expr {($a <= -16 ? (4611686018427387904 == $d) : $d)}]]
}
proc p4 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c 2147483648; set d -5; set e 4294967296; set f 3037000500; 
  set w4 0; while {$w4 < 13} {incr w4; {
    dict incr b k2
    incr a -1
    for {set i5 0} {$i5 < 2} {incr i5} {
      incr c $b
      lappend c $d
      set a [incr e 4294967295]
      set d [expr {$c < $f}]
    }
    set w6 0; while {$w6 < 4} {incr w6; {
      if {[string length $d] > 1} break
    }}
  }}
  set e [expr {$f ^ 1}]
  return [list $l $s [expr {$e}]]
}
proc p5 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c 4294967295; set d -9; set e 0x10; 
  set d [dict get $dd k2]
  set b [dict exists $a {k 3}]
  if {$d == 4294967296} {
    if {$e != $e} {
      set w7 0; while {$w7 < 31} {incr w7; {
        set d $g0
        set q [expr {(($w7 & -$e) == ([string length $d] > 3 ? $b : ($f == -9223372036854775807 ? $a : $f)))}]
        dict set a k0 [list {x y z w} 2147483647]
        set a [expr {$f / 2147483648}]
      }}
    } elseif {$f == 0} {
      set q [expr {((1e300 << 38) > $a)}]
    }
    foreach {e c} {-20 4294967295 9223372036854775807 { 12 } -2147483648 -2147483648 1e3 1e308 {} 9223372036854775807 -9223372036854775809 007 007 -14 6 true -2 abc 007 +5 0b101 +5 -15 -1e-5 1e3} {
      incr c
      incr a $e
    }
  }
  set f [lindex $d 4294967295]
  try {
    set b [llength $f]
    incr b
  } on error {m o} {puts "t8e $m [dict get $o -errorcode]"} on 3 {} {puts t8b} on 4 {} {puts t8c} finally {puts t8f}
  incr a 9223372036854775806
  set c [dict get $dd k2]
  return [list $l $s $b]
}
set rc [catch {
    incr f
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 [expr {$a}] {x y z w} [expr {(int($c) % $f)}] 4} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 -0} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 -3 $e} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p5} m]; puts "r5 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 -0 [llength $a] $c [expr {(abs(1e308) - $c)}]} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 $b} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 $d [expr {($d eq ($d | 9))}]} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p5} m]; puts "r5 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"
p3

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 151
#   mem: 384436
#   output:
#   top 0 1
#   r0 1 bad index "x": must be integer?[+-]integer? or end?[+-]integer?
#   rec TCL VALUE INDEX
#   rei bad index "x": must be integer?[+-]integer? or end?[+-]integer?
#   r1 1 can't read "b": no such variable
#   rec TCL READ VARNAME
#   rei can't read "b": no such variable
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 151
#   mem: 384468
#   output:
#   top 0 1
#   r0 1 bad index "x": must be integer?[+-]integer? or end?[+-]integer?
#   rec TCL VALUE INDEX
#   rei bad index "x": must be integer?[+-]integer? or end?[+-]integer?
#   r1 1 can't read "b": no such variable
#   rec TCL READ VARNAME
#   rei can't read "b": no such variable
#   
