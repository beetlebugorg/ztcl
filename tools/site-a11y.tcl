# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Checks the accessibility of the pages of the built site in a headless
# Chromium (ztcl#1197), against WCAG 2.2 level AA:
#
# - The contrast of each visible text with the background behind it, in
#   the light and in the dark theme: 4.5 to 1, or 3 to 1 for large text
#   (24 px, or 18.66 px and bold). The background is the composite of
#   the background colors of the element and its ancestors; text over an
#   image or a gradient is left out, as no color is known there.
# - A name for each control: the accessibility tree of Chromium gives
#   the computed name of each link, button, field, tab, and so on.
# - The language of the page (`<html lang>`), and an `alt` on each image.
#
# The contrast check reads the text nodes, so it leaves out the value and
# the placeholder of a field.
#
# It reports two more things that do not fail the check: a heading that
# skips a level, and a page that needs a horizontal scroll at a width of
# 320 CSS pixels (the reflow of a zoom of 400 percent).
#
#   python3 tools/build-docs.py site
#   ztcl --allow file,channels,socket,package,clock,event,exec --tclsh tools/site-a11y.tcl site /usr/bin/chromium [page ...]
#
# With no page, it checks each page of the site. A fault prints once,
# with the count of the pages that have it and the first page. The exit
# code is 1 when a check fails.
#
# The package ztcl::cdp drives the browser, and a small server in this
# file gives the site. This file does not load any other file of the
# project.
#
# ztcl and ztk have the same copy of this file: a change goes to both.

package require ztcl::cdp

lassign $argv siteArg browserArg
set only [lrange $argv 2 end]
set site [file normalize [expr {$siteArg ne "" ? $siteArg : "site"}]]
set browser [expr {$browserArg ne "" ? $browserArg : [expr {[info exists ::env(CHROME)] ? $::env(CHROME) : "/usr/bin/chromium"}]}]

# The pages: each index.html of the site, as the path of its folder.
set pages {}
proc walk {dir rel} {
    global pages
    foreach f [glob -nocomplain -directory $dir -types f index.html] {lappend pages $rel}
    foreach d [glob -nocomplain -directory $dir -types d *] {walk $d $rel[file tail $d]/}
}
if {[llength $only]} {
    foreach pg $only {
        set pg [string trimleft $pg /]
        if {[string index $pg end] ne "/"} {append pg /}
        if {$pg eq "/"} {set pg ""}
        lappend pages $pg
    }
} else {
    walk $site ""
}
# A page that moved is a stub with a refresh to its new place, which can
# be off the site (GitHub). The check leaves it out: its target is a
# page of the site on its own, or not ours.
proc moved {pg} {
    global site
    set f [file join $site $pg index.html]
    if {![file exists $f]} {
        puts stderr "site-a11y: no page $f"
        exit 2
    }
    set h [open $f]
    set text [read $h]
    close $h
    regexp -nocase {<meta http-equiv="refresh"} $text
}
set kept {}
foreach pg $pages {if {![moved $pg]} {lappend kept $pg}}
set pages [lsort $kept]

