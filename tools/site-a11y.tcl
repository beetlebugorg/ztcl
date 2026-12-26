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
# - The headings: one h1, the first heading of <main> is the h1, and no
#   heading skips a level.
# - The reflow at 320 CSS pixels (a zoom of 400 percent): no page needs
#   a horizontal scroll.
#
# The checks of docs/dev/accessibility.md, one for each class of defect
# that a review found (ztcl#2333, beetlebugorg/ztk#2333). Each runs on each page:
#
# - tabstop: each element in the tab order has an interactive role. A
#   block that scrolls is the one exception: it is a named region or log.
# - focus: each element in the tab order shows a ring when it has the
#   focus, and the ring is an outline or a border. A ring of box-shadow
#   only is not seen in the forced colors of Windows (High Contrast).
# - dupname: no name of a control, a region, or a group occurs more than
#   3 times in a page. A link counts when its name goes to more than 3
#   different targets. A link in a <nav> does not count: its group in
#   the menu gives its purpose.
# - tablist: no tab list in a block of code; the page has one switch of
#   the language.
# - codename: each group of code blocks that the reader sees has a name
#   that is not only the name of a language.
# - caps: no text-transform on the text of a name: a screen reader can
#   read the capitals of the CSS letter by letter.
# - skip: the first stop of the tab order is a link to the <main> of the
#   page.
# - landmark: one <main>, one banner, one contentinfo, and a name on each
#   navigation when a page has more than one.
# - role: each menu has items, and each tab list has tabs.
# - linktext: no link with a text such as "here" or "more".
# - motion: with prefers-reduced-motion, no animation runs without end or
#   longer than 1 s, and the page does not scroll with smooth motion.
#
#   ztcl --allow file,channels,socket,package,clock,event,exec --tclsh tools/site-a11y.tcl SITE ?BROWSER? ?PAGE ...?
#
# SITE is the folder of the built site (tools/docs/site.tcl of ztcl,
# tools/site.tcl of ztk), or a URL. docs/dev/accessibility.md has the
# promises that the check keeps.
#
# With no page, it checks each page of the site. A URL in the place of
# SITE checks the named pages of a site on a server. A fault prints once,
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
# A URL in the place of the folder checks a site on a server, such as
# the published site: then each page must be named.
set remote [string match http*://* $siteArg]
set site [expr {$remote ? $siteArg : [file normalize [expr {$siteArg ne "" ? $siteArg : "site"}]]}]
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
} elseif {$remote} {
    puts stderr "site-a11y: name the pages of a site on a server"
    exit 2
} else {
    walk $site ""
}
# A page that moved is a stub with a refresh to its new place, which can
# be off the site (GitHub). The check leaves it out: its target is a
# page of the site on its own, or not ours.
proc moved {pg} {
    global site remote
    if {$remote} {return 0}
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

set base [expr {$remote ? "[string trimright $site /]/" : "[serve [list srvUnder $site]]/"}]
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
  const first = [...(document.querySelector("main")?.querySelectorAll("h1, h2, h3, h4, h5, h6") ?? [])].find((h) => !h.closest("[hidden], [aria-hidden=true]") && h.offsetParent !== null);
  if (first && first.tagName !== "H1") out.push({ kind: "heading", key: "main starts with " + first.tagName.toLowerCase(), detail: JSON.stringify(first.textContent.trim().slice(0, 40)) });
  return out;
})()}

