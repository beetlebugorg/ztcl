# The test of the shell of the `ztcl` program on a pseudo terminal, with the
# cells of ztcl::vt: the fixed region under the prompt and the editor of
# commands of many lines (docs/dev/shell-design.md).
#   ztcl --allow exec,channels,file,clock,env,event --tclsh tools/test/shell-tui.tcl RUNNER
# Windows: give the `ztcl` program LOCALAPPDATA and USERPROFILE with --exec-env,
# since the pseudo console starts the child with no environment.
package require ztcl::vt
set runner [lindex $argv 0]
set fails 0
proc check {name ok} {
    puts "[expr {$ok ? {ok  } : {FAIL}}] $name"
    if {!$ok} {
        incr ::fails
        puts [string map {│ | ─ - ╭ + ╮ + ╰ + ╯ +} [screen]]
    }
}

set vt [ztcl::vt new -size {80 24}]
# A home of the test: no history and no rc file of the user.
set home [file join [pwd] .zig-cache shell-tui-home]
file mkdir $home
set penv [list TERM xterm-256color COLORTERM truecolor HOME $home USERPROFILE $home]
set t [ztcl::pty spawn -size {80 24} -env $penv -- $runner]
fconfigure $t -blocking 0 -encoding utf-8 -translation lf
proc pump {ms} {
    set until [expr {[clock milliseconds] + $ms}]
    while {[clock milliseconds] < $until} {
        set b [read $::t]
        if {$b ne ""} { ztcl::vt feed $::vt $b }
        after 20
    }
}
proc screen {} { join [ztcl::vt rows $::vt] \n }
proc rows {} { ztcl::vt rows $::vt }
proc key {k} { puts -nonewline $::t $k; flush $::t }
proc rowOf {pat} {
    set i 0
    foreach r [rows] { if {[string match $pat $r]} { return $i }; incr i }
    return -1
}

pump 1500
set p0 [rowOf "%"]
check "the prompt" [expr {$p0 >= 0}]

# A command of many lines: Enter after an open brace indents the next
# line, and the region shows the open brace under a rule.
key "proc f {} \{\r"
pump 500
set rs [rows]
check "the prompt keeps its row" [expr {[rowOf "% proc f \{\} \{*"] == $p0}]
# The cursor is after the indent: "  │ " and 4 spaces.
lassign [ztcl::vt cursor $vt] ccol crow
check "the continuation row is indented" [expr {[string match "  │*" [lindex $rs [expr {$p0 + 1}]]] && $crow == $p0 + 1 && $ccol == 8}]
check "a rule opens the region" [string match "─────*" [lindex $rs [expr {$p0 + 2}]]]
check "the region names the open brace" [string match "*\{ of line 1 has no close yet*" [lindex $rs [expr {$p0 + 3}]]]
key "return 42\r\}"
pump 400
check "a } at the start of a line goes back" [expr {[rowOf "  │ \}*"] >= 0}]
key "\r"
pump 600
check "the region is gone after Enter" [expr {[rowOf "*has no close yet*"] < 0 && [rowOf "─────*"] < 0}]

key "f\r"
pump 600
check "the proc runs" [expr {[rowOf "42"] >= 0}]

# The usage line of a command: in the region, under the rule.
key "lsort "
pump 500
check "the usage line of lsort" [expr {[rowOf "lsort ?OPTION ...? LIST*"] > [rowOf "% lsort*"]}]
check "the usage line gives the number of the argument" [expr {[rowOf "lsort ?OPTION ...? LIST   argument 1 of 1"] >= 0}]
key "\x03"
pump 400
check "Ctrl-C clears the region" [expr {[rowOf "*?OPTION ...? LIST*"] < 0}]
# The usage line after options and arguments: the number of the argument,
# and the options with a mark on each one given.
key "regsub -all {\[aeiou\]} \$text "
pump 600
check "the usage line counts the arguments after the options" [expr {[rowOf "regsub ?OPTION ...? EXP STRING SUBSPEC ?VARNAME?   argument 3 of 3–4"] >= 0}]
check "the usage line marks the option given" [expr {[rowOf "-all ✓  -nocase*"] >= 0}]
key "\x03"
pump 400

# The help view: F1 opens the entry of the command on the alternate
# screen, Tab and Enter put an example in the line, and Escape gives back
# the rows above the prompt as they were.
set above [lrange [rows] 0 [expr {[lindex [ztcl::vt cursor $vt] 1] - 1}]]
key "lsort \x1bOP"
pump 800
check "F1 opens the help of the command" [expr {[string match "lsort  command reference*" [lindex [rows] 0]] && [rowOf "Gives a sorted copy of a list."] >= 0}]
check "the help has the examples" [expr {[rowOf "*lsort -integer {10 9 100}  → 9 10 100*"] >= 0}]
key "\t\r"
pump 800
check "Enter puts the example in the line" [expr {[rowOf "% lsort {pear apple fig}"] >= 0}]
check "the rows above the prompt are as they were" [expr {[lrange [rows] 0 [expr {[llength $above] - 1}]] eq $above}]
key "\x1bOP"
pump 800
key "\x1b"
pump 800
check "Escape closes the help" [expr {[rowOf "lsort  command reference*"] < 0 && [rowOf "% lsort {pear apple fig}"] >= 0}]
key "\x03"
pump 400

# In the place of a subcommand, Tab gives subcommands only (#1130): the
# folder of the test has build.zig, and `string` has no subcommand
# that starts with bu.
key "string tou\t"
pump 600
check "Tab completes the subcommand toupper" [expr {[rowOf "% string toupper *"] >= 0 || [rowOf "% string toupper"] >= 0}]
key "\x03string bu\t"
pump 600
check "Tab after a subcommand prefix lists no file" [expr {[rowOf "*build.zig*"] < 0 && [rowOf "% string bu"] >= 0}]
key "\x03"
pump 400

# The completion menu at the word: no rule, a row for each item with the
# mark of its kind and one line of the reference, a footer, and the keys.
lassign [ztcl::vt cursor $vt] c0 r0
key "string ma\t"
pump 600
set pr [rowOf "% string ma"]
set r1 [lindex [rows] [expr {$pr + 1}]]
check "the prompt keeps its row when the menu opens" [expr {$pr == $r0}]
check "the menu starts at the column of the word" [expr {[string first "› map" $r1] == 10 && [string trim [string range $r1 0 8]] eq ""}]
check "a row of the menu has one line of the reference" [string match "*Replaces each key*" $r1]
check "the menu has no rule over it" [expr {[rowOf "─────*"] < 0}]
check "the footer of the menu" [expr {[rowOf "*2 of 2 · Tab next*"] == $pr + 3}]
key "\t\t\x1b\[Z"
pump 600
check "Tab, Tab, and Shift-Tab select map" [expr {[rowOf "% string map"] == $pr}]
key "\r"
pump 600
check "Enter keeps the item in the line and runs no command" [expr {[rowOf "% string map"] == $pr && [rowOf "*Tab next*"] < 0}]
key "\x03"
pump 400

key "\x04"
pump 800
check "Ctrl-D ends the shell" [expr {[ztcl::pty status $t] ne "running"}]
close $t
file delete -force $home
exit [expr {$fails > 0}]
