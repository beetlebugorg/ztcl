# jit-fuzz: seed 21267894, mode jit-t0, compute limit 2000000, memory limit 169392, stress 0, first failed allocation 4
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a -9223372036854775809; set b -14; set c 12; set e -2; set f 9223372036854775807; 
proc p0 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e 2147483647; 
  set d [lassign $a d c a]
  set f [expr {($d + $c)}]
  dict incr dd k2
  set d [apply {{a {b 2}} {
    lassign $b b a e
  }} 0x10]
}
proc p1 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a 9223372036854775807; set c 0x10; set d 1; set e 0; set f -14; 
  set b [string length $e]
  dict set dd {k 3} $f
  set c [dict get $dd {k 3}]
  if {$b >= $d} {
    global g0 g1; incr g0; set a $g1
  } else {
    set w1 0; while {$w1 < 3} {incr w1; {
      set e [dict exists $dd {k 3}]
      set w2 0; while {$w2 < 0} {incr w2; {
        incr e
        incr e
      }}
      set a [lset l 9223372036854775808 2]
    }}
    set c [lset l 1 abc]
  }
  incr a
  set b [dict size $dd]
  for {set i3 0} {$i3 < 28} {incr i3} {
    if {$i3 == $e} continue
    incr e $b
    for {set i4 0} {$i4 < 0} {incr i4} {
      if {$i4 >= $b} continue
      set d [expr {min($e, $b)}]
    }
  }
  return [list $l $s $b]
}
proc p2 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a 2; set b -1; set c -13; set d 2147483648; set e 9223372036854775806; set f 4294967295; 
  trace add variable d unset {apply {{n1 n2 op} {incr ::tc 100}}}
  set a [p0 $e [llength $c] { 12 } +5]
  switch -exact -- $f {
    1.5 {
      if {$c > $c} {error msg {} {MY ERR}}
      set a [p1]
    }
    default {
      switch $e {
        0.1 {
          dict set dd k0 $b
        }
        default {
          puts [expr {(max(-19, 7) & ($e != int("")))}]
          set a -9223372036854775807
        }
      }
      unset e
    }
  }
  set f [p0 $a -2 [list -9223372036854775808 3.0e2] $c]
  incr b 4294967295
}
proc p3 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b 13; set c { 12 }; set d -2147483648; set e 7; set f 4294967296; 
  if {$d >= $c} {
    incr b $f
    set a [expr {$a}]
  } elseif {$b == $d} {
    set d [lassign $l a d]
    set c $d
  }
  try {
    dict set dd {k 3} 12
    set b [expr {$d <= 9223372036854775808}]
    unset d
  } on error {m o} {puts "t5e $m [dict get $o -errorcode]"} on 3 {} {puts t5b} on 4 {} {puts t5c}
  append a $f $c
  set c [lindex $d 19]
  set b [apply {{a {b 2}} {
    lassign $a a b
    set a [apply {{a {b 2}} {
      eval [list set c $g0]
    }} [list 0 no]]
    set c $a
  }} $e]
  incr e $b
  set rc [catch {
    set f [lassign $l d c d]
  } m]; puts "c6 $rc $m"; if {$rc == 1} {puts "c6ec $::errorCode"; puts "c6ei [lindex [split $::errorInfo \n] 0]"}
  return [list $l $s [llength $a]]
}
proc p4 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set f abc; 
  foreach {f} {9223372036854775808 -18 -0.0 -11 -9223372036854775809 abc abc {1 2 3} 7 7 -9223372036854775809 -9223372036854775808 -2147483648} {
    if {(1 % $a)} continue
    eval [list set d 7]
    set rc [catch {
      if {$e != $b} {
        if {$f > $a} break
        uplevel 1 {set g0 [expr {$g0 + 1}]}
      } elseif {((-9223372036854775808 ** 2) + -7)} {
        incr e $e
        global g0 g1; incr g0; set d $g1
      }
      set b [yield $c]
      unset -nocomplain e
    } m]; puts "c7 $rc $m"; if {$rc == 1} {puts "c7ec $::errorCode"; puts "c7ei [lindex [split $::errorInfo \n] 0]"}
    set e [dict get $dd k1]
  }
  set e [string length $e]
  dict set dd k0 $a
  rename p0 p0_r; set e [info commands p0*]; rename p0_r p0
  set f [expr {$d}]
  lappend l [expr {($e <= $f)}]
  return [list $l $s abc]
}
set rc [catch {
    append s $f 2
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    dict set dd {k 3} $b
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 {a b} [llength $f] $f {a b}} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 [expr {($e || ($d == $a))}]} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 $a 1 $f $c} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 [list 1 4294967296] -1 {a {b c}} [llength $b]} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 [llength $c]} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 $f 007 {a b} {x y z w}} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 48
#   mem: 325638
#   output:
#   top 0 92233720368547758072
#   top 0 k0 1 {k 3} -14
#   r0 1 can't use empty string as operand of "+"
#   rec ARITH DOMAIN {empty string}
#   rei can't use empty string as operand of "+"
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 74
#   mem: 337218
#   output:
#   top 0 92233720368547758072
#   top 0 k0 1 {k 3} -14
#   r0 1 can't use empty string as operand of "+"
#   rec ARITH DOMAIN {empty string}
#   rei can't use empty string as operand of "+"
#   r1 1 expected integer but got "x"
#   rec TCL VALUE INTEGER
#   rei expected integer but got "x"
#   
