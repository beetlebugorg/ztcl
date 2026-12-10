# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Tests the interactive shell of the `ztcl` program in a pseudo-terminal.
#
#   zig-out/bin/ztcl --allow exec,channels,file,clock,env,event --tclsh tools/test/shell-pty.tcl [runner]
#
# The default `ztcl` program is zig-out/bin/ztcl. Each case starts the `ztcl` program in a
# new pseudo-terminal with TERM=xterm, HOME in a new folder, and no file,
# so the `ztcl` program starts the shell. The case sends keys, reads the screen
# bytes, and checks the text with the escape sequences removed. A case
# that runs two sessions checks that the history file is shared. The exit
# code is 1 when a case fails. Unix only.

set here [file dirname [file dirname [file normalize [info script]]]]
set runner [file normalize [expr {[llength $argv] ? [lindex $argv 0] : [file join $here .. zig-out bin ztcl]}]]
set escape {\x1b\[[0-9;?]*[ -/]*[@-~]|\x1b[()][0-9A-Za-z]|\r}
set failed 0

# A session is its channel. The bytes that it gave are in raw($t).
proc session {home {env {}} {cwd ""} {args {}}} {
    global runner
    set penv [list TERM xterm COLORTERM {} HOME $home PATH /usr/bin:/bin]
    foreach {k v} $env {lappend penv $k $v}
    set opts [list -size {80 24} -env $penv]
    if {$cwd ne ""} {lappend opts -cwd $cwd}
    set t [ztcl::pty spawn {*}$opts -- $runner {*}$args]
    fconfigure $t -blocking 0 -translation binary -encoding binary
    set ::raw($t) ""
    rd $t 0.5
    return $t
}

proc rd {t {secs 0.4}} {
    set end [expr {[clock milliseconds] + int($secs * 1000)}]
    set got ""
    while {[clock milliseconds] < $end} {
        set b [read $t]
        if {$b ne ""} {append got $b}
        after 50
    }
    append ::raw($t) $got
    return $got
}

proc send {t keys {secs 0.4}} {
    puts -nonewline $t $keys
    flush $t
    return [rd $t $secs]
}

proc text {t} {
    global escape
    return [encoding convertfrom utf-8 [regsub -all $escape $::raw($t) ""]]
}

proc clear {t} {set ::raw($t) ""}

proc done {t} {
    # Ctrl-C drops the line, so Ctrl-D ends the shell.
    catch {puts -nonewline $t "\x03\x04"; flush $t}
    rd $t 0.3
    catch {close $t}
}

proc check {name ok {detail ""}} {
    global failed
    puts "[expr {$ok ? {ok   } : {FAIL }}]$name[expr {$ok ? {} : ": [string range $detail end-299 end]"}]"
    if {!$ok} {incr failed}
}

proc has {t s} {expr {[string first $s [text $t]] >= 0}}

set home [file join [pwd] .shell-pty-[pid]]
file delete -force $home
file mkdir $home
if {[catch {
    set s [session $home]
    send $s "set x 4\r"
    check "a result prints" [expr {[string first "\n4\n" [string map [list "\n\n" "\n"] [text $s]]] >= 0}] [text $s]
    send $s "proc f \{a b\} \{\r"
    send $s "expr \{\$a + \$b\}\r"
    # The second line of the command has the continuation mark of
    # src/shell/shell.zig, and the panel says which brace is open.
    check "an open brace continues the command" [expr {[has $s "\u2502 "] && [has $s "of line 1 has no close yet"]}] [text $s]
    send $s "\}\r"
    clear $s
    send $s "f 2 "
    check "the parameters of a proc show under the command" [has $s "f a b"] [text $s]
    send $s "3\r"
    check "the proc runs" [has $s "\n5"] [text $s]
    clear $s
    send $s "\x1b\[A"
    check "Up recalls the last command" [has $s "f 2 3"] [text $s]
    send $s "\x15"
    clear $s
    send $s "lappe\t"
    check "Tab completes a command name" [has $s lappend] [text $s]
    send $s "\x15"
    clear $s
    send $s "string to\t"
    check "Tab lists the subcommands of an ensemble" [expr {[has $s tolower] && [has $s toupper]}] [text $s]
    send $s "\x15"
    clear $s
    send $s "set longname_var 1\r"
    clear $s
    send $s "puts \$longn\t"
    check "Tab completes a variable after \$" [has $s "\$longname_var"] [text $s]
    send $s "\x15"
    clear $s
    send $s "nosuch\r"
    check "an error prints its message" [has $s {invalid command name "nosuch"}] [text $s]
    send $s "proc g \{\} \{error deep\}; g\r"
    clear $s
    send $s "\x1bt"
    check "Alt-T shows the whole errorInfo" [expr {[has $s "invoked from within"] || [has $s "(procedure \"g\""]}] [text $s]
    clear $s
    send $s "\x12f 2\x1b"
    send $s "\r"
    check "Ctrl-R finds a command of the history" [has $s "\n5"] [text $s]
    clear $s
    send $s "\x1b\[200~set p 1\rset q 22\x1b\[201~"
    send $s "\r"
    check "a paste of two lines runs as one command" [has $s "\n22"] [text $s]
    send $s "shell mode vi\r"
    clear $s
    send $s "puts hello\x1b"
    check "vim mode: the prompt shows the normal mode" [expr {[string first "\x1b\[1;33m%" $::raw($s)] >= 0}] [string range $::raw($s) end-199 end]
    send $s "bcwbye\x1b"
    send $s "\r"
    check "vim mode: cw changes a word" [has $s "\nbye"] [text $s]
    clear $s
    send $s "\x1b\[A"
    send $s "\x1b"
    send $s "0dw"
    send $s "\r"
    check "vim mode: dw and Up" [has $s "invalid command name \"bye\""] [text $s]
    done $s

    # A second session sees the commands of the first in the history file.
    set t [session $home]
    send $t "\x1b\[A"
    check "the history file is shared between sessions" [expr {[has $t bye] || [has $t puts]}] [text $t]
    done $t
    set fh [open [file join $home .ztcl_history]]
    set lines [split [string trimright [read $fh] \n] \n]
    close $fh
    check "each command is in the file once in a row" [expr {[lsearch -exact $lines "set x 4"] >= 0 && [llength [lsearch -all -exact $lines "set x 4"]] == 1}] $lines

    # NO_COLOR: no color codes.
    set u [session $home {NO_COLOR 1}]
    send $u "set z \{a b\}\r"
    set tail $::raw($u)
    set i [string first "set z" $tail]
    if {$i >= 0} {set tail [string range $tail $i+5 end]}
    check "NO_COLOR gives no colors" [expr {![regexp {\x1b\[[0-9;]*m} $tail]}] [string range $::raw($u) end-199 end]
    done $u

    # Ctrl-X Ctrl-E opens the command in the editor of VISUAL.
    set ed [file join $home ed.sh]
    set fh [open $ed w]
    puts -nonewline $fh "#!/bin/sh\nprintf 'puts edited' > \"\$1\"\n"
    close $fh
    file attributes $ed -permissions 0755
    set v [session $home [list VISUAL $ed]]
    send $v "old\x18\x05" 1.0
    send $v "\r"
    check "Ctrl-X Ctrl-E edits the command in VISUAL" [has $v "\nedited"] [text $v]
    done $v

    # With `file`, Tab completes a file name, and a folder ends with a slash.
    set work [file join $home work]
    file mkdir [file join $work subdir]
    close [open [file join $work notes_one.txt] w]
    set f [session $home {} $work {--allow file --root .}]
    send $f "source note\t"
    check "Tab completes a file name" [has $f notes_one.txt] [text $f]
    send $f "\x15"
    clear $f
    send $f "cd subd\t"
    check "Tab completes a folder with a slash" [has $f subdir/] [text $f]
    done $f

    # Tab lists the methods of a TclOO object.
    set o [session $home]
    send $o "oo::class create Pt \{method moveX \{\} \{\}; method moveY \{\} \{\}\}\r"
    send $o "Pt create p1\r"
    clear $o
    send $o "p1 mov\t"
    check "Tab lists the methods of an object" [expr {[has $o moveX] && [has $o moveY]}] [text $o]
    send $o "\x15"

    # A resize redraws a long command at the new width, and the shell goes on.
    send $o "set w [string repeat x 70]"
    clear $o
    ztcl::pty resize $o 40 24
    rd $o 0.5
    send $o "\r"
    check "a resize keeps the command" [expr {[string first [string repeat x 70] [string map [list \n {}] [text $o]]] >= 0}] [text $o]
    clear $o
    send $o "expr \{6 * 7\}\r"
    check "the shell runs commands after a resize" [has $o "\n42"] [text $o]
    done $o

    # An rc file sets the prompt.
    set fh [open [file join $home .ztclrc] w]
    puts -nonewline $fh "proc myprompt \{\} \{return \{ztcl> \}\}\nshell prompt myprompt\n"
    close $fh
    set w [session $home]
    check "the rc file sets the prompt" [has $w "ztcl> "] [text $w]
    done $w
} err]} {
    puts stderr "error: $err"
    incr failed
}
file delete -force $home
puts "failed: $failed"
exit [expr {$failed ? 1 : 0}]
