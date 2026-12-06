# SPDX-License-Identifier: BSD-2-Clause
#
# The package ztcl::browser 1.0: browser automation in the style of
# Expect, on ztcl::cdp, with a pool of warm headless browsers.
# src/tcllib.zig has this file.
#
# The pool. Each Chromium of the pool is an instance: a process with its
# own profile folder and debug port, and one ztcl::cdp connection. The
# pool starts on the first open with -poolsize instances. open gets an
# idle instance, and makes a new browser context and a page in it, so no
# cookie or storage goes from one page to the next. When no instance is
# idle and none starts, open starts one more, up to -poolmax. close
# disposes of the context and gives the instance back. An instance that
# does not answer is stopped and replaced, and an instance that has had
# -maxreuse pages is stopped and replaced. An extra instance above
# -poolsize that is idle for -idletimeout ms stops. Only Launch starts a
# browser.
#
# The waits. Each wait is a key. A coroutine that waits puts itself on
# the list of the key and yields; code outside a coroutine waits with
# vwait on the key. A write trace on the array of each ztcl::cdp token
# wakes the key of an answer ("TOKEN,r,ID") or of an event of a session
# ("TOKEN,e,SESSION"). A timer wakes a key at the end of its time. So
# the pages of parallel, each in a coroutine, run at once in one interp.
#
# A target is a CSS selector or visible text, by one rule: when
# document.querySelectorAll accepts the target and a visible element
# matches it, the target is the first such element. Otherwise the target
# is the first visible element, in the order of the document, whose text
# contains the target and that has no such element inside it. The text
# of a field is its placeholder and its label, and the text of a button
# field is its value. Each run of white space counts as one space. The checks
# of a page (expect, and the search of a target) run every 50 ms until
# they pass or the time ends. A failed wait is an error with the URL,
# the start of the visible text near the target, and the path of a
# screenshot. click, type, and key send real input events with
# Input.dispatchMouseEvent and Input.dispatchKeyEvent.

package require ztcl::cdp
package require ztcl::json

namespace eval ::ztcl::browser {
    variable cfg [dict create -poolsize 1 -poolmax 8 -maxreuse 50 -idletimeout 30000 \
        -chromium {} -args {} -timeout 5000 -starttimeout 20000 -shotdir {}]
    # inst(ID) is a dict: state (starting, idle, busy), tok, pid, uses,
    # and since (the time of the last change of state).
    variable inst
    array set inst {}
    variable stats [dict create starts 0 reuses 0 startms 0 failed 0]
    variable started 0
    variable lastError ""
    variable seq 0
    # page(TOKEN) is a dict: id, tok, target, ctx, console, mark, loads.
    variable page
    array set page {}
    variable waiters [dict create]
    variable sig
    array set sig {}
    variable calltimeout 30000
    variable subcommands {configure pool open close goto click type key expect eval text shot viewport console wait parallel}
    namespace export {*}$subcommands
    namespace ensemble create -subcommands $subcommands

    # The JavaScript function that finds a target. It gives null or the
    # element.
    variable find {(function(t){
  function vis(e){
    if(!e.getClientRects().length) return false;
    var s=getComputedStyle(e);
    if(s.visibility==='hidden'||s.display==='none') return false;
    var r=e.getBoundingClientRect();
    return r.width>0&&r.height>0;
  }
  function norm(s){return String(s||'').replace(/\s+/g,' ').trim();}
  function txt(e){
    var n=e.tagName;
    if(n==='INPUT'||n==='TEXTAREA'||n==='SELECT'){
      var b=/^(button|submit|reset)$/i.test(e.type||'');
      return norm([b?e.value:'',e.placeholder,e.getAttribute('aria-label')].join(' '));
    }
    return norm(e.innerText)+' '+norm(e.getAttribute('aria-label'));
  }
  var els=null;
  try{els=document.querySelectorAll(t);}catch(x){}
  if(els){for(var i=0;i<els.length;i++){if(vis(els[i])) return els[i];}}
  var want=norm(t);
  if(!want||!document.body) return null;
  var hits=[],all=document.body.querySelectorAll('*');
  for(var i=0;i<all.length;i++){if(txt(all[i]).indexOf(want)>=0&&vis(all[i])) hits.push(all[i]);}
  for(var i=0;i<hits.length;i++){if(i+1===hits.length||!hits[i].contains(hits[i+1])) return hits[i];}
  return txt(document.body).indexOf(want)>=0?document.body:null;
})}

