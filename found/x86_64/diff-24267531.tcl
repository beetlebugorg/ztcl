# jit-fuzz: seed 24267531, mode jit-t0, compute limit 2000000, memory limit 184700, stress 0, first failed allocation 27
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a 9223372036854775808; set b -2; set c -0.0; set e 2147483647; set f 0; 
proc p0 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e -2; set f -2147483648; 
  upvar 1 g0 u; set a [info exists u]
  if {($a <= $d ? (-2147483648 | $c) : $c)} {return -code break}
  set b $c
  set b [dict exists $a k1]
  if {(($b < $b) % (7 != $b))} {
    for {set i1 0} {$i1 < 9} {incr i1} {
      if {($a >= $c ? -9223372036854775808 : ($d - $a))} {error msg {} {MY ERR}}
      if {[string length $c] > 0} {
        set b [incr f -2147483649]
        dict set a {k 3} $e
        set p [expr {((+-2147483649 ** 0) ne ($i1 ** 0))}]
      } elseif {[string length $a] > 1} {
        set d [expr {3037000500}]
      }
      set d [string index $d $e]
      puts "v $b"
    }
  } else {
    set e [lassign $a f a d]
  }
  lset l 3037000500 no
  puts [list $a $dd]
  set w2 0; while {$w2 < 37} {incr w2; {
    set c [llength $d]
    set a [expr {$a == $e}]
  }}
  set e [expr {$e || 9223372036854775806}]
  return [list $l $s [list 007 19]]
}
proc p1 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e -2147483648; set f 7; 
  switch $d {
    +5 {
      switch -exact -- $c {
        2147483647 {
          set e [expr {(min($a, ($c == $d ? $e : $b)) ne (bool($b) < (-0.0 == $e)))}]
        }
      }
      set d [string length $b]
    }
    default {
      set q [expr {2}]
      dict incr dd k0
    }
  }
  try {
    puts "v $a"
  } on error {m o} {puts "t3e $m [dict get $o -errorcode]"} on 3 {} {puts t3b} on 4 {} {puts t3c}
  if {$d > $f} {
    set p [expr {(~$c ** 3)}]
    set d $g0
  } elseif {$b != 9223372036854775806} {
    uplevel #0 {incr ::tc}
    dict set dd k1 1
  }
  set f 14
  foreach {a c} $c {
    set c [expr {$d < 15}]
    set c [p0 $d [list 1e308 16] {1 2 3} $a]
  }
  set e [dict get $dd k0]
  if {$e != $e} {return [expr {$e}]}
}
proc p2 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b 4294967295; set c 16; set d 4611686018427387904; set f 2147483647; 
  set d [string length $e]
  set e [dict get $a {k 3}]
  set q [expr {$c}]
  lappend l 1e3
  set b [expr {$a || $d}]
  set q [expr {($a == !("a b" * $e))}]
  for {set i4 0} {$i4 > 0} {incr i4 -1} {
    uplevel #0 {incr ::tc}
    incr e 3037000500
  }
  rename dict _dict_s; proc dict args {tailcall _dict_s {*}$args}
    foreach {f c} $a {
      trace add variable d unset {apply {{n1 n2 op} {incr ::tc 100}}}
      set c [incr d 3037000500]
      set e [expr {$e | 4294967296}]
      if {$b >= $b} {return -code error bad}
    }
  rename dict {}; rename _dict_s dict
  return [list $l $s $b]
}
proc p3 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e -9223372036854775807; 
  set a $e
  upvar 1 g0 u; set c [info exists u]
  set q [expr {+9223372036854775808}]
  for {set i5 0} {$i5 < 12} {incr i5} {
    lappend l [expr {$i5}]
    append c -14 $g0
    foreach {d d d} {0.1} {
      set e [yield $c]
      lset b -1 9223372036854775807
      set f [dict exists $a k2]
    }
    set a [expr {$g0}]
  }
  set c 0
  for {set i6 0} {$i6 < 47} {incr i6} {
    set rc [catch {
      lassign $a c b
      global g0 g1; incr g0; set d $g1
    } m]; puts "c7 $rc $m"; if {$rc == 1} {puts "c7ec $::errorCode"; puts "c7ei [lindex [split $::errorInfo \n] 0]"}
    puts [expr {""}]
    set c [incr a 2147483648]
    dict set dd {k 3} {a b}
  }
  eval {incr c}
  return [list $l $s $e]
}
proc p4 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e 2; set f 9223372036854775806; 
  set e [p1 [list 15 {a b}] $e 5 [list {} 2]]
  if {$b <= $e} {
    set e true
    set d [dict size $a]
  }
  foreach {d c e} {3.0e2 {x y z w} -2147483648 0b101 9223372036854775808 3 -1 -11 9223372036854775808 007 4294967295 -1 3037000500 3037000500 {a {b c}} abc 2 7 11 9223372036854775807} {
    eval {incr d}
    dict set dd k0 $c
    if {$d != $b} {
      puts "v $a"
      puts [expr {($f ** 1)}]
      set d [p1 $c $e $a $a]
    }
    switch $f {
      { 12 } {
        incr c
      }
      -1 {
        incr f 4294967295
      }
    }
  }
  uplevel #0 {incr ::tc}
  set q [expr {($e ^ $d)}]
  set q [expr {!(($e && $a) <= (15 & 4294967296))}]
  set d [expr {$d ^ $a}]
  dict set dd k1 [list 13 +5]
  incr e 9223372036854775808
}
set rc [catch {
    set q [expr {(($c <= $a ? 4294967296 : ($d * 20)) | !$b)}]
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    set p [expr {([string length $e] > 1 ? ++0.1 : ($f > -2147483649 ? ("10" % $c) : -9223372036854775807))}]
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 [list -15 -6] [expr {(($e >= -9223372036854775807) && $f)}] $a abc} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 -9223372036854775807 $c {a {b c}} $f} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 $a} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 [llength $c] 13 $e -10} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 $d [llength $f] [expr {"0x10"}] {a b}} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 0x10 $b $c 0b101} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 9223372036854775807 -0 2147483648 [list { 12 } -1]} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 $c} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 +5 $b 1 0.1} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 4611686018427387904 $c [list -5 1e3] 0x10} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 52
#   mem: 361808
#   output:
#   top 0 4294967296
#   top 0 0.1
#   r0 3 
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 52
#   mem: 349352
#   output:
#   top 0 4294967296
#   top 0 0.1
#   r0 3 
#   
