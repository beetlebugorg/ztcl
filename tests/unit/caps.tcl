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
lrange $r 0 end} {{$p(:0:)} {$p(:1:)} 42 1 1 {not allowed to invoke subcommand exists of file} 0} -allow package,interp -notclsh {the child of tools/suite/unit-tclsh.tcl cannot source init.tcl}

test {package provides Tcl at the patch level} {list [expr {[package require Tcl 8.6] eq $tcl_patchLevel}] [catch {package require Tcl 9}] [expr {"Tcl" in [package names]}]} {1 1 1} -allow package

test {a child that deletes itself through an alias stays safe/1} {c eval {proc p {} {set x [k]; return $x}; p}} -error {attempt to call eval in deleted interpreter} -allow interp -setup {interp create c; proc kill {} {interp delete c; return done}; interp alias c k {} kill}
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

# The small `package` of an interpreter with no capability compares
# version numbers. Each subcommand that loads or finds code stays closed.
test {package: vcompare and vsatisfies need no capability} {set r {}
lappend r [package vcompare 1.2 1.10] [package vcompare 1.0 1] [package vcompare 2.0 2b1]
lappend r [package vsatisfies 8.6.16 8.5] [package vsatisfies 9.1 8.5] [package vsatisfies 9.1 8.5-]
lappend r [catch {package vcompare 1.x 2} m o] $m [dict get $o -errorcode]} {-1 0 1 1 0 1 1 {expected version number but got "1.x"} {TCL VALUE VERSION}}
test {package: forget, ifneeded, prefer, unknown, and files need the capability package} {set r {}
foreach call {{forget a} {ifneeded a 1 {}} prefer unknown {files a}} {lappend r [catch {package {*}$call}]}
set r} {1 1 1 1 1} -ztcl {tclsh has the full package}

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

