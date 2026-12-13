# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The run of one check, for ./dev check (tools/dev/check.tcl): what the
# machine must have, the child with its time limit, the records that the
# body prints (api.tcl), the peak memory, and the signature of a failure.

# ---- The run of a check ------------------------------------------------

# The reason that the machine cannot run a check, or "".
proc dev::check::missing {need ctx} {
    switch -- $need {
        linux {if {$::tcl_platform(os) ne "Linux"} {return "needs Linux"}}
        aot-region {
            # The targets of has_form in src/jit/aotregion.zig.
            set os $::tcl_platform(os)
            set cpu $::tcl_platform(machine)
            set arm [expr {$cpu in {arm64 aarch64}}]
            if {!(($os eq "Darwin" && $arm) || ($os eq "Linux" && ($arm || $cpu in {x86_64 amd64})))} {
                return "no AOT code region for $os on $cpu: src/jit/aotregion.zig"
            }
        }
        chrome {if {[dict get $ctx chrome] eq ""} {return "no Chrome: give -chrome PATH or set CHROME"}}
        perf {
            # jit-perf counts the user instructions with perf of Linux.
            if {[shell "perf stat -x, -e instructions:u true 2>&1 | grep -q '^\[0-9\]'"]} {
                return "no counter of instructions: no perf, or no instructions:u here"
            }
        }
        default {if {[auto_execok $need] eq ""} {return "no $need on the PATH"}}
    }
    return ""
}

# Runs a shell command with its output to `log`; 1 on a failure.
proc dev::check::shell {command {log /dev/null}} {
    catch {exec sh -c $command > $log 2>@1}
}

# The browser: -chrome, $CHROME, or the first Chrome or Chromium on the PATH.
proc dev::check::chromePath {given} {
    if {$given ne ""} {return $given}
    if {[info exists ::env(CHROME)] && $::env(CHROME) ne ""} {return $::env(CHROME)}
    foreach b {google-chrome chromium chromium-browser} {
        if {[set p [auto_execok $b]] ne ""} {return [lindex $p 0]}
    }
    return ""
}

# The process `pid` and each process under it, parents first.
proc dev::check::tree {pid} {
    set all [list $pid]
    if {![catch {exec pgrep -P $pid} kids]} {
        foreach k [split $kids \n] {lappend all {*}[tree $k]}
    }
    return $all
}

# Runs one check in a child (./dev check exec NAME) with a time limit in
# seconds, and stops its whole tree at the limit: TERM, then KILL after
# 5 s. While it runs, it reads the `##dev` lines of the log as they come
# and records them as events, and it samples the memory of the tree.
# Gives a dict: state (ok, fail, timeout), reason, failed (the names of
# the failed cases), and peak (the most resident memory, in KiB).
proc dev::check::timed {name log limit env} {
    set status $log.status
    file delete $status $status.tmp
    set command "env $env [shellWord [dev::path dev]] check exec [shellWord $name]"
    set top [exec sh -c {sh -c "$1" > "$2" 2>&1; echo $? > "$3.tmp"; mv "$3.tmp" "$3"} \
        check $command $log $status &]
    set end [expr {[clock milliseconds] + 1000 * $limit}]
    set r [dict create state "" reason "" failed {} peak 0 offset 0 part ""]
    while {![file exists $status]} {
        set r [records $name $log $r]
        if {[set kib [treeMemory $top]] > [dict get $r peak]} {dict set r peak $kib}
        if {[clock milliseconds] >= $end} {
            set all [tree $top]
            foreach p $all {catch {exec kill -TERM $p}}
            after 5000
            foreach p $all {catch {exec kill -KILL $p}}
            file delete $status $status.tmp
            dict set r state timeout
            dict set r reason "timeout after $limit s"
            return $r
        }
        after 500
    }
    set r [records $name $log $r]
    set code [string trim [dev::read $status]]
    file delete $status
    dict set r state [expr {$code eq "0" ? "ok" : "fail"}]
    if {$code ne "0" && [dict get $r reason] eq ""} {dict set r reason [lastLine $log]}
    return $r
}

proc dev::check::shellWord {word} {
    return '[string map {' '\\''} $word]'
}

# Reads the new part of a log from the offset in `r`, and records each
# `##dev` line as an event of the check. Gives `r` with the new offset.
proc dev::check::records {name log r} {
    if {![file exists $log]} {return $r}
    set f [open $log r]
    fconfigure $f -translation binary -encoding utf-8
    # A check can print bytes that are not UTF-8, and a read can start in
    # the middle of a character: a strict read of Tcl 9 fails on them.
    catch {fconfigure $f -profile replace}
    seek $f [dict get $r offset]
    set text [dict get $r part][read $f]
    dict set r offset [tell $f]
    close $f
    # A line with no newline yet waits for the next read.
    set lines [split $text \n]
    dict set r part [lindex $lines end]
    foreach line [lrange $lines 0 end-1] {
        if {![string match "##dev *" $line]} continue
        if {[catch {lrange [string range $line 6 end] 0 end} rec]} continue
        set args [lassign $rec kind]
        switch -- $kind {
            fail {dict set r reason [lindex $args 0]}
            case {
                if {[lindex $args 1] eq "fail"} {dict lappend r failed [lindex $args 0]}
                dev::events::emit case $name $args
            }
            shot {
                lassign $args path title
                dev::events::emit shot $name [list $path [fileHash $path] $title]
            }
            step - metric - artifact {dev::events::emit $kind $name $args}
        }
    }
    return $r
}

