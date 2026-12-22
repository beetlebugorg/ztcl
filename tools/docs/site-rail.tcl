# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Checks the left rail of the built site on the pages of the command
# reference, in a headless Chromium (ztk#815, ztcl#1287). It drives the
# browser through the DevTools protocol with ztcl::cdp.
#
# It opens a guide page and opens one more group of the rail, then
# opens the page of a command of the reference and follows its Next
# link. On each page of the reference:
# - the group Command reference is open;
# - the entry of the command of the page is the current entry, and it
#   is inside the visible part of the rail;
# - the group that the reader opened is still open;
# - the page has the links Previous or Next, and the link to the index.
# Then the button "A to Z" shows the commands with no groups, in the
# order of their names, and the next page keeps the choice (ztcl#1383).
# The button "By group" gives the groups back.
# A move to the next command keeps the scroll place of the rail when
# the new entry is already in view.
#
# Use: ztcl --allow file,channels,socket,package,clock,event,exec --tclsh tools/docs/site-rail.tcl BROWSER PROFILE-DIR BASE-URL
#      (BASE-URL: the root of the built site, served over HTTP)
# ztcl::cdp makes its own profile folder, so PROFILE-DIR is not used.
# Exit status: 0 pass, 1 fail.

package require ztcl::cdp
lassign $argv browser profile base
if {$base eq ""} {
    puts "use: ztcl --tclsh tools/docs/site-rail.tcl <browser> <profile dir> <base URL>"
    exit 1
}

set fail 0
set b ""
set p ""

proc done {code} {
    global b
    if {$b ne ""} {catch {ztcl::cdp close $b}}
    exit $code
}
proc run {expr} {
    global p
    if {[catch {ztcl::cdp eval $p $expr} v o]} {
        if {[dict get $o -errorcode] ne {ZTCL CDP EXCEPTION}} {return -options $o $v}
        return {}
    }
    return $v
}
proc jget {json args} {ztcl::json get -null {} $json {*}$args}
proc jstr {s} {ztcl::json encode -schema string $s}
proc check {ok what} {
    global fail
    if {$ok eq "" || $ok eq "false" || $ok eq "0"} {
        incr fail
        puts "FAIL: rail: $what"
    }
}

after 120000 {puts "FAIL: rail: timeout"; done 1}
set b [ztcl::cdp launch -args --no-sandbox]
set p [ztcl::cdp page $b]
ztcl::cdp viewport $p 1280 800
proc loaded {} {
    for {set i 0} {$i < 100} {incr i} {
        ztcl::cdp sleep 100
        if {[run {document.readyState === 'complete' && !!document.querySelector('.sidebar')}] eq "true"} break
    }
    ztcl::cdp sleep 200
}
proc go {url} {
    global p base
    set href [run "new URL([jstr $url], [jstr $base]).href"]
    ztcl::cdp call $p Page.navigate [ztcl::json object url [jstr $href]]
    loaded
}

# A guide page: the reader opens one more group of the rail.
go overview/
set opened [run {(() => {
  const d = [...document.querySelectorAll(".sidebar details")].find((d) => !d.open && !/reference/i.test(d.querySelector("summary").textContent));
  if (!d) return "";
  d.querySelector("summary").click();
  return d.querySelector("summary").textContent;
})()}]
check $opened "no closed group to open on overview/"

# The state of a page of the reference.
proc state {} {
    global opened
    run "JSON.stringify((() => {
  const s = document.querySelector(\".sidebar\"), sr = s.getBoundingClientRect();
  const cur = s.querySelector(\"a.cmd\[aria-current\]\");
  const cr = cur && cur.getBoundingClientRect();
  const group = \[...s.querySelectorAll(\"details\")\].find((d) => d.querySelector(\"a.cmd\"));
  const other = \[...s.querySelectorAll(\"details\")\].find((d) => d.querySelector(\"summary\").textContent === [jstr $opened]);
  return {
    path: location.pathname, refOpen: !!group && group.open, current: cur ? cur.getAttribute(\"href\") : \"\",
    inView: !!cr && cr.top >= sr.top && cr.bottom <= sr.bottom, otherOpen: !!other && other.open,
    next: (document.querySelector(\".pager .next\") || {}).href || \"\", index: !!document.querySelector(\".pager .up\"),
    scroll: s.scrollTop,
  };
})())"
}
proc checks {st} {
    global opened
    set path [jget $st path]
    foreach {k what} [list refOpen "the group Command reference is closed" current "no current command" inView "the current command is not in view" otherOpen "the group $opened closed" index "no link to the index"] {
        check [jget $st $k] "$path: $what"
    }
}

go reference/
set first [run {(document.querySelectorAll(".sidebar a.cmd")[4] || {}).href || ""}]
check $first "the rail of reference/ has no entries of commands"
go $first
set a [state]
checks $a
check [jget $a next] "[jget $a path]: no Next link"
go [jget $a next]
set c [state]
checks $c
check [expr {[jget $c path] ne [jget $a path]}] "Next did not change the page"
check [expr {abs([jget $c scroll] - [jget $a scroll]) < 80}] "[jget $c path]: the rail jumped from [jget $a scroll] to [jget $c scroll]"

# The names of the commands of the rail, the pressed button, and the
# state of the current entry.
proc order {} {
    run {JSON.stringify((() => {
  const s = document.querySelector(".sidebar"), sr = s.getBoundingClientRect();
  const names = [...s.querySelectorAll("a.cmd")].map((a) => a.title || a.textContent);
  const low = names.map((n) => n.toLowerCase());
  const cur = s.querySelector("a.cmd[aria-current]"), cr = cur && cur.getBoundingClientRect();
  return {
    count: names.length, areas: s.querySelectorAll("details.cmd-area").length,
    sorted: low.every((n, i) => !i || low[i - 1] <= n),
    by: [...s.querySelectorAll(".cmd-by button")].filter((b) => b.getAttribute("aria-pressed") === "true").map((b) => b.dataset.by).join(" "),
    inView: !!cr && cr.height > 0 && cr.top >= sr.top && cr.bottom <= sr.bottom,
  };
})())}
}
set g [order]
check [expr {[jget $g by] eq "group" && [jget $g areas] > 1}] "the rail does not start by group: $g"
run {document.querySelector('.cmd-by [data-by="az"]').click()}
foreach where {"after the click" "on the next page"} {
    set z [order]
    check [expr {[jget $z by] eq "az" && [jget $z areas] == 0}] "A to Z $where: $z"
    check [expr {[jget $z count] == [jget $g count]}] "A to Z $where: [jget $z count] of [jget $g count] commands"
    check [jget $z sorted] "A to Z $where: the names are not in order"
    check [jget $z inView] "A to Z $where: the current command is not in view"
    if {$where eq "after the click"} {go [jget $c next]}
}
run {document.querySelector('.cmd-by [data-by="group"]').click()}
set z [order]
check [expr {[jget $z by] eq "group" && [jget $z areas] == [jget $g areas]}] "By group does not give the groups back: $z"

puts [expr {$fail ? "rail: $fail failed" : "rail: ok ([jget $a path] → [jget $c path])"}]
done [expr {$fail ? 1 : 0}]
