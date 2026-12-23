# jit-fuzz: seed 69261928, mode jit-default, compute limit 2000000, memory limit 213996, stress 0, first failed allocation 17
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set b 4294967295; set c 4294967295; set d 4294967295; set e -9223372036854775809; set f 4294967296; 
proc p0 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e -16; set f 3037000500; 
  set d [string index $e 1]
  incr e -5
  set a $g0
  set b $e
  set a [list 9223372036854775808 $b $f]
  set f {}
  lassign $l c e d
  return [list $l $s [llength $f]]
}
proc p1 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b 10; set c -2; set d 7; set e 1e300; set f 2; 
  set b [expr {$f}]
  dict set a k0 -13
  set b [expr {max($b, -2)}]
  set q [expr {$c}]
  set d [append a 0b101]
  set b [expr {(($g0 % $d) | 0)}]
  if {$b > -2} {error x {custom info} {A B C}}
  global g0 g1; incr g0; set f $g1
  set rc [catch {
    switch $e {
      1.5 {
        if {$b >= $c} {return -code 1 one}
      }
      5 {
        incr b
      }
    }
    set e [expr {$c + -19}]
  } m]; puts "c1 $rc $m"; if {$rc == 1} {puts "c1ec $::errorCode"; puts "c1ei [lindex [split $::errorInfo \n] 0]"}
  return [list $l $s [expr {($f >= 2 ? max($c, $f) : ($c / -1))}]]
}
proc p2 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a -2147483648; set b -9223372036854775809; set e 9223372036854775807; 
  if {$e <= $c} {
    set c [expr {$c - $f}]
    set c [incr a 1]
  } elseif {(($b ** 1) << 45)} {
    dict set dd k2 $b
  } else {
    set c 9223372036854775808
    set a -12
  }
  incr e $f
  append s { 12 } -14
  set d {}
  lappend c [list 0.1 abc] $a
  return [list $l $s $b]
}
proc p3 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e -9223372036854775807; set f 2147483648; 
  for {set i2 0} {$i2 < 43} {incr i2} {
    set b [apply {{a {b 2}} {
      lappend a $g0
      set f [llength $c]
    }} 7]
    set d [p0 [expr {(!$e >= 4294967296)}] [expr {($b ne ($f eq $i2))}]]
  }
  set w3 0; while {$w3 < 28} {incr w3; {
    incr d $e
    if {$e != $b} break
    uplevel 1 {set g0 [expr {$g0 + 1}]}
    set a [lassign $l c e d]
  }}
  if {$a != $d} {
    set c no
    set b {}
  } elseif {$b == -9223372036854775807} {
    dict incr dd k0
    global g0 g1; incr g0; set d $g1
  } else {
    set c [list $e]
  }
  eval "set c $a"
  set a [dict exists $dd {k 3}]
  foreach {e} {{1 2 3} {a {b c}} -0 1.5 -0.0 9223372036854775807 no} {
    set b [dict exists $a k1]
    if {$f > $e} continue
    set a [dict get $dd k2]
    set rc [catch {
      set b [p0 [llength $d] $f]
      puts [expr {(($a ** 2) - -$b)}]
    } m]; puts "c4 $rc $m"; if {$rc == 1} {puts "c4ec $::errorCode"; puts "c4ei [lindex [split $::errorInfo \n] 0]"}
  }
  set d [append s -2147483649 0 $f]
  return [list $l $s $d]
}
proc p4 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d -2; set e -2147483648; set f 4; 
  if {$f == $e} {
    set d [string length $b]
    set c [list [llength $d]]
  } elseif {$d == 1} {
    switch -exact -- $b {
      9223372036854775806 {
        puts [list $e $p]
      }
      {x y z w} {
        puts [list $a $s]
        puts [expr {(((-9223372036854775808 ** 0) || ($d ** 2)) + (2.0 << 26))}]
      }
    }
  }
  global g0 g1; incr g0; set f $g1
  set b +5
  switch $b {
    0.1 {
      incr d $b
    }
    default {
      try {
        unset -nocomplain b
        set c [dict get $dd k2]
        set c [p3 [llength $b] $f { 12 }]
      } on error {m o} {puts "t5e $m [dict get $o -errorcode]"} on 3 {} {puts t5b} on 4 {} {puts t5c}
      set c [dict get $dd k0]
    }
  }
  set f [expr {$c - 4294967295}]
  set a [expr {bool($d)}]
  incr c $a
  set q [expr {((-2147483648 ^ 7) + ($b + ($b | $d)))}]
  for {set i6 0} {$i6 < 11} {incr i6} {
    global g0 g1; incr g0; set d $g1
    set rc [catch {
      incr c $f
      set w8 0; while {$w8 < 6} {incr w8; {
        set d [incr e 9223372036854775806]
        puts "v $a"
        set c [list [expr {(($d && $b) eq $i6)}] $g0 9223372036854775806 $i6]
      }}
    } m]; puts "c7 $rc $m"; if {$rc == 1} {puts "c7ec $::errorCode"; puts "c7ei [lindex [split $::errorInfo \n] 0]"}
  }
  return [list $l $s [expr {-9223372036854775807}]]
}
set rc [catch {
    set rc [catch {
      set a $f
      puts [list $d $dd]
    } m]; puts "c9 $rc $m"; if {$rc == 1} {puts "c9ec $::errorCode"; puts "c9ei [lindex [split $::errorInfo \n] 0]"}
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 2147483647 8} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 -17} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 $c 2.0 2} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 [list -2147483649 {x y z w}] $a $c} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 $e 1} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 [llength $c]} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 $a -2 [llength $b]} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 1e3 [list 9223372036854775808 abc] 1} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 97
#   mem: 426899
#   output:
#   4294967295 {k0 1}
#   c9 0 
#   top 0 
#   r0 1 can't read "g0": no such variable
#   rec TCL READ VARNAME
#   rei can't read "g0": no such variable
#   r1 1 missing value to go with key
#   rec TCL VALUE DICTIONARY
#   rei missing value to go with key
#   r2 1 can't read "c": no such variable
#   rec TCL READ VARNAME
#   rei can't read "c": no such variable
#   r3 1 can't read "g0": no such variable
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 85
#   mem: 414324
#   output:
#   4294967295 {k0 1}
#   c9 0 
#   top 0 
#   r0 1 can't read "g0": no such variable
#   rec TCL READ VARNAME
#   rei can't read "g0": no such variable
#   r1 1 missing value to go with key
#   rec TCL VALUE DICTIONARY
#   rei missing value to go with key
#   r2 1 can't read "c": no such variable
#   rec TCL READ VARNAME
#   rei can't read "c": no such variable
#   
