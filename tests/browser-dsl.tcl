# A test of the test language of ztcl::browser (test, page, parallel,
# suite, report) with a headless Chrome or Chromium. The script serves
# its own pages on the loopback address. The test commands print their
# lines; this script prints "check NAME 1" for each check that passes,
# "check NAME 0 DETAIL" for each check that fails, and "done" at the end.
# The check browser-dsl of tools/dev/checks/core.tcl runs it. Run it with
#   ztcl --allow file,channels,socket,package,clock,event,exec --tclsh tests/browser-dsl.tcl DIR ?CHROME?
# DIR is a folder for the screenshots and the files of the script.
package require ztcl::browser
namespace import ztcl::browser
lassign $argv dir chrome

# The pages. /slow answers after 500 ms, and /slower after 3000 ms:
# the time checks use /slower, so that the load of the host does not
# change their result.
set pages(/) {<!doctype html><title>Home</title>
<button onclick="document.getElementById('status').textContent='Saved';console.log('saved')">Save</button>
<p id=status>Not saved</p>
<input id=user placeholder="User">}
set pages(/next) {<!doctype html><title>Next page</title><p>Second</p>}
set pages(/slow) {<!doctype html><title>Slow</title><p>Slow</p>}
set pages(/csp) {<!doctype html><title>Policy</title><p>Policy</p>
<script>console.log('inline')</script>
<script nonce=a>try{eval('1')}catch(e){}
fetch('http://127.0.0.1:9/x').catch(function(){})</script>}
set headers(/csp) "Content-Security-Policy: connect-src 'self'; script-src 'nonce-a'\nContent-Security-Policy-Report-Only: script-src-elem 'none'\n"
set pages(/slower) {<!doctype html><title>Slower</title><p>Slower</p>}

proc serve {chan addr port} {
    fconfigure $chan -translation crlf -blocking 0
    fileevent $chan readable [list request $chan]
}
proc request {chan} {
    if {[gets $chan line] < 0} {
        if {[eof $chan]} {close $chan}
        return
    }
    if {[regexp {^GET (\S+)} $line - path]} {set ::path($chan) $path}
    if {$line ne ""} return
    fileevent $chan readable {}
    set path [expr {[info exists ::path($chan)] ? $::path($chan) : "/"}]
    unset -nocomplain ::path($chan)
    after [expr {$path eq "/slow" ? 500 : $path eq "/slower" ? 3000 : 0}] [list answer $chan $path]
}
proc answer {chan path} {
    if {[info exists ::pages($path)]} {
        set body [encoding convertto utf-8 $::pages($path)]
        set status "200 OK"
    } else {
        set body "no page"
        set status "404 Not Found"
    }
    set more [expr {[info exists ::headers($path)] ? $::headers($path) : ""}]
    puts $chan "HTTP/1.1 $status\n${more}Content-Type: text/html; charset=utf-8\nContent-Length: [string length $body]\nConnection: close\n"
    fconfigure $chan -translation binary
    puts -nonewline $chan $body
    close $chan
}
set srv [socket -server serve -myaddr 127.0.0.1 0]
set base http://127.0.0.1:[lindex [fconfigure $srv -sockname] 2]

proc check {name ok {detail ""}} {
    puts "check $name [expr {$ok ? 1 : "0 $detail"}]"
}
proc last {} {lindex $::ztcl::browser::results end}

