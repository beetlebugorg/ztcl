# A test of ztcl::browser with a headless Chrome or Chromium. The script
# serves its own pages on the loopback address. It prints one line for
# each step and "done" at the end. The check browser of
# tools/dev/checks/core.tcl runs it. Run it with
#   ztcl --allow file,channels,socket,package,clock,event,exec --tclsh tests/browser-smoke.tcl DIR ?CHROME?
# DIR is a folder for the screenshots. CHROME is the browser.
package require ztcl::browser
lassign $argv dir chrome

# The pages. /slow answers after 500 ms.
set pages(/) {<!doctype html><title>Home</title>
<p id=banner>Welcome</p>
<button onclick="document.getElementById('status').textContent='Saved';console.log('saved');document.getElementById('banner').remove()">Save</button>
<p id=status>Not saved</p>
<input id=name placeholder="Your name" onkeydown="if(event.key==='Enter')document.title='Hello '+this.value">
<div id=late style="display:none">Ready</div>
<a href="/next">Next</a>
<script>setTimeout(function(){document.getElementById('late').style.display='block'},300)</script>}
set pages(/next) {<!doctype html><title>Next page</title><p>Second</p>}
set pages(/store) {<!doctype html><title>Store</title><p>Store</p>}
set pages(/slow) {<!doctype html><title>Slow</title><p>Slow</p>}

proc serve {chan addr port} {
    fconfigure $chan -translation crlf -blocking 0
    fileevent $chan readable [list request $chan]
}
proc request {chan} {
    if {[gets $chan line] < 0} {
        if {[eof $chan]} {close $chan}
        return
    }
    if {[regexp {^GET (\S+)} $line - path]} {set ::path($chan) $path}
    if {$line ne ""} return
    fileevent $chan readable {}
    set path [expr {[info exists ::path($chan)] ? $::path($chan) : "/"}]
    unset -nocomplain ::path($chan)
    set ms [expr {$path eq "/slow" ? 500 : 0}]
    after $ms [list answer $chan $path]
}
proc answer {chan path} {
    if {[info exists ::pages($path)]} {
        set body [encoding convertto utf-8 $::pages($path)]
        set status "200 OK"
    } else {
        set body "no page"
        set status "404 Not Found"
    }
    puts $chan "HTTP/1.1 $status\nContent-Type: text/html; charset=utf-8\nContent-Length: [string length $body]\nConnection: close\n"
    fconfigure $chan -translation binary
    puts -nonewline $chan $body
    close $chan
}
set srv [socket -server serve -myaddr 127.0.0.1 0]
set base http://127.0.0.1:[lindex [fconfigure $srv -sockname] 2]

ztcl::browser configure -shotdir $dir
if {$chrome ne ""} {ztcl::browser configure -chromium $chrome}
# A failed step stops the pool, so that no browser stays.
try {
    puts "pool [ztcl::browser pool start -size 3]"

    # The page commands.
    set p [ztcl::browser open $base/]
    puts "title [ztcl::browser expect $p title Home]"
    ztcl::browser click $p Save
    puts "text [ztcl::browser text $p #status]"
    puts "in [ztcl::browser expect $p text Sav* -in #status]"
    puts "in-text [ztcl::browser expect $p text {^Saved$} -in {p#status} -regexp]"
    set code [catch {ztcl::browser expect $p text Welcome -in #status -timeout 200} m]
    puts "in-miss $code [string match {expect text "Welcome" in "#status": no match*} $m]"
    puts "in-kind [catch {ztcl::browser expect $p title Home -in #status} m] $m"
    ztcl::browser expect $p gone #banner
    puts "console [ztcl::browser expect $p console sav*]"
    ztcl::browser type $p "Your name" Ann
    ztcl::browser key $p Enter
    puts "key [ztcl::browser expect $p title {^Hello (\w+)$} -regexp]"
    ztcl::browser expect $p visible Ready
    puts "eval [ztcl::browser eval $p {Promise.resolve(6*7)}]"
    set png [file join $dir page.png]
    ztcl::browser shot $p $png
    set part [file join $dir part.png]
    ztcl::browser shot $p $part Save
    puts "shot [expr {[file size $png] > [file size $part] && [file size $part] > 100}]"
    set code [catch {ztcl::browser expect $p text Nope -timeout 300} m o]
    set shot [lindex [dict get $o -errorcode] 3]
    puts "fail $code [lrange [dict get $o -errorcode] 0 2] [regexp {url: http://127.0.0.1:\d+/\nnear: Save Saved} $m] [file exists $shot]"
    ztcl::browser click $p Next
    puts "url [regexp {/next$} [ztcl::browser expect $p url */next]]"
    ztcl::browser close $p

    # Six opens on a pool of three: three starts, and no storage goes from
    # one page to the next.
    set seen {}
    for {set i 0} {$i < 6} {incr i} {
        set p [ztcl::browser open $base/store]
        lappend seen [ztcl::browser eval $p {(localStorage.getItem('k') || '') + (document.cookie || '')}]
        ztcl::browser eval $p {localStorage.setItem('k','v'); document.cookie='c=1'; 1}
        ztcl::browser close $p
    }
    set st [ztcl::browser pool stats]
    puts "reuse [dict get $st starts] [dict get $st reuses] [llength [lsearch -all -not $seen {}]]"

    # A killed instance is replaced.
    set before [dict get [ztcl::browser pool stats] starts]
    set pid [dict get [lindex [ztcl::browser pool list] 0] pid]
    exec kill -9 $pid
    ztcl::browser wait 300
    set p [ztcl::browser open $base/next]
    ztcl::browser expect $p title Next
    ztcl::browser close $p
    ztcl::browser pool start -size 3
    set st [ztcl::browser pool stats]
    puts "replace [expr {[dict get $st starts] - $before}] [dict get $st size] [lsearch [lmap d [ztcl::browser pool list] {dict get $d pid}] $pid]"

    # Three pages at once take about the time of one.
    proc slow {} {
        set p [ztcl::browser open $::base/slow]
        set t [ztcl::browser expect $p title Slow]
        ztcl::browser close $p
        return $t
    }
    set t0 [clock milliseconds]
    ztcl::browser parallel {slow}
    set one [expr {[clock milliseconds] - $t0}]
    set t0 [clock milliseconds]
    set r [ztcl::browser parallel {slow} {slow} {slow}]
    set three [expr {[clock milliseconds] - $t0}]
    puts "parallel $r [expr {$three < 2 * $one}]"
    if {$three >= 2 * $one} {puts "times $one $three"}

    # An extra instance above the pool size stops when it is idle.
    ztcl::browser configure -poolsize 1 -idletimeout 200
    ztcl::browser wait 400
    puts "idle [dict get [ztcl::browser pool stats] size]"

    ztcl::browser pool stop
    puts "stop [dict get [ztcl::browser pool stats] size]"
} finally {
    ztcl::browser pool stop
}
close $srv
puts done
