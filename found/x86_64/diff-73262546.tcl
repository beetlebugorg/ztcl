# jit-fuzz: seed 73262546, mode jit-t0, compute limit 2000000, memory limit 167012, stress 0, first failed allocation 2
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a no; set b -16; set c -5; set d 12; set f -0; 
proc p0 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d 9223372036854775807; set e -9; set f 2147483648; 
  if {$a == -9223372036854775808} {
    puts [expr {(int((11 ne $c)) - (($f % $a) ne ($c ne $c)))}]
    set e [expr {$c + 9223372036854775807}]
  } else {
    global g0 g1; incr g0; set d $g1
  }
  for {set i1 0} {$i1 < 15} {incr i1} {
    if {$i1 == -1} {
      switch -exact -- $i1 {
        4611686018427387904 {
          set d 7
          dict incr b k2
        }
        -9223372036854775807 {
          set e [expr {9223372036854775806}]
        }
        2147483648 {
          set e $i1
          set a [expr {((($a % $e) && (-4 - $i1)) % $b)}]
        }
        default {
          incr d 2
        }
      }
      global g0 g1; incr g0; set e $g1
      puts [expr {3037000500}]
    } else {
      for {set i2 5} {$i2 > 0} {incr i2 -1} {
        set f [llength $c]
        set a [list $d]
        if {$f == 17} {return [expr {(~3037000500 ne (1 - 4611686018427387904))}]}
      }
    }
  }
  incr c $f
  set d [expr {$c / 7}]
  foreach {d} $e {
    foreach {a f} $a {
      for {set i3 0} {$i3 < 4} {incr i3} {
        set d [llength $c]
        continue
      }
      set b [llength $e]
      set rc [catch {
        set c [incr d -10]
        incr b
        dict set dd {k 3} {}
      } m]; puts "c4 $rc $m"; if {$rc == 1} {puts "c4ec $::errorCode"; puts "c4ei [lindex [split $::errorInfo \n] 0]"}
      for {set i5 0} {$i5 < 6} {incr i5} {
        puts [expr {sqrt((1e300 * 9223372036854775808))}]
        incr c -7
        append s $f [list 2 {1 2 3}] 9223372036854775808
      }
    }
    switch $c {
      {a {b c}} {
        incr f $e
      }
      2 {
        set a [list]
        set a [list]
      }
    }
    foreach {a c} {1e3} {
      incr c 4294967295
      set a 1.5
    }
    lappend c -8
  }
  if {$e == $b} {
    if {$f == 3037000500} {return -code 1 one}
    set b [dict exists $a {k 3}]
  } elseif {$c >= $f} {
    set f [lassign $a c e d]
  }
  set e $a
  return [list $l $s $d]
}
proc p1 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d 2; set e -9223372036854775809; 
  set b [lindex $c 0]
  set e $a
  lset b 15 $c
  return [list $l $s [list 20 0b101]]
}
proc p2 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e 0; set f 10; 
  incr e -18
  if {$c == $c} {error {two words}}
  return [list $l $s $f]
}
proc p3 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d 9223372036854775806; set f -2147483648; 
  puts [expr {$b}]
  dict set a k2 $f
  set c [append c true]
  switch $a {
    { 12 } {
      set p [expr {2}]
    }
    default {
      dict set dd k0 $d
      if {$e <= -2} {
        set b [yield $e]
      } else {
        if {$a != $d} {return -code error bad}
      }
    }
  }
  unset f
}
proc p4 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d -20; set e 2147483648; set f -2147483649; 
  dict incr dd k2
  set c [dict size $dd]
  set p [expr {abs(((4294967295 - $f) - ($c >= $b ? $d : $d)))}]
  set c [p1 $e 6 1.5]
  try {
    set rc [catch {
      if {$c >= -18} {
        if {$c <= $f} {return -code error -errorcode {MY CODE} coded}
      }
      lset b 1 [llength $b]
    } m]; puts "c6 $rc $m"; if {$rc == 1} {puts "c6ec $::errorCode"; puts "c6ei [lindex [split $::errorInfo \n] 0]"}
    puts [list $f $p]
  } on error {m o} {puts "t7e $m [dict get $o -errorcode]"} on 3 {} {puts t7b} on 4 {} {puts t7c}
  incr c -9223372036854775808
  puts [expr {$c}]
  set c $a
  lappend c [list {1 2 3} { 12 }] 9223372036854775808
  return [list $l $s $a]
}
proc p5 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d 1; set e 9223372036854775806; set f 9223372036854775807; 
  set b $d
  lappend c [llength $a]
  set f [list {} 4294967295]
  set q [expr {((0 eq ("a b" >= $b)) ** 1)}]
  rename incr _incr_s; proc incr args {tailcall _incr_s {*}$args}
    set b -9
    uplevel 1 [list set g1 $c]
  rename incr {}; rename _incr_s incr
  return [list $l $s 2.0]
}
set rc [catch {
    set q [expr {$d}]
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    trace add variable e read {apply {{n1 n2 op} {upvar 1 $n1 x; set x 1000}}}
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 [expr {1e300}] $d [expr {(($b eq $a) ^ min($f, 9223372036854775808))}]} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 0.1 $f -20} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 [list -9223372036854775807 1e308] [expr {(-15 + ($d + 1))}] $f $c} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 2147483648 [llength $c] $a} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 $b $a [llength $d]} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p5 3.0e2 $a [expr {9223372036854775806}]} m]; puts "r5 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 true abc [expr {2}]} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 -9223372036854775808 $c $c} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 0b101 [llength $b] $b 4294967295} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 9223372036854775806 {a {b c}} $c} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 {1 2 3} $b $d} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p5 $b {1 2 3} 4294967296} m]; puts "r5 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 34
#   mem: 324632
#   output:
#   top 0 12
#   top 0 
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 34
#   mem: 320336
#   output:
#   top 0 12
#   top 0 
#   
