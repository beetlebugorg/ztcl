# The test of ztcl::lineedit on a pseudo terminal, with the cells of
# ztcl::vt: the menu of the candidates, the history, a paste, the errors,
# and the output above the line (ztcl#1376).
#   ztcl --allow exec,channels,file,clock,env,event --tclsh tools/test/lineedit-tui.tcl RUNNER
package require ztcl::vt
set runner [lindex $argv 0]
set fails 0
proc check {name ok} {
    puts "[expr {$ok ? {ok  } : {FAIL}}] $name"
    if {!$ok} {
        incr ::fails
        puts [string map {│ | ─ -} [join [rows] \n]]
        puts "log: [log]"
    }
}
set dir [file join [pwd] .zig-cache lineedit-tui-[pid]]
file mkdir $dir
set logfile [file join $dir log.txt]

# Starts the program `body` on a terminal. It logs its results in a file,
# which the checks read: the screen shows only the line and the output.
proc start {body {size {60 12}}} {
    set f [open $::logfile w]; close $f
    set app [file join $::dir app.tcl]
    set f [open $app w]
    fconfigure $f -encoding utf-8
    puts $f "set logfile [list $::logfile]"
    puts $f {proc log {t} { set f [open $::logfile a]; fconfigure $f -encoding utf-8; puts $f $t; close $f }}
    puts $f $body
    close $f
    set ::vt [ztcl::vt new -size $size]
    set ::t [ztcl::pty spawn -size $size -- $::runner --allow tui,channels,file,event,clock,interp --tclsh $app]
    fconfigure $::t -blocking 0 -encoding utf-8 -translation lf
}
proc stop {} { catch { close $::t }; ztcl::vt delete $::vt }
proc pump {} {
    set b [read $::t]
    if {$b ne ""} { ztcl::vt feed $::vt $b }
}
proc rows {} { ztcl::vt rows $::vt }
proc log {} { set f [open $::logfile]; fconfigure $f -encoding utf-8; set d [read $f]; close $f; return [string trimright $d \n] }
proc key {k} { puts -nonewline $::t $k; flush $::t }
# Waits until `cond` is true, 10 seconds at most.
proc until {cond} {
    set end [expr {[clock milliseconds] + 10000}]
    while {[clock milliseconds] < $end} {
        pump
        if {[uplevel #0 [list expr $cond]]} { return 1 }
        after 10
    }
    return 0
}
proc rowOf {pat} { lsearch -glob [rows] $pat }

# One input after the other, and the errors of Ctrl-C and Ctrl-D.
start {
    log [ztcl::lineedit -prompt "name: "]
    log [ztcl::lineedit -prompt "again: " -history {alpha beta}]
    log [list [catch { ztcl::lineedit -prompt "c: " } m o] $m [dict get $o -errorcode]]
    log [list [catch { ztcl::lineedit -prompt "d: " } m o] $m [dict get $o -errorcode]]
    puts "after"
    log [string length [gets stdin]]
}
check "the prompt" [until {[rowOf "name:*"] == 0}]
key "Zo\u00eb x\x7f\x7f\r"
check "a line with an edit" [until {[log] eq "Zo\u00eb"}]
check "the next prompt is below" [until {[rowOf "again:*"] == 1}]
key "\x1b\[A\x1b\[A\r"
check "Up goes through the history" [until {[lindex [split [log] \n] 1] eq "alpha"}]
until {[rowOf "c:*"] == 2}
key "abc\x03"
check "Ctrl-C is an error" [until {[lindex [split [log] \n] 2] eq "1 {the input was interrupted} {ZTCL LINEEDIT INTERRUPT}"}]
until {[rowOf "d:*"] == 3}
key "\x04"
check "Ctrl-D on an empty line is an error" [until {[lindex [split [log] \n] 3] eq "1 {end of the input} {ZTCL LINEEDIT EOF}"}]
until {[rowOf "after"] == 4}
key "12345\r"
check "the terminal has its normal mode after it" [until {[lindex [split [log] \n] 4] == 5 && [rowOf "12345"] == 5}]
stop

# The keys that a person types before the prompt is there.
start { log [ztcl::lineedit -prompt "1: "]; after 200; log [ztcl::lineedit -prompt "2: "]; log [ztcl::lineedit -prompt "3: "] }
until {[rowOf "1:*"] == 0}
key "one\rtwo\r"
after 100
key "three\r"
check "no typed key is lost" [until {[log] eq "one\ntwo\nthree"}]
stop

# The menu. The candidates have two characters of 2 bytes before them.
start {
    proc comp {text at} {
        log [list $text $at]
        set start [expr {[string last " " [string range $text 0 $at-1]] + 1}]
        set word [string range $text $start $at-1]
        set got {}
        foreach w {apple apricot banana cherry} { if {[string match $word* $w]} { lappend got $w } }
        list $start $at $got
    }
    while 1 { log [ztcl::lineedit -prompt "> " -complete comp] }
}
until {[rowOf ">*"] == 0}
key "\u00e9\u00e9 b\t"
check "one candidate goes into the text" [until {[rowOf "> \u00e9\u00e9 banana"] == 0}]
check "the command gets the text and the cursor in characters" [expr {[log] eq "{\u00e9\u00e9 b} 4"}]
key " ap\t"
check "more candidates open a menu" [until {[rowOf "*apple*"] == 1 && [rowOf "*apricot*"] == 2 && [rowOf "*1 of 2*"] == 3}]
key "\t\t"
check "Tab goes through them" [until {[rowOf "> \u00e9\u00e9 banana apricot"] == 0}]
key "\x1b"
check "Escape puts the text back" [until {[rowOf "> \u00e9\u00e9 banana ap"] == 0 && [rowOf "*apple*"] < 0}]
key "\t\x1b\[Z\r"
check "Shift-Tab and Enter take the last one" [until {[rowOf "> \u00e9\u00e9 banana apricot"] == 0 && [rowOf "*of 2*"] < 0}]
key "\r"
check "Enter ends the input" [until {[lindex [split [log] \n] end] eq "\u00e9\u00e9 banana apricot"}]
stop

# A paste, and more than one line.
start { log [list [ztcl::lineedit -prompt "> " -multiline 1]]; log [list [ztcl::lineedit -prompt "> "]] }
until {[rowOf ">*"] == 0}
key "\x1b\[200~a\rb \{\rc\x1b\[201~\x1b\rd\r"
check "a paste and Alt-Enter give lines" [until {[log] eq [list [list "a\nb \{\nc\nd"]] || [log] eq [list "a\nb \{\nc\nd"]}]
until {[rowOf ">"] == 4}
key "\x1b\[200~x\ry\x1b\[201~\r"
check "one line has no newline" [until {[string match "*{x y}" [log]]}]
stop

# A text with more rows than the terminal.
start { log [string length [ztcl::lineedit -prompt "> " -multiline 1]] } {20 6}
until {[rowOf ">*"] == 0}
set long {}
for {set i 0} {$i < 30} {incr i} { lappend long "row $i" }
key "\x1b\[200~[join $long \r]\x1b\[201~"
check "a long text shows its end" [until {[rowOf "*row 29"] == 4}]
key "\x7f8"
check "and an edit draws one line" [until {[rowOf "*row 28"] == 3 && [lindex [rows] 4] eq "  \u2502 row 28"}]
key "\r"
check "the whole text is the result" [until {[log] eq [string length [join $long \n]]}]
stop

# Output above the line while a person types.
start {
    set n 0
    proc tick {} { puts "line [incr ::n]"; if {$::n < 20} { after 20 tick } }
    proc got {text} { log $text; puts -nonewline "open"; ztcl::lineedit -prompt "> " -async got -cancel {cancelled now}; puts -nonewline "part"; after 50 {puts " two"; puts stderr "from stderr"} }
    proc cancelled {a why} { log [list $a $why]; set ::done 1 }
    interp create kid
    ztcl::lineedit -prompt "> " -async got
    log [catch { ztcl::lineedit } m]$m
    tick
    after 500 { kid eval { puts "from a child" } }
    vwait done
}
until {[rowOf ">*"] >= 0}
foreach c {h e l l o} { key $c; for {set i 0} {$i < 4} {incr i} { pump; after 15 } }
check "the line stays below the output" [until {[lindex [rows] 10] eq "from a child" && [lindex [rows] 11] eq "> hello" && [lindex [rows] 9] eq "line 20"}]
check "a second line is an error" [string match "1another ztcl::lineedit has the terminal" [log]]
check "each line of the output is there once" [expr {[llength [lsearch -all [rows] "line *"]] == 10}]
key "\r"
check "the text goes to the command" [until {[lindex [split [log] \n] end] eq "hello"}]
check "an open row before the line stays" [until {[rowOf "open"] >= 0 && [rowOf "open"] == [rowOf "part*"] - 1}]
check "a text with no newline goes on" [until {[rowOf "part two"] >= 0 && [rowOf "from stderr"] == [rowOf "part two"] + 1 && [rowOf ">"] == [rowOf "from stderr"] + 1}]
key "\x1b"
after 100
key "x\x03"
check "Ctrl-C calls -cancel" [until {[lindex [split [log] \n] end] eq "now interrupt"}]
stop

# An error of -complete, the end of the line by the script, and a lone
# Escape in the event loop.
start {
    proc bgerror {m} { log "bg $m" }
    proc comp {text at} { if {$text eq "stop"} { ztcl::lineedit -async {}; after 50 {set ::done 1}; return {} }; error "no candidates" }
    ztcl::lineedit -prompt "> " -async log -complete comp
    vwait done
    puts "ended"
    log [gets stdin]
}
until {[rowOf ">*"] == 0}
key "\t"
check "an error of -complete is in the background" [until {[log] eq "bg no candidates"}]
key "stop"
check "and the line stays" [until {[rowOf "> stop"] >= 0}]
key "\t"
check "a script ends the line" [until {[rowOf "ended"] >= 0}]
key "plain\r"
check "and the terminal has its normal mode" [until {[lindex [split [log] \n] end] eq "plain"}]
stop

# A key while a -complete waits in the event loop: the loop must sleep.
if {[file exists /proc/self/stat]} {
    start {
        proc cpu {} { set f [open /proc/self/stat]; set d [read $f]; close $f; expr {[lindex $d 13] + [lindex $d 14]} }
        proc comp {text at} {
            log waits
            set t [cpu]
            after 1000 {set ::x 1}
            vwait ::x
            log "ticks [expr {[cpu] - $t}]"
            list 0 $at {{slow text}}
        }
        ztcl::lineedit -prompt "> " -async log -complete comp
        vwait forever
    }
    until {[rowOf ">*"] == 0}
    key "s\t"
    until {[log] eq "waits"}
    key "!"
    until {[string match "*ticks*" [log]]}
    # One tick is 10 ms.
    check "a key during a slow -complete takes no CPU time" [expr {[lindex [log] end] < 30}]
    check "and the key comes after the candidate" [until {[rowOf "> slow text!"] == 0}]
    stop
}

# A new size of the window.
start { ztcl::lineedit -prompt "> " -async log; vwait forever }
until {[rowOf ">*"] == 0}
key "some words of a text"
until {[rowOf "> some words of a text"] == 0}
ztcl::pty resize $t 14 12
ztcl::vt resize $vt 14 12
check "a narrow window wraps the text" [until {[rowOf "> some words o"] >= 0 && [rowOf "f a text"] == [rowOf "> some words o"] + 1}]
stop

file delete -force $dir
puts [expr {$fails ? "$fails failed" : "all ok"}]
exit [expr {$fails > 0}]
