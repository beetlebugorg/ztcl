# The import families info, location, motion, and audio of
# ztcl::wasm::host: the device APIs of a phone for a WebAssembly module.
# wit/device/*.wit has the interfaces (the package ztcl:device@0.1.0),
# and docs/modules/wasm-device.md the guide.
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Each import calls the Tcl command of its feature in the interpreter of
# the host: ztcl::device (info), ztcl::location, ztcl::motion, and
# ztcl::audio. So a family exists only when the host has the capability
# of its command, and the permissions of the OS, the fake host of
# --fake-device, and the errors are those of the command.
#
# A handle of a module maps to a handle of the command. The script of
# the command is `Fire`, which keeps the reading as the event of the
# instance and calls the export `app_event(callback)` of the module, or
# gives the event to the `deliver` prefix of an embedder. A
# handle that ends at its first event (`request`, `get`, `play`) or at
# an error ends in the module too. The grant limits the live handles of
# a family (-handles, 16 by default) and, for audio, the bytes of a
# sound (-max-bytes, 16 MiB by default).

namespace eval ::ztcl::wasm::host::device {
    # ctx,family,handle -> the handle of the command.
    variable handles
    array set handles {}
    # ctx -> the last handle of the instance.
    variable last
    array set last {}
    # ctx -> the dict of the reading of the event that runs.
    variable event
    array set event {}
    # The command and the capability of each family.
    variable cmds {
        info {::ztcl::device device}
        location {::ztcl::location location}
        motion {::ztcl::motion sensors}
        audio {::ztcl::audio audio}
    }
    # A command prefix of the embedder for each event, or "" to call
    # `app_event` at once. It gets the context, the callback, and the
    # reading, and calls `Deliver` with them now or later. ztk sets it,
    # so a reading that comes while the module runs waits in its queue.
    variable deliver ""
    # The names of the enums of the WIT files, in order.
    variable enums {
        battery-status {charging full unplugged unknown}
        network-kind {wifi cellular ethernet none}
        haptic-kind {light medium heavy success warning error}
        watched {battery network}
        permission-state {granted denied undetermined}
        accuracy {best balanced low}
        kind {accelerometer gyroscope rotation heading}
        session {ambient playback solo}
    }
}

# The grant of a family: its options, checked.
proc ::ztcl::wasm::host::device::Gate {family opts} {
    variable cmds
    lassign [dict get $cmds $family] cmd cap
    if {[info commands $cmd] eq ""} {
        return -code error -errorcode [list ZTCL WASM GRANT $family] "the import family $family needs the capability $cap"
    }
    set g [dict create -handles 16]
    if {$family eq "audio"} { dict set g -max-bytes 16777216 }
    dict for {k v} $opts {
        if {![dict exists $g $k]} {
            return -code error -errorcode [list ZTCL WASM GRANT $family] "bad option \"$k\" of the family $family: must be [join [lsort [dict keys $g]] {, or }]"
        }
        if {![string is entier -strict $v] || $v < 0} {
            return -code error -errorcode [list ZTCL WASM GRANT $family] "bad value \"$v\" of $k: must be a count"
        }
        dict set g $k $v
    }
    return $g
}

# An error code of the table for an errorcode of a command.
proc ::ztcl::wasm::host::device::Code {ec} {
    switch -- [lindex $ec 2] {
        UNAVAILABLE { return unavailable }
        VALUE { return args }
        HANDLE { return handle }
    }
    if {[lindex $ec 0] eq "TCL"} { return args }
    return failed
}

# The name of the value v of the enum e, or the error `args`.
proc ::ztcl::wasm::host::device::Name {e v} {
    variable enums
    set names [dict get $enums $e]
    if {![string is entier -strict $v] || $v < 0 || $v >= [llength $names]} {
        ::ztcl::wasm::host::Fail args "bad $e $v: must be 0 to [expr {[llength $names] - 1}]"
    }
    return [lindex $names $v]
}

# The number of the name n in the enum e.
proc ::ztcl::wasm::host::device::Number {e n} {
    variable enums
    return [lsearch -exact [dict get $enums $e] $n]
}

