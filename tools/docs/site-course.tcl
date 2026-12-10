# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Tests the shell of a lesson of the Learn course in a headless
# Chromium: the shell starts closed and the button Try it does not cover
# the text, Try it opens the panel in the window, each Run link runs its
# command and gives its result, the page does not scroll or move, the
# grip resizes the panel, the commands of the lesson and the state and
# size of the panel come back after a reload, Close closes it, and the
# sheet works on a small screen and opens only on a tap. The server has
# the site at /ztcl/ (tools/docs/site-helper.tcl has the commands):
#
#     ztcl --allow file,channels,socket,package,clock,event,exec --tclsh tools/docs/site-course.tcl chromium http://127.0.0.1:8123/ztcl/learn/01-read-a-command/ [shot.png] [chromium flags]
#
# With shot.png the test writes four screenshots next to it:
# shot-closed.png, shot-open.png, shot-small-closed.png, and
# shot-small-open.png.

package require ztcl::cdp
lassign $argv browser url shot
set flags [lrange $argv 3 end]

set failed 0
set b ""
set p ""

proc done {code} {
    global b
    if {$b ne ""} {catch {ztcl::cdp close $b}}
    exit $code
}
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
# The JSON text of the value of a JavaScript expression.
proc evalObj {expr} {evalJS "JSON.stringify($expr)"}
proc pause {ms} {ztcl::cdp sleep $ms; drain}
proc jstr {s} {ztcl::json encode -schema string $s}
proc check {name ok {detail ""}} {
    global failed
    if {!$ok} {incr failed}
    puts "[expr {$ok ? "ok" : "FAIL"}] $name[expr {$ok ? "" : ": $detail"}]"
}
proc is {v} {expr {$v eq "true"}}
proc jget {json args} {ztcl::json get -null {} $json {*}$args}

after 120000 {puts "FAIL: timeout"; done 1}
set b [ztcl::cdp launch -args [list --no-sandbox {*}$flags]]
set p [ztcl::cdp page $b]
ztcl::cdp call $p Emulation.setFocusEmulationEnabled {{"enabled":true}}
ztcl::cdp viewport $p 1280 900
ztcl::cdp call $p Page.navigate [ztcl::json object url [jstr $url]]
# Wait for the load of the page, so that a slow network does not race
# the first scroll.
proc loaded {} {
    for {set i 0} {$i < 300 && [evalJS {document.readyState}] ne "complete"} {incr i} {pause 100}
}
loaded

proc started {} {
    for {set i 0} {$i < 300} {incr i} {
        if {[is [evalJS {!!document.querySelector(".zcourse .zshell-screen")}]]} {return 1}
        pause 100
    }
    return 0
}
proc live {} {evalJS {document.querySelector(".zcourse [aria-live]").textContent}}
proc isOpen {} {is [evalJS {document.querySelector(".zcourse-dock").classList.contains("open")}]}
proc reload {} {
    ztcl::cdp call $::p Page.reload
    loaded
    pause 300
}
# The rectangle of the button Try it, and the right edge of the text of
# the lesson: the right edge of each element in the prose.
proc tab {} {
    evalObj {(() => { const b = document.querySelector(".zcourse-open").getBoundingClientRect(); const right = Math.max(...[...document.querySelectorAll("main.prose > *")].map((e) => e.getBoundingClientRect().right)); return { left: b.left, top: b.top, right: b.right, bottom: b.bottom, w: b.width, text: right, iw: document.documentElement.clientWidth, ih: innerHeight }; })()}
}
proc shoot {name} {
    global shot p
    if {$shot eq ""} return
    ztcl::cdp screenshot $p [regsub {\.png$} $shot "-$name.png"]
}
evalJS {localStorage.clear(); sessionStorage.clear()}
reload

# The page starts with the shell closed: the button Try it at the bottom
# right, in the gutter at the right of the text.
set t [tab]
# A helper of the lesson can start the shell, and the shell stays hidden.
check "the shell starts closed" [expr {![isOpen] && [evalJS {document.querySelector(".zcourse").getBoundingClientRect().width}] == 0}]
check "Try it is at the bottom right and does not cover the text" [expr {[jget $t w] > 0 && [jget $t bottom] <= [jget $t ih] && [jget $t ih] - [jget $t bottom] < 40 && [jget $t iw] - [jget $t right] < 40 && [jget $t left] >= [jget $t text]}] $t
shoot closed

