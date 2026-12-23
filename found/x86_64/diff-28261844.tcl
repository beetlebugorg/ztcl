# jit-fuzz: seed 28261844, mode jit-default, compute limit 2000000, memory limit 191148, stress 0, first failed allocation 4
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a 4611686018427387904; set b -9223372036854775809; set c 3; set d 1; set e -18; set f -11; 
proc p0 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a 4294967295; set c 7; set d -1; set e -9223372036854775809; set f 4294967296; 
  append s [llength $c]
  uplevel 1 [list set g1 $a]
  if {$f == $d} {error oops}
  set p [expr {-0.0}]
  set w1 0; while {$w1 < 21} {incr w1; {
    set b [lset l $b 1]
    incr d $c
    if {$f >= $a} continue
  }}
  puts [expr {bool($b)}]
  trace add variable f unset {apply {{n1 n2 op} {incr ::tc 100}}}
  puts "v $c"
}
proc p1 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d 3037000500; set f 1; 
  set d [expr {$b}]
  dict incr dd k2
  set f [incr f 2147483648]
  dict set dd k2 [list 007 9]
  uplevel 1 [list set g1 $f]
  rename list _list_s; proc list args {tailcall _list_s {*}$args}
    unset e
    set rc [catch {
      incr b
    } m]; puts "c2 $rc $m"; if {$rc == 1} {puts "c2ec $::errorCode"; puts "c2ei [lindex [split $::errorInfo \n] 0]"}
  rename list {}; rename _list_s list
}
proc p2 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e -9223372036854775809; set f 2147483648; 
  if {$f >= $a} {
    incr b $d
    puts "v $f"
  }
  dict set dd k2 $c
  dict set dd k2 -2147483649
  for {set i3 0} {$i3 < 2} {incr i3} {
    foreach {c} {} {
      switch -exact -- $e {
        -6 {
          if {$f > 1} break
        }
        4611686018427387904 {
          incr d
        }
        default {
          set f [dict size $dd]
        }
      }
      set rc [catch {
        set f [lset l -1 [expr {(($f eq 1e300) eq -1)}]]
      } m]; puts "c4 $rc $m"; if {$rc == 1} {puts "c4ec $::errorCode"; puts "c4ei [lindex [split $::errorInfo \n] 0]"}
    }
  }
  rename p0 p0_r; set d [info commands p0*]; rename p0_r p0
  switch $b {
    -19 {
      eval {incr e}
    }
    8 {
      set a $b
      set c [apply {{a {b 2}} {
        set f $e
        set e [append a $f [list no 007] $b]
        incr c $f
      }} 7]
    }
    {a {b c}} {
      set w5 0; while {$w5 < 28} {incr w5; {
        set d [incr a 14]
        uplevel #0 {incr ::tc}
      }}
    }
    default {
      incr c
    }
  }
  set c [list [llength $f]]
  append s +5 -9223372036854775807
}
proc p3 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d 11; set f -9223372036854775809; 
  set e [append c $f $d]
  set f [llength $c]
  return [list $l $s $e]
}
proc p4 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b 9; set d -9223372036854775808; set e 4294967295; set f 2147483647; 
  set b [p3 2147483648 $b [list -9223372036854775807 2147483647]]
  if {$d == $c} {
    lappend b abc
    foreach {a f} $f {
      if {$d} continue
      set p [expr {wide((($c + $d) + ($f * $c)))}]
    }
  }
  if {$c} {
    set c [list [list 2.0 2147483647]]
  } else {
    rename dict _dict_s; proc dict args {tailcall _dict_s {*}$args}
      append c $g0
      set a [incr a 4294967295]
      puts "v $a"
    rename dict {}; rename _dict_s dict
    foreach {a} {{ 12 } 2.0 0.1 4294967295 1e3 -2 true 0 -2147483649 9223372036854775807 -1e-5 2147483648 16 1e3 {a {b c}} -20 4294967295 4611686018427387904 -2 9223372036854775808 18 -1e-5} {
      if {$d >= $d} {return -code break}
      lset a -1 $e
      unset -nocomplain b
      set d [p2 [list abc { 12 }] 0x10 $b {a {b c}}]
    }
  }
  set l [list [expr {(($f || $f) & $b)}] [list -1e-5 -2] $b {1 2 3}]
  if {$a != 12} {
    set c [apply {{a {b 2}} {
      set e [lset l 0 $a]
      append c [expr {(!0.1 != $a)}] 0.1 $a
      upvar 1 l u; set c [info exists u]
    }} +5]
  }
  foreach {d b a} {12 -5} {
    dict incr b k1 9
    lappend b [list 2147483647 -1e-5]
    incr e $a
  }
  upvar 1 l u; set e [info exists u]
  return [list $l $s $e]
}
set rc [catch {
    switch $f {
      -2 {
        lset l 2 1e308
        if {$c < 9223372036854775808} {error {two words}}
      }
      default {
        incr e 2
        set c [incr c -7]
      }
    }
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    try {
      set a [list $b 3037000500 abc -1]
      set f [lassign $l e e]
      set c [expr {$e % $a}]
    } on error {m o} {puts "t6e $m [dict get $o -errorcode]"} on 3 {} {puts t6b} on 4 {} {puts t6c} finally {puts t6f}
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    set b [expr {$d != $a}]
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 [list +5 {a b}] [list 1 0x10] [llength $e]} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 $b [llength $d] $c 1e308} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 $a $f 6} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 15} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 $f [list -9223372036854775808 1e3] $e} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 $e true [list -1 9223372036854775806] 3.0e2} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 2147483647 -13 3037000500} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 $b} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 109
#   mem: 375589
#   output:
#   top 0 -4
#   t6e can't use non-numeric string as operand of "%" ARITH DOMAIN {non-numeric string}
#   t6f
#   top 0 
#   top 0 1
#   r0 1 invalid command name "
#       set b [lset l $b 1]
#       incr d $c
#       if {$f >= $a} continue
#     "
#   rec TCL LOOKUP COMMAND {
#       set b [lset l $b 1]
#       incr d $c
#       if {$f >= $a} continue
#     }
#   rei invalid command name "
#   r1 1 can't unset "e": no such variable
#   rec TCL UNSET VARNAME
#   rei can't unset "e": no such variable
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 109
#   mem: 371325
#   output:
#   top 0 -4
#   t6e can't use non-numeric string as operand of "%" ARITH DOMAIN {non-numeric string}
#   t6f
#   top 0 
#   top 0 1
#   r0 1 invalid command name "
#       set b [lset l $b 1]
#       incr d $c
#       if {$f >= $a} continue
#     "
#   rec TCL LOOKUP COMMAND {
#       set b [lset l $b 1]
#       incr d $c
#       if {$f >= $a} continue
#     }
#   rei invalid command name "
#   r1 1 can't unset "e": no such variable
#   rec TCL UNSET VARNAME
#   rei can't unset "e": no such variable
#   
