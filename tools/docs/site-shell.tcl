# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Tests the shell of the site (docs/site/shell.js) in a headless
# Chromium. It opens a page, such as playground/, waits for the canvas,
# sends keys, and checks the live region and the meter. It checks that
# the poster and the canvas have the same height, so the page does not
# move when the shell starts.
#
#     zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/docs/site.tcl out && (cd out && python3 -m http.server 8123) &
#     ztcl --allow file,channels,socket,package,clock,event,exec --tclsh tools/docs/site-shell.tcl chromium http://127.0.0.1:8123/playground/ [shot.png]
#
# It uses the test language of ztcl::browser (docs/modules/browser.md).
# Each check is a test on the one page of the shell, and the tests run in
# order. The exit code is 0 when each test passes, and 1 when a test
# fails.

package require ztcl::browser
namespace import ztcl::browser
lassign $argv chrome url shot

browser configure -args --no-sandbox
if {$chrome ne ""} {
    set path [auto_execok $chrome]
    browser configure -chromium [expr {$path ne "" ? [lindex $path 0] : $chrome}]
}

# The helpers use the page commands, so they are procs of the namespace
# of the test language.
namespace eval ::ztcl::browser::dsl {
    proc must {ok detail} {if {!$ok} {error $detail}}
    proc keys {s} {foreach c [split $s ""] {key $c}}
    proc said {} {eval {document.querySelector(".zshell [aria-live]").textContent}}
}

browser suite {
    page $url -size 1200x900 {
        set posterH 0
        # The playground reloads one time after its service worker
        # starts (playground/coi.js), and a shell starts when it comes
        # into view.
        test "the page is ready and the shell is in view" -timeout 20000 {
            for {set t 0} {$t < 150} {incr t} {
                if {[catch {eval {document.readyState === "complete" && (crossOriginIsolated || !document.querySelector("script[src$='playground.mjs']") || !navigator.serviceWorker)}} ok] == 0 && $ok eq "true"} break
                wait 100
            }
            eval {document.querySelector(".zshell").scrollIntoView({ block: "center" })}
        }
        test "the canvas replaces the poster" -timeout 30000 {
            expect visible .zshell-poster -timeout 10000
            set posterH [eval {document.querySelector(".zshell-poster").offsetHeight}]
            expect visible {.zshell-screen canvas} -timeout 20000
        }
        test "the screen has the height of the poster" {
            set boxH [eval {document.querySelector(".zshell-screen").offsetHeight}]
            must [expr {abs($boxH - $posterH) <= 1}] "$boxH vs $posterH"
            eval {document.querySelector(".zshell-input").focus()}
        }
        test "Tab completes puts, and the output goes to the live region" {
            keys pu
            key Tab
            keys hi
            key Enter
            wait 100
            must [expr {[said] eq "hi"}] [said]
        }
        test "the meter shows the compute units" {
            set meter [eval {document.querySelector(".zshell-meter span").textContent}]
            must [regexp {^Last command: \d+ of 10,000,000 compute units$} $meter] $meter
        }
        test "Ctrl-X Ctrl-E opens the line in an editor" {
            keys "set x 1"
            key Control+x
            key Control+e
            set edited [eval {document.querySelector("dialog.zshell-editor textarea")?.value}]
            must [expr {$edited eq "set x 1"}] $edited
        }
        test "the edited text goes back to the line" {
            eval {(() => { const d = document.querySelector("dialog.zshell-editor"); d.querySelector("textarea").value = "set x 2"; d.close("ok"); })()}
            wait 100
            key Enter
            wait 100
            must [expr {[said] eq "2"}] [said]
        }
        test "the compute limit stops a loop" {
            keys "while 1 {}"
            key Enter
            wait 100
            must [string match "*compute limit*" [said]] [said]
        }
        test "the meter is full after the limit" {
            set v [eval {document.querySelector(".zshell-meter progress").value}]
            must [expr {$v == 10000000}] $v
            if {$shot ne ""} {shot $shot}
        }
        test "Escape and Tab move the focus out" {
            key Escape
            key Tab
            must [eval {document.activeElement?.className !== "zshell-input"}] [eval {document.activeElement?.className}]
        }
        # The exceptions of the page, as the tool printed them before.
        foreach m [console] {
            if {[lindex $m 0] eq "exception"} {puts "exception: [lindex $m 1]"}
        }
    }
}