# A static file server on the loopback address. serve RESOLVER gives the
# base URL. RESOLVER is a command prefix that gets the decoded path of a
# request and gives a file, or an empty string for a 404. Each answer
# closes its connection. srvUnder ROOT gives a RESOLVER for the files
# below ROOT.
set srvTypes {.html text/html .mjs text/javascript .js text/javascript .css text/css .wasm application/wasm .svg image/svg+xml .ttf font/ttf .woff2 font/woff2 .png image/png .jpg image/jpeg .webp image/webp .json application/json .txt text/plain}
proc serve {resolver} {
    set ::srvResolver $resolver
    set srv [socket -server srvAccept -myaddr 127.0.0.1 0]
    return http://127.0.0.1:[lindex [fconfigure $srv -sockname] 2]
}
proc srvUnder {root path} {
    set root [file normalize $root]
    set f [file normalize [file join $root [string trimleft $path /]]]
    expr {[string first $root/ $f] == 0 ? $f : ""}
}
proc srvAccept {sock addr port} {
    fconfigure $sock -blocking 0 -translation binary
    set ::srvBuf($sock) ""
    fileevent $sock readable [list srvRead $sock]
}
proc srvRead {sock} {
    if {[catch {read $sock} d]} {srvEnd $sock; return}
    append ::srvBuf($sock) $d
    if {[string first "\r\n\r\n" $::srvBuf($sock)] < 0} {
        if {[eof $sock]} {srvEnd $sock}
        return
    }
    fileevent $sock readable {}
    set target [lindex [split [lindex [split $::srvBuf($sock) \n] 0] " "] 1]
    set p [lindex [split $target ?] 0]
    while {[regexp -indices {%([0-9a-fA-F][0-9a-fA-F])} $p m h]} {
        set p [string replace $p {*}$m [format %c [scan [string range $p {*}$h] %x]]]
    }
    if {[string index $p end] eq "/"} {append p index.html}
    set f [{*}$::srvResolver $p]
    if {$f eq "" || ![file isfile $f]} {
        catch {puts -nonewline $sock "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"; flush $sock}
    } else {
        set type application/octet-stream
        dict for {ext t} $::srvTypes {if {[file extension $f] eq $ext} {set type $t}}
        set h [open $f rb]
        set body [read $h]
        close $h
        catch {
            fconfigure $sock -blocking 1
            puts -nonewline $sock "HTTP/1.1 200 OK\r\nContent-Type: $type\r\nContent-Length: [string length $body]\r\nConnection: close\r\n\r\n"
            puts -nonewline $sock $body
            flush $sock
        }
    }
    srvEnd $sock
}
proc srvEnd {sock} {
    unset -nocomplain ::srvBuf($sock)
    catch {close $sock}
}

set base [serve [list srvUnder $site]]/
set failed 0
set b ""
set p ""

proc done {code} {
    global b
    if {$b ne ""} {catch {ztcl::cdp close $b}}
    exit $code
}
proc jstr {s} {ztcl::json encode -schema string $s}
proc pause {ms} {ztcl::cdp sleep $ms}
# A JavaScript exception is a Tcl error here.
proc evalJS {expr} {ztcl::cdp eval $::p $expr}
proc jget {json args} {ztcl::json get -null {} $json {*}$args}