    # The keys with a name: the code, the key code, and the text.
    variable keys {
        Enter {Enter 13 "\r"} Tab {Tab 9 ""} Escape {Escape 27 ""}
        Backspace {Backspace 8 ""} Delete {Delete 46 ""} Space {Space 32 " "}
        ArrowLeft {ArrowLeft 37 ""} ArrowUp {ArrowUp 38 ""}
        ArrowRight {ArrowRight 39 ""} ArrowDown {ArrowDown 40 ""}
        Home {Home 36 ""} End {End 35 ""} PageUp {PageUp 33 ""} PageDown {PageDown 34 ""}
    }
    variable mods {Alt 1 Control 2 Meta 4 Shift 8}
}

# ---- Waits ----

# Waits until Notify of KEY, or for MS milliseconds. An empty MS is no
# time limit. The caller checks its condition again after the wait.
proc ::ztcl::browser::Await {key ms} {
    variable waiters
    set timer ""
    if {$ms ne ""} {set timer [after [expr {max(0, $ms)}] [list ::ztcl::browser::Notify $key]]}
    set co [info coroutine]
    if {$co ne ""} {
        dict lappend waiters $key $co
        yield
    } else {
        vwait ::ztcl::browser::sig($key)
    }
    if {$timer ne ""} {after cancel $timer}
    return
}

proc ::ztcl::browser::Notify {key} {
    variable waiters
    set ::ztcl::browser::sig($key) 1
    if {[dict exists $waiters $key]} {
        set cos [dict get $waiters $key]
        dict unset waiters $key
        foreach co $cos {after 0 [list ::ztcl::browser::Resume $co]}
    }
}

proc ::ztcl::browser::Resume {co} {
    if {[llength [info commands $co]]} {$co}
}

# The write trace on the array of a ztcl::cdp token.
proc ::ztcl::browser::OnWrite {tok n1 n2 op} {
    variable waiters
    if {[string match {[re],*} $n2]} {
        Notify $tok,$n2
    } elseif {$n2 eq "closed"} {
        foreach key [dict keys $waiters $tok,*] {Notify $key}
        Notify pool
    }
}

proc ::ztcl::browser::Sleep {ms} {
    variable seq
    Await tick,[incr seq] $ms
}

# Sends a command of the protocol and waits for its answer.
proc ::ztcl::browser::Call {target method {params {{}}} {ms ""}} {
    variable calltimeout
    if {$ms eq ""} {set ms $calltimeout}
    set tok [lindex [split $target /] 0]
    set id [ztcl::cdp::Send $target $method $params]
    set end [expr {[clock milliseconds] + $ms}]
    while 1 {
        if {[catch {ztcl::cdp::Result $target $id} r o]} {
            return -code error -errorcode [dict get $o -errorcode] "$method: $r"
        }
        if {[llength $r]} {return [lindex $r 1]}
        set left [expr {$end - [clock milliseconds]}]
        if {$left <= 0} {return -code error -errorcode {ZTCL CDP TIMEOUT} "no answer to $method in $ms ms"}
        Await $tok,r,$id $left
    }
}

proc ::ztcl::browser::Str {s} {ztcl::json encode -schema string $s}

# ---- Options ----

proc ::ztcl::browser::Must {names} {
    if {![llength $names]} {return "no option"}
    if {[llength $names] == 1} {return [lindex $names 0]}
    return "[join [lrange $names 0 end-1] {, }], or [lindex $names end]"
}

proc ::ztcl::browser::Opts {cmd spec arglist} {
    if {[llength $arglist] & 1} {
        return -code error -errorcode {ZTCL BROWSER OPTION} "missing value for option \"[lindex $arglist end]\""
    }
    set o $spec
    foreach {k v} $arglist {
        if {![dict exists $o $k]} {
            return -code error -errorcode {ZTCL BROWSER OPTION} "bad option \"$k\" for $cmd: must be [Must [dict keys $spec]]"
        }
        dict set o $k $v
    }
    return $o
}

proc ::ztcl::browser::Ms {ms {what "a time in milliseconds"}} {
    if {![string is integer -strict $ms] || $ms < 0} {
        return -code error -errorcode {ZTCL BROWSER OPTION} "expected $what but got \"$ms\""
    }
    return $ms
}

# ztcl::browser configure ?OPTION? ?VALUE OPTION VALUE ...?
proc ::ztcl::browser::configure {args} {
    variable cfg
    if {![llength $args]} {return $cfg}
    if {[llength $args] == 1} {
        set k [lindex $args 0]
        if {![dict exists $cfg $k]} {
            return -code error -errorcode {ZTCL BROWSER OPTION} "bad option \"$k\" for configure: must be [Must [dict keys $cfg]]"
        }
        return [dict get $cfg $k]
    }
    set new [Opts configure $cfg $args]
    foreach k {-poolsize -poolmax -maxreuse} {
        if {![string is integer -strict [dict get $new $k]] || [dict get $new $k] < 1} {
            return -code error -errorcode {ZTCL BROWSER OPTION} "expected a count of 1 or more for $k but got \"[dict get $new $k]\""
        }
    }
    foreach k {-idletimeout -timeout -starttimeout} {Ms [dict get $new $k]}
    if {[dict get $new -poolmax] < [dict get $new -poolsize]} {
        return -code error -errorcode {ZTCL BROWSER OPTION} "-poolmax [dict get $new -poolmax] is less than -poolsize [dict get $new -poolsize]"
    }
    if {[catch {llength [dict get $new -args]}]} {
        return -code error -errorcode {ZTCL BROWSER OPTION} "expected a list for -args"
    }
    set cfg $new
    variable started
    if {$started} IdleCheckLater
    return
}

