# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Tests tools/build/dead-tests.tcl on a small tree: a test that a program
# runs passes, and a file that no test block reaches fails.
#
#   tclsh tests/dev/dead-tests.tcl

set tool [file join [file dirname [file dirname [file dirname [file normalize [info script]]]]] tools build dead-tests.tcl]
set self [list [info nameofexecutable]]
if {[string match ztcl* [file tail [lindex $self 0]]]} {lappend self --allow file,channels --tclsh}
set tmp [file join [expr {[info exists env(TMPDIR)] ? $env(TMPDIR) : "/tmp"}] dead-tests.[pid]]
set bad 0

proc put {name text} {
    file mkdir [file dirname $::tmp/$name]
    set f [open $::tmp/$name w]
    fconfigure $f -encoding utf-8 -translation lf
    puts -nonewline $f $text
    close $f
}

proc want {name code text} {
    set got [catch {exec {*}$::self $::tool -root $::tmp 2>@1} out]
    if {$got == $code && [string first $text $out] >= 0} {
        puts "ok   $name"
    } else {
        incr ::bad
        puts "FAIL $name: status $got, want $code with \"$text\"\n$out"
    }
}

set code [catch {
    want "no list of names" 1 "run zig build test-names"
    put src/main.zig "test {\n    _ = @import(\"a/one.zig\");\n}\ntest \"a \\\"quoted\\\" name \\u{e9}\" {\n}\n"
    put src/a/one.zig "test \"one\" {\n}\ntest helper {\n}\nconst S = struct {\n    test \"in a struct\" {\n    }\n};\n"
    put src/b/own.zig "test \"own\" {\n}\n"
    put src/win.zig "test \"windows only\" {\n}\n"
    put src/none.zig "const x = 1;\n"
    put tools/build/dead-tests.tsv "# comment\nsrc/win.zig\tWindows\n"
    put zig-out/test-names/0.txt "root src/main.zig\nmain.test_0\nmain.test.a \"quoted\" name \u00e9\na.one.test.one\na.one.decltest.helper\na.one.S.test.in a struct\n"
    put zig-out/test-names/1.txt "root src/b/own.zig\nown.test.own\n"
    want "each test runs, in two programs" 0 "ok   5 of 6 tests of src/ run"
    put src/a/two.zig "test \"one\" {\n}\n"
    want "a file that no test block reaches, with the name of another test" 1 "FAIL src/a/two.zig: no test program runs the test \"one\""
    file delete $tmp/src/a/two.zig
    put src/a/one.zig "test \"one\" {\n}\ntest other {\n}\n"
    want "a decltest that no program has" 1 "FAIL src/a/one.zig: no test program runs the test \"other\""
    put src/a/one.zig "test \"one\" {\n}\n"
    file delete $tmp/src/win.zig
    want "a row with no file" 1 "FAIL dead-tests.tsv: src/win.zig matches no file with a test"
    put src/win.zig "test \"windows only\" {\n}\n"
    # A reason of systems and processors excuses only the other hosts.
    set os [string map {Darwin macOS {Windows NT} Windows} $tcl_platform(os)]
    set cpu [string map {x86_64 x86-64 amd64 x86-64 aarch64 arm64} $tcl_platform(machine)]
    set far [expr {$os eq "Windows" ? "macOS" : "Windows"}]
    set farcpu [expr {$cpu eq "arm64" ? "x86-64" : "arm64"}]
    foreach {reason code} [list $far 0 $farcpu 0 "$os $farcpu" 0 "$far, $os $farcpu" 0 "the module x" 0 "$os only with x" 0 \
        $os 1 $cpu 1 "$os $cpu" 1 "$far, $os" 1 "$far $cpu, $os $cpu" 1] {
        put tools/build/dead-tests.tsv "src/win.zig\t$reason\n"
        want "the reason \"$reason\"" $code [expr {$code ? "FAIL src/win.zig: no test program runs" : "each other one has a reason"}]
    }
    put tools/build/dead-tests.tsv "src/win.zig\n"
    want "a row with no reason" 1 "FAIL dead-tests.tsv: no reason for src/win.zig"
} message]
file delete -force $tmp
if {$code} {puts "FAIL the test stopped: $message"; exit 1}
exit [expr {$bad ? 1 : 0}]
