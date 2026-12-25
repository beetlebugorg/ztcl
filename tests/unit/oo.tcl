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
test {oo/244 forward wrong args names the object and method} {oo::class create F244 {forward test my handler; method handler {a b c} {}}; F244 create ::f244; catch {f244 test} m; F244 destroy; set m} {wrong # args: should be "f244 test a b c"}
test {oo/244 unknown method of a class is public} {oo::class create U244 {method dummy {} {}; method unknown args {next {*}$args}}; catch {[U244 new] foo} m; U244 destroy; set m} {unknown method "foo": must be destroy, dummy or unknown}
test {oo/244 rename gives the object its name} {oo::class create R244; rename R244 S244; set r [info object class [S244 new]]; S244 destroy; set r} ::S244
test {oo/244 define with words starts the trace there} {list [catch {oo::define oo::object error foo} m] $m $::errorInfo} {1 foo {foo
    while executing
"oo::define oo::object error foo"}}
test {oo/244 info commands in a namespace gives plain names} {namespace eval q244 {proc lce {} {}; info commands lce}} lce
test {oo/244 copy into a namespace keeps the name} {oo::class create C244; set r [list [oo::copy C244 D244 ::dns244] [info object namespace D244]]; C244 destroy; D244 destroy; set r} {::D244 ::dns244}
test {oo/244 a mixin class takes its users with it} {oo::class create M244; oo::class create N244 {mixin M244}; N244 create i244; M244 destroy; list [info object isa object i244] [info object isa object N244]} {0 0}
test {oo/244 my variable of an element} {oo::class create V244 {method bar {} {my variable a(b)}}; catch {[V244 new] bar} m; V244 destroy; set m} {can't define "a(b)": name refers to an element in an array}
test {oo/244 self in eval} {oo::class create E244 {export eval}; E244 create ::e244; set r [e244 eval self]; E244 destroy; set r} ::e244 -tclsh 8.6.16
test {oo/244 varname makes the variable} {oo::class create W244 {export varname}; set o [W244 new]; set v [$o varname foo]; set r [list [expr {[namespace which -variable $v] eq $v}] [info exists $v]]; W244 destroy; set r} {1 0}
test {oo/244 slots: the slot objects} {lsort [info class instances oo::Slot]} {::oo::define::filter ::oo::define::mixin ::oo::define::superclass ::oo::define::variable ::oo::objdefine::filter ::oo::objdefine::mixin ::oo::objdefine::variable}
test {oo/244 slots: operations} {oo::class create SA244; oo::class create SB244; oo::class create SC244 {superclass SA244}; oo::define SC244 {superclass -append SB244; variable x; variable y; filter f; filter -append g}; set r [list [info class superclasses SC244] [info class variables SC244] [info class filters SC244]]; SA244 destroy; SB244 destroy; set r} {{::SA244 ::SB244} {x y} {f g}}
test {oo/244 slots: a class of a slot} {oo::class create SS244 {superclass oo::Slot; variable v; constructor {} {set v {a b}}; method Get {} {return $v}; method Set {l} {set v $l}; method v {} {return $v}}; SS244 create s244; s244 -append c; s244 d; set r [s244 v]; SS244 destroy; set r} {a b c d}
test {oo/244 slots: Get outside a definition} {catch {oo::define::filter Get} m; set m} {this command may only be called from within the context of an ::oo::define or ::oo::objdefine command}
test {oo/244 slots: a name resolves outside the definition} {namespace eval sn244 {oo::class create mixin; oo::class create b {mixin mixin}; info class mixins b}} ::sn244::mixin
test {oo/244 next names itself in a usage error} {oo::class create NA244 {method x y {}}; oo::class create NB244 {superclass NA244; method x y {next $y $y}}; catch {[NB244 new] x 1} m; NA244 destroy; set m} {wrong # args: should be "next y"}
test {oo/244 info class usage} {catch {info class call a} m; set m} {wrong # args: should be "info class call className methodName"}
test {oo/244 a command logs its trailing blanks} {proc p244 {} {error x   }; catch p244; lindex [split $::errorInfo \n] 2} {"error x   "}
test {oo/244 eval names the object in full} {oo::class create EV244 {export eval}; EV244 create ev244; catch {ev244 eval {error bar}}; set r [lindex [split $::errorInfo \n] 3]; EV244 destroy; set r} {    (in "::ev244 eval" script line 1)}
test {oo/244 empty superclass of a metaclass} {oo::class create M244 {superclass oo::class}; oo::define M244 superclass; set r [info class superclasses M244]; M244 destroy; set r} ::oo::class
test {oo/244 delete in a destructor and next after the end} {oo::class create D1 {method m {} {lappend ::r d1}}; oo::class create D2 {superclass D1; destructor {lappend ::r dtor [catch {rename [self] {}}]}; method m {} {rename [self] {}; lappend ::r [catch next m] $m}}; set ::r {}; [D2 new] m; D1 destroy; set ::r} {dtor 0 1 {no next method implementation}}
test {oo/244 a coroutine that returns fires its delete trace} {proc r244 {} {yield}; set ::r {}; coroutine c244 r244; trace add command c244 delete {apply {args {lappend ::r gone}}}; c244; set ::r} gone -needs coro
test {oo/244 an object that ends has no method for its namespace} {oo::class create P244 {method w {} {return w}; method mk {} {Q244 create q [self]}}; oo::class create Q244 {constructor {x} {oo::objdefine [self] forward rpc $x}; destructor {lappend ::r [catch {my rpc w} m] $m}}; set ::r {}; set o [P244 new]; $o mk; $o destroy; P244 destroy; Q244 destroy; set ::r} {1 {impossible to invoke method "w": no defined method or unknown method}} -notclsh {tclsh 8.6.14 crashes on a forward in the destructor}

test {oo/2383 myclass calls the class of the object} {oo::class create MC2383 {method m {} {myclass x}; self method x {} {return x}}; set r [[MC2383 new] m]; MC2383 destroy; set r} x -tcl 9.1
test {oo/2383 an object of a singleton cannot be destroyed} {oo::singleton create SG2383; set o [SG2383 new]; set r [list [catch {$o destroy} m] $m [expr {[SG2383 new] eq $o}]]; set r} {1 {may not destroy a singleton object} 1} -tcl 9.1
test {oo/2383 classvariable refuses an array element} {oo::class create CV2383 {method m {} {classvariable a(x)}}; catch {[CV2383 new] m} m; CV2383 destroy; set m} {bad variable name "a(x)": can't create a scalar variable that looks like an array element} -tcl 9.1
test {oo/2383 property refuses a name with a parenthesis} {oo::configurable create PR2383; catch {oo::define PR2383 property a(b)} m; PR2383 destroy; set m} {bad property name "a(b)": must not contain parentheses} -tcl 9.1
test {oo/2383 a break in a property getter is an error} {oo::configurable create PB2383 {property x -get {return -code break}}; catch {[PB2383 new] configure -x} m; PB2383 destroy; set m} {property getter for -x did a break} -tcl 9.1
test {oo/2383 Tcl 9.1 provides tcl::oo and TclOO 1.3.1} {list [package present tcl::oo] [package present TclOO] $::oo::version} {1.3.1 1.3.1 1.3} -tcl 9.1 -allow package
test {oo/2383 Tcl 8.6 provides TclOO 1.1.0} {list [catch {package present tcl::oo}] [package present TclOO]} {1 1.1.0} -tcl 8.6 -allow package
test {oo/2383 a prefix of a command of a definition namespace} {namespace eval fd2383 {proc sparkle {x} {return ok}}; oo::class create fc2383 {superclass oo::class; definitionnamespace fd2383}; fc2383 create f2383; set r [oo::define f2383 spar gorp]; f2383 destroy; fc2383 destroy; namespace delete fd2383; set r} ok -tcl 9.1 -allow package
test {the call chains of a class with many methods/1} {oo::class create Many; for {set i 0} {$i < 40} {incr i} {oo::define Many method m$i {} "return $i"}; Many create many1; Many create many2; set s 0; foreach o {many1 many2 many1} {for {set i 0} {$i < 40} {incr i} {incr s [$o m$i]}}; oo::define Many method m7 {} {return 1000}; list $s [many2 m7] [many1 m8] [Many destroy]} {2340 1000 8 {}}
test {the instances of a class keep their order after the end of many objects (ztcl#2469)} {oo::class create Ord2469; set os {}; for {set i 0} {$i < 200} {incr i} {lappend os [Ord2469 create ord$i]}; foreach o [lrange $os 0 149] {$o destroy}; ord170 destroy; ord199 destroy; set r [list [llength [info class instances Ord2469]] [lrange [info class instances Ord2469] 0 2] [lindex [info class instances Ord2469] end]]; Ord2469 create ordx; lappend r [lindex [info class instances Ord2469] end] [llength [info class instances Ord2469]]; Ord2469 destroy; list $r [info commands ord1*]} {{48 {::ord150 ::ord151 ::ord152} ::ord198 ::ordx 49} {}}
test {a copy of an object with a variable ends with its namespace (ztcl#2469)} {oo::class create CpA2469; oo::class create CpB2469 {superclass CpA2469}; oo::copy CpB2469; CpA2469 destroy; oo::class create CpF2469 {constructor {m} {variable v $m}; method <cloned> {from} {next $from}; method check {} {variable v; return $v}}; CpF2469 create cpf ok; oo::copy cpf cpb; set r [list [cpf check] [cpb check]]; CpF2469 destroy; lappend r [info commands cp*]} {ok ok {}}
test {an lset in a method keeps a value that an earlier call read (ztcl#2486)} {oo::class create Own2486 {variable l; constructor {} {set l {1 2 3}}; method w {} {lset l 0 x; return}; method get {} {return $l}; method g2 {} {set y $l; lset l 1 y; return $y}}; set k [Own2486 new]; set g [$k get]; $k w; set h [$k g2]; set r [list $g [$k get] $h]; Own2486 destroy; set r} {{1 2 3} {x y 3} {x 2 3}}
test {a method links its variables while its caller has names that wait (ztcl#2469)} {oo::class create Lz2469 {variable a b c; constructor {} {set a 1; set b 2; set c 3}; method outer {} {set r [my inner]; lappend r [lsort [info vars]] $b [my inner]}; method inner {} {incr a; set c x$a; return $a}}; set o [Lz2469 new]; set r [list [$o outer] [$o outer] [$o inner]]; Lz2469 destroy; set r} {{2 {a b c r} 2 3} {4 {a b c r} 2 5} 6}
test {a lookup by a built name finds a declared variable that waits (ztcl#2469)} {oo::class create Lw2469 {variable ab arr other; constructor {} {set ab 1; array set arr {k 5}}; method m {} {set n [string cat a b]; set e arr(k); set r [list [set $n] [set $e] [info exists missing] [info exists other]]; set fresh 2; lappend r [set fresh] [lsort [info vars]]}}; set o [Lw2469 new]; set r [list [$o m] [$o m]]; Lw2469 destroy; set r} {{1 5 0 0 2 {ab arr e fresh n other r}} {1 5 0 0 2 {ab arr e fresh n other r}}}
test {a private method stays private after the flag of its owner, also in a copy (ztcl#2469)} {oo::class create Pv2469 {method pub {} {list [my hid] [[self] hid]}; private method hid {} {return h}}; oo::class create Pw2469 {method p {o} {catch {$o hid} m; set m}}; set a [Pv2469 new]; set b [oo::copy $a]; oo::objdefine $a {private method own {} {return o}; method call {} {my own}}; set c [oo::copy $a]; set r [list [$a pub] [$b pub] [$c call] [catch {$c own}] [[Pw2469 new] p $a]]; Pv2469 destroy; Pw2469 destroy; set r} {{h h} {h h} o 1 {unknown method "hid": must be call, destroy or pub}} -tcl 9.1
# The fast path of a method call: each call starts with fresh locals,
# a recursive call keeps the frame of its caller, the declared
# variables link with the parameters, and `info frame` and the error
# trace name the method (ztcl#2469).
# A command that a new command replaces is deleted, as with rename.
set setup {oo::class create A {destructor {lappend ::log d [info commands ::a]}}; A create a; trace add command a delete {lappend ::log t;#}; set log {}}
test {the end of an object by proc} {proc a {} {}; list [info class instances A] $log} {{} {t d ::a}} -setup $setup
test {the end of an object by an alias} {interp alias {} a {} list; list [info class instances A] $log} {{} {t d ::a}} -setup $setup -allow interp
test {the end of an object by an ensemble} {namespace eval e {namespace ensemble create -command ::a}; list [info class instances A] $log} {{} {t d ::a}} -setup $setup
test {the end of an object by interp create} {interp create a; list [info class instances A] $log} {{} {t d ::a}} -setup $setup -allow interp
test {the end of an object by an import} {namespace eval q {proc a {} {}; namespace export a}; namespace import -force q::a; list [info class instances A] $log} {{} {t d ::a}} -setup $setup
test {the end of an object by coroutine} {coroutine a yield; list [info class instances A] $log} {{} {t d ::a}} -setup $setup -needs coro
test {the fast path of a method call (ztcl#2469)/1} {oo::class create Fm2469 {method m {a} {if {[info exists t]} {return seen}; set t $a; return $t}}; set o [Fm2469 new]; set r [list [$o m 1] [$o m 2] [$o m 3]]; Fm2469 destroy; set r} {1 2 3}
test {the fast path of a method call (ztcl#2469)/2} {oo::class create Fr2469 {method f {n} {if {$n <= 1} {return 1}; set k [my f [expr {$n - 1}]]; return [expr {$n * $k}]}}; set r [[Fr2469 new] f 10]; Fr2469 destroy; set r} 3628800
test {the fast path of a method call (ztcl#2469)/3} {oo::class create Fv2469 {variable sum; constructor {} {set sum 0}; method add {x y} {incr sum [expr {$x + $y}]; return $sum}}; set o [Fv2469 new]; set r [list [$o add 1 2] [$o add 3 4] [$o add 5 6]]; Fv2469 destroy; set r} {3 10 21}
test {the fast path of a method call (ztcl#2469)/4} {oo::class create Fi2469 {method m {a} {dict get [info frame 0] method}}; set o [Fi2469 new]; set r [list [$o m x] [$o m y]]; Fi2469 destroy; set r} {m m}
test {the fast path of a method call (ztcl#2469)/5} {oo::class create Fe2469 {method m {a} {error boom$a}}; set o [Fe2469 new]; catch {$o m 1}; catch {$o m 2} msg; set r [list $msg [string match {*method "m" line 1*} $::errorInfo]]; Fe2469 destroy; set r} {boom2 1}

# A definition command of the program asks for its class (ztcl#2633). The
# expected words are from tclsh 8.6.14.
test {info level -1 of a definition command of the program gives the call of oo::define (ztcl#2633)/1} {set seen {}; oo::class create C {mine 1}; oo::define C mine 2; oo::define C {mine 3}; set seen} {{::oo::define ::C {mine 1}} {oo::define C mine 2} {oo::define C {mine 3}}} -setup {proc ::oo::define::mine args {lappend ::seen [info level -1]}}
test {info level -1 of a definition command of the program gives the call of oo::define (ztcl#2633)/2} {set seen {}; oo::class create C; oo::define C self {mine 4}; oo::define C self mine 5; oo::define C {self {mine 6}; self mine 7}; oo::objdefine C mine 8; oo::objdefine C {mine 9}; set seen} {{::oo::define::self {mine 4}} {::oo::define::self mine 5} {self {mine 6}} {self mine 7} {oo::objdefine C mine 8} {oo::objdefine C {mine 9}}} -setup {proc ::oo::objdefine::mine args {lappend ::seen [info level -1]}}

# The root classes had no path to `next` (ztcl#2640).
test {next in a mixin of oo::class and of oo::object reaches the built-in method (ztcl#2640)/1} {oo::define oo::class self mixin W; set r [oo::class create Foo {method hi {} {return hi}}]; lappend r [[Foo new] hi]} {::Foo hi} -setup {oo::class create W {method create {name args} {next $name {*}$args}}}
test {next in a mixin of oo::class and of oo::object reaches the built-in method (ztcl#2640)/2} {oo::objdefine oo::object mixin N; list [string match ::oo::Obj* [oo::object new]] [set ::n]} {1 1} -setup {oo::class create N {method new args {incr ::n; next {*}$args}}}