# ---- The pool ----

proc ::ztcl::browser::Count {{state *}} {
    variable inst
    set n 0
    foreach id [array names inst] {
        if {[string match $state [dict get $inst($id) state]]} {incr n}
    }
    return $n
}

proc ::ztcl::browser::Kill {pid} {
    if {$pid <= 0} return
    if {$::tcl_platform(platform) eq "windows"} {
        catch {exec taskkill /F /T /PID $pid}
    } else {
        catch {exec kill $pid}
    }
}

proc ::ztcl::browser::Chrome {} {
    variable cfg
    set chrome [dict get $cfg -chromium]
    if {$chrome ne ""} {return $chrome}
    foreach name {chromium chromium-browser google-chrome chrome} {
        set chrome [auto_execok $name]
        if {$chrome ne ""} {return $chrome}
    }
    return -code error -errorcode {ZTCL BROWSER CHROME} "no Chrome or Chromium on the PATH: set -chromium"
}

# Starts one instance and waits until it is idle. Gives its id. This is
# the one place that starts a browser.
proc ::ztcl::browser::Launch {} {
    variable inst
    variable cfg
    variable stats
    variable seq
    set id [incr seq]
    set inst($id) [dict create state starting tok "" pid 0 uses 0 since [clock milliseconds]]
    set t0 [clock milliseconds]
    if {[catch {
        set chrome [Chrome]
        set profile [::ztcl::cdp::TempDir]
        set null [expr {$::tcl_platform(platform) eq "windows" ? "NUL" : "/dev/null"}]
        if {[catch {
            exec {*}$chrome --headless=new --remote-debugging-port=0 --user-data-dir=$profile \
                --no-first-run --no-default-browser-check --disable-gpu {*}[dict get $cfg -args] about:blank \
                2>@1 >$null &
        } pid]} {
            catch {file delete -force $profile}
            return -code error -errorcode {ZTCL BROWSER LAUNCH} "cannot start \"$chrome\": $pid"
        }
        dict set inst($id) pid $pid
        set f [file join $profile DevToolsActivePort]
        set ms [dict get $cfg -starttimeout]
        set end [expr {$t0 + $ms}]
        set port ""
        while {[clock milliseconds] < $end} {
            if {[file exists $f] && ![catch {
                set h [::open $f]
                set port [gets $h]
                set path [gets $h]
                ::close $h
            }] && $port ne "" && $path ne ""} break
            set port ""
            Sleep 50
        }
        if {$port eq ""} {
            Kill $pid
            catch {file delete -force $profile}
            return -code error -errorcode {ZTCL BROWSER LAUNCH} "the browser gave no debug port in $ms ms"
        }
        set tok [::ztcl::cdp::Adopt $pid $profile $port $path $ms]
        trace add variable $tok write [list ::ztcl::browser::OnWrite $tok]
    } msg opts]} {
        unset inst($id)
        dict incr stats failed
        Notify pool
        return -options $opts $msg
    }
    dict set inst($id) tok $tok
    dict set inst($id) state idle
    dict set inst($id) since [clock milliseconds]
    dict incr stats starts
    variable lastError ""
    dict set stats startms [expr {[dict get $stats startms] + [clock milliseconds] - $t0}]
    Notify pool
    IdleCheckLater
    return $id
}

# Starts one instance in the background.
proc ::ztcl::browser::Spawn {} {
    variable seq
    coroutine ::ztcl::browser::start[incr seq] apply {{} {
        if {[catch {::ztcl::browser::Launch} msg]} {
            set ::ztcl::browser::lastError $msg
        }
    }}
}

# Stops an instance and removes it from the pool.
proc ::ztcl::browser::Retire {id} {
    variable inst
    if {![info exists inst($id)]} return
    set tok [dict get $inst($id) tok]
    set pid [dict get $inst($id) pid]
    unset inst($id)
    if {$tok ne "" && [info exists ${tok}(ws)]} {
        catch {trace remove variable $tok write [list ::ztcl::browser::OnWrite $tok]}
        if {[info exists ${tok}(closed)]} {
            # The process is gone: close only the connection and delete
            # the profile.
            catch {ztcl::websocket close [set ${tok}(ws)]}
            Kill $pid
            for {set i 0} {$i < 20} {incr i} {
                catch {file delete -force [set ${tok}(profile)]}
                if {![file exists [set ${tok}(profile)]]} break
                Sleep 100
            }
            unset $tok
        } else {
            catch {ztcl::cdp close $tok}
        }
    } else {
        Kill $pid
    }
    Notify pool
}

