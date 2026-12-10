# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Tests the search field of the top bar of a built site (the panel of
# Flight Manual: assets/find.tcl and assets/panel.tcl in ztcl) in a
# headless Chromium. SITE is ztcl or ztk, and
# selects the queries and their expected first results. URL is a page of
# the site.
#
#     (cd site && python3 -m http.server 8123) &
#     ztcl --allow file,channels,socket,package,clock,event,exec --tclsh tools/docs/site-search.tcl chromium ztcl http://127.0.0.1:8123/overview/
#
# The tests check that the panel stays closed until the focus, the first
# result of each query, the groups, each key of the panel and of its
# pane, the roles of ARIA, the code of the menu Language in the pane, and
# the field and the folded pane of a phone of 390 px. They use the test
# language of ztcl::browser (docs/modules/browser.md).
# The exit code is 0 when each test passes, and 1 when a test fails.

package require ztcl::browser
namespace import ztcl::browser
lassign $argv chrome site url

browser configure -args --no-sandbox
if {$chrome ne ""} {
    set path [auto_execok $chrome]
    browser configure -chromium [expr {$path ne "" ? [lindex $path 0] : $chrome}]
}

# Each query, the title of its first result, and the end of the path of
# its link.
set queries [dict get {
    ztcl {
        lsort          lsort          reference/lsort/
        {string map}   {string map}   reference/string/map/
        ztcl::browser  ztcl::browser  reference/ztcl-browser/
        after          after          reference/after/
        dict           dict           reference/dict/
    }
    ztk {
        {wm title}     {wm title}     */wm/title/
        canvas         canvas         */canvas/
        grid           grid           */grid/
        bind           bind           */bind/
        button         button         */button/
    }
} $site]

namespace eval ::ztcl::browser::dsl {
    proc must {cond detail} {if {![uplevel 1 [list expr $cond]]} {error $detail}}
    # The id of the selected result, and the title of the pane.
    proc sel {} {wait 60; eval {document.getElementById("site-q").getAttribute("aria-activedescendant")}}
    proc pane {} {eval {document.querySelector("#fm-pane .fm-pane-head a, .fm-fold .fm-pane-head a")?.textContent ?? ""}}
    # Types QUERY in the field and gives the title and the link of the
    # first result, and the names of the groups.
    proc ask {query} {
        eval {(() => { const f = document.getElementById("site-q"); f.value = ""; f.dispatchEvent(new Event("input")); })()}
        type #site-q $query
        expect visible #fm-o0
        set first [eval {document.querySelector("#fm-o0 .fm-title").textContent}]
        set href [eval {document.querySelector("#fm-o0").getAttribute("href")}]
        set groups [eval {[...document.querySelectorAll(".fm-group:not(.fm-hidden) .fm-group-label")].map((e) => e.textContent).join(",")}]
        list $first $href $groups
    }
    # Chooses LANG in the menu Language, as a reader does, or with no
    # menu on the page, sets it as the menu does for the next page.
    proc lang {name} {
        eval [string map [list LL $name] {(() => { localStorage.setItem("ztcl-docs-lang", "LL"); const m = document.querySelector(".lang-switch select"); if (m) { m.value = "LL"; m.dispatchEvent(new Event("change")); } else { document.documentElement.dataset.lang = document.body.dataset.lang = "LL"; } })()}]
    }
}

