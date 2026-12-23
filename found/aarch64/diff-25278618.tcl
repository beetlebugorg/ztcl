# jit-fuzz: seed 25278618, mode tier2-entry, compute limit 2000000, memory limit 186437, stress 0, first failed allocation 2
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a -2147483648; set b 11; set c 2147483648; set d -1; set e -1; 
proc p0 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c 15; set d 20; set e -9223372036854775809; set f -9223372036854775808; 
  set q [expr {($b | $e)}]
  set b [yield $a]
  switch -exact -- $e {
    2147483647 {
      set e [expr {$a - $b}]
    }
    {x y z w} {
      set f [incr a -8]
    }
  }
  unset f
  puts [list $b $p]
  lappend c [list 1e308 -0.0]
  set f [string index $b $e]
  switch -exact -- $a {
    15 {
      foreach {b a} $d {
        incr f
      }
    }
    007 {
      lappend l $e
    }
    default {
      set q [expr {$e}]
    }
  }
  switch -exact -- $a {
    -6 {
      set d [expr {$b | $c}]
      if {(($e <= $f) << 43)} {
        set f $c
        set p [expr {((-0.0 || $d) != (("a b" << 14) == -$a))}]
      } elseif {$c != $f} {
        incr c
        incr e $e
      }
    }
    {a b} {
      switch $f {
        7 {
          incr c 9223372036854775808
          puts [expr {($c + abs(($a >= $d ? $b : 3.0e2)))}]
        }
        -1 {
          if {$b == $f} {error x {custom info} {A B C}}
          if {$e != 15} {return -code return up}
        }
      }
      incr a $b
    }
    3.0e2 {
      set e [expr {$f + $d}]
      for {set i1 11} {$i1 > 0} {incr i1 -1} {
        puts [list $d $dd]
        set b {1 2 3}
      }
    }
    default {
      set a $c
      lassign $a a b c
    }
  }
  return [list $l $s 14]
}
proc p1 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e 9223372036854775808; set f 9223372036854775807; 
  if {$f < 4294967296} {return -19}
  switch -exact -- $b {
    -12 {
      set rc [catch {
        puts [expr {-0.0}]
        set d [incr d -1]
        incr c 14
      } m]; puts "c2 $rc $m"; if {$rc == 1} {puts "c2ec $::errorCode"; puts "c2ei [lindex [split $::errorInfo \n] 0]"}
    }
    default {
      dict set dd {k 3} -9223372036854775807
    }
  }
  set d $b
  set d true
  set b [list $d 1e308]
  set d [incr e -2]
  return [list $l $s 2147483648]
}
proc p2 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a -12; set b 2; set d 1; set e 9223372036854775806; set f 9223372036854775806; 
  uplevel 1 {set g0 [expr {$g0 + 1}]}
  set q [expr {$e}]
  set b -0.0
  set w3 0; while {$w3 < 32} {incr w3; {
    set a [list]
  }}
  set f [lindex $d $c]
  lassign $l f e a
  if {($c % ($f - 0))} {return -code error bad}
}
proc p3 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a -1; set b 2147483648; set c 2147483647; set d 0b101; set e 9223372036854775808; set f 007; 
  set rc [catch {
    dict set dd {k 3} $a
    trace add variable c read {apply {{n1 n2 op} {upvar 1 $n1 x; set x 1000}}}
  } m]; puts "c4 $rc $m"; if {$rc == 1} {puts "c4ec $::errorCode"; puts "c4ei [lindex [split $::errorInfo \n] 0]"}
  set b [expr {$f <= $b}]
  uplevel 1 [list set g1 $f]
  append a $c $b $g0
  return [list $l $s {}]
}
set rc [catch {
    lappend b 2 1e3
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 [expr {(2147483647 >= ("true" - $c))}] -0} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 [expr {($b <= -2147483649 ? (4294967295 ne 4294967296) : ($c || $d))}] $d [expr {max(9223372036854775807, ($e >= $d ? $f : "0x10"))}]} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 [expr {(($c || $b) eq int($a))}] 9} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 $f -9223372036854775809 15} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 105
#   mem: 362867
#   output:
#   top 0 11 2 1e3
#   r0 1 can't use non-numeric string as operand of "-"
#   rec ARITH DOMAIN {non-numeric string}
#   rei can't use non-numeric string as operand of "-"
#   r1 1 can't read "f": no such variable
#   rec TCL LOOKUP VARNAME f
#   rei can't read "f": no such variable
#   r2 1 invalid command name "
#       set a [list]
#     "
#   rec TCL LOOKUP COMMAND {
#       set a [list]
#     }
#   rei invalid command name "
#   c4 0 
#   r3 1 can't read "g0": no such variable
#   rec TCL READ VARNAME
#   rei can't read "g0": no such variable
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 105
#   mem: 362835
#   output:
#   top 0 11 2 1e3
#   r0 1 can't use non-numeric string as operand of "-"
#   rec ARITH DOMAIN {non-numeric string}
#   rei can't use non-numeric string as operand of "-"
#   r1 1 can't read "f": no such variable
#   rec TCL LOOKUP VARNAME f
#   rei can't read "f": no such variable
#   r2 1 invalid command name "
#       set a [list]
#     "
#   rec TCL LOOKUP COMMAND {
#       set a [list]
#     }
#   rei invalid command name "
#   c4 0 
#   r3 1 can't read "g0": no such variable
#   rec TCL READ VARNAME
#   rei can't read "g0": no such variable
#   