# Starts instances until the pool has -poolsize of them.
proc ::ztcl::browser::Fill {} {
    variable cfg
    variable started
    if {!$started} return
    for {set n [Count]} {$n < [dict get $cfg -poolsize]} {incr n} {Spawn}
}

proc ::ztcl::browser::Alive {id} {
    variable inst
    set tok [dict get $inst($id) tok]
    if {[info exists ${tok}(closed)]} {return 0}
    expr {![catch {Call $tok Browser.getVersion {{}} 2000}]}
}

# Takes an idle instance, and waits for one when none is idle.
proc ::ztcl::browser::Acquire {} {
    variable inst
    variable cfg
    variable stats
    variable started
    variable lastError
    if {!$started} {
        set started 1
        set lastError ""
        Fill
    }
    set ms [dict get $cfg -starttimeout]
    set end [expr {[clock milliseconds] + $ms}]
    while 1 {
        foreach id [lsort -integer [array names inst]] {
            if {![info exists inst($id)] || [dict get $inst($id) state] ne "idle"} continue
            # Mark it first, so that no other coroutine gets it during
            # the check.
            dict set inst($id) state busy
            if {![Alive $id]} {
                Retire $id
                Fill
                continue
            }
            dict set inst($id) since [clock milliseconds]
            if {[dict get $inst($id) uses] > 0} {dict incr stats reuses}
            dict set inst($id) uses [expr {[dict get $inst($id) uses] + 1}]
            # Refill: keep one instance warm for the next open.
            if {![Count idle] && ![Count starting] && [Count] < [dict get $cfg -poolmax]} {Spawn}
            return $id
        }
        if {![Count starting] && [Count] < [dict get $cfg -poolmax]} {
            set lastError ""
            Spawn
            if {![Count starting] && $lastError ne ""} {
                return -code error -errorcode {ZTCL BROWSER POOL} "the pool cannot start a browser: $lastError"
            }
            continue
        }
        set left [expr {$end - [clock milliseconds]}]
        if {$left <= 0} {
            set why [expr {$lastError ne "" ? ": $lastError" : ""}]
            return -code error -errorcode {ZTCL BROWSER POOL} "no browser of the pool is free in $ms ms$why"
        }
        Await pool $left
    }
}

# Gives an instance back to the pool.
proc ::ztcl::browser::Release {id ok} {
    variable inst
    variable cfg
    if {![info exists inst($id)]} return
    if {!$ok || [dict get $inst($id) uses] >= [dict get $cfg -maxreuse]} {
        Retire $id
        Fill
        return
    }
    dict set inst($id) state idle
    dict set inst($id) since [clock milliseconds]
    Notify pool
    IdleCheckLater
}

proc ::ztcl::browser::IdleCheckLater {} {
    variable cfg
    after [expr {[dict get $cfg -idletimeout] + 10}] ::ztcl::browser::IdleCheck
}

# Stops the idle instances above -poolsize that have been idle for
# -idletimeout ms.
proc ::ztcl::browser::IdleCheck {} {
    variable inst
    variable cfg
    set now [clock milliseconds]
    foreach id [lsort -integer -decreasing [array names inst]] {
        if {[Count] <= [dict get $cfg -poolsize]} break
        if {![info exists inst($id)]} continue
        set d $inst($id)
        if {[dict get $d state] eq "idle" && $now - [dict get $d since] >= [dict get $cfg -idletimeout]} {
            Retire $id
        }
    }
}

