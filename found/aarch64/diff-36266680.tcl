# jit-fuzz: seed 36266680, mode jit-default, compute limit 2000000, memory limit 159808, stress 0, first failed allocation 22
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a -1e-5; set b -15; set c no; set d 19; set e -2; 
proc p0 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c 4294967295; set d 0; set f 1e300; 
  if {$e > $d} {
    eval [list set c 2147483647]
    set c [string length $e]
  } elseif {$c >= 0} {
    set e [expr {$d}]
  }
  if {$e != $e} {
    set b [lindex $l 0]
    trace add variable f write {apply {{n1 n2 op} {incr ::tc}}}
    set e [lindex $d $b]
  }
  rename string _string_s; proc string args {tailcall _string_s {*}$args}
    set rc [catch {
      puts [expr {$a}]
    } m]; puts "c1 $rc $m"; if {$rc == 1} {puts "c1ec $::errorCode"; puts "c1ei [lindex [split $::errorInfo \n] 0]"}
    if {$b <= 2} {return [expr {(($a != $a) ne ($c && $b))}]}
    set c [yield $d]
  rename string {}; rename _string_s string
  incr e 3037000500
  if {$f < $d} {
    set e $d
    set c [list]
  }
  unset c
  unset c
  set a 0x10
  foreach {a e e} $b {
    global g0 g1; incr g0; set c $g1
    if {($a | $c)} {error msg {} {MY ERR}}
    set f [list 1 abc]
    for {set i2 0} {$i2 < 3} {incr i2} {
      switch -exact -- $i2 {
        {} {
          set p [expr {4611686018427387904}]
          if {$i2} {return -code ok fine}
        }
        2147483648 {
          if {((1 - "a b") ** 0)} break
        }
        -0.0 {
          if {$a <= -9223372036854775809} {return [list 6 3.0e2]}
        }
        default {
          puts "v $d"
        }
      }
      foreach {d d} {3037000500} {
        set f [incr c 13]
        set b [incr d 2147483648]
      }
      eval "set b $a"
      dict incr dd k0
    }
  }
  return [list $l $s 20]
}
proc p1 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a 10; set b 1; set c 1; set d 1; set f 0.1; 
  try {
    set a [lindex $l $a]
    foreach {b e c} $a {
      set rc [catch {
        set e [expr {$f & -2147483649}]
      } m]; puts "c3 $rc $m"; if {$rc == 1} {puts "c3ec $::errorCode"; puts "c3ei [lindex [split $::errorInfo \n] 0]"}
      set d [expr {$e <= 4294967295}]
      set a [expr {$d == 0}]
    }
  } on error {m o} {puts "t4e $m [dict get $o -errorcode]"} on 3 {} {puts t4b} on 4 {} {puts t4c}
  for {set i5 0} {$i5 < 45} {incr i5} {
    puts [list $a $s]
    switch $e {
      {x y z w} {
        incr a -9223372036854775807
      }
      default {
        set b [lindex $c end-1]
      }
    }
    set f [incr a 10]
    set d [expr {$b >= $f}]
  }
  return [list $l $s no]
}
set rc [catch {p0 [expr {-~3}] [expr {(+$a + ($a >= 1.5))}]} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 [expr {(($a / 1) + 2147483648)}] $c} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 18
#   mem: 282488
#   output:
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 18
#   mem: 307544
#   output:
#   
