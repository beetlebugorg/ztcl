# SPDX-License-Identifier: BSD-2-Clause
#
# Tests the search field of the top bar of a built site (assets/drop.js
# of Flight Manual) in a headless Chromium. SITE is ztcl or ztk, and
# selects the queries and their expected first results. URL is a page of
# the site.
#
#     (cd site && python3 -m http.server 8123) &
#     ztcl --allow file,channels,socket,package,clock,event,exec --tclsh tools/docs/site-search.tcl chromium ztcl http://127.0.0.1:8123/overview/
#
# The tests check that the index loads on the first focus and not with
# the page, the first result of each query, the groups, the keys "/",
# Ctrl+K, Down, Up, Enter, and Escape, and the field of a phone of 390
# px. It uses the test language of ztcl::browser (docs/modules/browser.md).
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
        after          after          */after/
        button         button         */button/
    }
} $site]

namespace eval ::ztcl::browser::dsl {
    proc must {cond detail} {if {![uplevel 1 [list expr $cond]]} {error $detail}}
    # Types QUERY in the field and gives the title and the link of the
    # first result, and the names of the groups.
    proc ask {query} {
        eval {(() => { const f = document.getElementById("site-q"); f.value = ""; f.dispatchEvent(new Event("input")); })()}
        type #site-q $query
        expect visible .fm-option
        set first [eval {document.querySelector(".fm-option .fm-title").textContent}]
        set href [eval {document.querySelector(".fm-option").getAttribute("href")}]
        set groups [eval {[...document.querySelectorAll(".fm-group-label")].map((e) => e.textContent).join(",")}]
        list $first $href $groups
    }
    proc loaded {} {
        eval {performance.getEntriesByType("resource").some((r) => r.name.endsWith("/search.json"))}
    }
}

browser suite {
    page $url -size 1280x900 {
        test "the field is at the top, and the index waits for the focus" {
            expect visible #site-q
            must {[loaded] eq "false"} "search.json loaded with the page"
            set top [eval {Math.round(document.getElementById("site-q").getBoundingClientRect().top)}]
            must {$top < 40} "the field is not in the top bar: top $top"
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
        test "Down, Up, and Escape" {
            ask [lindex $queries 0]
            must {[eval {document.querySelector(".fm-option").getAttribute("aria-selected")}] eq "true"} "the first result is not selected"
            key ArrowDown
            set sel [eval {document.getElementById("site-q").getAttribute("aria-activedescendant")}]
            must {$sel eq "fm-o-1"} "Down selects $sel"
            key ArrowUp
            set sel [eval {document.getElementById("site-q").getAttribute("aria-activedescendant")}]
            must {$sel eq "fm-o-0"} "Up selects $sel"
            key Escape
            expect gone .fm-drop
            must {[eval {document.getElementById("site-q").value}] ne ""} "Escape cleared the text"
        }
        test "Enter opens the selected result" {
            ask [lindex $queries 0]
            key ArrowDown
            set want [eval {document.getElementById("fm-o-1").href}]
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
            expect visible .fm-option
            set first [eval {document.querySelector(".fm-option .fm-title").textContent}]
            must {$first eq [lindex $queries 1]} "first result on a phone: $first"
            set r [eval {(() => { const b = document.querySelector(".fm-drop").getBoundingClientRect(); return b.left >= 0 && b.right <= innerWidth + 1; })()}]
            must {$r eq "true"} "the drop-down is outside the screen"
        }
    }
}