# ztcl::browser pool start|stop|stats|list ?-size N?
proc ::ztcl::browser::pool {sub args} {
    variable cfg
    variable started
    variable stats
    variable inst
    variable page
    variable lastError
    switch -- $sub {
        start {
            set o [Opts "pool start" [list -size [dict get $cfg -poolsize]] $args]
            configure -poolsize [dict get $o -size] -poolmax [expr {max([dict get $o -size], [dict get $cfg -poolmax])}]
            set started 1
            set lastError ""
            Fill
            set end [expr {[clock milliseconds] + [dict get $cfg -starttimeout]}]
            while {[Count starting] && [clock milliseconds] < $end} {Await pool [expr {$end - [clock milliseconds]}]}
            if {![Count idle] && $lastError ne ""} {
                return -code error -errorcode {ZTCL BROWSER POOL} "the pool cannot start a browser: $lastError"
            }
            return [Count idle]
        }
        stop {
            Opts "pool stop" {} $args
            foreach p [array names page] {catch {close $p}}
            set end [expr {[clock milliseconds] + [dict get $cfg -starttimeout]}]
            while {[Count starting] && [clock milliseconds] < $end} {Await pool [expr {$end - [clock milliseconds]}]}
            foreach id [array names inst] {Retire $id}
            set started 0
            return
        }
        stats {
            Opts "pool stats" {} $args
            set starts [dict get $stats starts]
            set mean [expr {$starts ? [dict get $stats startms] / $starts : 0}]
            return [dict create size [Count] idle [Count idle] busy [Count busy] starting [Count starting] \
                starts $starts reuses [dict get $stats reuses] failed [dict get $stats failed] meanstartms $mean]
        }
        list {
            Opts "pool list" {} $args
            set out {}
            foreach id [lsort -integer [array names inst]] {
                set d $inst($id)
                lappend out [dict create id $id state [dict get $d state] pid [dict get $d pid] uses [dict get $d uses]]
            }
            return $out
        }
        default {
            return -code error -errorcode {ZTCL BROWSER POOL} "bad subcommand \"$sub\": must be list, start, stats, or stop"
        }
    }
}

# ---- Pages ----

proc ::ztcl::browser::Get {p} {
    variable page
    if {![info exists page($p)]} {return -code error -errorcode {ZTCL BROWSER PAGE} "no page \"$p\""}
    return [dict get $page($p) target]
}

# Moves the console messages, the exceptions, and the count of load
# events from the event queue of the page to the page, and drops the
# other events.
proc ::ztcl::browser::Drain {p} {
    variable page
    set target [Get $p]
    set d $page($p)
    foreach e [ztcl::cdp events $target] {
        lassign $e name params
        switch -- $name {
            Page.loadEventFired {dict incr d loads}
            Runtime.consoleAPICalled {
                set parts {}
                if {[dict exists $params args]} {
                    foreach a [dict get $params args] {
                        if {[dict exists $a value]} {
                            lappend parts [dict get $a value]
                        } elseif {[dict exists $a description]} {
                            lappend parts [dict get $a description]
                        } elseif {[dict exists $a type]} {
                            lappend parts [dict get $a type]
                        }
                    }
                }
                dict lappend d console [list [dict get $params type] [join $parts " "]]
            }
            Runtime.exceptionThrown {
                set x [dict get $params exceptionDetails]
                set text [dict get $x text]
                if {[dict exists $x exception description]} {set text [dict get $x exception description]}
                dict lappend d console [list exception $text]
            }
        }
    }
    if {[info exists page($p)]} {set page($p) $d}
}

# Runs JavaScript in the page and gives its value.
proc ::ztcl::browser::Js {p expr} {
    Drain $p
    set r [Call [Get $p] Runtime.evaluate [ztcl::json object \
        expression [Str $expr] awaitPromise true returnByValue true]]
    if {[dict exists $r exceptionDetails]} {
        set d [dict get $r exceptionDetails]
        set text [dict get $d text]
        if {[dict exists $d exception description]} {set text [dict get $d exception description]}
        return -code error -errorcode {ZTCL BROWSER EXCEPTION} $text
    }
    if {[dict exists $r result value]} {return [dict get $r result value]}
    return {}
}

proc ::ztcl::browser::Png {p file params} {
    set d [Call [Get $p] Page.captureScreenshot $params]
    set h [::open $file wb]
    puts -nonewline $h [binary decode base64 [dict get $d data]]
    ::close $h
}

proc ::ztcl::browser::Short {s} {
    set s [string trim [regsub -all {\s+} $s " "]]
    if {[string length $s] > 160} {set s "[string range $s 0 156]..."}
    return $s
}

# The error of a failed wait: the URL, the text near the target, and a
# screenshot.
proc ::ztcl::browser::Fail {p what ms near} {
    variable cfg
    variable seq
    set url ""
    catch {set url [Js $p location.href]}
    if {$near eq ""} {catch {set near [Js $p {document.body ? document.body.innerText : ""}]}}
    set shot ""
    catch {
        if {[dict get $cfg -shotdir] eq ""} {dict set cfg -shotdir [::ztcl::cdp::TempDir]}
        set path [file join [dict get $cfg -shotdir] fail-[incr seq].png]
        Png $p $path {{"format":"png"}}
        set shot $path
    }
    set msg "$what: no match in $ms ms\nurl: $url\nnear: [Short $near]\nscreenshot: $shot"
    return -code error -errorcode [list ZTCL BROWSER TIMEOUT $shot] $msg
}

# Runs the script COND in the caller until it gives a list whose first
# element is true, and gives the rest of the list. A false list has the
# text near the target as its second element.
proc ::ztcl::browser::Poll {p what ms cond} {
    set end [expr {[clock milliseconds] + $ms}]
    set near ""
    while 1 {
        if {![catch {uplevel 1 $cond} r] && [llength $r]} {
            if {[lindex $r 0]} {return [lrange $r 1 end]}
            set near [lindex $r 1]
        }
        if {[clock milliseconds] >= $end} {Fail $p $what $ms $near}
        Sleep 50
    }
}

