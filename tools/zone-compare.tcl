# Compares the times of each IANA zone name in ztcl and in tclsh
# (docs/dev/zones-windows.md, ztcl#1104). The names are the names of the
# zone data of the build, src/tzdata/zones.bin. For each name, each
# runner finds the changes of the offset or of the name of the zone from
# 1900 to 2100, and formats the second before and the second of each
# change with %Y-%m-%d %H:%M:%S %z %Z. A change that one runner has and
# the other does not, or the same change with other text, is a
# difference, in the report with the name of the zone.
#
#   ztcl --allow exec,file,channels,clock --tclsh tools/zone-compare.tcl ?-names PATTERN? ?-out DIR? ZTCL TCLSH ?TCLSH ...?
#
# ZTCL and each TCLSH are full paths of runners. -names gives a glob
# pattern of the names, such as Europe/*, and -out the folder of the
# results (default: .zig-cache/zone-compare). The report is
# DIR/report.txt, with a summary on stdout. The status is 0, also with
# differences: the data of tclsh is older than the data of the build, so
# the zones that changed since then differ.
#
# The search steps 7 days, so two changes less than 7 days apart that
# end at the first offset and name are found by neither runner.
#
# SPDX-License-Identifier: BSD-2-Clause

set here [file dirname [file normalize [info script]]]
set fmt_long {%Y-%m-%d %H:%M:%S %z %Z}
set step [expr {7 * 86400}]
set from -2208988800  ;# 1900-01-01 00:00:00 UTC
set to 4102444800     ;# 2100-01-01 00:00:00 UTC

# ---- The search, in each runner: -scan NAMES-FILE OUT-FILE ----

proc state {t name} {
    clock format $t -timezone :$name -format {%z %Z}
}

# The changes of the zone `name` from $from to $to: a list of times, the
# first second of each new offset or name.
proc changes {name} {
    global from to step
    set out {}
    set t $from
    set k [state $t $name]
    while {$t < $to} {
        set next [expr {min($t + $step, $to)}]
        if {[state $next $name] eq $k} {
            set t $next
            continue
        }
        # The first second after $t with another state.
        set lo $t
        set hi $next
        while {$hi - $lo > 1} {
            set mid [expr {($lo + $hi) / 2}]
            if {[state $mid $name] eq $k} { set lo $mid } else { set hi $mid }
        }
        lappend out $hi
        set t $hi
        set k [state $t $name]
    }
    return $out
}

proc scan_names {names_file out_file} {
    global from fmt_long
    set f [open $names_file]
    set names [split [string trim [read $f]] \n]
    close $f
    set o [open $out_file w]
    fconfigure $o -translation lf -encoding utf-8
    foreach name $names {
        if {[catch {
            set lines [list [join [list $name start {} [clock format $from -timezone :$name -format $fmt_long]] \t]]
            foreach t [changes $name] {
                lappend lines [join [list $name $t \
                    [clock format [expr {$t - 1}] -timezone :$name -format $fmt_long] \
                    [clock format $t -timezone :$name -format $fmt_long]] \t]
            }
        } msg]} {
            set lines [list [join [list $name error {} [lindex [split $msg \n] 0]] \t]]
        }
        puts $o [join $lines \n]
    }
    close $o
}

if {[lindex $argv 0] eq "-scan"} {
    scan_names [lindex $argv 1] [lindex $argv 2]
    exit 0
}

# ---- The driver ----

proc usage {} {
    puts stderr "usage: zone-compare.tcl ?-names PATTERN? ?-out DIR? ZTCL TCLSH ?TCLSH ...?"
    exit 64
}

# The names of src/tzdata/zones.bin (the format is in src/tzdata.zig).
proc zone_names {path} {
    set f [open $path rb]
    set b [read $f]
    close $f
    if {[string range $b 0 3] ne "ZTZ1"} { error "$path: no zone data" }
    binary scan $b @4cu vlen
    set at [expr {5 + $vlen}]
    binary scan $b @${at}iu count
    set at [expr {$at + 16}]
    set names {}
    for {set i 0} {$i < $count} {incr i} {
        binary scan $b @${at}su len
        lappend names [string range $b [expr {$at + 2}] [expr {$at + 1 + $len}]]
        set at [expr {$at + 2 + $len + 4}]
    }
    list [string range $b 5 [expr {4 + $vlen}]] $names
}

