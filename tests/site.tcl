# SPDX-License-Identifier: BSD-2-Clause
#
# Checks the built docs site for text that leaked from the Markdown: a
# comment line such as `<!-- run -->` that shows as text on a page has
# the escaped form `&lt;!--` in the HTML. The check reads each page
# except llms-full.txt, which has the Markdown on purpose.
#
# Then it checks the color theme in a headless browser (tests/theme.mjs),
# the contrast of the text of a table head (tests/contrast.mjs),
# and the fonts of each page (tests/pages.mjs): each page uses Inter as
# the font of the body, and no request to the site fails.
#
# Use: zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tests/site.tcl [site folder]
#      (default: build the site into a temp folder)
# Exit status: 0 pass, 1 fail.

source [file join [file dirname [file normalize [info script]]] .. tools lib run.tcl]
set root [file dirname [file dirname [file normalize [info script]]]]
set site [lindex $argv 0]
set own 0
if {$site eq ""} {
    set site [run::tmpdir ztcl-site]
    set own 1
}
set work ""
set server ""
proc finish {code} {
    global site own work server
    if {$server ne ""} {catch {exec kill $server}}
    if {$work ne ""} {
        # The browser can still write its profile when the first delete runs.
        if {[catch {file delete -force $work}]} {
            exec sleep 1
            catch {file delete -force $work}
        }
    }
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
    set rc [run::inherit $root/zig-out/bin/ztcl --allow file,channels,exec --tclsh $root/tools/site.tcl $site]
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

# The color theme (tests/theme.mjs): the forced theme Dark on a light
# system gives a dark page and the dark pictures. It needs node and a
# headless Chromium, and is skipped without them.
set browser ""
foreach b {chromium chromium-browser google-chrome} {
    if {[auto_execok $b] ne ""} {set browser $b; break}
}
if {$browser eq "" || [auto_execok node] eq ""} {
    puts "skip: the theme check needs node and chromium"
    finish 0
}
set work [run::tmpdir ztcl-site-work]
set port [exec python3 -c {import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])}]
set server [lindex [exec python3 -m http.server $port --bind 127.0.0.1 --directory $site >/dev/null 2>/dev/null &] 0]
exec sleep 1
set base http://127.0.0.1:$port/
set rc [run::inherit timeout 90 node $root/tests/theme.mjs $browser $work/profile $base]
if {$rc != 0} {finish $rc}
# The contrast of a code word, a link, and bold text in the head of a
# table (tests/contrast.mjs), in the theme light and the theme dark, on a
# page with the layout of the docs.
set rc [run::inherit timeout 90 node $root/tests/contrast.mjs $browser $work/profile-contrast ${base}quickstart/]
if {$rc != 0} {finish $rc}
# The fonts: each page uses Inter, and no request to the site fails. A
# redirect page has no body.
set list {}
foreach p [lsort [find $site *.html]] {
    if {[string first {http-equiv="refresh"} [run::readBinary $p]] < 0} {
        lappend list [string range $p [string length $site/] end]
    }
}
lassign [run::go timeout 3000 node $root/tests/pages.mjs $browser $work/profile-fonts $base fonts {*}$list] rc text
if {$rc != 0} {
    foreach l [split $text \n] {
        if {![string match ok* $l]} {puts $l}
    }
    finish 1
}
set n 0
foreach l [split $text \n] {
    if {[string match ok* $l]} {incr n}
}
puts "ok: $n pages use Inter and have no failed request"
finish 0