# Finds a target, scrolls it to the center, and gives a dict of its
# center (x, y) and its text.
proc ::ztcl::browser::Locate {p target ms} {
    variable find
    Get $p
    set js "(function(){var e=$find\([Str $target]\);if(!e) return null;e.scrollIntoView({block:'center',inline:'center'});var r=e.getBoundingClientRect();return {x:r.left+r.width/2,y:r.top+r.height/2,text:String(e.innerText||e.value||'')};})()"
    lindex [Poll $p "find \"$target\"" $ms {
        set v [Js $p $js]
        expr {$v eq "" ? [list 0 ""] : [list 1 $v]}
    }] 0
}

proc ::ztcl::browser::Timeout {cmd arglist} {
    variable cfg
    Ms [dict get [Opts $cmd [list -timeout [dict get $cfg -timeout]] $arglist] -timeout]
}

proc ::ztcl::browser::Mouse {p type x y} {
    set params [list type [Str $type] x $x y $y]
    if {$type ne "mouseMoved"} {lappend params button [Str left] clickCount 1}
    Call [Get $p] Input.dispatchMouseEvent [ztcl::json object {*}$params]
}

# Sends the down and the up event of one key.
proc ::ztcl::browser::Key {p key code vk text mods} {
    set params [list key [Str $key] code [Str $code] windowsVirtualKeyCode $vk modifiers $mods]
    if {$text ne ""} {
        set down [list type [Str keyDown] text [Str $text] unmodifiedText [Str $text] {*}$params]
    } else {
        set down [list type [Str rawKeyDown] {*}$params]
    }
    Call [Get $p] Input.dispatchKeyEvent [ztcl::json object {*}$down]
    Call [Get $p] Input.dispatchKeyEvent [ztcl::json object type [Str keyUp] {*}$params]
}

# One character as a key.
proc ::ztcl::browser::Char {p c mods} {
    if {$c eq "\n"} {return [Key $p Enter Enter 13 "\r" $mods]}
    set u [string toupper $c]
    if {[string is alpha -strict $c] && [string is ascii $c]} {
        set code Key$u
        scan $u %c vk
    } elseif {[string is digit -strict $c] && [string is ascii $c]} {
        set code Digit$c
        scan $c %c vk
    } elseif {$c eq " "} {
        set code Space
        set vk 32
    } else {
        set code ""
        set vk 0
    }
    # A key with Alt, Control, or Meta gives no text.
    set text [expr {$mods & 7 ? "" : $c}]
    Key $p $c $code $vk $text $mods
}

# ztcl::browser open ?URL? ?-size WxH?
proc ::ztcl::browser::open {args} {
    variable inst
    variable page
    variable seq
    set url ""
    if {[llength $args] & 1} {
        set url [lindex $args 0]
        set args [lrange $args 1 end]
    }
    set o [Opts open {-size 1280x800} $args]
    if {![regexp {^(\d+)x(\d+)$} [dict get $o -size] - w h] || $w < 1 || $h < 1} {
        return -code error -errorcode {ZTCL BROWSER OPTION} "bad size \"[dict get $o -size]\": must be WIDTHxHEIGHT"
    }
    set id [Acquire]
    set tok [dict get $inst($id) tok]
    set ctx ""
    if {[catch {
        set ctx [dict get [Call $tok Target.createBrowserContext {{"disposeOnDetach":true}}] browserContextId]
        set t [Call $tok Target.createTarget [ztcl::json object url [Str about:blank] browserContextId [Str $ctx]]]
        set s [Call $tok Target.attachToTarget [ztcl::json object targetId [Str [dict get $t targetId]] flatten true]]
        set target $tok/[dict get $s sessionId]
        Call $target Page.enable
        Call $target Runtime.enable
    } msg opts]} {
        if {$ctx ne ""} {catch {Call $tok Target.disposeBrowserContext [ztcl::json object browserContextId [Str $ctx]]}}
        Release $id [expr {$ctx ne ""}]
        return -options $opts $msg
    }
    set p page[incr seq]
    set page($p) [dict create id $id tok $tok target $target ctx $ctx console {} mark 0 loads 0]
    if {[catch {
        viewport $p $w $h
        if {$url ne ""} {goto $p $url}
    } msg opts]} {
        close $p
        return -options $opts $msg
    }
    return $p
}

# ztcl::browser close PAGE
proc ::ztcl::browser::close {p} {
    variable page
    Get $p
    set d $page($p)
    unset page($p)
    set tok [dict get $d tok]
    catch {ztcl::cdp events [dict get $d target]}
    set ok [expr {![catch {Call $tok Target.disposeBrowserContext \
        [ztcl::json object browserContextId [Str [dict get $d ctx]]] 5000}]}]
    Release [dict get $d id] $ok
    return
}

