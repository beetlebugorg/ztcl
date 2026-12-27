# Copyright (c) 2026 Jeremy Collins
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
    namespace export launch page call eval navigate wait events screenshot close key mouse viewport sleep waitfor
    namespace ensemble create -subcommands {launch page call eval navigate wait events screenshot close key mouse viewport sleep waitfor}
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

# A shell that starts the browser and watches ztcl. It prints the pid of
# the browser, then reads its input to the end. ztcl holds the other end
# of that pipe, and the OS closes it when ztcl ends in any way: exit, an
# error, a signal, or SIGKILL. At the end of the input, the shell ends
# the browser and deletes the profile ($1), so no browser outlives ztcl
# (#2456). It ignores the signals of a terminal after the start, so that
# it can still clean up when a Ctrl-C or a hangup ends ztcl.
#
# A second shell is the parent of the browser. The errors of the browser
# go to ztcl-cdp.err of the profile, and the file ztcl-cdp.end is there
# when the browser ended, so launch needs no wait for the full time.
set ::ztcl::cdp::watcher {
p=$1; shift
command -v "$1" >/dev/null 2>&1 || exit 127
c=$(
    (
        "$@" </dev/null >/dev/null 2>"$p/ztcl-cdp.err" &
        echo $!
        exec </dev/null >/dev/null 2>&1
        trap '' HUP INT TERM
        wait $!
        : >"$p/ztcl-cdp.end"
    ) &
)
echo $c
trap '' HUP INT TERM
cat >/dev/null
kill $c 2>/dev/null
i=0
while kill -0 $c 2>/dev/null && [ $i -lt 50 ]; do sleep 0.1; i=$((i+1)); done
kill -9 $c 2>/dev/null
# The second shell can write its file at this moment.
rm -rf "$p" 2>/dev/null || { sleep 0.2; rm -rf "$p"; }
}

# ::ztcl::cdp::Start CHROME ARGS PROFILE
# Starts the browser and gives {pid watch}. watch is the pipe to the
# watcher shell, or empty on Windows, where only close ends the browser.
# The watcher runs with & and not as an open pipeline: the ztcl program
# keeps a pipeline of & when the interp ends, and kills the others, which
# would kill the watcher before it deletes the profile.
proc ::ztcl::cdp::Start {chrome extra profile} {
    variable watcher
    set argv [list {*}$chrome --headless=new --remote-debugging-port=0 --user-data-dir=$profile \
        --no-first-run --no-default-browser-check --disable-gpu {*}$extra about:blank]
    if {$::tcl_platform(platform) eq "windows"} {
        return [list [exec {*}$argv >NUL 2>@1 &] {}]
    }
    lassign [chan pipe] in w
    lassign [chan pipe] r out
    try {
        exec /bin/sh -c $watcher ztcl-cdp $profile {*}$argv <@ $in >@ $out 2>/dev/null &
    } finally {
        ::close $in
        ::close $out
    }
    set n [gets $r pid]
    ::close $r
    if {$n < 0 || ![string is integer -strict $pid]} {
        catch {::close $w}
        return -code error "couldn't execute \"[lindex $chrome 0]\": no such file or directory"
    }
    return [list $pid $w]
}

# ::ztcl::cdp::Reason PROFILE
# The first line that the browser wrote to its standard error, or empty.
proc ::ztcl::cdp::Reason {profile} {
    set text ""
    catch {
        set h [open [file join $profile ztcl-cdp.err]]
        set text [read $h 4000]
        ::close $h
    }
    foreach line [split $text \n] {
        if {[string trim $line] ne ""} {return [string range [string trim $line] 0 299]}
    }
}

# ::ztcl::cdp::Stop PID WATCH
# Ends the browser. With a watcher, the close of its pipe makes it end
# the browser and delete the profile; close then deletes the profile
# until it stays away.
proc ::ztcl::cdp::Stop {pid watch} {
    if {$watch ne ""} {
        catch {::close $watch}
    } elseif {[string is integer -strict $pid] && $pid > 0} {
        # A pid of 0 or less names a process group, not the browser.
        if {$::tcl_platform(platform) eq "windows"} {
            catch {exec taskkill /F /T /PID $pid}
        } else {
            catch {exec kill $pid}
        }
    }
}

