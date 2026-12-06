# Tests of scripts with a capability (-allow), moved from src/tests.zig (ztcl#1682).
# The format and the options of `test` are at the top of src/testhost.zig.
# A name with /N is case N of the Zig test with that name.

test {the opt package of the Tcl library} {package require opt
::tcl::OptProc p {{x -string "a word"} {-flag} {?n? 3 "a count"}} {list $x $flag $n}
list [package present opt] [p a] [p b -FL 4] [catch {p -x}]} {0.4.9 {a 0 3} {b 1 4} 1} -allow package

# The first call loads the package through auto_index.
test {the safe package of the Tcl library} {set c [safe::interpCreate -accessPath {/a /b}]
set r [interp eval $c {set auto_path}]
lappend r [interp eval $c {expr {6 * 7}}] [catch {interp eval $c {source /etc/passwd}}]
lappend r [catch {interp eval $c {file exists /}} m] $m
safe::interpDelete $c
lappend r [interp exists $c]
lrange $r 0 end} {{$p(:0:)} {$p(:1:)} 42 1 1 {not allowed to invoke subcommand exists of file} 0} -allow package,interp -notclsh {the child of tools/unit-tclsh.tcl cannot source init.tcl}

test {package provides Tcl at the patch level} {list [expr {[package require Tcl 8.6] eq $tcl_patchLevel}] [catch {package require Tcl 9}] [expr {"Tcl" in [package names]}]} {1 1 1} -allow package

test {a child that deletes itself through an alias stays safe/1} {c eval {proc p {} {set x [k]; return $x}; p}} done -allow interp -setup {interp create c; proc kill {} {interp delete c; return done}; interp alias c k {} kill} -ztcl {tclsh gives an error for the eval in the deleted interpreter}
test {a child that deletes itself through an alias stays safe/2} {interp exists c} 0 -allow interp -interp same

test {fileevent names an event by a unique prefix, as in Tcl} {lassign [chan pipe] r w
fileevent $r read {set x 1}
fileevent $w w {}
set out [list [fileevent $r readable] [fileevent $w writable] [catch {fileevent $r {}} m o] $m [dict get $o -errorcode]]
close $r; close $w
set out} {{set x 1} {} 1 {bad event name "": must be readable or writable} {TCL LOOKUP INDEX {event name} {}}} -allow channels,event -ztcl {tclsh calls the empty name ambiguous}

# The results come from tclsh 8.6.16 (io-4.2 and io-2.4).
test {channels: line buffering writes a line that ends in cr, and keeps a part line after a full buffer (#244)} {proc sink {cmd c args} {
    switch $cmd {
        initialize {return {initialize finalize watch write}}
        write {append ::out [lindex $args 0]; return [string length [lindex $args 0]]}
    }
}
set r {}
set ::out ""
set c [chan create write sink]
fconfigure $c -buffering line -translation cr
puts $c abcde
lappend r $::out
close $c
set ::out ""
set c [chan create write sink]
fconfigure $c -buffering line -translation lf -buffersize 16
puts -nonewline $c "abcdefg\nhijklmnopqrstuvwxyz"
lappend r $::out
close $c
string map [list \r <CR> \n <LF>] $r} {{abcde<CR>} {abcdefg<LF>hijklmno}} -allow channels

# The calls come from tclsh 8.6.16 (iortrans-6.1, 7.1, and 2.19).
test {channels: a transform calls limit?, clear on a write, and drain and flush at a close (#244)} {proc src {cmd c args} {
    switch $cmd {
        initialize {return {initialize finalize watch read write}}
        read {set n [lindex $args 0]; set d [string range $::data 0 [expr {$n-1}]]; set ::data [string range $::data $n end]; return $d}
        write {return [string length [lindex $args 0]]}
    }
}
proc xf {cmd h args} {
    if {$cmd eq "initialize"} {return {initialize finalize limit? clear drain flush read write}}
    lappend ::log $cmd
    switch $cmd { limit? {return 4} read {return [lindex $args 0]} write {return [lindex $args 0]} }
}
set ::data "abcdefghij"
set ::log {}
set c [chan push [chan create {read write} src] xf]
set r [read $c 6]
puts -nonewline $c x; flush $c
close $c
list $r $::log} {abcdef {limit? read limit? read clear write drain flush finalize}} -allow channels

# The results come from tclsh 8.6.16 (package-11.x, 15.4, init-3.0).
test {package: vsatisfies pads a stable bound with a0, prefer stays latest, and a:::b names a::b (#244)} {set r {}
foreach {v req} {5.0a0 5.0 8.5b1 8.5- 3.0a1 2 8.5b1 8.5-8.5 8.5 8.5a0-8.5.0} {
    lappend r [package vsatisfies $v $req]
}
lappend r [package prefer latest] [package prefer stable]
namespace eval a {proc b {} {return ok}}
lappend r [a:::b] [namespace which a:::b]
set auto_index(foo:::bar::blah) {namespace eval foo {namespace eval bar {proc blah {} {return 1}}}}
lappend r [foo:::bar::blah]} {1 1 0 0 0 latest latest ok ::a::b 1} -allow package
