# Tests of `namespace delete` with running frames (Tcl_DeleteNamespace).

test {ns delete/1 link in a global proc does not keep the variable} {proc p {} {namespace eval ::ns4 {variable q 7}; upvar #0 ::ns4::q q; namespace delete ::ns4; info exists q}; p} 0
test {ns delete/2 variable link does not keep it} {namespace eval c {variable v 1}; proc p2 {} {variable ::c::v; namespace delete ::c; info exists v}; p2} 0
test {ns delete/3 active namespace keeps the variable} {namespace eval ns5 {variable w 5; proc d {} {variable w; namespace delete ::ns5; info exists w}}; ns5::d} 1