# Starts a handle of the family: `start` is a command prefix that gets
# the script of the events and gives the handle of the command. `once`
# is 1 for a handle that ends at its first event. Gives the handle of
# the module.
proc ::ztcl::wasm::host::device::Open {ctx family cb once start} {
    variable handles; variable last
    set g [::ztcl::wasm::host::Grant $ctx $family]
    if {[llength [array names handles $ctx,$family,*]] >= [dict get $g -handles]} {
        ::ztcl::wasm::host::Fail limit "the module has [dict get $g -handles] handles of $family, the most of the grant"
    }
    set w [::ztcl::wasm::host::Inst $ctx]
    if {$cb != 0 && [lsearch -exact -index 0 [ztcl::wasm exports $w] app_event] < 0} {
        ::ztcl::wasm::host::Fail state "the module has no export app_event for the callback $cb"
    }
    if {![info exists last($ctx)]} { set last($ctx) 0 }
    set h [incr last($ctx)]
    set handles($ctx,$family,$h) [{*}$start [list ::ztcl::wasm::host::device::Fire $ctx $family $h $once $cb]]
    return $h
}

# The script of the events of a handle: the reading d is the event of the
# instance while `app_event(cb)` runs.
proc ::ztcl::wasm::host::device::Fire {ctx family h once cb d} {
    variable handles; variable deliver
    if {![info exists handles($ctx,$family,$h)]} return
    # The command ended this handle: the module handle ends too.
    if {$once || [dict exists $d error]} { unset handles($ctx,$family,$h) }
    if {$cb == 0} return
    if {$deliver ne ""} {
        {*}$deliver $ctx $cb $d
        return
    }
    Deliver $ctx $cb $d
}

# Calls `app_event(cb)` of the module with the reading d as its event.
# `call` is a command prefix that gets the callback, such as the caller
# of an embedder that never enters the module two times; by default it
# is `ztcl::wasm call INSTANCE app_event`.
proc ::ztcl::wasm::host::device::Deliver {ctx cb d {call ""}} {
    variable event
    if {$call eq ""} { set call [list ztcl::wasm call [::ztcl::wasm::host::Inst $ctx] app_event] }
    set event($ctx) $d
    try {
        {*}$call $cb
    } finally {
        unset -nocomplain event($ctx)
    }
}

# The handle of the command for the handle h of the module, or "" for a
# handle that ended.
proc ::ztcl::wasm::host::device::Lookup {ctx family h} {
    variable handles; variable last
    if {[info exists handles($ctx,$family,$h)]} { return $handles($ctx,$family,$h) }
    if {![string is entier -strict $h] || $h <= 0 || ![info exists last($ctx)] || $h > $last($ctx)} {
        ::ztcl::wasm::host::Fail handle "no handle $h"
    }
    return ""
}

# Ends the handle h of the module with the command `cancel` (or `stop`).
proc ::ztcl::wasm::host::device::Cancel {ctx family sub h} {
    variable handles; variable cmds
    set th [Lookup $ctx $family $h]
    if {$th ne ""} {
        unset handles($ctx,$family,$h)
        [lindex [dict get $cmds $family] 0] $sub $th
    }
    return 0
}

# The imports of the events, for each family.
proc ::ztcl::wasm::host::device::EventF64 {ctx ptr len} {
    variable event
    set key [::ztcl::wasm::host::Text $ctx $ptr $len 256]
    if {![info exists event($ctx)] || ![dict exists $event($ctx) $key]} { return NaN }
    set v [dict get $event($ctx) $key]
    if {![string is double -strict $v]} { return NaN }
    return [expr {double($v)}]
}

proc ::ztcl::wasm::host::device::EventStr {ctx ptr len buf cap} {
    variable event
    set key [::ztcl::wasm::host::Text $ctx $ptr $len 256]
    if {![info exists event($ctx)]} {
        ::ztcl::wasm::host::Fail state "no event runs: event_str reads the event in app_event"
    }
    if {![dict exists $event($ctx) $key]} {
        ::ztcl::wasm::host::Fail args "the event has no key \"$key\""
    }
    return [::ztcl::wasm::host::PutText $ctx $buf $cap [dict get $event($ctx) $key]]
}

