# SPDX-License-Identifier: BSD-2-Clause
#
# The package ztcl::cdp 1.0: a client of the Chrome DevTools Protocol on
# ztcl::websocket, for tests that drive a headless Chrome or Chromium.
# src/tcllib.zig has this file.
#
# launch starts the browser with --remote-debugging-port=0 and a new
# profile folder, reads the port and the path of the browser target from
# the file DevToolsActivePort of the profile, and connects. A browser is
# a token, the name of an array in the namespace. page makes a target
# and attaches to it with flatten, so each page is a session id on the
# one connection.
#
# Each command has an id. The -onmessage script of the connection puts
# each result in the array of the browser by its id, and each event in
# the queue of its session. call waits in the event loop (vwait) for its
# id, and wait takes the first event of a name from the queue. A result
# and the params of an event are dicts, as ztcl::json get gives them,
# with null as the empty string.

package require ztcl::websocket
package require ztcl::json

namespace eval ::ztcl::cdp {
    variable count 0
    namespace export launch page call eval navigate wait events screenshot close
    namespace ensemble create -subcommands {launch page call eval navigate wait events screenshot close}
}

# A new empty folder: file tempdir is in Tcl 9 only.
proc ::ztcl::cdp::TempDir {} {
    if {![catch {file tempdir ztcl-cdp} dir]} {return $dir}
    set fd [file tempfile path ztcl-cdp]
    ::close $fd
    file delete $path
    file mkdir $path
    return $path
}

