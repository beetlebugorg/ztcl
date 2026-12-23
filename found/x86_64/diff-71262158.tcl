# jit-fuzz: seed 71262158, mode jit-default, compute limit 2000000, memory limit 153061, stress 32, first failed allocation 12
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a -9223372036854775809; set c 0x10; set e { 12 }; set f { 12 }; 
proc p0 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a 1; set d 4294967296; set e -2; 
  if {$d <= $d} {error {two words}}
  set c [llength $b]
  lappend l [expr {$e}]
  set c [string index $e $d]
  if {$c != -2147483648} {
    for {set i1 0} {$i1 < 47} {incr i1} {
      trace add variable a unset {apply {{n1 n2 op} {incr ::tc 100}}}
      set a [expr {$b && $i1}]
      break
      try {
        set d $i1
        unset -nocomplain d
        incr a $c
      } on error {m o} {puts "t2e $m [dict get $o -errorcode]"} on 3 {} {puts t2b} on 4 {} {puts t2c}
    }
    set rc [catch {
      set d $f
    } m]; puts "c3 $rc $m"; if {$rc == 1} {puts "c3ec $::errorCode"; puts "c3ei [lindex [split $::errorInfo \n] 0]"}
  } else {
    try {
      puts "v $c"
      set b [dict get $dd k0]
      if {(($b == $d) - bool($d))} {
        global g0 g1; incr g0; set e $g1
        incr e -6
      } elseif {((4294967295 * -2147483649) * (-9223372036854775808 ^ 4294967295))} {
        dict incr dd k1
        set c [dict get $a k0]
      }
    } on error {m o} {puts "t4e $m [dict get $o -errorcode]"} on 3 {} {puts t4b} on 4 {} {puts t4c} finally {puts t4f}
  }
  set w5 0; while {$w5 < 46} {incr w5; {
    set b [incr f 4294967296]
    if {(($e % 8) ne abs(3037000500))} continue
    for {set i6 3} {$i6 > 0} {incr i6 -1} {
      set b [expr {$f}]
    }
  }}
  set a [expr {$e <= 7}]
  return [list $l $s $f]
}
proc p1 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c 4294967296; set d 9223372036854775807; set e -2147483648; set f 0b101; 
  if {(6 - !$c)} {return -code 1 one}
  if {$b != -7} {
    set d [expr {$a <= 2147483647}]
    incr c
  }
}
set rc [catch {
    set e [string index $b 3]
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    set a $f
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 -9223372036854775808} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 $a} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"
p0

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 48
#   mem: 302989
#   output:
#   top 1 can't read "b": no such variable
#   topec TCL LOOKUP VARNAME b
#   topei can't read "b": no such variable
#   top 0  12 
#   r0 1 two words
#   rec NONE
#   rei two words
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 47
#   mem: 298725
#   output:
#   top 1 can't read "b": no such variable
#   topec TCL LOOKUP VARNAME b
#   topei can't read "b": no such variable
#   top 0  12 
#   r0 1 two words
#   rec NONE
#   rei two words
#   
