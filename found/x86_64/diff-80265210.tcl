# jit-fuzz: seed 80265210, mode jit-t0, compute limit 2000000, memory limit 177687, stress 0, first failed allocation 22
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set b -2; set c 4294967295; set d -9223372036854775808; set f 4294967295; 
proc p0 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c 3; set d 2147483647; set f -20; 
  if {(sqrt($e) - ($e ** 4))} {
    puts [expr {(($d <= 4611686018427387904 ? ($d + $f) : ($c % $e)) <= -19)}]
    if {$f == 2} {return -code error bad}
    set c 3.0e2
  }
  foreach {b} $d {
    for {set i1 0} {$i1 < 4} {incr i1} {
      set b [dict size $dd]
      if {abs($f)} {
        trace add variable c read {apply {{n1 n2 op} {upvar 1 $n1 x; set x 1000}}}
      }
      set c [expr {$c - $c}]
    }
    set rc [catch {
      set e [list 0.1 14]
      if {$c != $b} continue
    } m]; puts "c2 $rc $m"; if {$rc == 1} {puts "c2ec $::errorCode"; puts "c2ei [lindex [split $::errorInfo \n] 0]"}
    puts [list $a $s]
    set a [string index $f 0]
  }
  for {set i3 0} {$i3 < 38} {incr i3} {
    if {3.0e2} continue
    if {$i3 != $a} continue
    eval [list set e [expr {(($g0 >= $f ? $g0 : 3037000500) + ($f == $a))}]]
    set c [lindex $d $d]
  }
  dict incr b k1 -12
  incr b
  set b [dict exists $dd k1]
  set rc [catch {
    set b 3037000500
    global g0 g1; incr g0; set c $g1
    set a [list]
  } m]; puts "c4 $rc $m"; if {$rc == 1} {puts "c4ec $::errorCode"; puts "c4ei [lindex [split $::errorInfo \n] 0]"}
  set b [expr {$f}]
  eval "set a $a"
  return [list $l $s $c]
}
proc p1 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c 9223372036854775808; set d -1; set e 3.0e2; set f 3.0e2; 
  switch -exact -- $c {
    2147483648 {
      if {$b >= $a} {return $a}
      set e [incr f -1]
    }
    {} {
      incr a
      puts "v $b"
    }
  }
  eval "set e $f"
  puts "v $b"
  set d [dict get $dd k1]
  if {$f >= $d} {
    set d [expr {$e - $c}]
    puts [expr {((($f == 2147483648 ? "0x10" : 2) ** 1) % (min("true", $d) * ($c >= $d)))}]
  }
  set f [lindex $b 2]
  return [list $l $s 1e308]
}
proc p2 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b 8; set c 2147483648; set d 3037000500; set e 9223372036854775806; set f -2147483649; 
  set e [lset l 2 [list 007 9223372036854775808]]
  set f [llength $c]
  if {((4294967296 << 14) ^ ($d ** 1))} {error oops}
  if {$e <= $f} {
    try {
      puts "v $f"
      uplevel 1 {set g0 [expr {$g0 + 1}]}
    } on error {m o} {puts "t5e $m [dict get $o -errorcode]"} on 3 {} {puts t5b} on 4 {} {puts t5c} finally {puts t5f}
    switch $f {
      007 {
        set c [string length $d]
      }
      2 {
        incr e $e
        set f [p0 0 $e]
      }
      true {
        upvar #0 l u; set e [info exists u]
        incr f
      }
    }
    set f [lindex $b -1]
  }
  incr f $a
  return [list $l $s $b]
}
set rc [catch {
    set w6 0; while {$w6 < 26} {incr w6; {
      set d [expr {--13}]
      set rc [catch {
        if {$w6 != $w6} continue
        set a {a {b c}}
        if {$b == 9223372036854775806} continue
      } m]; puts "c7 $rc $m"; if {$rc == 1} {puts "c7ec $::errorCode"; puts "c7ei [lindex [split $::errorInfo \n] 0]"}
      set rc [catch {
        set e [expr {($w6 < -2147483648 ? ((6 & $c) + ($f | -0.0)) : ($w6 + -9223372036854775809))}]
      } m]; puts "c8 $rc $m"; if {$rc == 1} {puts "c8ec $::errorCode"; puts "c8ei [lindex [split $::errorInfo \n] 0]"}
      set q [expr {" 12 "}]
    }}
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    set a [p1 2147483647 $a]
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    set b $a
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 1e3 [llength $d]} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 $e $d} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 $b} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 -9223372036854775807 $a} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 17 [expr {4611686018427387904}]} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 $e} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 67
#   mem: 355307
#   output:
#   top 1 invalid command name "
#         set d [expr {--13}]
#         set rc [catch {
#           if {$w6 != $w6} continue
#           set a {a {b c}}
#           if {$b == 9223372036854775806} continue
#         } m]; puts "c7 $rc $m"; if {$rc == 1} {puts "c7ec $::errorCode"; puts "c7ei [lindex [split $::errorInfo \n] 0]"}
#         set rc [catch {
#           set e [expr {($w6 < -2147483648 ? ((6 & $c) + ($f | -0.0)) : ($w6 + -9223372036854775809))}]
#         } m]; puts "c8 $rc $m"; if {$rc == 1} {puts "c8ec $::errorCode"; puts "c8ei [lindex [split $::errorInfo \n] 0]"}
#         set q [expr {" 12 "}]
#       "
#   topec TCL LOOKUP COMMAND {
#         set d [expr {--13}]
#         set rc [catch {
#           if {$w6 != $w6} continue
#           set a {a {b c}}
#           if {$b == 9223372036854775806} continue
#         } m]; puts "c7 $rc $m"; if {$rc == 1} {puts "c7ec $::errorCode"; puts "c7ei [lindex [split $::errorInfo \n] 0]"}
#         set rc [catch {
#           set e [expr {($w6 < -2147483648 ? ((6 & $c) + ($f | -0.0)) : ($w6 + -9223372036854775809))}]
#         } m]; puts "c8 $rc $m"; if {$rc == 1} {puts "c8ec $::errorCode"; puts "c8ei [lindex [split $::errorInfo \n] 0]"}
#         set q [expr {" 12 "}]
#       }
#   topei invalid command name "
#   top 1 can't read "a": no such variable
#   topec TCL LOOKUP VARNAME a
#   topei can't read "a": no such variable
#   top 1 can't read "a": no such variable
#   topec TCL LOOKUP VARNAME a
#   topei can't read "a": no such variable
#   r0 1 can't read "e": no such variable
#   rec TCL READ VARNAME
#   rei can't read "e": no such variable
#   r1 1 can't read "e": no such variable
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 50
#   mem: 337760
#   output:
#   top 1 invalid command name "
#         set d [expr {--13}]
#         set rc [catch {
#           if {$w6 != $w6} continue
#           set a {a {b c}}
#           if {$b == 9223372036854775806} continue
#         } m]; puts "c7 $rc $m"; if {$rc == 1} {puts "c7ec $::errorCode"; puts "c7ei [lindex [split $::errorInfo \n] 0]"}
#         set rc [catch {
#           set e [expr {($w6 < -2147483648 ? ((6 & $c) + ($f | -0.0)) : ($w6 + -9223372036854775809))}]
#         } m]; puts "c8 $rc $m"; if {$rc == 1} {puts "c8ec $::errorCode"; puts "c8ei [lindex [split $::errorInfo \n] 0]"}
#         set q [expr {" 12 "}]
#       "
#   topec TCL LOOKUP COMMAND {
#         set d [expr {--13}]
#         set rc [catch {
#           if {$w6 != $w6} continue
#           set a {a {b c}}
#           if {$b == 9223372036854775806} continue
#         } m]; puts "c7 $rc $m"; if {$rc == 1} {puts "c7ec $::errorCode"; puts "c7ei [lindex [split $::errorInfo \n] 0]"}
#         set rc [catch {
#           set e [expr {($w6 < -2147483648 ? ((6 & $c) + ($f | -0.0)) : ($w6 + -9223372036854775809))}]
#         } m]; puts "c8 $rc $m"; if {$rc == 1} {puts "c8ec $::errorCode"; puts "c8ei [lindex [split $::errorInfo \n] 0]"}
#         set q [expr {" 12 "}]
#       }
#   topei invalid command name "
#   top 1 can't read "a": no such variable
#   topec TCL LOOKUP VARNAME a
#   topei can't read "a": no such variable
#   top 1 can't read "a": no such variable
#   topec TCL LOOKUP VARNAME a
#   topei can't read "a": no such variable
#   
