# Checks that the Chrome of `ztcl::cdp launch` and of `ztcl::browser`
# ends with its ztcl process, and that its profile folder goes, however
# the process ends (#2456): close, exit with no close, an uncaught error,
# SIGTERM, SIGHUP, and SIGKILL. Each case runs a child ztcl with its own
# TMPDIR, ends it, and waits up to 10 s for no Chrome of that TMPDIR and
# an empty TMPDIR. It prints one line for each case and "done". The
# check cdp-exit of tools/dev/checks/core.tcl runs it. Unix only.
#
#   ztcl --allow file,channels,exec,env,clock,event --tclsh tests/cdp-exit.tcl ZTCL ?CHROME?

lassign $argv ztcl chrome
set base [file tempdir cdp-exit]
set failed 0
set ztcl [file normalize $ztcl]
set opt [expr {$chrome eq "" ? "" : "-chrome [list $chrome]"}]
set bopt [expr {$chrome eq "" ? "" : "-chromium [list $chrome]"}]
set script [file join [file normalize [pwd]] cdp-exit-[pid].tcl]
set f [open $script w]
puts $f [string map [list @OPT@ $opt @BOPT@ $bopt] {
    package require ztcl::cdp
    if {[lindex $argv 1] eq "browser"} {
        package require ztcl::browser
        ztcl::browser config @BOPT@ -args {--no-sandbox --mute-audio}
        ztcl::browser open about:blank
    } else {
        set b [ztcl::cdp launch @OPT@ -args {--no-sandbox --mute-audio}]
    }
    puts started
    flush stdout
    switch -- [lindex $argv 0] {
        close { ztcl::cdp close $b; exit 0 }
        exit  { exit 0 }
        error { error boom }
        wait  { after 120000 {set ::done 1}; vwait ::done }
    }
}]
close $f

# The Chromes whose command line names DIR.
proc chromes {dir} {
    if {[catch {exec ps -A -ww -o pid=,args=} out]} { return {} }
    set n {}
    foreach line [split $out \n] {
        if {[string first "user-data-dir=$dir" $line] >= 0} { lappend n [lindex $line 0] }
    }
    return $n
}

proc check {mode {sig ""} {kind cdp}} {
    global ztcl script base failed
    set dir [file normalize [file join $base [incr ::n]]]
    file mkdir $dir
    set ::env(TMPDIR) $dir
    set ch [open |[list $ztcl --allow package,file,channels,exec,clock,event,env,socket --tclsh $script $mode $kind 2>@1] r]
    set pid [pid $ch]
    set line [gets $ch]
    if {$sig ne ""} { exec kill -$sig $pid }
    catch {close $ch}
    set end [expr {[clock milliseconds] + 10000}]
    while {[clock milliseconds] < $end} {
        if {![llength [chromes $dir]] && ![llength [glob -nocomplain -directory $dir *]]} break
        after 200
    }
    set left [llength [chromes $dir]]
    set files [llength [glob -nocomplain -directory $dir *]]
    foreach p [chromes $dir] { catch {exec kill -9 $p} }
    file delete -force $dir
    puts "$kind $mode$sig: $line, chrome $left, files $files"
    if {$line ne "started" || $left || $files} { incr failed }
}

check close
check exit
check error
check wait TERM
check wait HUP
check wait KILL
check exit "" browser
check wait KILL browser
file delete $script
file delete -force $base
puts [expr {$failed ? "$failed failed" : "done"}]
exit [expr {$failed ? 1 : 0}]
