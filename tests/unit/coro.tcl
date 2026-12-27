# Tests of coroutines and tail calls, moved from src/tests.zig (ztcl#1682).
# The format and the options of `test` are at the top of src/testhost.zig.
# A name with /N is case N of the Zig test with that name.

# A yield in the compare command of lsort fails, and lsort calls
# the command with the left element first.
# The end of the command goes out with its code.
# The command resolves in the namespace of `coroutine`.
# yieldto in a namespace deleted while the coroutine waits.
# inject and corotype of tcl::unsupported.
test {coroutines and tail calls/1} {coroutine c1 apply {{} {set v [yield 1]; return $v}}; tcl::unsupported::inject c1 string cat A; c1 R} A -needs coro
test {coroutines and tail calls/2} {proc g {} {set i 0; while 1 {yield [incr i]}}; list [coroutine c g] [c] [c]} {1 2 3} -needs coro
test {coroutines and tail calls/3} {proc g {} {yield 1; return 2}; coroutine c g; list [c] [info commands c]} {2 {}} -needs coro
test {coroutines and tail calls/4} {proc g {} {set x [yield a]; return $x}; coroutine c g; c hello} hello -needs coro
test {coroutines and tail calls/5} {catch {yield 1} m; set m} {yield can only be called in a coroutine} -needs coro
test {coroutines and tail calls/6} {proc g {} {catch {yield 1}; set ::after 1}; coroutine c g; rename c {}; info exists ::after} 0 -needs coro
test {coroutines and tail calls/7} {proc r {n} {r [incr n]}; catch {coroutine c r 0} m; set m} {too many nested evaluations (infinite loop?)} -needs coro
test {coroutines and tail calls/8} {proc f {n a} {if {$n == 0} {return $a}; tailcall f [expr {$n-1}] [expr {$a+1}]}; f 5000 0} 5000 -needs coro
test {coroutines and tail calls/9} {proc f {a b} {catch yield; return 1}; coroutine c lsort -command f {a b}} {b a} -needs coro
test {coroutines and tail calls/10} {proc f {a b} {catch yield m; return $m}; catch {coroutine c lsort -command f {a b}} m; set m} {-compare command returned non-integer result} -needs coro
test {coroutines and tail calls/11} {set r {}; foreach k {0 1 2 3 4 5} {lappend r [catch {coroutine c return -level 0 -code $k}]}; set r} {0 1 2 3 4 5} -needs coro
test {coroutines and tail calls/12} {proc a {} {return global}; namespace eval b {proc a {} {return local}}; namespace eval b {coroutine c a}} local -needs coro
# info level 0 shows the first word as it was written, not the qualified
# name that resolves it (ztcl#2599).
test {info level 0 of a coroutine shows the word as written} {proc g {} {info level 0}; coroutine c g} g -needs coro
test {info level 0 of a coroutine shows the word as written/2} {namespace eval ns {proc h {} {info level 0}}; coroutine c ns::h} ns::h -needs coro
test {info level 0 of a coroutine shows the word as written/3} {namespace eval ns {proc h {} {info level 0}; coroutine c h}} h -needs coro
test {coroutines and tail calls/13} {proc a {} {info coroutine}; proc b {} {rename [info coroutine] {}; a}; coroutine c b} {} -needs coro
test {coroutines and tail calls/14} {namespace eval q {}; proc q::b {} {yield 1; yieldto ::return -level 0 2}; coroutine c q::b; namespace delete q; namespace eval q {}; catch c m; set m} {yieldto called in deleted namespace} -needs coro
test {coroutines and tail calls/15} {proc b {} {yield 1; yieldto ::return -level 0 2}; coroutine c b; c} 2 -needs coro
test {coroutines and tail calls/16} {coroutine c apply {{} {foreach i {1 2} yield}}; set ::r none; tcl::unsupported::inject c set ::r done; c; set ::r} done -needs coro
test {coroutines and tail calls/17} {coroutine c eval {yield; yield 1; yieldto string cat 2; ::tcl::unsupported::corotype [info coroutine]}; list [c] [tcl::unsupported::corotype c] [c] [tcl::unsupported::corotype c] [c]} {1 yield 2 yieldto active} -needs coro
test {coroutines and tail calls/18} {catch {tcl::unsupported::corotype set} m; set m} {can only get coroutine type of a coroutine} -needs coro

# The check of a safe point writes zeros on the native stack below its
# frame (#2486). Recursion that allocates up to the limit of the native
# stack, on the main stack and on the stack of a coroutine, must stop
# with the error of the limit, with no fault.
test {memory checks at the limit of the native stack/1} {interp recursionlimit {} 1000000; proc r {n} {set x [string repeat a 20000]; r [incr n]}; catch {r 0} m; set m} {too many nested evaluations (infinite loop?)} -allow interp -ztcl {tclsh overflows its C stack with this recursion limit}
test {memory checks at the limit of the native stack/2} {interp recursionlimit {} 1000000; proc r {n} {set x [string repeat a 20000]; r [incr n]}; list [coroutine c apply {{} {yield [catch {r 0} m]; return $m}}] [c]} {1 {too many nested evaluations (infinite loop?)}} -needs coro -allow interp -ztcl {tclsh overflows its C stack with this recursion limit}

