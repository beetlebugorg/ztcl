# jit-fuzz: seed 75261600, mode jit-t0, compute limit 2000000, memory limit 152741, stress 32, first failed allocation 37
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a 9223372036854775807; set b 1; set c -2147483648; set d 1; set e 9223372036854775806; set f -2147483648; 
proc p0 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b -2; set c 4294967296; set e 3037000500; set f { 12 }; 
  set rc [catch {
    set c $g0
    append c {1 2 3} 0.1
  } m]; puts "c1 $rc $m"; if {$rc == 1} {puts "c1ec $::errorCode"; puts "c1ei [lindex [split $::errorInfo \n] 0]"}
  if {abs(($d > $e ? 12 : $c))} {
    if {(double($f) | ($d - $f))} {return $f}
    set f [incr e 4611686018427387904]
  }
  set a [string length $a]
  incr f 9
  set f [llength $b]
  set d [expr {$d + 9223372036854775808}]
  return [list $l $s -19]
}
proc p1 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d 4294967295; set e {x y z w}; set f 0x10; 
  unset e
  puts [expr {(((16 % $c) - ("+5" & $c)) << 67)}]
  lassign $b a e f
}
proc p2 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a 2147483647; set b -9223372036854775809; set c -16; set d -2; set e 4294967295; set f 16; 
  set p [expr {4294967295}]
  set c [dict exists $dd k0]
  trace add variable e unset {apply {{n1 n2 op} {incr ::tc 100}}}
  set c [string length $f]
  return [list $l $s $f]
}
proc p3 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c 2.0; set d 1; set e true; set f 12; 
  set f $b
  lappend l -9223372036854775807 -0
  set rc [catch {
    lset l $e $f
    set w3 0; while {$w3 < 18} {incr w3; {
      dict set dd k0 $e
      set d [string index $b -17]
      upvar 1 g0 u; set a [info exists u]
    }}
    incr a
  } m]; puts "c2 $rc $m"; if {$rc == 1} {puts "c2ec $::errorCode"; puts "c2ei [lindex [split $::errorInfo \n] 0]"}
  set d [apply {{a {b 2}} {
    rename p0 p0_r; set f [info commands p0*]; rename p0_r p0
  }} [list 0 1.5]]
  if {$c <= 4611686018427387904} {
    set b 16
    set a [string length $a]
  }
  set f [incr d 6]
  set a $g0
  set d $g0
  set e [dict size $dd]
  return [list $l $s $a]
}
proc p4 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d 4294967295; set e -9223372036854775807; set f 9223372036854775808; 
  set f $d
  incr f $e
  if {$c == 7} {
    set e [expr {$f >= $c}]
  } elseif {[string length $e] > 3} {
    set b [incr a 4294967295]
    dict incr dd k0
  }
  set a [lindex $c 4]
  set d [lset l end-1 2147483647]
  return [list $l $s [llength $b]]
}
proc p5 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  
  set c [lindex $l $c]
  set f [string index $c 12]
  unset a
  set d [p3 $b $d]
  set b $d
  if {($c > -2147483649 ? ($d + $d) : $b)} {
    incr d
    set rc [catch {
      dict incr dd {k 3} -1
      lset l $c $e
      try {
        lappend a $g0 [expr {(($c == 0) != $b)}]
        puts [expr {$a}]
        uplevel 1 {set g0 [expr {$g0 + 1}]}
      } on error {m o} {puts "t5e $m [dict get $o -errorcode]"} on 3 {} {puts t5b} on 4 {} {puts t5c} finally {puts t5f}
    } m]; puts "c4 $rc $m"; if {$rc == 1} {puts "c4ec $::errorCode"; puts "c4ei [lindex [split $::errorInfo \n] 0]"}
    set a [p1 [llength $c] 7]
  } else {
    rename lindex _lindex_s; proc lindex args {tailcall _lindex_s {*}$args}
      puts [expr {wide(($d ne -2))}]
      set rc [catch {
        set d [dict size $dd]
        lset b end+1 7
      } m]; puts "c6 $rc $m"; if {$rc == 1} {puts "c6ec $::errorCode"; puts "c6ei [lindex [split $::errorInfo \n] 0]"}
    rename lindex {}; rename _lindex_s lindex
  }
  if {($a - (1 > $b))} {error oops}
  set f $b
  incr f -1
  return [list $l $s $f]
}
set rc [catch {
    set e -2147483649
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    rename p2 p2_r; set c [info commands p2*]; rename p2_r p2
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 $e} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 [expr {((0.1 | $b) - $d)}] {1 2 3}} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 [llength $f] {1 2 3}} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 {a b} 7 [llength $e]} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p5 -16 [expr {wide(($d % $c))}] [list -0 {a b}] $c} m]; puts "r5 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 [list 16 no]} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 $c 0.1} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 $b {a {b c}}} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 $f 1e3 $f} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p5 $d $f $f $d} m]; puts "r5 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 36
#   mem: 290512
#   output:
#   top 0 -2147483649
#   top 0 
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 36
#   mem: 298872
#   output:
#   top 0 -2147483649
#   top 0 
#   
