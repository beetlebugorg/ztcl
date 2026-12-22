# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Tests tools/bloat.tcl: each part passes on a right input and fails on a
# wrong one, with the text that names the cure. ztcl and ztk share this
# file (tools/shared.sha256 of ztk). It makes a small repository and small
# ELF and Mach-O files in a temp folder, and builds nothing.
#
#   tclsh tests/bloat.tcl
#
# It needs git, and perf of Linux for the cases of the start.

set tool [file join [file dirname [file dirname [file normalize [info script]]]] tools bloat.tcl]
set self [list [info nameofexecutable]]
if {[string match ztcl* [file tail [lindex $self 0]]]} {lappend self --allow file,channels,exec,env --tclsh}
if {[string match ztk* [file tail [lindex $self 0]]]} {lappend self --headless --allow file,channels,exec,env}
set tmp [file join [expr {[info exists env(TMPDIR)] ? $env(TMPDIR) : "/tmp"}] bloat-test.[pid]]
set bad 0

proc put {name data} {
    global tmp
    file mkdir [file dirname $tmp/$name]
    set f [open $tmp/$name wb]
    puts -nonewline $f $data
    close $f
}

# Runs the tool, and checks its exit status and a text of its output.
proc want {name code text args} {
    global tool self tmp bad
    set got [catch {exec {*}$self $tool -root $tmp {*}$args 2>@1} out opts]
    if {$got} {set got [lindex [dict get $opts -errorcode] 2]}
    if {$got eq $code && [string first $text $out] >= 0} {
        puts "ok   $name"
    } else {
        incr bad
        puts "FAIL $name: status $got, want $code with \"$text\"\n$out"
    }
}

proc zon {body} {
    put build.zig.zon ".{\n    .name = .t,\n    .dependencies = .{\n$body\n    },\n    .paths = .{ \"src\" },\n}\n"
}
set one [string map [list @ "\{"] {        // A comment with a @ brace.
        .one = .{
            .url = "https://example.org/one-1.2.tar.gz",
            .hash = "one-@",
        },}]
set two {
        .@"two" = .{ .url = "https://example.org/two-1.zip", .lazy = true },}

set list {
margin 10
package one MIT https://example.org/one- licenses/one.txt
package two LGPL-3.0 https://example.org/two- licenses/two.txt option
csource src/shim.c
lib load libc.so.6
lib load ld-test.so.2
lib open libgpu.so.1
lib load libSystem.B.dylib
lib open Metal.framework
size prog-x86_64-linux.tar.gz 1000
note web.tar.gz 1000
nosize SHA256SUMS
}

# A 64-bit ELF file: PT_INTERP, PT_LOAD, and PT_DYNAMIC with the library
# `needed`, and the text `data` in its segment.
proc elf {needed data} {
    set strings "\0$needed\0"
    set interp "/lib/ld-test.so.2\0"
    set at 232
    set dynAt [expr {$at + [string length $strings$interp]}]
    set dyn [binary format wuwuwuwuwuwu 1 1 5 [expr {0x1000 + $at}] 0 0]
    set body $strings$interp$dyn$data
    set size [expr {$at + [string length $body]}]
    set h "\x7fELF[binary format cucucux9 2 1 1]"
    append h [binary format susuiuwuwuwuiu[string repeat su 6] 2 62 1 0 64 0 0 64 56 3 0 0 0]
    set iAt [expr {$at + [string length $strings]}]
    foreach {type off len} [list 3 $iAt [string length $interp] 1 0 $size 2 $dynAt [string length $dyn]] {
        append h [binary format iuiuwuwuwuwuwuwu $type 4 $off [expr {0x1000 + $off}] 0 $len $len 1]
    }
    return $h$body
}

# A 64-bit Mach-O file with one LC_LOAD_DYLIB and the text `data`.
proc macho {lib data} {
    set name "$lib[string repeat \0 [expr {8 - [string length $lib] % 8}]]"
    set len [expr {24 + [string length $name]}]
    set cmd [binary format iuiuiuiuiuiu 12 $len 24 0 0 0]$name
    return [binary format iuiuiuiuiuiuiuiu 0xfeedfacf 0x0100000c 0 2 1 $len 0 0]$cmd$data
}