set pattern *
set out [file join [pwd] .zig-cache zone-compare]
while {[string match -* [lindex $argv 0]]} {
    switch -- [lindex $argv 0] {
        -names { set pattern [lindex $argv 1] }
        -out { set out [file normalize [lindex $argv 1]] }
        default { usage }
    }
    set argv [lrange $argv 2 end]
}
if {[llength $argv] < 2} usage
set runners $argv
file mkdir $out

lassign [zone_names [file join $here .. src tzdata zones.bin]] version all
set names [lsearch -all -inline -glob $all $pattern]
set names_file [file join $out names.txt]
set f [open $names_file w]
fconfigure $f -translation lf
puts $f [join $names \n]
close $f
puts "tzdata $version of the build: [llength $names] of [llength $all] names"

# Each runner writes its changes to DIR/N.txt.
set script [file join $here zone-compare.tcl]
set files {}
set labels {}
for {set n 0} {$n < [llength $runners]} {incr n} {
    set r [lindex $runners $n]
    set file [file join $out $n.txt]
    if {$n == 0} {
        set cmd [list $r --allow clock,file,channels --tclsh $script -scan $names_file $file]
        set label "ztcl"
    } else {
        set cmd [list $r $script -scan $names_file $file]
        set label [exec $r << "puts \[info patchlevel\]"]
        set label "tclsh [string trim $label]"
    }
    set t0 [clock milliseconds]
    exec {*}$cmd
    puts "$label: [expr {([clock milliseconds] - $t0) / 1000}] s"
    lappend files $file
    lappend labels $label
}

# NAME -> list of {TIME BEFORE AFTER}.
proc load {file} {
    set f [open $file]
    fconfigure $f -encoding utf-8
    set d [dict create]
    foreach line [split [string trimright [read $f] \n] \n] {
        lassign [split $line \t] name t before after
        dict lappend d $name [list $t $before $after]
    }
    close $f
    return $d
}

set base [load [lindex $files 0]]
set report [open [file join $out report.txt] w]
fconfigure $report -translation lf -encoding utf-8
puts $report "tzdata $version of the build, [llength $names] names, the changes from 1900 to 2100"
foreach file [lrange $files 1 end] label [lrange $labels 1 end] {
    set other [load $file]
    set total 0
    set same 0
    set zones {}
    set errors {}
    puts $report "\n== ztcl against $label"
    foreach name $names {
        set a [dict get $base $name]
        set b [expr {[dict exists $other $name] ? [dict get $other $name] : {}}]
        if {[lindex $b 0 0] eq "error"} {
            lappend errors $name
            puts $report "$name: $label: [lindex $b 0 2]"
            continue
        }
        set bt [dict create]
        foreach e $b { dict set bt [lindex $e 0] $e }
        set at [dict create]
        set diff {}
        foreach e $a {
            dict set at [lindex $e 0] $e
            incr total
            set t [lindex $e 0]
            if {![dict exists $bt $t]} {
                lappend diff "  [lindex $e 0] ztcl only: [lindex $e 1] -> [lindex $e 2]"
            } elseif {[dict get $bt $t] ne $e} {
                lappend diff "  $t ztcl: [lindex $e 1] -> [lindex $e 2]"
                lappend diff "  $t tclsh: [lindex [dict get $bt $t] 1] -> [lindex [dict get $bt $t] 2]"
            } else {
                incr same
            }
        }
        foreach e $b {
            if {![dict exists $at [lindex $e 0]]} {
                lappend diff "  [lindex $e 0] tclsh only: [lindex $e 1] -> [lindex $e 2]"
            }
        }
        if {[llength $diff]} {
            lappend zones $name
            puts $report "$name:\n[join $diff \n]"
        }
    }
    set line "ztcl against $label: $same of $total changes the same, [llength $zones] zones with a difference, and $label lacks [llength $errors] of the names"
    puts $report $line
    puts $line
}
close $report
puts "report: [file join $out report.txt]"
