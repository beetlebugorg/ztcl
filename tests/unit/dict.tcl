# Tests of dict, moved from src/tests.zig (ztcl#1682).
# The format and the options of `test` are at the top of src/testhost.zig.
# A name with /N is case N of the Zig test with that name.

test dict/1 {dict create a 1 b 2} {a 1 b 2}
test dict/2 {dict create a 1 b 2 a 3} {a 3 b 2}
test dict/3 {dict get {a 1 b 2} b} 2
test dict/4 {dict get {a {x 1 y 2}} a y} 2
test dict/5 {dict get {a 1} z} -error {key "z" not known in dictionary}
test dict/6 {dict get {a 1 b}} -error {missing value to go with key}
test dict/7 {dict exists {a 1} a} 1
test dict/8 {dict exists {a 1} b} 0
test dict/9 {dict exists {a {x 1}} a x} 1
test dict/10 {dict set d a 1; dict set d b 2; dict set d a 3} {a 3 b 2}
test dict/11 {dict set d a x 1; dict set d a y 2; set d} {a {x 1 y 2}}
test dict/12 {set d {a 1 b 2}; dict unset d a; set d} {b 2}
test dict/13 {dict keys {a 1 b 2 c 3}} {a b c}
test dict/14 {dict keys {a 1 b 2 ab 3} a*} {a ab}
test dict/15 {dict values {a 1 b 2}} {1 2}
test dict/16 {dict size {a 1 b 2}} 2
test dict/17 {set r {}; dict for {k v} {a 1 b 2} {lappend r $k=$v}; set r} {a=1 b=2}
test dict/18 {dict merge {a 1 b 2} {b 3 c 4}} {a 1 b 3 c 4}
test dict/19 {dict incr d n; dict incr d n 5} {n 6}
test dict/20 {dict lappend d k a; dict lappend d k b c} {k {a b c}}
test dict/21 {dict append d k ab; dict append d k cd} {k abcd}

test {dict keys: integers and strings together/1} {dict get [list 1 a x b [expr {1+1}] c] [expr {4-2}]} c
test {dict keys: integers and strings together/2} {dict get [list 1 a x b [expr {1+1}] c] 2} c
test {dict keys: integers and strings together/3} {dict exists [list [expr {5}] a] 05} 0

# New keys, then reads in the order of the first insert.
# A copy keeps its keys when the first dict gets more keys.
# Two copies grow apart from one buffer.
# An integer key and its string form are one key.
# A key with another text of the same number is a new key.
# In a proc: new keys and updates, with a copy in the middle.
# Remove and insert after a large dict.
# A list with repeated keys becomes a dict with the last value.
# A list append after a dict view does not change the dict.
test {a large dict keeps the order and the value semantics/1} {set d {}; for {set i 0} {$i < 1000} {incr i} {dict set d k$i $i}; list [dict size $d] [dict get $d k777] [lindex [dict keys $d] 999] [dict exists $d k1000]} {1000 777 k999 0}
test {a large dict keeps the order and the value semantics/2} {set d {}; for {set i 0} {$i < 100} {incr i} {dict set d $i x}; set c $d; for {} {$i < 200} {incr i} {dict set d $i y}; list [dict size $c] [dict exists $c 150] [dict size $d] [dict exists $d 150]} {100 0 200 1}
test {a large dict keeps the order and the value semantics/3} {set d {}; for {set i 0} {$i < 40} {incr i} {dict set d $i x}; set a $d; set b $d; dict set a new 1; dict set b new 2; dict set b other 3; list [dict get $a new] [dict get $b new] [dict size $a] [dict size $b] [dict exists $a other]} {1 2 41 42 0}
test {a large dict keeps the order and the value semantics/4} {set d {}; for {set i 0} {$i < 40} {incr i} {dict set d $i x}; dict set d [string trim { 7 }] y; list [dict size $d] [dict get $d 7] [dict get $d [expr {3 + 4}]]} {40 y y}
test {a large dict keeps the order and the value semantics/5} {set d {}; for {set i 0} {$i < 40} {incr i} {dict set d $i x}; dict set d 07 y; list [dict size $d] [dict get $d 7] [dict get $d 07]} {41 x y}
test {a large dict keeps the order and the value semantics/6} {proc p {} {set d {}; for {set i 0} {$i < 100} {incr i} {dict set d $i 0; dict incr d $i 5}; set c $d; dict incr d 3 10; dict set d new 1; list [dict get $c 3] [dict get $d 3] [dict size $c] [dict size $d]}; p} {5 15 100 101}
test {a large dict keeps the order and the value semantics/7} {set d {}; for {set i 0} {$i < 50} {incr i} {dict set d $i $i}; dict unset d 25; dict set d 25 back; list [dict size $d] [lindex [dict keys $d] end] [dict exists $d 24]} {50 25 1}
test {a large dict keeps the order and the value semantics/8} {set l {}; for {set i 0} {$i < 100} {incr i} {lappend l [expr {$i % 20}] $i}; list [dict size $l] [dict get $l 3] [lindex [dict keys $l] 19]} {20 83 19}
test {a large dict keeps the order and the value semantics/9} {set d {}; for {set i 0} {$i < 40} {incr i} {dict set d $i x}; set l $d; lappend l extra; dict set d new 1; list [llength $l] [lindex $l end] [dict size $d] [dict get $d new]} {81 extra 41 1}

# A call for each key ran off the native stack with such a path.
test {dict set and dict unset take a key path of 100,000 keys/1} {dict set d {*}$keys z; dict get $d {*}$keys} z -setup {set d a; for {set i 0} {$i < 100000} {incr i} {set d [dict create k $d]}; set keys [lrepeat 100000 k]}
test {dict set and dict unset take a key path of 100,000 keys/2} {dict unset d {*}$keys; dict exists $d {*}$keys} 0 -interp same
# The rules of a short path stay: a new path gets its dicts, a
# missing last key is no error, and a missing key before it is one.
test {dict set and dict unset take a key path of 100,000 keys/3} {set e {x 2}; dict set e a b c 1; set e} {x 2 a {b {c 1}}} -interp same
test {dict set and dict unset take a key path of 100,000 keys/4} {dict set e a b d 3; set e} {x 2 a {b {c 1 d 3}}} -interp same
test {dict set and dict unset take a key path of 100,000 keys/5} {dict unset e a b c; set e} {x 2 a {b {d 3}}} -interp same
test {dict set and dict unset take a key path of 100,000 keys/6} {dict unset e a b nope; set e} {x 2 a {b {d 3}}} -interp same
test {dict set and dict unset take a key path of 100,000 keys/7} {catch {dict unset e a nope c} m; set m} {key "nope" not known in dictionary} -interp same
test {dict set and dict unset take a key path of 100,000 keys/8} {catch {dict set e x y z 1} m; set m} {missing value to go with key} -interp same
# A remove of keys that are not there costs about as much as a remove of
# keys that are there: each pair is read one time (#2599).
test {dict remove with many missing keys is linear} {
    for {set i 0} {$i < 12000} {incr i} {lappend d k$i v; lappend hit k$i; lappend miss z$i}
    dict remove $d {*}$hit; dict remove $d {*}$miss
    set a [lindex [time {dict remove $d {*}$hit} 3] 0]
    set b [lindex [time {dict remove $d {*}$miss} 3] 0]
    list [expr {$b < 20 * $a + 5000 ? "linear" : "$a against $b"}] [expr {[dict remove $d {*}$miss] eq $d}]
} {linear 1} -tcl 9.1 -allow clock
