# Copyright (c) 2026 Jeremy Collins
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
# parallel starts its scripts in order, and at most -max of them run at
# one time. Each other script is only its text until one ends, so the
# memory follows -max and not the count of the scripts. -max is no more
# than -poolmax less the pages that are open at the call, so a script
# with one page has a browser and does not wait for one.
#
# A violation of the Content-Security-Policy is an event of the domain
# Audits. Drain puts it with the console messages, with the type csp.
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
    # The parameters of Target.createBrowserContext. src/lib/mcpbrowse.tcl
    # adds a proxy of its own for the context of the page.
    variable context {{"disposeOnDetach":true}}
    variable subcommands {configure pool open close goto click type key expect eval text shot viewport console wait parallel test page suite report}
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

proc ::ztcl::browser::Kill {pid {watch {}}} {
    ::ztcl::cdp::Stop $pid $watch
}

proc ::ztcl::browser::Chrome {} {
    variable cfg
    set chrome [dict get $cfg -chromium]
    # -chromium is one path, which can have a space (#2387); auto_execok
    # gives a command as a list.
    if {$chrome ne ""} {return [list $chrome]}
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
    set inst($id) [dict create state starting tok "" pid 0 watch {} uses 0 since [clock milliseconds]]
    set t0 [clock milliseconds]
    if {[catch {
        set chrome [Chrome]
        set profile [::ztcl::cdp::TempDir]
        if {[catch {::ztcl::cdp::Start $chrome [dict get $cfg -args] $profile} r]} {
            catch {file delete -force $profile}
            return -code error -errorcode {ZTCL BROWSER LAUNCH} "cannot start \"[join $chrome]\": $r"
        }
        lassign $r pid watch
        dict set inst($id) pid $pid
        dict set inst($id) watch $watch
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
            Kill $pid $watch
            catch {file delete -force $profile}
            return -code error -errorcode {ZTCL BROWSER LAUNCH} "the browser gave no debug port in $ms ms"
        }
        set tok [::ztcl::cdp::Adopt $pid $profile $port $path $ms $watch]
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
    set watch [dict get $inst($id) watch]
    unset inst($id)
    if {$tok ne "" && [info exists ${tok}(ws)]} {
        catch {trace remove variable $tok write [list ::ztcl::browser::OnWrite $tok]}
        if {[info exists ${tok}(closed)]} {
            # The process is gone: close only the connection and delete
            # the profile.
            catch {ztcl::websocket close [set ${tok}(ws)]}
            Kill $pid $watch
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
        Kill $pid $watch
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

# The text of a violation of the Content-Security-Policy: the directive,
# what the browser blocked, and the place in the source.
proc ::ztcl::browser::Csp {v} {
    if {[dict exists $v blockedURL] && [dict get $v blockedURL] ne ""} {
        set what [dict get $v blockedURL]
    } else {
        # kInlineViolation gives inline, and kWasmEvalViolation gives
        # wasm-eval.
        set what [regsub {^k(.*?)(Violation)?$} [dict get $v contentSecurityPolicyViolationType] {\1}]
        set what [string tolower [regsub -all {([a-z])([A-Z])} $what {\1-\2}]]
    }
    set out "[dict get $v violatedDirective] [expr {[dict get $v isReportOnly] ? "reported" : "blocked"}] $what"
    if {[dict exists $v sourceCodeLocation url]} {
        # The protocol counts the lines from 0.
        append out " at [dict get $v sourceCodeLocation url]:[expr {[dict get $v sourceCodeLocation lineNumber] + 1}]"
    }
    return $out
}

# Moves the console messages, the exceptions, the violations of the
# Content-Security-Policy, and the count of load events from the event
# queue of the page to the page, and drops the other events.
proc ::ztcl::browser::Drain {p} {
    variable page
    set target [Get $p]
    set d $page($p)
    foreach e [ztcl::cdp::Take $target] {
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
            Audits.issueAdded {
                if {[dict exists $params issue details contentSecurityPolicyIssueDetails]} {
                    dict lappend d console [list csp [Csp [dict get $params issue details contentSecurityPolicyIssueDetails]]]
                }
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

# Gives the time limit of a wait: its -timeout, or -timeout of
# configure, and no more than the time to the deadline of its test.
proc ::ztcl::browser::Timeout {cmd arglist} {
    variable cfg
    set ms [Ms [dict get [Opts $cmd [list -timeout [dict get $cfg -timeout]] $arglist] -timeout]]
    set end [Deadline]
    if {$end ne ""} {set ms [expr {max(0, min($ms, $end - [clock milliseconds]))}]}
    return $ms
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
    variable context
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
        set ctx [dict get [Call $tok Target.createBrowserContext $context] browserContextId]
        set t [Call $tok Target.createTarget [ztcl::json object url [Str about:blank] browserContextId [Str $ctx]]]
        set s [Call $tok Target.attachToTarget [ztcl::json object targetId [Str [dict get $t targetId]] flatten true]]
        set target $tok/[dict get $s sessionId]
        Call $target Page.enable
        Call $target Runtime.enable
        # The domain Audits is experimental: a browser with no such
        # domain gives no csp messages.
        catch {Call $target Audits.enable}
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
    catch {ztcl::cdp::Take [dict get $d target]}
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
    set end [expr {[clock milliseconds] + $ms}]
    # Page.navigate answers when the server answers, so the time limit
    # covers it too.
    if {[catch {Call $target Page.navigate [ztcl::json object url [Str $url]] [expr {max(1, $ms)}]} r o]} {
        if {[dict get $o -errorcode] eq {ZTCL CDP TIMEOUT}} {
            # Stop the load, so that the page answers Fail at once.
            catch {Call $target Page.stopLoading {{}} 1000}
            Fail $p "goto \"$url\"" $ms ""
        }
        return -options $o $r
    }
    if {[dict exists $r errorText] && [dict get $r errorText] ne ""} {
        return -code error -errorcode {ZTCL BROWSER NAVIGATE} "$url: [dict get $r errorText]"
    }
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

# ztcl::browser expect PAGE KIND ARG ?-glob|-regexp? ?-in TARGET? ?-timeout MS?
# With -in, `expect text` matches the text of the element of TARGET (a
# CSS selector or visible text), not the text of the whole body.
proc ::ztcl::browser::expect {p kind arg args} {
    variable find
    variable page
    Get $p
    set mode -glob
    set in ""
    set rest {}
    for {set i 0} {$i < [llength $args]} {incr i} {
        set a [lindex $args $i]
        if {$a in {-glob -regexp} && ![llength $rest]} {
            set mode $a
        } elseif {$a eq "-in" && ![llength $rest]} {
            if {$i + 1 >= [llength $args]} {
                return -code error -errorcode {ZTCL BROWSER OPTION} "missing value for option \"-in\""
            }
            set in [lindex $args [incr i]]
        } else {
            lappend rest $a
        }
    }
    if {$in ne "" && $kind ne "text"} {
        return -code error -errorcode {ZTCL BROWSER OPTION} "-in works only with the kind text"
    }
    set ms [Timeout "expect $kind" $rest]
    if {$mode eq "-regexp" && [catch {regexp -- $arg ""} msg]} {
        return -code error -errorcode {ZTCL BROWSER PATTERN} $msg
    }
    set what "expect $kind \"$arg\""
    switch -- $kind {
        text {
            if {$in ne ""} {
                append what " in \"$in\""
                set js "(function(){var e=$find\([Str $in]\);return e ? String(e.innerText||e.value||'') : null;})()"
                return [lindex [Poll $p $what $ms {
                    set v [Js $p $js]
                    list [expr {$v ne "" && [Match $mode $arg $v]}] $v
                }] 0]
            }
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

# ztcl::browser parallel ?-max N? SCRIPT ?SCRIPT ...?
# Runs each script as the body of a proc in its own coroutine, at most
# -max at one time, and waits in the event loop until all end. Gives the
# list of their results, or the error of the first script that failed.
proc ::ztcl::browser::parallel {args} {
    variable cfg
    variable page
    variable seq
    set max [dict get $cfg -poolmax]
    if {[lindex $args 0] eq "-max"} {
        if {[llength $args] < 3} {
            return -code error -errorcode {TCL WRONGARGS} {wrong # args: should be "ztcl::browser parallel ?-max n? script ?script ...?"}
        }
        set n [lindex $args 1]
        if {![string is integer -strict $n] || $n < 1} {
            return -code error -errorcode {ZTCL BROWSER OPTION} "expected a count of 1 or more for -max but got \"$n\""
        }
        set max [expr {min($n, $max)}]
        set args [lrange $args 2 end]
    }
    if {[llength $args] == 1} {
        set heads [Heads [lindex $args 0]]
        if {[llength $heads] && ![llength [lsearch -all -not -exact $heads test]]} {
            tailcall ::ztcl::browser::ParallelTests $max [lindex $args 0]
        }
    }
    set max [expr {max(1, min($max, [dict get $cfg -poolmax] - [array size page]))}]
    set key par[incr seq]
    upvar #0 ::ztcl::browser::$key st
    set n [llength $args]
    set st [dict create left $n]
    set i 0
    while {[set left [dict get $st left]] > 0} {
        # The scripts that run now are the started ones less the ended
        # ones. A script can end before coroutine returns.
        if {$i < $n && $i - ($n - $left) < $max} {
            coroutine ::ztcl::browser::$key,$i ::ztcl::browser::Worker $key $i [lindex $args $i]
            incr i
        } else {
            Await $key ""
        }
    }
    set out {}
    set err ""
    for {set j 0} {$j < $i} {incr j} {
        lassign [dict get $st $j] code r o
        if {$code == 1 && $err eq ""} {set err [list $r $o]}
        lappend out $r
    }
    unset st
    unset -nocomplain ::ztcl::browser::sig($key)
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

# ---- The test language ----
#
# test, page, parallel, suite, and report make a block language on the
# page commands. The bodies of test, page, and suite run in a new frame
# whose namespace is ::ztcl::browser::dsl. There, goto, click, type, key,
# expect, eval, text, shot, viewport, console, and wait are procs with no
# PAGE argument: each one finds the current page of its coroutine, the
# top of dslpage([info coroutine]). Commands that are not in that
# namespace resolve in the global namespace. The new frame has a link to
# each variable of the caller (upvar), so a body reads and sets the
# variables of its caller. A page in a body of the namespace runs its
# body in the same frame (uplevel). A test of parallel runs in its own
# coroutine, so it gets a copy of the variables of the script of
# parallel.
#
# Each test makes a record: name, status (pass or fail), ms, message,
# shot, and console. A failed page block puts a screenshot and its
# console lines in the record of the test of its coroutine before it
# closes the page. report counts the records.

namespace eval ::ztcl::browser {
    # results: the list of the records, in order.
    variable results {}
    # dslpage(CO): the stack of the pages of coroutine CO.
    variable dslpage
    array set dslpage {}
    # dsltest(CO): the stack of the tests of coroutine CO. Each element
    # is a dict: name, deadline, timeout, shot, console.
    variable dsltest
    array set dsltest {}
    # collect(CO): the tests that test adds in place of a run, while
    # parallel reads its script in coroutine CO.
    variable collect
    array set collect {}
}

namespace eval ::ztcl::browser::dsl {
    foreach c {goto click type key expect eval text shot viewport console} {
        proc $c {args} "tailcall ::ztcl::browser::$c \[::ztcl::browser::Cur $c\] {*}\$args"
    }
    foreach c {wait test page parallel suite report configure pool} {
        proc $c {args} "tailcall ::ztcl::browser::$c {*}\$args"
    }
    unset c
}

# So that "namespace import ztcl::browser" makes the command browser.
namespace eval ::ztcl {namespace export browser}

# Gives the current page of the coroutine, or an error for a page
# command outside a page block.
proc ::ztcl::browser::Cur {cmd} {
    variable dslpage
    set co [info coroutine]
    if {![info exists dslpage($co)] || ![llength $dslpage($co)]} {
        return -code error -errorcode {ZTCL BROWSER PAGE} "$cmd: no page: use $cmd in the body of page"
    }
    lindex $dslpage($co) end
}

# Gives the deadline of the innermost test of the coroutine with a
# -timeout, or an empty string.
proc ::ztcl::browser::Deadline {} {
    variable dsltest
    set co [info coroutine]
    if {![info exists dsltest($co)]} {return ""}
    foreach t [lreverse $dsltest($co)] {
        if {[dict get $t deadline] ne ""} {return [dict get $t deadline]}
    }
    return ""
}

# Gives the variables of the caller of the caller of Vars, for Link: the
# list "global NAME QUALIFIED ..." at level 0, else "up NAME ..." for
# MODE up and "copy NAME {s VALUE}|{a LIST} ..." for MODE copy.
proc ::ztcl::browser::Vars {mode} {
    set names [uplevel 2 {info vars}]
    if {[uplevel 2 {info level}] == 0} {
        set out {}
        foreach n $names {lappend out $n [uplevel 2 [list namespace which -variable $n]]}
        return [list global $out]
    }
    if {$mode eq "up"} {return [list up $names]}
    set out {}
    foreach n $names {
        if {[uplevel 2 [list array exists $n]]} {
            lappend out $n [list a [uplevel 2 [list array get $n]]]
        } elseif {[uplevel 2 [list info exists $n]]} {
            lappend out $n [list s [uplevel 2 [list set $n]]]
        }
    }
    return [list copy $out]
}

# The first command of each body: makes the variables of VARS in the
# frame of the body. LEVEL is the count of frames from the body up to the
# caller, for the mode up.
proc ::ztcl::browser::Link {vars level} {
    lassign $vars mode data
    switch -- $mode {
        global {foreach {n q} $data {uplevel 1 [list upvar #0 $q $n]}}
        up {foreach n $data {uplevel 1 [list upvar $level $n $n]}}
        copy {
            foreach {n v} $data {
                lassign $v kind value
                if {$kind eq "a"} {uplevel 1 [list array set $n $value]} else {uplevel 1 [list set $n $value]}
            }
        }
    }
}

# The lambda of a body. Link is on the first line of the body, so the
# line numbers of an error are the line numbers of the body.
proc ::ztcl::browser::Lambda {body} {
    list {__vars __level} "::ztcl::browser::Link \$__vars \$__level;unset __vars __level;$body" ::ztcl::browser::dsl
}

# Splits a script into its commands and gives the first word of each,
# with no empty command and no comment.
proc ::ztcl::browser::Heads {script} {
    set out {}
    set cmd ""
    foreach piece [split $script "\n;"] {
        append cmd $piece
        if {![info complete $cmd]} {
            append cmd "\n"
            continue
        }
        if {[regexp {^\s*([^\s#]\S*)} $cmd - head]} {lappend out $head}
        set cmd ""
    }
    return $out
}

proc ::ztcl::browser::Line {r} {
    set msg [dict get $r message]
    if {[dict get $r status] eq "pass"} {return "ok [dict get $r name] ([dict get $r ms] ms)"}
    set lines [split $msg \n]
    set out "FAIL [dict get $r name]: [lindex $lines 0]"
    foreach l [lrange $lines 1 end] {append out "\n    $l"}
    if {[dict get $r shot] ne "" && [string first [dict get $r shot] $msg] < 0} {
        append out "\n    screenshot: [dict get $r shot]"
    }
    foreach m [lrange [dict get $r console] end-9 end] {append out "\n    console: [join $m { }]"}
    return $out
}

# Runs one test and gives its record. LEVEL is the count of frames from
# RunTest up to the caller of test.
proc ::ztcl::browser::RunTest {name opts body vars level} {
    variable dsltest
    set co [info coroutine]
    set ms [dict get $opts -timeout]
    set t0 [clock milliseconds]
    lappend dsltest($co) [dict create name $name timeout $ms \
        deadline [expr {$ms eq "" ? "" : $t0 + $ms}] shot "" console {}]
    set code [catch {apply [Lambda $body] $vars [expr {$level + 1}]} r o]
    set took [expr {[clock milliseconds] - $t0}]
    set top [lindex $dsltest($co) end]
    set dsltest($co) [lrange $dsltest($co) 0 end-1]
    if {![llength $dsltest($co)]} {unset dsltest($co)}
    set rec [dict create name $name status pass ms $took message "" shot "" console {}]
    if {$code == 1} {
        if {$ms ne "" && $took >= $ms} {set r "over the time limit of $ms ms: $r"}
        dict set rec status fail
        dict set rec message $r
        dict set rec shot [dict get $top shot]
        dict set rec console [dict get $top console]
    } elseif {$ms ne "" && $took > $ms} {
        dict set rec status fail
        dict set rec message "over the time limit of $ms ms: $took ms"
    }
    return $rec
}

# ztcl::browser test NAME ?-timeout MS? BODY
proc ::ztcl::browser::test {name args} {
    variable collect
    variable results
    if {![llength $args]} {
        return -code error -errorcode {TCL WRONGARGS} {wrong # args: should be "ztcl::browser test name ?-timeout ms? body"}
    }
    set body [lindex $args end]
    set opts [Opts test {-timeout {}} [lrange $args 0 end-1]]
    if {[dict get $opts -timeout] ne ""} {Ms [dict get $opts -timeout]}
    set co [info coroutine]
    if {[info exists collect($co)]} {
        lappend collect($co) [list $name $opts $body [Vars copy]]
        return
    }
    set rec [RunTest $name $opts $body [Vars up] 2]
    lappend results $rec
    puts [Line $rec]
    expr {[dict get $rec status] eq "pass"}
}

# ztcl::browser page URL ?-size WxH? BODY
proc ::ztcl::browser::page {url args} {
    variable dslpage
    variable dsltest
    variable cfg
    variable seq
    if {![llength $args]} {
        return -code error -errorcode {TCL WRONGARGS} {wrong # args: should be "ztcl::browser page url ?-size WIDTHxHEIGHT? body"}
    }
    set body [lindex $args end]
    set o [Opts page {-size 1280x800} [lrange $args 0 end-1]]
    set p [open $url -size [dict get $o -size]]
    set co [info coroutine]
    lappend dslpage($co) $p
    if {[uplevel 1 {namespace current}] eq "::ztcl::browser::dsl"} {
        set code [catch {uplevel 1 $body} r o]
    } else {
        set code [catch {apply [Lambda $body] [Vars up] 2} r o]
    }
    if {$code == 1 && [info exists dsltest($co)] && [dict get [lindex $dsltest($co) end] shot] eq ""} {
        set ec [dict get $o -errorcode]
        set shot ""
        if {[lrange $ec 0 2] eq {ZTCL BROWSER TIMEOUT}} {
            set shot [lindex $ec 3]
        } else {
            catch {
                if {[dict get $cfg -shotdir] eq ""} {dict set cfg -shotdir [::ztcl::cdp::TempDir]}
                set path [file join [dict get $cfg -shotdir] fail-[incr seq].png]
                Png $p $path {{"format":"png"}}
                set shot $path
            }
        }
        set lines {}
        catch {set lines [console $p]}
        set top [lindex $dsltest($co) end]
        dict set top shot $shot
        dict set top console $lines
        lset dsltest($co) end $top
    }
    set dslpage($co) [lrange $dslpage($co) 0 end-1]
    if {![llength $dslpage($co)]} {unset dslpage($co)}
    if {[catch {close $p} cr co2] && $code != 1} {return -options $co2 $cr}
    if {$code == 1} {return -options [dict remove $o -level] $r}
    dict incr o -level
    return -options $o $r
}

# parallel with one script whose commands are each test: runs the tests
# at the same time, at most MAX of them, and gives the list of 1 (pass) and 0 (fail).
proc ::ztcl::browser::ParallelTests {max script} {
    variable collect
    variable results
    set co [info coroutine]
    set collect($co) {}
    set code [catch {apply [Lambda $script] [Vars up] 2} r o]
    set tests $collect($co)
    unset collect($co)
    if {$code == 1} {return -options [dict remove $o -level] $r}
    set scripts {}
    foreach t $tests {
        lassign $t name opts body vars
        lappend scripts [list ::ztcl::browser::RunTest $name $opts $body $vars 1]
    }
    set out {}
    foreach rec [parallel -max $max {*}$scripts] {
        lappend results $rec
        puts [Line $rec]
        lappend out [expr {[dict get $rec status] eq "pass"}]
    }
    return $out
}

# ztcl::browser report ?-json FILE? ?-exit BOOLEAN?
proc ::ztcl::browser::report {args} {
    variable results
    set o [Opts report [list -json {} -exit [expr {[info script] ne ""}]] $args]
    if {![string is boolean -strict [dict get $o -exit]]} {
        return -code error -errorcode {ZTCL BROWSER OPTION} "expected a boolean for -exit but got \"[dict get $o -exit]\""
    }
    set pass 0
    set fail 0
    set items {}
    foreach r $results {
        if {[dict get $r status] eq "pass"} {incr pass} else {incr fail}
        set lines [lmap m [dict get $r console] {ztcl::json array [Str [lindex $m 0]] [Str [lindex $m 1]]}]
        lappend items [ztcl::json object name [Str [dict get $r name]] status [Str [dict get $r status]] \
            ms [dict get $r ms] message [Str [dict get $r message]] screenshot [Str [dict get $r shot]] \
            console [ztcl::json array {*}$lines]]
    }
    puts "$pass pass, $fail fail"
    if {[dict get $o -json] ne ""} {
        set f [::open [dict get $o -json] w]
        fconfigure $f -encoding utf-8
        puts $f [ztcl::json object pass $pass fail $fail tests [ztcl::json array {*}$items]]
        ::close $f
    }
    if {[dict get $o -exit]} {
        # The trace on exit stops the pool.
        exit [expr {$fail > 0}]
    }
    return [dict create pass $pass fail $fail]
}

# ztcl::browser suite ?-json FILE? ?-exit BOOLEAN? BODY
proc ::ztcl::browser::suite {args} {
    variable results
    if {![llength $args]} {
        return -code error -errorcode {TCL WRONGARGS} {wrong # args: should be "ztcl::browser suite ?-json file? ?-exit boolean? body"}
    }
    set rest [lrange $args 0 end-1]
    Opts suite {-json {} -exit 0} $rest
    set results {}
    set t0 [clock milliseconds]
    if {[catch {apply [Lambda [lindex $args end]] [Vars up] 2} r]} {
        set rec [dict create name suite status fail ms [expr {[clock milliseconds] - $t0}] message $r shot "" console {}]
        lappend results $rec
        puts [Line $rec]
    }
    report {*}$rest
}

# A script that ends with exit stops the pool, so that no browser stays.
catch {trace add execution exit enter {apply {args {catch {::ztcl::browser::pool stop}}}}}

package provide ztcl::browser 1.0
