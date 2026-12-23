# jit-fuzz: seed 45279180, mode jit-default, compute limit 2000000, memory limit 188305, stress 0, first failed allocation 4
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a {1 2 3}; set b -16; set c 15; set d 9223372036854775806; set e 1; set f 1; 
proc p0 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a -6; set b {a {b c}}; set d 9223372036854775806; set e 9223372036854775808; set f -15; 
  switch $a {
    6 {
      set b $e
    }
    default {
      rename lassign _lassign_s; proc lassign args {tailcall _lassign_s {*}$args}
        append a $g0 $g0
        incr f
      rename lassign {}; rename _lassign_s lassign
    }
  }
  upvar 1 a u; set f [info exists u]
  lset a end $g0
  rename expr _expr_s; proc expr args {tailcall _expr_s {*}$args}
    set q [expr {(($f - $f) - $d)}]
    try {
      dict set a k0 $c
    } on error {m o} {puts "t1e $m [dict get $o -errorcode]"} on 3 {} {puts t1b} on 4 {} {puts t1c}
    set rc [catch {
      incr c
      set d [expr {$e <= -2}]
    } m]; puts "c2 $rc $m"; if {$rc == 1} {puts "c2ec $::errorCode"; puts "c2ei [lindex [split $::errorInfo \n] 0]"}
  rename expr {}; rename _expr_s expr
  lappend a 6 [expr {(($f - $c) - ($f && 11))}]
  set d [lassign $l e c]
}
proc p1 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c 1e3; set d -19; set e 9223372036854775806; set f 4294967295; 
  set c {x y z w}
  uplevel #0 {incr ::tc}
  if {$d <= -5} {error {two words}}
  set rc [catch {
    set rc [catch {
      set a 0x10
    } m]; puts "c4 $rc $m"; if {$rc == 1} {puts "c4ec $::errorCode"; puts "c4ei [lindex [split $::errorInfo \n] 0]"}
  } m]; puts "c3 $rc $m"; if {$rc == 1} {puts "c3ec $::errorCode"; puts "c3ei [lindex [split $::errorInfo \n] 0]"}
  switch -exact -- $d {
    4294967296 {
      dict incr b k1
      set b [list]
    }
    1e308 {
      incr d
    }
    default {
      set rc [catch {
        lassign $a f f
        if {("007" eq bool($f))} {return -code ok fine}
      } m]; puts "c5 $rc $m"; if {$rc == 1} {puts "c5ec $::errorCode"; puts "c5ei [lindex [split $::errorInfo \n] 0]"}
      set d $g0
    }
  }
  incr a 4294967296
  set p [expr {(($e >= $a ? (-2 / $a) : ((($d < $e ? $a : 3037000500) >= (-1 ** 3)) ? 2147483647 : $e)) == 1.5)}]
  if {$f < 1} {
    foreach {d e} $b {
      if {(($e >= $b ? 19 : -20) || ($a <= "true"))} {return -code ok fine}
      set d [lindex $d 1]
      for {set i6 0} {$i6 < 4} {incr i6} {
        set q [expr {-(($b / $i6) - ($i6 + 0))}]
        incr f $c
      }
    }
  } else {
    set b [lindex $d end+1]
    set f [expr {$c && -2}]
  }
  switch $f {
    -9223372036854775809 {
      set c $g0
    }
    4294967295 {
      foreach {f} $f {
        set d [expr {$b / $f}]
        incr c
        set b [expr {($b != 2 ? -2 : (($f / $b) > -$d))}]
      }
      foreach {e f} {4611686018427387904 true -9223372036854775809 9223372036854775806 -0.0 2.0 {} 7 -0 0.1 1e300 -1 9223372036854775807} {
        set e [p0]
        incr f 2147483648
        set b [string length $b]
      }
    }
  }
}
proc p2 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a 2; set b 9223372036854775808; set c -4; set d -0.0; set e 3.0e2; set f -2147483648; 
  set f -1
  set e [lindex $d 2]
  set b $e
  set l [list $f $c]
  incr f $f
}
set rc [catch {
    append a $c -8 $g0
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 $d $e} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 -2147483648 $c} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 43
#   mem: 369641
#   output:
#   top 0 1 2 315-80
#   r0 1 can't read "g0": no such variable
#   rec TCL READ VARNAME
#   rei can't read "g0": no such variable
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 43
#   mem: 365377
#   output:
#   top 0 1 2 315-80
#   r0 1 can't read "g0": no such variable
#   rec TCL READ VARNAME
#   rei can't read "g0": no such variable
#   
