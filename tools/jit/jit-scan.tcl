# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Checks the security rules of the JIT that need the `ztcl` program.
#
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/jit/jit-scan.tcl [-r runner]
#
# 1. No script constant in code. A script uses the integers 0x13371337
#    and 0x0BADC0DE in `expr`, `incr`, `set`, and compares. The `ztcl` program
#    compiles each proc with `--jit-dump`. No dump file has the four
#    bytes of either number, in either byte order. A second run adds
#    tier 2, and at least one loop must compile to tier 2.
# 2. Bounds. A proc with 2049 local variables, a proc with more than
#    32 768 bytecode instructions, and a proc with a word of 2049 parts
#    stay in the interpreter: each one counts in `failed`, and the
#    output equals the output with no JIT.
# 3. The limits. A script defines 100 000 procs with one `eval` and
#    calls each one two times with `--mem 2147483648`. It ends,
#    `code_bytes + data_bytes` is at most the JIT memory limit, and the
#    output equals the output with no JIT.
# 4. The maps. The suite runner runs `expr.test` of the Tcl source with
#    the JIT at threshold 0, then `testjitmaps`: no mapping of the
#    process is writable and executable. On macOS, the `MAP_JIT` region
#    of arm64 has both rights by design, and the check is that a write
#    of the calling thread to it faults.
#
# Run the tool under the memory cap of AGENTS.md. The exit code is 1
# when a check fails.

source [file join [file dirname [file dirname [file normalize [info script]]]] lib run.tcl]
source [file join [file dirname [file dirname [file normalize [info script]]]] lib fetch.tcl]
set here [file dirname [file dirname [file normalize [info script]]]]
set root [file dirname $here]
set runner [file join $root zig-out bin ztcl]
if {[lindex $argv 0] eq "-r"} {
    set runner [lindex $argv 1]
} elseif {[llength $argv]} {
    exit 2
}
if {[file pathtype $runner] ne "absolute"} {set runner [file join [pwd] $runner]}
set src [fetch::tcl $root core-8-6-16]
set work [run::tmpdir ztcl-scan]
set tests $src/tests
set suite [file join [file dirname $runner] ztcl-suite]
set bad 0
set limit [expr {16 << 20}]

# Runs a script with the `ztcl` program. It gives a list of the stdout, the exit
# status, and a dict of the fields of the `jit` line of the standard error.
proc runScript {flags script} {
    set f [open $::work/s.tcl w]
    puts -nonewline $f $script
    close $f
    set r [run::split -timeout 600 $::runner --compute 100000000 {*}$flags $::work/s.tcl]
    set stats [dict create]
    foreach line [split [encoding convertfrom utf-8 [dict get $r err]] \n] {
        if {[string first "jit " $line] == 0} {
            foreach kv [lrange $line 1 end] {
                set i [string first = $kv]
                set k [string range $kv 0 [expr {$i - 1}]]
                set v [string range $kv [expr {$i + 1}] end]
                # Most fields are counts. A field such as `state=on` stays a word.
                dict set stats $k [expr {[regexp {^-?[0-9]+$} $v] ? $v : $v}]
            }
        }
    }
    return [list [dict get $r out] [dict get $r code] $stats]
}
proc stat {stats k} {expr {[dict exists $stats $k] ? [dict get $stats $k] : 0}}
proc check {name ok {detail ""}} {
    puts "$name: [expr {$ok ? "ok" : "FAIL"}][expr {$detail ne "" ? " ($detail)" : ""}]"
    if {!$ok} {incr ::bad}
}

# 1. No script constant in code.
set consts {0x13371337 0x0BADC0DE}
set script {
proc a {x} { set y 0x13371337; set z [expr {$x + 0x13371337}]; incr z 0x0BADC0DE; if {$z == 0x0BADC0DE} { return 1 }; return [expr {$x < 0x13371337}] }
proc b {x} { set s 0; for {set i 0} {$i < 0x13371337} {incr i 0x0BADC0DE} { incr s $i; if {$s > 0x0BADC0DE} break }; return $s }
proc c {x} { set k [expr {$x * 0x0BADC0DE}]; set m [expr {$k - 0x13371337}]; if {$m != 0x13371337} { incr m 322376503 }; return [list $k $m [expr {$x == 195936478}]] }
proc d {x} { while {$x < 0x0BADC0DE} { set x [expr {$x + 0x13371337}] }; return $x }
puts [a 1]; puts [b 2]; puts [c 3]; puts [d 4]
}
# The second run adds tier 2 at a loop count of 1, so the loops of `b`
# and `d` also compile to tier 2. The dump then has the tier 2 code.
foreach {tier flags need2} [list "tier 1" {--no-jit-tier2} 0 "tier 2" {--jit-tier2-count 1} 1] {
    set dump $work/dump[llength $flags]
    file mkdir $dump
    lassign [runScript [concat {--jit-threshold 0 --jit-stats --jit-dump} [list $dump] $flags] $script] out rc st
    set files [lsort [glob -nocomplain -tails -directory $dump *]]
    set hits {}
    foreach f $files {
        set data [run::readBinary $dump/$f]
        foreach c $consts {
            foreach pat [list [binary format i [expr $c]] [binary format I [expr $c]]] {
                if {[string first $pat $data] >= 0} {lappend hits "$f has [binary encode hex $pat]"}
            }
        }
    }
    set ok [expr {$rc == 0 && [llength $files] >= 4 && [llength $hits] == 0 && (!$need2 || [stat $st tier2] >= 1)}]
    check "no script constant in code, $tier" $ok \
        "[llength $files] functions, tier2=[stat $st tier2], [expr {[llength $hits] ? [join $hits {; }] : {no hit}}]"
}

