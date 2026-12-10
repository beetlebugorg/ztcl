# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# A command with the name of an inlined core command, such as
# `::foo::string`, changes only the code that resolves names in its
# namespace: the same namespace, a namespace path, or a rename of the
# global command (ztcl#1785). The cases cover a namespace delete, a
# coroutine and uplevel across namespaces, imports, and mathfunc procs.
proc g {} { set s 0; for {set i 0} {$i < 5} {incr i} { set s [expr {$s + $i}]; append t [string length ab] }; return $s/$t }
puts "1 [g]"
namespace eval ::foo { proc string args {return S} }
puts "2 other ns: [g]"
proc g2 {} { set t {}; foreach x {a b} { append t [string length $x] }; return $t }
puts "3 after: [g2]"
namespace eval ::foo { proc h {} { set t {}; foreach x {a b} { append t [string length $x] }; return $t } }
puts "4 same ns: [foo::h]"
namespace eval ::bar { namespace path ::foo; proc h {} { set t {}; foreach x {a b} { append t [string length $x] }; return $t } }
puts "5 path: [bar::h]"
namespace eval ::baz { proc h {} { set t {}; foreach x {a b} { append t [string length $x] }; return $t } }
puts "6 baz before path: [baz::h]"
namespace eval ::baz { namespace path ::foo }
puts "7 baz after path: [baz::h]"
namespace eval ::baz { namespace path {} }
puts "8 baz path cleared: [baz::h]"
proc mix {} { set r [foo::h][g2][bar::h][g2]; return $r }
puts "9 mix: [mix]"
namespace delete ::foo
puts "10 deleted: [bar::h] [g2]"
namespace eval ::q { proc lindex args {return L}; proc h {} { set l {a b}; return [lindex $l 1][llength $l] } }
puts "11 q: [q::h] [namespace eval ::q {h}]"
proc top {} { set l {a b}; return [lindex $l 1] }
puts "12 top: [top] [namespace eval ::q {top}]"
puts "13 eval in q: [namespace eval ::q {set l {a b}; lindex $l 0}]"
proc ::tcl::mathfunc::double x {return 7}
proc m {} { expr {double(2)} }
puts "14 mathfunc: [m]"
namespace eval ::w { proc ::tcl::mathfunc::w x {return 9} ; proc m {} {expr {w(1)}} }
puts "15 mathfunc w: [w::m]"
namespace eval ::w { namespace eval tcl::mathfunc { proc abs x {return A} }; proc m2 {} {expr {abs(-3)}} }
puts "16 ns mathfunc: [w::m2] [expr {abs(-3)}]"
proc c1 {} { set t {}; for {set i 0} {$i<2} {incr i} { append t [string length xx] [r::h] }; return $t }
namespace eval ::r { proc string args {return R}; proc h {} {string length abc} }
puts "17 cross: [c1]"
rename ::string ::orig_string
proc ::string args {return G}
puts "18 global rename: [g2]"
rename ::string {}
rename ::orig_string ::string
puts "19 restored: [g2]"
coroutine co apply {{} { yield [string length a]; namespace eval ::r { yield [string length abc] }; return [string length ab] }}
puts "20 coro: [co] [co]"
puts "21 uplevel: [namespace eval ::r { proc u {} { uplevel 1 {string length abcd} } ; u }] [r::u]"
namespace eval ::r { namespace import -force ::tcl::mathop::* }
namespace eval ::im { proc set args {return I}; namespace export set }
namespace eval ::im2 { namespace import ::im::set; proc h {} { set a 1 } }
puts "22 import: [im2::h]"