# ztcl::cdp launch ?-chrome PATH? ?-args LIST? ?-timeout MS?
# Gives a browser token. -chrome is the program (the default is the
# first of chromium, chromium-browser, google-chrome, and chrome on the
# PATH).
proc ::ztcl::cdp::launch {args} {
    variable count
    set o [dict create -chrome {} -args {} -timeout 60000]
    if {[llength $args] & 1} {return -code error -errorcode {ZTCL CDP OPTION} "missing value for option \"[lindex $args end]\""}
    foreach {k v} $args {
        if {![dict exists $o $k]} {return -code error -errorcode {ZTCL CDP OPTION} "bad option \"$k\": must be -chrome, -args, or -timeout"}
        dict set o $k $v
    }
    # -chrome is one path, which can have a space (#2387); auto_execok
    # gives a command as a list.
    set chrome [dict get $o -chrome]
    if {$chrome ne ""} {
        set chrome [list $chrome]
    } else {
        foreach name {chromium chromium-browser google-chrome chrome} {
            set chrome [auto_execok $name]
            if {$chrome ne ""} break
        }
        if {$chrome eq ""} {return -code error -errorcode {ZTCL CDP CHROME} "no Chrome or Chromium on the PATH: give -chrome"}
    }
    set profile [TempDir]
    if {[catch {Start $chrome [dict get $o -args] $profile} r]} {
        catch {file delete -force $profile}
        return -code error -errorcode {ZTCL CDP LAUNCH} "cannot start \"[join $chrome]\": $r"
    }
    lassign $r pid watch
    set f [file join $profile DevToolsActivePort]
    set end [expr {[clock milliseconds] + [dict get $o -timeout]}]
    set port ""
    set ended [file join $profile ztcl-cdp.end]
    set gone 0
    while {[clock milliseconds] < $end} {
        if {[file exists $f] && ![catch {
            set h [open $f]
            set port [gets $h]
            set path [gets $h]
            ::close $h
        }] && $port ne "" && $path ne ""} break
        set port ""
        # A script can start the browser and end before it, so the port has
        # 2 seconds more.
        if {!$gone && [file exists $ended]} {
            set gone 1
            set end [expr {min($end, [clock milliseconds] + 2000)}]
        }
        after 50
    }
    if {$port eq ""} {
        set why [Reason $profile]
        Stop $pid $watch
        catch {file delete -force $profile}
        if {$gone} {
            return -code error -errorcode {ZTCL CDP LAUNCH} "the browser ended with no debug port[expr {$why eq "" ? "" : ": $why"}]"
        }
        return -code error -errorcode {ZTCL CDP TIMEOUT} "the browser gave no debug port in [dict get $o -timeout] ms"
    }
    set tok ::ztcl::cdp::browser[incr count]
    upvar #0 $tok b
    array set b [list pid $pid watch $watch profile $profile next 0 timeout [dict get $o -timeout]]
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
    update
    Take $target $pattern
}