# 2. Bounds.
set many "proc many {} {\n"
for {set k 0} {$k < 2049} {incr k} {append many "set v$k $k\n"}
append many "return \[expr {\$v0 + \$v2048}\]\n}\n"
set long "proc long {} {\n set a 0\n[string repeat "incr a\n" 17000]return \$a\n}\n"
set wide "proc wide {} {\n set a x\n return \[string length \"[string repeat {$a} 2049]\"\]\n}\n"
set script "${many}${long}${wide}puts \[many\]; puts \[long\]; puts \[wide\]\n"
lassign [runScript {--no-jit} $script] ref rc0 -
lassign [runScript {--jit-threshold 0 --no-jit-tier2 --jit-stats} $script] out rc1 st
check "bounds: the three procs stay in the interpreter" \
    [expr {$rc0 == 0 && $out eq $ref && $rc1 == 0 && [stat $st failed] >= 3}] \
    "failed=[expr {[dict exists $st failed] ? [dict get $st failed] : "None"}], output [expr {$out eq $ref ? "equal" : "differs"}]"

# 3. The limits.
set script {
set text {}
for {set i 0} {$i < 100000} {incr i} { append text "proc p$i {x} {set s \$x; for {set k 0} {\$k < 2} {incr k} { incr s $i }; return \$s}\n" }
eval $text
set t 0
for {set r 0} {$r < 2} {incr r} { for {set i 0} {$i < 100000} {incr i} { incr t [p$i 1] } }
puts $t
}
lassign [runScript {--no-jit --mem 2147483648} $script] ref rc0 -
lassign [runScript {--no-jit-tier2 --mem 2147483648 --jit-stats} $script] out rc1 st
set used [expr {[stat $st code_bytes] + [stat $st data_bytes]}]
check "limits: 100 000 procs" \
    [expr {$rc0 == 0 && $rc1 == 0 && $out eq $ref && $used <= $limit && [stat $st compiled] > 0}] \
    "compiled=[expr {[dict exists $st compiled] ? [dict get $st compiled] : "None"}] failed=[expr {[dict exists $st failed] ? [dict get $st failed] : "None"}] code_bytes+data_bytes=$used limit=$limit"

# 4. The maps after expr.test.
if {![file exists $suite]} {
    check "maps: the suite runner exists" 0 $suite
} else {
    file mkdir $work/root
    set f [open $work/end.tcl w]
    puts $f {puts "jit-wx [testjitmaps]"}
    close $f
    set r [run::split -timeout 1200 $suite --jit-threshold 0 --no-jit-tier2 --jit-stats --compute 200000000 --mem 2147483648 \
        --allow package,interp,clock,channels,file,event --root $work/root --keep-going --scripts \
        $root/tools/suite/tcltest.tcl $tests/expr.test $root/tools/suite/tcltest-end.tcl $work/end.tcl]
    set text [encoding convertfrom utf-8 [dict get $r out]]
    set m [expr {[regexp -line {^jit-wx (-?[0-9]+)$} $text - wx] ? $wx : "None"}]
    set pass [expr {[regexp -line {^pass ([0-9]+) fail} $text - p] ? $p : "None"}]
    set comp [expr {[regexp {compiled=([0-9]+)} [encoding convertfrom utf-8 [dict get $r err]] - c] ? $c : "None"}]
    check "maps: no writable and executable mapping after expr.test" \
        [expr {$m eq "0" && $comp ne "None" && $comp > 0}] \
        "testjitmaps=$m, expr.test pass=$pass, compiled=$comp"
}
puts "total: $bad failed"
run::cleanup
file delete -force $work
exit [expr {$bad != 0}]