# The resident memory of a process and each process under it, in KiB,
# from /proc: 0 where there is no /proc.
proc dev::check::treeMemory {pid} {
    set sum 0
    foreach p [tree $pid] {
        if {[catch {dev::read /proc/$p/status} text]} continue
        if {[regexp {VmRSS:\s+(\d+)} $text - kib]} {incr sum $kib}
    }
    return $sum
}

# A short hash of a file, to see that a picture changed.
proc dev::check::fileHash {path} {
    foreach tool {sha256sum {shasum -a 256}} {
        if {![catch {exec {*}$tool $path} out]} {return [string range $out 0 11]}
    }
    return [file size $path]
}

# The signature of a failure: a hash of the reason and of the names of
# the failed cases, with the numbers, paths, and hex words taken out. The
# same failure in two runs has the same signature.
proc dev::check::signature {reason failed} {
    set text [join [concat [list $reason] [lsort $failed]] \n]
    regsub -all {(/[^\s:'\"]+)+} $text P text
    regsub -all {0x[0-9a-fA-F]+|[0-9a-f]{7,}|\d+(\.\d+)?} $text N text
    set h 2166136261
    foreach c [split $text ""] {
        set h [expr {(($h ^ [scan $c %c]) * 16777619) & 0xffffffff}]
    }
    format %08x $h
}

# The folders of the user in the folder `root`, except the ones that stay
# by design: the sockets of `ztcl observe`, and the folders of Chromium
# and of the compile cache of Node, which no setting moves.
proc dev::check::tmpDirs {root} {
    set out [dict create]
    foreach d [glob -nocomplain -types d -directory $root *] {
        set t [file tail $d]
        if {[regexp {^ztcl-[0-9]+$} $t] || [string match org.chromium.Chromium.* $t] || $t eq "node-compile-cache"} continue
        if {![catch {file attributes $d -owner} owner] && $owner eq $::tcl_platform(user)} {
            dict set out $d 1
        }
    }
    return $out
}

# The last line of a log that is not empty, cut to 70 characters.
proc dev::check::lastLine {path} {
    set last ""
    catch {
        foreach line [split [dev::read $path] \n] {
            if {[string trim $line] ne ""} {set last [string trim $line]}
        }
    }
    string range $last 0 69
}

# Runs one check, prints its line, and gives ok, fail, or skip.
proc dev::check::runOne {name ctx results} {
    variable checks
    set c [dict get $checks $name]
    set why ""
    foreach u [dict get $c uses] {
        if {[dict exists $results $u] && [dict get $results $u] eq "skip"} {
            set why "uses the output of $u, which was skipped"
        }
    }
    foreach n [dict get $c needs] {
        if {$why eq ""} {set why [missing $n $ctx]}
    }
    if {$why ne ""} {
        dev::events::emit end $name [list skip 0 $why]
        return skip
    }
    set logs [dict get $ctx logs]
    set log [file join $logs $name.log]
    set vars [list DEV_RUN $logs DEV_CHECK $name DEV_CAP [dict get $ctx cap] DEV_CHROME [dict get $ctx chrome]]
    # The temp folder of the check (`check.tcl`).
    if {[dict exists $ctx tmp]} {
        lappend vars TMPDIR [dict get $ctx tmp]
        if {$::tcl_platform(platform) eq "windows"} {lappend vars TEMP [dict get $ctx tmp] TMP [dict get $ctx tmp]}
    }
    set env [lmap {k v} $vars {shellWord $k=$v}]
    dev::events::emit start $name $log
    set start [clock seconds]
    set r [timed $name $log [dict get $c limit] [join $env]]
    set secs [expr {[clock seconds] - $start}]
    if {[dict get $r peak]} {
        dev::events::emit metric $name [list peak-memory [expr {[dict get $r peak] / 1024}] MiB low]
    }
    if {[dict get $r state] eq "ok"} {
        dev::events::emit end $name [list ok $secs]
        return ok
    }
    if {[dict get $c kind] eq "measure"} {
        dev::events::emit note $name "note  $name: [dict get $r reason]"
        dev::events::emit end $name [list ok $secs]
        return ok
    }
    dev::events::emit sig $name [signature [dict get $r reason] [dict get $r failed]]
    dev::events::emit end $name [list fail $secs [dict get $r reason]]
    return fail
}
