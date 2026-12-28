# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Checks that each part of the built site follows the menu Language of
# docs/site/tabs.js (ztcl#2052), in a headless Chromium at a width of
# 1280 and of 390 pixels:
#
# - a reference page: each group of examples shows the tab of the
#   language, or a note when it has none;
# - a page of a subcommand: the same, with its link to the program;
# - a page of prose with live examples in Tcl: a note in each language
#   but Tcl;
# - a page of prose with code in several languages (Embedding): no note
#   in a language of its code blocks, and a note in another one;
# - the pane of the search panel: the example of a command in the
#   language, as tools/docs/site-search.tcl checks in more detail;
# - the language stays from one page to the next, and the menu is in
#   the window, with no page wider than the window.
#
#   zig build wasm wasm-threads wasm-shell wasm-host
#   zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/docs/site.tcl site
#   zig-out/bin/ztcl --allow file,channels,socket,package,clock,event,exec --tclsh tools/docs/site-lang.tcl site chromium
#
# The small server of tools/docs/serve.tcl gives the site. It uses the
# test language of ztcl::browser (docs/modules/browser.md). The exit code
# is 0 when each test passes, and 1 when a test fails.

package require ztcl::browser
namespace import ztcl::browser
source [file join [file dirname [info script]] serve.tcl]

lassign $argv siteArg chrome
set site [file normalize [expr {$siteArg ne "" ? $siteArg : "site"}]]
browser configure -args --no-sandbox
if {$chrome ne ""} {
    set path [auto_execok $chrome]
    browser configure -chromium [expr {$path ne "" ? [lindex $path 0] : $chrome}]
}
set base [serve [list srvUnder $site]]/

# The languages of the menu, and a word of the code of the pane of
# lsort in each one.
set langs {Tcl "lsort " C ztcl_new() Zig ztcl.Interp Go ztcl.New() Rust ztcl::Interp::new() JavaScript Interp.create}

namespace eval ::ztcl::browser::dsl {
    proc must {cond detail} {if {![uplevel 1 [list expr $cond]]} {error $detail}}
    # Chooses NAME in the menu Language, as a reader does.
    proc lang {name} {
        expect visible ".lang-switch select"
        eval [string map [list LL $name] {(() => { const m = document.querySelector(".lang-switch select"); m.value = "LL"; m.dispatchEvent(new Event("change")); })()}]
    }
    # The text of the notes of the language in the article.
    proc notes {} {
        eval {[...document.querySelectorAll("article .lang-note, main .lang-note")].filter((n) => n.offsetParent !== null).map((n) => n.textContent).join(" | ")}
    }
    # Each group of tabs shows the tab NAME, or has a note: the count of
    # the groups that do neither.
    proc wrongGroups {name} {
        eval [string map [list LL $name] {[...document.querySelectorAll(".tabs")].filter((g) => {
            const on = g.querySelector(":scope > input[data-tab]:checked");
            return !(on && on.dataset.tab === "LL") && !g.querySelector(":scope > .lang-note");
        }).length}]
    }
    # The menu is in the window, and the page is not wider than it.
    proc fits {w} {
        must {[eval {(() => { const r = document.querySelector(".lang-switch").getBoundingClientRect(); return r.width > 0 && r.left >= 0 && r.right <= innerWidth + 1; })()}] eq "true"} "the menu Language is outside the window"
        must {[eval {document.documentElement.scrollWidth}] <= $w} "the page is wider than $w px"
    }
}

browser suite {
    foreach size {1280x900 390x844} {
        set w [lindex [split $size x] 0]
        page ${base}reference/lsort/ -size $size {
            foreach {name word} $langs {
                test "$w px: the reference page of lsort in $name" {
                    lang $name
                    must {[eval {document.body.dataset.lang}] eq $name} "data-lang of <body>"
                    set n [wrongGroups $name]
                    must {$n == 0} "$n groups of examples show neither the $name tab nor a note"
                    fits $w
                }
            }
            test "$w px: a page of a subcommand in Go keeps the language of the last page" {
                goto ${base}reference/string/length/
                must {[eval {document.querySelector(".lang-switch select").value}] eq "JavaScript"} "the menu did not keep the language of the last page"
                lang Go
                set n [wrongGroups Go]
                must {$n == 0} "$n groups show neither the Go tab nor a note"
                fits $w
            }
        }
        page ${base}quickstart/ -size $size {
            test "$w px: a page of prose in Tcl says that it has no C code" {
                lang C
                must {[string match "*no C code*Tcl*" [notes]]} "notes: [notes]"
                expect visible ".live-demo"
                lang Tcl
                must {[notes] eq ""} "a note in Tcl: [notes]"
                fits $w
            }
        }
        page ${base}embedding/ -size $size {
            test "$w px: a page with code in C, Zig, Go, and Rust has no note in them, and one in JavaScript" {
                foreach name {C Zig Go Rust Tcl} {
                    lang $name
                    must {[notes] eq ""} "a note in $name: [notes]"
                }
                lang JavaScript
                must {[string match "*no JavaScript code*" [notes]]} "notes in JavaScript: [notes]"
                lang Tcl
                fits $w
            }
        }
        page ${base}reference/lsort/ -size $size {
            foreach {name start} {Go {ztcl\.New\(\)} Tcl {^\s*lsort }} {
                test "$w px: the pane of the search shows the lsort example in $name" {
                    lang $name
                    eval {(() => { const f = document.getElementById("site-q"); if (getComputedStyle(f).display === "none" || !f.offsetWidth) document.querySelector(".fm-find")?.click(); })()}
                    expect visible #site-q
                    eval {(() => { const f = document.getElementById("site-q"); f.value = ""; f.dispatchEvent(new Event("input")); })()}
                    type #site-q lsort
                    # The page draws the pane two times, and it is empty in
                    # between. So one check waits for the code of this
                    # language and reads it.
                    expect text $start -regexp -in "#fm-pane .fm-code code, .fm-fold .fm-code code" -timeout 20000
                    key Escape
                    key Escape
                    # On a small screen the field is in a sheet, which moves
                    # away. The next language opens it again, so it must be gone.
                    if {$w < 800} {expect gone #site-q}
                }
            }
        }
    }
}