set code [catch {
    file mkdir $tmp
    exec git init -q $tmp
    put ci/bloat.txt $list
    put licenses/one.txt MIT
    put licenses/two.txt LGPL
    put src/shim.c ""
    put src/main.zig ""
    zon $one$two
    exec git -C $tmp add -A

    want "deps: each package and source is in the list" 0 "ok   package two: LGPL-3.0, an option of the build" deps
    zon "$one$two\n        .three = .{ .path = \"../three\" },"
    want "deps: a new package" 1 "FAIL package three (../three) is not in ci/bloat.txt" deps
    zon [string map {example.org/one evil.example/one} $one]$two
    want "deps: a package from another source" 1 "FAIL package one: its source is https://evil.example/one-1.2.tar.gz" deps
    zon $one[string map {{, .lazy = true} {}} $two]
    want "deps: an option that each build gets" 1 "FAIL package two: the list has it as an option only" deps
    zon $one
    want "deps: a row with no package" 1 "FAIL package two: build.zig.zon does not have it" deps
    zon $one$two
    file delete $tmp/licenses/one.txt
    want "deps: no license text" 1 "FAIL package one: no file licenses/one.txt" deps
    put licenses/one.txt MIT
    put src/deep/new.cpp ""
    exec git -C $tmp add -A
    want "deps: a new C++ file" 1 "FAIL source src/deep/new.cpp is not in ci/bloat.txt" deps
    exec git -C $tmp rm -q -f src/deep/new.cpp src/shim.c
    want "deps: a row with no source" 1 "FAIL source src/shim.c: no file" deps

    put good [elf libc.so.6 "xx libgpu.so.1\0"]
    want "libs: each library of an ELF file is in the list" 0 "at the start: 2, named in the program: 2" libs $tmp/good
    put bad [elf libssl.so.3 ""]
    want "libs: a new library at the start" 1 "libssl.so.3 loads at the start" libs $tmp/bad
    put bad [elf libgpu.so.1 ""]
    want "libs: a library of `lib open` at the start" 1 "libgpu.so.1 loads at the start" libs $tmp/bad
    # The name is on the edge of two blocks of the scan.
    put bad [elf libc.so.6 "[string repeat x 1048270]\0libextra.so.7\0"]
    want "libs: a new library that the program names" 1 "libextra.so.7 is a library that the program names" libs $tmp/bad
    put good [macho /usr/lib/libSystem.B.dylib "/System/Library/Frameworks/Metal.framework/Metal\0"]
    want "libs: each library of a Mach-O file is in the list" 0 "at the start: 1, named in the program: 2" libs $tmp/good
    put bad [macho /opt/lib/libssl.3.dylib ""]
    want "libs: a new library at the start of a Mach-O file" 1 "libssl.3.dylib loads at the start" libs $tmp/bad
    put bad [macho /usr/lib/libSystem.B.dylib "/System/Library/Frameworks/Extra.framework/Versions/A/Extra\0"]
    want "libs: a new framework that the program names" 1 "Extra.framework is a library that the program names" libs $tmp/bad
    put bad "text"
    want "libs: not a program" 1 "not a program of Linux, macOS, or Windows" libs $tmp/bad

    put dist/prog-1.0.0-beta.3-x86_64-linux.tar.gz [string repeat x 1100]
    put dist/SHA256SUMS ""
    want "size: a file at the end of its budget" 0 "ok   prog-x86_64-linux.tar.gz: 1100 bytes, budget 1100" size 1.0.0-beta.3 $tmp/dist
    put dist/prog-1.0.0-beta.3-x86_64-linux.tar.gz [string repeat x 1101]
    want "size: a file over its budget" 1 "FAIL prog-x86_64-linux.tar.gz: 1101 bytes, budget 1100" size 1.0.0-beta.3 $tmp/dist
    put dist/prog-1.0.0-beta.3-x86_64-linux.tar.gz ""
    put dist/new-1.0.0-beta.3.zip 12345
    want "size: a file with no budget" 1 "FAIL new.zip: 5 bytes, and ci/bloat.txt has no budget" size 1.0.0-beta.3 $tmp/dist

    # A row `note` prints the growth and never fails.
    file delete -force $tmp/dist
    put dist/web-1.0.0-beta.3.tar.gz [string repeat x 1100]
    want "size: a file of a note at the margin" 0 "ok   web.tar.gz: 1100 bytes, 1000 in the list" size 1.0.0-beta.3 $tmp/dist
    put dist/web-1.0.0-beta.3.tar.gz [string repeat x 5000]
    want "size: a file of a note that grew" 0 "note web.tar.gz: 5000 bytes, 1000 in the list, with no budget. It grew" size 1.0.0-beta.3 $tmp/dist

    # A dry run of a branch has its name in place of a version.
    file delete -force $tmp/dist
    foreach tag {main check28-strip 1.0.0 x86_64} {
        put dist/prog-$tag-x86_64-linux.tar.gz [string repeat x 1100]
        want "size: a file with the tag $tag" 0 "ok   prog-x86_64-linux.tar.gz: 1100 bytes, budget 1100" size $tag $tmp/dist
        put dist/prog-$tag-x86_64-linux.tar.gz [string repeat x 1101]
        want "size: a file with the tag $tag over its budget" 1 "FAIL prog-x86_64-linux.tar.gz: 1101 bytes" size $tag $tmp/dist
        file delete $tmp/dist/prog-$tag-x86_64-linux.tar.gz
    }
    put dist/prog-main-x86_64-linux.tar.gz ""
    want "size: another tag than the one of the file" 1 "FAIL prog-main-x86_64-linux.tar.gz: 0 bytes, and ci/bloat.txt has no budget" size other $tmp/dist
    want "size: no version" 2 "usage: " size $tmp/dist

    if {[auto_execok perf] eq "" || [auto_execok true] eq "" || [catch {exec perf stat -x, -e instructions:u -- true 2>@1} out] || ![regexp -line {^[0-9]+,} $out]} {
        puts "skip start: no counter of instructions on this machine"
    } else {
        set true [lindex [auto_execok true] 0]
        set rows "run {}\n"
        foreach cpu {x86_64 aarch64} {append rows "start most $cpu 1000000000\nstart least $cpu 1\n"}
        put ci/bloat.txt $list$rows
        want "start: a program under its limit" 0 "ok   start most: " start most $true
        want "start: a program over its limit" 1 "FAIL start least: " start least $true
        want "start: a kind with no row" 1 "no row `start other`" start other $true
        want "start: a program that fails" 1 "the program or perf failed" start most [lindex [auto_execok false] 0]
    }
    put ci/bloat.txt "$list\nsize a"
    want "a bad row of the list" 1 "ci/bloat.txt: bad row: size a" deps
} message]
file delete -force $tmp
if {$code} {puts "FAIL the test stopped: $message"; exit 1}
exit [expr {$bad ? 1 : 0}]
