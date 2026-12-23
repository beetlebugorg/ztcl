# jit-fuzz: seed 34261675, mode jit-default, compute limit 2000000, memory limit 207560, stress 0, first failed allocation 19
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set b 1; set c 15; set d 2; set e -9; set f 4; 
proc p0 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e 7; set f 1; 
  puts "v $f"
  incr a 0
  return [list $l $s $f]
}
proc p1 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b -2147483648; set c 4611686018427387904; set d -2; set e 1; 
  set b $g0
  puts [expr {double(9223372036854775808)}]
  upvar 1 g0 u; set b [info exists u]
  dict set dd k1 $f
}
proc p2 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b +5; set c 4294967295; set d abc; set e -2; set f 2.0; 
  set b [p0 -0 -2 $b [list 0x10 12]]
  global g0 g1; incr g0; set c $g1
  eval [list set f 1e3]
  set e [p1 1]
  set e [dict get $dd k1]
  set c $g0
  lappend c $d
  dict incr b k1 2
  set b 9223372036854775807
  return [list $l $s $e]
}
proc p3 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e 3037000500; set f 4294967295; 
  set f [p0 [expr {abs(min($a, 0))}] -1 3037000500 $f]
  if {$e > $d} {return -code ok fine}
  if {$a < $c} {return -1}
  set e {}
  for {set i1 30} {$i1 > 0} {incr i1 -1} {
    lappend a -2
    dict incr b {k 3} 10
    for {set i2 0} {$i2 < 2} {incr i2} {
      set a [yield $e]
      incr c
    }
  }
}
proc p4 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b 9223372036854775806; set d 4611686018427387904; set e 4294967296; set f 9223372036854775808; 
  set c [lassign $b d b e]
  set p [expr {!(-10 - (-9223372036854775807 < 0.1))}]
  lappend b 9223372036854775806
  set q [expr {(8 < $d)}]
  for {set i3 0} {$i3 < 14} {incr i3} {
    set e [p3 1e308 $i3 [list -1 -9223372036854775809] 0]
    rename p2 p2_r; set e [info commands p2*]; rename p2_r p2
  }
  set rc [catch {
    set a [llength $e]
  } m]; puts "c4 $rc $m"; if {$rc == 1} {puts "c4ec $::errorCode"; puts "c4ei [lindex [split $::errorInfo \n] 0]"}
  set rc [catch {
    set c [dict size $dd]
  } m]; puts "c5 $rc $m"; if {$rc == 1} {puts "c5ec $::errorCode"; puts "c5ei [lindex [split $::errorInfo \n] 0]"}
  rename incr _incr_s; proc incr args {tailcall _incr_s {*}$args}
    global g0 g1; incr g0; set f $g1
    incr f -1
    unset b
  rename incr {}; rename _incr_s incr
  return [list $l $s 007]
}
proc p5 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d 6; set f 7; 
  for {set i6 8} {$i6 > 0} {incr i6 -1} {
    dict set dd k1 no
    eval {incr f}
    foreach {b b} {{x y z w} no -20} {
      for {set i7 1} {$i7 > 0} {incr i7 -1} {
        incr b
      }
      set c $i6
    }
  }
  set d [incr d -9223372036854775807]
  incr d -4
  set c [incr c 2147483648]
  lappend b 9223372036854775807 true
  global g0 g1; incr g0; set e $g1
}
set rc [catch {p0 {} $b $b -1} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 [llength $b]} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 1.5} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 $d [llength $a] 1.5 -15} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 +5} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p5 [list 0x10 2.0] $f -1e-5} m]; puts "r5 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 9223372036854775807 4294967295 [llength $a] -2} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 {}} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 $b} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 1e308 [llength $e] [list -8 -9223372036854775809] 4294967295} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 [expr {((0 eq $b) - ($f ne " 12 "))}]} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p5 $b $e $e} m]; puts "r5 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"
p1 -0

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 130
#   mem: 408318
#   output:
#   v 1
#   r0 1 expected integer but got ""
#   rec TCL VALUE INTEGER
#   rei expected integer but got ""
#   r1 1 can't read "g0": no such variable
#   rec TCL READ VARNAME
#   rei can't read "g0": no such variable
#   v 1
#   r2 1 can't read "g0": no such variable
#   rec TCL READ VARNAME
#   rei can't read "g0": no such variable
#   r3 1 can't read "a": no such variable
#   rec TCL LOOKUP VARNAME a
#   rei can't read "a": no such variable
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 266
#   mem: 414572
#   output:
#   v 1
#   r0 1 expected integer but got ""
#   rec TCL VALUE INTEGER
#   rei expected integer but got ""
#   r1 1 can't read "g0": no such variable
#   rec TCL READ VARNAME
#   rei can't read "g0": no such variable
#   v 1
#   r2 1 can't read "g0": no such variable
#   rec TCL READ VARNAME
#   rei can't read "g0": no such variable
#   r3 1 can't read "a": no such variable
#   rec TCL LOOKUP VARNAME a
#   rei can't read "a": no such variable
#   v 1
#   v 1
#   v 1
#   v 1
#   v 1
#   
