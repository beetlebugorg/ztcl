# The import family `vm` of ztcl::wasm::host: Linux guests of ztcl::vm
# for a WebAssembly module. wit/host/vm.wit has the interface.
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Each import is a call of `ztcl::vm` in the interpreter of the host, so
# a guest of a module counts toward the limits of `Interp.vm_host` with
# the guests of the host script: the count of guests, the CPUs, and the
# memory. The grant narrows what a module can ask for: the options of
# `create` it can give, the options that the host fixes, the count of
# guests, the time limit of `exec`, and a folder for snapshots. With no
# `-options`, a module can give no path of the host.
#
# `exec` blocks the interpreter until the agent of the guest answers:
# the event loop does not run, and no compute unit is used while it
# waits. Its time limit is the -timeout of `ztcl::vm exec`: the most
# milliseconds of a wait with no output from the guest.

namespace eval ::ztcl::wasm::host::vm {
    # ctx,handle -> the name of the guest of ztcl::vm.
    variable guests
    array set guests {}
    # ctx,handle -> the result of the last exec: exit, stdout, stderr.
    variable results
    array set results {}
    # ctx -> the last handle.
    variable last
    array set last {}
    variable states {created starting running pausing paused stopping stopped error}
}

proc ::ztcl::wasm::host::vm::gate {opts} {
    if {[info commands ::ztcl::vm] eq ""} {
        return -code error -errorcode {ZTCL WASM GRANT vm} "the import family vm needs the capability vm"
    }
    set g [dict create -options {-image -cpus -memory -cmdline -entropy -balloon -warm} \
        -fixed {} -guests 4 -timeout 30000 -snapshots "" -max-bytes 67108864]
    dict for {k v} $opts {
        if {![dict exists $g $k]} {
            return -code error -errorcode {ZTCL WASM GRANT vm} "bad option \"$k\" of the family vm: must be -fixed, -guests, -max-bytes, -options, -snapshots, or -timeout"
        }
        if {$k in {-guests -timeout -max-bytes} && (![string is integer -strict $v] || $v < 1)} {
            return -code error -errorcode {ZTCL WASM GRANT vm} "the value of $k must be an integer above 0: \"$v\""
        }
        dict set g $k $v
    }
    if {[llength [dict get $g -fixed]] % 2} {
        return -code error -errorcode {ZTCL WASM GRANT vm} "the value of -fixed must be a list of options and values"
    }
    foreach o {-snapshot -count} {
        if {$o in [dict get $g -options]} {
            return -code error -errorcode {ZTCL WASM GRANT vm} "the option $o of create is for restore: give -snapshots"
        }
    }
    return $g
}

# The name of an error code of ztcl::vm.
proc ::ztcl::wasm::host::vm::code {ec} {
    if {[lindex $ec 0] eq "ZTCL" && [lindex $ec 1] eq "VM"} {
        switch -- [lindex $ec 2] {
            UNAVAILABLE - ENTITLEMENT { return unavailable }
            LIMIT { return limit }
            TIMEOUT { return timeout }
            STATE { return state }
            NOFILE { return denied }
        }
    }
    if {[lindex $ec 0] eq "POSIX" && [lindex $ec 1] eq "EACCES"} { return denied }
    return failed
}

# The guest of handle h.
proc ::ztcl::wasm::host::vm::Guest {ctx h} {
    variable guests
    if {![info exists guests($ctx,$h)]} {
        ::ztcl::wasm::host::Fail handle "no guest with the handle $h"
    }
    return $guests($ctx,$h)
}

# Gives a new handle for the guest vm.
proc ::ztcl::wasm::host::vm::Add {ctx vm} {
    variable guests; variable last
    if {![info exists last($ctx)]} { set last($ctx) 0 }
    set h [incr last($ctx)]
    set guests($ctx,$h) $vm
    return $h
}

proc ::ztcl::wasm::host::vm::Count {ctx} {
    variable guests
    return [llength [array names guests $ctx,*]]
}

proc ::ztcl::wasm::host::vm::CheckCount {ctx g} {
    if {[Count $ctx] >= [dict get $g -guests]} {
        ::ztcl::wasm::host::Fail limit "the module has [Count $ctx] guests, the limit of the grant"
    }
}

# The path of the snapshot `name` in the folder of -snapshots.
proc ::ztcl::wasm::host::vm::SnapPath {ctx ptr len} {
    set g [::ztcl::wasm::host::Grant $ctx vm]
    set dir [dict get $g -snapshots]
    if {$dir eq ""} { ::ztcl::wasm::host::Fail denied "the grant has no folder for snapshots" }
    set name [::ztcl::wasm::host::Text $ctx $ptr $len 255]
    if {![regexp {^[A-Za-z0-9_][A-Za-z0-9._-]*$} $name]} {
        ::ztcl::wasm::host::Fail args "bad name of a snapshot \"$name\": use letters, digits, '.', '_', and '-'"
    }
    return $dir/$name
}

