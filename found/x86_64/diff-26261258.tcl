# jit-fuzz: seed 26261258, mode jit-t0, compute limit 2000000, memory limit 170517, stress 0, first failed allocation 7
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a {}; set b 2147483647; set c 7; set d abc; set e 4294967296; set f 0; 
proc p0 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c 6; set d 007; set e -2147483648; set f -9223372036854775807; 
  set d [lindex $d -2147483648]
  set l [list 1e3 abc]
  set a [dict size $a]
  set b [dict exists $a k1]
  switch -exact -- $c {
    2.0 {
      set d -1e-5
      upvar #0 g1 u; set c [info exists u]
    }
    default {
      upvar 1 g1 u; set a [info exists u]
    }
  }
  incr f $c
  set a 1
  append s $d [expr {((3037000500 / $a) & (0 > $f))}] $f
  set c [string length $e]
}
proc p1 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b 6; set c -15; set d 9223372036854775806; set e -2147483648; set f 2; 
  switch $e {
    {a b} {
      set c [apply {{a {b 2}} {
        set f [incr b 2147483648]
        append s [expr {(($e & -5) <= $d)}] 007
      }} $a]
      try {
        incr d $b
        set f [dict get $dd k2]
        incr b $f
      } on error {m o} {puts "t1e $m [dict get $o -errorcode]"} on 3 {} {puts t1b} on 4 {} {puts t1c}
    }
    default {
      set f 9223372036854775806
      set q [expr {($a << 16)}]
    }
  }
  switch -exact -- $f {
    { 12 } {
      set b [list [expr {(max($a, $a) >= ~$c)}] 007 -9 $c]
    }
    9223372036854775808 {
      lappend c [list 2147483647 -20] abc
      set e [expr {$f eq $d}]
    }
    -3 {
      set b [dict exists $dd k2]
      for {set i2 0} {$i2 < 26} {incr i2} {
        set c [llength $l]
        lappend l [expr {!$f}] $i2
      }
    }
  }
  puts [list $f $p]
  dict incr b {k 3} 20
  set w3 0; while {$w3 < 40} {incr w3; {
    set c [dict size $dd]
  }}
  if {$a > $c} {
    lappend l $a [list {1 2 3} 1.5]
  } else {
    eval {incr a}
  }
  for {set i4 0} {$i4 < 10} {incr i4} {
    set d [dict exists $dd {k 3}]
    set e [dict size $dd]
    dict set a k1 1e308
    lassign $a b c
  }
}
proc p2 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b 1; set e -2147483648; 
  set p [expr {$e}]
  set rc [catch {
    set e $f
    unset -nocomplain e
    rename list _list_s; proc list args {tailcall _list_s {*}$args}
      dict set dd {k 3} -3
      lappend l 4294967295
    rename list {}; rename _list_s list
  } m]; puts "c5 $rc $m"; if {$rc == 1} {puts "c5ec $::errorCode"; puts "c5ei [lindex [split $::errorInfo \n] 0]"}
  set b [dict exists $dd k1]
  set a [dict exists $dd k2]
  trace add variable b read {apply {{n1 n2 op} {upvar 1 $n1 x; set x 1000}}}
  return [list $l $s 1e308]
}
set rc [catch {
    lset a -2147483649 $g0
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    set d [string index $a end+1]
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    set d $b
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 $a} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 $c} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 0b101} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 9223372036854775806} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 $b} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 $c} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"
p0 $e

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 69
#   mem: 331511
#   output:
#   top 1 list index out of range
#   topec TCL OPERATION LSET BADINDEX
#   topei list index out of range
#   top 0 
#   top 0 2147483647
#   r0 0 11
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 68
#   mem: 327247
#   output:
#   top 1 list index out of range
#   topec TCL OPERATION LSET BADINDEX
#   topei list index out of range
#   top 0 
#   top 0 2147483647
#   r0 0 11
#   
