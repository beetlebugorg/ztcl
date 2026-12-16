# Tests of `namespace delete` with running frames (Tcl_DeleteNamespace).

test {ns delete/1 link in a global proc does not keep the variable} {proc p {} {namespace eval ::ns4 {variable q 7}; upvar #0 ::ns4::q q; namespace delete ::ns4; info exists q}; p} 0
test {ns delete/2 variable link does not keep it} {namespace eval c {variable v 1}; proc p2 {} {variable ::c::v; namespace delete ::c; info exists v}; p2} 0
test {ns delete/3 active namespace keeps the variable} {namespace eval ns5 {variable w 5; proc d {} {variable w; namespace delete ::ns5; info exists w}}; ns5::d} 1
test {ns delete/4 a leaf delete drops the namespace from each path} {namespace eval pa {}; namespace eval pb {}; namespace eval pc {namespace path {::pa ::pb}}; namespace delete pa; namespace eval pc {namespace path}} ::pb
test {ns delete/5 a delete of a tree drops each of its namespaces from each path} {namespace eval qa {namespace eval kid {}; proc f {} {}}; namespace eval qb {}; namespace eval qc {namespace path {::qa ::qb ::qa::kid}}; namespace delete qa; namespace eval qc {namespace path}} ::qb
test {ns delete/6 a path with no deleted namespace stays the same} {namespace eval ra {}; namespace eval rc {namespace path {::ra}}; namespace eval rd {}; namespace delete rd; namespace eval rc {namespace path}} ::ra
test {ns delete/7 a running namespace keeps its commands, which its full name does not find (#2383)} {namespace eval d7 {proc p {} {return p}; namespace delete [namespace current]; list [p] [catch {::d7::p}] [info commands ::d7::*]}} {p 1 {}}
test {ns delete/8 the commands go when the script leaves the namespace (#2383)} {namespace eval d7b {proc p {} {}; namespace delete [namespace current]}; list [info commands ::d7b::*] [namespace exists d7b]} {{} 0}
test {ns delete/9 a proc in a running deleted namespace, and the delete trace at its end (#2383)} {namespace eval d8 {proc p {} {}; trace add command p delete {apply {args {lappend ::log del}}}; set ::log {}; namespace delete [namespace current]; proc r {} {return r}; list [r] $::log}} {r {}}
test {ns delete/10 tailcall in a deleted namespace (tailcall-14.1)} {namespace eval d9 {proc t args {tailcall [namespace current] $args}; namespace delete [namespace current]; catch t m; set m}} {namespace "::d9" not found}