browser suite {
    page $url -size 1280x900 {
        # Flight Manual preloads search.json with a low priority and
        # starts the engine at idle after the load, so the test checks
        # only that the panel stays closed until the focus.
        test "the field is at the top, and the panel is closed before the focus" {
            expect visible #site-q
            must {[eval {document.getElementById("site-q").getAttribute("aria-expanded") !== "true"}] eq "true"} "the panel is open before the focus"
            set top [eval {Math.round(document.getElementById("site-q").getBoundingClientRect().top)}]
            must {$top < 40} "the field is not in the top bar: top $top"
        }
        test "the first result after the first key, and the load" -timeout 30000 {
            eval {window.__t0 = performance.now(); document.getElementById("site-q").focus()}
            type #site-q [lindex $queries 0]
            expect visible #fm-o0 -timeout 20000
            set ms [eval {Math.round(performance.now() - window.__t0)}]
            set q [lindex $queries 0]
            set key [eval [string map [list QQ $q] {(() => { const f = document.getElementById("site-q"); const t = performance.now(); f.value = "QQ"; f.dispatchEvent(new Event("input")); return Math.round(performance.now() - t); })()}]]
            puts "    first result: $ms ms after the focus, a key: $key ms"
        }
        test "the key / puts the focus in the field" {
            key /
            must {[eval {document.activeElement.id}] eq "site-q"} "no focus after /"
            expect visible #site-q
        }
        foreach {q title end} $queries {
            test "the first result of \"$q\" is $title" {
                lassign [ask $q] first href groups
                must {$first eq $title} "first result: $first ($href), groups $groups"
                must {[string match *$end $href]} "the link $href does not end with $end"
            }
        }
        test "the groups start with Commands, and Guides is before the rest" {
            lassign [ask [lindex $queries 0]] - - groups
            must {[string match Commands* $groups]} "groups: $groups"
            set g [split $groups ,]
            if {"Guides" in $g} {
                foreach other {Options Sections Text} {
                    if {$other in $g} {
                        must {[lsearch $g Guides] < [lsearch $g $other]} "groups: $groups"
                    }
                }
            }
        }
        test "Down, Up, Home, End, PageDown, and PageUp move the selection" {
            ask [lindex $queries 0]
            must {[eval {document.querySelector("#fm-o0").getAttribute("aria-selected")}] eq "true"} "the first result is not selected"
            set n [eval {document.querySelectorAll("#fm-list .fm-option:not(.fm-hidden)").length}]
            foreach {k want} [list ArrowDown fm-o1 ArrowUp fm-o0 Control+n fm-o1 Control+p fm-o0 \
                    End fm-o[expr {$n - 1}] Home fm-o0 PageDown fm-o[expr {min(5, $n - 1)}] PageUp fm-o0] {
                key $k
                must {[sel] eq $want} "$k selects [sel], not $want"
            }
            must {[eval {document.activeElement.id}] eq "site-q"} "the focus left the field"
        }
        test "Tab and Shift+Tab move between the groups" {
            ask [lindex $queries 0]
            set second [eval {document.querySelectorAll("#fm-list .fm-group:not(.fm-hidden)")[1]?.querySelector(".fm-option:not(.fm-hidden)")?.id ?? ""}]
            must {$second ne ""} "one group only"
            key Tab
            must {[sel] eq $second} "Tab selects [sel], not $second"
            key Shift+Tab
            must {[sel] eq "fm-o0"} "Shift+Tab selects [sel]"
            must {[eval {document.activeElement.id}] eq "site-q"} "Tab left the field"
        }
        test "the pane follows the selection, and the pointer selects" {
            ask [lindex $queries 0]
            expect visible "#fm-pane .fm-pane-head"
            must {[pane] eq [lindex $queries 1]} "the pane shows [pane]"
            key ArrowDown
            set t [eval {document.querySelector("#fm-o1 .fm-title").textContent}]
            wait 200
            must {[pane] eq $t} "after Down the pane shows [pane], not $t"
            eval {document.querySelector("#fm-o2 .fm-title").dispatchEvent(new MouseEvent("mouseover", {bubbles: true}))}
            wait 200
            must {[sel] eq "fm-o2"} "the pointer selects [sel]"
        }
        test "Escape clears, a second Escape closes and gives the focus back" {
            eval {document.getElementById("site-q").value = ""}
            eval {(() => { const a = document.querySelector("main a[href]"); a.id ||= "fm-test-back"; a.focus(); return a.id; })()}
            set back [eval {document.activeElement.id}]
            key /
            must {[eval {document.activeElement.id}] eq "site-q"} "no focus after /"
            type #site-q [lindex $queries 0]
            expect visible #fm-o0
            key Escape
            wait 100
            must {[eval {document.getElementById("site-q").value}] eq ""} "the first Escape did not clear the field"
            expect gone .fm-panel
            key Escape
            wait 100
            must {[eval {document.activeElement.id}] eq $back} "the focus is on [eval {document.activeElement.id || document.activeElement.tagName}], not $back"
        }
        test "Right goes into the pane, Tab moves in it, Left goes back, Ctrl+C copies" {
            eval {window.__copied = ""; navigator.clipboard.writeText = (t) => { window.__copied = t; return Promise.resolve(); }}
            ask [lindex $queries 0]
            expect visible "#fm-pane .fm-pane-head"
            key ArrowRight
            must {[eval {!!document.activeElement.closest("#fm-pane")}] eq "true"} "Right did not go into the pane"
            # Two links of the pane can have the same HTML, such as the
            # title and "Open the page", so the test marks the element.
            eval {window.__before = document.activeElement}
            key Tab
            must {[eval {!!document.activeElement.closest("#fm-pane")}] eq "true"} "Tab left the pane"
            must {[eval {document.activeElement !== window.__before}] eq "true"} "Tab did not move"
            key ArrowLeft
            must {[eval {document.activeElement.id}] eq "site-q"} "Left did not go back to the field"
            if {[eval {!!document.querySelector("#fm-pane [data-fm-copy]")}]} {
                eval {window.__copied = ""}
                key Control+c
                wait 100
                must {[eval {window.__copied}] ne ""} "Ctrl+C in the field copied nothing"
            }
        }
        test "Ctrl+Enter opens the selected result in a new tab" {
            eval {window.__opened = ""; window.open = (u) => { window.__opened = u; return null; }}
            ask [lindex $queries 0]
            set want [eval {document.getElementById("fm-o0").href}]
            key Control+Enter
            wait 100
            must {[eval {window.__opened}] eq $want} "Ctrl+Enter opened \"[eval {window.__opened}]\""
            must {[eval {location.href}] eq [eval {document.URL}]} ""
        }
        test "the roles of ARIA, the focus ring, and the key hint" {
            ask [lindex $queries 0]
            foreach {sel attr want} {#site-q role combobox #site-q aria-expanded true #fm-list role listbox #fm-o0 role option} {
                set got [eval [string map [list SS $sel AA $attr] {document.querySelector("SS").getAttribute("AA")}]]
                must {$got eq $want} "$sel $attr is $got"
            }
            must {[eval {document.getElementById("site-q").getAttribute("aria-activedescendant")}] eq "fm-o0"} "no active descendant"
            expect visible .fm-keys
            must {[string match *Enter* [eval {document.querySelector(".fm-keys").textContent}]]} "no key hint"
            expect visible "#fm-pane .fm-pane-head"
            key ArrowRight
            wait 100
            set ring [eval {getComputedStyle(document.activeElement).outlineStyle}]
            must {$ring ne "none"} "no focus ring on [eval {document.activeElement.outerHTML.slice(0, 60)}]"
        }
        test "Enter opens the selected result" {
            ask [lindex $queries 0]
            key ArrowDown
            set want [eval {document.getElementById("fm-o1").href}]
            key Enter
            expect url $want
        }
    }
    page $url -size 1280x900 {
        test "Ctrl+K puts the focus in the field" {
            expect visible #site-q
            key Control+k
            must {[eval {document.activeElement.id}] eq "site-q"} "no focus after Ctrl+K"
        }
    }
    # The menu Language of the ztcl site: the pane and "Run it here"
    # show the code of the chosen language (ztcl#2050).
    if {$site eq "ztcl"} {
        set root [regsub {[^/]+/$} $url ""]
        page ${root}reference/lsort/ -size 1280x900 {
            foreach {lang word} {Go ztcl.New() C ztcl_new() Tcl ""} {
                test "the pane of lsort shows the code of $lang" {
                    lang $lang
                    ask lsort
                    expect visible "#fm-pane .fm-code"
                    set code [eval {document.querySelector("#fm-pane .fm-code code").textContent}]
                    if {$word eq ""} {
                        must {[string match "lsort *" $code]} "the Tcl code: $code"
                    } else {
                        must {[string first $word $code] >= 0 && [string first "lsort " $code] >= 0} "the $lang code: $code"
                    }
                    must {[eval {document.querySelector("#fm-pane .fm-lang-note")?.textContent ?? ""}] eq ""} "a note on a command with a port"
                }
            }
            test "a command with no JavaScript port says so, and shows the Tcl code" {
                lang JavaScript
                ask "file mkdir"
                expect visible "#fm-pane .fm-lang-note"
                set note [eval {document.querySelector("#fm-pane .fm-lang-note").textContent}]
                must {[string match "*no example in JavaScript*" $note]} "note: $note"
                lang Tcl
            }
        }
        page ${root}search/?q=lsort -size 1280x900 {
            test "Run it here of the search page shows the Go code, with no button Run" {
                lang Go
                eval {location.reload()}
                expect visible ".fm-run-lang .fm-code"
                set code [eval {document.querySelector(".fm-run-lang .fm-code code").textContent}]
                must {[string first ztcl.New() $code] >= 0} "the Go code: $code"
                must {[eval {document.querySelectorAll(".fm-run-lang button:not(.fm-copy):not([data-fm-copy])").length}] == 0} "a button Run in Go"
                lang Tcl
                eval {location.reload()}
                expect visible ".fm-run textarea"
            }
        }
    }
    page $url -size 390x844 {
        test "a phone has the button, and it opens the field over the full width" {
            expect visible .fm-find
            must {[eval {getComputedStyle(document.getElementById("site-q")).display !== "none" && document.getElementById("site-q").offsetWidth > 0}] eq "false"} "the field shows on a phone before the button"
            must {[eval {document.documentElement.scrollWidth}] <= 390} "the page is wider than the screen"
            click .fm-find
            expect visible #site-q
            set w [eval {document.getElementById("site-q").getBoundingClientRect().width}]
            must {$w > 330} "the field is $w px wide"
            set q [lindex $queries 0]
            type #site-q $q
            expect visible #fm-o0
            set first [eval {document.querySelector("#fm-o0 .fm-title").textContent}]
            must {$first eq [lindex $queries 1]} "first result on a phone: $first"
            set r [eval {(() => { const b = document.querySelector(".fm-panel").getBoundingClientRect(); return b.left >= 0 && b.right <= innerWidth + 1; })()}]
            must {$r eq "true"} "the drop-down is outside the screen"
            expect visible ".fm-fold .fm-pane-body"
            must {[eval {getComputedStyle(document.getElementById("fm-pane")).display}] eq "none"} "the pane shows at the side on a phone"
            key ArrowDown
            wait 200
            must {[eval {!!document.querySelector("#fm-o1 + .fm-fold .fm-pane-head")}] eq "true"} "the pane does not fold below the selected result"
        }
    }
}
