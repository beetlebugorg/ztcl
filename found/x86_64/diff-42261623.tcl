# jit-fuzz: seed 42261623, mode jit-t0, compute limit 2000000, memory limit 146654, stress 0, first failed allocation 27
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a 3037000500; set b -15; set c 4611686018427387904; set d -2; set e 0; set f -9223372036854775807; 
proc p0 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c 9223372036854775807; set d 0; set e 1; set f -2; 
  puts [expr {max((($b > $f) / (-1e-5 | -2)), $a)}]
  lappend b $g0
  set e [yield $d]
  set f [expr {$b eq 7}]
  if {$b >= $f} {return $a}
  set rc [catch {
    lassign $l c c
  } m]; puts "c1 $rc $m"; if {$rc == 1} {puts "c1ec $::errorCode"; puts "c1ei [lindex [split $::errorInfo \n] 0]"}
  if {$e == 2147483647} {return -code 7 seven}
  lappend b -9223372036854775808
  return [list $l $s $d]
}
proc p1 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d 0; set e -9223372036854775809; set f 17; 
  set q [expr {$f}]
  switch -exact -- $f {
    abc {
      lset a 2 [expr {($e + "0x10")}]
    }
    -9223372036854775808 {
      set f [expr {$d <= $f}]
    }
  }
  lset a $d 0x10
  set e 3.0e2
  upvar 1 s u; set b [info exists u]
  lappend a $e
  upvar 1 a u; set a [info exists u]
  set p [expr {$f}]
  return [list $l $s [expr {((1.5 | $f) + "no")}]]
}
proc p2 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set b 2; set c -13; set d -9223372036854775807; set e 1; set f 3037000500; 
  puts "v $b"
  set a [p0 4294967296]
  dict set dd k0 $c
  set c 1e308
}
set rc [catch {
    if {$a < 9223372036854775806} {
      puts "v $d"
      set c $g0
    } elseif {(($c < $e ? $e : -1e-5) >= 0.1)} {
      lset l end+1 [expr {($d != ($d >= $e))}]
    }
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    if {$f <= $a} {
      set b $g0
    }
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 $d} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 9223372036854775806 $c $c} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 -1} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 -2147483649 $e [list {1 2 3} -1e-5]} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 31
#   mem: 278056
#   output:
#   v -2
#   top 0 0
#   top 0 0
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 31
#   mem: 286416
#   output:
#   v -2
#   top 0 0
#   top 0 0
#   
