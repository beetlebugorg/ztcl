# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Checks that the command reference covers each registered command.
#
#   zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/docs/ref-coverage.tcl RUNNER
#   zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/docs/ref-coverage.tcl -wasm zig-out/lib/ztcl-host.wasm
#
# With -wasm, it checks the commands `web::` of ztcl-host.wasm in place
# of RUNNER: tools/docs/ref-coverage-web.mjs lists them in Node.js.
#
# The script runs RUNNER with each capability on, loads the built-in
# modules, and lists each command of each namespace. Each name must be
# the name of an entry of docs/reference/ or in the `names` of one. For
# each ensemble, it reads the list of subcommands from the error of a bad
# subcommand, and each one must have a `sub` line. The list of `info` is
# the list of Tcl 8.6: a subcommand that gives "not supported by ztcl"
# needs no entry. It exits with 1 when a name has no entry.
#
# The capability exec starts RUNNER, and tools/docs/reference.tcl starts the
# runner of zig-out/bin for the entries of the .tcl files.

source [file join [file dirname [file dirname [file normalize [info script]]]] docs reference.tcl]

namespace eval refcov {
    variable ALLOW package,interp,clock,channels,file,event,socket,exec,thread,launch,notify,device,location,sensors,audio
    # Commands of the internals of a module, the commands of the maps of
    # the built-in ensembles (src/builtinens.zig), and the test commands
    # of the Tcl suite, which only `ztcl --test-commands` registers
    # (src/cli/testcmds.zig).
    variable SKIP {^(test[a-z0-9_]+$|memory$|ztcl::json::_|ztcl::speech::_|oo::Obj\d+::my(class)?$|oo::Link$|oo::LinkPrivate$|oo::configuresupport::(PropertyDef|Result|Held)$|oo::SingletonInstance$|oo::Helpers::LinkDrop$|oo::UnknownDefinition$|tcl::SourceIndex$|tcl::InitAutoPath$|tcl::UnknownBuiltin$|tcl::LibraryIndex$|tcl::AutoWordIndex$|tcl::word::|tcl::tm::(Add|Defaults)$|auto_mkindex_parser::([A-Z]|mkindex$)|tcl::clock::SetMsg$|tcl::string::|tcl::(array|binary|chan|clock|dict|encoding|file|info|namespace|prefix|zipfs)::|oo::Info(Class|Object)|msgcat::[A-Z]|tcl::history::|web::lib::|web::[a-z]+::[A-Z])}
    # The script of RUNNER: the names of the commands, and the
    # subcommands of each ensemble.
    variable SCRIPT {
proc walk_ns {ns} {
    set out [info commands ${ns}::*]
    foreach c [namespace children $ns] { lappend out {*}[walk_ns $c] }
    return $out
}
foreach m {ztcl::json ztcl::vt ztcl::pty ztcl::watch ztcl::open ztcl::notify} { catch {package require $m} }
oo::class create __Probe
set names {}
foreach c [walk_ns ::] {
    set c [string trimleft $c :]
    if {$c ni {walk_ns __Probe}} { lappend names $c }
}
puts "names\t[lsort -unique $names]"
foreach c {string dict info namespace file chan array interp clock package trace binary encoding zipfs} {
    catch {$c __bogus__} m
    if {![regexp {must be (.*)$} $m -> list]} continue
    set list [string map {", or " " " ", " " "} $list]
    # The list of `info` is the list of Tcl 8.6. A subcommand that ztcl
    # does not have gives "not supported by ztcl" and needs no entry.
    if {$c eq "info"} {
        set have {}
        foreach w $list {
            if {[catch {info $w} m2] && [string match "*not supported by ztcl*" $m2]} continue
            lappend have $w
        }
        set list $have
    }
    puts "subs\t$c\t$list"
}
}
}

# The words of a line: the text between white space, with no reading of
# the line as a Tcl list.
proc refcov::words {text} {
    return [regexp -all -inline {\S+} $text]
}

proc refcov::main {argv} {
    variable ALLOW
    variable SKIP
    variable SCRIPT
    if {[lindex $argv 0] eq "-wasm" && [llength $argv] == 2} {
        set lister [file join [file dirname [file normalize [info script]]] ref-coverage-web.mjs]
        if {[catch {exec node $lister [file normalize [lindex $argv 1]] 2>@1} out]} {
            puts "FAIL: the commands of [lindex $argv 1]: $out"
            return 1
        }
        return [check $out]
    }
    if {[llength $argv] != 1} {
        puts "usage: ztcl --allow file,channels,exec --tclsh tools/docs/ref-coverage.tcl ZTCL | -wasm HOST.wasm"
        return 2
    }
    set runner [file normalize [lindex $argv 0]]
    # On Windows the program has the extension .exe.
    if {[file isfile $runner.exe]} { set runner $runner.exe }
    set base [file join $::reference::root .zig-cache "ref-coverage-[pid]"]
    file mkdir [file dirname $base]
    set f [open $base.tcl w]
    fconfigure $f -encoding utf-8 -translation lf
    puts -nonewline $f $SCRIPT
    close $f
    set failed [catch {exec $runner --allow $ALLOW $base.tcl 2> $base.err} out opts]
    set err [expr {[file exists $base.err] ? [string trim [reference::readfile $base.err]] : ""}]
    file delete $base.tcl $base.err
    if {$failed} {
        set code [lindex [dict get $opts -errorcode] 2]
        if {$code eq ""} { set code 1; if {$err eq ""} { set err $out } }
        puts "FAIL: the `ztcl` program exited with $code: $err"
        return 1
    }
    return [check $out]
}

# Compares the lines `names` and `subs` of a runner with the entries.
proc refcov::check {out} {
    variable SKIP
    set entries [reference::parse]
    set covered {}
    set subs {}
    foreach e $entries {
        foreach n [reference::names $e] { dict set covered $n 1 }
        dict set subs [dict get $e name] [reference::subcommands $e]
    }
    set missing {}
    set count 0
    foreach line [split [string map [list \r\n \n] $out] \n] {
        set i [string first \t $line]
        set kind [expr {$i < 0 ? $line : [string range $line 0 $i-1]}]
        set rest [expr {$i < 0 ? "" : [string range $line $i+1 end]}]
        if {$kind eq "names"} {
            foreach name [words $rest] {
                incr count
                if {![regexp $SKIP $name] && ![dict exists $covered $name]} { lappend missing $name }
            }
        } elseif {$kind eq "subs"} {
            set j [string first \t $rest]
            set cmd [expr {$j < 0 ? $rest : [string range $rest 0 $j-1]}]
            set have [expr {[dict exists $subs $cmd] ? [dict get $subs $cmd] : {}}]
            foreach w [words [expr {$j < 0 ? "" : [string range $rest $j+1 end]}]] {
                incr count
                if {$w ni $have} { lappend missing "$cmd $w" }
            }
        }
    }
    foreach m $missing { puts "FAIL: no entry in docs/reference/ for $m" }
    puts "$count commands and subcommands, [expr {[llength $missing] ? [llength $missing] : "none"}] missing"
    return [expr {[llength $missing] ? 1 : 0}]
}

exit [refcov::main $argv]