# The checks in the page. It gives a list of faults: {kind, key, detail}.
# The key groups one fault over the pages: the place of the element and
# its colors.
set PAGE_CHECK {(() => {
  const out = [];
  const parse = (s) => {
    const m = s.match(/rgba?\(([^)]+)\)/);
    if (!m) return null;
    const p = m[1].split(/[ ,\/]+/).filter(Boolean).map(Number);
    return { r: p[0], g: p[1], b: p[2], a: p.length > 3 ? p[3] : 1 };
  };
  const over = (top, bottom) => ({
    r: top.r * top.a + bottom.r * (1 - top.a),
    g: top.g * top.a + bottom.g * (1 - top.a),
    b: top.b * top.a + bottom.b * (1 - top.a),
    a: 1,
  });
  const lum = (c) => {
    const f = (v) => { v /= 255; return v <= 0.04045 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4); };
    return 0.2126 * f(c.r) + 0.7152 * f(c.g) + 0.0722 * f(c.b);
  };
  const ratio = (a, b) => { const x = lum(a), y = lum(b); return (Math.max(x, y) + 0.05) / (Math.min(x, y) + 0.05); };
  const hex = (c) => "#" + [c.r, c.g, c.b].map((v) => Math.round(v).toString(16).padStart(2, "0")).join("");
  // The background behind an element: the colors of its ancestors from the
  // root down, each over the one below. Null over an image or a gradient.
  const backdrop = (el) => {
    const chain = [];
    for (let e = el; e; e = e.parentElement) chain.push(e);
    // The canvas is white; the chain has <html> and <body> on it.
    let bg = { r: 255, g: 255, b: 255, a: 1 };
    for (const e of chain.reverse()) {
      const s = getComputedStyle(e);
      if (s.backgroundImage !== "none" && e !== document.documentElement && e !== document.body) return null;
      const c = parse(s.backgroundColor);
      if (c && c.a > 0) bg = over(c, bg);
    }
    return bg;
  };
  const where = (el) => {
    const parts = [];
    for (let e = el; e && e !== document.body && parts.length < 3; e = e.parentElement) {
      let p = e.tagName.toLowerCase();
      if (e.id) p += "#" + e.id;
      else if (e.classList.length) p += "." + [...e.classList].slice(0, 2).join(".");
      parts.unshift(p);
    }
    return parts.join(" > ");
  };
  const seen = new Set();
  const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
  for (let n = walker.nextNode(); n; n = walker.nextNode()) {
    if (!n.data.trim()) continue;
    const el = n.parentElement;
    if (!el || seen.has(el)) continue;
    seen.add(el);
    if (el.closest("[aria-hidden=true], canvas, svg, noscript, template")) continue;
    const s = getComputedStyle(el);
    if (s.visibility !== "visible" || s.display === "none") continue;
    const rects = el.getClientRects();
    if (!rects.length || (rects[0].width < 1 && rects[0].height < 1)) continue;
    // A clipped text for screen readers only has no contrast to see.
    if (rects[0].width <= 1 || rects[0].height <= 1) continue;
    // WCAG leaves out the text of a disabled control.
    if (el.closest(":disabled")) continue;
    let opacity = 1;
    for (let e = el; e; e = e.parentElement) opacity *= Number(getComputedStyle(e).opacity);
    if (opacity < 0.1) continue;
    const fg0 = parse(s.color);
    const bg = backdrop(el);
    if (!fg0 || !bg) continue;
    const fg = over({ ...fg0, a: fg0.a * opacity }, bg);
    const size = parseFloat(s.fontSize);
    const bold = Number(s.fontWeight) >= 700;
    const large = size >= 24 || (size >= 18.66 && bold);
    const need = large ? 3 : 4.5;
    const r = ratio(fg, bg);
    if (r + 0.005 < need) {
      out.push({ kind: "contrast", key: where(el) + " " + hex(fg) + " on " + hex(bg), detail: r.toFixed(2) + " (needs " + need + ") " + JSON.stringify(n.data.trim().slice(0, 40)) });
    }
  }
  if (!document.documentElement.lang) out.push({ kind: "lang", key: "html", detail: "no lang" });
  for (const img of document.querySelectorAll("img:not([alt])")) out.push({ kind: "alt", key: where(img), detail: img.getAttribute("src") });
  let last = 0, h1 = 0;
  for (const h of document.querySelectorAll("h1, h2, h3, h4, h5, h6")) {
    if (h.closest("[hidden], [aria-hidden=true]")) continue;
    const lv = Number(h.tagName[1]);
    if (lv === 1) h1++;
    if (last && lv > last + 1) out.push({ kind: "heading", key: "h" + last + " to h" + lv, detail: JSON.stringify(h.textContent.trim().slice(0, 40)) });
    last = lv;
  }
  if (h1 !== 1) out.push({ kind: "heading", key: h1 + " h1", detail: "" });
  return out;
})()}

set WIDE {(() => {
      const w = document.documentElement.clientWidth;
      if (document.documentElement.scrollWidth <= w + 1) return null;
      let worst = null;
      for (const e of document.body.querySelectorAll("*")) {
        const r = e.getBoundingClientRect();
        if (r.right <= w + 1 || e.closest("pre, table, .scroll, [style*=overflow]")) continue;
        let inScroll = false;
        for (let p = e.parentElement; p; p = p.parentElement) { const o = getComputedStyle(p).overflowX; if (o === "auto" || o === "scroll" || o === "hidden") { inScroll = true; break; } }
        if (inScroll) continue;
        if (!worst || r.right > worst.right) worst = { right: Math.round(r.right), tag: e.tagName.toLowerCase() + (e.className && typeof e.className === "string" ? "." + e.className.split(/\s+/)[0] : "") };
      }
      return worst;
    })()}

