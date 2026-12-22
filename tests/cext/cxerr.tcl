# The checks of the error slots: tests/cext/cxerr.c.
puts [catch {load $dir/cxerr.so} msg]:$msg
proc show {script} {
    set c [catch $script m o]
    puts "$c [list $m] [list [dict get $o -errorcode]]"
    # tclsh adds the frame of `catch $script`; ztcl does not.
    set info [string map [list "\n    invoked from within\n\"catch \$script m o\"" ""] $::errorInfo]
    puts "  [string map [list \n |] $info]"
}
show {cxerr code boom {CX ONE two}}
show {cxerr codes}
show {cxerr info boom "\n    (extra)"}
show {cxerr eval {error inner {} {IN CODE}}}
show {cxerr eval {cxerr code deep {D E}}}
show {cxerr reset {error old {} {OLD}}}
proc p {} {cxerr code inproc X}
show {p}
puts [cxerr opts {error x {} {A B}}]
puts [cxerr opts {set y 1}]
puts [cxerr opts {cxerr code c {C D}}]
puts [catch {cxerr setopts {-code error -errorcode {S O} -errorinfo {custom info}} msg} m]:$m
puts [catch {cxerr setopts {-code break -level 0} m}]
proc q {} {cxerr setopts {-code error -level 1 -errorcode Q} qmsg; puts notreached}
show {q}
proc r {} {cxerr setopts {-code ok -level 1} rval; puts notreached}
puts [r]
# The options of a return that a catch in its own frame gets, and the
# error of a script that returns them again.
foreach o {
    {-code error -errorcode {A B}}
    {-code error -level 2 -errorcode {A B} -tag t}
    {-code error}
    {-code error -errorcode Q -errorinfo given}
    {-code error -errorcode Q -errorinfo given -errorline 7}
    {-code ok -tag t}
    {-code break}
} {
    puts [list [catch {cxerr setopts $o m} m r] $m $r]
}
proc again {} {
    catch {cxerr setopts {-code error -errorcode {A B}} amsg} m r
    return -options $r $m
}
show {again}
# The return of a script that the command evaluates.
puts [list [catch {cxerr eval {return -code error -errorcode {R C} x}} m r] $m $r]
proc through {} {cxerr eval {return -code error -errorcode {R C} x}; puts notreached}
show {through}
show {cxerr setopts {-code bad} m}
show {cxerr setopts {-level -1} m}
puts [list [catch {cxerr transfer {error moved {} {T MOVED}}} m o] $m [dict get $o -errorcode]]
puts [cxerr transfer {set v ok}]
show {cxerr posix}
show {cxerr parseexpr {1 +}}
show {cxerr parseexpr {0b12}}
show {cxerr parseexpr {"abc}}
show {cxerr parseexpr {f(,)}}
show {cxerr parseexpr {1 , 2}}
show {cxerr logcmd}
puts [cxerr line 7]
cxerr allow
proc bgerror {m} {puts "bg $m $::errorCode"}
puts [cxerr bg later]
update
