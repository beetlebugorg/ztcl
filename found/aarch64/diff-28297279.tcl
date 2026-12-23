# jit-fuzz: seed 28297279, mode jit-t0, compute limit 2000000, memory limit 171587, stress 0, first failed allocation 8
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a -9223372036854775807; set b 0; set c {a {b c}}; set d 9223372036854775808; set e 4294967296; set f -9223372036854775807; 
proc p0 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set f {a {b c}}; 
  for {set i1 0} {$i1 < 23} {incr i1} {
    incr a $i1
  }
  if {$d < 8} {return -code 7 seven}
  dict set dd k0 -1
  incr b 1
}
proc p1 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d 3037000500; set e -8; set f 2147483647; 
  for {set i2 0} {$i2 < 25} {incr i2} {
    if {((4294967296 < $b) || (-19 * -9223372036854775809))} {
      set f [expr {$f % -9223372036854775808}]
      if {$i2 < $d} {return $i2}
      try {
        if {$d > 0} break
        puts [list $b $p]
      } on error {m o} {puts "t3e $m [dict get $o -errorcode]"} on 3 {} {puts t3b} on 4 {} {puts t3c} finally {puts t3f}
    }
    incr c
    foreach {f} $a {
      set a [list [expr {$e}] 4294967295]
    }
    for {set i4 0} {$i4 < 1} {incr i4} {
      for {set i5 1} {$i5 > 0} {incr i5 -1} {
        incr c
      }
      set f [incr c -17]
      set e [dict get $a k2]
    }
  }
  if {$e >= $c} {
    set e [p0 +5 1e3 $e 3037000500]
  } elseif {$e >= $d} {
    set f [dict get $dd {k 3}]
  } else {
    set e [incr e 9223372036854775806]
  }
  set e [dict exists $dd k0]
  set a [expr {$f / 9223372036854775806}]
}
set rc [catch {
    set rc [catch {
      lappend c 9223372036854775806
      incr d $d
    } m]; puts "c6 $rc $m"; if {$rc == 1} {puts "c6ec $::errorCode"; puts "c6ei [lindex [split $::errorInfo \n] 0]"}
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    incr e
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    set q [expr {(2147483647 / $f)}]
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 0b101 { 12 } [llength $b] 007} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 1e308 {x y z w} -2} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 $e [expr {(!15 == (7 - -2))}] $c [llength $f]} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 $e 4294967295 [list -9223372036854775808 -6]} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 126
#   mem: 329887
#   output:
#   c6 0 18446744073709551616
#   top 0 
#   top 0 4294967297
#   top 0 -1
#   r0 7 seven
#   
# The mode:
#   result: 
#   errorInfo: 
#   errorCode: 
#   steps: 254
#   mem: 337535
#   output:
#   c6 0 18446744073709551616
#   top 0 
#   top 0 4294967297
#   top 0 -1
#   r0 7 seven
#   r1 0 0
#   r0 7 seven
#   r1 0 0
#   tc 0 g0 0
#   
