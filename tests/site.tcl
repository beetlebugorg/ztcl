# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Checks the built docs site for text that leaked from the Markdown: a
# comment line such as `<!-- run -->` that shows as text on a page has
# the escaped form `&lt;!--` in the HTML. The check reads each page
# except llms-full.txt, which has the Markdown on purpose.
#
# It checks the order of each list of commands (ztcl#1383): the A to Z
# list of reference/, the groups of reference/, the menu, the tables of
# subcommands, and the command tables of the pages of the modules. The
# names compare with no case, and a name comes before a longer name that
# starts with it. The A to Z list has each name of the entries of
# docs/reference/ one time, and tools/docs/ref-coverage.tcl checks that
# each registered command has an entry.
#
# It checks that the sub-bar of each page has the links of
# docs/site/kit/links.tsv, in order. ztk has the same file.
#
# Then it serves the site on the loopback address and checks it in a
# headless Chromium with the test blocks of ztcl::browser: the color
# theme, the contrast of the text of a table head, and the fonts of the
# pages: one page of each set of stylesheets and body class uses Inter
# as the font of the body, each stylesheet of each page is a file of the
# site, and no request to the site fails.
#
# Use: zig-out/bin/ztcl --allow file,channels,exec,env,socket,package,clock,event --tclsh tests/site.tcl [site folder]
#      (default: build the site into a temp folder)
# Exit status: 0 pass, 1 fail.

source [file join [file dirname [file normalize [info script]]] .. tools lib run.tcl]
source [file join [file dirname [file normalize [info script]]] .. tools lib serve.tcl]
set root [file dirname [file dirname [file normalize [info script]]]]
set site [lindex $argv 0]
set own 0
if {$site eq ""} {
    set site [run::tmpdir ztcl-site]
    set own 1
}
proc finish {code} {
    global site own
    catch {ztcl::browser pool stop}
    if {$own} {file delete -force $site}
    run::cleanup
    exit $code
}
# The files under DIR whose name matches the glob PATTERN.
proc find {dir pattern} {
    set found {}
    foreach f [glob -nocomplain -directory $dir *] {
        if {[file isdirectory $f]} {
            lappend found {*}[find $f $pattern]
        } elseif {[string match $pattern [file tail $f]]} {
            lappend found $f
        }
    }
    return $found
}

if {$own} {
    set rc [run::inherit $root/zig-out/bin/ztcl --allow file,channels,exec --tclsh $root/tools/docs/site.tcl $site]
}
set pages [lsort [find $site index.html]]
set hits {}
foreach p $pages {
    if {[string first {&lt;!--} [run::readBinary $p]] >= 0} {lappend hits $p}
}
if {[llength $hits]} {
    puts "FAIL: a comment of the Markdown shows as text on these pages:"
    foreach h $hits {puts [string range $h [string length $site/] end]}
    finish 1
}
puts "ok: no page shows a comment of the Markdown as text ([llength $pages] pages)"

