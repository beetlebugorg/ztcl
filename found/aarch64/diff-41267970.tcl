# jit-fuzz: seed 41267970, mode jit-default, compute limit 2000000, memory limit 169724, stress 0, first failed allocation 2
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a true; set b 2147483648; set d 0; set e -12; set f -9223372036854775807; 
proc p0 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c 2147483647; set d -3; set e 2147483648; set f 2; 
  if {$d < $b} {
    set b [list [list {a {b c}} -3] [expr {(("0x10" && 2) ^ $c)}]]
    dict set a k0 [expr {(($f + "10") ne ($d != $e))}]
    set q [expr {(($d ** 0) ** 4)}]
  } else {
    if {$e < $b} {
      if {$f < -2} {error {two words}}
      lassign $b d f c
      set c [expr {$e ^ $d}]
    } else {
      set rc [catch {
        uplevel #0 {incr ::tc}
        set c [string length $b]
        uplevel 1 [list set g1 $e]
      } m]; puts "c1 $rc $m"; if {$rc == 1} {puts "c1ec $::errorCode"; puts "c1ei [lindex [split $::errorInfo \n] 0]"}
      if {$e != 2147483648} {
        incr b $b
      } else {
        dict set a k1 [list 0.1 -7]
      }
    }
    if {[string length $b] > 2} {return -code error -errorcode {MY CODE} coded}
  }
  set p [expr {(((10 ^ $e) - ($d == $e)) ** 3)}]
  switch -exact -- $d {
    -1e-5 {
      eval {incr a}
    }
    0b101 {
      puts [expr {"a b"}]
    }
    -1e-5 {
      incr f $c
      set d [lindex $d $b]
    }
    default {
      set rc [catch {
        incr e $f
        incr d
      } m]; puts "c2 $rc $m"; if {$rc == 1} {puts "c2ec $::errorCode"; puts "c2ei [lindex [split $::errorInfo \n] 0]"}
      set c [string length $a]
    }
  }
}
proc p1 {} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set a 3037000500; set b -9; set c 9223372036854775808; set d 13; set e 9223372036854775806; set f 6; 
  uplevel 1 {set g0 [expr {$g0 + 1}]}
  set a [expr {abs((($a ne 1e308) + ($d / 6)))}]
  uplevel 1 {set g0 [expr {$g0 + 1}]}
  set d [expr {$e >= 9223372036854775807}]
  if {$e > -1} {
    if {$b >= $e} {return -15}
  } elseif {("true" << 22)} {
    set c [dict size $a]
    if {$b <= $f} {error {two words}}
  } else {
    set c [expr {$d ne 1}]
    set p [expr {($d / (($d >= $b) - $e))}]
  }
}
set rc [catch {
    incr f
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    eval [list set a [expr {+wide(2147483648)}]]
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    set d [expr {$f / $f}]
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 $a 2.0} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 $b $b} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 36
#   mem: 324264
#   output:
#   top 0 -9223372036854775806
#   top 0 2147483648
#   top 0 1
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 51
#   mem: 336959
#   output:
#   top 0 -9223372036854775806
#   top 0 2147483648
#   top 0 1
#   r0 1 missing value to go with key
#   
