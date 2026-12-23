# jit-fuzz: seed 60262725, mode jit-t0, compute limit 2000000, memory limit 124494, stress 0, first failed allocation 18
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a 2147483648; set b 2; set c 1; set d 2147483647; set e 2147483648; set f 4; 
proc p0 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a 13; set b -2147483648; set c -14; set d 0b101; set e 9223372036854775808; set f 1.5; 
  if {$a <= $a} {
    if {$f >= $f} {
      set l [list]
      foreach {c a} {2147483648 {a {b c}} 4611686018427387904 0x10 true no} {
        incr d
      }
      set q [expr {$b}]
    }
    if {$d != $e} {
      global g0 g1; incr g0; set a $g1
      set d [append c +5 $e $b]
    } else {
      switch -exact -- $c {
        4611686018427387904 {
          set c [expr {($d == (($d != $e) == ($e + $d)))}]
        }
        +5 {
          lappend b 7
          set b [lindex $a 1]
        }
        no {
          set a -0
          lappend b 2147483648
        }
      }
    }
  } elseif {$f <= 4611686018427387904} {
    uplevel 1 {set g0 [expr {$g0 + 1}]}
  }
  set a [lindex $b $f]
  set b [append c { 12 } $g0]
  set e $d
  return [list $l $s {a b}]
}
set rc [catch {p0} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 16
#   mem: 244416
#   output:
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 16
#   mem: 244448
#   output:
#   
