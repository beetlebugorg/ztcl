# jit-fuzz: seed 29263531, mode tier2-entry, compute limit 2000000, memory limit 123763, stress 0, first failed allocation 27
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set b -5; set c 4294967295; set d -1; set e 1; set f 9223372036854775807; 
proc p0 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a 7; set b 0x10; set c -2147483648; set d -16; set e -9223372036854775808; set f 9223372036854775806; 
  uplevel 1 {set g0 [expr {$g0 + 1}]}
  if {$a <= 2147483647} {
    unset -nocomplain e
    set c [incr e 9223372036854775806]
  }
  set c [string index $c $e]
  set a [list {a {b c}} 7]
  set w1 0; while {$w1 < 5} {incr w1; {
    if {$w1 < $d} {
      set f [string index $a 4]
      trace add variable a unset {apply {{n1 n2 op} {incr ::tc 100}}}
      set b { 12 }
    }
    set c [list 13 $d $g0]
    for {set i2 0} {$i2 < 2} {incr i2} {
      dict set dd k1 [list 4611686018427387904 no]
    }
  }}
  set b [incr f 12]
  if {$d >= $d} {
    append c $a 007 $d
    puts [expr {($c << 54)}]
    set q [expr {(2.0 < ((4 << 49) << 25))}]
  } elseif {$a < -2147483649} {
    set q [expr {((($d && $e) - ($a + 3037000500)) + !5)}]
    if {!$a} {return {x y z w}}
  } else {
    set w3 0; while {$w3 < 29} {incr w3; {
      set d $a
      set b [incr a 9223372036854775808]
    }}
    puts "v $e"
  }
  return [list $l $s $f]
}
set rc [catch {p0} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 15
#   mem: 244784
#   output:
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 15
#   mem: 244816
#   output:
#   
