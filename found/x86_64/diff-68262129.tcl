# jit-fuzz: seed 68262129, mode jit-t0, compute limit 2000000, memory limit 168405, stress 0, first failed allocation 35
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set b -2147483648; set c 9223372036854775806; set d -18; set e 9223372036854775808; set f -1; 
proc p0 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a 9223372036854775808; set c 3037000500; set d -8; set e 1e3; set f 2147483648; 
  set a [expr {-((" 12 " - 4294967295) == ($e != 4294967296))}]
  switch -exact -- $d {
    1e300 {
      if {$c == -2} {
        lappend c 2
      } elseif {$c == $c} {
        lappend b 0
      }
      global g0 g1; incr g0; set c $g1
    }
    -2147483648 {
      set c [lset l $b $b]
    }
    {a b} {
      if {$d <= $a} {
        incr e $d
        incr c $d
      } elseif {[string length $f] > 2} {
        if {$c <= $b} {return -code error -errorcode {MY CODE} coded}
        set e [list -2147483649 no]
      } else {
        puts "v $b"
        set b [expr {((4611686018427387904 > (2.0 != 0)) & (($d && $f) < ($e == $c)))}]
      }
      lappend l [expr {((-1e-5 + -2147483649) eq ($a ne $d))}]
    }
  }
  if {$d <= 0} {
    set p [expr {int((max($c, 9223372036854775806) * ($f > $a)))}]
    append s $f $a {x y z w}
  }
  set rc [catch {
    dict set dd k1 $a
    set d [llength $a]
  } m]; puts "c1 $rc $m"; if {$rc == 1} {puts "c1ec $::errorCode"; puts "c1ei [lindex [split $::errorInfo \n] 0]"}
  set b 1
  set f [expr {(+sqrt(1) > (-$d <= min($c, $d)))}]
  foreach {c d} {-9223372036854775808 -1 1 0 true -1 1.5 -5 {a {b c}} no -2147483648 -1 -2147483648 -20 -9223372036854775808 4294967296 -9223372036854775808} {
    set p [expr {double((4294967296 ? (-7 * $a) : (4294967295 <= $c)))}]
  }
  set c [list]
}
set rc [catch {
    for {set i2 24} {$i2 > 0} {incr i2 -1} {
      if {$d >= $f} {
        global g0 g1; incr g0; set b $g1
        set e [string index $f $i2]
        set b [dict get $a k2]
      } else {
        set b [incr c -18]
        global g0 g1; incr g0; set d $g1
      }
      set b $d
      set c [apply {{a {b 2}} {
        incr b 2147483648
        set b [lassign $a c f]
      }} [expr {"10"}]]
    }
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    append c [expr {$b}]
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"
p0

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 55
#   mem: 321540
#   output:
#   top 1 can't read "a": no such variable
#   topec TCL LOOKUP VARNAME a
#   topei can't read "a": no such variable
#   top 0 x
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 56
#   mem: 325804
#   output:
#   top 1 can't read "a": no such variable
#   topec TCL LOOKUP VARNAME a
#   topei can't read "a": no such variable
#   top 0 x
#   
