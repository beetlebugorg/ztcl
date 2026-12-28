# Tests of namespaces and ensembles, moved from src/tests.zig (ztcl#1682).
# The format and the options of `test` are at the top of src/testhost.zig.
# A name with /N is case N of the Zig test with that name.

# A proc of the name of an imported command replaces the command
# of each import, and its delete deletes them.
# An import of an import follows the import in the middle: its
# forget, its delete, and the delete of its namespace (ztcl#1471).
# A renamed import keeps the imports that came from it.
# ztcl#977: the behavior of tclsh 8.6 and 9.1.
test namespaces/1 {namespace current} ::
test namespaces/2 {namespace eval foo {namespace current}} ::foo
test namespaces/3 {namespace eval foo {namespace eval bar {namespace current}}} ::foo::bar
test namespaces/4 {namespace eval foo {proc f {} {return [namespace current]}}; foo::f} ::foo
test namespaces/5 {namespace eval foo {proc f {} {return 1}; proc g {} {f}}; ::foo::g} 1
test namespaces/6 {namespace eval foo {variable n 5; proc get {} {variable n; return $n}}; list [foo::get] $foo::n $::foo::n} {5 5 5}
test namespaces/7 {namespace eval foo {set count 0; proc bump {} {variable count; incr count}; bump; bump; set count}} 2
test namespaces/8 {namespace eval foo {set x 1}; set ::foo::x} 1
test namespaces/9 {set g 7; namespace eval foo {set g}} 7
test namespaces/10 {namespace eval foo {variable v 3}; info exists v} 0
test namespaces/11 {proc f {} {return global}; namespace eval foo {proc f {} {return inner}; proc call {} {f}}; list [f] [foo::call]} {global inner}
test namespaces/12 {namespace eval a::b {proc f {} {return ab}}; list [a::b::f] [namespace children ::a] [namespace parent ::a::b]} {ab ::a::b ::a}
test namespaces/13 {namespace eval foo {namespace export f; proc f {} {return 1}; proc g {} {}}; namespace import foo::*; list [f] [catch g]} {1 1}
test namespaces/14 {namespace eval a {namespace export f; proc f {} {return old}}; namespace eval b {namespace import ::a::f}; proc ::a::f {} {return new}; list [b::f] [namespace origin b::f]} {new ::a::f}
test namespaces/15 {namespace eval a {namespace export f; proc f {} {return old}}; namespace eval b {namespace import ::a::f}; proc ::a::f {} {}; rename ::a::f {}; info commands ::b::f} {}
test namespaces/16 {namespace eval a {namespace export f; proc f {} {return a}}; namespace eval b {namespace import ::a::f}; proc b::f {} {return b}; list [a::f] [b::f]} {a b}
test namespaces/17 {namespace eval a {namespace export f; proc f {} {return a}}; namespace eval b {namespace export f; namespace import ::a::f}; namespace eval c {namespace import ::b::f}; namespace eval b {namespace forget ::a::f}; list [info commands ::b::f] [info commands ::c::f] [a::f]} {{} {} a}
test namespaces/18 {namespace eval a {namespace export f; proc f {} {return a}}; namespace eval b {namespace export f; namespace import ::a::f}; namespace import ::b::f; namespace forget ::b::f; list [info commands ::f] [b::f]} {{} a}
test namespaces/19 {namespace eval a {namespace export f; proc f {} {return a}}; namespace eval b {namespace export f; namespace import ::a::f}; namespace eval c {namespace import ::b::f}; namespace import ::c::f; rename b::f {}; list [info commands ::c::f] [info commands ::f] [a::f]} {{} {} a}
test namespaces/20 {namespace eval a {namespace export f; proc f {} {return a}}; namespace eval b {namespace export f; namespace import ::a::f}; namespace eval c {namespace import ::b::f}; namespace delete b; list [info commands ::c::f] [a::f]} {{} a}
test namespaces/21 {namespace eval a {namespace export f; proc f {} {return a}}; namespace eval b {namespace export f; namespace import ::a::f}; namespace eval c {namespace import ::b::f}; namespace delete a; list [info commands ::b::f] [info commands ::c::f]} {{} {}}
test namespaces/22 {namespace eval a {namespace export f; proc f {} {return a}}; namespace eval b {namespace export f; namespace import ::a::f}; namespace eval c {namespace import ::b::f}; rename b::f b::g; rename b::g {}; info commands ::c::f} {}
test namespaces/23 {namespace eval e {namespace export a b; proc a {x} {return a$x}; proc b {} {return b}; proc hid {} {}; namespace ensemble create}; list [e a 1] [e b]} {a1 b}
test namespaces/24 {namespace eval e {namespace export a b; proc a {} {}; proc b {} {}; namespace ensemble create}; e zz} -error {unknown or ambiguous subcommand "zz": must be a, or b}
test namespaces/25 {namespace eval e {proc impl {x} {return i$x}; namespace ensemble create -map {go impl}}; e go 5} i5
test namespaces/26 {namespace eval e {proc f {} {}; namespace ensemble create -map {x f y {f 1} z ::g}}; namespace ensemble configure e -map} {x ::e::f y {::e::f 1} z ::g}
test namespaces/27 {namespace eval a {proc f {} {}}; set r {}; trace add command a::f delete {apply {{o n op} {lappend ::r $o $op}}}; namespace delete a; set r} {::a::f delete}
test namespaces/28 {namespace eval e {proc one {} {return 1}; namespace ensemble create -command ::ee -subcommands {one}}; list [ee one] [namespace ensemble exists ee] [namespace ensemble exists set]} {1 1 0}
test namespaces/29 {namespace eval foo {proc f {} {return 1}}; namespace delete foo; list [namespace exists foo] [catch {foo::f}]} {0 1}
test namespaces/30 {list [namespace qualifiers ::a::b::c] [namespace tail ::a::b::c] [namespace tail x]} {::a::b c x}
test namespaces/31 {namespace eval foo {proc f {} {return 1}}; namespace which foo::f} ::foo::f
test namespaces/32 {namespace eval foo {variable x 9}; proc p {} {namespace upvar ::foo x y; return $y}; p} 9
test namespaces/33 {namespace eval foo {namespace code {set z}}} {::namespace inscope ::foo {set z}}
test namespaces/34 {namespace eval ::foo::bar {}; proc ::foo::bar::f {} {return [namespace current]}; foo::bar::f} ::foo::bar
test namespaces/35 {proc ::nons::p {} {}} -error {can't create procedure "::nons::p": unknown namespace}
test namespaces/36 {catch {proc nons::p {} {}} m o; dict get $o -errorcode} {TCL VALUE COMMAND}
test namespaces/37 {proc rp {} {namespace current}; namespace eval nn {}; rename rp nn::rp; nn::rp} ::nn
test namespaces/38 {catch {return -level 0 -foo 1 x} m o; set o} {-foo 1 -code 0 -level 0}
test namespaces/39 {proc rf {} {return -foo 1 x}; catch rf m o; set o} {-foo 1 -code 0 -level 0}
test namespaces/40 {catch {return -code error -foo 1 x} m o; set o} {-foo 1 -code 1 -level 1 -errorcode NONE}
test namespaces/41 {return -options {a 1 b} x} -error {expected dict but got "a 1 b"}
test namespaces/42 {return -options x -level 0} -error {bad -options value: expected dictionary but got "x"}
test namespaces/43 {namespace eval d1 {}; catch {namespace delete d1 nope}; namespace exists d1} 1
test namespaces/44 {catch {namespace delete nope} m o; dict get $o -errorcode} {TCL LOOKUP NAMESPACE nope}
test namespaces/45 {namespace upvar ::nope x y} -error {namespace "::nope" not found}
test namespaces/46 {namespace eval x {namespace children nope}} -error {namespace "nope" not found in "::x"}
test namespaces/47 {namespace eval e2 {proc x {} {}; namespace ensemble create}; namespace ensemble configure e2 -namespace ::} -error {option -namespace is read-only}
test namespaces/48 {namespace ensemble create -command ee -namespace ::} -error {bad option "-namespace": must be -command, -map, -parameters, -prefixes, -subcommands, or -unknown}
test namespaces/49 {namespace eval e1 {proc sub {} {return e1}; namespace ensemble create -map {s sub}}; proc ::sub {} {return g}; set a [e1 s]; namespace ensemble configure e1 -map {s sub}; list $a [e1 s]} {e1 g}
test namespaces/50 {proc g1 {} {global a(b)}; g1} -error {bad variable name "a(b)": can't create a scalar variable that looks like an array element}
test namespaces/51 {proc g7 {} {global ::nope::x}; g7} -error {can't access "::nope::x": parent namespace doesn't exist}
test namespaces/52 {namespace eval vv {variable a(b)}} -error {can't define "a(b)": name refers to an element in an array}
test namespaces/53 {proc pp {} {upvar 1 x y(z)}; pp} -error {bad variable name "y(z)": can't create a scalar variable that looks like an array element}
test namespaces/54 {namespace eval vn {variable}} {}
test namespaces/55 {set tv 1; trace add variable tv {write unset} list; trace vinfo tv} {{wu list}}
test namespaces/56 {set tv 1; trace add variable tv write list; trace vdelete tv w list; trace info variable tv} {}
test namespaces/57 {array set a {}; catch {unset a(q)} m o; list $m [dict get $o -errorcode]} {{can't unset "a(q)": no such element in array} {TCL LOOKUP ELEMENT q}}
test namespaces/58 {set s 1; catch {unset s(q)} m o; list $m [dict get $o -errorcode]} {{can't unset "s(q)": variable isn't array} {TCL LOOKUP VARNAME s}}
test namespaces/59 {proc u1 {} {unset x}; catch u1 m o; dict get $o -errorcode} {TCL UNSET VARNAME}
test namespaces/60 {catch {upvar 99 x y} m o; dict get $o -errorcode} {TCL LOOKUP LEVEL 99}
test namespaces/61 {catch {rename set puts} m o; dict get $o -errorcode} {TCL OPERATION RENAME TARGET_EXISTS}
test namespaces/62 {catch {rename nosuch x} m o; dict get $o -errorcode} {TCL LOOKUP COMMAND nosuch}
test namespaces/63 {proc ::gf {} {return gf}; namespace export gf; namespace eval gg {namespace import ::gf; gf}} gf
test namespaces/64 {namespace eval foo {proc f {} {return 1}}; rename foo::f foo::g; foo::g} 1

test {info default and info args in a namespace/1} {proc p {a {b 5}} {}; list [info default p b v] $v [info default p a w] $w} {1 5 0 {}}
test {info default and info args in a namespace/2} {namespace eval n {proc q {x y} {}}; info args n::q} {x y}

test {recursion through subst, an ensemble, and unknown stays bounded/1} {set s {[subst $s]}; catch {subst $s} m; set m} {too many nested evaluations (infinite loop?)}
test {recursion through subst, an ensemble, and unknown stays bounded/2} {namespace ensemble create -command e1 -map {a {e1 a}}; catch {e1 a} m; set m} {too many nested evaluations (infinite loop?)}
test {recursion through subst, an ensemble, and unknown stays bounded/3} {proc unknown args {nosuch2 x}; catch {nosuch1} m; set m} {too many nested evaluations (infinite loop?)}

test {an ensemble with no map finds an exact subcommand with one lookup/1} {namespace eval ::e {
    namespace export a* b
    namespace ensemble create
    proc alpha {x} {return alpha:$x}
    proc alps {x} {return alps:$x}
    proc b {} {return b}
    proc hidden {} {return hidden}
    namespace eval sub { proc deep {} {return deep} }
}
set r {}
foreach s {{e alpha 1} {e alps 2} {e b} {e alph 3} {e al 4} {e hidden} {e sub::deep} {e {}} {e nope}} {
    lappend r [catch $s m] $m
}
rename ::e::b {}
lappend r [catch {e b} m] $m
proc ::e::b {} {return newb}
lappend r [catch {e b} m] $m
namespace eval ::e { namespace export hidden }
lappend r [catch {e hidden} m] $m
namespace ensemble configure e -subcommands {alpha hidden}
lappend r [catch {e b} m] $m [catch {e hidden} m] $m
namespace ensemble configure e -subcommands {} -map {b ::e::alps}
lappend r [catch {e b 9} m] $m [catch {e alpha 1} m] $m
join $r |} {0|alpha:1|0|alps:2|0|b|0|alpha:3|1|unknown or ambiguous subcommand "al": must be alpha, alps, or b|1|unknown or ambiguous subcommand "hidden": must be alpha, alps, or b|1|unknown or ambiguous subcommand "sub::deep": must be alpha, alps, or b|1|unknown or ambiguous subcommand "": must be alpha, alps, or b|1|unknown or ambiguous subcommand "nope": must be alpha, alps, or b|1|unknown or ambiguous subcommand "b": must be alpha, or alps|0|newb|0|hidden|1|unknown or ambiguous subcommand "b": must be alpha, or hidden|0|hidden|0|alps:9|1|unknown or ambiguous subcommand "alpha": must be b}
# A call with an exact name does not pay for a walk of the command
# table: with 5,000 other commands, 100 calls use few compute units.
test {an ensemble with no map finds an exact subcommand with one lookup/2} {for {set i 0} {$i < 100} {incr i} {set v [e alpha $i]}; set v} alpha:99 -limit 3000 -setup {for {set j 0} {$j < 5000} {incr j} {proc p$j {} {}}; namespace ensemble configure e -map {}} -interp same

# As Tcl (namespace-50.*): the target and the parameters that the
# ensemble inserted become the name of the ensemble, its parameters,
# and the full name of the subcommand.
# The error of a command that the target runs keeps its message.
test {ensembles: a wrong # args of the target has the words of the call/1} {namespace ensemble create -command a -map {b {bb foo}}; proc bb {c d {e f} args} {}; a b} -error {wrong # args: should be "a b d ?e? ?arg ...?"}
test {ensembles: a wrong # args of the target has the words of the call/2} {namespace ensemble create -command a2 -map {b {string is}}; a2 b boolean} -error {wrong # args: should be "a2 b class ?-strict? ?-failindex var? str"}
test {ensembles: a wrong # args of the target has the words of the call/3} {proc bar {ev} {}; namespace ensemble create -command launch -map {event bar}; launch ev} -error {wrong # args: should be "launch event ev"}
test {ensembles: a wrong # args of the target has the words of the call/4} {proc target {x y} {}; namespace ensemble create -command e2 -map {s2 target}; namespace ensemble create -command e1 -map {s1 e2} -parameters foo; e1 s s1 a} -error {wrong # args: should be "e1 s2 s1 x y"}
test {ensembles: a wrong # args of the target has the words of the call/5} {proc t2 {} {}; namespace ensemble create -command e3 -map {s t2} -parameters {{a b}}; e3} -error {wrong # args: should be "e3 {a b} subcommand ?arg ...?"}
test {ensembles: a wrong # args of the target has the words of the call/6} {proc inner {} {set}; namespace ensemble create -command e4 -map {go inner}; e4 go} -error {wrong # args: should be "set varName ?newValue?"}

# As Tcl (namespace-46.6): the map names the target in the namespace
# of the ensemble, and the target runs in the namespace of the caller.
test {ensembles: the target runs in the namespace of the caller/1} {namespace eval ns {namespace ensemble create -map {to ::rename}}; ns to ns foo; foo to foo bar; list [info commands foo] [info commands bar] [info commands ns::*]} {{} bar {}}
test {ensembles: the target runs in the namespace of the caller/2} {namespace eval m {proc here {} {namespace current}; namespace ensemble create -map {h here w {::namespace current}}}; list [m h] [m w]} {::m ::}

# As Tcl (namespace-47.5): the first word after the handler is the
# full name of the ensemble, as typed or not.
test {ensembles: the unknown handler gets the full name of the ensemble/1} {proc h {args} {set ::got $args; list}; namespace ensemble create -command foo -map {} -unknown h; catch {foo bar}; set got} {::foo bar}
test {ensembles: the unknown handler gets the full name of the ensemble/2} {namespace eval q {proc h {args} {set ::got2 $args; list}; namespace ensemble create -command e -map {} -unknown ::q::h}; catch {q::e x}; set got2} {::q::e x}
test {namespaces/244 colon runs} {list [namespace eval :::n244a::::b {namespace current}] [namespace eval n244b:::::c {namespace current}] [namespace children ::n244a]} {::n244a::b ::n244b::c ::n244a::b}
test {namespaces/244 delete takes the ensemble} {namespace eval n244e {namespace export x; proc x {} {}; namespace ensemble create}; rename n244e e244; namespace delete n244e; info commands e244} {}
test {namespaces/244 delete takes the exports} {namespace eval n244x {namespace export x*}; namespace delete n244x; namespace eval n244x {namespace export}} {}
test {namespaces/244 delete takes the namespace from a path} {namespace eval n244p {}; namespace eval n244q {namespace path ::n244p}; namespace delete n244p; namespace eval n244q {namespace path}} {}
test {namespaces/244 empty name} {namespace eval n244y {catch {namespace eval {} {}} m; set m}} {can't create namespace "": only global namespace can have empty name}
test {namespaces/244 global unknown handler} {proc ::u244 args {return "U $args"}; namespace eval :: {namespace unknown ::u244}; set r [namespace eval n244u {nosuch244 a}]; namespace eval :: {namespace unknown {}}; set r} {U nosuch244 a}
test {namespaces/244 unknown handler error} {namespace eval n244h {namespace export {[a-z]*}; proc Magic {e s args} {return -code break}; namespace ensemble create -unknown ::n244h::Magic}; catch {n244h spong} m; list $m $::errorInfo} {{unknown subcommand handler returned bad code: break} {unknown subcommand handler returned bad code: break
    result of ensemble unknown subcommand handler: ::n244h::Magic ::n244h spong
    invoked from within
"n244h spong"}}
test {namespaces/244 configure of no command} {catch {namespace ensemble configure nosuch244} m; set m} {unknown command "nosuch244"}
test {namespaces/244 delete of the global namespace} {interp create c244; c244 eval {namespace delete ::}; catch {c244 eval {set a 1}} r; interp delete c244; set r} {invalid command name "set"} -allow interp
test {namespaces/2072 set of a relative name makes no nested namespace} {namespace eval n2072::find {}; namespace eval n2072::panel {}; proc n2072::panel::w {} {set n2072::find::q 2}; list [catch n2072::panel::w m] $m $::errorCode [namespace exists ::n2072::panel::n2072]} {1 {can't set "n2072::find::q": parent namespace doesn't exist} {TCL LOOKUP VARNAME n2072::find::q} 0}
test {namespaces/2072 variable of a relative name in a proc and in a namespace body} {namespace eval n2072b::a {}; proc n2072b::t {} {variable n2072b::a::y 3}; list [catch n2072b::t m] $m [catch {namespace eval n2072b {variable n2072b::a::y 3}} m2] $m2} {1 {can't access "n2072b::a::y": parent namespace doesn't exist} 1 {can't define "n2072b::a::y": parent namespace doesn't exist}}
test {namespaces/2072 incr reads first} {namespace eval n2072c {}; list [catch {namespace eval n2072c {incr zz::i}} m] $m} {1 {can't read "zz::i": parent namespace doesn't exist}}
test {namespaces/2072 global of a relative name is from the global namespace} {namespace eval n2072d::b {}; proc n2072d::t {} {global n2072d::b::g; set g 2}; n2072d::t; set ::n2072d::b::g} 2
test {namespaces/2072 global in a namespace body does nothing} {namespace eval n2072e::b {}; namespace eval n2072e {global n2072e::b::g; set g 1}; list [info exists ::n2072e::b::g] [info exists ::n2072e::g]} {0 1}
# A renamed import runs in the namespace of its origin, as constraints.tcl
# of Tk needs for `namespace code` in a proc of `Export`.
test namespaces/65 {namespace eval a {namespace eval b {namespace export s; proc s {} {namespace current}}}; namespace eval a {namespace import ::a::b::s; rename s s2}; list [a::s2] [a::b::s] [namespace origin a::s2]} {::a::b ::a::b ::a::b::s}
# A deleted namespace runs the unset traces of its variables, with the
# full name, after the namespace is gone, as tclsh 8.6 does; ttk/entry.test
# of Tk needs it for a -textvariable of a deleted namespace.
test {namespaces/nsu unset traces run at namespace delete} {set ::nsu {}; namespace eval nsu1 {variable v 1}; trace add variable nsu1::v unset {apply {{n1 n2 op} {lappend ::nsu $n1 $op [namespace exists ::nsu1]}}}; namespace delete nsu1; list $::nsu [info exists nsu1::v]} {{::nsu1::v unset 0} 0}
# `interp create` with no name checks the name in the current namespace
# (#2222). The proc interp0 of the namespace stays.
test {namespaces/ic interp create with no name keeps ns::interp0} {namespace eval icn {proc interp0 {} {return keep}; set c [interp create]; list $c [interp0]}} {interp1 keep} -allow interp
test {namespaces/import traces: an import has its own rename and delete traces (namespace-56.6)} {set ::res {}; proc ::on {args} {lappend ::res $args}; namespace eval it1 {namespace export *; proc p1 {} {}; trace add command p1 delete ::on}; namespace eval it2 {namespace import ::it1::p1; trace add command p1 {delete rename} ::on}; set i [list [trace info command ::it1::p1] [trace info command ::it2::p1]]; namespace delete it1; list $i $::res} {{{{delete ::on}} {{{rename delete} ::on}}} {{::it1::p1 {} delete} {::it2::p1 {} delete}}}
test {namespaces/import traces: namespace forget runs the delete trace of the import} {set ::res {}; proc ::on {args} {lappend ::res $args}; namespace eval it3 {namespace export *; proc f {} {}}; namespace eval it4 {namespace import ::it3::f; trace add command f delete ::on; namespace forget ::it3::f}; set ::res} {{::it4::f {} delete}}
# A proc that replaces a command of a namespace that its own script deleted
# makes the namespace again, as in Tcl (basic-15.3, Tcl bug 24d7f1a695). A
# proc with a new name ends with the old namespace.
test {namespaces/revive a proc of a deleted running namespace makes it again} {namespace eval rv1 {proc p {} {}; namespace delete [namespace current]; proc p {} {}; proc q {} {}}; list [namespace exists rv1] [lsort [info procs ::rv1::*]]} {1 ::rv1::p} -tcl 9.1

# The delete of a command that a new command replaces.
test {the end of a child by a new command} {
    set out {}
    foreach s {{proc c {} {}} {interp alias {} c {} list} {namespace eval e {namespace ensemble create -command ::c}}} {
        interp create c; eval $s; lappend out [interp children]; rename c {}
    }
    set out
} {{} {} {}} -allow interp
test {the delete of an import of a child leaves the child} {
    interp create c
    namespace export c
    namespace eval q {namespace import ::c}; rename q::c {}; set out [interp children]
    namespace eval q {namespace import ::c}; proc q::c {} {}; lappend out [interp children]
    namespace eval q {namespace import -force ::c}; namespace delete q; lappend out [interp children]
} {c c c} -allow interp
test {a delete trace that deletes the interpreter of the new alias} {
    interp create c
    interp alias c die {} interp delete c
    c eval {proc a {} {}; trace add command a delete {die ;#}}
    list [interp alias c a {} list] [interp children]
} {a {}} -allow interp
test {a delete trace that deletes the target of the new alias} {
    interp create c
    proc a {} {}; trace add command a delete {interp delete c ;#}
    list [catch {interp alias {} a c list} m] $m [info commands a]
} {1 {cannot define or rename alias "a": interpreter deleted} {}} -allow interp -tclsh 8.6.16

# The traces of a hidden command, and of one with a new name.
test {a command that interp expose gives a new name} {
    proc x {} {}; trace add command x delete {lappend ::log}
    interp hide {} x; interp expose {} x y; rename y {}; set log
} {::y {} delete} -allow interp
test {the execution traces of a hidden command} {
    proc x {} {return r}; trace add execution x {enter leave} {lappend ::log}
    interp hide {} x; list [interp invokehidden {} x] $log
} {r {x enter x 0 r leave}} -allow interp
test {the end of an alias takes its imports away (dyn-10) 8.6} {interp alias {} n::x {} list A; namespace eval n {namespace export x}; namespace eval im {namespace import ::n::x}; set r [im::x]; interp alias {} n::x {}; list $r [info commands n::x] [info commands im::x]} {A {} {}} -tcl 8.6 -allow interp
test {the end of an alias takes its imports away (dyn-10) 9.1} {interp alias {} n::x {} list A; namespace eval n {namespace export x}; namespace eval im {namespace import ::n::x}; set r [im::x]; interp alias {} n::x {}; list $r [info commands n::x] [info commands im::x]} {A {} {}} -tcl 9.1 -allow interp