# ztcl::browser goto PAGE URL ?-timeout MS?
proc ::ztcl::browser::goto {p url args} {
    variable page
    set ms [Timeout goto $args]
    set target [Get $p]
    Drain $p
    set n [dict get $page($p) loads]
    set r [Call $target Page.navigate [ztcl::json object url [Str $url]]]
    if {[dict exists $r errorText] && [dict get $r errorText] ne ""} {
        return -code error -errorcode {ZTCL BROWSER NAVIGATE} "$url: [dict get $r errorText]"
    }
    set end [expr {[clock milliseconds] + $ms}]
    set session [lindex [split $target /] 1]
    set tok [lindex [split $target /] 0]
    while 1 {
        Drain $p
        if {[dict get $page($p) loads] > $n} return
        set left [expr {$end - [clock milliseconds]}]
        if {$left <= 0} {Fail $p "goto \"$url\"" $ms ""}
        Await $tok,e,$session $left
    }
}

# ztcl::browser click PAGE TARGET ?-timeout MS?
proc ::ztcl::browser::click {p target args} {
    Get $p
    set at [Locate $p $target [Timeout click $args]]
    set x [dict get $at x]
    set y [dict get $at y]
    Mouse $p mouseMoved $x $y
    Mouse $p mousePressed $x $y
    Mouse $p mouseReleased $x $y
    return
}

# ztcl::browser type PAGE TARGET TEXT ?-timeout MS?
proc ::ztcl::browser::type {p target text args} {
    click $p $target -timeout [Timeout type $args]
    foreach c [split $text ""] {Char $p $c 0}
    return
}

# ztcl::browser key PAGE NAME
# NAME is a key with a name, or one character, with modifiers before it:
# Control+a, Shift+Tab.
proc ::ztcl::browser::key {p name} {
    variable keys
    variable mods
    Get $p
    set parts [split $name +]
    # A name that ends with + is the key +.
    if {[string index $name end] eq "+" && [llength $parts] > 1} {
        set parts [lrange $parts 0 end-1]
        lset parts end +
    }
    set m 0
    foreach mod [lrange $parts 0 end-1] {
        if {![dict exists $mods $mod]} {
            return -code error -errorcode {ZTCL BROWSER KEY} "bad modifier \"$mod\": must be Alt, Control, Meta, or Shift"
        }
        set m [expr {$m | [dict get $mods $mod]}]
    }
    set k [lindex $parts end]
    if {[dict exists $keys $k]} {
        lassign [dict get $keys $k] code vk text
        if {$m & 7} {set text ""}
        Key $p [expr {$k eq "Space" ? " " : $k}] $code $vk $text $m
    } elseif {[string length $k] == 1} {
        Char $p $k $m
    } else {
        return -code error -errorcode {ZTCL BROWSER KEY} "bad key \"$k\": must be one character or one of [Must [dict keys $keys]]"
    }
    return
}

# Matches a value with a glob pattern or a regexp, in any part of the
# value.
proc ::ztcl::browser::Match {mode pattern value} {
    if {$mode eq "-regexp"} {return [regexp -- $pattern $value]}
    string match *$pattern* $value
}

# ztcl::browser expect PAGE KIND ARG ?-glob|-regexp? ?-timeout MS?
proc ::ztcl::browser::expect {p kind arg args} {
    variable find
    variable page
    Get $p
    set mode -glob
    set rest {}
    foreach a $args {
        if {$a in {-glob -regexp} && ![llength $rest]} {set mode $a} else {lappend rest $a}
    }
    set ms [Timeout "expect $kind" $rest]
    if {$mode eq "-regexp" && [catch {regexp -- $arg ""} msg]} {
        return -code error -errorcode {ZTCL BROWSER PATTERN} $msg
    }
    set what "expect $kind \"$arg\""
    switch -- $kind {
        text {
            return [lindex [Poll $p $what $ms {
                set v [Js $p {document.body ? document.body.innerText : ""}]
                list [Match $mode $arg $v] $v
            }] 0]
        }
        title - url {
            set js [expr {$kind eq "title" ? "document.title" : "location.href"}]
            return [lindex [Poll $p $what $ms {
                set v [Js $p $js]
                list [Match $mode $arg $v] $v
            }] 0]
        }
        visible {
            Poll $p $what $ms {
                list [Js $p "$find\([Str $arg]\) !== null"] ""
            }
            return
        }
        gone {
            Poll $p $what $ms {
                set v [Js $p "(function(){var e=$find\([Str $arg]\);return e ? String(e.innerText||e.value||e.tagName) : null;})()"]
                list [expr {$v eq ""}] $v
            }
            return
        }
        console {
            return [lindex [Poll $p $what $ms {
                Drain $p
                set log [dict get $page($p) console]
                set hit ""
                set near ""
                for {set i [dict get $page($p) mark]} {$i < [llength $log]} {incr i} {
                    set text [lindex $log $i 1]
                    set near $text
                    if {[Match $mode $arg $text]} {
                        dict set page($p) mark [expr {$i + 1}]
                        set hit [list 1 $text]
                        break
                    }
                }
                expr {$hit ne "" ? $hit : [list 0 $near]}
            }] 0]
        }
        default {
            return -code error -errorcode {ZTCL BROWSER EXPECT} "bad kind \"$kind\": must be console, gone, text, title, url, or visible"
        }
    }
}