# Ends each handle of the family for the instance.
proc ::ztcl::wasm::host::device::Release {ctx family} {
    variable handles; variable cmds; variable last; variable event
    set cmd [lindex [dict get $cmds $family] 0]
    set sub [expr {$family eq "audio" ? "stop" : "cancel"}]
    foreach key [array names handles $ctx,$family,*] {
        catch {$cmd $sub $handles($key)}
        unset handles($key)
    }
    if {[array names handles $ctx,*] eq ""} {
        unset -nocomplain last($ctx) event($ctx)
    }
}

# The procs of each family that the framework needs: gate, release, code,
# and the event readers (event_f64 has no error code: a key with no
# number gives NaN).
foreach family {info location motion audio} {
    namespace eval ::ztcl::wasm::host::$family {}
    proc ::ztcl::wasm::host::${family}::gate {opts} "::ztcl::wasm::host::device::Gate $family \$opts"
    proc ::ztcl::wasm::host::${family}::release {ctx} "::ztcl::wasm::host::device::Release \$ctx $family"
    proc ::ztcl::wasm::host::${family}::code {ec} {::ztcl::wasm::host::device::Code $ec}
    proc ::ztcl::wasm::host::${family}::event_str {ctx ptr len buf cap} {
        ::ztcl::wasm::host::device::EventStr $ctx $ptr $len $buf $cap
    }
}
unset family

# ---- info: ztcl::device ----

namespace eval ::ztcl::wasm::host::info {
    namespace path ::ztcl::wasm::host::device
}

proc ::ztcl::wasm::host::info::battery_level {ctx} {
    set level [dict get [ztcl::device battery] level]
    if {$level < 0} { ::ztcl::wasm::host::Fail unavailable "the battery has no level" }
    return $level
}

proc ::ztcl::wasm::host::info::battery_state {ctx} {
    return [Number battery-status [dict get [ztcl::device battery] state]]
}

proc ::ztcl::wasm::host::info::network_type {ctx} {
    return [Number network-kind [dict get [ztcl::device network] type]]
}

proc ::ztcl::wasm::host::info::network_flags {ctx} {
    set n [ztcl::device network]
    return [expr {[dict get $n connected] | 2 * [dict get $n metered] | 4 * [dict get $n constrained]}]
}

proc ::ztcl::wasm::host::info::vibrate {ctx ptr len} {
    set b [::ztcl::wasm::host::Bytes $ctx $ptr $len 256]
    if {[string length $b] % 4 != 0} { ::ztcl::wasm::host::Fail args "a pattern has 4 bytes for each time" }
    binary scan $b iu* times
    ztcl::device vibrate -pattern $times
    return 0
}

proc ::ztcl::wasm::host::info::haptic {ctx kind} {
    ztcl::device haptic [Name haptic-kind $kind]
    return 0
}

proc ::ztcl::wasm::host::info::watch {ctx what cb} {
    set w [Name watched $what]
    return [Open $ctx info $cb 0 [list apply {{w script} {ztcl::device watch $w -command $script}} $w]]
}

proc ::ztcl::wasm::host::info::cancel {ctx h} {
    return [Cancel $ctx info cancel $h]
}

proc ::ztcl::wasm::host::info::event_f64 {ctx ptr len} {
    return [EventF64 $ctx $ptr $len]
}

# ---- location: ztcl::location ----

namespace eval ::ztcl::wasm::host::location {
    namespace path ::ztcl::wasm::host::device
}

proc ::ztcl::wasm::host::location::permission {ctx} {
    return [Number permission-state [dict get [ztcl::location status] permission]]
}

proc ::ztcl::wasm::host::location::enabled {ctx} {
    return [dict get [ztcl::location status] enabled]
}

proc ::ztcl::wasm::host::location::request {ctx cb} {
    return [Open $ctx location $cb 1 {apply {{script} {ztcl::location request -command $script}}}]
}

