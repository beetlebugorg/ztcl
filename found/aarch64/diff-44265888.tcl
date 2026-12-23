# jit-fuzz: seed 44265888, mode jit-default, compute limit 2000000, memory limit 192227, stress 0, first failed allocation 13
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a 1e3; set b 2147483648; set c -3; set d -2147483649; set e 2.0; set f -9223372036854775808; 
proc p0 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b 2147483647; set c 1; set d 8; set e 7; set f 9223372036854775808; 
  puts [expr {-(($b != $f) | (0.1 <= -16))}]
  switch $b {
    0x10 {
      set d [dict size $dd]
      try {
        set a -11
        set f [string length $e]
        set b [yield $f]
      } on error {m o} {puts "t1e $m [dict get $o -errorcode]"} on 3 {} {puts t1b} on 4 {} {puts t1c} finally {puts t1f}
    }
  }
  upvar #0 g0 u; set b [info exists u]
}
proc p1 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a 2; set b 7; set c -19; set d 2147483648; set e 9223372036854775807; set f -15; 
  uplevel 1 {set g0 [expr {$g0 + 1}]}
  rename p0 p0_r; set e [info commands p0*]; rename p0_r p0
  set rc [catch {
    set a [string length $b]
    switch -exact -- $e {
      1e3 {
        set b {a {b c}}
      }
      default {
        set b [yield $b]
        set a [expr {(($d <= $b ? $c : (-2147483649 != $c)) || ((-9223372036854775807 <= "true") ne ($d | -3)))}]
      }
    }
    puts [list $b $s]
  } m]; puts "c2 $rc $m"; if {$rc == 1} {puts "c2ec $::errorCode"; puts "c2ei [lindex [split $::errorInfo \n] 0]"}
  rename llength _llength_s; proc llength args {tailcall _llength_s {*}$args}
    unset -nocomplain a
    lset b $a [llength $a]
    incr c
  rename llength {}; rename _llength_s llength
  return [list $l $s $f]
}
proc p2 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d {1 2 3}; set e true; set f { 12 }; 
  lappend l [expr {("0x10" || (-1 > $c))}]
  set p [expr {(($b > (3.0e2 ** 3)) && $c)}]
  if {(("1e3" << 27) / ($c || ""))} {return [expr {($f >= -2147483649 ? ($b < "+5") : $e)}]}
  trace add variable d unset {apply {{n1 n2 op} {incr ::tc 100}}}
  append a 0x10 {x y z w} [llength $b]
  lappend l [expr {($e && abs($c))}]
  set d 19
  append a 007 2147483648 [llength $d]
  return [list $l $s [list -2 11]]
}
proc p3 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b 18; set c {1 2 3}; set d -16; set e -2; set f -9223372036854775808; 
  set f [dict exists $dd k2]
  set e [expr {(($f || "a b") eq ((1e300 + 2147483648) > $e))}]
  if {$e >= $b} {
    set f [p0 $c]
    set f [incr e -9223372036854775808]
    set d [p1]
  }
  set b [llength $b]
  set e [string index $f $a]
  set c [lset l $a [list -9223372036854775809 -12]]
  if {$b == 11} {return -5}
  foreach {c} $e {
    incr c
    set l [list 3037000500 1]
    append a 1e3 -9223372036854775809
  }
  set b [expr {(((-15 eq 1e308) & $f) - $b)}]
}
proc p4 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a 9223372036854775806; set b 3037000500; set c 4294967296; set e 3037000500; set f {}; 
  lappend b $a [list -12 abc]
  uplevel 1 [list set g1 $b]
  rename p3 p3_r; set e [info commands p3*]; rename p3_r p3
  set f [dict exists $dd k2]
  set f [string index $e end]
  return [list $l $s $e]
}
proc p5 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b -1e-5; set c 2; set e 1; set f 10; 
  set d [dict get $a k2]
  lset b $c $c
  puts [expr {sqrt((($f == $b) + $f))}]
  set d [lindex $a end+1]
  eval [list set d $g0]
  set d [expr {((~-9223372036854775809 != $f) == 20)}]
  return [list $l $s [expr {(6 | ($f - $f))}]]
}
set rc [catch {
    set c [incr f -2147483649]
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    set f [string length $c]
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    set d [expr {(((17 eq (1 % -13)) ? 3037000500 : -10) & $f)}]
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 +5} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 0x10 $b $e} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 $d} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p5 {a {b c}}} m]; puts "r5 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 $c} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 [list 16 +5] $d $f} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 -0.0} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p5 [list -9223372036854775807 0b101]} m]; puts "r5 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 106
#   mem: 379144
#   output:
#   top 0 -9223372039002259457
#   top 0 20
#   top 0 20
#   -1
#   r0 0 1
#   c2 1 yield can only be called in a coroutine
#   c2ec TCL COROUTINE ILLEGAL_YIELD
#   c2ei yield can only be called in a coroutine
#   r1 1 can't read "a": no such variable
#   rec TCL READ VARNAME
#   rei can't read "a": no such variable
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 105
#   mem: 370784
#   output:
#   top 0 -9223372039002259457
#   top 0 20
#   top 0 20
#   -1
#   r0 0 1
#   c2 1 yield can only be called in a coroutine
#   c2ec TCL COROUTINE ILLEGAL_YIELD
#   c2ei yield can only be called in a coroutine
#   r1 1 can't read "a": no such variable
#   rec TCL READ VARNAME
#   rei can't read "a": no such variable
#   
