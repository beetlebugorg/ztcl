# jit-fuzz: seed 63263791, mode jit-t0, compute limit 2000000, memory limit 176914, stress 32, first failed allocation 6
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a -2147483649; set b 12; set c 2147483647; set d -9223372036854775809; set e -9223372036854775807; set f 2147483648; 
proc p0 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d 0; set f -1; 
  set f [incr c -1]
  set f [list 9223372036854775808 -9223372036854775809]
  switch $b {
    0x10 {
      set q [expr {$c}]
    }
    1e3 {
      set a [lassign $b b c e]
      set a [expr {$d > -1}]
    }
  }
  set d [yield $f]
  set a [lindex $b $e]
  set b [apply {{a {b 2}} {
    set b [dict exists $dd k2]
    lappend a [list -0.0 3037000500]
  }} 2]
}
proc p1 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c 9223372036854775807; set e 9223372036854775807; set f 4611686018427387904; 
  switch -exact -- $c {
    4294967296 {
      uplevel 1 [list set g1 $e]
    }
    {a b} {
      puts [expr {int((($c | 18) | $f))}]
      set f [dict get $a k0]
    }
  }
  set f [expr {$b <= 3037000500}]
  set q [expr {$d}]
  set d [expr {(($d == 4294967296 ? (-2147483649 - $b) : min(-10, 4611686018427387904)) ne -2147483648)}]
  try {
    set f [expr {1}]
    set q [expr {-2}]
    set c [expr {((4 == 1e300) > double("10"))}]
  } on error {m o} {puts "t1e $m [dict get $o -errorcode]"} on 3 {} {puts t1b} on 4 {} {puts t1c}
  lappend b [expr {$c}]
  return [list $l $s 7]
}
proc p2 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c { 12 }; set d abc; set e 16; set f 9223372036854775807; 
  for {set i2 0} {$i2 < 0} {incr i2} {
    set c [append c 0]
    puts "v $a"
    set rc [catch {
      puts [expr {((9223372036854775808 * ("abc" - $i2)) / $a)}]
      uplevel 1 [list set g1 $b]
      global g0 g1; incr g0; set b $g1
    } m]; puts "c3 $rc $m"; if {$rc == 1} {puts "c3ec $::errorCode"; puts "c3ei [lindex [split $::errorInfo \n] 0]"}
  }
  append s 0b101 $e
  set e [expr {(("007" ^ 4) || (1e300 > $c))}]
  return [list $l $s $b]
}
proc p3 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c 2.0; set d 1; set e -9223372036854775807; set f -19; 
  set d [list 1e3 abc]
  set c [llength $b]
  foreach {d e} $d {
    set d [string index $f 2]
    set f [dict exists $dd k1]
    foreach {b a d} $b {
      set c [list [expr {(($f == "+5") & ($a - $e))}] [llength $f] [expr {((-9223372036854775808 <= 0) >= (9223372036854775807 != "true"))}] [expr {(($b == $b) eq ($g0 != 1e300))}]]
    }
  }
  switch -exact -- $b {
    1e308 {
      incr d 1
    }
    {x y z w} {
      dict incr dd {k 3} 2147483648
    }
    {a b} {
      if {$f == $c} {
        set d [p1 [expr {min((3037000500 || $e), $b)}] $d]
      } elseif {$f <= 12} {
        set c [p1 $a $d]
        eval {incr c}
      }
      puts "v $b"
    }
    default {
      set e [p2]
    }
  }
  set b [expr {$b - $b}]
  if {$b == $b} {
    incr b
  } else {
    set f [expr {$f / 9223372036854775806}]
  }
  set d [dict size $dd]
  eval "set e $a"
  dict set a k0 [list 7 4294967296]
  return [list $l $s $f]
}
set rc [catch {
    incr b -3
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    for {set i4 39} {$i4 > 0} {incr i4 -1} {
      unset a
      global g0 g1; incr g0; set d $g1
      set e [expr {$f || -2147483648}]
    }
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    set b $e
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 $c -1 $c} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 +5 [expr {($c - $e)}]} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 $a -9223372036854775809} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 [expr {min($c, -9223372036854775808)}] $d 3.0e2} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 [llength $f] 5} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 [llength $e] $d} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 91
#   mem: 349730
#   output:
#   top 0 9
#   top 1 can't unset "a": no such variable
#   topec TCL LOOKUP VARNAME a
#   topei can't unset "a": no such variable
#   top 0 1
#   r0 1 yield can only be called in a coroutine
#   rec TCL COROUTINE ILLEGAL_YIELD
#   rei yield can only be called in a coroutine
#   r1 1 can't read "d": no such variable
#   rec TCL READ VARNAME
#   rei can't read "d": no such variable
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 91
#   mem: 349698
#   output:
#   top 0 9
#   top 1 can't unset "a": no such variable
#   topec TCL LOOKUP VARNAME a
#   topei can't unset "a": no such variable
#   top 0 1
#   r0 1 yield can only be called in a coroutine
#   rec TCL COROUTINE ILLEGAL_YIELD
#   rei yield can only be called in a coroutine
#   r1 1 can't read "d": no such variable
#   rec TCL READ VARNAME
#   rei can't read "d": no such variable
#   
