# jit-fuzz: seed 27265598, mode tier2-entry, compute limit 2000000, memory limit 258768, stress 32, first failed allocation 24
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a -4; set d -2147483649; set f -1; 
proc p0 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d 9223372036854775807; set e -2147483649; set f -2147483649; 
  set e [llength $c]
  lappend l {1 2 3} $b
  if {$a > 2147483648} {error msg {} {MY ERR}}
  set b [apply {{a {b 2}} {
    foreach {b c} {1e300 true 0b101 007 {1 2 3}} {
      puts [list $d $p]
      if {$d != 2} {return $b}
      set w1 0; while {$w1 < 6} {incr w1; {
        lappend a [list -2147483649 1e300] $w1
        incr d $c
      }}
      set f [llength $c]
    }
    trace add variable c unset {apply {{n1 n2 op} {incr ::tc 100}}}
    set d $c
  }} $f]
  puts [expr {7}]
  set c [expr {$f > $e}]
  upvar 1 a u; set d [info exists u]
  set d $a
  return [list $l $s 0]
}
proc p1 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c 7; set f 2147483648; 
  if {(($a + 20) eq (7 & -12))} {return no}
  set e $f
  set a 1
  set a $g0
  set a [p0 $a [expr {((17 != $c) <= $c)}] -2]
  dict incr dd k2 14
  if {$f == 2147483647} {
    lappend c [llength $d] [list 0x10 9223372036854775807]
    set e $d
  } elseif {((9223372036854775807 << 29) ne ($d ne -15))} {
    set d 1e300
  } else {
    if {$d <= 4611686018427387904} {
      set a [list]
    } else {
      switch -exact -- $e {
        9223372036854775807 {
          set c [string length $b]
          set c [incr a 12]
        }
        -1 {
          set b $e
          unset -nocomplain e
        }
      }
      incr f 4294967295
    }
  }
  return [list $l $s $b]
}
proc p2 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b 9223372036854775807; set c 2147483647; set d abc; set e 9; set f 1e3; 
  set c [dict size $a]
  lappend l [expr {(($d ^ "no") - (2147483647 + $f))}]
  set d [p1 $c [expr {($d & ($f && $f))}]]
  global g0 g1; incr g0; set c $g1
  puts [expr {((min($c, -1e-5) * ($a <= $f ? 0 : "10")) * $b)}]
  set b [expr {$b eq $c}]
  switch -exact -- $a {
    {x y z w} {
      dict set dd k0 {}
    }
    5 {
      set b [string index $f end]
    }
  }
  return [list $l $s -1]
}
proc p3 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e abc; set f 4294967296; 
  foreach {a a} $d {
    if {$f != $b} {
      global g0 g1; incr g0; set c $g1
      puts [list $b $l]
      foreach {a f e} {-2147483649 {a {b c}} -1e-5} {
        set f [expr {($b <= $f)}]
        set a [dict exists $dd k1]
      }
    }
    set c [p2 -17]
  }
  set a 2
  set c [expr {$d}]
  set b {1 2 3}
  rename llength _llength_s; proc llength args {tailcall _llength_s {*}$args}
    set c [p2 [list 9223372036854775806 -2]]
    incr c $a
    set a [llength $e]
  rename llength {}; rename _llength_s llength
  set q [expr {$b}]
  lassign $a f d
  set a $g0
}
proc p4 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c 2147483647; set d 9223372036854775807; set e -13; set f -9223372036854775807; 
  append c [expr {$b}] -15
  set a 3037000500
  set q [expr {("007" | -9223372036854775809)}]
  append c $g0 true
}
proc p5 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b -9; set c -2; set d 20; set e 4; set f -2; 
  if {$f == 2147483648} {
    append a -2 $e [expr {(($c == 2147483647) != ("007" <= $g0))}]
    set f [lindex $a $b]
  } elseif {$c >= $e} {
    eval {incr b}
    incr d 0
  } else {
    for {set i2 0} {$i2 < 2} {incr i2} {
      try {
        set b [p0 $c {} $e]
        set p [expr {-0.0}]
        incr a 9223372036854775806
      } on error {m o} {puts "t3e $m [dict get $o -errorcode]"} on 3 {} {puts t3b} on 4 {} {puts t3c} finally {puts t3f}
      set b [string index $e $c]
      incr c $i2
    }
  }
  set b [dict get $a {k 3}]
  dict incr b k2
  puts [expr {~($a - (-9223372036854775809 - $e))}]
  set rc [catch {
    set b [lset l 0 $c]
  } m]; puts "c4 $rc $m"; if {$rc == 1} {puts "c4ec $::errorCode"; puts "c4ei [lindex [split $::errorInfo \n] 0]"}
  set b [expr {$f / $f}]
  if {$f > 1} {
    upvar #0 s u; set f [info exists u]
    set c [llength $a]
  }
  lassign $b b c
  puts [expr {((($a - $b) != -$c) && ($b << 47))}]
  return [list $l $s [list 20 9223372036854775808]]
}
set rc [catch {
    puts [list $d $dd]
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    if {-9223372036854775807} {
      set a -9223372036854775808
      set a [llength $a]
      set c $f
    } else {
      set p [expr {-(($a << 49) ? max(-2147483649, $d) : ($e - "0x10"))}]
    }
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    incr b $d
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 $d $c {1 2 3}} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 [expr {(2147483648 > ($e ^ 1e308))}] $d} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 007} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 [list 2147483648 1] [list 007 {}] 3037000500 $e} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 3.0e2} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p5 0b101} m]; puts "r5 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 $a -15 2.0} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 {x y z w} [llength $d]} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 $f} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 -10 $f $f { 12 }} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 -12} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p5 2} m]; puts "r5 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 214
#   mem: 508336
#   output:
#   -2147483649 {k0 1}
#   top 0 
#   top 0 -1
#   top 0 -2147483649
#   r0 1 can't read "d": no such variable
#   rec TCL READ VARNAME
#   rei can't read "d": no such variable
#   r1 1 can't read "e": no such variable
#   rec TCL LOOKUP VARNAME e
#   rei can't read "e": no such variable
#   r2 1 missing value to go with key
#   rec TCL VALUE DICTIONARY
#   rei missing value to go with key
#   r3 1 can't read "e": no such variable
#   rec TCL LOOKUP VARNAME e
#   rei can't read "e": no such variable
#   r4 1 can't read "b": no such variable
#   rec TCL READ VARNAME
#   rei can't read "b": no such variable
#   t3e can't read "d": no such variable TCL READ VARNAME
#   t3f
#   t3e can't read "d": no such variable TCL READ VARNAME
#   t3f
#   r5 1 missing value to go with key
#   rec TCL VALUE DICTIONARY
#   rei missing value to go with key
#   r0 1 can't read "d": no such variable
#   rec TCL READ VARNAME
#   rei can't read "d": no such variable
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 215
#   mem: 508336
#   output:
#   -2147483649 {k0 1}
#   top 0 
#   top 0 -1
#   top 0 -2147483649
#   r0 1 can't read "d": no such variable
#   rec TCL READ VARNAME
#   rei can't read "d": no such variable
#   r1 1 can't read "e": no such variable
#   rec TCL LOOKUP VARNAME e
#   rei can't read "e": no such variable
#   r2 1 missing value to go with key
#   rec TCL VALUE DICTIONARY
#   rei missing value to go with key
#   r3 1 can't read "e": no such variable
#   rec TCL LOOKUP VARNAME e
#   rei can't read "e": no such variable
#   r4 1 can't read "b": no such variable
#   rec TCL READ VARNAME
#   rei can't read "b": no such variable
#   t3e can't read "d": no such variable TCL READ VARNAME
#   t3f
#   t3e can't read "d": no such variable TCL READ VARNAME
#   t3f
#   r5 1 missing value to go with key
#   rec TCL VALUE DICTIONARY
#   rei missing value to go with key
#   r0 1 can't read "d": no such variable
#   rec TCL READ VARNAME
#   rei can't read "d": no such variable
#   
