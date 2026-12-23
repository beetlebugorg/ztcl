# jit-fuzz: seed 53262672, mode tier2-entry, compute limit 2000000, memory limit 140742, stress 0, first failed allocation 6
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set b 3037000500; set c -1; set d 1e308; set e 9223372036854775806; set f -9223372036854775808; 
proc p0 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c 1e308; set d 9223372036854775807; set e -9223372036854775807; set f -2147483649; 
  switch -exact -- $b {
    true {
      set f [expr {$a ne -2147483648}]
    }
    0x10 {
      set e [expr {$b}]
    }
    default {
      try {
        puts [expr {($f == $d ? $f : $c)}]
        uplevel 1 [list set g1 $e]
      } on error {m o} {puts "t1e $m [dict get $o -errorcode]"} on 3 {} {puts t1b} on 4 {} {puts t1c}
      puts [list $f $s]
    }
  }
  lset a 1 $d
  set f [lindex $d end-1]
  set b [dict size $a]
}
proc p1 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set f 0b101; 
  for {set i2 0} {$i2 < 45} {incr i2} {
    dict incr b k0 9223372036854775807
    set b [dict size $dd]
    if {$c != $b} {error oops}
    puts [list $d $dd]
  }
  global g0 g1; incr g0; set a $g1
  dict incr dd k1
  uplevel 1 [list set g1 $e]
  set c [expr {$a < 9223372036854775807}]
  set rc [catch {
    set f [apply {{a {b 2}} {
      upvar #0 a u; set a [info exists u]
      set d $g0
    }} $f]
    set f [expr {$b - $b}]
  } m]; puts "c3 $rc $m"; if {$rc == 1} {puts "c3ec $::errorCode"; puts "c3ei [lindex [split $::errorInfo \n] 0]"}
  unset f
  puts [list $a $l]
  return [list $l $s [expr {((3.0e2 >= "10") eq ($e ^ "abc"))}]]
}
set rc [catch {
    set e $a
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    lappend l [llength $b] $d
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 $a 4611686018427387904} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 $f 0 $d 1} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 $c $a} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 {} 3.0e2 $e 1e308} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"
p1 0.1 9 $a 1

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 40
#   mem: 273960
#   output:
#   top 1 can't read "a": no such variable
#   topec TCL LOOKUP VARNAME a
#   topei can't read "a": no such variable
#   top 0 1 2 3 1 1e308
#   r0 1 can't read "a": no such variable
#   rec TCL LOOKUP VARNAME a
#   rei can't read "a": no such variable
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 40
#   mem: 278224
#   output:
#   top 1 can't read "a": no such variable
#   topec TCL LOOKUP VARNAME a
#   topei can't read "a": no such variable
#   top 0 1 2 3 1 1e308
#   r0 1 can't read "a": no such variable
#   rec TCL LOOKUP VARNAME a
#   rei can't read "a": no such variable
#   