# The sub-bar of each page has the links of docs/site/kit/links.tsv for
# ztcl, in the order of the file. ztk has the same file, so the links of
# both sites stay in the same order. In the file, the links of one site
# come before the links of both sites: the sub-bar is aligned to the
# right, so the links of both sites keep their place.
set want {}
set shared 0
foreach line [split [run::readBinary $root/docs/site/kit/links.tsv] \n] {
    if {$line eq "" || [string match #* $line]} continue
    lassign [split $line \t] name ztcl ztk
    if {($ztcl eq "-" || $ztk eq "-") && $shared} {
        puts "FAIL: docs/site/kit/links.tsv: the link $name of one site comes after a link of both sites"
        finish 1
    }
    if {$ztcl ne "-" && $ztk ne "-"} {set shared 1}
    if {$ztcl ne "-"} {lappend want $name $ztcl}
}
set bad {}
set barred 0
foreach p [lsort [find $site *.html]] {
    set html [run::readBinary $p]
    if {![regexp {<nav class="bb-links"[^>]*?>(.*?)</nav>} $html - nav]} continue
    incr barred
    set got {}
    # 404.html can show at any path, so its links have the full URL.
    set is404 [expr {[file tail $p] eq "404.html"}]
    foreach {- href name} [regexp -all -inline {<a href="([^"]*)"[^>]*>([^<]*)</a>} $nav] {
        regsub {^(\./|\.\./)*} $href {} href
        if {$is404} {regsub {^https://beetlebug\.org/ztcl/} $href {} href}
        lappend got $name $href
    }
    if {$got ne $want} {lappend bad "[string range $p [string length $site/] end]: $got"}
}
if {[llength $bad]} {
    puts "FAIL: the sub-bar of these pages differs from docs/site/kit/links.tsv ($want):"
    foreach b [lrange $bad 0 9] {puts $b}
    finish 1
}
if {!$barred} {
    puts "FAIL: no page has the sub-bar"
    finish 1
}
puts "ok: the sub-bar of $barred pages has the links of docs/site/kit/links.tsv"

# ---- The order of the lists of commands ----

# The first pair of neighbors of NAMES with a wrong order, or "".
proc disorder {names} {
    foreach a [lrange $names 0 end-1] b [lrange $names 1 end] {
        if {$b ne "" && [string compare -nocase $a $b] > 0} {return "$a before $b"}
    }
    return ""
}
# The text of each match of the first group of RE in HTML.
proc texts {re html} {
    lmap {- t} [regexp -all -inline $re $html] {string map {&lt; < &gt; > &quot; \" &#39; ' &amp; &} $t}
}
proc orderFail {msg} {
    puts "FAIL: the order of the commands: $msg"
    finish 1
}
set index [run::readBinary $site/reference/index.html]
if {![regexp {<section class="ref-az">.*?</section>} $index az]} {orderFail "reference/ has no list from A to Z"}
# A long name can break after "::".
set az [string map {<wbr> {}} $az]
set names [texts {<li><a href="[^"]*"><code>([^<]*)</code></a></li>} $az]
if {[set d [disorder $names]] ne ""} {orderFail "the list from A to Z has $d"}
# Each name of the entries is in the list one time, and nothing else is.
source $root/tools/docs/reference.tcl
set want {}
foreach e [reference::parse] {lappend want {*}[reference::names $e]}
if {[lsort $names] ne [lsort -unique $want]} {
    set lost [lmap n [lsort -unique $want] {if {$n in $names} continue; set n}]
    set twice [lmap n [lsort -unique $names] {if {[llength [lsearch -all -exact $names $n]] < 2} continue; set n}]
    set extra [lmap n [lsort -unique $names] {if {$n in $want} continue; set n}]
    orderFail "the list from A to Z has not: $lost; two times: $twice; with no entry: $extra"
}
# Each link of the list opens a page, and each letter jumps to its names.
foreach href [lsort -unique [texts {<li><a href="([^"]*)">} $az]] {
    if {![file isfile $site/reference/${href}index.html]} {orderFail "a link of the list from A to Z has no page: $href"}
}
regexp {<nav class="ref-letters".*?</nav>} $az letters
set jumps [texts {<a href="#az-([^"]*)">} $letters]
if {$jumps ne [lsort -unique [lmap n $names {string tolower [string index $n 0]}]]
        || $jumps ne [texts {<h3 id="az-([^"]*)">} $az]} {orderFail "the letters of the list are $jumps"}
set lists 1
# The first quantifier of an expression decides if the match is short.
foreach {- id rows} [regexp -all -inline {<section class="ref-area"><h2 id="([^"]*?)">.*?<ul class="ref-list">(.*?)</ul>} $index] {
    incr lists
    if {[set d [disorder [texts {<a href="[^"]*"><code>([^<]*)</code>} $rows]]] ne ""} {orderFail "the group $id of reference/ has $d"}
}
if {$lists < 2} {orderFail "reference/ has no groups"}
# The menu: data-az is the place of a command from A to Z.
set rail [lsort -integer -index 0 [lmap {- az rest title} [regexp -all -inline {<a class="cmd" href="[^"]*" data-az="(\d+)"([^>]*)>([^<]*)</a>} \
    [regsub -all {<a class="cmd" href="([^"]*)" title="([^"]*)" data-az="(\d+)"[^>]*>[^<]*</a>} $index {<a class="cmd" href="\1" data-az="\3">\2</a>}]] {list $az $title}]]
if {[llength $rail] != [llength [reference::parse]]} {orderFail "the menu has [llength $rail] commands"}
if {[set d [disorder [lmap r $rail {lindex $r 1}]]] ne ""} {orderFail "the menu from A to Z has $d"}
# The parts of the group Modules of the menu: the pages of the modules.
foreach {- ul} [regexp -all -inline {<p class="part">[^<]*?</p>\s*<ul>(.*?)</ul>} $index] {
    set mods [texts {<a href="\.\./modules/[^"]*"[^>]*>([^<]*)</a>} $ul]
    if {![llength $mods]} continue
    incr lists
    if {[set d [disorder $mods]] ne ""} {orderFail "the modules of the menu have $d"}
}
# The commands of each table of subcommands, and of the pages of modules.
foreach p $pages {
    set html [run::readBinary $p]
    set rel [string range $p [string length $site/] end]
    foreach {- rows} [regexp -all -inline {<table class="ref-subs">(.*?)</table>} $html] {
        incr lists
        if {[set d [disorder [texts {<td><a href="[^"]*"><code>([^<]*)</code>} $rows]]] ne ""} {orderFail "$rel has $d"}
    }
    if {![string match modules/* $rel]} continue
    foreach {- rows} [regexp -all -inline {<table[^>]*?>(.*?)</table>} $html] {
        # A row of a generated table links to the page of its command.
        set subs [texts {<tr>\s*<td[^>]*><a href="[^"]*/reference/[^"/]*/([^"/]+)/">} $rows]
        if {[llength $subs] < 2} continue
        incr lists
        if {[set d [disorder $subs]] ne ""} {orderFail "$rel has $d"}
    }
}
puts "ok: $lists lists of commands are in order, and the list from A to Z has [llength $names] names"

# ---- The pages in a browser ----

set chrome ""
foreach b {chromium chromium-browser google-chrome} {
    set path [auto_execok $b]
    if {$path ne ""} {set chrome [lindex $path 0]; break}
}
if {$chrome eq ""} {
    puts "skip: the page checks need chromium"
    finish 0
}
package require ztcl::browser
namespace import ztcl::browser
browser configure -chromium $chrome -poolsize 4 -poolmax 4 \
    -args {--no-sandbox --blink-settings=preferredColorScheme=1 --use-angle=swiftshader --enable-unsafe-swiftshader}

set base [serve::start $site]/

# The helpers use the page commands, so they are procs of the namespace
# of the test language.
namespace eval ::ztcl::browser::dsl {
    proc must {ok detail} {if {!$ok} {error $detail}}
    # Waits until the JavaScript expression JS is true, for MS ms.
    proc until {js what {ms 10000}} {
        for {set t 0} {$t < $ms} {incr t 100} {
            if {[eval $js] eq "true"} return
            wait 100
        }
        error "no $what in $ms ms"
    }
}

# The state of the page: the lightness of the body background (0 to 255),
# the pictures with a dark source, the count of them that show a light
# picture, and the text of the button.
set stateJs {(() => {
  const [r, g, b] = getComputedStyle(document.body).backgroundColor.match(/\d+/g).map(Number);
  const pics = [...document.querySelectorAll("picture")].filter((p) => p.querySelector('source[srcset*="-dark."]'));
  // A lazy picture has no currentSrc yet: the media of its dark source decides.
  const light = pics.filter((p) => !matchMedia(p.querySelector('source[srcset*="-dark."]').media).matches);
  const button = document.querySelector(".bb-theme");
  return [Math.round(0.3 * r + 0.59 * g + 0.11 * b), pics.length, light.length, button ? button.querySelector(".tt-text").textContent : "none"].join(" ");
})()}

# The contrast of each item in a theme. A color is rgb(), rgba(), or
# color(srgb R G B / A); a background with alpha is laid on the
# background of its parent. It gives "name=ratio" words, or "none" when
# the page has no .prose.
set contrastJs {(() => {
  document.documentElement.setAttribute("data-theme", "THEME");
  const prose = document.querySelector(".prose");
  if (!prose) return "none";
  let t = document.getElementById("contrast-check");
  if (!t) {
    t = document.createElement("table");
    t.id = "contrast-check";
    t.innerHTML = '<thead><tr><th><code>ZTK_RENDERER</code></th><th><a href="#">link</a></th><th><a href="#"><code>linked</code></a></th><th><strong>bold</strong></th><th>plain</th></tr></thead><tbody><tr><td>1</td><td>2</td><td>3</td><td>4</td><td>5</td></tr></tbody>';
    prose.appendChild(t);
  }
  const parse = (c) => {
    let m = c.match(/^rgba?\(([^)]*)\)/);
    if (m) { const v = m[1].split(/[ ,\/]+/).filter(Boolean).map(Number); return [v[0], v[1], v[2], v.length > 3 ? v[3] : 1]; }
    m = c.match(/^color\(srgb ([^)]*)\)/);
    if (m) { const v = m[1].split(/[ \/]+/).filter(Boolean).map(Number); return [v[0] * 255, v[1] * 255, v[2] * 255, v.length > 3 ? v[3] : 1]; }
    return [0, 0, 0, 0];
  };
  const over = (top, under) => top.slice(0, 3).map((x, i) => x * top[3] + under[i] * (1 - top[3])).concat(1);
  const behind = (el) => {
    const layers = [];
    for (let e = el; e; e = e.parentElement) layers.push(parse(getComputedStyle(e).backgroundColor));
    let bg = [255, 255, 255, 1];
    for (const l of layers.reverse()) bg = over(l, bg);
    return bg;
  };
  const lum = (c) => { const [r, g, b] = c.slice(0, 3).map((x) => { x /= 255; return x <= 0.04045 ? x / 12.92 : ((x + 0.055) / 1.055) ** 2.4; }); return 0.2126 * r + 0.7152 * g + 0.0722 * b; };
  const ratio = (a, b) => { const [x, y] = [lum(a), lum(b)].sort((p, q) => q - p); return (x + 0.05) / (y + 0.05); };
  const items = [["code", "th > code"], ["link", "th > a"], ["code-in-a-link", "th > a > code"], ["bold", "th > strong"], ["plain", "th:last-child"]];
  return items.map(([name, sel]) => {
    const el = t.querySelector(sel);
    const bg = behind(el);
    return name + "=" + (Math.round(ratio(over(parse(getComputedStyle(el).color), bg), bg) * 100) / 100);
  }).join(" ");
})()}

# The font of the body, and whether the face Inter is loaded, after the
# fonts are ready. The script of the page sets a global in the end.
set fontsJs {(() => {
  if (window.__fonts === undefined) { window.__fonts = null; document.fonts.ready.then(() => { window.__fonts = getComputedStyle(document.body).fontFamily.split(",")[0].replace(/"/g, "").trim() + "|" + [...document.fonts].some((f) => f.family.replace(/"/g, "") === "Inter" && f.status === "loaded"); }); }
  return window.__fonts;
})()}

# The font of a page comes from its stylesheets, the style blocks of its
# head, and the class of its body, which a few templates make. The key
# of a page is that set, with each stylesheet as its path in the site.
# Chromium checks one page of each key; for each other page the check
# is the key and that each stylesheet is a file of the site. A redirect
# page has no body and no check.
proc fontKey {path html} {
    global site
    set dir [file dirname $path]
    set key {}
    regexp -nocase {<head[^>]*>(.*?)</head>} $html - head
    if {![info exists head]} {set head ""}
    foreach {- href} [regexp -all -inline -nocase {<link[^>]*rel="stylesheet"[^>]*href="([^"?#]*)} $head] {
        if {[string match {http*:*} $href] || [string match //* $href]} {
            lappend key $href
            continue
        }
        set abs [expr {[string index $href 0] eq "/" ? [file join $site [string trimleft $href /]] : [file join $site $dir $href]}]
        set norm [file normalize $abs]
        lappend key [string range $norm [string length [file normalize $site]] end]
    }
    foreach {- css} [regexp -all -inline -nocase {<style[^>]*>(.*?)</style>} $head] {lappend key [string length $css]:[string range $css 0 200]}
    set body ""
    regexp -nocase {<body([^>]*)>} $html - body
    regexp -nocase {class="([^"]*)"} $body - cls
    lappend key body:[expr {[info exists cls] ? $cls : ""}]
    return $key
}
set list {}
set keys [dict create]
set missing {}
set pages 0
foreach p [lsort [find $site *.html]] {
    set html [run::readBinary $p]
    if {[string first {http-equiv="refresh"} $html] >= 0} continue
    # 404.html loads its style and fonts from the deployed site, not
    # from this build.
    if {[file tail $p] eq "404.html"} continue
    incr pages
    set path [string range $p [string length $site/] end]
    set key [fontKey $path $html]
    foreach css $key {
        if {[string index $css 0] eq "/" && ![file isfile $site$css]} {lappend missing "$path: $css"}
    }
    if {![dict exists $keys $key]} {
        dict set keys $key $path
        lappend list $path
    }
}
puts "fonts: [llength $list] pages in Chromium for $pages pages"
if {[llength $missing]} {
    puts "FAIL a page links a stylesheet that is not in the site: [join [lrange $missing 0 9] {; }]"
    finish 1
}

set summary [browser suite -exit 0 {
    # The forced theme Dark on a light system gives a dark page and the
    # dark pictures. The button then goes to Auto, and the page is light.
    page $base -size 1280x800 {
        test "theme: Dark gives a dark page, Auto a light page" -timeout 60000 {
            expect title *
            eval {localStorage.setItem("beetlebug-theme", "dark")}
            goto $base
            until {document.readyState === "complete" && !!document.querySelector(".bb-theme")} "button of the theme"
            wait 1500
            lassign [eval $stateJs] bg pics light button
            must [expr {$bg <= 80}] "the background is light ($bg)"
            must [expr {$light == 0}] "$light of $pics pictures show the light picture"
            must [expr {$button eq "Dark"}] "the button says $button"
            eval {document.querySelector(".bb-theme").click()}
            wait 1500
            lassign [eval $stateJs] bg pics light button
            must [expr {$bg >= 160}] "the background is dark on a light system ($bg)"
            must [expr {!$pics || $light == $pics}] "[expr {$pics - $light}] of $pics pictures show the dark picture"
            must [expr {[eval {localStorage.getItem("beetlebug-theme")}] in {null {}}}] "the choice stays in localStorage"
        }
    }
    # The contrast of a code word, a link, and bold text in the head of a
    # table, in the theme light and the theme dark, on a page with the
    # layout of the docs.
    page ${base}quickstart/ -size 1280x800 {
        foreach theme {light dark} {
            test "contrast $theme: the text of a table head is 4.5 to 1 or more" -timeout 30000 {
                until {document.readyState === "complete"} "the page"
                set got [eval [string map [list THEME $theme] $contrastJs]]
                must [expr {$got ne "none"}] "the page has no .prose"
                set low {}
                foreach w $got {
                    lassign [split $w =] name r
                    if {$r < 4.5} {lappend low "$name is $r to 1"}
                }
                must [expr {![llength $low]}] [join $low ", "]
            }
        }
    }
    # The fonts: each page uses Inter, and no request to the site fails.
    set ::serve::failed {}
    for {set i 0} {$i < [llength $list]} {incr i 8} {
        set scripts {}
        foreach path [lrange $list $i [expr {$i + 7}]] {
            lappend scripts [list test "fonts $path" -timeout 30000 [list page $base$path -size 1280x800 {
                set r ""
                for {set t 0} {$t < 100 && $r in {"" null}} {incr t} {
                    set r [eval $fontsJs]
                    if {$r in {"" null}} {wait 100}
                }
                lassign [split $r |] font inter
                must [expr {$font eq "Inter"}] "body font $font"
                must [expr {$inter eq "true"}] "Inter not loaded"
            }]]
        }
        parallel [join $scripts \n]
    }
    test "no request to the site fails" {
        set bad {}
        foreach f $::serve::failed {
            if {![string match "404 /ztk/*" $f]} {lappend bad $f}
        }
        must [expr {![llength $bad]}] "failed requests: [join [lsort -unique $bad] {; }]"
    }
}]
finish [expr {[dict get $summary fail] > 0}]
