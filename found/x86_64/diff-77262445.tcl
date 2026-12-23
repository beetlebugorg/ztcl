# jit-fuzz: seed 77262445, mode tier2-default, compute limit 2000000, memory limit 174986, stress 0, first failed allocation 31
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a 4294967296; set b 1; set c -9223372036854775809; set d -2147483648; set e 10; 
proc p0 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b {1 2 3}; set c 2147483647; set d 0; set e 2147483648; set f -19; 
  if {$f <= $d} {
    append s $e [list -9223372036854775808 -1e-5] $e
  }
  set e [string length $f]
  set b [llength $a]
  return [list $l $s [llength $c]]
}
proc p1 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b -9223372036854775808; set c 2; set d 9223372036854775808; set e 1e3; set f 9223372036854775806; 
  puts [list $a $s]
  puts "v $b"
  upvar #0 g1 u; set a [info exists u]
}
proc p2 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d 2.0; set f -2147483648; 
  if {$c > 9223372036854775806} {error {two words}}
  if {[string length $c] > 1} {error {two words}}
  if {$c <= $d} {error oops}
  upvar 1 g1 u; set e [info exists u]
  return [list $l $s 0b101]
}
proc p3 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b 9223372036854775807; set c -13; set d 1; set e 20; set f -3; 
  unset -nocomplain d
  set b [apply {{a {b 2}} {
    for {set i1 0} {$i1 < 2} {incr i1} {
      foreach {f} {7 {1 2 3}} {
        set e [dict size $a]
        continue
        append s {x y z w} {} 2147483648
      }
      if {[string length $f] > 3} {
        unset -nocomplain a
      } else {
        eval [list set c $f]
        set a [expr {(wide(20) - (((7 || 7) ? $a : $i1) || !$e))}]
      }
      append a $i1 -0
    }
  }} -1]
  set a [lindex $b end+1]
  dict set dd k0 $b
  if {[string length $f] > 2} {error {two words}}
  append c -2 $d
  set c [dict size $dd]
  set c [list -1 no]
  return [list $l $s $d]
}
proc p4 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d 4611686018427387904; set f abc; 
  set d [incr c -9223372036854775807]
  set rc [catch {
    append a $f -0.0
  } m]; puts "c2 $rc $m"; if {$rc == 1} {puts "c2ec $::errorCode"; puts "c2ei [lindex [split $::errorInfo \n] 0]"}
  try {
    set b [dict size $dd]
  } on error {m o} {puts "t3e $m [dict get $o -errorcode]"} on 3 {} {puts t3b} on 4 {} {puts t3c}
  unset b
  set f [expr {$f % $d}]
  lappend l [list -9223372036854775809 1e308]
  lappend c 0.1 2.0
  lappend c 0x10
  lappend l -13
  return [list $l $s 1e300]
}
set rc [catch {
    set c -9
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    set q [expr {(bool((4611686018427387904 - 4294967295)) << 12)}]
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 [list 18 19]} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 -5 {x y z w} -12} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 $b} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 $d -0.0 -2147483648} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 [list -2147483649 3.0e2]} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 9223372036854775808 $a $c} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 2147483647} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 [expr {(-$b | (2147483647 <= $e))}] 3.0e2 {x y z w}} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 93
#   mem: 345704
#   output:
#   top 0 -9
#   top 0 4096
#   r0 1 can't read "a": no such variable
#   rec TCL READ VARNAME
#   rei can't read "a": no such variable
#   {18 19} {}
#   v -9223372036854775808
#   r1 0 1
#   r2 1 two words
#   rec NONE
#   rei two words
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 92
#   mem: 337344
#   output:
#   top 0 -9
#   top 0 4096
#   r0 1 can't read "a": no such variable
#   rec TCL READ VARNAME
#   rei can't read "a": no such variable
#   {18 19} {}
#   v -9223372036854775808
#   r1 0 1
#   r2 1 two words
#   rec NONE
#   rei two words
#   
