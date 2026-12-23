# jit-fuzz: seed 78262620, mode jit-default, compute limit 2000000, memory limit 157368, stress 0, first failed allocation 21
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a 2147483648; set b no; set c -9223372036854775808; set d +5; 
proc p0 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d 4611686018427387904; set e 9223372036854775806; set f 0; 
  set w1 0; while {$w1 < 28} {incr w1; {
    for {set i2 0} {$i2 < 2} {incr i2} {
      puts "v $b"
      set p [expr {(((7 eq 15) << 46) ? $a : -($d >= $i2))}]
      upvar #0 g1 u; set f [info exists u]
      dict incr dd k0
    }
    set f [expr {$a < $f}]
  }}
  set a [string index $f 3]
  set c [apply {{a {b 2}} {
    upvar 1 g1 u; set d [info exists u]
  }} 3.0e2]
  set p [expr {($e < $f ? $e : double($b))}]
  if {$a >= $a} {return -code error -errorcode {MY CODE} coded}
  return [list $l $s $f]
}
proc p1 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b -2147483648; set c 9223372036854775806; set d 4294967296; set e -14; set f -1; 
  if {$f != 2} {error x {custom info} {A B C}}
  if {$b == $d} {
    set a [expr {((-14 + $d) + +-9)}]
    incr b $d
    dict set dd k2 {a {b c}}
  }
  if {((-9223372036854775809 eq $f) && !-2147483649)} {
    puts [list $c $p]
    set f [llength $a]
    if {$b >= $a} {
      lappend l [llength $e]
    } elseif {"+5"} {
      set q [expr {$a}]
      eval "set c $b"
    }
  }
  set f [lindex $l 9223372036854775806]
  set d [dict size $dd]
}
proc p2 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a -18; set c 15; set d 3037000500; set e 4611686018427387904; set f -9223372036854775808; 
  puts [list $f $dd]
  dict set a k0 $f
  set a [string length $c]
  eval "set d $b"
  set a $g0
  return [list $l $s { 12 }]
}
proc p3 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c 007; set e -9223372036854775809; set f 2; 
  foreach {e} $f {
    set a [expr {(($d ne $a) + (double(6) % ($f ne $c)))}]
    set f [expr {$a == $f}]
  }
  lappend l $d
  lappend l $e
  lappend a 9223372036854775807 2147483648
  set e [apply {{a {b 2}} {
    set c [expr {$b ^ $e}]
  }} {}]
}
proc p4 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e 4294967295; set f 1; 
  for {set i3 0} {$i3 < 17} {incr i3} {
    set rc [catch {
      puts "v $i3"
      set b [lindex $l end+1]
    } m]; puts "c4 $rc $m"; if {$rc == 1} {puts "c4ec $::errorCode"; puts "c4ei [lindex [split $::errorInfo \n] 0]"}
  }
  set a [string index $b end]
  rename dict _dict_s; proc dict args {tailcall _dict_s {*}$args}
    foreach {c} $d {
      set b [apply {{a {b 2}} {
        lappend a [expr {($b == 9 ? ($b <= 2.0) : +$f)}]
        set f [expr {$a - -1}]
      }} [expr {-2147483649}]]
      set rc [catch {
        eval "set f $c"
      } m]; puts "c5 $rc $m"; if {$rc == 1} {puts "c5ec $::errorCode"; puts "c5ei [lindex [split $::errorInfo \n] 0]"}
      incr e $c
      set rc [catch {
        set c [incr e -3]
        incr a -2
      } m]; puts "c6 $rc $m"; if {$rc == 1} {puts "c6ec $::errorCode"; puts "c6ei [lindex [split $::errorInfo \n] 0]"}
    }
  rename dict {}; rename _dict_s dict
}
set rc [catch {p0 [llength $d] [expr {(17 | ($e % 9223372036854775807))}] $b} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 $b} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 $c} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 { 12 } -2 4294967296 1e3} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 2147483648 4611686018427387904 4294967296} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 $c} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 9223372036854775807} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 -5 $f -19 0x10} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 30
#   mem: 307544
#   output:
#   r0 1 can't read "e": no such variable
#   rec TCL LOOKUP VARNAME e
#   rei can't read "e": no such variable
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 29
#   mem: 294776
#   output:
#   r0 1 can't read "e": no such variable
#   rec TCL LOOKUP VARNAME e
#   rei can't read "e": no such variable
#   
