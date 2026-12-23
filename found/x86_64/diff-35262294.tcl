# jit-fuzz: seed 35262294, mode tier2-default, compute limit 2000000, memory limit 185464, stress 32, first failed allocation 22
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a 4611686018427387904; set b 1; set c -2; set d 14; set e 2; 
proc p0 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d -9223372036854775807; set e 1.5; set f -1; 
  set b [expr {$c != -2147483649}]
  dict incr b k1 2147483648
  set c $b
  puts [expr {(($d / ("007" - $d)) * (($a & "") - ($c / "007")))}]
  incr a
  return [list $l $s [list -9223372036854775808 {a {b c}}]]
}
proc p1 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a 3037000500; set b 12; set c 5; set e 4294967296; set f 2147483648; 
  set b [append s $c [expr {$b}]]
  incr b
  set f [lindex $d 4]
  set a [expr {$f}]
  set e [string index $a $c]
  if {[string length $e] > 3} {
    incr d 9223372036854775806
    set f $e
    rename p0 p0_r; set e [info commands p0*]; rename p0_r p0
  } elseif {$b} {
    dict incr dd {k 3}
  }
  set f 9223372036854775807
  incr b $e
  if {$b == $d} {
    foreach {d b d} $e {
      for {set i1 0} {$i1 < 4} {incr i1} {
        incr c 7
        upvar #0 s u; set c [info exists u]
        set d [expr {((($d / $i1) || 0.1) / (($c - -5) + $b))}]
        break
      }
      if {$f <= 9223372036854775807} continue
    }
    switch $e {
      2147483648 {
        lappend a $c $g0
      }
      4294967295 {
        incr e
        set f [p0 { 12 }]
      }
      default {
        incr f
      }
    }
    set d [lindex $d $b]
  } else {
    set c [incr a 2]
  }
  return [list $l $s no]
}
set rc [catch {
    foreach {e b e} {abc {x y z w} 7 {x y z w} 3.0e2 0.1 -0 0 { 12 } -9223372036854775807 -1 2147483648 -9223372036854775809 0} {
      foreach {b} $e {
        lappend a $d
        set a [list 007 $f $e $c]
        set b [string length $b]
        break
      }
      for {set i2 1} {$i2 > 0} {incr i2 -1} {
        incr f -2147483649
        set e -8
        incr a 19
      }
      set c {a b}
      puts [expr {$e}]
    }
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    for {set i3 0} {$i3 < 30} {incr i3} {
      set f [lindex $c 4294967296]
    }
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 0} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 1e3} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 61
#   mem: 360198
#   output:
#   top 1 can't read "f": no such variable
#   topec TCL LOOKUP VARNAME f
#   topei can't read "f": no such variable
#   top 1 bad index "4294967296": must be integer?[+-]integer? or end?[+-]integer?
#   topec TCL VALUE INDEX
#   topei bad index "4294967296": must be integer?[+-]integer? or end?[+-]integer?
#   r0 1 can't read "c": no such variable
#   rec TCL READ VARNAME
#   rei can't read "c": no such variable
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 60
#   mem: 355934
#   output:
#   top 1 can't read "f": no such variable
#   topec TCL LOOKUP VARNAME f
#   topei can't read "f": no such variable
#   top 1 bad index "4294967296": must be integer?[+-]integer? or end?[+-]integer?
#   topec TCL VALUE INDEX
#   topei bad index "4294967296": must be integer?[+-]integer? or end?[+-]integer?
#   r0 1 can't read "c": no such variable
#   rec TCL READ VARNAME
#   rei can't read "c": no such variable
#   
