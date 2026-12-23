# jit-fuzz: seed 72261835, mode jit-default, compute limit 2000000, memory limit 171600, stress 0, first failed allocation 24
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a 11; set b 4294967296; set c abc; set e -9; 
proc p0 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d 9223372036854775808; set e 14; 
  for {set i1 0} {$i1 < 8} {incr i1} {
    set a [lindex $d 0]
    lappend l [expr {+(($i1 + 0.1) ? -2 : $i1)}]
    for {set i2 1} {$i2 > 0} {incr i2 -1} {
      incr a $i2
    }
    set b 9
  }
  if {$c >= $a} {return {}}
  set b [dict size $a]
  dict incr b {k 3}
  set d -16
  return [list $l $s $a]
}
proc p1 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a -15; set b 13; set c 3037000500; set d 20; set f 7; 
  foreach {d} {{x y z w} 0 2 007 0b101 {a {b c}} 1e308 -1 {a b} -6 3037000500 -9223372036854775807 { 12 } -9 -9223372036854775809 -2147483649 2147483648 -19} {
    dict set dd k1 -9
    set w3 0; while {$w3 < 4} {incr w3; {
      set d [dict exists $dd k2]
      if {$a > $d} break
      set e [expr {($w3 != $g0 ? ($c || " 12 ") : abs($w3))}]
    }}
    incr a 4294967295
    if {[string length $a] > 2} {
      incr e 9223372036854775806
      set a [expr {$a == -2}]
    }
  }
  set rc [catch {
    set b [expr {$b + 2147483647}]
    set q [expr {($d ^ sqrt($f))}]
  } m]; puts "c4 $rc $m"; if {$rc == 1} {puts "c4ec $::errorCode"; puts "c4ei [lindex [split $::errorInfo \n] 0]"}
  rename p0 p0_r; set f [info commands p0*]; rename p0_r p0
  return [list $l $s [llength $c]]
}
proc p2 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a 7; set c -8; set d 1e308; set e -11; set f -3; 
  incr b
  if {(-9223372036854775807 + (-9223372036854775808 / $e))} {
    set e [apply {{a {b 2}} {
      set b [expr {max($e, "a b")}]
      puts "v $c"
    }} $d]
    set d [p0 [list 2 { 12 }] $a [expr {(($d <= 3037000500) - $a)}]]
  }
}
proc p3 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e 1; set f 1; 
  global g0 g1; incr g0; set e $g1
  set d [dict size $a]
  uplevel #0 {incr ::tc}
  dict set dd {k 3} $b
  set a $d
  set d $b
  if {[string length $f] > 3} {
    set f [expr {$f + $e}]
  } else {
    set d [dict get $dd {k 3}]
  }
  dict set dd k2 1e308
  unset -nocomplain f
  return [list $l $s {x y z w}]
}
proc p4 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c 4294967296; set e -9223372036854775808; set f 15; 
  if {$b != -9223372036854775807} {
    if {$b > 7} {return $e}
    if {min("007", 2)} {return -code 1 one}
  }
  eval "set f $b"
  set a $b
  puts [expr {((($b || $d) * $d) / 9)}]
  uplevel 1 {set g0 [expr {$g0 + 1}]}
  set a [dict get $dd k2]
  set q [expr {(((1e308 - $a) / ($f << 12)) - ($b - ($e < $c)))}]
  global g0 g1; incr g0; set b $g1
  return [list $l $s [expr {double(($b <= $b ? $e : -4))}]]
}
proc p5 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b -1; set c 2; set d 7; set e 3037000500; set f 9223372036854775808; 
  set e [lassign $a b d]
  lset a 0 -16
  if {$a == 4294967296} {
    set rc [catch {
      set f [lindex $d $d]
      incr d
    } m]; puts "c5 $rc $m"; if {$rc == 1} {puts "c5ec $::errorCode"; puts "c5ei [lindex [split $::errorInfo \n] 0]"}
    lassign $b a a
    eval "set d $f"
  } else {
    set f [expr {$c % 4294967295}]
    set rc [catch {
      puts [list $b $dd]
      eval "set c $c"
      set c [llength $b]
    } m]; puts "c6 $rc $m"; if {$rc == 1} {puts "c6ec $::errorCode"; puts "c6ei [lindex [split $::errorInfo \n] 0]"}
  }
  set d [expr {$f <= $e}]
  set d [append a abc $g0 $d]
  lappend a $e
  set p [expr {(-(2 + 2147483648) != (($c > 4294967296 ? $d : $c) * -2))}]
  set f [expr {max((($e - $c) & ($c > $e)), 9223372036854775807)}]
  return [list $l $s [list 3037000500 -4]]
}
set rc [catch {
    set c [expr {$e == 4294967296}]
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    for {set i7 47} {$i7 > 0} {incr i7 -1} {
      set f [p2]
    }
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 -5 -2 2147483648} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 [llength $a] [list 4294967296 0b101] $c} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 -9223372036854775807} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p5 abc} m]; puts "r5 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 1e3 $b [list 7 9223372036854775808]} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 [expr {((-2147483649 + $c) >= $d)}] [list {1 2 3} abc] $e} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 $f} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p5 true} m]; puts "r5 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 186
#   mem: 341315
#   output:
#   top 0 0
#   top 1 can't read "e": no such variable
#   topec TCL READ VARNAME
#   topei can't read "e": no such variable
#   r0 1 missing value to go with key
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 54
#   mem: 339318
#   output:
#   top 0 0
#   top 1 can't read "e": no such variable
#   topec TCL READ VARNAME
#   topei can't read "e": no such variable
#   
