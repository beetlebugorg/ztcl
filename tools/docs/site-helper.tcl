# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Tests a helper of a docs page (docs/site/helper.js) in a headless
# Chromium: the helper starts in view, shows the command and the result
# that the shell gives, and its button puts the command on the line of
# the shell. It also checks that the shell has the state of the page.
# The helper loads ztk.js from /ztk/play/, so the server has the site at
# /ztcl/ and the files of a ztk web build (zig build wasm) at /ztk/play/:
#
#     mkdir -p srv/ztk && ln -s ../out srv/ztcl && ln -s $ZTK/zig-out/web srv/ztk/play
#     (cd srv && python3 -m http.server 8123) &
#     ztcl --allow file,channels,socket,package,clock,event,exec --tclsh tools/docs/site-helper.tcl chromium http://127.0.0.1:8123/ztcl/learn/05-strings-and-patterns/ [shot.png]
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
proc is {v} {expr {$v eq "true"}}
proc check {name ok {detail ""}} {
    global failed
    if {!$ok} {incr failed}
    puts "[expr {$ok ? "ok" : "FAIL"}] $name[expr {$ok ? "" : ": $detail"}]"
}

after 120000 {puts "FAIL: timeout"; done 1}
set b [ztcl::cdp launch -args --no-sandbox]
set p [ztcl::cdp page $b]
ztcl::cdp call $p Emulation.setFocusEmulationEnabled {{"enabled":true}}
ztcl::cdp viewport $p 1200 900
ztcl::cdp call $p Page.navigate [ztcl::json object url [jstr $url]]
# Wait for the load of the page, so that a slow network does not race
# the first scroll.
for {set i 0} {$i < 300 && [evalJS {document.readyState}] ne "complete"} {incr i} {pause 100}