# Try it opens the panel at the bottom right, all in the window.
evalJS {document.querySelector(".zcourse-open").click()}
check "Try it starts the shell" [started]
pause 300
set box [evalObj {(() => { const p = document.querySelector(".zcourse").getBoundingClientRect(); return { top: p.top, bottom: p.bottom, left: p.left, right: p.right, ih: innerHeight, iw: innerWidth }; })()}]
check "the panel is at the bottom right and in the window" [expr {[jget $box top] >= 60 && [jget $box bottom] <= [jget $box ih] && [jget $box right] <= [jget $box iw] && [jget $box iw] - [jget $box right] < 40 && [jget $box right] - [jget $box left] < [jget $box iw] / 2.0}] $box
check "the focus is in the shell after Try it" [is [evalJS {document.activeElement?.className === "zshell-input"}]]
evalJS {window.__shift = 0; new PerformanceObserver((l) => { for (const e of l.getEntries()) window.__shift += e.value; }).observe({ type: "layout-shift", buffered: false })}

# Each Run link runs its command and gives its result. The page does
# not scroll, and nothing moves.
evalJS {scrollTo(0, 300)}
pause 100
set runs [evalObj {[...document.querySelectorAll(".zrun, .zrun-box")].map((b) => [b.dataset.cmd, b.dataset.want ?? null])}]
set same 1
set results 1
set ran 0
set nruns [llength [ztcl::json get -null {} $runs]]
for {set k 0} {$k < $nruns} {incr k} {
    set cmd [jget $runs $k 0]
    set want [jget $runs $k 1]
    set y [evalJS scrollY]
    evalJS "document.querySelectorAll(\".zrun, .zrun-box\")\[$k\].click()"
    pause 60
    set said [live]
    set y2 [evalJS scrollY]
    if {$y2 != $y} {set same 0; puts "  $cmd: scrollY $y -> $y2"}
    set w $want
    if {[string match "error: *" $want]} {set w [string range $want 7 end]}
    # The screen wraps long lines, and the shell prints a list one
    # element on each line: compare the text with no white space.
    if {$w ne "" && [string first [regsub -all {[\s{}]+} $w {}] [regsub -all {[\s{}]+} $said {}]] < 0} {
        set results 0
        puts "  $cmd: [jstr $said], want [jstr $w]"
    }
    incr ran
}
check "$ran Run links keep the scroll position" $same
check "each Run link gives its result in the shell" $results
set shift [evalJS {window.__shift}]
check "no layout shift" [expr {$shift < 0.001}] $shift
if {$ran} {check "the focus is in the shell" [is [evalJS {document.activeElement?.className === "zshell-input"}]]}
shoot open

# The grip at the top left corner resizes the panel, and the size stays
# for the next page.
set g [evalObj {(() => { const r = document.querySelector(".zcourse-grip").getBoundingClientRect(); const p = document.querySelector(".zcourse").getBoundingClientRect(); return { x: r.left + 6, y: r.top + 6, w: p.width, h: p.height }; })()}]
set gx [jget $g x]
set gy [jget $g y]
ztcl::cdp mouse $p mousePressed $gx $gy
for {set i 1} {$i <= 5} {incr i} {ztcl::cdp mouse $p mouseMoved [expr {$gx - 12 * $i}] [expr {$gy - 8 * $i}] -button left -buttons 1}
ztcl::cdp mouse $p mouseReleased [expr {$gx - 60}] [expr {$gy - 40}]
pause 200
set g2 [evalObj {(() => { const p = document.querySelector(".zcourse").getBoundingClientRect(); return { w: p.width, h: p.height, right: p.right, bottom: p.bottom }; })()}]
check "the grip makes the panel larger" [expr {abs([jget $g2 w] - [jget $g w] - 60) < 3 && abs([jget $g2 h] - [jget $g h] - 40) < 3}] "{\"g\":$g,\"g2\":$g2}"

