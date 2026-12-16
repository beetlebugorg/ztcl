# Runs the Tcl unit tests of tests/unit/ in a real tclsh, and lists each
# case where tclsh gives another result than the test expects.
#
#   tclsh8.6 tools/suite/unit-tclsh.tcl ?-v? FILE|DIR ...
#
# The cases are plain Tcl. A case with the option -ztcl shows a behavior
# of ztcl only: tclsh must give another result, and the tool counts it
# as "ztcl only". A case that tclsh cannot run is skipped: an option
# -tcl 9.1 in tclsh 8.6, -needs module:NAME, -notclsh, or -tclsh PATCHLEVEL
# in an older tclsh, such as a fix of 8.6.16 in 8.6.14. Each case runs in a new child
# interpreter, or in the child of the case before with -interp same, as
# in src/testhost.zig. A child has a time limit of 10 seconds. The tool
# ignores -limit and -allow: tclsh has no compute units, and its child
# has all the commands.
#
# ztcl gives the patch level 8.6.16 in 8.6 mode. A tclsh 8.6 of another
# patch level, such as 8.6.18 of Homebrew, gives its own: the expected
# result of a case has that patch level in place of 8.6.16.
#
# The output has one line for each case that differs, and the counts.
# It exits with 1 when a case without -ztcl differs, or when a case
# with -ztcl gives the expected result.
#
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

set verbose 0
set paths {}
foreach a $argv {
    if {$a eq "-v"} { set verbose 1 } else { lappend paths $a }
}
if {![llength $paths]} {
    puts stderr "usage: tclsh tools/suite/unit-tclsh.tcl ?-v? FILE|DIR ..."
    exit 2
}

array set count {same 0 differ 0 ztcl 0 unexpected 0 skip 0}
set child ""
set file ""

proc report {kind name text} {
    global count file
    incr count($kind)
    if {$kind in {differ unexpected} || $::verbose} {
        puts "$kind: $file: $name"
        if {$text ne ""} { puts "  $text" }
    }
}

proc test {name script args} {
    global child
    set is_error 0
    if {[lindex $args 0] eq "-error"} {
        set is_error 1
        set args [lrange $args 1 end]
    }
    set want [lindex $args 0]
    if {[info tclversion] eq "8.6"} {
        set want [string map [list 8.6.16 [info patchlevel]] $want]
    }
    set opts [lrange $args 1 end]
    set setup ""
    set same 0
    set ztcl 0
    set code ""
    foreach {k v} $opts {
        switch -- $k {
            -setup { set setup $v }
            -interp { set same 1 }
            -tcl { if {$v ne [info tclversion]} { report skip $name ""; return } }
            -needs {
                if {!($v eq "coro" || ($v eq "posix" && $::tcl_platform(platform) ne "windows"))} {
                    report skip $name ""; return
                }
            }
            -notclsh { report skip $name ""; return }
            -tclsh {
                if {[package vcompare [info patchlevel] $v] < 0} { report skip $name ""; return }
            }
            -ztcl { set ztcl 1 }
            -errorcode { set code $v }
            -limit - -allow {}
            default { error "test: unknown option $k" }
        }
    }
    if {!$same || $child eq ""} {
        if {$child ne ""} { interp delete $child }
        set child [interp create]
    }
    interp limit $child time -seconds [expr {[clock seconds] + 10}]
    if {$setup ne "" && [catch {$child eval $setup} m]} {
        set ok 0
        set text "setup failed: $m"
    } else {
        set rc [catch {$child eval $script} got o]
        set ok [expr {($rc == 1) == $is_error && $got eq $want}]
        if {$ok && $code ne "" && [dict get $o -errorcode] ne $code} { set ok 0 }
        set text "got: [string range $got 0 200]\n  want: [string range $want 0 200]"
    }
    if {$ztcl} {
        if {$ok} { report unexpected $name "tclsh gives the result of the case" } else { report ztcl $name $text }
    } elseif {$ok} {
        report same $name ""
    } else {
        report differ $name $text
    }
}

set files {}
foreach p $paths {
    if {[file isdirectory $p]} {
        lappend files {*}[lsort [glob -nocomplain -directory $p *.tcl]]
    } else {
        lappend files $p
    }
}
foreach file $files {
    set f [open $file]
    fconfigure $f -encoding utf-8
    set text [read $f]
    close $f
    if {[catch {eval $text} m]} {
        puts "error: $file: $m"
        incr count(differ)
    }
    if {$child ne ""} {
        interp delete $child
        set child ""
    }
}
puts "tclsh [info patchlevel]: $count(same) same, $count(differ) differ, $count(ztcl) ztcl only, $count(unexpected) ztcl only but same, $count(skip) skipped"
exit [expr {$count(differ) + $count(unexpected) > 0}]
