# jit-fuzz: seed 37280658, mode jit-t0, compute limit 2000000, memory limit 135594, stress 0, first failed allocation 28
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a -2147483648; set b +5; set c -2; set d 2; set e 6; set f 7; 
proc p0 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b -6; set c 16; set d 9223372036854775807; set e 7; set f 10; 
  eval [list set a $f]
  switch -exact -- $a {
    {} {
      set e [expr {$b / 1}]
    }
    default {
      set f [lset l 4 1]
    }
  }
  if {[string length $a] > 2} {
    set d [expr {$b - $c}]
  } elseif {$c >= $b} {
    set b [lset l 1 no]
    lassign $a b a
  }
  for {set i1 0} {$i1 < 20} {incr i1} {
    puts [expr {int((4611686018427387904 - $i1))}]
    incr f
  }
  for {set i2 0} {$i2 < 21} {incr i2} {
    set a [expr {($f | 4294967295)}]
  }
  dict set a {k 3} [list -15 8]
  dict set a k1 $f
}
set rc [catch {
    set b [llength $c]
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    set c [lassign $b e b]
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    incr a -9223372036854775807
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 [list -2147483648 {}]} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 4294967295} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 36
#   mem: 261336
#   output:
#   top 0 1
#   top 0 
#   top 0 -9223372039002259455
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 36
#   mem: 265600
#   output:
#   top 0 1
#   top 0 
#   top 0 -9223372039002259455
#   