# A reload runs the commands of the lesson again, and the shell is open
# again with the same size.
set kept [evalJS {JSON.parse(sessionStorage.getItem("ztcl-learn:" + document.querySelector(".zcourse").dataset.lesson) || "[]").length}]
check "the commands of the lesson are in sessionStorage" [expr {$kept == $ran}] "$kept of $ran"
reload
check "a reload keeps the shell open" [isOpen]
started
pause 300
set g3 [evalObj {(() => { const p = document.querySelector(".zcourse").getBoundingClientRect(); return { w: p.width, h: p.height }; })()}]
check "a reload keeps the size of the panel" [expr {abs([jget $g3 w] - [jget $g2 w]) < 2 && abs([jget $g3 h] - [jget $g2 h]) < 2}] "{\"g2\":$g2,\"g3\":$g3}"
set screen [evalJS {(async () => (await import(document.querySelector('script[src$="assets/shell.js"]').src)).pageShell().then((v) => v.shell.text().join("\n")))()}]
if {$ran} {check "a reload runs the commands again" [expr {$screen ne "" && [string first "Ran your $ran earlier" $screen] >= 0}] $screen}
evalJS {document.querySelector(".zcourse-again").click()}
pause 500
check "Start again clears the commands" [is [evalJS {!sessionStorage.getItem("ztcl-learn:" + document.querySelector(".zcourse").dataset.lesson)}]]

# Close puts the button back, and the next page starts closed.
evalJS {document.querySelector(".zcourse-close").click()}
pause 100
check "Close closes the shell" [expr {![isOpen] && [is [evalJS {document.activeElement?.className === "zcourse-open"}]]}]
reload
check "a reload keeps the shell closed" [expr {![isOpen]}]

# On a small screen the button is in a strip at the bottom, the text
# ends above the strip, and only a tap opens the sheet: a stored open
# state does not.
evalJS {localStorage.setItem("ztcl-course-dock", "open")}
ztcl::cdp viewport $p 390 800 -mobile true
reload
check "the sheet starts closed on a small screen" [expr {![isOpen]}]
set t [tab]
set strip [evalObj {(() => { const d = document.querySelector(".zcourse-dock").getBoundingClientRect(); return { top: d.top, bottom: d.bottom, width: d.width, pad: parseFloat(getComputedStyle(document.body).paddingBottom), bg: getComputedStyle(document.querySelector(".zcourse-dock")).backgroundColor }; })()}]
check "Try it is at the bottom right in a strip" [expr {abs([jget $t bottom] - [jget $t ih]) < 20 && [jget $t iw] - [jget $t right] < 30 && [jget $strip width] == 390 && [jget $strip pad] >= [jget $strip bottom] - [jget $strip top] && [jget $strip bg] ne "rgba(0, 0, 0, 0)"}] "{\"b\":$t,\"strip\":$strip}"
shoot small-closed
set y [evalJS scrollY]
if {$ran} {
    evalJS {document.querySelector(".zrun, .zrun-box").click()}
    started
    pause 300
    check "a Run link opens the sheet" [isOpen]
    check "a Run link keeps the scroll position on a small screen" [expr {[evalJS scrollY] == $y}]
} else {
    evalJS {document.querySelector(".zcourse-open").click()}
    started
    pause 300
}
set sheet [evalObj {(() => { const p = document.querySelector(".zcourse").getBoundingClientRect(); const out = [...document.querySelectorAll("body *")].filter((e) => e.getBoundingClientRect().right > document.documentElement.clientWidth + 1).filter((e) => !e.closest(".zcourse-dock, pre")).slice(0, 4).map((e) => e.tagName + "." + e.className + ":" + e.textContent.slice(0, 30)); return { top: p.top, bottom: p.bottom, ih: innerHeight, width: p.width, wide: document.documentElement.scrollWidth, cw: document.documentElement.clientWidth, iw: innerWidth, out }; })()}]
check "the shell is a sheet at the bottom" [expr {abs([jget $sheet bottom] - [jget $sheet ih]) < 2 && [jget $sheet width] == 390 && [jget $sheet wide] <= 390}] $sheet
shoot small-open
evalJS {document.querySelector(".zcourse-close").click()}
pause 100
check "Close closes the sheet" [expr {![isOpen]}]
done [expr {$failed ? 1 : 0}]
