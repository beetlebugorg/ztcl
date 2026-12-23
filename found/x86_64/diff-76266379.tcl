# jit-fuzz: seed 76266379, mode jit-default, compute limit 2000000, memory limit 149206, stress 0, first failed allocation 35
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set b 2147483648; set c -2; set d 1; set e -9223372036854775809; set f +5; 
proc p0 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a 4294967295; set b -2147483649; set d -9223372036854775808; set e -9223372036854775807; 
  if {[string length $d] > 1} {return -code continue}
  for {set i1 0} {$i1 < 42} {incr i1} {
    set p [expr {(($b ^ 1.5) + -6)}]
  }
}
proc p1 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a -9223372036854775809; set b -6; set c 7; set d true; set e -9223372036854775808; set f -2147483649; 
  set e [string index $c $a]
  set w2 0; while {$w2 < 21} {incr w2; {
    set d [yield $e]
  }}
  foreach {a e f} {-7 no -1 0x10 3 1e3 -15 4611686018427387904 -2147483649 {} -9 -19 3.0e2 7 9223372036854775807 -0.0 4611686018427387904 1e308 4294967295 0b101} {
    if {$b < $a} {error oops}
    uplevel 1 {set g0 [expr {$g0 + 1}]}
  }
  set a [list 2 1]
  dict incr dd {k 3}
  rename p0 p0_r; set f [info commands p0*]; rename p0_r p0
  try {
    set d [apply {{a {b 2}} {
      if {$d > 4} {return -code 7 seven}
      trace add variable e write {apply {{n1 n2 op} {incr ::tc}}}
    }} -2147483649]
  } on error {m o} {puts "t3e $m [dict get $o -errorcode]"} on 3 {} {puts t3b} on 4 {} {puts t3c}
  rename incr _incr_s; proc incr args {tailcall _incr_s {*}$args}
    unset -nocomplain c
    set d [p0]
    set b [lindex $c 4]
  rename incr {}; rename _incr_s incr
  append a $d
}
proc p2 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c 0; set d 3037000500; set e -1e-5; set f 4294967296; 
  set f [p1]
  set w4 0; while {$w4 < 26} {incr w4; {
    lappend l 2.0 $w4
    puts "v $w4"
    set b [expr {(((-9223372036854775809 <= -0.0) - $d) ^ 2147483648)}]
  }}
  incr c $e
  return [list $l $s 3037000500]
}
proc p3 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d 4294967295; set e {1 2 3}; set f 4294967295; 
  set a [append c 1.5 +5]
  set b [expr {(-2147483649 - sqrt(min($d, 3037000500)))}]
  set d [p0]
  foreach {b b} $c {
    set e [expr {$f ne $c}]
    unset d
    lappend l 7 $e
    dict set dd k2 -0.0
  }
  set f no
  set a [list 0x10 10]
  if {[string length $d] > 3} {
    set a [expr {$a && -5}]
    incr e
    lappend a $d
  }
  lset l 4 no
  incr e $e
  return [list $l $s 0x10]
}
proc p4 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d {}; set e 1; set f -1; 
  puts "v $b"
  global g0 g1; incr g0; set e $g1
  set b [lindex $l -9223372036854775807]
  return [list $l $s {x y z w}]
}
proc p5 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c -17; set d 7; set e 20; set f 4611686018427387904; 
  set f [expr {(bool("true") eq ((-2147483649 > "007") eq (1e300 % $d)))}]
  set q [expr {20}]
  lappend l $a [llength $f]
  set e [expr {$a eq -2147483649}]
  append s $d
  set d 0b101
  set w5 0; while {$w5 < 50} {incr w5; {
    lappend b {1 2 3}
    set c [list 0b101 [expr {$b}] [list -0.0 {1 2 3}]]
    set p [expr {~!($d + $a)}]
    try {
      set a [lset l 4 {1 2 3}]
      incr f $e
      rename string _string_s; proc string args {tailcall _string_s {*}$args}
        dict set dd k2 $w5
        incr f
      rename string {}; rename _string_s string
    } on error {m o} {puts "t6e $m [dict get $o -errorcode]"} on 3 {} {puts t6b} on 4 {} {puts t6c}
  }}
  rename p4 p4_r; set c [info commands p4*]; rename p4_r p4
  return [list $l $s $a]
}
set rc [catch {
    set f 1e3
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    lappend a -2147483648
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    set c [dict exists $dd k2]
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 -18 +5} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 1e3 $b} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 [list 0 1] $f [list -0 1e3]} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p5} m]; puts "r5 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 $b {x y z w}} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 $d 3.0e2} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 -18 $e -0} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p5} m]; puts "r5 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"
p0

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 37
#   mem: 294608
#   output:
#   top 0 1e3
#   top 0 -2147483648
#   top 0 0
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 36
#   mem: 286248
#   output:
#   top 0 1e3
#   top 0 -2147483648
#   top 0 0
#   
