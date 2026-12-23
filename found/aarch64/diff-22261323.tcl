# jit-fuzz: seed 22261323, mode jit-default, compute limit 2000000, memory limit 153994, stress 0, first failed allocation 12
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a 15; set c {}; set d -2; set e 0.1; set f 3037000500; 
proc p0 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a 2; set d 1; set e 4294967295; set f -2; 
  set rc [catch {
    set f {}
    set e [dict exists $a {k 3}]
    set f [expr {(bool(("" < "abc")) ne (bool("+5") | ($b && 1e300)))}]
  } m]; puts "c1 $rc $m"; if {$rc == 1} {puts "c1ec $::errorCode"; puts "c1ei [lindex [split $::errorInfo \n] 0]"}
  if {[string length $c] > 0} {return 9223372036854775808}
  append c $g0 $g0
  set l [list]
  set c [llength $c]
  set rc [catch {
    set b [dict get $dd k1]
    puts [expr {4294967296}]
  } m]; puts "c2 $rc $m"; if {$rc == 1} {puts "c2ec $::errorCode"; puts "c2ei [lindex [split $::errorInfo \n] 0]"}
  set a $d
  set e -19
  return [list $l $s $a]
}
proc p1 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e 9223372036854775806; set f -1; 
  puts [expr {3}]
  set e [expr {$a >= 9223372036854775806}]
  puts "v $d"
}
proc p2 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b 17; set c 11; set d no; set e {1 2 3}; set f -17; 
  set f [p0]
  puts [expr {7}]
  set f [incr a -9223372036854775809]
  set b [expr {$f & 1}]
  set f [llength $l]
  set f [p0]
  incr e 9223372036854775808
  eval "set b $b"
  for {set i3 0} {$i3 < 50} {incr i3} {
    break
  }
  return [list $l $s [list -1 3.0e2]]
}
set rc [catch {
    if {(max($e, -13) != int($e))} {error oops}
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 [expr {($c < $b)}] [llength $e] $f [expr {(sqrt($e) < $e)}]} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 $b} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 {a b} {} $c 9223372036854775806} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 {}} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 41
#   mem: 305574
#   output:
#   top 1 oops
#   topec NONE
#   topei oops
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 28
#   mem: 298704
#   output:
#   top 1 oops
#   topec NONE
#   topei oops
#   
