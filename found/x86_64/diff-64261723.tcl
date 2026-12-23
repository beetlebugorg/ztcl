# jit-fuzz: seed 64261723, mode jit-default, compute limit 2000000, memory limit 142212, stress 0, first failed allocation 37
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a 3; set b 3037000500; set c -0; set d 2147483648; set e -9223372036854775807; set f 2147483648; 
proc p0 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b 2; set c 0; set d 2; set e -4; set f -2147483648; 
  set rc [catch {
    set c [yield $c]
    foreach {b} $e {
      set b [dict get $dd k2]
      dict set dd k0 $f
      set b 5
      lappend b 3037000500 [llength $f]
    }
  } m]; puts "c1 $rc $m"; if {$rc == 1} {puts "c1ec $::errorCode"; puts "c1ei [lindex [split $::errorInfo \n] 0]"}
  set f [lindex $l end]
  set a -2147483649
  set b [expr {($f < (2147483647 eq $d))}]
  set d [lset l 0 $c]
  puts "v $a"
  global g0 g1; incr g0; set e $g1
  set f [dict get $a k0]
  set c [dict size $a]
}
proc p1 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b 9223372036854775806; set c 0; set e -12; set f 007; 
  set a {a b}
  upvar 1 a u; set b [info exists u]
  lappend l $a $e
  switch $b {
    -2147483648 {
      set q [expr {-13}]
    }
    1e308 {
      dict set dd k1 [llength $f]
    }
    default {
      foreach {b d} {{1 2 3} +5 -1e-5 9223372036854775807 -8 { 12 } {a b} 7 -2 7 { 12 } 4294967296 17 19 -0 -9223372036854775807 +5 2 2 2.0 9223372036854775806 0b101 -2147483649 9223372036854775806 2.0} {
        set d [string index $c $c]
        set c $f
      }
    }
  }
  set b [incr b 17]
  return [list $l $s $f]
}
proc p2 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c 2147483648; set d 0x10; set e true; set f 7; 
  append a $b 5
  switch -exact -- $b {
    -15 {
      lappend l $b $e
    }
    no {
      unset c
      set e [expr {$b && -2}]
    }
  }
  return [list $l $s {a {b c}}]
}
proc p3 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c 4294967295; set d -18; set f 7; 
  set f [dict exists $dd k1]
  set d [p2 $e $b]
  set d 1e300
  set e [p0 no]
  foreach {f} $b {
    unset d
    if {$a > $a} break
    switch -exact -- $b {
      16 {
        uplevel 1 {set g0 [expr {$g0 + 1}]}
      }
      {x y z w} {
        if {$b >= -16} {return 007}
      }
    }
    try {
      set a [dict size $a]
      dict incr dd k2 2147483648
      switch $b {
        +5 {
          lappend a true
          unset -nocomplain a
        }
        +5 {
          dict incr b {k 3} 9223372036854775806
          puts [expr {~(($f * 4294967296) * ($d < -2 ? $a : -9223372036854775808))}]
        }
        2147483647 {
          set b [p0 [llength $e]]
          set c [list]
        }
        default {
          dict set dd k2 4294967296
        }
      }
    } on error {m o} {puts "t2e $m [dict get $o -errorcode]"} on 3 {} {puts t2b} on 4 {} {puts t2c} finally {puts t2f}
  }
  return [list $l $s no]
}
proc p4 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b 3037000500; set c 9223372036854775807; set d -9223372036854775809; set e -2; set f 7; 
  if {$d} {return $c}
  foreach {c c} $d {
    set q [expr {$c}]
    set rc [catch {
      set e [string length $c]
      eval {incr b}
    } m]; puts "c3 $rc $m"; if {$rc == 1} {puts "c3ec $::errorCode"; puts "c3ei [lindex [split $::errorInfo \n] 0]"}
  }
  set rc [catch {
    foreach {d d b} {-2 9223372036854775806 -2147483648 4294967295 0b101 -9223372036854775808 {a b} -7} {
      global g0 g1; incr g0; set e $g1
      set d [expr {$c >= $c}]
    }
    append a 1 [expr {(($b < -19) eq double(15))}]
    global g0 g1; incr g0; set e $g1
  } m]; puts "c4 $rc $m"; if {$rc == 1} {puts "c4ec $::errorCode"; puts "c4ei [lindex [split $::errorInfo \n] 0]"}
  dict set a k1 $g0
  lappend c { 12 }
  set f [expr {$a eq 1}]
  set e 2
  dict incr b k2
  try {
    switch $c {
      0x10 {
        puts [expr {($a % (($f eq -2147483648) <= ($e & -1e-5)))}]
        dict incr dd {k 3} 9223372036854775808
      }
      0x10 {
        set d [incr f 9223372036854775807]
      }
      1 {
        append s [expr {$e}] 0x10
        set c [incr b 4611686018427387904]
      }
      default {
        set e [incr b 9223372036854775808]
        incr a
      }
    }
    global g0 g1; incr g0; set d $g1
  } on error {m o} {puts "t5e $m [dict get $o -errorcode]"} on 3 {} {puts t5b} on 4 {} {puts t5c}
  return [list $l $s [llength $e]]
}
set rc [catch {
    for {set i6 26} {$i6 > 0} {incr i6 -1} {
      set c [list -2]
      if {$d < $f} continue
      incr b $e
    }
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    set e [apply {{a {b 2}} {
      set w7 0; while {$w7 < 44} {incr w7; {
        if {$a <= $a} continue
      }}
    }} 6]
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    switch $d {
      -9223372036854775809 {
        set a [lindex $c -3]
      }
      -9223372036854775808 {
        set b [list $c 0.1 $f]
        incr c -2
      }
      default {
        set b [expr {$f ^ -20}]
        global g0 g1; incr g0; set d $g1
      }
    }
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 [llength $c]} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 $a} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 $a [expr {((3.0e2 eq $a) > ($d ne -0.0))}]} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 $c -9223372036854775807} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 1e308} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 9223372036854775808} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 [expr {(((($f <= $f ? 2147483647 : 2147483647) / (1.5 ne $b)) ? $b : -0.0) - -10)}]} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 4611686018427387904 -8} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 -2 {a b}} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 -2147483648} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 19
#   mem: 277520
#   output:
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 43
#   mem: 281784
#   output:
#   
