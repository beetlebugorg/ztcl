# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#! A plugin host. It runs each plugin of plugins/ in a new isolated thread
#! and prints one line for each run: the plugin, the status, the compute
#! units, and the first line of the result.
#!
#! The table `plugins` gives the capabilities and the compute limit of
#! each plugin. The thread gets only these capabilities, and never
#! `thread`, so it cannot send a script back to the host. The memory
#! limit of each thread is --thread-mem of the `ztcl` program. The meter of each
#! run counts its compute units.
#!
#! A plugin defines `run TEXT`. The host loads the plugin with one
#! thread::send and calls run with a second one, so an error of either
#! step comes back to the host as a Tcl error.
#!
#!   ztcl --root . --thread-mem 67108864 --allow thread,meter,file,channels \
#!       --tclsh host.tcl ?-isolation interp|process|vm?
#!
#! STATUS is ok, error, compute, or memory.

set level interp
if {[set i [lsearch $argv -isolation]] >= 0} { set level [lindex $argv $i+1] }

set plugins {
    title-case  {caps {}               compute 2000000}
    word-stats  {caps {}               compute 2000000}
    spin        {caps {}               compute 100000000}
    hog         {caps {}               compute 50000000}
    snoop       {caps {file channels}  compute 2000000}
    phone-home  {caps {}               compute 2000000}
}
set text "the quick brown fox jumps over the lazy dog\nthe dog sleeps"

proc readfile {path} {
    set f [open $path]
    set s [read $f]
    close $f
    return $s
}

proc classify {msg} {
    if {[string match "*compute limit reached*" $msg]} { return compute }
    if {[string match "*too much memory*" $msg]} { return memory }
    return error
}

proc run_plugin {name caps compute src text} {
    global level
    # A guest of the level vm has no files of the host.
    if {$level eq "vm"} {
        set caps [lmap c $caps {expr {$c in {file channels} ? [continue] : $c}}]
    }
    ztcl::meter create m -tenant $name
    set t [thread::create -joinable -isolation $level -caps $caps -compute $compute -meter m]
    set code [catch {thread::send $t $src} result]
    if {$code == 0} {
        set code [catch {thread::send $t [list run $text]} result]
    }
    catch {thread::release $t}
    catch {thread::join $t}
    set units [dict get [ztcl::meter get m] units]
    ztcl::meter delete m
    set status [expr {$code == 0 ? "ok" : [classify $result]}]
    list $status $units $result
}

dict for {name p} $plugins {
    set src [readfile plugins/$name.tcl]
    lassign [run_plugin $name [dict get $p caps] [dict get $p compute] $src $text] status units result
    puts [format "%-11s %-8s %10d units  %s" $name $status $units [join [split $result \n] " | "]]
}
