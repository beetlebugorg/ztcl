# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Checks the edge runtimes (docs/build.md, ztcl#1387): the build of each
# target, a program in the runtime of this host, the errors of the parts
# that are not in it, the flags that win over -Dprofile=edge, and the
# message of a panic.
#
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tests/edge.tcl [ztcl]
#
# The default program is zig-out/bin/ztcl. It needs zig on the PATH. The
# programs run only on Linux, the only native system of the edge runtimes.

source [file join [file dirname [file normalize [info script]]] .. tools lib run.tcl]
set top [file dirname [file dirname [file normalize [info script]]]]
set ztcl [file normalize [expr {[llength $argv] ? [lindex $argv 0] : [file join $top zig-out bin ztcl]}]]
set tmp [run::tmpdir ztcl-edge]
set fail 0

proc put {path text} {
    set f [open $path wb]
    puts -nonewline $f $text
    close $f
}
proc check {name want got} {
    if {$want eq $got} {
        puts "ok: $name"
    } else {
        puts "FAIL: $name\n  want: $want\n  got:  $got"
        set ::fail 1
    }
}
# Builds with zig in the source folder. A failed build ends the test.
proc zig {args} {
    lassign [run::go zig build {*}$args] rc log
    if {$rc != 0} {
        puts "FAIL: zig build $args\n$log"
        exit 1
    }
    return $log
}
# The output of a program of `ztcl build` with the script `text`.
proc program {runtime allow text} {
    put $::tmp/p.tcl $text
    lassign [run::go $::ztcl build --runtime $runtime --allow $allow -o $::tmp/p $::tmp/p.tcl] rc log
    if {$rc != 0} {return "ztcl build: $log"}
    lindex [run::go $::tmp/p] 1
}
# The errors of the scripts of a list, one on each line.
proc errors {scripts} {
    set out {}
    foreach s $scripts {lappend out "catch [list $s] e; puts \$e"}
    join $out \n
}

cd $top
set log [zig edge-runtimes -p $tmp/edge]
set dir $tmp/edge/lib/ztcl/runtime-edge
foreach {t file} {x86_64-linux ztcl aarch64-linux ztcl wasm32-wasi ztcl.wasm} {
    check "the runtime of $t" 1 [file isfile $dir/$t/$file]
    check "the size of $t in the log" 1 [string match "*edge-$t: [file size $dir/$t/$file] bytes*" $log]
}

lassign [run::go zig build -Dprofile=edge -Dcext=true -p $tmp/none] rc log
check "the profile with -Dcext" {1 1} [list [expr {$rc != 0}] [string match "*-Dprofile=edge cannot have -Dcext*" $log]]

# The arguments after -Dprofile=edge win over the profile: the module text
# is in the build, and socket is not. tls needs socket, so it goes too.
zig -Dprofile=edge -Ddrop=socket,interp,jit,tls -Dmod-text=true -Dpanic-plant=true -p $tmp/flags
set flags $tmp/flags/bin/ztcl

if {$tcl_platform(os) eq "Linux"} {
    set arch [exec uname -m]
    set edge $dir/$arch-linux/ztcl
    check "a program" hi [program $edge {} "puts hi"]
    check "json, tls, and regexp" {{{"a":1}} 1 abc} [program $edge channels,socket {
        package require ztcl::json
        puts [list [ztcl::json encode -auto {a 1}] [expr {[package require ztcl::tls] > 0}] [regexp -inline a.c xabcx]]
    }]
    # With the capability package, the command unknown of the Tcl library
    # gives its own error, so the commands run without it.
    check "the commands that are not in the runtime" {command "oo::class" is not in this build: the build left out the feature oo (rebuild with --keep oo)
command "coroutine" is not in this build: the build left out the feature coroutine (rebuild with --keep coroutine)
command "thread::create" is not in this build: the build left out the feature thread (rebuild with --keep thread)} \
        [program $edge thread [errors {{oo::class create c} {coroutine c list} {thread::create}}]]
    check "a module that is not in the runtime" {package "ztcl::vt" is not in this build: the build left out the feature vt (rebuild with --keep vt)} \
        [program $edge package [errors {{package require ztcl::vt}}]]
    set libs [errors {{package require http} {package require opt} {package require safe}}]
    check "http is in a build with socket" "2.10.2\ncan't find package opt\ncan't find package safe" [program $edge package $libs]
    check "no package that needs a dropped feature" "can't find package http\ncan't find package opt\ncan't find package safe" [program $flags package $libs]
    check "the module of -Dmod-text" 1 [program $flags package {puts [expr {[package require ztcl::text] > 0}]}]

    set f [open $top/src/lib/http.tcl]
    set line [gets $f]
    close $f
    check "the text of http in the two runtimes" {1 0} [list \
        [expr {[string first $line [run::readBinary $edge]] >= 0}] [expr {[string first $line [run::readBinary $flags]] >= 0}]]

    lassign [run::go $flags --panic-plant] rc out
    check "the message of a panic has no stack trace" 1 \
        [regexp {^panic: a planted panic\naddress 0x[0-9a-f]+, image base 0x[0-9a-f]+$} [string trim $out]]
    check "a panic ends the process with a signal" 1 [expr {$rc != 0}]
}
if {[auto_execok wasmtime] ne ""} {
    check "the runtime of WASI starts" 1 [string match "*runs only the program that ztcl build puts in it*" \
        [lindex [run::go wasmtime run $dir/wasm32-wasi/ztcl.wasm] 1]]
}
file delete -force $tmp
run::cleanup
exit $fail