# The roles of the controls that need a name.
set CONTROLS {link button checkbox radio textbox searchbox combobox listbox slider spinbutton switch tab menuitem menuitemcheckbox menuitemradio treeitem option}

# A call that gets no answer in 30 s fails, so one page that hangs
# does not stop the check.
after 3600000 {puts "FAIL: timeout"; done 1}
set b [ztcl::cdp launch -timeout 30000 -chrome $browser -args {--no-sandbox --hide-scrollbars}]
set p [ztcl::cdp page $b]
ztcl::cdp call $p DOM.enable
ztcl::cdp call $p Accessibility.enable

array set faults {}
set faultOrder {}
proc note {kind key page scheme detail} {
    global faults faultOrder
    set id "$kind\t$key"
    if {![info exists faults($id)]} {
        set faults($id) [dict create kind $kind key $key pages {} schemes {} first $page detail $detail]
        lappend faultOrder $id
    }
    set f $faults($id)
    if {$page ni [dict get $f pages]} {dict lappend f pages $page}
    if {$scheme ni [dict get $f schemes]} {dict lappend f schemes $scheme}
    set faults($id) $f
}

proc loadPage {page} {
    global p base
    ztcl::cdp call $p Page.navigate [ztcl::json object url [jstr $base$page]]
    # The document of the page, not the one before it: that one can still
    # say "complete" before the navigation commits, and the new one can
    # have no body yet.
    set want [jstr [regsub {^[a-z]+://[^/]*} $base$page {}]]
    set ready 0
    for {set i 0} {$i < 100 && !$ready} {incr i} {
        pause 50
        set ready [expr {![catch {evalJS "location.pathname === $want && document.readyState === \"complete\" && !!document.body"} v] && $v eq "true"}]
    }
    # After 5 s the page counts as one that did not answer.
    if {!$ready} {error "the page did not load in 5 s"}
    # The fonts, for at most 3 s: a font that never loads does not stop the page.
    catch {evalJS {Promise.race([document.fonts.ready, new Promise((r) => setTimeout(r, 3000))]).then(() => 1)}}
    # Each image loads now, also a lazy one below the fold, for at most 5 s.
    catch {evalJS {Promise.race([Promise.all([...document.images].map((i) => { i.loading = "eager"; return i.decode().catch(() => 0); })), new Promise((r) => setTimeout(r, 5000))]).then(() => 1)}}
}

set t0 [clock milliseconds]
proc attr {a k} {
    set i [lsearch -exact $a $k]
    if {$i >= 0 && $i % 2 == 0} {return [lindex $a [expr {$i + 1}]]}
    return ""
}
proc nameless {} {
    global p CONTROLS
    set out {}
    set r [ztcl::cdp call $p Accessibility.getFullAXTree]
    if {![dict exists $r nodes]} {return {}}
    foreach n [dict get $r nodes] {
        if {[dict exists $n ignored] && [dict get $n ignored] eq "true"} continue
        if {![dict exists $n role value] || [dict get $n role value] ni $CONTROLS} continue
        set name ""
        if {[dict exists $n name value]} {set name [dict get $n name value]}
        if {[string trim $name] eq ""} {lappend out $n}
    }
    return $out
}
proc checkOne {page scheme} {
    global p PAGE_CHECK WIDE
    ztcl::cdp call $p Emulation.setEmulatedMedia [ztcl::json object features [ztcl::json array \
        [ztcl::json object name {"prefers-color-scheme"} value [jstr $scheme]] \
        [ztcl::json object name {"prefers-reduced-motion"} value {"reduce"}]]]
    ztcl::cdp viewport $p 1280 900
    loadPage $page
    # The choice of the theme button stays in localStorage: follow the scheme.
    evalJS "document.documentElement.setAttribute(\"data-theme\", \"$scheme\")"
    set found [evalJS "JSON.stringify($PAGE_CHECK)"]
    foreach f [ztcl::json get -null {} $found] {
        set kind [dict get $f kind]
        if {$scheme eq "dark" && $kind ne "contrast"} continue
        note $kind [dict get $f key] $page $scheme [dict get $f detail]
    }
    if {$scheme eq "dark"} return
    # The names of the controls, from the accessibility tree.
    # Chromium updates the tree some time after an image loads, so a
    # control with no name gets a second look after a pause.
    set missing [nameless]
    if {[llength $missing]} {
        pause 1500
        set missing [nameless]
    }
    foreach n $missing {
        set what [dict get $n role value]
        if {[dict exists $n backendDOMNodeId]} {
            set d [ztcl::cdp call $p DOM.describeNode [ztcl::json object backendNodeId [dict get $n backendDOMNodeId]]]
            if {[dict exists $d node]} {
                set node [dict get $d node]
                set a {}
                if {[dict exists $node attributes]} {set a [dict get $node attributes]}
                append what " <[dict get $node localName]"
                if {[attr $a id] ne ""} {append what "#[attr $a id]"}
                if {[attr $a class] ne ""} {append what ".[join [lrange [regexp -all -inline {\S+} [attr $a class]] 0 1] .]"}
                append what ">"
                if {[attr $a href] ne ""} {append what " href=[attr $a href]"}
            }
        }
        note name $what $page $scheme "no name"
    }
    # The reflow at 320 CSS pixels: a page that needs a horizontal scroll.
    ztcl::cdp viewport $p 320 640 -mobile true
    pause 50
    set wide [evalJS "JSON.stringify($WIDE)"]
    if {$wide ne "null"} {
        note reflow [jget $wide tag] $page light "[jget $wide right] px wide at 320"
    }
}

# Each page in each scheme. A page that hangs is a fault, and the check
# goes on with the next one. A line on stderr every 100 pages shows the
# progress, and the end names the slowest pages.
set times {}
set i 0
foreach page $pages {
    set start [clock milliseconds]
    foreach scheme {light dark} {
        # A page can be between two documents when a check runs (the
        # playground loads its wasm and then changes the page), so a failed
        # page gets one more try before it is a fault.
        for {set attempt 1} {$attempt <= 2} {incr attempt} {
            if {![catch {checkOne $page $scheme} msg]} break
            catch {ztcl::cdp call $p Page.navigate {{"url":"about:blank"}}}
            # One line: the first line of the error, with no stack.
            if {$attempt == 2} {note timeout [lindex [split $msg \n] 0] $page $scheme "the page did not answer"}
        }
    }
    lappend times [list [expr {[clock milliseconds] - $start}] $page]
    incr i
    if {$i % 100 == 0} {puts stderr "site-a11y: $i of [llength $pages] pages, [expr {([clock milliseconds] - $t0) / 1000}] s"}
}
set times [lsort -integer -decreasing -index 0 $times]
set slow {}
foreach t [lrange $times 0 4] {lappend slow [format "/%s %.1f s" [lindex $t 1] [expr {[lindex $t 0] / 1000.0}]]}
puts stderr "site-a11y: the slowest pages: [join $slow {, }]"

set FAIL {contrast name lang alt timeout}
set list {}
foreach id $faultOrder {lappend list $faults($id)}
proc byKind {a b} {
    set c [string compare [dict get $a kind] [dict get $b kind]]
    if {$c != 0} {return $c}
    expr {[llength [dict get $b pages]] - [llength [dict get $a pages]]}
}
set list [lsort -command byKind $list]
set failed 0
foreach f $list {
    set bad [expr {[dict get $f kind] in $FAIL}]
    if {$bad} {incr failed}
    puts "[expr {$bad ? "FAIL" : "note"}] [dict get $f kind]: [dict get $f key] \[[join [dict get $f schemes] ,]\] [dict get $f detail]: [llength [dict get $f pages]] page(s), first /[dict get $f first]"
}
puts "[llength $pages] pages, $failed faults, [expr {[llength $list] - $failed}] notes, [expr {([clock milliseconds] - $t0) / 1000}] s"
done [expr {$failed ? 1 : 0}]
