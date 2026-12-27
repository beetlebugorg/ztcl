# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# A byte array that crosses between ztcl and a C package stays one, in each
# direction (ztk#2515).
load $dir/cxbytes.so
proc hex s {binary scan $s cu* l; return "[string length $s]: $l"}
set b [binary format c* {97 0 200 255}]
puts "from ztcl: [cxbytes type $b], and then [hex $b]"
puts "an empty one: [cxbytes type [binary format {}]]"
puts "a text: [cxbytes type "a word"]"
set m [cxbytes make 1 0 128 255]
puts "from C: [hex $m], and back: [cxbytes type $m]"
puts "in a list: [cxbytes type [lindex [list 1 $m] 1]]"
puts "in a dict: [cxbytes type [dict get [dict create k $m] k]]"
puts "through C: [cxbytes type [cxbytes back $b]] [hex [cxbytes back $b]]"
puts "read by C: [cxbytes type [cxbytes read $b]] [hex [cxbytes read $b]]"
puts "one more: [hex [cxbytes add $b 7]], and the first stays: [hex $b]"
# A read of the bytes loses nothing of a text that does not fit.
set t "\u20ac and \u00e4"
puts "a text that C read: [string equal [cxbytes read $t] $t] [string length [cxbytes read $t]]"
puts "its copy: [string equal [cxbytes copy $t] $t] [string equal [cxbytes copy \u20ac\u0101x] \u20ac\u0101x] [cxbytes type [cxbytes copy $b]]"
set g [cxbytes addread abc 200]
puts "a text that got a byte: [cxbytes type $g] [hex $g]"
puts "equal: [string equal $m "\x01\x00\x80\xff"] [string length $m] [string index $m 3]"
# The words of Tcl_EvalObjv keep their types: a text such as 3 is no int.
foreach w {3 -4 2.5 0x10 1e3 abc} {puts "the text $w: [cxbytes call cxbytes type $w]"}
puts "an int: [cxbytes callint cxbytes type 3], and beside a text: [cxbytes callint lindex {a b} 1]"
proc second {a b} {cxbytes type $a}
puts "a text beside an int: [cxbytes callint second 3 4], and in a sum: [cxbytes call expr 3 + 4]"
puts "in a variable: [cxbytes call set v 3; cxbytes type $v]"
# C keeps an array longer than the interpreter that made it.
interp create c
c eval [list load $dir/cxbytes.so]
c eval {cxbytes keep [binary format c* {5 6 250}]}
interp delete c
puts "after its interpreter: [cxbytes type [cxbytes kept]] [hex [cxbytes kept]]"
for {set i 0} {$i < 2000} {incr i} {set x [cxbytes back [binary format a1000c x $i]]; if {[string length $x] != 1001} {puts bad}}
puts "many: [hex [string range $x end-1 end]]"