proc ::ztcl::wasm::host::vm::create {ctx ptr len} {
    set g [::ztcl::wasm::host::Grant $ctx vm]
    set words [::ztcl::wasm::host::Words $ctx $ptr $len [dict get $g -max-bytes]]
    if {[llength $words] % 2} { ::ztcl::wasm::host::Fail args "the options of create are not pairs of an option and a value" }
    set fixed [dict get $g -fixed]
    foreach {k v} $words {
        if {[dict exists $fixed $k]} { ::ztcl::wasm::host::Fail denied "the host fixes the option $k" }
        if {$k ni [dict get $g -options]} { ::ztcl::wasm::host::Fail denied "the grant does not permit the option $k" }
    }
    CheckCount $ctx $g
    return [Add $ctx [ztcl::vm create {*}$fixed {*}$words]]
}

proc ::ztcl::wasm::host::vm::start {ctx h} {
    ztcl::vm start [Guest $ctx $h]
    return 0
}

proc ::ztcl::wasm::host::vm::exec {ctx h argv argv_len stdin stdin_len timeout} {
    variable results
    set vm [Guest $ctx $h]
    set g [::ztcl::wasm::host::Grant $ctx vm]
    set max [dict get $g -max-bytes]
    set words [::ztcl::wasm::host::Words $ctx $argv $argv_len $max]
    if {![llength $words]} { ::ztcl::wasm::host::Fail args "exec needs a program" }
    set data [::ztcl::wasm::host::Bytes $ctx $stdin $stdin_len $max]
    set limit [dict get $g -timeout]
    if {$timeout < 0} { ::ztcl::wasm::host::Fail args "the timeout must be 0 or more" }
    if {$timeout == 0 || $timeout > $limit} { set timeout $limit }
    unset -nocomplain results($ctx,$h)
    # With no input, the program gets no -stdin: its input is empty.
    set in {}
    if {$data ne ""} { set in [list -stdin $data] }
    set r [ztcl::vm exec $vm -binary 1 {*}$in -timeout $timeout -- {*}$words]
    set results($ctx,$h) $r
    return 0
}

# The result of the last exec of the guest h.
proc ::ztcl::wasm::host::vm::Result {ctx h} {
    variable results
    Guest $ctx $h
    if {![info exists results($ctx,$h)]} {
        ::ztcl::wasm::host::Fail state "the guest has no result of exec"
    }
    return $results($ctx,$h)
}

proc ::ztcl::wasm::host::vm::exit_code {ctx h} {
    set code [dict get [Result $ctx $h] exit]
    # A signal is minus its number: give it as 256 plus the number.
    if {$code < 0} { return [expr {256 - $code}] }
    return $code
}

proc ::ztcl::wasm::host::vm::output {ctx h stream ptr cap} {
    switch -- $stream {
        1 { set key stdout }
        2 { set key stderr }
        default { ::ztcl::wasm::host::Fail args "bad stream $stream: must be 1 (stdout) or 2 (stderr)" }
    }
    return [::ztcl::wasm::host::PutBytes $ctx $ptr $cap [dict get [Result $ctx $h] $key]]
}

proc ::ztcl::wasm::host::vm::status {ctx h} {
    variable states
    set s [lsearch -exact $states [ztcl::vm status [Guest $ctx $h]]]
    if {$s < 0} { set s 7 }
    return $s
}

proc ::ztcl::wasm::host::vm::stop {ctx h force} {
    set vm [Guest $ctx $h]
    if {$force} { ztcl::vm stop $vm -force } else { ztcl::vm stop $vm }
    return 0
}

proc ::ztcl::wasm::host::vm::delete {ctx h} {
    variable guests; variable results
    set vm [Guest $ctx $h]
    unset guests($ctx,$h)
    unset -nocomplain results($ctx,$h)
    ztcl::vm delete $vm
    return 0
}

proc ::ztcl::wasm::host::vm::snapshot {ctx h ptr len} {
    set vm [Guest $ctx $h]
    ztcl::vm snapshot $vm [SnapPath $ctx $ptr $len]
    return 0
}

proc ::ztcl::wasm::host::vm::restore {ctx ptr len} {
    set g [::ztcl::wasm::host::Grant $ctx vm]
    set path [SnapPath $ctx $ptr $len]
    CheckCount $ctx $g
    return [Add $ctx [ztcl::vm create -snapshot $path]]
}

# Deletes each guest of the context.
proc ::ztcl::wasm::host::vm::release {ctx} {
    variable guests; variable results; variable last
    foreach key [array names guests $ctx,*] {
        catch {ztcl::vm delete $guests($key)}
        unset guests($key)
    }
    array unset results $ctx,*
    unset -nocomplain last($ctx)
}

::ztcl::wasm::host::Family vm ::ztcl::wasm::host::vm {
    create start exec exit_code output status stop delete snapshot restore
}