# A call into another interpreter or a method of a channel handler is not at
# its end, so a yield in it is an error.
test {a yield through a child interpreter is an error} {
    interp create k
    interp alias k y {} yield
    k eval {set gv global; proc p {} {set gv local; y; return $gv}}
    proc g {} {k eval p}
    set out [list [catch {coroutine a g} m] $m [k eval {set gv}]]
    catch {coroutine b g}
    catch a
    catch b
    lappend out [k eval {set gv}]
} {1 {cannot yield: C stack busy} global global} -needs coro -allow interp
test {a coroutine of a child interpreter yields in the call} {
    interp create k
    k eval {proc g {} {yield 1; yield 2; return 3}}
    proc p {} {set r [k eval {coroutine c g}]; yield $r; lappend r [k eval c]; yield $r; lappend r [k eval c]}
    list [coroutine a p] [a] [a]
} {1 {1 2} {1 2 3}} -needs coro -allow interp
test {a yield in a method of a channel handler is an error} {
    proc h {cmd ch args} {
        switch $cmd {
            initialize {return {initialize finalize watch read}}
            read {set ::r [catch yield m]; lappend ::r $m; return A}
        }
    }
    set c [chan create read h]
    set out [list [coroutine a read $c 1] $r]
    close $c
    set out
} {A {1 {cannot yield: C stack busy}}} -needs coro -allow channels
test {a yield in the method initialize of a channel handler is an error} {
    proc h {cmd ch args} {
        if {$cmd eq "initialize"} {lappend ::r [catch yield m] $m; return $::ms}
    }
    proc g {} {
        set ::ms {initialize finalize watch read}
        close [chan create read h]
        set ::ms {initialize finalize read}
        lassign [chan pipe] r w
        chan push $r h
        close $r
        close $w
    }
    coroutine a g
    set r
} {1 {cannot yield: C stack busy} 1 {cannot yield: C stack busy}} -needs coro -allow channels

# The delete traces of the command run at the end of the coroutine, while the
# command is still there.
set setup {
    proc tr args {lappend ::log $args [info commands co] [interp hidden]}
    proc g {} {yield; return 5}
    foreach h [interp hidden] {interp expose {} $h}
    set log {}
}
test {the delete trace of a coroutine that ends} {
    coroutine co g; trace add command co delete tr; list [co] $log [info commands co]
} {5 {{::co {} delete} co {}} {}} -needs coro -allow interp -setup $setup
test {the delete trace of a hidden coroutine that ends} {
    coroutine co g; trace add command co delete tr; interp hide {} co
    list [interp invokehidden {} co] $log [interp hidden]
} {5 {{::co {} delete} {} co} {}} -needs coro -allow interp -setup $setup

# Each delete of the command of a coroutine ends it, and the unset traces of
# its variables run.
set setup {
    proc bye args {lappend ::log bye}
    proc g {} {set x 1; trace add variable x unset bye; yield}
    set log {}
}
test {the end of a coroutine by proc} {coroutine co g; proc co {} {}; set log} bye -needs coro -setup $setup
test {the end of a coroutine by an alias} {coroutine co g; interp alias {} co {} list; set log} bye -needs coro -setup $setup -allow interp
test {the end of a coroutine by an ensemble} {coroutine co g; namespace eval e {namespace ensemble create -command ::co}; set log} bye -needs coro -setup $setup
test {the end of a coroutine by interp create} {coroutine co g; interp create co; set log} bye -needs coro -setup $setup -allow interp
test {the end of a coroutine by namespace delete} {namespace eval q {coroutine co ::g}; namespace delete q; set log} bye -needs coro -setup $setup
test {the end of a coroutine by an import} {coroutine co g; namespace eval q {proc co {} {}; namespace export co}; namespace import -force q::co; set log} bye -needs coro -setup $setup
test {the command is there while the coroutine ends} {
    proc bye args {catch co m; lappend ::log [info commands co] $m}
    coroutine co g; proc co {} {return new}; lappend log [co]
} {co {coroutine "co" is already running} new} -needs coro -setup $setup
test {the delete of an import of a coroutine leaves the coroutine} {
    namespace eval p {coroutine co ::g; namespace export co}
    namespace eval q {namespace import ::p::co}
    rename q::co {}
    namespace eval q {namespace import ::p::co}
    namespace delete q
    set out [list $log]
    p::co
    lappend out $log
} {{} bye} -needs coro -setup $setup
test {a coroutine whose command goes while it runs ends at its yield} {
    proc g2 {} {set x 1; trace add variable x unset bye; rename co {}; yield 5; lappend ::log no}
    list [coroutine co g2] $log
} {5 bye} -needs coro -setup $setup
test {a coroutine whose command goes while it runs ends at its yieldto} {
    proc g2 {} {set x 1; trace add variable x unset bye; proc co {} {return new}; yieldto list 5 6; lappend ::log no}
    list [coroutine co g2] $log [co]
} {{5 6} bye new} -needs coro -setup $setup
test {catch works in an unset trace of a coroutine that ends} {
    proc bye args {catch {error x} m; lappend ::log "caught $m"}
    coroutine co g; rename co {}; set log
} {{caught x}} -needs coro -setup $setup
test {a yield in an unset trace of a coroutine that ends is an error} {
    proc bye args {catch yield m; lappend ::log $m [coroutine z g4] [z]}
    proc g4 {} {yield 1; return 2}
    coroutine co g; rename co {}; set log
} {{cannot yield: C stack busy} 1 2} -needs coro -setup $setup
# The bodies of a `try` that waits in a coroutine are open bodies of the
# coroutine, and no nested bodies of the script that runs on (ztcl#2681).
# 20 coroutines with 80 open bodies are 1,600, and the limit is 1,255. A Debug
# build keeps 16 MB for the stack of each coroutine, so few of them fit into
# the memory limit of CI.
test {coroutines that wait in a try nest no body of the script that runs on} {
    proc g {} [string cat [string repeat "try \{" 80] {yield 1} [string repeat "\} finally {}" 80]]
    proc loop {} {for {set i 0} {$i < 20} {incr i} {coroutine c$i g}; return $i}
    loop
} 20 -needs coro
