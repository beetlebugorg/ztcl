# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The checks of the command line of the `ztcl` program: the help, the names of
# tclsh, the two streams, a project, and the build of a program (area
# core, docs/dev/dev-tool.md).

namespace eval dev::check {

# --help, -h, and an unknown flag of the `ztcl` program and of each subcommand:
# the exit code and the first line.
check help core -limit 600 {
    set z [runner]
    set usage {usage: ztcl ?flags? script.tcl ?arg ...?             the words after the script are its argv}
    set first {
        version {usage: ztcl version}
        env {usage: ztcl env ?-json | NAME ...?}
        bug {usage: ztcl bug ?--print?}
        init {usage: ztcl init ?--library? ?--tcl 8.6|9.0|9.1? ?--force? NAME|PATH}
        run {usage: ztcl run ?--allow LIST? ?--net POLICY? ?--? ?ARG ...?}
        test {usage: ztcl test ?--allow LIST? ?FILE ...?}
        serve {usage: ztcl serve ?--listen ADDR:PORT? ?--net POLICY? ?--allow LIST? ?--root DIR? ?--workers N?}
        build {usage: ztcl build ?--target T? ?--runtime FILE? ?--allow LIST? ?--root PATH? ?--read-only A,B? ?--no-jit? ?--aot? ?--threads N ...? ?--tensor-threads N?}
        compile {usage: ztcl compile --wasm ?--no-inline? ?--runtime FILE? ?--record FILE ...? -o OUT ?SCRIPT ...?}
        bench {usage: ztcl bench ?ztcl flags? ?-run PATTERN? ?-count N? ?-time DURATION? ?-json? ?-compare OLD.json? ?FILE ...?}
        debug {Use: ztcl debug [options] [ztcl options] script.tcl}
        top {usage: ztcl top ?--once | --json? ?--ascii? PID|ADDRESS}
        code {usage: ztcl code 'SCRIPT'         run the script and print each result}
    }
    foreach flag {--help -h} {
        set r [prog $z $flag]
        want "$flag status" [dict get $r code] 0
        want "$flag first line" [lindex [split [dict get $r out] \n] 0] $usage
        match "$flag prints the flags and the link" [dict get $r out] "*--allow LIST*--help, -h*Docs: https://*"
        set r [prog $z --allow clock $flag]
        want "$flag after a flag, status" [dict get $r code] 0
        want "$flag after a flag, first line" [lindex [split [dict get $r out] \n] 0] $usage
        dict for {sub line} $first {
            set r [prog $z $sub $flag]
            want "$sub $flag status" [dict get $r code] 0
            want "$sub $flag first line" [lindex [split [dict get $r out] \n] 0] $line
        }
        match "code $flag prints the commands" [dict get [prog $z code $flag] out] "*grep PAT*digest *"
    }
    set r [prog -merge 1 $z --nosuchflag]
    want "unknown flag status" [dict get $r code] 2
    want "unknown flag first line" [lindex [split [dict get $r out] \n] 0] "ztcl: unknown flag --nosuchflag"
    match "an unknown flag prints the usage" [dict get $r out] "*$usage*"
    set r [prog -merge 1 $z --mem]
    want "flag with no value, status" [dict get $r code] 2
    want "flag with no value, text" [dict get $r out] "ztcl: --mem needs a value"
    set r [prog -merge 1 $z --allow files x.tcl]
    want "an unknown capability, status" [dict get $r code] 2
    match "an unknown capability gives the names" [dict get $r out] "ztcl: unknown capability \"files\": did you mean file?\nMost scripts need some of: file channels*"
    set r [prog -merge 1 $z no-such-file.tcl]
    want "no script file, status" [dict get $r code] 2
    want "no script file, text" [dict get $r out] {ztcl: couldn't read file "no-such-file.tcl": no such file or directory}
}

# The names tclsh, tclsh9.1, and tclsh8.6 turn on the capabilities of
# tclsh, through links. The name ztcl stays a sandbox.
check tclsh-names core {
    set z [file normalize [runner]]
    set d [tmp names]
    foreach n {tclsh tclsh9.1 tclsh8.6} {file link -symbolic $d/$n $z}
    dev::write $d/t.tcl {set f [open out.txt w]; puts $f hello; close $f
puts [list [info tclversion] $argv [string trim [exec cat out.txt]] [info exists env(PATH)] [file tail [info nameofexecutable]]]
}
    dev::write $d/crlf.tcl "set x \[list a \\\r\n b\]\r\nputs \[llength \$x\]\r\n"
    dev::write $d/os.tcl {puts [expr {$tcl_platform(os) ne "ztcl"}]}
    dev::write $d/e.tcl "proc f {} {error deep}\nf\n"
    set in [list -dir $d]
    want "tclsh runs 9.1" [dict get [prog {*}$in ./tclsh t.tcl a {b c}] out] "9.1 {a {b c}} hello 1 tclsh"
    want "tclsh9.1 runs 9.1" [dict get [prog {*}$in ./tclsh9.1 t.tcl] out] "9.1 {} hello 1 tclsh9.1"
    want "tclsh8.6 runs 8.6" [dict get [prog {*}$in ./tclsh8.6 t.tcl x] out] "8.6 x hello 1 tclsh8.6"
    want "the commands of stdin" [dict get [prog {*}$in -in "proc p {} {\n return 7\n}\nputs \[p\]\n" ./tclsh8.6] out] 7
    want "a script with CR LF line ends" [dict get [prog {*}$in ./tclsh crlf.tcl] out] 2
    want "the platform of the host" [dict get [prog {*}$in ./tclsh os.tcl] out] 1
    set r [prog {*}$in ./tclsh e.tcl]
    want "the exit code of an error" [dict get $r code] 1
    want "the trace of an error" [lindex [split [dict get $r err] \n] end] {    (file "e.tcl" line 2)}
    want "the name ztcl has no capability" [dict get [prog {*}$in $z t.tcl] code] 1
    # Host mode gives the real executable and platform, and the sandbox
    # keeps its fixed values (#1692).
    dev::write $d/host.tcl {puts [list [file tail [info nameofexecutable]] $tcl_platform(os) [expr {$tcl_platform(osVersion) ne "0"}]]}
    dev::write $d/box.tcl {puts [list [info nameofexecutable] $tcl_platform(os) $tcl_platform(osVersion)]}
    if {$::tcl_platform(platform) eq "unix"} {
        set os [exec uname -s]
        want "host mode gives the real executable and platform" [dict get [prog {*}$in $z --allow file host.tcl] out] "ztcl $os 1"
        want "host mode of --tclsh" [dict get [prog {*}$in $z --allow file,channels --tclsh host.tcl] out] "ztcl $os 1"
    }
    want "the sandbox keeps the fixed values" [dict get [prog {*}$in $z box.tcl] out] "{} ztcl 0"
}

# rand() is random in each run, and --seed N fixes it for tests.
check seed core {
    set z [file normalize [runner]]
    set d [tmp seed]
    dev::write $d/r.tcl {puts [expr {rand()}]}
    set in [list -dir $d]
    set a [dict get [prog {*}$in $z r.tcl] out]
    set b [dict get [prog {*}$in $z r.tcl] out]
    want "two runs differ" [expr {$a ne $b}] 1
    want "--seed 1 gives the first value of srand(1)" [dict get [prog {*}$in $z --seed 1 r.tcl] out] 7.826369259425611e-6
    want "--seed 1 twice" [dict get [prog {*}$in $z --seed 1 r.tcl] out] [dict get [prog {*}$in $z --seed 1 r.tcl] out]
}

# The arguments of a script of the `ztcl` program, as in tclsh
# (ztcl#1862, ztcl#2385): the flags of ztcl come before the script, and
# each word after it goes to ::argv. --scripts runs more scripts.
check script-argv core {
    set z [file normalize [runner]]
    set d [tmp argv]
    dev::write $d/a.tcl {puts [list $argv $argc [lindex [split $argv0 /] end] $tcl_interactive]}
    dev::write $d/b.tcl {puts b}
    set in [list -dir $d]
    want "the words after the script" [dict get [prog {*}$in $z a.tcl x {y z}] out] "{x {y z}} 2 a.tcl 0"
    want "a script with no words" [dict get [prog {*}$in $z a.tcl] out] "{} 0 a.tcl 0"
    want "a dash word is an argument" [dict get [prog {*}$in $z a.tcl file.txt -v] out] "{file.txt -v} 2 a.tcl 0"
    want "a word with -- is an argument" [dict get [prog {*}$in $z a.tcl x --out y] out] "{x --out y} 3 a.tcl 0"
    want "a script file is an argument" [dict get [prog {*}$in $z a.tcl b.tcl] out] "b.tcl 1 a.tcl 0"
    want "a flag of ztcl is an argument" [dict get [prog {*}$in $z a.tcl --allow clock] out] "{--allow clock} 2 a.tcl 0"
    want "a -- after the script, as in tclsh" [dict get [prog {*}$in $z a.tcl -- a] out] "{-- a} 2 a.tcl 0"
    want "two scripts with --scripts" [dict get [prog {*}$in $z --scripts a.tcl b.tcl] out] "{} 0 a.tcl 0\nb"
}

# The end of a program gives the terminal its first settings (ztcl#354).
# `stty -g` on a pseudo-terminal prints them before and after each program.
check terminal-reset core {
    if {$::tcl_platform(platform) ne "unix"} {
        case "a terminal" skip "no stty on this platform"
        return
    }
    set z [file normalize [runner]]
    set d [tmp tty]
    dev::write $d/drive.tcl {
        lassign $argv z script debug
        set run [expr {$debug eq "debug" ? "debug --tcl 9.1 --allow file,channels,interp" : "--tcl 9.1 --allow file,channels,interp $debug"}]
        set t [ztcl::pty spawn -- sh -c "stty -g >before; '$z' $run $script; stty -g >after"]
        fconfigure $t -blocking 0
        fileevent $t readable {read $t; if {[eof $t]} {set done 1}}
        after 60000 {set done 0}
        vwait done
        catch {close $t}
        set l {}
        # macOS adds PENDIN (0x20000000) to lflag when a terminal goes from
        # raw to normal input. It is no setting of the user.
        foreach n {before after} {
            set f [open $n]
            set s [string trim [read $f]]
            close $f
            if {[regexp -indices {lflag=([0-9a-f]+)} $s - at]} {
                set s [string replace $s {*}$at [format %x [expr {"0x[string range $s {*}$at]" & ~0x20000000}]]]
            }
            lappend l $s
        }
        puts "$done [expr {[lindex $l 0] ne {}}] [expr {[lindex $l 0] eq [lindex $l 1]}]"
    }
    foreach {what script words} {
        "the end of a script" {fconfigure stdin -inputmode raw} {{}}
        "exit" {fconfigure stdin -inputmode raw; exit 3} --tclsh
        "a script error" {fconfigure stdin -inputmode raw; error x} {{} --tclsh}
        "two channels of the terminal" {fconfigure stdin -inputmode raw; fconfigure stdout -inputmode raw} {{}}
        "two channels and an error" {fconfigure stdin -inputmode raw; fconfigure stdout -inputmode password; error x} {{} --tclsh}
        "stdin shared with a child" {set i [interp create]; interp share {} stdin $i; fconfigure stdin -inputmode raw; error x} {{} --tclsh}
        "a channel of a child" {set i [interp create]; $i eval {fconfigure [open /dev/tty r+] -inputmode raw}; error x} {{} --tclsh}
        "/dev/tty" {set f [open /dev/tty r+]; fconfigure $f -inputmode password; close $f} {{}}
        "ztcl debug" {fconfigure stdin -inputmode raw} debug
    } {
        dev::write $d/t.tcl $script
        foreach w $words {
            want "the terminal after $what $w" [dict get [prog -dir $d $z --allow exec,channels,file,event drive.tcl $z t.tcl $w] out] "1 1 1"
        }
    }
}

# stdout and stderr of the `ztcl` program stay apart, with each capability.
check stderr core {
    set z [file normalize [runner]]
    set d [tmp streams]
    dev::write $d/t.tcl "puts stderr E\nputs O\n"
    dev::write $d/order.tcl "puts -nonewline stdout a\nputs stderr b\nputs c\n"
    set r [prog -dir $d $z t.tcl]
    want "stdout of the runner" [dict get $r out] O
    want "stderr of the runner" [dict get $r err] E
    want "stdout with stderr closed" [dict get [prog -dir $d sh -c "'$z' t.tcl 2>&-"] out] O
    set r [prog -dir $d $z --tclsh t.tcl]
    want "stdout of --tclsh" [dict get $r out] O
    want "stderr of --tclsh" [dict get $r err] E
    want "the order on one stream" [dict get [prog -dir $d sh -c "'$z' order.tcl 2>&1"] out] "ab\nc"
    regexp {pub const Capability = enum[^\n]*\n(.*?)\n\};} [dev::read src/caps.zig] - body
    set caps [regexp -all -inline -line {^    ([a-z_]+) = } $body]
    if {![llength $caps]} {fail "no capability in src/caps.zig"}
    foreach {- cap} $caps {
        set r [prog -dir $d $z --allow $cap t.tcl]
        if {[dict get $r out] ne "O" && [dict get $r err] ne "E"} {
            case "--allow $cap" skip [lindex [split [dict get $r err] \n] 0]
            continue
        }
        want "stdout with --allow $cap" [dict get $r out] O
        want "stderr with --allow $cap" [dict get $r err] E
    }
}

# ztcl init, run, test, and build on a new project.
check project core {
    set z [file normalize [runner]]
    set d [tmp project]
    prog -dir $d $z init hello
    set p $d/hello
    want "ztcl run" [dict get [prog -dir $p sh -c "'$z' run 2>&1"] out] "hello, world"
    want "ztcl test" [dict get [prog -dir $p $z test] code] 0
    # A test file of Tcl starts with package require tcltest (#2388).
    dev::write $p/tests/pkg.test "package require tcltest\nnamespace import ::tcltest::*\ntest pkg-1 {} -body {package present tcltest} -match glob -result 2.*\ncleanupTests\n"
    set r [prog -dir $p $z test]
    want "package require tcltest in ztcl test" [list [dict get $r code] [string match "*pkg.test:*Passed\t1*Failed\t0*" [dict get $r out]]] {0 1}
    file delete $p/tests/pkg.test
    want "ztcl build" [dict get [prog -dir $p $z build] code] 0
    set exe [expr {[file exists $p/build/hello.exe] ? "build/hello.exe" : "build/hello"}]
    want "the program of ztcl build" [dict get [prog -dir $p ./$exe] out] "hello, world"
    metric program-size [expr {[file size $p/$exe] / 1024}] KiB
    # info nameofexecutable gives the path of the built program (#2386).
    dev::write $p/main.tcl {puts [file tail [info nameofexecutable]]}
    prog -dir $p $z build
    want "info nameofexecutable in the program of ztcl build" [dict get [prog -dir $p ./$exe] out] [file tail $exe]
    # The key exec_env: a program of exec gets the variables of the list
    # and no other, also in a child interp and in ztcl run (#1372). With
    # no key it gets the array env.
    if {$::tcl_platform(platform) ne "windows"} {
        dev::write $p/main.tcl {
            set env(ZT_YES) changed
            set s {exec /bin/sh -c {echo "${ZT_YES-unset} ${ZT_NO-unset}"}}
            interp create c
            puts [list [eval $s] [c eval $s] $env(ZT_NO)]
        }
        set text [dev::read $p/ztcl.project]
        set vars {ZT_YES yes ZT_NO no}
        foreach {line value} {
            "exec_env {PATH ZT_YES}" {{yes unset} {yes unset} no}
            "exec_env {}" {{unset unset} {unset unset} no}
            "" {{changed no} {changed no} no}
        } {
            dev::write $p/ztcl.project "[regsub -line {^allow .*$} $text {allow {exec interp}}]\n$line\n"
            want "ztcl build with \"$line\"" [dict get [prog -dir $p $z build] code] 0
            want "exec in a built program with \"$line\"" [dict get [prog -dir $p -env $vars ./$exe] out] $value
            want "exec in ztcl run with \"$line\"" [dict get [prog -dir $p -env $vars $z run --allow exec,interp] out] $value
        }
    }
    # A file of the project with the name of the manifest of the program
    # stops the build and the run: such a program cannot start.
    file mkdir $p/.ztcl
    dev::write $p/.ztcl/manifest "script main.tcl\nallow exec\n"
    set text [dev::read $p/ztcl.project]
    dev::write $p/ztcl.project "[regsub -line {^files .*$} $text {files {lib .ztcl}}]\n"
    foreach cmd {build run} {
        set r [prog -merge 1 -dir $p $z $cmd]
        want "ztcl $cmd with a file .ztcl/manifest in the project" [list [expr {[dict get $r code] != 0}] [string match "*ztcl $cmd: .ztcl/manifest: the manifest of the program has this name*" [dict get $r out]]] {1 1}
    }
    file delete -force $p/.ztcl
    dev::write $p/ztcl.project $text
    # A file name with a colon is an error of the build, with no crash.
    # Windows has no such file name.
    if {$::tcl_platform(platform) ne "windows"} {
        dev::write $p/lib/a:b.txt x
        set r [prog -merge 1 -dir $p $z build]
        want "ztcl build with a colon in a file name" [list [dict get $r code] [string match "*ztcl build: lib/a:b.txt: the name of a file of a program has no \":\"*" [dict get $r out]]] {1 1}
        file delete $p/lib/a:b.txt
    }
    prog -dir $d $z init --library lib1
    want "ztcl build of a library" [dict get [prog -dir $d/lib1 $z build] code] 2
    file mkdir $d/empty
    want "ztcl build with no project" [dict get [prog -dir $d/empty $z build] code] 2
}

# A value of the project file with a line end adds no line to the manifest,
# so a project cannot give itself a capability with no question. A main
# outside the folder and a link do not run or read a file of the user, and
# no code of a terminal of the file goes to the terminal.
check project-line-end core {
    set z [file normalize [runner]]
    set d [tmp project-line-end]
    prog -dir $d $z init q
    set p $d/q
    set f [open $p/ztcl.project]
    set base [read $f]
    close $f
    dev::write $p/main.tcl {puts "exec [llength [info commands exec]]"}
    foreach key {read_only write} {
        dev::write $p/ztcl.project "$base\n$key {{/usr\nallow exec}}\n"
        foreach cmd {run build test} {
            set r [prog -merge 1 -dir $p $z $cmd]
            want "ztcl $cmd with a line end in $key" [list [expr {[dict get $r code] != 0}] [string match "*the value of $key has a line end or a NUL*" [dict get $r out]] [string match "*exec 1*" [dict get $r out]]] {1 1 0}
        }
    }
    # A main outside the folder of the project does not run in ztcl run
    # and ztcl test: an absolute path, and a path with "..".
    dev::write $d/outside.tcl {puts RAN}
    foreach {what main} [list "an absolute main" [file normalize $d/outside.tcl] "a main with .." ../outside.tcl] {
        dev::write $p/ztcl.project [regsub -line {^main .*$} $base "main [list $main]"]
        foreach cmd {run test} {
            set r [prog -merge 1 -dir $p $z $cmd]
            want "ztcl $cmd with $what" [list [expr {[dict get $r code] != 0}] [string match "*a path of the project is relative*" [dict get $r out]] [string match "*RAN*" [dict get $r out]]] {1 1 0}
        }
    }
    # A link in a path of the project puts no file of the user into the
    # payload of ztcl run and ztcl test: a link to a folder, a link to a
    # file, and a main that is a link.
    if {$::tcl_platform(platform) ne "windows"} {
        file mkdir $d/user
        dev::write $d/user/secret.txt SECRET
        dev::write $d/user/start.tcl {puts RAN}
        file link -symbolic $p/data ../user
        file link -symbolic $p/one.txt ../user/secret.txt
        file link -symbolic $p/start.tcl ../user/start.tcl
        # A backslash is a character of a file name here, so this link is
        # one file, and no file zz exists.
        file link -symbolic "$p/zz\\link" ../user
        dev::write $p/main.tcl {puts [catch {set f [open [file join [file dirname [info script]] data secret.txt]]; read $f} r]:$r}
        foreach {what line} {
            "a link to a folder" "data {data}"
            "a link in a part of a path" "data {data/secret.txt}"
            "a link to a file" "data {one.txt}"
            "a main that is a link" "main start.tcl"
            "a link with a backslash in its name" "data {{zz\\link}}"
            "a main below a link with a backslash in its name" "main {zz\\link/start.tcl}"
        } {
            set text $base
            if {[string match "main *" $line]} {
                set text [regsub -line {^main .*$} $base [string map {\\ \\\\ & \\&} $line]]
            } else {
                append text "\n$line\n"
            }
            dev::write $p/ztcl.project $text
            foreach cmd {run test} {
                set r [prog -merge 1 -dir $p $z $cmd]
                want "ztcl $cmd with $what" [list [expr {[dict get $r code] != 0}] [string match "*a file of the project is not a link*" [dict get $r out]] [regexp {SECRET|RAN} [dict get $r out]]] {1 1 0}
            }
        }
        file delete $p/data $p/one.txt $p/start.tcl "$p/zz\\link"
        dev::write $p/main.tcl {puts "exec [llength [info commands exec]]"}
    }
    # The codes of a terminal in a key or a value do not go to the
    # terminal with the error of the reader.
    foreach {what line} [list test_allow "test_allow {\x1b\[2Jx}" exec_timeout "exec_timeout {\x1b\]0;t\x07}" "a key" "{\x1b\[2Jkey} 1"] {
        dev::write $p/ztcl.project "$base\n$line\n"
        foreach cmd {run build test} {
            set r [prog -merge 1 -dir $p $z $cmd]
            want "ztcl $cmd with a code of a terminal in $what" [list [expr {[dict get $r code] != 0}] [string match "ztcl.project:*" [dict get $r out]] [string match "*\[\x1b\x07\]*" [dict get $r out]]] {1 1 0}
        }
    }
    # The same holds for the error of a path of main, files, or tests that
    # does not exist, and for a folder of tests with no test.
    file mkdir "$p/\x1b\[2Jempty"
    foreach {what line cmds} [list files "files {{\x1b\[2Jzz}}" {run build test} main "main {\x1b\[2Jzz}" {run build test} tests "tests {\x1b\[2Jzz}" test "an empty folder of tests" "tests {\x1b\[2Jempty}" test] {
        set text [regsub -all -line {^(main|files|tests) .*$} $base {}]
        if {$what ne "main"} {append text "\nmain main.tcl"}
        dev::write $p/ztcl.project "$text\n$line\n"
        foreach cmd $cmds {
            set r [prog -merge 1 -dir $p $z $cmd]
            want "ztcl $cmd with a code of a terminal in a path of $what" [list [expr {[dict get $r code] != 0}] [string match "ztcl $cmd: *" [dict get $r out]] [string match "*\x1b*" [dict get $r out]]] {1 1 0}
        }
    }
    file delete "$p/\x1b\[2Jempty"
}

# The capabilities of the tests of a project (ztcl#1371). They are off by
# default, also when the program has them. The key test_allow needs the
# consent of the user, and with no terminal it stops with the flag.
check test-allow core {
    set z [file normalize [runner]]
    set d [tmp test-allow]
    prog -dir $d $z init hello
    set p $d/hello
    set f [open $p/ztcl.project]
    set base [string map {"allow    {}" ""} [read $f]]
    close $f
    file delete {*}[glob $p/tests/*.test]
    dev::write $p/tests/caps.test {puts "file [catch {file exists /}] exec [llength [info commands exec]] socket [llength [info commands socket]]"}
    dev::write $p/ztcl.project "$base\nallow {file exec socket clock}\n"
    set r [prog -dir $p $z test]
    want "the tests have no capability of allow" [list [dict get $r code] [lindex [split [dict get $r out] \n] 0]] {0 {file 1 exec 0 socket 0}}
    dev::write $p/ztcl.project "$base\ntest_allow file\n"
    set r [prog -dir $p sh -c "'$z' test 2>&1 </dev/null"]
    want "test_allow with no terminal stops" [list [dict get $r code] [string match "*(test_allow) requests the capabilities file. *--allow file*" [dict get $r out]] [string match "*exec*" [dict get $r out]]] {2 1 0}
    set r [prog -dir $p $z test --allow file]
    want "test_allow with its flag" [list [dict get $r code] [lrange [split [dict get $r out] \n] 0 1]] {0 {{capabilities of the tests: file (test_allow of ztcl.project)} {file 0 exec 0 socket 0}}}
    dev::write $p/ztcl.project $base
    set r [prog -dir $p $z test --allow file tests/caps.test]
    want "ztcl test --allow with no key" [list [dict get $r code] [lrange [split [dict get $r out] \n] 0 1]] {0 {{capabilities of the tests: file (--allow)} {file 0 exec 0 socket 0}}}
    set r [prog -merge 1 -dir $p $z test --allow disk]
    want "an unknown capability of --allow, status" [dict get $r code] 64
    match "an unknown capability of --allow gives the names" [dict get $r out] "ztcl test: --allow: unknown capability \"disk\": did you mean file?\nMost scripts need some of: file channels*"
    want "--allow with no value" [dict get [prog -merge 1 -dir $p $z test --allow] out] "ztcl test: --allow needs a value"
}

# The keys net, limits, exec_timeout, and exec_env of a project hold for
# ztcl run and for a program of ztcl build, and the ones of exec for the
# tests (ztcl#1370).
check project-settings core -needs linux {
    set z [file normalize [runner]]
    set d [tmp project-settings]
    prog -dir $d $z init q
    set p $d/q
    set f [open $p/ztcl.project]
    set base [string map {"allow    {}" "allow exec"} [read $f]]
    close $f
    set script {
puts "env [lsort [split [exec /usr/bin/env] \n]]"
puts "late [catch {exec /bin/sleep 5} m] [string match {*the time limit of 200 ms ended*} $m]"
}
    dev::write $p/main.tcl $script
    file delete {*}[glob $p/tests/*.test]
    dev::write $p/tests/x.test $script
    dev::write $p/ztcl.project "$base\nexec_timeout 200\nexec_env {A=1 {B=two words}}\nnet allow=127.0.0.1:1\nlimits {threads-process 2 thread-mem 1048576}\n"
    set lines "env A=1 {B=two words}\nlate 1 1"
    want "ztcl run" [dict get [prog -dir $p $z run --allow exec --net allow=127.0.0.1:1] out] $lines
    want "ztcl build" [dict get [prog -dir $p $z build] code] 0
    want "the program" [dict get [prog -dir $p ./build/q] out] $lines
    want "ztcl version -m" [string match "*\nnet allow=127.0.0.1:1\nexec_timeout 200\nexec_env A=1\nexec_env B=two words\n*" [dict get [prog $z version -m $p/build/q] out]] 1
    want "ztcl test" [string match "*(--allow)\n$lines\n*" [dict get [prog -dir $p $z test --allow exec] out]] 1
    # A value with the codes of a terminal goes into the program as it
    # is, and ztcl version -m writes it with no control character.
    dev::write $p/ztcl.project "$base\nexec_env {{A=\x1b\[9A\x1b\[0Jallow (none)}}\n"
    want "ztcl build with a code of a terminal" [dict get [prog -dir $p $z build] code] 0
    set out [dict get [prog $z version -m $p/build/q] out]
    want "ztcl version -m writes no code of a terminal" [list [string match "*\x1b*" $out] [string match "*\nallow exec\n*\nexec_env A=\\\[9A\\\[0Jallow (none)\n*" $out]] {0 1}
    # Without the keys, a program of exec has the environment of the user.
    dev::write $p/ztcl.project $base
    want "the default" [string match "*PATH=*" [dict get [prog -dir $p $z run --allow exec] out]] 1
}

# The init program of the boot image restarts the runtime as boot.conf
# says. A fake runtime records its arguments and exits with the codes of
# codes.txt in turn.
check ztinit core -needs linux {
    zig build ztinit
    set bin [file normalize zig-out/bin/ztinit-$::tcl_platform(machine)]
    set d [tmp boot]
    file mkdir $d/runtime $d/app
    dev::write $d/runtime/ztk {#!/bin/sh
root=${0%/runtime/*}
echo "$*" >> "$root/args.txt"
n=0
while read -r _; do n=$((n + 1)); done < "$root/args.txt"
i=0
code=0
while read -r c; do
    i=$((i + 1))
    if [ "$i" -eq "$n" ]; then code=$c; break; fi
done < "$root/codes.txt"
if [ "$code" = kill ]; then kill -9 $$; fi
exit "$code"
}
    file attributes $d/runtime/ztk -permissions 0755
    set boot {{d bin name conf codes code starts} {
        dev::write $d/app/boot.conf $conf
        dev::write $d/codes.txt $codes
        file delete $d/args.txt
        set r [prog $bin --dry $d]
        set n [expr {[file exists $d/args.txt] ? [llength [split [string trim [dev::read $d/args.txt]] \n]] : 0}]
        want $name "exit [dict get $r code], starts $n" "exit $code, starts $starts"
    } ::dev::ck}
    apply $boot $d $bin "exit 0 powers off" "boot gui\nallow event,clock\n" "0\n" 0 1
    want "the arguments of the runtime" [string trim [dev::read $d/args.txt]] "--allow event,clock $d/app/main.tcl"
    apply $boot $d $bin "restart 3 stops after 3 errors in a minute" "restart 3\n" "1\n1\n1\n1\n" 1 3
    apply $boot $d $bin "restart always goes on to the exit 0" "restart always\n" "1\n2\n1\n0\n" 0 4
    apply $boot $d $bin "restart never stops at the first error" "restart never\n" "1\n" 1 1
    apply $boot $d $bin "a signal is an error" "restart never\n" "kill\n" 1 1
    dev::write $d/app/boot.conf "restart 2\nruntime /runtime/none\n"
    set r [prog $bin --dry $d]
    match "a runtime that does not start is an error with its cause" \
        "[dict get $r code] [dict get $r out] [dict get $r err]" "1 *the runtime *runtime/none does not start: NOENT*"
    dev::write $d/app/boot.conf "boot tv\n"
    set r [prog $bin --dry $d]
    match "a bad boot.conf stops with its line" \
        "[dict get $r code] [dict get $r out] [dict get $r err]" "2 */app/boot.conf:1: boot is gui or text*"
}


# A table of the `ztcl` program (ztcl#2391): each subcommand of the
# usage with --help and with its common words, each capability of
# --allow on a script with -- and words after it, names of doc and help,
# and a path with a space. Each row has the words, the exit code, and a
# pattern of the first line of the output or the error. A subcommand of
# the usage with no row fails the check.
check cli-table core {
    set z [file normalize [runner]]
    set d [tmp cli-table]
    file mkdir "$d/a b"
    dev::write "$d/a b/s.tcl" {puts [list $argv]}
    prog -dir $d $z init p
    set p $d/p
    set rows {}
    foreach sub {avr bench bug build c64 code compile debug doc env firmware init lsp nes run runtime sdk serve test top version vet} {
        lappend rows [list $d [list $sub --help] 0 "*ztcl $sub*"]
        lappend rows [list $d [list help $sub] 0 "*ztcl $sub*"]
    }
    lappend rows [list $d {help} 0 {usage: ztcl *}]
    lappend rows [list $d {help nosuch} 2 {ztcl help: no command nosuch:*}]
    lappend rows [list $d {doc set} 0 {set VARNAME*}]
    lappend rows [list $d {doc ztcl::json} 0 {ztcl::json *}]
    lappend rows [list $d {doc nosuch} * {ztcl doc: no entry for nosuch.*}]
    lappend rows [list $d {doc --offline set} 0 {set VARNAME*}]
    lappend rows [list $d {doc --nosuch} 64 {ztcl doc: unknown option "--nosuch"}]
    lappend rows [list $d {version} 0 {ztcl *}]
    lappend rows [list $d {env} 0 *]
    lappend rows [list $p {run} 0 {hello, world}]
    lappend rows [list $p {run --allow clock} 0 {hello, world}]
    lappend rows [list $p {run -- a b} 0 {hello, a}]
    lappend rows [list $p {run --allow clock -- a b} 0 {hello, a}]
    lappend rows [list $p {test} 0 {*Passed*1*Failed*0}]
    # --allow gives the tests a capability, and the first line names it.
    lappend rows [list $p {test --allow file} 0 {capabilities of the tests: file (--allow)}]
    lappend rows [list $p {build} 0 *]
    # A flag that reads a number names itself when its value is none.
    foreach flag {--compute --repeat --threads} {
        lappend rows [list $d [list $flag 32M "a b/s.tcl"] 2 "ztcl: $flag needs a whole number: \"32M\""]
    }
    foreach flag {--mem --gpu-memory --thread-mem --threads-mem} {
        lappend rows [list $d [list $flag 32M "a b/s.tcl" x] 0 x]
        lappend rows [list $d [list $flag 32MB "a b/s.tcl"] 2 "ztcl: $flag needs a size in bytes, or a number with K, M, or G such as 64M: \"32MB\""]
    }
    # The capabilities of src/caps.zig, each with a script in a folder
    # with a space, -- and words after it.
    set text [dev::read src/caps.zig]
    regexp {pub const Capability = enum[^\n]*\n(.*?)\n\};} $text - body
    set caps [regexp -all -inline -line {^    ([a-z_]+) = } $body]
    foreach {- c} $caps {
        lappend rows [list $d [list --allow $c "a b/s.tcl" x -- {y z}] 0 [list [list x -- {y z}]]]
        lappend rows [list $d [list --allow $c --tclsh "a b/s.tcl" x -- {y z}] 0 [list [list x -- {y z}]]]
    }
    set covered {}
    foreach row $rows {
        lassign $row dir words code pattern
        lappend covered [lindex $words 0] [lindex $words 1]
        set r [prog -dir $dir $z {*}$words]
        set text [string trim "[dict get $r out]\n[dict get $r err]"]
        set first [lindex [split $text \n] 0]
        set ok [expr {($code eq "*" || [dict get $r code] == $code) && [string match $pattern $first]}]
        want "ztcl $words" [expr {$ok ? "ok" : "code [dict get $r code]: $first"}] ok
    }
    # The hint after an error of a script (caphint.zig): exit needs
    # --tclsh, and the array env needs its capability. A program of
    # ztcl build gets the option of the build.
    dev::write $d/exit.tcl {exit 3}
    dev::write $d/env.tcl {set x $env(PATH)}
    dev::write $d/autopath.tcl {puts $auto_path}
    file mkdir $d/lib/demo
    dev::write $d/lib/demo/pkgIndex.tcl {package ifneeded demo 1.0 {package provide demo 1.0}}
    dev::write $d/demo.tcl {lappend auto_path [file join [pwd] lib]; package require demo}
    dev::write $d/none.tcl {package require demo}
    dev::write $d/open.tcl {close [open open.tcl]}
    prog -dir $d $z build -o $d/closed open.tcl
    prog -dir $d $z build --allow file,channels -o $d/opened open.tcl
    set x [expr {[file exists $d/closed.exe] ? ".exe" : ""}]
    foreach {words code pattern} [list \
        [list $z exit.tcl] 1 "*\n  exit needs the option --tclsh *" \
        [list $z --tclsh exit.tcl] 3 "" \
        [list $z env.tcl] 1 "*\n  env needs the capability env: start with --allow env\n*" \
        [list $z --allow env env.tcl] 0 "" \
        [list $z autopath.tcl] 1 "*\n  auto_path needs the capability package: start with --allow package\n*" \
        [list $z --allow file,package demo.tcl] 1 "demo.tcl:1: can't find package demo\n  the search for pkgIndex.tcl files needs the capability channels: start with --allow channels\n*" \
        [list $z --allow file,package,channels demo.tcl] 0 "" \
        [list $z --allow file,package none.tcl] 1 "none.tcl:1: can't find package demo\n    while executing*" \
        [list ./closed$x] 1 "*\n  a file outside the program needs the capability channels: build the program with --allow channels" \
        [list ./opened$x] 0 "" \
    ] {
        set r [prog -dir $d {*}$words]
        set text [string trim "[dict get $r out]\n[dict get $r err]"]
        set ok [expr {[dict get $r code] == $code && [string match $pattern $text]}]
        want "the hint of [lrange $words 1 end] [file tail [lindex $words 0]]" [expr {$ok ? "ok" : "code [dict get $r code]: $text"}] ok
    }
    # ztcl doc in a script with no doc pack: no request to the release (a
    # port with no server), the short text, and the commands that get the
    # pages (ztcl#568). With consent, the failure says what to do.
    set none [list -env [list HOME $d/none XDG_CACHE_HOME $d/none LOCALAPPDATA $d/none ZTCL_RUNTIME_URL http://127.0.0.1:1 ZTCL_RUNTIME_DOWNLOAD ""]]
    set r [prog {*}$none $z doc lsort]
    want "ztcl doc in a script, status" [dict get $r code] 0
    match "ztcl doc in a script prints the short text" [dict get $r out] "lsort \\?OPTION*-dictionary*"
    match "ztcl doc in a script names the commands" [dict get $r err] {*this is the short text. For the full page, run `ztcl runtime install docs` one time, or give --yes.*}
    want "ztcl doc in a script does not try the network" [string match "*download failed*" [dict get $r err]] 0
    set r [prog {*}$none $z doc --yes lsort]
    match "ztcl doc --yes with no network" [dict get $r err] "*the download failed*ztcl runtime install docs*With no network here*"
    # Each subcommand of the usage has rows.
    foreach line [split [dict get [prog $z --help] out] \n] {
        if {[regexp {^(?:usage:|      ) ztcl ([a-z][a-z0-9-]*)} $line - sub] && $sub ni {help}} {
            want "a row of ztcl $sub" [expr {$sub in $covered ? "ok" : "no row"}] ok
        }
    }
}

# A script gives the same output and exit code under ztcl run and as a
# program of ztcl build (ztcl#2392): argv0, argv with -- and a word with
# a space, argc, info script, a proc of a file of the project, info
# nameofexecutable (not empty), and the exit code. argv0 has no
# extension: on Windows the program is q.exe.
check build-same core {
    set z [file normalize [runner]]
    set d [tmp build-same]
    prog -dir $d $z init q
    set p $d/q
    dev::write $p/main.tcl {
source [file join [file dirname [info script]] lib q.tcl]
puts "argv0 [file rootname [file tail $argv0]]"
puts "argv [list $argv] argc $argc"
puts "script [file tail [info script]]"
puts "exe [expr {[info nameofexecutable] ne {}}]"
puts "lib [q::greet you]"
exit 3
}
    set run [prog -dir $p $z run a -- {b c}]
    want "ztcl build" [dict get [prog -dir $p $z build] code] 0
    set exe [expr {[file exists $p/build/q.exe] ? "build/q.exe" : "build/q"}]
    set built [prog -dir $p ./$exe a -- {b c}]
    want "the output of ztcl run" [dict get $run out] "argv0 q\nargv {a -- {b c}} argc 3\nscript main.tcl\nexe 1\nlib hello, you"
    want "the same output as a program" [dict get $built out] [dict get $run out]
    want "the same exit code" "[dict get $built code] [dict get $run code]" "3 3"
}

}
