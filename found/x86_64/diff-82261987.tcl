# jit-fuzz: seed 82261987, mode jit-default, compute limit 2000000, memory limit 159335, stress 0, first failed allocation 10
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a -9223372036854775808; set b -2147483648; set c 0; set d 20; set e 1; set f -9223372036854775807; 
proc p0 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a 1; set b 2147483647; set c -9223372036854775808; set d 12; set e 2; 
  incr d
  switch $c {
    2.0 {
      incr d
      for {set i1 29} {$i1 > 0} {incr i1 -1} {
        incr b $d
        if {[string length $d] > 0} {return -0.0}
        if {($i1 < $a ? (-6 ** 3) : ($c ** 1))} {error msg {} {MY ERR}}
        set e [expr {($a <= $e ? $b : (("no" >= $d) / ($e && $e)))}]
      }
    }
    3.0e2 {
      set d [lset l 4 [list 9223372036854775806 007]]
      set e [incr e 1]
    }
    -20 {
      set w2 0; while {$w2 < 20} {incr w2; {
        set c [list [llength $d] $e]
      }}
    }
    default {
      lappend c $a [list 0b101 -0.0]
      set e [append s [expr {(($f / $b) ne 15)}] $d]
    }
  }
  incr c 4294967296
  set e [llength $b]
  if {13} {error x {custom info} {A B C}}
  return [list $l $s {}]
}
proc p1 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d -1; set e 1; set f 9223372036854775808; 
  for {set i3 0} {$i3 < 26} {incr i3} {
    for {set i4 1} {$i4 > 0} {incr i4 -1} {
      if {[string length $f] > 1} {
        set d 007
      }
      set f [list 9223372036854775807 -13]
    }
    set b [string length $c]
  }
  if {$c > $e} {return [expr {((2.0 ne -20) - $a)}]}
  set a [list [llength $a] -2147483648 abc 4294967295]
  set e [lindex $c $d]
  set d [apply {{a {b 2}} {
    for {set i5 0} {$i5 < 22} {incr i5} {
      if {$f == -13} {
        dict incr dd k1 0
      }
      set e 0
    }
    foreach {e} $f {
      set w6 0; while {$w6 < 1} {incr w6; {
        eval {incr f}
      }}
      switch $c {
        0.1 {
          set a [p0]
        }
        9 {
          incr c $d
          incr e 9223372036854775808
        }
        default {
          append c 7 $g0 2.0
          set f [list -6 9223372036854775807]
        }
      }
      switch $c {
        {x y z w} {
          incr c $a
          set e [string index $b 7]
        }
        9223372036854775808 {
          set b [dict get $a k0]
        }
        default {
          upvar 1 l u; set d [info exists u]
        }
      }
    }
  }} $d]
  return [list $l $s $c]
}
set rc [catch {
    set a [llength $b]
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    set e [llength $c]
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    global g0 g1; incr g0; set b $g1
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 $c {} $b} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 7 $f $b} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 36
#   mem: 302968
#   output:
#   top 0 1
#   top 0 1
#   top 0 x
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 37
#   mem: 307544
#   output:
#   top 0 1
#   top 0 1
#   top 0 x
#   
