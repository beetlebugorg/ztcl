# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Tests of tools/build/split-check.tcl on a small git repository: a good
# split, and each kind of loss that the tool must find.
#
# Use: ztcl --allow file,channels,exec,env --tclsh tests/dev/split-check.tcl

set top [file dirname [file dirname [file dirname [file normalize [info script]]]]]
set tool [file join $top tools build split-check.tcl]
# A hook of git sets GIT_DIR, which would name another repository.
foreach n [array names env GIT_*] {unset env($n)}
set fails 0
set dir [file join $top .zig-cache split-check-[pid]]

proc write {path text} {
    file mkdir [file dirname $path]
    set f [open $path w]
    puts -nonewline $f $text
    close $f
}

# Runs the tool on the split with `from` replaced by `to` in `file`: the
# exit code and the lines but for the last.
proc run {{file {}} {from {}} {to {}}} {
    write src/tests.zig $::list
    write src/a_tests.zig $::a
    write src/kit.zig $::kit
    if {$file ne ""} {
        set f [open $file]
        set text [read $f]
        close $f
        if {[string first $from $text] < 0} {error "no \"$from\" in $file"}
        write $file [string map [list $from $to] $text]
    }
    set code [catch {exec [info nameofexecutable] --allow file,channels,exec,env --tclsh $::tool HEAD} out]
    return [list $code [llength [regexp -all -inline -line {^(?:gone|new|another)} $out]]]
}

proc check {name got want} {
    if {$got ne $want} {
        puts "FAIL $name: got {$got}, want {$want}"
        incr ::fails
    } else {
        puts "ok   $name"
    }
}

set block "test {\n    _ = @import(\"x/t.zig\");\n    _ = @import(\"y/t.zig\");\n}\n"
set help "/// Helps.\nnoinline fn help(n: u32) u32 {\n    return n + 1;\n}\n"
set one "// One.\ntest \"one\" {\n    _ = help(1);\n}\n"
set two "test \"two\" {\n    _ = help(2);\n}\n"
set list "//! The list.\n\n[string map [list "\n\}" "\n    _ = @import(\"a_tests.zig\");\n\}"] $block]"
set kit "//! The kit.\n\npub $help"
set kit [string map {"pub ///" "///" "\nnoinline" "\npub noinline"} $kit]
set a "//! A.\n\nconst kit = @import(\"kit.zig\");\nconst help = kit.help;\n\n$two\n$one"

file mkdir $dir
set old [pwd]
cd $dir
set code [catch {
    write src/tests.zig "//! All.\n\n$block\n$help\n$one\n$two"
    exec git init -q
    exec git add src
    exec git -c user.name=t -c user.email=t@example.com commit -q -m a
    check "a good split" [run] {0 0}
    check "a changed number" [run src/a_tests.zig help(2) help(3)] {1 2}
    check "a changed name" [run src/a_tests.zig {"two"} {"too"}] {1 2}
    check "a changed comment" [run src/a_tests.zig {// One.} {// Won.}] {1 2}
    check "a changed helper" [run src/kit.zig {n + 1} {n + 2}] {1 3}
    check "a test that is gone" [run src/a_tests.zig $two {}] {1 1}
    check "a test that is there twice" [run src/a_tests.zig $two $two\n$two] {1 1}
    check "a file that is not in the list" [run src/tests.zig x/t.zig y/t.zig] {1 1}
    # A short name that leads to another declaration of the same type.
    set f [open src/other.zig w]
    puts $f "pub fn help(n: u32) u32 {\n    return n + 5;\n}"
    close $f
    exec git add src/other.zig
    exec git -c user.name=t -c user.email=t@example.com commit -q -m b
    check "a name of another file" [run src/a_tests.zig {const help = kit.help;} "const help = @import(\"other.zig\").help;"] {1 1}
    check "an import of another file" [run src/a_tests.zig {const kit = @import("kit.zig")} {const kit = @import("other.zig")}] {1 1}
} err]
cd $old
file delete -force $dir
if {$code} {puts "FAIL $err"; incr fails}
if {$fails} { puts "$fails failed"; exit 1 }
puts "all passed"
