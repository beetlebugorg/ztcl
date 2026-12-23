# jit-fuzz: seed 34262501, mode jit-default, compute limit 2000000, memory limit 155540, stress 0, first failed allocation 10
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set b 3; set c 1; set d -9223372036854775808; set e 15; set f 1; 
proc p0 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a 4611686018427387904; set b 15; set c 15; set d true; set e true; 
  set d [expr {min(" 12 ", abs($b))}]
  switch $e {
    -2 {
      if {[string length $d] > 2} {
        set c [llength $c]
        incr a $d
        dict incr dd {k 3} -2147483648
      } elseif {$b < 9223372036854775808} {
        dict incr dd k0
      }
    }
  }
  set d [string length $f]
  set f [expr {(($a | 9223372036854775807) | -1e-5)}]
  return [list $l $s [llength $a]]
}
proc p1 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c -9223372036854775807; set e 4; set f 3037000500; 
  lset l end-1 9223372036854775807
  foreach {d} {2147483647 007 1e3 2147483647 4294967296 abc 1e3 1e300} {
    set q [expr {sqrt(0)}]
  }
  set f [p0]
  return [list $l $s $e]
}
proc p2 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c 0; set e -2; set f 4294967296; 
  incr c 10
  set c [expr {$d ^ 2}]
  set c [expr {$e - $d}]
  set a -9
  set e [string length $c]
  lappend b [expr {((9223372036854775806 ^ 3.0e2) - ~20)}] -4
  return [list $l $s $a]
}
proc p3 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d 7; set e 9223372036854775807; set f -9223372036854775808; 
  if {$c <= $f} {error msg {} {MY ERR}}
  set p [expr {(((9223372036854775807 & 2) - 0.1) - ((2147483648 * $c) ** 1))}]
  if {$b <= $f} {return 4294967295}
  append s $d
  lappend a 2147483648 4294967295
  puts "v $f"
  dict set dd {k 3} -2147483649
  set b [dict get $a k1]
  return [list $l $s $a]
}
proc p4 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b 4; set c 2; set d 17; set f 0; 
  rename dict _dict_s; proc dict args {tailcall _dict_s {*}$args}
    lset l 4 [list -8 2147483647]
    set b [string index $c $d]
  rename dict {}; rename _dict_s dict
  set c $e
  puts [expr {2147483648}]
}
proc p5 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e 0; set f no; 
  set e [dict get $a {k 3}]
  try {
    set f [llength $b]
    lset l end-1 true
  } on error {m o} {puts "t1e $m [dict get $o -errorcode]"} on 3 {} {puts t1b} on 4 {} {puts t1c} finally {puts t1f}
  set f [incr e 2147483648]
  set b [expr {$a - $a}]
}
set rc [catch {
    set c [expr {$e < $e}]
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    uplevel 1 {set g0 [expr {$g0 + 1}]}
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 {a {b c}} { 12 }} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 $b} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 0b101 $f} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 $d} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p5 [expr {($a <= ($b != -9223372036854775808))}] $b $e $b} m]; puts "r5 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 -1 $f} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 -1e-5} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 $d $e} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 {1 2 3}} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p5 $d $f {1 2 3} $d} m]; puts "r5 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"
p4 [llength $e]

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 50
#   mem: 309862
#   output:
#   top 0 0
#   top 1 bad level "1"
#   topec TCL LOOKUP LEVEL 1
#   topei bad level "1"
#   r0 1 can't read "f": no such variable
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 36
#   mem: 303448
#   output:
#   top 0 0
#   top 1 bad level "1"
#   topec TCL LOOKUP LEVEL 1
#   topei bad level "1"
#   