# ::ztcl::cdp::Take TARGET ?PATTERN?
# events with no update. ztcl::browser calls it in a coroutine: an
# update there runs the event loop inside a wait of another coroutine,
# and a busy handler of that wait can keep the update from its end.
proc ::ztcl::cdp::Take {target {pattern *}} {
    lassign [Split $target] tok session
    upvar #0 $tok b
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

# ztcl::cdp screenshot PAGE FILE ?-clip {X Y WIDTH HEIGHT}?
# Writes a PNG of the page to FILE, or of the clip rectangle, in CSS
# pixels of the page.
proc ::ztcl::cdp::screenshot {page file args} {
    set params {{"format":"png"}}
    if {[llength $args] == 2 && [lindex $args 0] eq "-clip" && [llength [lindex $args 1]] == 4} {
        lassign [lindex $args 1] x y w h
        set params [ztcl::json object format {"png"} \
            clip [ztcl::json object x $x y $y width $w height $h scale 1]]
    } elseif {[llength $args]} {
        return -code error -errorcode {ZTCL CDP OPTION} "bad option \"[lindex $args 0]\": must be -clip with a list of 4 numbers"
    }
    set r [call $page Page.captureScreenshot $params]
    set h [open $file wb]
    puts -nonewline $h [binary decode base64 [dict get $r data]]
    ::close $h
    return
}

# ztcl::cdp key PAGE TYPE KEY ?-code CODE? ?-text TEXT? ?-modifiers N? ?-vk N?
# Sends one key event. TYPE is keyDown, keyUp, rawKeyDown, or char.
# Modifiers are the sum of 1 (Alt), 2 (Control), 4 (Meta), and 8 (Shift).
# The default of -vk is 13, 9, or 27 for Enter, Tab, or Escape, and the
# upper case code of a one-character KEY.
proc ::ztcl::cdp::key {page type key args} {
    if {[llength $args] & 1} {return -code error -errorcode {ZTCL CDP OPTION} "missing value for option \"[lindex $args end]\""}
    set o [dict create -code {} -text {} -modifiers 0 -vk {}]
    foreach {k v} $args {
        if {![dict exists $o $k]} {return -code error -errorcode {ZTCL CDP OPTION} "bad option \"$k\": must be -code, -text, -modifiers, or -vk"}
        dict set o $k $v
    }
    if {$type ni {keyDown keyUp rawKeyDown char}} {return -code error -errorcode {ZTCL CDP OPTION} "bad type \"$type\": must be keyDown, keyUp, rawKeyDown, or char"}
    set msg [list type [ztcl::json encode -schema string $type] key [ztcl::json encode -schema string $key] modifiers [dict get $o -modifiers]]
    if {[dict get $o -code] ne ""} {lappend msg code [ztcl::json encode -schema string [dict get $o -code]]}
    if {[dict get $o -text] ne ""} {lappend msg text [ztcl::json encode -schema string [dict get $o -text]]}
    set vk [dict get $o -vk]
    if {$vk eq ""} {
        switch -- $key {
            Enter {set vk 13}
            Tab {set vk 9}
            Escape {set vk 27}
            default {if {[string length $key] == 1} {scan [string toupper $key] %c vk}}
        }
    }
    if {$vk ne ""} {lappend msg windowsVirtualKeyCode $vk}
    call $page Input.dispatchKeyEvent [ztcl::json object {*}$msg]
    return
}

# ztcl::cdp mouse PAGE TYPE X Y ?-button NAME? ?-buttons N? ?-clickcount N?
# Sends one mouse event. TYPE is mousePressed, mouseReleased, or
# mouseMoved. The default button is none for a move, and left.
proc ::ztcl::cdp::mouse {page type x y args} {
    if {[llength $args] & 1} {return -code error -errorcode {ZTCL CDP OPTION} "missing value for option \"[lindex $args end]\""}
    set o [dict create -button left -buttons 0 -clickcount 1]
    if {$type eq "mouseMoved"} {dict set o -button none}
    foreach {k v} $args {
        if {![dict exists $o $k]} {return -code error -errorcode {ZTCL CDP OPTION} "bad option \"$k\": must be -button, -buttons, or -clickcount"}
        dict set o $k $v
    }
    if {$type ni {mousePressed mouseReleased mouseMoved}} {return -code error -errorcode {ZTCL CDP OPTION} "bad type \"$type\": must be mousePressed, mouseReleased, or mouseMoved"}
    call $page Input.dispatchMouseEvent [ztcl::json object type [ztcl::json encode -schema string $type] x $x y $y \
        button [ztcl::json encode -schema string [dict get $o -button]] buttons [dict get $o -buttons] clickCount [dict get $o -clickcount]]
    return
}

# ztcl::cdp viewport PAGE WIDTH HEIGHT ?-mobile BOOL? ?-scale N?
# Sets the size of the window of the page in CSS pixels.
proc ::ztcl::cdp::viewport {page w h args} {
    if {[llength $args] & 1} {return -code error -errorcode {ZTCL CDP OPTION} "missing value for option \"[lindex $args end]\""}
    set o [dict create -mobile false -scale 1]
    foreach {k v} $args {
        if {![dict exists $o $k]} {return -code error -errorcode {ZTCL CDP OPTION} "bad option \"$k\": must be -mobile or -scale"}
        dict set o $k $v
    }
    call $page Emulation.setDeviceMetricsOverride [ztcl::json object width $w height $h \
        deviceScaleFactor [dict get $o -scale] mobile [expr {[dict get $o -mobile] ? "true" : "false"}]]
    return
}

# ztcl::cdp sleep MS
# Waits MS milliseconds in the event loop, so that the events of the
# browser come in.
proc ::ztcl::cdp::sleep {ms} {
    variable slept
    set slept 0
    after $ms [list set ::ztcl::cdp::slept 1]
    vwait ::ztcl::cdp::slept
    return
}

# ztcl::cdp waitfor PAGE EXPRESSION ?-timeout MS? ?-interval MS?
# Evaluates the JavaScript EXPRESSION each INTERVAL (50 by default)
# until its value is true. Gives 1 at that time, or 0 after TIMEOUT
# (10000 by default). A JavaScript exception counts as false.
proc ::ztcl::cdp::waitfor {page expr args} {
    if {[llength $args] & 1} {return -code error -errorcode {ZTCL CDP OPTION} "missing value for option \"[lindex $args end]\""}
    set o [dict create -timeout 10000 -interval 50]
    foreach {k v} $args {
        if {![dict exists $o $k]} {return -code error -errorcode {ZTCL CDP OPTION} "bad option \"$k\": must be -timeout or -interval"}
        dict set o $k $v
    }
    set end [expr {[clock milliseconds] + [dict get $o -timeout]}]
    while 1 {
        if {[catch {eval $page $expr} v opts]} {
            if {[dict get $opts -errorcode] ne {ZTCL CDP EXCEPTION}} {return -options $opts $v}
        } elseif {$v ni {{} 0 false null undefined}} {
            return 1
        }
        if {[clock milliseconds] >= $end} {return 0}
        sleep [dict get $o -interval]
    }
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
    if {$b(watch) ne "" || ![info exists b(closed)]} {Stop $b(pid) $b(watch)}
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

# The procs below are for ztcl::browser, which waits in its own way, so
# that many pages run at once in one interp.

# ::ztcl::cdp::Adopt PID PROFILE PORT PATH TIMEOUT ?WATCH?
# Connects to a browser that is already started, and gives its token.
# close ends the process PID (or closes the watcher WATCH of Start) and
# deletes the folder PROFILE.
proc ::ztcl::cdp::Adopt {pid profile port path timeout {watch {}}} {
    variable count
    set tok ::ztcl::cdp::browser[incr count]
    upvar #0 $tok b
    array set b [list pid $pid watch $watch profile $profile next 0 timeout $timeout]
    set b(ws) [ztcl::websocket connect ws://127.0.0.1:$port$path -onmessage [list ::ztcl::cdp::Message $tok]]
    return $tok
}

# ::ztcl::cdp::Send TARGET METHOD ?PARAMS?
# Sends a command and gives its id. It does not wait for the answer.
proc ::ztcl::cdp::Send {target method {params {{}}}} {
    lassign [Split $target] tok session
    upvar #0 $tok b
    if {[info exists b(closed)]} {return -code error -errorcode {ZTCL CDP CLOSED} "the browser closed the connection: $b(closed)"}
    set id [incr b(next)]
    set msg [list id $id method [ztcl::json encode -schema string $method] params $params]
    if {$session ne ""} {lappend msg sessionId [ztcl::json encode -schema string $session]}
    ztcl::websocket send $b(ws) [ztcl::json object {*}$msg]
    return $id
}

# ::ztcl::cdp::Result TARGET ID
# Gives {} when the answer to ID has not come, else a list of 1 and the
# result as a dict. An error of the protocol is a Tcl error.
proc ::ztcl::cdp::Result {target id} {
    lassign [Split $target] tok session
    upvar #0 $tok b
    if {![info exists b(r,$id)]} {
        if {[info exists b(closed)]} {return -code error -errorcode {ZTCL CDP CLOSED} "the browser closed the connection: $b(closed)"}
        return {}
    }
    set r $b(r,$id)
    unset b(r,$id)
    if {[ztcl::json exists $r error]} {
        return -code error -errorcode {ZTCL CDP ERROR} "[ztcl::json get $r error message]"
    }
    if {![ztcl::json exists $r result]} {return {1 {}}}
    return [list 1 [ztcl::json get -null {} $r result]]
}

package provide ztcl::cdp 1.0
