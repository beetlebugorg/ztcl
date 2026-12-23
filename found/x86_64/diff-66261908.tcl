# jit-fuzz: seed 66261908, mode jit-default, compute limit 2000000, memory limit 210513, stress 0, first failed allocation 25
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set b abc; set d 1; set e 10; set f 17; 
proc p0 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b -2; set c {}; set d -0; set e 1; set f 9; 
  rename lset _lset_s; proc lset args {tailcall _lset_s {*}$args}
    set b [expr {((($e < $f) / ($f < $c)) + (($b / "10") <= $d))}]
    if {(!$c ** 2)} {return $c}
    set d [lassign $b c c]
  rename lset {}; rename _lset_s lset
  puts [list $f $l]
  set b [incr f -9223372036854775807]
  global g0 g1; incr g0; set c $g1
  set b $g0
  for {set i1 0} {$i1 < 20} {incr i1} {
    set f [llength $c]
  }
  return [list $l $s 3]
}
proc p1 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a 0; set b 3037000500; set c no; set d 9223372036854775806; set e -15; 
  set c {}
  if {$d > 15} {return $d}
  incr d
  upvar 1 g1 u; set d [info exists u]
  lset l 3 {a {b c}}
  set b [expr {2147483648}]
  set d [lindex $c -1]
  set a [expr {$f}]
  set rc [catch {
    dict set dd k1 [list -6 007]
    if {$a < $c} {
      set p [expr {$c}]
      puts [list $e $s]
    } else {
      incr c $a
      set a [expr {$b & $f}]
    }
    lappend c [list true -9223372036854775809] [list -1 -1e-5]
  } m]; puts "c2 $rc $m"; if {$rc == 1} {puts "c2ec $::errorCode"; puts "c2ei [lindex [split $::errorInfo \n] 0]"}
  return [list $l $s 2]
}
proc p2 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a 2147483648; set b 2; set c 2147483647; set d -5; set e -9223372036854775809; set f -3; 
  set d [expr {$e || $c}]
  switch $a {
    0x10 {
      set e [expr {bool(((-9223372036854775809 <= $b) && (-1 + "007")))}]
      set a [string length $d]
    }
    -2147483648 {
      set b [dict exists $dd k2]
    }
    -0 {
      set a [lset l $f 1.5]
      set b [lassign $a e e b]
    }
  }
  switch -exact -- $a {
    0b101 {
      set d [dict get $a {k 3}]
      lset b 1 1e3
    }
    -10 {
      lset a 2 2147483648
    }
    1e3 {
      if {($c || "a b")} {
        set c [llength $c]
        set b [dict exists $dd k1]
      } elseif {$f < $e} {
        incr f
      } else {
        incr b
      }
      set e [incr c 2147483648]
    }
  }
  for {set i3 7} {$i3 > 0} {incr i3 -1} {
    if {$c > $a} {
      break
      set a [expr {$d != $i3}]
      set e [string length $f]
    } elseif {$c > 4294967295} {
      try {
        incr c $e
      } on error {m o} {puts "t4e $m [dict get $o -errorcode]"} on 3 {} {puts t4b} on 4 {} {puts t4c} finally {puts t4f}
      unset -nocomplain b
    }
  }
  for {set i5 16} {$i5 > 0} {incr i5 -1} {
    set a [expr {($d != (int($i5) ^ ($e | $c)))}]
    set w6 0; while {$w6 < 6} {incr w6; {
      foreach {b d} $e {
        eval "set d $b"
      }
      incr b -9223372036854775807
    }}
    set rc [catch {
      if {[string length $a] > 1} {
        if {$c <= $c} {error {two words}}
        global g0 g1; incr g0; set a $g1
      } elseif {$c == $c} {
        set a $d
      }
      set e [expr {$d >= -18}]
      set a [expr {$i5 >= 4294967295}]
    } m]; puts "c7 $rc $m"; if {$rc == 1} {puts "c7ec $::errorCode"; puts "c7ei [lindex [split $::errorInfo \n] 0]"}
  }
  set w8 0; while {$w8 < 24} {incr w8; {
    lset a 4 $f
    dict incr dd {k 3}
  }}
  lset b $d -2147483648
}
proc p3 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b {}; set d 9223372036854775806; set e 2147483648; set f 2; 
  set w9 0; while {$w9 < 7} {incr w9; {
    lappend a -0.0 [llength $a]
    set a [llength $b]
    set b [p1]
    if {[string length $a] > 1} continue
  }}
  set f [string index $f 2]
  set d [dict get $a k2]
  set b [p2]
  incr b 9223372036854775807
  set e [incr a -2147483648]
  incr a
  switch -exact -- $e {
    2 {
      lappend l [expr {2}] 3037000500
    }
    1 {
      lappend l [expr {max(4294967296, 9223372036854775806)}]
      lset a end+1 -15
    }
    4294967296 {
      eval "set d $a"
      dict set a k1 [llength $e]
    }
    default {
      set q [expr {([string length $d] > 2 ? ($f <= ($f > $e ? $f : $e)) : (min(2, 16) - ($e << 9)))}]
      set e [expr {~0.1}]
    }
  }
}
set rc [catch {
    if {$e > -1} {
      try {
        set f [llength $a]
        set b [expr {$d != $b}]
      } on error {m o} {puts "t10e $m [dict get $o -errorcode]"} on 3 {} {puts t10b} on 4 {} {puts t10c}
    }
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    set d [dict get $a k1]
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    set d [expr {($e eq $f)}]
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 [expr {2147483647}]} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 no} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 [expr {$f}]} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 [expr {(~$b | ($d & 1e308))}]} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 82
#   mem: 401482
#   output:
#   t10e can't read "a": no such variable TCL LOOKUP VARNAME a
#   top 0 
#   top 1 can't read "a": no such variable
#   topec TCL LOOKUP VARNAME a
#   topei can't read "a": no such variable
#   top 0 0
#   r0 1 divide by zero
#   rec ARITH DIVZERO {divide by zero}
#   rei divide by zero
#   r1 0 9223372036854775806
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 100
#   mem: 415531
#   output:
#   t10e can't read "a": no such variable TCL LOOKUP VARNAME a
#   top 0 
#   top 1 can't read "a": no such variable
#   topec TCL LOOKUP VARNAME a
#   topei can't read "a": no such variable
#   top 0 0
#   r0 1 divide by zero
#   rec ARITH DIVZERO {divide by zero}
#   rei divide by zero
#   r1 0 9223372036854775806
#   