proc ::ztcl::wasm::host::location::get {ctx acc timeout cb} {
    set opts [list -accuracy [Name accuracy $acc]]
    set timeout [::ztcl::wasm::host::U32 $timeout]
    if {$timeout > 0} { lappend opts -timeout $timeout }
    return [Open $ctx location $cb 1 [list apply {{opts script} {ztcl::location get {*}$opts -command $script}} $opts]]
}

proc ::ztcl::wasm::host::location::watch {ctx acc distance interval cb} {
    set opts [list -accuracy [Name accuracy $acc]]
    set distance [::ztcl::wasm::host::U32 $distance]
    set interval [::ztcl::wasm::host::U32 $interval]
    if {$distance > 0} { lappend opts -distance $distance }
    if {$interval > 0} { lappend opts -interval $interval }
    return [Open $ctx location $cb 0 [list apply {{opts script} {ztcl::location watch {*}$opts -command $script}} $opts]]
}

proc ::ztcl::wasm::host::location::cancel {ctx h} {
    return [Cancel $ctx location cancel $h]
}

proc ::ztcl::wasm::host::location::event_f64 {ctx ptr len} {
    return [EventF64 $ctx $ptr $len]
}

# ---- motion: ztcl::motion ----

namespace eval ::ztcl::wasm::host::motion {
    namespace path ::ztcl::wasm::host::device
}

proc ::ztcl::wasm::host::motion::has {ctx k} {
    return [ztcl::motion has [Name kind $k]]
}

proc ::ztcl::wasm::host::motion::watch {ctx k interval cb} {
    set k [Name kind $k]
    set interval [::ztcl::wasm::host::U32 $interval]
    return [Open $ctx motion $cb 0 [list apply {{k i script} {ztcl::motion watch $k -interval $i -command $script}} $k $interval]]
}

proc ::ztcl::wasm::host::motion::cancel {ctx h} {
    return [Cancel $ctx motion cancel $h]
}

proc ::ztcl::wasm::host::motion::event_f64 {ctx ptr len} {
    return [EventF64 $ctx $ptr $len]
}

# ---- audio: ztcl::audio ----

namespace eval ::ztcl::wasm::host::audio {
    namespace path ::ztcl::wasm::host::device
}

proc ::ztcl::wasm::host::audio::set_session {ctx s} {
    ztcl::audio session [Name session $s]
    return 0
}

proc ::ztcl::wasm::host::audio::play {ctx ptr len volume plays cb} {
    set g [::ztcl::wasm::host::Grant $ctx audio]
    set b [::ztcl::wasm::host::Bytes $ctx $ptr $len [dict get $g -max-bytes]]
    set plays [::ztcl::wasm::host::U32 $plays]
    return [Open $ctx audio $cb 1 [list apply {{b v p script} {
        ztcl::audio play -data $b -volume $v -loop $p -command $script
    }} $b $volume $plays]]
}

proc ::ztcl::wasm::host::audio::stop {ctx h} {
    return [Cancel $ctx audio stop $h]
}

proc ::ztcl::wasm::host::audio::set_volume {ctx h volume} {
    set th [Lookup $ctx audio $h]
    if {$th eq ""} { ::ztcl::wasm::host::Fail handle "the sound $h ended" }
    ztcl::audio volume $th $volume
    return 0
}

proc ::ztcl::wasm::host::audio::event_f64 {ctx ptr len} {
    return [EventF64 $ctx $ptr $len]
}

::ztcl::wasm::host::Family info ::ztcl::wasm::host::info {
    battery_level battery_state network_type network_flags vibrate haptic watch cancel event_f64 event_str
}
::ztcl::wasm::host::Family location ::ztcl::wasm::host::location {
    permission enabled request get watch cancel event_f64 event_str
}
::ztcl::wasm::host::Family motion ::ztcl::wasm::host::motion {
    has watch cancel event_f64 event_str
}
::ztcl::wasm::host::Family audio ::ztcl::wasm::host::audio {
    set_session play stop set_volume event_f64 event_str
}