# The checks of the classes of defects of docs/dev/accessibility.md, in
# the page. It gives a list of faults: {kind, key, detail}.
set A11Y_CHECK {(() => {
  const out = [];
  const fault = (kind, key, detail) => out.push({ kind, key, detail: detail ?? "" });
  const where = (el) => {
    const parts = [];
    for (let e = el; e && e !== document.body && parts.length < 3; e = e.parentElement) {
      let p = e.tagName.toLowerCase();
      if (e.id && !/\d/.test(e.id)) p += "#" + e.id;
      else if (e.classList.length) p += "." + [...e.classList].slice(0, 2).join(".");
      parts.unshift(p);
    }
    return parts.join(" > ");
  };
  const shown = (el) => el.offsetParent !== null || getComputedStyle(el).position === "fixed";
  const text = (el) => (el.getAttribute("aria-label") || el.textContent || "").replace(/\s+/g, " ").trim();
  const nameOf = (el) => {
    if (el.getAttribute("aria-label")) return el.getAttribute("aria-label").trim();
    const by = el.getAttribute("aria-labelledby");
    if (by) return by.split(/\s+/).map((id) => document.getElementById(id)?.textContent ?? "").join(" ").trim();
    return "";
  };
  // The tab order: each element that Tab can reach, in the order of the
  // document (no page of the site has a positive tabindex).
  const NATIVE = "a[href], button, input:not([type=hidden]), select, textarea, summary, iframe, [contenteditable=true], audio[controls], video[controls]";
  const ROLES = /^(button|link|checkbox|radio|textbox|searchbox|combobox|listbox|slider|spinbutton|switch|tab|menuitem|menuitemcheckbox|menuitemradio|option|treeitem|gridcell|separator|scrollbar|application|tree|grid|menu|menubar|tablist|radiogroup)$/;
  const stops = [...document.querySelectorAll(NATIVE + ", [tabindex]")].filter((e) =>
    e.tabIndex >= 0 && !e.disabled && !e.closest("[hidden], [inert], [aria-hidden=true]") && shown(e) &&
    !(e.tagName === "SUMMARY" && e.parentElement?.tagName !== "DETAILS") &&
    getComputedStyle(e).visibility === "visible");
  const scrolls = (e) => {
    const s = getComputedStyle(e);
    return (/(auto|scroll)/.test(s.overflowX) && e.scrollWidth > e.clientWidth + 1) || (/(auto|scroll)/.test(s.overflowY) && e.scrollHeight > e.clientHeight + 1);
  };
  for (const e of stops) {
    if (e.matches(NATIVE)) continue;
    const role = e.getAttribute("role") ?? "";
    if (ROLES.test(role)) continue;
    if (/^(region|log|document|article)$/.test(role) && scrolls(e) && nameOf(e)) continue;
    // A log that grows can scroll later: its box allows it.
    if (role === "log" && nameOf(e) && /(auto|scroll)/.test(getComputedStyle(e).overflowY)) continue;
    if (e.tagName === "CANVAS" && nameOf(e)) continue;
    fault("tabstop", where(e) + (role ? "[role=" + role + "]" : ""), /^(region|log|document|article)$/.test(role) ? "a " + role + " that does not scroll, or has no name" : "no interactive role");
  }
  // A block that scrolls and has nothing to focus in it is a stop of the
  // tab order of Chromium, with no tabindex: it needs a role and a name.
  for (const e of document.querySelectorAll("main pre, main .scroll, main table, main div")) {
    if (e.tabIndex >= 0 || !shown(e) || e.closest("[hidden]") || !scrolls(e)) continue;
    if (e.querySelector(NATIVE + ", [tabindex]")) continue;
    if (e.tagName === "DIV" && !e.closest("main")) continue;
    fault("tabstop", where(e), "scrolls with no tabindex, role, and name");
  }
  // The focus ring of each stop. A Tab before this check sets the mode of
  // the keyboard, so focus() shows the ring of :focus-visible.
  // The ring can be on the element or on one of its 2 parents, such as
  // the frame of a shell around its hidden field (:focus-within).
  const look1 = (e) => { const s = getComputedStyle(e); return { ol: s.outlineStyle !== "none" && parseFloat(s.outlineWidth) >= 1 && !/rgba\(.*, 0\)/.test(s.outlineColor) ? s.outlineStyle + s.outlineWidth + s.outlineColor + s.outlineOffset : "", sh: s.boxShadow, bd: s.borderTopColor + s.borderBottomColor + s.borderTopWidth + s.borderBottomWidth, bg: s.backgroundColor, td: s.textDecorationLine }; };
  const look = (e) => {
    const all = [e, e.parentElement, e.parentElement?.parentElement].filter(Boolean).map(look1);
    return { ol: all.map((l) => l.ol).join(), sh: all.map((l) => l.sh).join(), bd: all.map((l) => l.bd).join(), bg: all.map((l) => l.bg).join(), td: all[0].td };
  };
  const x = scrollX, y = scrollY;
  const had = document.activeElement;
  for (const e of stops.slice(0, 400)) {
    // The look of the element with no focus on it or in it.
    document.activeElement?.blur?.();
    const a = look(e);
    e.focus({ preventScroll: true });
    if (document.activeElement !== e) continue;
    const b = look(e);
    const forced = (b.ol !== a.ol && /\d/.test(b.ol)) || b.bd !== a.bd;
    if (!forced && b.sh === a.sh && b.bg === a.bg && b.td === a.td) fault("focus", where(e), "no focus ring");
    else if (!forced) fault("focus", where(e), "the focus ring is a box-shadow or a color only: not seen in forced colors");
  }
  had?.focus?.({ preventScroll: true });
  if (!had || had === document.body) document.activeElement?.blur?.();
  scrollTo(x, y);
  // The names of the controls: no name more than 3 times. A link counts
  // only when the name goes to more than 3 targets.
  const names = new Map();
  for (const e of document.querySelectorAll("button, [role=button], [role=tab], [role=tabpanel], [role=region], [role=group][aria-label], figure[aria-label], input, select, textarea, summary, a[href]")) {
    if (!shown(e) || e.closest("[hidden], [aria-hidden=true]")) continue;
    const n = text(e).toLowerCase();
    if (!n) continue;
    const role = e.tagName === "A" ? "link" : (e.getAttribute("role") ?? e.tagName.toLowerCase());
    const k = role + "|" + n;
    if (!names.has(k)) names.set(k, { n: 0, href: new Set(), el: e });
    const v = names.get(k);
    v.n++;
    // A link of a menu of the site takes its purpose from its group.
    if (role === "link") { if (!e.closest("nav")) v.href.add(e.href.replace(/#.*$/, "")); }
  }
  for (const [k, v] of names) {
    const count = k.startsWith("link|") ? v.href.size : v.n;
    if (count > 3) fault("dupname", k.slice(0, 60), count + " times");
  }
  // No tab list in the blocks of code, and a name on each group of them.
  for (const t of document.querySelectorAll("[role=tablist]")) {
    if (t.closest(".tabs") || t.parentElement?.querySelector(":scope pre")) fault("tablist", where(t), "a tab list of code blocks");
  }
  const LANGS = /^(tcl|c|zig|go|rust|javascript|js|python|html|css|shell|sh|bash|console|text)$/i;
  for (const g of document.querySelectorAll("main .tabs")) {
    if (!shown(g)) continue;
    const n = nameOf(g);
    if (!n || LANGS.test(n.trim())) fault("codename", where(g), n ? "the name is only a language: " + n : "no name");
  }
  // Text-transform in a name.
  const NAMED = "a, button, summary, label, legend, caption, th, h1, h2, h3, h4, h5, h6, [role=button], [role=tab], [role=link], [role=heading], option";
  const capsSeen = new Set();
  const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
  for (let n = walker.nextNode(); n; n = walker.nextNode()) {
    const t = n.data.trim();
    if (!t || t === t.toUpperCase()) continue;
    const el = n.parentElement;
    if (!el || capsSeen.has(el)) continue;
    capsSeen.add(el);
    const tt = getComputedStyle(el).textTransform;
    if (tt === "none") continue;
    const owner = el.closest(NAMED);
    if (!owner || owner.getAttribute("aria-label") || !shown(el)) continue;
    fault("caps", where(el) + " " + tt, JSON.stringify(t.slice(0, 30)));
  }
  // The skip link.
  const first = stops[0];
  const target = first?.tagName === "A" && first.getAttribute("href")?.startsWith("#") ? document.getElementById(decodeURIComponent(first.getAttribute("href").slice(1))) : null;
  if (!target || !(target.tagName === "MAIN" || target.querySelector("main") || target.closest("main"))) fault("skip", first ? where(first) : "none", "the first stop is not a link to <main>");
  // The landmarks.
  const count = (sel) => [...document.querySelectorAll(sel)].filter((e) => !e.closest("[hidden]")).length;
  if (count("main, [role=main]") !== 1) fault("landmark", count("main, [role=main]") + " main");
  if (count("body > header, [role=banner]") < 1) fault("landmark", "no banner");
  if (count("body > footer, [role=contentinfo]") < 1) fault("landmark", "no contentinfo");
  const navs = [...document.querySelectorAll("nav, [role=navigation]")].filter((e) => shown(e));
  if (navs.length > 1) for (const n of navs) if (!nameOf(n)) fault("landmark", where(n), "a navigation with no name");
  // The roles that need children.
  for (const m of document.querySelectorAll("[role=menu], [role=menubar]")) if (!m.querySelector("[role^=menuitem]")) fault("role", where(m), "a menu with no menuitem");
  for (const m of document.querySelectorAll("[role=tablist]")) if (!m.querySelector("[role=tab]")) fault("role", where(m), "a tab list with no tab");
  // The text of the links.
  for (const a of document.querySelectorAll("a[href]")) {
    if (/^(here|click here|more|read more|this|link|this page|this link)$/i.test(text(a))) fault("linktext", where(a), JSON.stringify(text(a)));
  }
  // The motion, with prefers-reduced-motion: reduce.
  if (getComputedStyle(document.documentElement).scrollBehavior === "smooth") fault("motion", "html", "scroll-behavior: smooth");
  for (const a of document.getAnimations()) {
    if (a.playState !== "running") continue;
    const t = a.effect?.getComputedTiming?.();
    if (!t || (t.iterations !== Infinity && t.activeDuration <= 1000)) continue;
    fault("motion", (a.effect.target ? where(a.effect.target) : "?") + " " + (a.animationName ?? "animation"), t.iterations === Infinity ? "runs without end" : Math.round(t.activeDuration) + " ms");
  }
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
    global p PAGE_CHECK A11Y_CHECK WIDE
    ztcl::cdp call $p Emulation.setEmulatedMedia [ztcl::json object features [ztcl::json array \
        [ztcl::json object name {"prefers-color-scheme"} value [jstr $scheme]] \
        [ztcl::json object name {"prefers-reduced-motion"} value {"reduce"}]]]
    ztcl::cdp viewport $p 1280 900
    loadPage $page
    # The choice of the theme button stays in localStorage: follow the scheme.
    evalJS "document.documentElement.setAttribute(\"data-theme\", \"$scheme\")"
    set found [evalJS "JSON.stringify($PAGE_CHECK)"]
    set found [ztcl::json get -null {} $found]
    if {$scheme eq "light"} {
        # One Tab puts the page in the mode of the keyboard, for the
        # focus rings of :focus-visible.
        ztcl::cdp key $p rawKeyDown Tab -code Tab -vk 9
        ztcl::cdp key $p keyUp Tab -code Tab -vk 9
        # The page marks a block that scrolls when its fonts are in, so a
        # page with a fault gets a second look after a pause.
        set more [ztcl::json get -null {} [evalJS "JSON.stringify($A11Y_CHECK)"]]
        if {[llength $more]} {
            pause 500
            set more [ztcl::json get -null {} [evalJS "JSON.stringify($A11Y_CHECK)"]]
        }
        lappend found {*}$more
    }
    foreach f $found {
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
            puts stderr "site-a11y: /$page ($scheme), try $attempt: [lindex [split $msg \n] 0]"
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

set FAIL {contrast name lang alt timeout heading reflow tabstop focus dupname tablist codename caps skip landmark role linktext motion}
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