# The results come from tclsh 8.6.16.
test {unload checks its words as tclsh 8.6 does and unloads nothing (#244)} {set r {}
foreach c {unload {unload {}} {unload {} Unknown} {unload -nocomplain {} Unknown} {unload x.so}} {
    lappend r [catch $c m] $m
}
set r} {1 {wrong # args: should be "unload ?-switch ...? fileName ?packageName? ?interp?"} 1 {must specify either file name or package name} 1 {package "Unknown" is loaded statically and cannot be unloaded} 0 {} 1 {file "x.so" has never been loaded}} -allow package

test {interp: alias tokens, loops, rewritten usage, hide checks, and invokehidden options as in tclsh 8.6 (#244)} {set r {}
interp create a
lappend r [catch {interp alias {} l {} l} m] $m
interp alias a foo a bar
a eval {rename foo zop}
lappend r [interp aliases a] [catch {interp alias a nosuch {}} m] $m
proc setx x {set x}
interp alias {} sx {} setx
lappend r [catch {sx 1 2} m] $m
a eval {namespace eval n {proc x {} {}}}
lappend r [catch {interp hide a n::x} m] $m [catch {interp hide a n::x x} m] $m
interp hide a set
a invokehidden -namespace n set v 1
lappend r [a eval {info exists n::v}] [catch {a aliases x} m] $m} {1 {cannot define or rename alias "l": would create a loop} foo 1 {alias "nosuch" not found} 1 {wrong # args: should be "sx x"} 1 {cannot use namespace qualifiers in hidden command token (rename)} 1 {can only hide global namespace commands (use rename then hide)} 1 1 {wrong # args: should be "a aliases"}} -allow interp

test {interp eval passes return codes on, codes are signed, and interp debug only turns on (#244)} {set r {}
interp create a
for {set code -1} {$code <= 5} {incr code} {lappend r [catch {interp eval a return -code $code} m]}
proc rneg {} {return -code 4294967295 hi}
lappend r [catch rneg m] $m
lappend r [catch {interp eval a {return -code return x}} m o] $m [dict get $o -level]
lappend r [interp debug a] [interp debug a -frame 1] [interp debug a -frame 0]
lappend r [catch {interp c} m] $m} {-1 0 1 2 3 4 5 -1 hi 2 x 1 {-frame 0} 1 1 1 {ambiguous option "c": must be alias, aliases, bgerror, cancel, children, create, debug, delete, eval, exists, expose, hide, hidden, issafe, invokehidden, limit, marktrusted, recursionlimit, slaves, share, target, or transfer}} -allow interp -ztcl {ztcl has no interp share or transfer}

test {interp invokehidden -global runs at level 1, and the later of -global and -namespace wins (#244)/1} {list [interp invokehidden g -global info level] [interp invokehidden g -namespace foo info level]} {1 1} -allow interp -setup {interp create g; interp hide g namespace; interp hide g info; interp hide g set}

test {interp invokehidden -global runs at level 1, and the later of -global and -namespace wins (#244)/2} {interp invokehidden g -global set gx 1; list [interp invokehidden g -namespace foo -global namespace current] [interp invokehidden g -global -namespace foo namespace current] [interp invokehidden g set ::gx]} {:: ::foo 1} -allow interp -interp same


# The results come from tclsh 8.6.16, and from Tcl 9.1 for the cases of -tcl 9.1.
test {return takes each code of 32 bits with a sign and wraps it, as tclsh 8.6 does (#244)} {proc r c {return -code $c x}
set out {}
foreach c {-2147483649 -4294967295 -4294967296 4294967296} {lappend out [catch {r $c} m]}
set out} {2147483647 1 1 1} -tcl 8.6

test {interp target, hidden aliases, and the delete of the command of a child follow tclsh (#244)} {set out {}
interp create x1; x1 eval interp create x2
interp create y1; y1 eval interp create y2
interp alias {x1 x2} xc {y1 y2} yc
lappend out [interp target {x1 x2} xc]
interp create a
a alias bar bar
a hide bar
lappend out [interp aliases a] [interp hidden a]
a alias bar {}
lappend out [interp aliases a] [interp hidden a]
rename a {}
lappend out [interp exists a]
interp create b
proc b {} {}
lappend out [interp exists b]
interp create c
lappend out [catch {interp alias {} c c eval} m] $m [interp exists c]
lappend out [catch {interp recursionlimit x1 [expr {wide(1)<<32}]} m] $m
lappend out [catch {interp recursionlimit x1 1 2} m] $m
lappend out [interp eval x1 {lsort [array names tcl_platform]}] [interp eval x1 {set tcl_interactive}]
set s [interp create -safe]
lappend out [lsort [interp eval $s {array names tcl_platform}]]} {{y1 y2} bar bar {} {} 0 0 1 {cannot define or rename alias "c": interpreter deleted} 0 1 {integer value too large to represent} 1 {wrong # args: should be "interp recursionlimit path ?newlimit?"} {byteOrder engine machine os osVersion pathSeparator platform pointerSize user wordSize} 0 {byteOrder engine pathSeparator platform pointerSize wordSize}} -allow interp -ztcl {a threaded tclsh has tcl_platform(threaded)}

test {Tcl 9.1 takes no return code below -2147483648, and a recursion limit past 32 bits (#244)} {proc r c {return -code $c x}
interp create m
list [catch {r -2147483648}] [catch {r -2147483649} m] $m [catch {interp recursionlimit m 99999999999} m] $m [catch {r 2147483648}] [catch {r 4294967295}] [catch {r 4294967296} m] $m} {-2147483648 1 {bad completion code "-2147483649": must be ok, error, return, break, continue, or an integer} 0 99999999999 -2147483648 -1 1 {bad completion code "4294967296": must be ok, error, return, break, continue, or an integer}} -tcl 9.1 -allow interp

test {the error code of a bad completion code, and the 32-bit recursion limit of Tcl 8.6 (#244)} {proc r c {return -code $c x}
interp create m
catch {r 4294967296} m o
set out [list [dict get $o -errorcode]]
foreach v {2147483648 4294967296} {catch {interp recursionlimit m $v} m o; lappend out $m [dict get $o -errorcode]}
set out} {{TCL RESULT ILLEGAL_CODE} {recursion limit must be > 0} {TCL OPERATION INTERP BADLIMIT} {integer value too large to represent} {ARITH IOVERFLOW {integer value too large to represent}}} -tcl 8.6 -allow interp


# The results come from tclsh 8.6.16.
test {the empty path names no file (#244)} {set r {}
foreach s {exists isfile isdirectory readable writable executable} {lappend r [file $s ""]}
lappend r [catch {file size ""} m] $m [catch {file type ""} m] $m [catch {open ""} m] $m [catch {file delete ""}]
set r} {0 0 0 0 0 0 1 {could not read "": no such file or directory} 1 {could not read "": no such file or directory} 1 {couldn't open "": no such file or directory} 0} -allow file,channels

test {a name that starts with ~ is ./~name after the first part of a path in Tcl 8.6 (#244)} {list [file split iso/~t] [file split ~a/~b/c] [file join iso ~t] [file join iso ./~t] [file join a ~b c] [file tail iso/~t] [file tail ./~x] [file dirname ~/~x]} {{iso ./~t} {~a ./~b c} ~t iso/~t ~b/c ./~t ./~x ~} -tcl 8.6 -allow file
test {a name that starts with ~ is a name in Tcl 9.1 (#244)} {list [file split iso/~t] [file join iso ~t] [file tail iso/~t]} {{iso ~t} iso/~t ~t} -tcl 9.1 -allow file
test {~ alone is the home folder for file tail and file dirname in Tcl 8.6 (#244)} {set env(HOME) /u/h; list [file tail ~] [file tail ~/] [file dirname ~] [catch {file tail ~xyqrszzz} m] $m [catch {file dirname ~xyqrszzz} m] $m [catch {file normalize ~xyqrszzz/a} m] $m} {h h /u 1 {user "xyqrszzz" doesn't exist} 1 {user "xyqrszzz" doesn't exist} 1 {user "xyqrszzz" doesn't exist}} -tcl 8.6 -allow file,env
test {glob of ~user is an error in Tcl 8.6, also with -nocomplain (#244)} {list [catch {glob ~xyqrszzz/*} m] $m [catch {glob -nocomplain ~xyqrszzz} m] $m} {1 {user "xyqrszzz" doesn't exist} 1 {user "xyqrszzz" doesn't exist}} -tcl 8.6 -allow file
test {a path ~user is an error of cd, open, source, and file in Tcl 8.6 (#244)} {set r {}
foreach s {{cd ~~} {file nativename ~xyqrszzz} {open ~xyqrszzz/a} {source ~xyqrszzz} {file mkdir ~xyqrszzz} {file size ~xyqrszzz}} {lappend r [catch $s m] $m}
set r} {1 {user "~" doesn't exist} 1 {user "xyqrszzz" doesn't exist} 1 {user "xyqrszzz" doesn't exist} 1 {user "xyqrszzz" doesn't exist} 1 {user "xyqrszzz" doesn't exist} 1 {user "xyqrszzz" doesn't exist}} -tcl 8.6 -allow file,channels
test {setting an element of a scalar has the error code TCL LOOKUP VARNAME (#244)} {set x 1; set r {}; foreach s {{set x(a) 1} {lappend x(a) 1} {array set x {a 1}} {proc p {} {set ::x(a) 1}; p}} {catch $s m o; lappend r $m [dict get $o -errorcode]}; set r} {{can't set "x(a)": variable isn't array} {TCL LOOKUP VARNAME x} {can't set "x(a)": variable isn't array} {TCL LOOKUP VARNAME x} {can't set "x(a)": variable isn't array} {TCL LOOKUP VARNAME x} {can't set "::x(a)": variable isn't array} {TCL LOOKUP VARNAME ::x}}
test {the usage of encoding names a subcommand (#244)} {encoding} -error {wrong # args: should be "encoding subcommand ?arg ...?"} -allow channels
test {the empty path is in no file system (#244)} {list [catch {file separator ""} m o] $m [dict get $o -errorcode] [catch {file system ""} m] $m} {1 {unrecognised path} {TCL LOOKUP FILESYSTEM {}} 1 {unrecognised path}} -allow file
test {alias target reads the namespace of the target/1} {c eval {namespace eval z {back}}} ::z -allow interp -setup {interp create c; interp alias {} cc c namespace current; c alias back cc}
test {alias target reads the namespace of the target/2} {c eval {namespace eval z {variable v 0; back2 7}}} 7 -allow interp -setup {interp create c; interp alias {} cs c set v; c alias back2 cs}

test {the recursion limit counts the levels of Tcl, 1000 by default, and a child gets the limit of its parent} {set c [interp create]
set r [list [interp recursionlimit $c]]
interp eval $c {interp recursionlimit {} 10; proc p {} {incr ::i; p}}
foreach body {{catch p} {catch p m} {eval {catch p}}} {
    interp eval $c {set i 0}
    interp eval $c $body
    lappend r [interp eval $c {set i}]
}
lappend r [interp eval [list $c [interp eval $c {interp create}]] {interp recursionlimit {}}]
lappend r [interp eval $c {catch {eval {eval {interp recursionlimit {} 2}}} m; set m}]
interp delete $c
set r} {1000 10 9 9 10 {falling back due to new recursion limit}} -allow interp

test {open of a pipeline gives a trailing & to the command as an argument} {set f [open "|echo a &" r]
set r [read $f]
close $f
set r} "a &\n" -allow file,channels,exec -needs posix -notclsh {the test needs echo}

test {open takes the closed standard slots in the order stdin, stdout, stderr} {close stdin
close stdout
set a [open /dev/null r]
set b [open /dev/null r]
set r [list $a $b]
close $a
close $b
set r} {stdin stdout} -allow file,channels -needs posix -notclsh {the parent interp of tools/suite/unit-tclsh.tcl holds the standard channels open; a top-level tclsh 8.6.16 gives stdin stdout}

test {a safe child aliases clock, min, and max to its parent} {set c [interp create -safe]
set r [lsort [interp aliases $c]]
set s [safe::interpCreate]
lappend r [interp eval $s {expr {max(1,5,3)}}] [lsort [interp eval $s {info procs ::tcl::mathfunc::m*}]]
safe::interpDelete $s
interp delete $c
set r} {::tcl::mathfunc::max ::tcl::mathfunc::min clock 5 {::tcl::mathfunc::max ::tcl::mathfunc::min}} -allow interp,package,clock

test {nested literal bodies stop at 5/4 of the recursion limit} {interp create c
interp recursionlimit c 100
set r {}
foreach n {128 129} {
    set code "[string repeat "if 1 \{" $n]lappend result 1[string repeat "\}" $n]"
    c eval {set result {}}
    lappend r [catch {c eval [list if 1 $code]} m] $m
}
interp delete c
set r} {0 1 1 {too many nested compilations (infinite loop?)}} -allow interp

test {a safe child with package finds no package as Tcl does, with no handler of the library (#2443)} {set c [interp create -safe]
set r [list [catch {$c eval {package require nosuchpackage}} m] $m [$c eval {package unknown}]]
interp delete $c
set r} {1 {can't find package nosuchpackage} {}} -allow interp,package

# Both levels of tclsh give this result.
test {a safe interp with :: in its name (#2599)} {set i [safe::interpCreate foo::bar]
set j [safe::interpCreate [list $i hello::world]]
set r [list [llength [info vars ::safe::S*]] [interp eval $j {join {o k} ""}] [lindex [safe::interpConfigure $i -statics] 1]]
lappend r [safe::interpDelete $i] [interp exists $j] [info vars ::safe::S*]} {2 ok 1 {} 0 {}} -allow package,interp
test {safe::interpCreate keeps file hidden with an alias at Tcl 9 and exposes it at Tcl 8 (#2451)} {set s [safe::interpCreate]
set nine [expr {[lindex [split [info tclversion] .] 0] >= 9}]
set r [list [expr {("file" in [interp hidden $s]) == $nine}] [expr {([interp alias $s file] ne "") == $nine}]]
lappend r [interp eval $s {file join a b}] [catch {interp eval $s {file exists /}}]
safe::interpDelete $s
set r} {1 1 a/b 1} -allow interp,package,file

test {interp invokehidden runs the hidden ensemble when a visible alias has its name (#2451)} {set a [interp create -safe]
interp alias $a ::tcl::file::exists {} string toupper
interp alias $a file {} interp invokehidden $a file
set r [list [interp eval $a {file exists x}] [interp eval $a {file join a b}]]
interp delete $a
set r} {X a/b} -allow interp,file

test {interp: info cmdcount of a parent goes up through an alias of a child into it (#2383)} {proc cb1 {} {incr ::z}
set z 0
interp create c
interp alias c foo {} cb1
set r {}
foreach s {foo {foo; foo} {for {set i 0} {$i < 10} {incr i} {foo}}} {
    set a [info cmdcount]
    c eval $s
    lappend r [expr {[info cmdcount] > $a}]
}
interp delete c
set r} {1 1 1} -allow interp

# A read of a pipe sends no output of the same channel: it stays in the
# buffer until a flush, as in Tcl. The reads and the writes of a file share
# one place, so a read of a file sees the output.
test {a read of a two-way pipe leaves the output in its buffer (#2618)} {set f [open |cat r+]
fconfigure $f -blocking 0 -buffering full -translation lf
puts $f hi
set r [list [gets $f] [read $f]]
exec sleep 0.2
lappend r {*}[gets $f] {*}[read $f]
lappend r flush
puts $f end
flush $f
fconfigure $f -blocking 1
lappend r [gets $f] [gets $f]
close $f
set r} {{} {} flush hi end} -allow channels,exec -needs posix -notclsh {the test needs cat and sleep}

# platform::generic names the system from tcl_platform(os), as in Tcl,
# on each host (platform-5.0).
# The package platform 1.1.0 of tclsh 8.6.18 names the system macos, and the
# older ones macosx, so the case takes both.
test {platform::generic follows tcl_platform os and machine} {package require platform
array set old [array get tcl_platform]
set r {}
foreach {os plat machine} {Darwin unix arm64 Darwin unix x86_64 {Windows NT} windows amd64 {Windows NT} unix x86_64} {
    set tcl_platform(os) $os; set tcl_platform(platform) $plat; set tcl_platform(machine) $machine
    lappend r [platform::generic]
}
array set tcl_platform [array get old]
string map {macosx macos} $r} {macos-arm macos-x86_64 win32-x86_64 cygwin-x86_64} -allow package
