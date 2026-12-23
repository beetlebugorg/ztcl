# jit-fuzz: seed 79266478, mode jit-t0, compute limit 2000000, memory limit 126336, stress 32, first failed allocation 13
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a 9223372036854775806; set c -10; set d 9223372036854775807; set e -2147483649; 
proc p0 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c 2147483648; set d -9223372036854775809; set e 1; set f -1; 
  unset -nocomplain c
  if {$c == $c} {
    set b [list $e]
    append a $c $f $g0
  } else {
    lset b $d 9223372036854775807
    set q [expr {wide(($d << 51))}]
  }
  puts [expr {sqrt(((0 + "abc") & $c))}]
  global g0 g1; incr g0; set d $g1
  incr e
  set b +5
  set d [lassign $a b e]
  return [list $l $s [llength $a]]
}
set rc [catch {p0} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"
p0

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 23
#   mem: 255471
#   output:
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 15
#   mem: 249016
#   output:
#   
