# jit-fuzz: seed 47261527, mode jit-default, compute limit 2000000, memory limit 206519, stress 32, first failed allocation 15
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a -9223372036854775809; set b 9223372036854775808; set c 4294967296; set d -9223372036854775807; set e 3037000500; set f 4611686018427387904; 
proc p0 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e -9223372036854775809; set f 0x10; 
  if {$c == -2} {error msg {} {MY ERR}}
  global g0 g1; incr g0; set e $g1
  lappend c $b {}
  lappend c -1
  set b [lindex $l 4]
  return [list $l $s 2.0]
}
proc p1 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c -2147483649; set d -11; set e 2; 
  lappend l $b
  set a [p0 [list 1e300 0x10] [list { 12 } 2147483647] {1 2 3} { 12 }]
  set d [string index $a end+1]
  set c [string length $a]
}
proc p2 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e -14; set f 16; 
  set d [dict exists $dd {k 3}]
  set d 2
  incr a
  set w1 0; while {$w1 < 28} {incr w1; {
    set f [lindex $c end]
    append s 1e308 $w1 2147483647
    append s $b [list -2147483649 {1 2 3}]
  }}
  foreach {b e} {-1e-5 3037000500 2.0 8 2.0 4294967296 -1 +5 -1e-5 -2147483648 1.5} {
    if {$c <= $a} {
      dict incr dd k2
    }
    set rc [catch {
      set a [expr {$e ^ $a}]
    } m]; puts "c2 $rc $m"; if {$rc == 1} {puts "c2ec $::errorCode"; puts "c2ei [lindex [split $::errorInfo \n] 0]"}
    unset a
    puts "v $a"
  }
  set e [lset l $c [expr {9223372036854775807}]]
  dict incr dd k1
  dict incr dd k0
  return [list $l $s {a b}]
}
proc p3 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c -1; set d -5; set e -2; set f {1 2 3}; 
  set f 0b101
  set c [expr {$e | $e}]
  set d [lassign $a f b]
  puts [list $f $s]
  for {set i3 0} {$i3 < 1} {incr i3} {
    dict set a {k 3} 0.1
  }
  return [list $l $s {x y z w}]
}
proc p4 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b -9223372036854775807; set c 9; set d -15; set e -9223372036854775807; set f 2147483647; 
  switch -exact -- $b {
    9223372036854775808 {
      set a [expr {$e == 2147483648}]
    }
    2.0 {
      unset -nocomplain a
    }
  }
  switch $c {
    7 {
      incr a 4294967296
      set b $e
    }
    default {
      set e [p1 [expr {abs(($b && $a))}] $e]
      set d {}
    }
  }
  upvar #0 l u; set f [info exists u]
  return [list $l $s $d]
}
set rc [catch {
    uplevel #0 {incr ::tc}
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    if {$f > $f} {
      switch -exact -- $f {
        0.1 {
          incr b $e
        }
        2147483648 {
          set c [dict size $dd]
        }
        default {
          puts [list $b $s]
          incr d
        }
      }
      set p [expr {(($a < $f ? (10 & -18) : -9223372036854775807) & (($b eq 15) + 7))}]
    } elseif {$b <= 2147483647} {
      set q [expr {0}]
    }
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 007 2 [list {} 007] [llength $f]} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 $d 13} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 1 $a [expr {($a > 9223372036854775808 ? !"" : $e)}]} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 0 $c} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 $b} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 -1 $e [list {x y z w} 4294967296] 1} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 $a [list 9223372036854775807 1]} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 $e -9223372036854775807 $b} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 1 -0} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 {a b}} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 142
#   mem: 399118
#   output:
#   top 0 1
#   top 0 
#   r0 0 {1 2 3} {} 2.0
#   r1 0 14
#   r2 1 invalid command name "
#       set f [lindex $c end]
#       append s 1e308 $w1 2147483647
#       append s $b [list -2147483649 {1 2 3}]
#     "
#   rec TCL LOOKUP COMMAND {
#       set f [lindex $c end]
#       append s 1e308 $w1 2147483647
#       append s $b [list -2147483649 {1 2 3}]
#     }
#   rei invalid command name "
#   0 {}
#   r3 1 missing value to go with key
#   rec TCL VALUE DICTIONARY
#   rei missing value to go with key
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 143
#   mem: 407478
#   output:
#   top 0 1
#   top 0 
#   r0 0 {1 2 3} {} 2.0
#   r1 0 14
#   r2 1 invalid command name "
#       set f [lindex $c end]
#       append s 1e308 $w1 2147483647
#       append s $b [list -2147483649 {1 2 3}]
#     "
#   rec TCL LOOKUP COMMAND {
#       set f [lindex $c end]
#       append s 1e308 $w1 2147483647
#       append s $b [list -2147483649 {1 2 3}]
#     }
#   rei invalid command name "
#   0 {}
#   r3 1 missing value to go with key
#   rec TCL VALUE DICTIONARY
#   rei missing value to go with key
#   
