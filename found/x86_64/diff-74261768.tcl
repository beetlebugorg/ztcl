# jit-fuzz: seed 74261768, mode jit-default, compute limit 2000000, memory limit 190869, stress 0, first failed allocation 1
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a -2147483649; set b 7; set c 007; set d -2147483649; set e 10; set f -17; 
proc p0 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c -2147483648; set d -9223372036854775807; set e 9223372036854775806; set f 3037000500; 
  incr b 5
  set f $g0
  set e [lset l 2 1]
  dict incr dd k2 7
  set c [dict size $dd]
  puts [list $a $l]
  puts [list $c $l]
  if {$d == -2} {return $f}
  set d [llength $a]
  return [list $l $s -0]
}
proc p1 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d 2147483647; set e 2147483647; set f 9223372036854775806; 
  set b [expr {"abc"}]
  set p [expr {$a}]
  if {$c >= $d} {error {two words}}
  for {set i1 31} {$i1 > 0} {incr i1 -1} {
    set c [lindex $a 7]
    set f [expr {$d > $b}]
    incr c
  }
  for {set i2 0} {$i2 < 45} {incr i2} {
    set b [apply {{a {b 2}} {
      set a -9223372036854775807
    }} 7]
    lappend a -1e-5
    set q [expr {~11}]
  }
  lappend c [llength $d] true
  puts [list $d $l]
  incr c 2
  return [list $l $s $b]
}
proc p2 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a 4611686018427387904; set d 14; set e 9223372036854775807; set f 9223372036854775806; 
  append s +5
  if {$f >= $d} {
    set b $a
    set c {1 2 3}
    puts [expr {3037000500}]
  } else {
    switch -exact -- $c {
      1 {
        set b [dict get $dd k2]
        set f [lassign $l e f]
      }
      {a b} {
        set a {1 2 3}
      }
    }
    if {-4} {
      set q [expr {$f}]
      set c [expr {$d <= $e}]
    }
  }
  eval {incr c}
  set b [append s [list {a b} +5]]
  for {set i3 13} {$i3 > 0} {incr i3 -1} {
    set e [p1 9223372036854775808 $i3 2147483647]
    unset -nocomplain b
    set c [apply {{a {b 2}} {
      foreach {d b d} {-20} {
        incr f
      }
    }} $i3]
  }
  set c -9223372036854775808
  lappend l $b
  set w4 0; while {$w4 < 23} {incr w4; {
    if {$e > $e} {
      set c [expr {$f eq $w4}]
      if {$d != 2147483647} continue
      if {$w4 != -6} {return {a {b c}}}
    }
    set e [yield $c]
    if {(($w4 <= 2147483647) != !$e)} break
    uplevel 1 [list set g1 $a]
  }}
}
set rc [catch {
    if {(("007" ^ $b) eq ($d ^ -2))} {
      set w5 0; while {$w5 < 50} {incr w5; {
        continue
        set c [dict get $a k1]
        set c [incr d -18]
        append c 7 [list -0.0 9223372036854775807]
      }}
    } elseif {$f >= $d} {
      set f [p1 $c $d [expr {(-$d == (7 ne $b))}]]
      dict incr dd {k 3}
    }
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    rename foreach _foreach_s; proc foreach args {tailcall _foreach_s {*}$args}
      set e [expr {$d / -9223372036854775809}]
      puts [list $f $s]
    rename foreach {}; rename _foreach_s foreach
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 +5} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 0 0x10 $f} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 1e308} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 $a [list {a b} 0] $f} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 128
#   mem: 378559
#   output:
#   top 1 expected integer but got ""
#   topec TCL VALUE INTEGER
#   topei expected integer but got ""
#   -17 {}
#   top 0 
#   r0 1 can't read "g0": no such variable
#   rec TCL READ VARNAME
#   rei can't read "g0": no such variable
#   r1 1 expected integer but got ""
#   rec TCL VALUE INTEGER
#   rei expected integer but got ""
#   3037000500
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 114
#   mem: 371304
#   output:
#   top 1 expected integer but got ""
#   topec TCL VALUE INTEGER
#   topei expected integer but got ""
#   -17 {}
#   top 0 
#   r0 1 can't read "g0": no such variable
#   rec TCL READ VARNAME
#   rei can't read "g0": no such variable
#   r1 1 expected integer but got ""
#   rec TCL VALUE INTEGER
#   rei expected integer but got ""
#   