browser configure -shotdir $dir
if {$chrome ne ""} {browser configure -chromium $chrome}
try {
    browser pool start -size 3

    # A test that passes. The page body sets a variable of the test.
    set r [browser test "save works" {
        page $base/ {
            type #user alice
            click Save
            expect text Saved
            set user [eval {document.getElementById('user').value}]
            shot [file join $dir save.png]
        }
        if {$user ne "alice"} {error "user is $user"}
    }]
    check pass [expr {$r == 1 && [dict get [last] status] eq "pass"}] [last]
    check shot [file exists [file join $dir save.png]]

    # A test that fails: the record has the message, a screenshot, and
    # the console lines of the page.
    set r [browser test "wrong text" {
        page $base/ {
            click Save
            expect text Nope -timeout 300
        }
    }]
    set rec [last]
    check fail [expr {$r == 0 && [dict get $rec status] eq "fail" && [string match {expect text "Nope": no match in 300 ms*} [dict get $rec message]]}] $rec
    check fail-shot [file exists [dict get $rec shot]] [dict get $rec shot]
    check fail-console [expr {[dict get $rec console] eq {{log saved}}}] [dict get $rec console]

    # An error in a page body closes the page and gives the browser back.
    set r [browser test "error in page" {page $base/next {error boom}}]
    check error [expr {$r == 0 && [dict get [last] message] eq "boom" && [file exists [dict get [last] shot]]}] [last]
    check cleanup [expr {[array size ::ztcl::browser::page] == 0 && [dict get [browser pool stats] busy] == 0}] [browser pool stats]

    # A page command outside a page block fails the test.
    browser test "no page" {click Save}
    check no-page [string match {click: no page*} [dict get [last] message]] [last]

    # The time limit of a test: /slower answers after 3000 ms.
    browser test "slow" -timeout 1000 {page $base/slower {expect title Slower}}
    check timeout [string match {over the time limit of 1000 ms*} [dict get [last] message]] [last]
    # The time limit also cuts the wait for the answer of the server.
    check timeout-navigate [expr {[dict get [last] ms] < 2500}] [last]

    # page outside a test sets a variable of its caller.
    set title ""
    browser page $base/next {set title [expect title Next]}
    check page [expr {$title eq "Next page"}] $title

    # parallel: three tests at once, the results in source order.
    set n [llength $::ztcl::browser::results]
    set t0 [clock milliseconds]
    set r [browser parallel {
        test "a slow" {page $base/slower {expect title Slower}}
        test "b home" {page $base/ {expect title Home}}
        test "c fail" {page $base/slower {expect title Nope -timeout 100}}
    }]
    set ms [expr {[clock milliseconds] - $t0}]
    set names [lmap rec [lrange $::ztcl::browser::results $n end] {dict get $rec name}]
    check parallel [expr {$r eq {1 1 0} && $names eq {{a slow} {b home} {c fail}}}] "$r $names"
    # One after the other the two slow tests take at least 6000 ms.
    check parallel-time [expr {$ms < 5000}] $ms
    # The old form of parallel still gives the results of its scripts.
    check parallel-old [expr {[browser parallel {expr 1} {expr 2}] eq {1 2}}]
    check parallel-leaves-nothing [expr {![llength [info vars ::ztcl::browser::par*]] && ![llength [array names ::ztcl::browser::sig par*]]}]

    # A violation of the Content-Security-Policy is a console message.
    set csp {}
    browser page $base/csp {
        expect console "connect-src blocked http://127.0.0.1:9/x at *"
        set csp [lmap m [console] {expr {[lindex $m 0] eq "csp" ? [string map [list $base ""] [lindex $m 1]] : [continue]}}]
    }
    check csp [expr {[lsort $csp] eq [lsort {
        {script-src-elem blocked inline at /csp:2}
        {script-src-elem reported inline at /csp:2}
        {script-src-elem reported inline at /csp:3}
        {script-src blocked eval at /csp:3}
        {connect-src blocked http://127.0.0.1:9/x at /csp:4}
    }]}] $csp

    # report: the counts and the JSON file.
    set json [file join $dir report.json]
    set c [browser report -json $json -exit 0]
    check report [expr {$c eq {pass 3 fail 5}}] $c
    set f [open $json]
    set text [read $f]
    close $f
    check json [expr {[ztcl::json get $text fail] == 5 && [ztcl::json get $text tests 0 name] eq "save works"}] $text

    # A pool of 2 that grows to 4 under 8 tests at once. A browser that
    # starts while the tests run once made the run hang: an update in a
    # test ran inside the wait of the handshake of the new browser. The
    # check of the dev tool has its own time limit; this line names the
    # cause of a hang.
    browser pool stop
    browser configure -poolsize 2 -poolmax 4
    set watch [after 60000 {puts "check pool-grow 0 hang"}]
    set r [browser parallel {
        test g1 {page $base/ {expect title Home}}
        test g2 {page $base/next {expect title Next}}
        test g3 {page $base/ {expect title Home}}
        test g4 {page $base/next {expect title Next}}
        test g5 {page $base/ {expect title Home}}
        test g6 {page $base/next {expect title Next}}
        test g7 {page $base/ {expect title Home}}
        test g8 {page $base/next {expect title Next}}
    }]
    after cancel $watch
    check pool-grow [expr {$r eq {1 1 1 1 1 1 1 1}}] $r

    # A queue: one browser for 3 tests of 800 ms. The third test waits
    # longer than -starttimeout, and it does not fail, because parallel
    # starts it when the browser is free.
    browser pool stop
    browser configure -poolsize 1 -poolmax 1
    browser pool start
    browser configure -starttimeout 1000
    set r [browser parallel {
        test q1 {page $base/ {wait 800}}
        test q2 {page $base/ {wait 800}}
        test q3 {page $base/ {wait 800}}
    }]
    browser configure -starttimeout 20000
    check queue [expr {$r eq {1 1 1}}] $r

    # -max is the count of the scripts that run at one time, and the
    # scripts start in order.
    set now 0
    set peak 0
    set order {}
    proc step {i} {
        lappend ::order $i
        set ::peak [expr {max([incr ::now], $::peak)}]
        browser wait 20
        incr ::now -1
        return $i
    }
    browser configure -poolmax 8
    set r [browser parallel -max 3 {*}[lmap i {0 1 2 3 4 5 6} {list step $i}]]
    check max [expr {$r eq {0 1 2 3 4 5 6} && $order eq $r && $peak == 3}] "$r $order $peak"
    set peak 0
    browser parallel -max 99 {*}[lmap i {0 1 2 3 4 5 6 7 8 9} {list step $i}]
    check max-pool [expr {$peak == 8}] $peak
} finally {
    browser pool stop
}

# suite in a script of its own: the exit code is 1 when a test fails,
# and 0 when each test passes.
foreach {name n want} {suite-fail 1 1 suite-pass 0 0} {
    set bad $n
    set file [file join $dir $name.tcl]
    set bad [expr {$n ? {test bad {page $base/ {expect text Nope -timeout 100}}} : ""}]
    set f [open $file w]
    puts $f [string map [list BAD $bad] {lassign $argv base dir chrome
package require ztcl::browser
namespace import ztcl::browser
browser configure -shotdir $dir
if {$chrome ne ""} {browser configure -chromium $chrome}
browser suite {
    test home {page $base/ {expect title Home}}
    BAD
    puts after
}
puts unreached}]
    close $f
    # The child loads pages of the server of this script, so it runs
    # in a pipe while the event loop serves them.
    set ch [open |[list [info nameofexecutable] --allow file,channels,socket,package,clock,event,exec --tclsh $file $base $dir $chrome 2>@1] r]
    fconfigure $ch -blocking 0
    set ::out ""
    fileevent $ch readable [list apply {{ch} {
        append ::out [read $ch]
        if {[eof $ch]} {set ::eof 1}
    }} $ch]
    vwait ::eof
    fconfigure $ch -blocking 1
    set code [catch {close $ch} - o]
    set out $::out
    set exit [expr {$code ? [lindex [dict get $o -errorcode] end] : 0}]
    set lines [split [string trim $out] \n]
    check $name [expr {$exit == $want && [lindex $lines end] eq "1 pass, $n fail" && "after" in $lines && "unreached" ni $lines}] "$exit $out"
}
close $srv
puts done
