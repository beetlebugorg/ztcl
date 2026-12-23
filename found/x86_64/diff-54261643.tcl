# jit-fuzz: seed 54261643, mode jit-default, compute limit 2000000, memory limit 190904, stress 0, first failed allocation 10
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a -2147483649; set b -16; set c 10; set d 1; set e -2; 
proc p0 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e -2147483649; 
  if {$c == 3037000500} {
    set p [expr {($d ^ ($a - ($d >= $b)))}]
    set d [append c $d [llength $d]]
  }
  if {$b != 20} {return { 12 }}
}
proc p1 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e -1; set f {1 2 3}; 
  set e [expr {$f ^ $c}]
  puts [expr {($a >= ((-17 << 61) && ($b - $a)))}]
  append a $d [list true {x y z w}]
  set f [dict get $a k2]
  set a $f
  lset l $f $c
  foreach {e} $b {
    upvar 1 a u; set e [info exists u]
    for {set i1 0} {$i1 < 2} {incr i1} {
      puts [list $d $l]
    }
    set l [list $c 0b101]
    set a [string index $e 1]
  }
  if {($b ** 0)} {
    set c [append s $e]
    set c [p0 $b [expr {(1e308 == $d)}] 1e3 [list 0 abc]]
  } else {
    for {set i2 4} {$i2 > 0} {incr i2 -1} {
      dict set a k2 -1
      set f [dict get $dd k0]
    }
  }
}
proc p2 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c 007; set d -2; set f -1; 
  set b [llength $a]
  set e [list { 12 } -6]
  set a [lindex $b -9223372036854775808]
  dict set dd k0 $a
  set d $f
  set p [expr {(($c * ($e == 3037000500)) << 43)}]
  if {$c == $a} {return $c}
  if {$f != $b} {
    if {$f != -1} {
      set a [lassign $b d b a]
    } elseif {$c == -9223372036854775809} {
      puts "v $f"
      if {($a == 0 ? $f : !$f)} {return -code continue}
    }
    if {$f < $b} {return 2}
  } else {
    puts [list $f $l]
    set b [dict size $dd]
  }
  set b -9223372036854775808
  return [list $l $s $c]
}
set rc [catch {
    foreach {a} $f {
      set c [expr {12}]
      lappend c [llength $b]
    }
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    incr f
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 $c -4 $d 007} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 $a $c -1 [list {a {b c}} abc]} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 [expr {((19 - -9223372036854775809) & ("0x10" | $c))}] [list {a b} -20]} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 [llength $e] $b 9223372036854775808 [list {1 2 3} 1.5]} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 [expr {max(($f ^ $b), $b)}] $e $a [expr {(($e | "007") eq int($e))}]} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 -4 [llength $b]} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 70
#   mem: 371277
#   output:
#   top 1 can't read "f": no such variable
#   topec TCL LOOKUP VARNAME f
#   topei can't read "f": no such variable
#   top 0 1
#   r0 0  12 
#   r1 1 can't use non-numeric string as operand of "^"
#   rec ARITH DOMAIN {non-numeric string}
#   rei can't use non-numeric string as operand of "^"
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 81
#   mem: 378104
#   output:
#   top 1 can't read "f": no such variable
#   topec TCL LOOKUP VARNAME f
#   topei can't read "f": no such variable
#   top 0 1
#   r0 0  12 
#   r1 1 can't use non-numeric string as operand of "^"
#   rec ARITH DOMAIN {non-numeric string}
#   rei can't use non-numeric string as operand of "^"
#   
