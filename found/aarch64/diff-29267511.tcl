# jit-fuzz: seed 29267511, mode tier2-entry, compute limit 2000000, memory limit 167780, stress 0, first failed allocation 22
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a 9223372036854775806; set b 10; set d 0; set e -1; set f -1e-5; 
proc p0 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d -5; set e 9223372036854775806; set f 3037000500; 
  append s 1e300 -20 -1
  set b $a
}
proc p1 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d 007; set e -19; set f -13; 
  set q [expr {$a}]
  set d no
  set p [expr {(-1e-5 * ($f <= $c))}]
  set q [expr {$e}]
  set d [lindex $b 3]
}
proc p2 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a abc; set b -9; set c -2147483648; set d 10; set f 16; 
  switch $f {
    1 {
      set a -2147483649
    }
  }
  set d -1e-5
  switch $a {
    9223372036854775806 {
      set b [expr {$a > -13}]
    }
    {a {b c}} {
      unset d
      unset -nocomplain f
    }
  }
  switch $f {
    abc {
      set e $b
    }
    default {
      set q [expr {1.5}]
    }
  }
  if {$b} {return $b}
  set a [lindex $l 2147483647]
  incr e
  lappend c $f $f
  puts [expr {$d}]
  return [list $l $s $f]
}
proc p3 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b 4294967296; set c 1; set d -9223372036854775807; set f {x y z w}; 
  set d $b
  try {
    foreach {f d e} $c {
      dict set dd k2 $a
      switch -exact -- $a {
        {1 2 3} {
          incr d
          puts "v $f"
        }
        2.0 {
          incr b 9223372036854775806
        }
        2 {
          set f [p0 9223372036854775808 [expr {max($e, +$a)}] $a]
          set e [string length $e]
        }
      }
      lappend a {a {b c}} [expr {+($b ne $d)}]
      unset a
    }
    if {(($b != $a) + ($e * $a))} {
      set rc [catch {
        global g0 g1; incr g0; set d $g1
      } m]; puts "c1 $rc $m"; if {$rc == 1} {puts "c1ec $::errorCode"; puts "c1ei [lindex [split $::errorInfo \n] 0]"}
      set f [p2]
    } elseif {$c > 9223372036854775807} {
      incr a 1
      set f [p1 2 -0 [expr {~($d + -2)}]]
    }
    set b {a {b c}}
  } on error {m o} {puts "t2e $m [dict get $o -errorcode]"} on 3 {} {puts t2b} on 4 {} {puts t2c} finally {puts t2f}
  if {$d >= 4294967295} {return -code error -errorcode {MY CODE} coded}
  set e [lassign $a b d]
  puts [list $d $dd]
  uplevel 1 {set g0 [expr {$g0 + 1}]}
  set q [expr {3037000500}]
  set rc [catch {
    puts [expr {double($f)}]
  } m]; puts "c3 $rc $m"; if {$rc == 1} {puts "c3ec $::errorCode"; puts "c3ei [lindex [split $::errorInfo \n] 0]"}
  return [list $l $s $e]
}
proc p4 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d -7; set f 4294967296; 
  set b [expr {$d < 9}]
  try {
    if {$d > $b} {return $c}
    for {set i4 0} {$i4 < 4} {incr i4} {
      set b [p2]
      break
      lset l end+1 [expr {(-2 == (1.5 == $i4))}]
    }
  } on error {m o} {puts "t5e $m [dict get $o -errorcode]"} on 3 {} {puts t5b} on 4 {} {puts t5c}
  lappend l $e
  set b [expr {$c < $e}]
  set f [expr {("abc" + -4)}]
  set f [incr d 7]
  lassign $a d f
  dict incr dd k0 -14
  return [list $l $s {x y z w}]
}
set rc [catch {p0 [list 2147483648 2147483647] $e $c} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 9 $a -17} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 007} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 $c $c} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 9223372036854775806 -2147483649 {a b}} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 +5 $a $f} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 [expr {2147483648}]} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 $b $d} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 70
#   mem: 336767
#   output:
#   r0 1 can't read "c": no such variable
#   rec TCL LOOKUP VARNAME c
#   rei can't read "c": no such variable
#   r1 0 
#   r2 0 -9
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 50
#   mem: 325956
#   output:
#   r0 1 can't read "c": no such variable
#   rec TCL LOOKUP VARNAME c
#   rei can't read "c": no such variable
#   r1 0 
#   
