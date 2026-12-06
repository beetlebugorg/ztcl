# Tests of TclOO, moved from src/tests.zig (ztcl#1682).
# The format and the options of `test` are at the top of src/testhost.zig.
# A name with /N is case N of the Zig test with that name.

test {TclOO: classes, methods, next, mixins, and destructors/1} {oo::class create A {variable n; constructor {x} {set n $x}; method get {} {return $n}; method Hidden {} {return h}}; set o [A new 5]; list [$o get] [catch {$o Hidden}]} {5 1}
test {TclOO: classes, methods, next, mixins, and destructors/2} {oo::class create B {method m {} {return b}}; oo::class create C {superclass B; method m {} {return c[next]}}; [C new] m} cb
test {TclOO: classes, methods, next, mixins, and destructors/3} {oo::class create M {method m {} {return m[next]}}; oo::class create D {method m {} {return d}}; D create d; oo::objdefine d mixin M; d m} md
test {TclOO: classes, methods, next, mixins, and destructors/4} {oo::class create E {destructor {lappend ::log gone}}; E create e; e destroy; list $::log [info commands e]} {gone {}}
test {TclOO: classes, methods, next, mixins, and destructors/5} {oo::class create F {method who {} {self}}; F create f; list [f who] [info object class f] [info object isa object f]} {::f ::F 1}
test {TclOO: classes, methods, next, mixins, and destructors/6} {oo::object create o; oo::objdefine o forward len string length; o len abcd} 4
test {TclOO: classes, methods, next, mixins, and destructors/7} {catch {self} m; set m} {invalid command name "self"}

# The cache of the declared variables belongs to one object.
# `::oo::Link` outside a method links in the current namespace,
# also while a method runs.
# A method name word that changes between calls of one site.
# A new method of the same name after a call.
# A name string that names another object after a rename.
test {TclOO: the caches of a call see each change/1} {oo::class create A {variable v; constructor {x} {set v $x}; method get {} {return $v}}; set a [A new 1]; set b [A new 2]; list [$a get] [$b get] [$a get]} {1 2 1}
test {TclOO: the caches of a call see each change/2} {oo::object create z; namespace eval s {variable q 11}; proc s::r {} {::oo::Link q; return $q}; s::r} 11 -ztcl {oo::Link is not in tclsh 8.6.16}
test {TclOO: the caches of a call see each change/3} {namespace eval s {variable q 11}; proc s::r {} {::oo::Link q; return $q}; oo::class create A {variable q; constructor {} {set q mine}; method m {} {list $q [s::r] $q}}; [A new] m} {mine 11 mine} -ztcl {oo::Link is not in tclsh 8.6.16}
test {TclOO: the caches of a call see each change/4} {oo::class create A {method x {} {return x}; method y {} {return y}}; set o [A new]; set r {}; foreach m {x y x y} {lappend r [$o $m]}; set r} {x y x y}
test {TclOO: the caches of a call see each change/5} {oo::class create A {method m {} {return 1}}; set o [A new]; set r [$o m]; oo::define A method m {} {return 2}; lappend r [$o m]} {1 2}
test {TclOO: the caches of a call see each change/6} {oo::class create A {method m {} {return a}}; oo::class create B {method m {} {return b}}; A create x; set n x; set r [$n m]; x destroy; B create x; lappend r [$n m]} {a b}

# Two classes that are mixins of each other made the walk of the
# ancestors run with no end.
test {oo::define mixin refuses a class that has the class as an ancestor/1} {catch {oo::define M1 mixin M2} m o; list $m [dict get $o -errorcode]} {{may not mix a class into itself} {TCL OO SELF_MIXIN}} -setup {oo::class create M1; oo::class create M2 {mixin M1}}
test {oo::define mixin refuses a class that has the class as an ancestor/2} {catch {[M1 new] foo}} 1 -interp same
# A subclass as a mixin of its superclass is a cycle too, and a
# cycle of three classes.
test {oo::define mixin refuses a class that has the class as an ancestor/3} {catch {oo::define A mixin B} m; set m} {may not mix a class into itself} -setup {oo::class create A; oo::class create B {superclass A}} -interp same
test {oo::define mixin refuses a class that has the class as an ancestor/4} {catch {oo::define C1 mixin C3} m; set m} {may not mix a class into itself} -setup {oo::class create C1; oo::class create C2 {mixin C1}; oo::class create C3 {mixin C2}} -interp same
test {oo::define mixin refuses a class that has the class as an ancestor/5} {catch {oo::define C1 mixin C1} m; set m} {may not mix a class into itself} -interp same
# A mixin with no cycle works, and a call of it runs.
test {oo::define mixin refuses a class that has the class as an ancestor/6} {[User new] hi} hi -setup {oo::class create Hello {method hi {} {return hi}}; oo::class create User {mixin Hello}} -interp same

# The end of an object finds its command and its `my` by name, and
# walks the command table only when one of them has a new name or is
# gone.
test {the end of an object removes its two commands, also after a rename} {oo::class create C {method hi {} {return hi}; destructor {lappend ::log x}}
set log {}; set r {}
set o [C new]; set ns [info object namespace $o]
lappend r [$o hi] [llength [info commands $o]] [llength [info commands ${ns}::my]]
$o destroy
lappend r [llength [info commands $o]] [llength [info commands ${ns}::my]] [namespace exists $ns] [info object isa object $o]
set o [C new]; set ns [info object namespace $o]
rename $o ::foo
lappend r [foo hi]
foo destroy
lappend r [llength [info commands ::foo]] [llength [info commands ${ns}::my]] [namespace exists $ns]
set o [C new]; set ns [info object namespace $o]
rename ${ns}::my ${ns}::mine
$o destroy
lappend r [llength [info commands $o]] [llength [info commands ${ns}::mine]] [namespace exists $ns]
set o [C new]; set ns [info object namespace $o]
rename ${ns}::my {}
$o destroy
lappend r [llength [info commands $o]] [namespace exists $ns]
set o [C new]
rename $o {}
lappend r [llength [info commands $o]] [info object isa object $o]
C create named; set a [C new]; set b [C new]; set c [C new]
$b destroy; $a destroy
lappend r [llength [info class instances C]] [expr {$c in [info class instances C]}] [named hi] [llength $log]
proc $o {} {return proc}
set p [C new]; $p destroy
lappend r [$o]
C destroy
lappend r [llength [info commands named]] [llength [info commands $c]] [llength $log]
set r} {hi 1 1 0 0 0 0 hi 0 0 0 0 0 0 0 0 0 0 2 1 hi 7 proc 0 0 10}
