# SPDX-License-Identifier: BSD-2-Clause
#
# Runs the live examples of pages of the built site in a headless
# Chromium, through the test hook of docs/site/live.js (`?snippettest`):
# each example runs in the page, and each one must end with no error.
# An example of ztcl::typeset or ztcl::pdf must also show the files
# that it writes: each SVG image inline and each PDF in a viewer.
#
#   zig build wasm wasm-threads wasm-shell wasm-host
#   python3 tools/build-docs.py site
#   ztcl --allow file,channels,socket,package,clock,event,exec --tclsh tools/docs/docs-live.tcl site /usr/bin/chromium typesetting modules/typeset pdf
#
# With no page, it runs each page of the site that has a live example.
# The package ztcl::cdp drives the browser. A small server in this file
# gives the site.

package require ztcl::cdp
source [file join [file dirname [info script]] .. dev shot.tcl]

lassign $argv siteArg browserArg
set pages [lrange $argv 2 end]
set site [file normalize [expr {$siteArg ne "" ? $siteArg : "site"}]]
set browser [expr {$browserArg ne "" ? $browserArg : [expr {[info exists ::env(CHROME)] ? $::env(CHROME) : "/usr/bin/chromium"}]}]
if {![llength $pages]} {
    proc walk {dir rel} {
        global pages
        foreach f [lsort [glob -nocomplain -directory $dir -types f *]] {
            if {[file tail $f] ne "index.html" || $rel eq ""} continue
            set h [open $f]
            set text [read $h]
            close $h
            if {[string first {class="live-demo"} $text] >= 0} {lappend pages [string trimright $rel /]}
        }
        foreach d [lsort [glob -nocomplain -directory $dir -types d *]] {walk $d $rel[file tail $d]/}
    }
    walk $site ""
    set pages [lsort $pages]
}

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

set base [serve [list srvUnder $site]]
set failed 0
set b ""
set p ""

proc done {code} {
    global b
    if {$b ne ""} {catch {ztcl::cdp close $b}}
    exit $code
}
proc evalJS {expr} {
    global p
    if {[catch {ztcl::cdp eval $p $expr} v o]} {
        if {[dict get $o -errorcode] ne {ZTCL CDP EXCEPTION}} {return -options $o $v}
        return "exception: [lindex [split $v \n] 0]"
    }
    return $v
}
proc pause {ms} {ztcl::cdp sleep $ms}
proc check {name ok {detail ""}} {
    global failed
    if {!$ok} {incr failed}
    puts "[expr {$ok ? "ok" : "FAIL"}] $name[expr {$ok ? "" : ": $detail"}]"
}
# The exceptions of the page since the last call.
proc pageErrors {} {
    global p
    set out {}
    foreach e [ztcl::cdp events $p Runtime.exceptionThrown] {
        set d [dict get [lindex $e 1] exceptionDetails]
        lappend out [expr {[dict exists $d exception description] ? [dict get $d exception description] : [dict get $d text]}]
    }
    return $out
}
proc jget {json args} {ztcl::json get -null {} $json {*}$args}

after 600000 {puts "FAIL: timeout"; done 1}
set b [ztcl::cdp launch -args --no-sandbox -chrome $browser]
set p [ztcl::cdp page $b]

foreach page $pages {
    pageErrors
    ztcl::cdp call $p Page.navigate [ztcl::json object url [ztcl::json encode -schema string "$base/$page/?snippettest"]]
    # A page with no live example does not load live.js.
    set count ""
    for {set t 0} {$t < 10000 && $count eq ""} {incr t 100} {
        pause 100
        set count [evalJS {document.readyState === "complete" ? document.querySelectorAll("figure.live-demo").length : null}]
    }
    if {$count eq "" || $count == 0} {
        check "$page: the page has live examples" 0 none
        continue
    }
    set result ""
    for {set t 0} {$t < 120000 && $result eq ""} {incr t 100} {
        pause 100
        set result [evalJS {document.getElementById("result")?.textContent ?? null}]
    }
    if {$result eq ""} {
        check "$page: the examples end" 0 "no #result"
        continue
    }
    foreach line [jget $result live] {
        # id:state:ok:output[:files=...]
        lassign [split $line :] id state ok
        check "$page $id" [expr {$state eq "1" && $ok eq "true"}] $line
    }
    check "$page: an edit runs" [expr {[jget $result checks edit] eq "42"}] [jget $result checks edit]
    check "$page: the compute limit stops a loop" [expr {[jget $result checks limit] eq "yes"}] [jget $result checks limit]
    # The files of the examples that wrote them, as the reader sees them.
    set shown [evalJS {JSON.stringify([...document.querySelectorAll("figure.live-demo[data-wasm]")].map((f) => JSON.stringify({
    id: f.id, files: f.dataset.outFiles || "", svg: f.querySelectorAll(".ld-svg svg text").length,
    script: f.querySelectorAll(".ld-svg script").length, pdf: f.querySelectorAll(".ld-file iframe").length,
    links: [...f.querySelectorAll(".ld-file a[download]")].map((a) => a.download).join(" ") })))}]
    foreach item [jget $shown] {
        set files [jget $item files]
        if {$files eq ""} continue
        set svgs 0
        set pdfs 0
        foreach n [split $files " "] {
            if {[string match *.svg $n]} {incr svgs}
            if {[string match *.pdf $n]} {incr pdfs}
        }
        set id [jget $item id]
        if {$svgs} {check "$page $id: $svgs SVG image(s) inline" [expr {[jget $item svg] > 0 && [jget $item script] == 0}] $item}
        if {$pdfs} {check "$page $id: $pdfs PDF(s) with a viewer and a download" [expr {[jget $item pdf] == $pdfs && [llength [jget $item links]] == $pdfs}] $item}
    }
    # A PDF of a page is a real PDF: its first bytes, through its blob URL.
    set head [evalJS {(async () => { const a = document.querySelector(".ld-file a[download]"); if (!a) return ""; const b = await (await fetch(a.href)).arrayBuffer(); return new TextDecoder().decode(new Uint8Array(b).slice(0, 8)) + " " + b.byteLength; })()}]
    if {$head ne ""} {check "$page: the PDF of the blob URL" [string match %PDF-* $head] $head}
    set errs [pageErrors]
    check "$page: no page errors" [expr {![llength $errs]}] [join $errs "; "]
    devShot $p $page
}
done [expr {$failed ? 1 : 0}]
