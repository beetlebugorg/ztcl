# jit-fuzz: seed 31263265, mode tier2-entry, compute limit 2000000, memory limit 123003, stress 32, first failed allocation 4
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a -9223372036854775807; set b 7; set c 0b101; set e 9223372036854775806; set f {x y z w}; 
proc p0 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a -1; set b -6; set c -13; set d 0; set f 0x10; 
  if {$e} {
    set e [incr b 4611686018427387904]
    if {$c <= -9223372036854775808} {
      incr b
    }
    puts "v $b"
  }
  dict incr dd k1
  set w1 0; while {$w1 < 29} {incr w1; {
    set b [dict get $a {k 3}]
    set a [expr {$w1}]
    set c $b
    continue
  }}
  return [list $l $s 7]
}
set rc [catch {p0} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 15
#   mem: 244752
#   output:
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 15
#   mem: 240488
#   output:
#   
