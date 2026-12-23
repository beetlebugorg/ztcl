# jit-fuzz: seed 51261327, mode tier2-default, compute limit 2000000, memory limit 177211, stress 32, first failed allocation 40
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a 4611686018427387904; set b 9223372036854775807; set c -2147483648; set d 9223372036854775807; set e 9223372036854775807; set f 12; 
proc p0 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c 2147483647; set d 4294967296; set e 20; set f -2147483648; 
  if {[string length $c] > 1} {
    eval [list set a [list -1 1e3]]
  }
  switch $d {
    -10 {
      set c [list 7 9223372036854775807]
      set e [dict exists $dd k1]
    }
    007 {
      set f [string index $e 2]
    }
    4294967295 {
      append s -1 [llength $a] [llength $a]
      unset f
    }
  }
  foreach {d} $d {
    foreach {d} $a {
      set d [llength $c]
      set q [expr {"007"}]
      set e [yield $c]
      set rc [catch {
        set e [expr {$f < -20}]
        global g0 g1; incr g0; set b $g1
      } m]; puts "c1 $rc $m"; if {$rc == 1} {puts "c1ec $::errorCode"; puts "c1ei [lindex [split $::errorInfo \n] 0]"}
    }
  }
  set w2 0; while {$w2 < 26} {incr w2; {
    uplevel 1 {set g0 [expr {$g0 + 1}]}
    set e {x y z w}
    set f [dict exists $dd k1]
  }}
  puts [expr {($b - ~(2.0 ne $b))}]
  set a [expr {$e - 19}]
  dict set dd k2 $b
  lappend l [expr {(("1e3" >= -4) ne int($c))}] $b
  return [list $l $s $d]
}
proc p1 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a 18; set b 9223372036854775807; set c 4294967295; set d 0.1; set e -8; set f 4294967295; 
  if {$b >= -9223372036854775808} {return -3}
  switch -exact -- $b {
    {} {
      set e [llength $a]
    }
    -1 {
      set a $f
      lassign $l a b
    }
  }
  if {((("" + $f) << 44) ? $a : int("007"))} {
    uplevel #0 {incr ::tc}
  } elseif {$d < 2} {
    dict set dd k2 -2147483648
    if {($a == 0 ? $e : ($b || $d))} {return -code return up}
  } else {
    set b [yield $c]
    append s 9223372036854775806 -0 $a
  }
}
proc p2 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b 4294967295; set c -2147483648; set d -2147483648; set e 9223372036854775808; set f 8; 
  set b [dict size $dd]
  if {$c >= $c} {
    lappend c [list 007 0]
    set q [expr {$c}]
  } elseif {$f <= $a} {
    set c [lindex $l end]
    unset -nocomplain f
  }
  set c -2
}
set rc [catch {
    incr e $f
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 0.1 $f} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 $d} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 $f 1.5} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 2} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"
p2 $a

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 59
#   mem: 349716
#   output:
#   top 0 9223372036854775819
#   r0 1 yield can only be called in a coroutine
#   rec TCL COROUTINE ILLEGAL_YIELD
#   rei yield can only be called in a coroutine
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 75
#   mem: 351922
#   output:
#   top 0 9223372036854775819
#   r0 1 yield can only be called in a coroutine
#   rec TCL COROUTINE ILLEGAL_YIELD
#   rei yield can only be called in a coroutine
#   r1 0 -3
#   