# ztcl::cdp launch ?-chrome PATH? ?-args LIST? ?-timeout MS?
# Gives a browser token. -chrome is the program (the default is the
# first of chromium, chromium-browser, google-chrome, and chrome on the
# PATH).
proc ::ztcl::cdp::launch {args} {
    variable count
    set o [dict create -chrome {} -args {} -timeout 20000]
    if {[llength $args] & 1} {return -code error -errorcode {ZTCL CDP OPTION} "missing value for option \"[lindex $args end]\""}
    foreach {k v} $args {
        if {![dict exists $o $k]} {return -code error -errorcode {ZTCL CDP OPTION} "bad option \"$k\": must be -chrome, -args, or -timeout"}
        dict set o $k $v
    }
    set chrome [dict get $o -chrome]
    if {$chrome eq ""} {
        foreach name {chromium chromium-browser google-chrome chrome} {
            set chrome [auto_execok $name]
            if {$chrome ne ""} break
        }
        if {$chrome eq ""} {return -code error -errorcode {ZTCL CDP CHROME} "no Chrome or Chromium on the PATH: give -chrome"}
    }
    set profile [TempDir]
    if {[catch {
        exec {*}$chrome --headless=new --remote-debugging-port=0 --user-data-dir=$profile \
            --no-first-run --no-default-browser-check --disable-gpu {*}[dict get $o -args] about:blank \
            2>@1 >[expr {$::tcl_platform(platform) eq "windows" ? "NUL" : "/dev/null"}] &
    } pid]} {
        catch {file delete -force $profile}
        return -code error -errorcode {ZTCL CDP LAUNCH} "cannot start \"$chrome\": $pid"
    }
    set f [file join $profile DevToolsActivePort]
    set end [expr {[clock milliseconds] + [dict get $o -timeout]}]
    set port ""
    while {[clock milliseconds] < $end} {
        if {[file exists $f] && ![catch {
            set h [open $f]
            set port [gets $h]
            set path [gets $h]
            ::close $h
        }] && $port ne "" && $path ne ""} break
        set port ""
        after 50
    }
    if {$port eq ""} {
        catch {if {$::tcl_platform(platform) eq "windows"} {exec taskkill /F /T /PID $pid} else {exec kill $pid}}
        catch {file delete -force $profile}
        return -code error -errorcode {ZTCL CDP TIMEOUT} "the browser gave no debug port in [dict get $o -timeout] ms"
    }
    set tok ::ztcl::cdp::browser[incr count]
    upvar #0 $tok b
    array set b [list pid $pid profile $profile next 0 timeout [dict get $o -timeout]]
    set b(ws) [ztcl::websocket connect ws://127.0.0.1:$port$path -onmessage [list ::ztcl::cdp::Message $tok]]
    return $tok
}

proc ::ztcl::cdp::Message {tok ws type data} {
    upvar #0 $tok b
    if {![info exists b(ws)]} return
    if {$type eq "close"} {
        set b(closed) $data
        set b(wake) closed
        return
    }
    if {[ztcl::json exists $data id]} {
        set b(r,[ztcl::json get $data id]) $data
        set b(wake) result
        return
    }
    set session ""
    if {[ztcl::json exists $data sessionId]} {set session [ztcl::json get $data sessionId]}
    set params {}
    if {[ztcl::json exists $data params]} {set params [ztcl::json get -null {} $data params]}
    lappend b(e,$session) [list [ztcl::json get $data method] $params]
    set b(wake) event
}

# The browser token of a page token, and the session id.
proc ::ztcl::cdp::Split {target} {
    set parts [split $target /]
    set t [lindex $parts 0]
    if {[llength $parts] > 2 || ![string match ::ztcl::cdp::browser* $t] || ![info exists ${t}(ws)]} {
        return -code error -errorcode {ZTCL CDP TOKEN} "no browser or page \"$target\""
    }
    return [list [lindex $parts 0] [lindex $parts 1]]
}

# Waits in the event loop until b(wake) changes or the time ends.
proc ::ztcl::cdp::Wait {tok end what} {
    upvar #0 $tok b
    set left [expr {$end - [clock milliseconds]}]
    if {$left <= 0} {return -code error -errorcode {ZTCL CDP TIMEOUT} "no $what in $b(timeout) ms"}
    if {[info exists b(closed)]} {return -code error -errorcode {ZTCL CDP CLOSED} "the browser closed the connection: $b(closed)"}
    set b(wake) 0
    set id [after $left [list set ${tok}(wake) timeout]]
    vwait ${tok}(wake)
    after cancel $id
}

# ztcl::cdp call TARGET METHOD ?PARAMS?
# TARGET is a browser or a page. PARAMS is JSON text of an object.
# Gives the result as a dict. An error of the protocol is a Tcl error
# with the code ZTCL CDP ERROR.
proc ::ztcl::cdp::call {target method {params {{}}}} {
    lassign [Split $target] tok session
    upvar #0 $tok b
    set id [incr b(next)]
    set msg [list id $id method [ztcl::json encode -schema string $method] params $params]
    if {$session ne ""} {lappend msg sessionId [ztcl::json encode -schema string $session]}
    ztcl::websocket send $b(ws) [ztcl::json object {*}$msg]
    set end [expr {[clock milliseconds] + $b(timeout)}]
    while {![info exists b(r,$id)]} {Wait $tok $end "answer to $method"}
    set r $b(r,$id)
    unset b(r,$id)
    if {[ztcl::json exists $r error]} {
        return -code error -errorcode {ZTCL CDP ERROR} "$method: [ztcl::json get $r error message]"
    }
    if {![ztcl::json exists $r result]} {return {}}
    return [ztcl::json get -null {} $r result]
}

# ztcl::cdp page BROWSER ?URL?
# Makes a page, attaches to it, and turns on the Page and Runtime
# events. Gives a page token.
proc ::ztcl::cdp::page {tok {url about:blank}} {
    set t [call $tok Target.createTarget [ztcl::json object url [ztcl::json encode -schema string $url]]]
    set s [call $tok Target.attachToTarget [ztcl::json object targetId [ztcl::json encode -schema string [dict get $t targetId]] flatten true]]
    set page $tok/[dict get $s sessionId]
    call $page Page.enable
    call $page Runtime.enable
    return $page
}

# ztcl::cdp wait TARGET EVENT ?-timeout MS?
# Takes the first event of the name EVENT from the queue of TARGET, and
# waits for it if it has not come. Gives its params as a dict.
proc ::ztcl::cdp::wait {target event args} {
    lassign [Split $target] tok session
    upvar #0 $tok b
    set ms $b(timeout)
    if {[llength $args] == 2 && [lindex $args 0] eq "-timeout"} {set ms [lindex $args 1]}
    set end [expr {[clock milliseconds] + $ms}]
    while 1 {
        if {[info exists b(e,$session)]} {
            set i 0
            foreach e $b(e,$session) {
                if {[lindex $e 0] eq $event} {
                    set b(e,$session) [lreplace $b(e,$session) $i $i]
                    return [lindex $e 1]
                }
                incr i
            }
        }
        Wait $tok $end "event $event"
    }
}

# ztcl::cdp events TARGET ?PATTERN?
# Takes each event of the queue whose name matches PATTERN (glob, the
# default is *), and gives a list of {NAME PARAMS}.
proc ::ztcl::cdp::events {target {pattern *}} {
    lassign [Split $target] tok session
    upvar #0 $tok b
    update
    set out {}
    set keep {}
    if {[info exists b(e,$session)]} {
        foreach e $b(e,$session) {
            if {[string match $pattern [lindex $e 0]]} {lappend out $e} else {lappend keep $e}
        }
        set b(e,$session) $keep
    }
    return $out
}

# ztcl::cdp navigate PAGE URL
# Goes to URL and waits for the load event of the page.
proc ::ztcl::cdp::navigate {page url} {
    events $page Page.loadEventFired
    set r [call $page Page.navigate [ztcl::json object url [ztcl::json encode -schema string $url]]]
    if {[dict exists $r errorText] && [dict get $r errorText] ne ""} {
        return -code error -errorcode {ZTCL CDP NAVIGATE} "$url: [dict get $r errorText]"
    }
    wait $page Page.loadEventFired
    return
}

# ztcl::cdp eval PAGE EXPRESSION
# Evaluates JavaScript in the page, waits for a promise, and gives the
# value. An exception in the page is a Tcl error with the code
# ZTCL CDP EXCEPTION.
proc ::ztcl::cdp::eval {page expr} {
    set r [call $page Runtime.evaluate [ztcl::json object \
        expression [ztcl::json encode -schema string $expr] awaitPromise true returnByValue true]]
    if {[dict exists $r exceptionDetails]} {
        set d [dict get $r exceptionDetails]
        set text [dict get $d text]
        if {[dict exists $d exception description]} {set text [dict get $d exception description]}
        return -code error -errorcode {ZTCL CDP EXCEPTION} $text
    }
    if {[dict exists $r result value]} {return [dict get $r result value]}
    return {}
}

# ztcl::cdp screenshot PAGE FILE
# Writes a PNG of the page to FILE.
proc ::ztcl::cdp::screenshot {page file} {
    set r [call $page Page.captureScreenshot {{"format":"png"}}]
    set h [open $file wb]
    puts -nonewline $h [binary decode base64 [dict get $r data]]
    ::close $h
    return
}

# ztcl::cdp close BROWSER
# Closes the browser, waits for the end of its connection, ends the
# process if it is still there, and deletes the profile.
proc ::ztcl::cdp::close {tok} {
    upvar #0 $tok b
    if {![info exists b(ws)]} {return -code error -errorcode {ZTCL CDP TOKEN} "no browser \"$tok\""}
    catch {call $tok Browser.close}
    set end [expr {[clock milliseconds] + 5000}]
    while {![info exists b(closed)] && [clock milliseconds] < $end} {catch {Wait $tok $end "close"}}
    catch {ztcl::websocket close $b(ws)}
    if {![info exists b(closed)]} {
        if {$::tcl_platform(platform) eq "windows"} {
            catch {exec taskkill /F /T /PID $b(pid)}
        } else {
            catch {exec kill $b(pid)}
        }
    }
    # The browser can still write to the profile as it ends, so delete
    # the folder until it stays away.
    for {set i 0} {$i < 20} {incr i} {
        catch {file delete -force $b(profile)}
        after 100
        if {![file exists $b(profile)]} break
    }
    unset b
    return
}

package provide ztcl::cdp 1.0
