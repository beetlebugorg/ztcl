# jit-fuzz: seed 48296306, mode jit-default, compute limit 2000000, memory limit 224221, stress 0, first failed allocation 11
set ::tc 0; set g0 0; set g1 x; set l {1 2 3}; set s {}; set dd {k0 1}
  set a 4294967295; set c 1; set e -9223372036854775808; set f -1; 
proc p0 {a} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c -9; set e {}; set f 9223372036854775806; 
  if {$a == -10} {
    eval "set d $a"
    set b [lindex $d 0]
    append a 1e308 007
  } else {
    if {$d == $a} {
      if {$a > 9223372036854775807} {
        set c [incr d -9223372036854775809]
        puts [expr {($c > $f ? sqrt(max($c, $e)) : $d)}]
        puts [expr {~((2.0 ** 0) + ($f >= -9223372036854775807 ? 0.1 : 4294967295))}]
      }
      set a 9223372036854775807
      try {
        set d [lset l 1 -14]
        puts "v $f"
      } on error {m o} {puts "t1e $m [dict get $o -errorcode]"} on 3 {} {puts t1b} on 4 {} {puts t1c} finally {puts t1f}
    }
    append s [list 1e3 4611686018427387904]
  }
  set w2 0; while {$w2 < 47} {incr w2; {
    dict incr b k1
    set f [expr {$b ne -9223372036854775808}]
  }}
  set p [expr {$e}]
}
proc p1 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set e 20; set f 11; 
  foreach {c} {true 0b101} {
    set a [dict exists $a k2]
  }
  puts [expr {min((2 * $e), (($d / $c) + (4294967296 || "a b")))}]
  if {$b > $e} {return [list -9 no]}
  for {set i3 0} {$i3 < 38} {incr i3} {
    dict set a k2 -2
    set a [lset l 3 -9]
  }
  set f [string length $f]
  set c [list 20 -0.0]
  lappend a [llength $b] [expr {(($d / $f) || $c)}]
  uplevel 1 {set g0 [expr {$g0 + 1}]}
  set e [p0 -9223372036854775807]
}
proc p2 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set c {a {b c}}; set e -8; set f 9223372036854775806; 
  set f [expr {$b & 9223372036854775807}]
  set rc [catch {
    set c [dict get $dd k2]
  } m]; puts "c4 $rc $m"; if {$rc == 1} {puts "c4ec $::errorCode"; puts "c4ei [lindex [split $::errorInfo \n] 0]"}
  set e [expr {$c - 4294967295}]
  lappend a 3037000500
  return [list $l $s $f]
}
proc p3 {a b c} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d 2147483647; set e 7; set f -9223372036854775807; 
  global g0 g1; incr g0; set e $g1
  if {(("" == $c) & ($d != $a ? "" : 4611686018427387904))} {error x {custom info} {A B C}}
  lappend a $g0
  return [list $l $s [expr {((" 12 " > 3.0e2) == wide($f))}]]
}
proc p4 {a b} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set d {a b}; set e 4294967296; set f {1 2 3}; 
  set a [dict exists $dd {k 3}]
  set p [expr {($e << 25)}]
  return [list $l $s $b]
}
proc p5 {a b c d} {
  set l {1 2 3}; set s {}; set dd {k0 1}
  set f -16; 
  lappend c [llength $f]
  if {[string length $b] > 3} {return [list 4294967296 -2147483648]}
}
set rc [catch {
    lappend l [list -1 1e300]
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    if {[string length $a] > 0} {
      set a 9223372036854775806
    } else {
      set e [expr {$e || $e}]
      uplevel 1 [list set g1 $c]
    }
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {
    set c [dict size $dd]
} m]; puts "top $rc $m"; if {$rc == 1} {puts "topec $::errorCode"; puts "topei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 {}} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 $c 1e300 [llength $d] [list -9223372036854775807 +5]} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 [list 4294967296 0b101] [llength $e]} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 [llength $d] $c [expr {!($e % $a)}]} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 [expr {(1.5 / "no")}] $d} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p5 [llength $d] $a -5 -11} m]; puts "r5 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p0 0x10} m]; puts "r0 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p1 [expr {([string length $e] > 0 ? sqrt(1) : $d)}] -2147483648 $a $b} m]; puts "r1 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p2 $a $c} m]; puts "r2 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p3 -1 007 [list {a b} 1e3]} m]; puts "r3 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p4 [list 007 { 12 }] 3037000500} m]; puts "r4 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
set rc [catch {p5 $c 0b101 1 $c} m]; puts "r5 $rc $m"; if {$rc == 1} {puts "rec $::errorCode"; puts "rei [lindex [split $::errorInfo \n] 0]"}
puts "tc $::tc g0 $g0"

