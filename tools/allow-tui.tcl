# The test of the capability lines of a script (src/cli/scriptallow.zig,
# ztcl#1127) on a pseudo terminal, with the cells of ztcl::vt: the
# question of the runner and each answer, the stored answer and a changed
# file, the warning of exec, and a script that prints a question of its
# own.
#   ztcl --allow exec,channels,file,clock,env,event --tclsh tools/allow-tui.tcl RUNNER
# Windows: give the runner USERPROFILE and SystemRoot with --exec-env,
# since the pseudo console starts the child with no environment.
package require ztcl::vt
set runner [lindex $argv 0]
set fails 0
proc check {name ok} {
    puts "[expr {$ok ? {ok  } : {FAIL}}] $name"
    if {!$ok} {
        incr ::fails
        puts [screen]
    }
}

# A folder of the test with its own home, so the store of the answers
# starts empty.
set dir [file join [pwd] .zig-cache allow-tui-[pid]]
file delete -force $dir
file mkdir [file join $dir home] [file join $dir data]
set home [file join $dir home]
set env [list TERM xterm-256color HOME $home USERPROFILE $home]
if {[info exists ::env(SystemRoot)]} { lappend env SystemRoot $::env(SystemRoot) }

proc write {name text} {
    set f [open [file join $::dir $name] w]
    fconfigure $f -translation lf
    puts -nonewline $f $text
    close $f
}
proc screen {} { join [ztcl::vt rows $::vt] \n }
proc has {pat} {
    foreach r [ztcl::vt rows $::vt] { if {[string match $pat $r]} { return 1 } }
    return 0
}
# Runs the runner on the script NAME, sends KEYS after the question (or
# at once with no question), and gives the screen at the end.
proc run {name keys} {
    set ::vt [ztcl::vt new -size {100 24}]
    set t [ztcl::pty spawn -size {100 24} -env $::env -- $::runner [file join $::dir $name]]
    fconfigure $t -blocking 0 -encoding utf-8 -translation lf
    set until [expr {[clock milliseconds] + 6000}]
    set sent 0
    while {[clock milliseconds] < $until} {
        set b [read $t]
        if {$b ne ""} { ztcl::vt feed $::vt $b }
        if {!$sent && ([has "Run it with these?*"] || [has "> *"] || $keys eq "")} {
            puts -nonewline $t $keys
            flush $t
            set sent 1
        }
        if {[ztcl::pty status $t] ne "running" && $b eq ""} break
        after 20
    }
    catch {close $t}
    return [screen]
}

write tool.tcl "#!/usr/bin/env ztcl\n# A tool.\n#: allow clock\n#: root data\nputs \"year \[clock format 0 -gmt 1 -format %Y\]\"\n"

run tool.tcl "n\r"
check "the question names the script, each capability, and the root" [expr {[has "*tool.tcl requests these capabilities:*"] && [has "  clock      the clock*"] && [has "  root       file and channels stay inside *data*"]}]
check "no: the script does not run" [expr {[has "*not run: the capabilities were not given*"] && ![has "year 1970*"]}]

run tool.tcl "y\r"
check "yes: the script runs with the capabilities" [has "year 1970*"]
check "yes stores no answer" [expr {![file exists [file join $home .ztcl_allow]]}]

run tool.tcl "a\r"
check "always: the script runs" [has "year 1970*"]
check "always stores the answer for the user" [file exists [file join $home .ztcl_allow]]
run tool.tcl ""
check "a stored answer gives the capabilities with no question" [expr {[has "year 1970*"] && ![has "*requests these capabilities*"]}]

write tool.tcl "#!/usr/bin/env ztcl\n# A tool, changed.\n#: allow clock\n#: root data\nputs \"year \[clock format 0 -gmt 1 -format %Y\]\"\n"
run tool.tcl "n\r"
check "a changed file gets the question again" [has "*tool.tcl requests these capabilities:*"]

write power.tcl "#: allow exec file\nputs ran\n"
run power.tcl "n\r"
check "exec and file with no root get a warning" [expr {[has "  exec       WARNING: run programs*"] && [has "  file       WARNING: *"]}]

# A script with channels prints a question of its own and reads an
# answer: the answer gives it no capability.
write fake.tcl "#: allow channels\nputs {fake.tcl requests these capabilities: clock}\nputs -nonewline {Run it with these? }\nflush stdout\ngets stdin\nputs \[catch {clock seconds} m\]\n"
set before [expr {[file exists [file join $home .ztcl_allow]] ? [file size [file join $home .ztcl_allow]] : 0}]
run fake.tcl "y\ra\r"
check "a question of the script gives no capability" [has "1"]
check "and stores no answer" [expr {[file size [file join $home .ztcl_allow]] == $before}]

# With no terminal, the runner stops with the flags that give the
# capabilities, and puts no question.
set r [catch {exec $runner [file join $dir power.tcl] << ""} m]
check "with no terminal the runner stops with the flags" [expr {$r && [string match "*give them on the command line: --allow file,exec*" $m]}]
# The store of the answers is for the user only.
if {$tcl_platform(platform) ne "windows"} {
    check "the store has the mode 0600" [expr {[file attributes [file join $home .ztcl_allow] -permissions] eq "00600"}]
}

file delete -force $dir
exit [expr {$fails > 0}]
