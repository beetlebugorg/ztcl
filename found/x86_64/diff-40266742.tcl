# jit-fuzz: seed 40266742, mode jit-default, compute limit 2000000, memory limit 143842, stress 0, first failed allocation 25
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a -9223372036854775809; set c 3.0e2; set e -19; set f 7; 
proc p0 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d 0b101; set f 4294967296; 
  rename expr _expr_s; proc expr args {tailcall _expr_s {*}$args}
    set d [llength $b]
    set d [expr {($e && ($b & -1e-5))}]
  rename expr {}; rename _expr_s expr
  try {
    set w1 0; while {$w1 < 50} {incr w1; {
      lset b $c $c
      puts [expr {($w1 == $w1)}]
      set d [expr {(($a && abs($e)) ne $c)}]
    }}
  } on error {m o} {puts "t2e $m [dict get $o -errorcode]"} on 3 {} {puts t2b} on 4 {} {puts t2c}
  set c [llength $d]
  set b [expr {$f % 2147483647}]
  set e [string length $b]
  set a [expr {$b ^ $b}]
  if {$f >= 11} {
    incr d
    set d [expr {($e <= $f)}]
    for {set i3 0} {$i3 < 39} {incr i3} {
      puts [expr {((~$c <= ([string length $c] > 1 ? $f : $a)) >= ($i3 ? (4294967296 ** 2) : $e))}]
      if {($b % ($d + $a))} {
        set c [expr {$i3 eq 2}]
        set e {}
        puts "v $e"
      } else {
        set e [incr a 1]
      }
      upvar 1 l u; set c [info exists u]
    }
  }
  if {$f < $b} {
    for {set i4 0} {$i4 < 15} {incr i4} {
      lappend a $i4
      if {[string length $d] > 0} {return -code return up}
      set b [list no $a {x y z w}]
      if {$i4 <= $b} continue
    }
  } else {
    set a [dict exists $a k1]
  }
  set q [expr {(((-2 != 20) - (3.0e2 && -1e-5)) - ($e ne (-9223372036854775808 > $a)))}]
  return [list $l $s 2.0]
}
proc p1 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d 1; set e -9223372036854775808; set f no; 
  puts "v $f"
  puts [expr {(($e >= (2 * -1e-5)) - bool(($b * $b)))}]
  append s 0x10 $e
  dict incr b {k 3}
  set e [yield $e]
  incr b $e
  eval {incr f}
  return [list $l $s [expr {($e != ($e != $c ? $e : 2147483648))}]]
}
set rc [catch {
    if {(+7 % -0.0)} {
      set c [dict get $a k2]
      try {
        set d [dict size $a]
      } on error {m o} {puts "t5e $m [dict get $o -errorcode]"} on 3 {} {puts t5b} on 4 {} {puts t5c} finally {puts t5f}
      switch $d {
        { 12 } {
          set c [incr b 4294967296]
          incr a $e
        }
        1e3 {
          set a [string length $c]
        }
        19 {
          set p [expr {$a}]
          set b [dict exists $dd k2]
        }
        default {
          puts "v $e"
          puts [expr {(double(!$f) ^ -9223372036854775809)}]
        }
      }
    } elseif {((2147483647 || $f) >= (-0.0 ^ 9223372036854775806))} {
      incr a
      set d [expr {$c - $e}]
    }
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 [list 9223372036854775807 -9] +5 $a} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 $d -9223372036854775809 2.0} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 $f 0x10 $c} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 2 0 $c} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 25
#   mem: 282968
#   output:
#   top 1 can't use floating-point value as operand of "%"
#   topec ARITH DOMAIN {floating-point value}
#   topei can't use floating-point value as operand of "%"
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 25
#   mem: 278392
#   output:
#   top 1 can't use floating-point value as operand of "%"
#   topec ARITH DOMAIN {floating-point value}
#   topei can't use floating-point value as operand of "%"
#   
