# SPDX-License-Identifier: BSD-2-Clause
#
# Tests the shell of the site (docs/site/shell.js) in a headless
# Chromium. It opens a page, waits for the canvas, sends keys through the
# DevTools protocol, and checks the live region and the meter. It checks
# that the poster and the canvas have the same height, so the page does
# not move when the shell starts.
#
#     python3 -I tools/build-docs.py out && (cd out && python3 -m http.server 8123) &
#     ztcl --allow file,channels,socket,package,clock,event,exec --tclsh tools/site-shell.tcl chromium http://127.0.0.1:8123/try/ [shot.png]
#
# The package ztcl::cdp drives the browser. The exit code is 0 when each
# check passes, and 1 when a check fails.

package require ztcl::cdp
lassign $argv browser url shot

set failed 0
set b ""
set p ""

proc done {code} {
    global b
    if {$b ne ""} {catch {ztcl::cdp close $b}}
    exit $code
}
# The exceptions of the page, as the tool prints them when they come.
proc drain {} {
    global p
    foreach e [ztcl::cdp events $p Runtime.exceptionThrown] {
        set d [dict get [lindex $e 1] exceptionDetails]
        puts "exception: [expr {[dict exists $d exception description] ? [dict get $d exception description] : "undefined"}]"
    }
}
proc evalJS {expr} {
    global p
    drain
    if {[catch {ztcl::cdp eval $p $expr} v o]} {
        if {[dict get $o -errorcode] ne {ZTCL CDP EXCEPTION}} {return -options $o $v}
        puts "eval: $expr $v"
        return {}
    }
    return $v
}
proc pause {ms} {ztcl::cdp sleep $ms; drain}
proc jstr {s} {ztcl::json encode -schema string $s}
proc check {name ok {detail ""}} {
    global failed
    if {!$ok} {incr failed}
    puts "[expr {$ok ? "ok" : "FAIL"}] $name[expr {$ok ? "" : ": $detail"}]"
}

after 60000 {puts "FAIL: timeout"; done 1}
set b [ztcl::cdp launch -args --no-sandbox]
set p [ztcl::cdp page $b]
ztcl::cdp call $p Emulation.setFocusEmulationEnabled {{"enabled":true}}
ztcl::cdp viewport $p 1200 900
ztcl::cdp call $p Page.navigate [ztcl::json object url [jstr $url]]

set posterH 0
for {set i 0} {$i < 100 && !$posterH} {incr i} {
    pause 50
    set posterH [evalJS {document.querySelector(".zshell-poster")?.offsetHeight ?? 0}]
    if {$posterH eq ""} {set posterH 0}
}
set live false
for {set i 0} {$i < 200 && $live ne "true"} {incr i} {
    pause 100
    set live [evalJS {!!document.querySelector(".zshell-screen canvas")}]
}
check "the canvas replaces the poster" [expr {$live eq "true"}]
if {$live ne "true"} {done 1}
set boxH [evalJS {document.querySelector(".zshell-screen").offsetHeight}]
check "the screen has the height of the poster" [expr {abs($boxH - $posterH) <= 1}] "$boxH vs $posterH"
evalJS {document.querySelector(".zshell-input").focus()}

# One key press: keyDown with the text, then keyUp.
proc key {k {text ""} {modifiers 0}} {
    global p
    set opts {}
    if {[string length $k] == 1} {lappend opts -code Key[string toupper $k]} else {lappend opts -code $k}
    set down [list -modifiers $modifiers {*}$opts]
    if {$text ne ""} {lappend down -text $text}
    ztcl::cdp key $p keyDown $k {*}$down
    ztcl::cdp key $p keyUp $k {*}$opts
}
proc type {s} {foreach ch [split $s {}] {key $ch $ch}}
proc said {} {evalJS {document.querySelector(".zshell [aria-live]").textContent}}

type "pu"
key Tab
type "hi"
key Enter
pause 100
set said [said]
check "Tab completes puts, and the output goes to the live region" [expr {$said eq "hi"}] [jstr $said]
set meter [evalJS {document.querySelector(".zshell-meter span").textContent}]
check "the meter shows the compute units" [regexp {^Last command: \d+ of 10,000,000 compute units$} $meter] $meter
type "set x 1"
key x "" 2
key e "" 2
set edited [evalJS {document.querySelector("dialog.zshell-editor textarea")?.value}]
check "Ctrl-X Ctrl-E opens the line in an editor" [expr {$edited eq "set x 1"}] [jstr $edited]
evalJS {(() => { const d = document.querySelector("dialog.zshell-editor"); d.querySelector("textarea").value = "set x 2"; d.close("ok"); })()}
pause 100
key Enter
pause 100
set back [said]
check "the edited text goes back to the line" [expr {$back eq "2"}] [jstr $back]
type "while 1 {}"
key Enter
pause 100
set limit [said]
check "the compute limit stops a loop" [string match "*compute limit*" $limit] $limit
check "the meter is full after the limit" [expr {[evalJS {document.querySelector(".zshell-meter progress").value}] == 10000000}]
if {$shot ne ""} {ztcl::cdp screenshot $p $shot}
key Escape
key Tab
check "Escape and Tab move the focus out" [expr {[evalJS {document.activeElement?.className !== "zshell-input"}] eq "true"}]
done [expr {$failed ? 1 : 0}]