# The reference:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 221
#   mem: 441681
#   output:
#   top 0 1 2 3 {-1 1e300}
#   top 0 9223372036854775806
#   top 0 1
#   r0 1 can't read "d": no such variable
#   rec TCL READ VARNAME
#   rei can't read "d": no such variable
#   r1 1 can't read "d": no such variable
#   rec TCL LOOKUP VARNAME d
#   rei can't read "d": no such variable
#   c4 1 key "k2" not known in dictionary
#   c4ec TCL LOOKUP DICT k2
#   c4ei key "k2" not known in dictionary
#   r2 1 can't use non-numeric string as operand of "-"
#   rec ARITH DOMAIN {non-numeric string}
#   rei can't use non-numeric string as operand of "-"
#   r3 1 can't read "d": no such variable
#   rec TCL LOOKUP VARNAME d
#   rei can't read "d": no such variable
#   r4 1 can't use non-numeric string as operand of "/"
#   rec ARITH DOMAIN {non-numeric string}
#   rei can't use non-numeric string as operand of "/"
#   r5 1 can't read "d": no such variable
#   rec TCL LOOKUP VARNAME d
#   rei can't read "d": no such variable
#   r0 1 can't read "d": no such variable
#   rec TCL READ VARNAME
#   rei can't read "d": no such variable
#   r1 1 can't read "b": no such variable
#   rec TCL LOOKUP VARNAME b
#   rei can't read "b": no such variable
#   c4 1 key "k2" not known in dictionary
#   c4ec TCL LOOKUP DICT k2
#   c4ei key "k2" not known in dictionary
#   r2 1 can't use non-numeric string as operand of "-"
#   rec ARITH DOMAIN {non-numeric string}
#   rei can't use non-numeric string as operand of "-"
#   r3 1 can't use empty string as operand of "&"
#   rec ARITH DOMAIN {empty string}
#   rei can't use empty string as operand of "&"
#   r4 0 {1 2 3} {} 3037000500
#   
# The mode:
#   error TclError: the script used too much memory
#   errorInfo: the script used too much memory
#   errorCode: NONE
#   steps: 222
#   mem: 445945
#   output:
#   top 0 1 2 3 {-1 1e300}
#   top 0 9223372036854775806
#   top 0 1
#   r0 1 can't read "d": no such variable
#   rec TCL READ VARNAME
#   rei can't read "d": no such variable
#   r1 1 can't read "d": no such variable
#   rec TCL LOOKUP VARNAME d
#   rei can't read "d": no such variable
#   c4 1 key "k2" not known in dictionary
#   c4ec TCL LOOKUP DICT k2
#   c4ei key "k2" not known in dictionary
#   r2 1 can't use non-numeric string as operand of "-"
#   rec ARITH DOMAIN {non-numeric string}
#   rei can't use non-numeric string as operand of "-"
#   r3 1 can't read "d": no such variable
#   rec TCL LOOKUP VARNAME d
#   rei can't read "d": no such variable
#   r4 1 can't use non-numeric string as operand of "/"
#   rec ARITH DOMAIN {non-numeric string}
#   rei can't use non-numeric string as operand of "/"
#   r5 1 can't read "d": no such variable
#   rec TCL LOOKUP VARNAME d
#   rei can't read "d": no such variable
#   r0 1 can't read "d": no such variable
#   rec TCL READ VARNAME
#   rei can't read "d": no such variable
#   r1 1 can't read "b": no such variable
#   rec TCL LOOKUP VARNAME b
#   rei can't read "b": no such variable
#   c4 1 key "k2" not known in dictionary
#   c4ec TCL LOOKUP DICT k2
#   c4ei key "k2" not known in dictionary
#   r2 1 can't use non-numeric string as operand of "-"
#   rec ARITH DOMAIN {non-numeric string}
#   rei can't use non-numeric string as operand of "-"
#   r3 1 can't use empty string as operand of "&"
#   rec ARITH DOMAIN {empty string}
#   rei can't use empty string as operand of "&"
#   r4 0 {1 2 3} {} 3037000500
#   
