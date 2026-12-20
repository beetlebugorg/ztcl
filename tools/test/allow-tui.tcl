# The test of the capability lines of a script (src/cli/scriptallow.zig,
# ztcl#1127) on a pseudo terminal, with the cells of ztcl::vt: the
# question of the `ztcl` program and each answer, the stored answer and a changed
# file, the warning of exec, and a script that prints a question of its
# own. The same question for the first run of a project with ztcl run
# (ztcl#1166).
#   ztcl --allow exec,channels,file,clock,env,event --tclsh tools/test/allow-tui.tcl RUNNER
# Windows: give the `ztcl` program USERPROFILE and SystemRoot with --exec-env,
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
set penv [list TERM xterm-256color HOME $home USERPROFILE $home]
if {[info exists ::env(SystemRoot)]} { lappend penv SystemRoot $::env(SystemRoot) }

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
# The screen is 400 columns wide, so a line of the question with the
# long path of a test folder stays on one row.
# Runs the `ztcl` program on the script NAME with the flags FLAGS in the folder
# CWD, sends PRE at once and KEYS after the question (or at once with no
# question), and gives the screen at the end.
proc run {name keys {pre ""} {flags {}} {cwd ""}} {
    drive [list $::runner {*}$flags [file join $::dir $name]] [expr {$cwd eq "" ? [pwd] : $cwd}] $keys $pre
}
# Runs `ztcl run` with the flags FLAGS in the folder of the project of
# the test, as `run` does.
proc prun {keys {flags {}}} {
    drive [list $::runner run {*}$flags] $::proj $keys ""
}
proc drive {cmd where keys pre} {
    set ::vt [ztcl::vt new -size {400 24}]
    set t [ztcl::pty spawn -size {400 24} -cwd $where -env $::penv -- {*}$cmd]
    fconfigure $t -blocking 0 -encoding utf-8 -translation lf
    if {$pre ne ""} {
        puts -nonewline $t $pre
        flush $t
    }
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

write tool.tcl "#!/usr/bin/env ztcl\n# A tool.\n#: allow random\n#: root data\nputs \"year \[clock format 0 -gmt 1 -format %Y\]\"\n"

run tool.tcl "n\r"
check "the question names the script, each capability, and the root" [expr {[has "*tool.tcl requests these capabilities:*"] && [has "  random     entropy of the system*"] && [has "  root       file and channels stay inside *data*"]}]
check "no: the script does not run" [expr {[has "*not run: the capabilities were not given*"] && ![has "year 1970*"]}]

run tool.tcl "y\r"
check "yes: the script runs with the capabilities" [has "year 1970*"]
check "yes stores no answer" [expr {![file exists [file join $home .ztcl_allow]]}]

run tool.tcl "a\r"
check "always: the script runs" [has "year 1970*"]
check "always stores the answer for the user" [file exists [file join $home .ztcl_allow]]
run tool.tcl ""
check "a stored answer gives the capabilities with no question" [expr {[has "year 1970*"] && ![has "*requests these capabilities*"]}]

write tool.tcl "#!/usr/bin/env ztcl\n# A tool, changed.\n#: allow random\n#: root data\nputs \"year \[clock format 0 -gmt 1 -format %Y\]\"\n"
run tool.tcl "n\r"
check "a changed file gets the question again" [has "*tool.tcl requests these capabilities:*"]

write power.tcl "#: allow exec file\nputs ran\n"
run power.tcl "n\r"
check "exec and file with no root get a warning" [expr {[has "  exec       WARNING: run programs*"] && [has "  file       WARNING: *"]}]

# A script with channels prints a question of its own and reads an
# answer: the answer gives it no capability.
write fake.tcl "#: allow channels\nputs {fake.tcl requests these capabilities: env}\nputs -nonewline {Run it with these? }\nflush stdout\ngets stdin\nputs \[catch {set ::env(HOME)} m\]\n"
set before [expr {[file exists [file join $home .ztcl_allow]] ? [file size [file join $home .ztcl_allow]] : 0}]
run fake.tcl "y\ra\r"
# The result of the script is 1 (::env does not exist). On a Unix
# terminal the echo of the answer comes before the question of the
# script, so the 1 is at the end of that row.
check "a question of the script gives no capability" [expr {[has "1"] || [has "Run it with these? 1"]}]
check "and stores no answer" [expr {[file size [file join $home .ztcl_allow]] == $before}]

# Keys typed before the question are dropped: an "a" and Enter
# sent at the start, then "n" after the question.
write early.tcl "#: allow random\nputs early-ran\n"
set before [file size [file join $home .ztcl_allow]]
run early.tcl "n\r" "a\r"
check "keys typed before the question are dropped" [expr {[has "*not run: the capabilities were not given*"] && ![has "early-ran*"] && [file size [file join $home .ztcl_allow]] == $before}]

# The store keeps what the question showed: with --allow random, the
# question shows env only, and a later run with no flag gets the
# question for random. clock and event are on by default (ztcl#2556),
# so they get no question.
write two.tcl "#: allow random env\nputs two-ran\n"
run two.tcl "a\r" "" {--allow random}
check "the question shows only what the command line did not give" [expr {[has "  env        read the environment*"] && ![has "  random     entropy*"] && [has "two-ran*"]}]
run two.tcl "n\r"
check "a stored answer covers only what the question showed" [has "  random     entropy*"]

# The store keeps the confinement: an answer given with --root counts
# for no run with the files of the host.
write files.tcl "#: allow file\nputs files-ran\n"
run files.tcl "a\r" "" [list --root [file join $dir data]]
check "with --root, file has no warning" [expr {[has "  file       the file command*"] && [has "files-ran*"]}]
run files.tcl "n\r"
check "the same file with no root gets the question and the warning" [has "  file       WARNING: *"]

# A root above the folder of the script gets a warning.
file mkdir [file join $dir sub]
write sub/up.tcl "#: allow file\n#: root ..\nputs up-ran\n"
run sub/up.tcl "n\r"
check "a root above the folder of the script gets a warning" [has "  root       WARNING: file and channels stay inside *"]
# A control character in the folder of #: root is an error.
write ctl.tcl "#: allow file\n#: root a\x1b\[2Jb\nputs ctl-ran\n"
run ctl.tcl ""
check "a control character in #: root is an error" [expr {[has "*:2: the line #: root has a control character*"] && ![has "ctl-ran*"]}]

# A --root of the command line counts by its real path: "--root data"
# from another folder is other files.
file mkdir [file join $dir w1 data] [file join $dir w2 data]
write rel.tcl "#: allow file\nputs rel-ran\n"
run rel.tcl "a\r" "" {--root data} [file join $dir w1]
check "an answer with --root data from one folder is stored" [has "rel-ran*"]
run rel.tcl "n\r" "" {--root data} [file join $dir w2]
check "the same words of --root from another folder get the question" [has "*rel.tcl requests these capabilities:*"]
# A root folder with a newline and a tab in its name stores no answer,
# so it cannot add a line to the store. The file system of Windows has
# no such names, so the check runs where the folder can be made.
set odd [file join $dir "x\ny\tz"]
if {![catch {file mkdir $odd}]} {
    set before [file size [file join $home .ztcl_allow]]
    run rel.tcl "a\r" "" [list --root $odd]
    check "a folder name with a control character stores no answer" [expr {[has "*the answer is not stored: the folder name has a control character*"] && [file size [file join $home .ztcl_allow]] == $before}]
}

# ztcl run: the first run of a project with capabilities gets the
# question with the path of its project file, and "always" is stored for
# the folder, the capabilities, and the code of the project (ztcl#1195).
set proj [file join $dir proj]
file mkdir $proj
proc project {allow {name demo}} {
    write proj/ztcl.project "format 1\nkind tool\nname $name\nmain main.tcl\nallow {$allow}\n"
}
project {clock exec}
write proj/main.tcl "puts \"proj-ran \[clock format 0 -gmt 1 -format %Y\] \$argv\"\n"
prun "n\r"
check "run: the question names the project file and each capability" [expr {[has "*ztcl.project requests these capabilities:*"] && [has "  clock      the clock*"] && [has "  exec       WARNING: run programs*"]}]
check "run: no, the project does not run" [expr {[has "*not run: the capabilities were not given*"] && ![has "proj-ran*"]}]
set before [file size [file join $home .ztcl_allow]]
prun "y\r"
check "run: yes, the project runs" [expr {[has "proj-ran 1970*"] && [file size [file join $home .ztcl_allow]] == $before}]
prun "a\r"
check "run: always, the project runs and the answer is stored" [expr {[has "proj-ran 1970*"] && [file size [file join $home .ztcl_allow]] > $before}]
prun "" {}
check "run: a stored answer gives the capabilities with no question" [expr {[has "proj-ran 1970*"] && ![has "*requests these capabilities*"]}]
set copy [file join $dir proj-copy]
file copy $proj $copy
drive [list $runner run] $copy "n\r" ""
check "run: the same project in another folder gets the question" [has "*proj-copy*ztcl.project requests these capabilities:*"]
# exec includes env (ztcl#1179), so the answer for exec covers env.
project {clock exec env}
prun ""
check "run: exec includes env, so an added env gets no question" [expr {[has "proj-ran 1970*"] && ![has "*requests these capabilities*"]}]
project {clock exec env socket}
prun "n\r"
check "run: a new capability of allow gets the question for it alone" [expr {[has "*ztcl.project requests these capabilities:*"] && [has "  socket     network sockets*"] && ![has "  clock      *"] && ![has "  exec       *"] && ![has "  env        *"] && ![has "proj-ran*"]}]
prun "a\r"
check "run: always for the new capability, the project runs" [expr {[has "  socket     network sockets*"] && [has "proj-ran 1970*"]}]
prun ""
check "run: the stored answer has the old and the new capability" [expr {[has "proj-ran 1970*"] && ![has "*requests these capabilities*"]}]
project {clock exec env socket} demo2
prun ""
check "run: a change of the project file outside allow gets no question" [expr {[has "proj-ran 1970*"] && ![has "*requests these capabilities*"]}]
project {clock env socket}
prun ""
check "run: a project with a capability less runs with no question" [expr {[has "proj-ran 1970*"] && ![has "*requests these capabilities*"]}]
project {clock exec env socket}
prun "n\r"
check "run: a capability that left allow and came back gets the question" [expr {[has "  exec       WARNING: run programs*"] && ![has "  clock      *"] && ![has "  env        *"] && ![has "  socket     *"] && ![has "proj-ran*"]}]
project {clock env}
write proj/main.tcl "# changed\nputs \"proj-ran \[clock format 0 -gmt 1 -format %Y\] \$argv\"\n"
prun "n\r"
check "run: changed code gets the question for each capability, with a line for it" [expr {[has "The code of the project changed since the answer \"always\" for it.*"] && [has "  clock      the clock*"] && [has "  env        read the environment variables*"] && ![has "proj-ran*"]}]
project {clock exec env}
prun "" {--allow clock,exec,env one}
check "run: --allow gives the capabilities with no question, and the words go to the project" [expr {[has "proj-ran 1970 one"] && ![has "*requests these capabilities*"]}]
set old [pwd]
cd $proj
set r [catch {exec $runner run << ""} m]
cd $old
# exec includes env, so the flag names exec and no env.
check "run: with no terminal the run stops with the flag" [expr {$r && [regexp {give them on the command line: --allow clock,exec(\n|$)} $m]}]
project {}
prun ""
check "run: a project with no capabilities gets no question" [expr {[has "proj-ran 1970*"] && ![has "*requests these capabilities*"]}]

# On Windows a store that another user can write counts as no store,
# and the answer always writes a new store with a DACL of the user only.
set icacls [file join [expr {[info exists ::env(SystemRoot)] ? $::env(SystemRoot) : {C:/Windows}}] System32 icacls.exe]
set store [file join $home .ztcl_allow]
if {[file exists $icacls]} {
    write acl.tcl "#: allow clock\nputs acl-ran\n"
    run acl.tcl "a\r"
    set acl [exec $icacls [file nativename $store]]
    check "always writes the store with a DACL of the user only" [expr {![string match *S-1-1-0* $acl] && ![string match {*Everyone*} $acl] && ![string match {*(I)*} $acl]}]
    run acl.tcl ""
    set asked [has "*acl.tcl requests these capabilities:*"]
    exec $icacls [file nativename $store] /grant *S-1-1-0:(W)
    run acl.tcl "n\r"
    check "a store that others can write gets the question" [expr {!$asked && [has "*acl.tcl requests these capabilities:*"]}]
}

# With no terminal, the `ztcl` program stops with the flags that give the
# capabilities, and puts no question.
set r [catch {exec $runner [file join $dir power.tcl] << ""} m]
check "with no terminal the runner stops with the flags" [expr {$r && [string match "*give them on the command line: --allow file,exec*" $m]}]
# The store of the answers is for the user only: mode 0600 where files
# have a mode (no -permissions on Windows). Tcl 9.1 writes the mode as
# 0o600, Tcl 8.6 as 00600.
if {![catch {file attributes [file join $home .ztcl_allow] -permissions} perm]} {
    check "the store has the mode 0600" [expr {$perm in {00600 0o600}}]
}

file delete -force $dir
exit [expr {$fails > 0}]