# ztcl::browser eval PAGE EXPRESSION
proc ::ztcl::browser::eval {p expr} {
    Js $p $expr
}

# ztcl::browser text PAGE ?TARGET? ?-timeout MS?
proc ::ztcl::browser::text {p args} {
    Get $p
    if {[llength $args] & 1} {
        set ms [Timeout text [lrange $args 1 end]]
        return [dict get [Locate $p [lindex $args 0] $ms] text]
    }
    Timeout text $args
    Js $p {document.body ? document.body.innerText : ""}
}

# ztcl::browser shot PAGE FILE ?TARGET? ?-timeout MS?
proc ::ztcl::browser::shot {p file args} {
    variable find
    Get $p
    if {[llength $args] & 1} {
        set target [lindex $args 0]
        Locate $p $target [Timeout shot [lrange $args 1 end]]
        set r [Js $p "(function(){var r=$find\([Str $target]\).getBoundingClientRect();return {x:r.left+scrollX,y:r.top+scrollY,w:r.width,h:r.height};})()"]
        set clip [ztcl::json object x [dict get $r x] y [dict get $r y] width [dict get $r w] height [dict get $r h] scale 1]
        Png $p $file [ztcl::json object format [Str png] clip $clip captureBeyondViewport true]
        return
    }
    Timeout shot $args
    Png $p $file {{"format":"png"}}
    return
}

# ztcl::browser viewport PAGE WIDTH HEIGHT ?SCALE?
proc ::ztcl::browser::viewport {p width height {scale 1}} {
    Get $p
    foreach v [list $width $height] {
        if {![string is integer -strict $v] || $v < 1} {
            return -code error -errorcode {ZTCL BROWSER OPTION} "expected a size in pixels but got \"$v\""
        }
    }
    if {![string is double -strict $scale] || $scale <= 0} {
        return -code error -errorcode {ZTCL BROWSER OPTION} "expected a scale above 0 but got \"$scale\""
    }
    Call [Get $p] Emulation.setDeviceMetricsOverride \
        [ztcl::json object width $width height $height deviceScaleFactor $scale mobile false]
    return
}

# ztcl::browser console PAGE ?PATTERN?
proc ::ztcl::browser::console {p {pattern *}} {
    variable page
    Get $p
    Sleep 0
    Drain $p
    set out {}
    foreach m [dict get $page($p) console] {
        if {[string match $pattern [lindex $m 1]]} {lappend out $m}
    }
    return $out
}

# ztcl::browser wait MS
proc ::ztcl::browser::wait {ms} {
    Sleep [Ms $ms]
    return
}

# ztcl::browser parallel SCRIPT ?SCRIPT ...?
# Runs each script as the body of a proc in its own coroutine, and waits
# in the event loop until all end. Gives the list of their results, or
# the error of the first script that failed.
proc ::ztcl::browser::parallel {args} {
    variable seq
    set key par[incr seq]
    upvar #0 ::ztcl::browser::$key st
    set st [dict create left [llength $args]]
    set i 0
    foreach script $args {
        coroutine ::ztcl::browser::$key,$i ::ztcl::browser::Worker $key $i $script
        incr i
    }
    while {[dict get $st left] > 0} {Await $key ""}
    set out {}
    set err ""
    for {set j 0} {$j < $i} {incr j} {
        lassign [dict get $st $j] code r o
        if {$code == 1 && $err eq ""} {set err [list $r $o]}
        lappend out $r
    }
    unset st
    if {$err ne ""} {
        lassign $err r o
        return -options [dict remove $o -level] $r
    }
    return $out
}

proc ::ztcl::browser::Worker {key i script} {
    upvar #0 ::ztcl::browser::$key st
    set code [catch {apply [list {} $script ::]} r o]
    dict set st $i [list $code $r $o]
    dict incr st left -1
    Notify $key
}

# A script that ends with exit stops the pool, so that no browser stays.
catch {trace add execution exit enter {apply {args {catch {::ztcl::browser::pool stop}}}}}

package provide ztcl::browser 1.0