# Each helper of the page starts when it comes into view.
# Gives the labels of the form .f whose box meets the focus ring of the
# first entry of the form, after the focus goes to that entry.
set ringCheck {apply {{} {
  if {![winfo exists .f]} return
  set e ""
  foreach w [winfo children .f] { if {[winfo class $w] in {TEntry Entry}} { set e $w; break } }
  if {$e eq ""} return
  focus -force $e
  update
  set x0 [expr {[winfo x $e] - 2}]; set y0 [expr {[winfo y $e] - 2}]
  set x1 [expr {[winfo x $e] + [winfo width $e] + 2}]; set y1 [expr {[winfo y $e] + [winfo height $e] + 2}]
  set bad {}
  foreach l [winfo children .f] {
    if {[winfo class $l] ne "TLabel"} continue
    set lx [winfo x $l]; set ly [winfo y $l]
    if {$lx < $x1 && $lx + [winfo width $l] > $x0 && $ly < $y1 && $ly + [winfo height $l] > $y0} { lappend bad $l }
  }
  return $bad
}}}
set count [evalJS {document.querySelectorAll(".zhelper").length}]
for {set k 0} {$k < $count} {incr k} {
    set fig "document.querySelectorAll(\".zhelper\")\[$k\]"
    evalJS "$fig.scrollIntoView()"
    set live false
    for {set i 0} {$i < 300 && $live ne "true"} {incr i} {
        pause 100
        set live [evalJS "$fig.classList.contains(\"zhelper-live\") || !!$fig.querySelector(\".zhelper-poster\")?.textContent.includes(\"did not\")"]
    }
    set name [evalJS "$fig.getAttribute(\"aria-label\")"]
    set ok [is [evalJS "$fig.classList.contains(\"zhelper-live\")"]]
    check "$name starts in view" $ok [expr {$ok ? "" : [evalJS "$fig.querySelector(\".zhelper-app\").textContent"]}]
    if {$ok} {
        if {[evalJS "$fig.ztkApp.eval(\"winfo exists .foot.res\").result === \"1\""] eq "true"} {
            set res [evalJS "$fig.ztkApp.eval(\".foot.res tag ranges error\").result"]
            check "$name shows a result with no error" [expr {$res eq ""}] [evalJS "$fig.ztkApp.eval(\".foot.res get 1.0 end\").result"]
        }
        # The focus ring of the first entry of the form (2 pixels outside the
        # entry) meets no label of the form (ztk#737).
        set ring [evalJS "$fig.ztkApp.eval([jstr $ringCheck]).result"]
        check "$name keeps the focus ring of its first entry clear of the labels" [expr {$ring eq ""}] $ring
        if {$shot ne ""} {
            pause 300
            set r [evalJS "JSON.stringify((() => { const b = $fig.getBoundingClientRect(); return \[b.x + scrollX, b.y + scrollY, b.width, Math.min(b.height, 900)\]; })())"]
            ztcl::cdp screenshot $p [regsub {\.png$} $shot "-[expr {$k + 1}].png"] -clip [ztcl::json get -null {} $r]
        }
    }
}
proc enter {} {
    global p
    ztcl::cdp key $p keyDown Enter -code Enter
    ztcl::cdp key $p keyUp Enter -code Enter
    pause 200
    evalJS {document.querySelector(".zpage-shell [aria-live]").textContent}
}
# The chars of a text go to the shell as key events with a text only.
proc typeText {s {up 1}} {
    global p
    foreach ch [split $s {}] {
        ztcl::cdp key $p keyDown $ch -text $ch -vk 0
        if {$up} {ztcl::cdp key $p keyUp $ch -vk 0}
    }
}
proc helperApp {name} {return "document.querySelector('.zhelper\[aria-label=\"Helper: $name\"\]')?.ztkApp"}
proc tcl {app s} {evalJS "$app.eval([jstr $s]).result"}
if {[is [evalJS "!![helperApp {Build a regexp}]"]]} {
    set app [helperApp {Build a regexp}]
    pause 200
    set v [tcl $app {set helper::cmd}]
    check "the helper shows the command" [expr {$v eq {regexp -all -inline {#(\w+)} {buy milk #home #shop}}}] $v
    set v [tcl $app {.foot.res get 1.0 end-1c}]
    check "the helper shows the result of the shell" [expr {$v eq {{#home} home #shop shop}}] $v
    tcl $app {set str {#a}; set all 0}
    pause 200
    set v [tcl $app {.foot.res get 1.0 end-1c}]
    check "an edit gives a new command and result" [expr {$v eq {{#a} a}}] $v
    # The page keeps its scroll position: the shell docks in the window.
    set before [evalJS scrollY]
    tcl $app {.foot.put invoke}
    pause 400
    set after [evalJS scrollY]
    check "the button keeps the scroll position of the page" [expr {$after == $before}] "$before -> $after"
    check "the shell is in view after the button" [is [evalJS {(() => { const r = document.querySelector(".zshell-screen").getBoundingClientRect(); return r.top >= 0 && r.bottom <= innerHeight; })()}]]
    check "the button focuses the shell" [is [evalJS {document.activeElement?.className === "zshell-input"}]]
    set said [enter]
    check "the button puts the command on the line of the shell" [expr {$said eq {{#a} a}}] [jstr $said]
    if {[is [evalJS {!!document.querySelector(".zshell-dock")}]]} {
        evalJS {document.querySelector(".zshell-dock").click()}
        pause 200
        check "Put back returns the shell to the page" [is [evalJS "!document.querySelector(\".zshell-docked\") && scrollY === $after"]] [evalJS scrollY]
    }
    evalJS {document.querySelector(".zshell-input").focus({ preventScroll: true })}
    typeText "set text"
    set state [enter]
    check "the shell has the state of the page" [expr {$state eq "buy milk #home #shop"}] [jstr $state]
}

if {[is [evalJS "!![helperApp {JSON inspector}]"]]} {
    set app [helperApp {JSON inspector}]
    set path {dict get [lindex [dict get $d users] 0] name}
    set v [tcl $app {set helper::cmd}]
    check "the inspector shows the parse command" [expr {$v eq {set d [ztcl::json parse -null null [readfile users.json]]}}] $v
    tcl $app {.foot.put invoke}
    pause 200
    enter
    tcl $app "foreach id \[array names paths\] \{ if \{\$paths(\$id) eq \{$path\}\} \{ .f.tree selection set \$id \} \}"
    pause 300
    set v [tcl $app {set helper::cmd}]
    check "a node gives its path" [expr {$v eq $path}] $v
    set v [tcl $app {.foot.res get 1.0 end-1c}]
    check "the path gives its value" [expr {$v eq "Ada"}] $v
    tcl $app {.foot.put invoke}
    pause 200
    set said [enter]
    check "the path runs in the shell" [expr {$said eq "Ada"}] [jstr $said]
}
# Alt-I opens the inspector on the last result, and a node puts its
# path on the line of the shell.
if {[is [evalJS "!![helperApp {Build a regexp}]"]]} {
    evalJS {document.querySelector(".zshell-input").focus({ preventScroll: true })}
    typeText "dict create name Ada lang Tcl year 1843" 0
    enter
    ztcl::cdp key $p rawKeyDown i -code KeyI -modifiers 1 -vk 0
    pause 200
    set rows [evalJS {[...document.querySelectorAll("dialog.zshell-inspect .row code")].map((c) => c.textContent).join("|")}]
    check "Alt-I shows the paths of the last result" [expr {$rows eq {set _|dict get $_ name|dict get $_ lang|dict get $_ year}}] $rows
    evalJS {[...document.querySelectorAll("dialog.zshell-inspect .row")].find((r) => r.textContent.startsWith("dict get $_ name")).querySelector("button").click()}
    pause 200
    check "the inspector closes and focuses the shell" [is [evalJS {!document.querySelector("dialog") && document.activeElement?.className === "zshell-input"}]]
    set said [enter]
    check "the path of a node runs in the shell" [expr {$said eq "Ada"}] [jstr $said]
}

if {$shot ne ""} {ztcl::cdp screenshot $p $shot}

# On a small screen each helper is its title line and its caption until
# the reader opens it.
if {$count} {
    ztcl::cdp viewport $p 390 800 -mobile true
    ztcl::cdp call $p Page.reload
    pause 1500
    set fig {document.querySelector(".zhelper")}
    check "a closed helper is short on a small screen" [is [evalJS "$fig.offsetHeight < 180 && !!$fig.querySelector(\".zhelper-open\") && !$fig.classList.contains(\"zhelper-live\")"]] [evalJS "$fig.offsetHeight"]
    evalJS "$fig.querySelector(\".zhelper-open\").click()"
    set live false
    for {set i 0} {$i < 300 && $live ne "true"} {incr i} {
        pause 100
        set live [evalJS "$fig.classList.contains(\"zhelper-live\")"]
    }
    check "the Open button starts the helper" [is $live]
}
done [expr {$failed ? 1 : 0}]
