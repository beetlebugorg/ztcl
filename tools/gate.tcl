# SPDX-License-Identifier: BSD-2-Clause
#
# The gate of the coordinator: each check that a change must pass before
# its merge (PROCESS.md).
#
#   ln -sf ztcl zig-out/bin/tclsh
#   zig-out/bin/tclsh tools/gate.tcl ?OPTION ...?
#
#   --logs DIR      the folder of the logs (default: gate-logs in the tree)
#   --list          print the name and the command of each check, and stop
#   --only A,B,...  run only these checks
#   --skip A,B,...  do not run these checks
#   --cap SIZE      the memory cap of a heavy step (default 8G; `none` for no cap)
#   --python PATH   the Python of the site build, with markdown-it-py
#                   (default python3)
#   --stop          stop at the first failed check
#   --timeout SECS  the time limit of a check with no limit of its own
#                   (default 3600)
#
# Run it at the top of a tree, with a runner of any build: the gate
# builds the tree itself. A check is one shell command. It passes when
# the command exits with 0. The output of a check goes to DIR/NAME.log,
# and the gate prints one line for each check:
#
#   ok    unit            212 s
#   FAIL  shell-table     0 s   src/shell/reference.txt differs
#   skip  site            no markdown_it in python3
#   FAIL  wasm-shell      600 s timeout after 600 s
#
# Each check has a time limit: its own in `limits`, or the one of
# --timeout. Past it, the gate stops the process of the check and each
# process under it, first with TERM and after 5 s with KILL, and the
# check fails. A hang then costs the limit of one check, and the run
# goes on.
#
# The last line is `gate: N ok, N failed, N skipped`, and the exit status
# is 1 when a check failed. A check that needs a program that the machine
# does not have (node, python with markdown-it-py, wasm-tools, perf with a
# counter of instructions) is a skip,
# and the last line names it, so a skip is never silent.
#
# Run it with the runner under the name `tclsh`, as above. A program of
# `exec` gets no variable of the environment from `ztcl`, and the tools
# of the checks need HOME, PATH, and the variables of the user bus. With
# the name `tclsh`, the runner has the capabilities of tclsh, and each
# check has the environment of the shell.
#
# The order has a reason: a build of the runner in another mode replaces
# zig-out/bin/ztcl, so the checks that need a Debug runner follow a Debug
# build. The cap uses systemd-run when the machine has it (AGENTS.md).

namespace eval gate {
    variable logs gate-logs
    variable cap 8G
    variable python python3
    variable only {}
    variable skip {}
    variable stop 0
    variable list 0
    variable results {}
    variable timeout 3600
    # The time limits in seconds of the checks that differ from the
    # default: the suites and the long builds take more, and the checks
    # of the wasm libraries in Node take about a second each.
    variable limits {
        suite-8.6 7200  suite-8.6-jit 7200  suite-9.1 7200  suite-9.1-jit 7200
        jit-diff 7200  windows 7200
        wasm-host 600  wasm-web 600  wasm-shell 600  help 600  fmt 600
        diff-tclsh 60  sqlite-fresh 900
    }
    variable seq 0
}

# The checks: name, a word for what it needs (or {}), and the command.
# %L is the folder of the logs, %P the Python, %Z the runner as a tool,
# and %C the prefix of the memory cap.
proc gate::checks {} {
    set z {zig-out/bin/ztcl --allow file,channels,exec --tclsh}
    return [string map [list %Z $z] {
        build           {}      {%C zig build}
        fmt             {}      {zig fmt --check build.zig src}
        unit            {}      {%C zig build test}
        unit-gc         {}      {%C zig build test -Dgc-precise=true}
        unit-nojit      {}      {%C zig build test -Djit=false}
        ref-coverage    {}      {%Z tools/ref-coverage.tcl zig-out/bin/ztcl}
        doc-examples    {}      {%Z tools/doc-examples.tcl zig-out/bin/ztcl --reference}
        doc-coverage    {}      {%Z tools/doc-coverage.tcl zig-out/bin/ztcl}
        shell-table     {}      {%Z tools/reference.tcl shell-table | diff - src/shell/reference.txt}
        refdoc-lint     {}      {zig-out/bin/ztcl --allow interp,file,channels,exec --tclsh tools/refdoc.tcl lint}
        cli-doc         {}      {zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/cli-doc.tcl zig-out/bin/ztcl | diff - docs/cli.md}
        wit-doc         {}      {zig-out/bin/ztcl --allow file,channels --tclsh tools/wit-doc.tcl --check}
        help            {}      {sh tests/help.sh "$PWD/zig-out/bin/ztcl"}
        debug-jit-speed {}      {sh tests/debug-jit-speed.sh zig-out/bin/ztcl}
        top-shots       {}      {rm -rf %L/top-shots && zig-out/bin/ztcl top --shots %L/top-shots && diff -r %L/top-shots docs/images/observe}
        observe-tui     {}      {zig-out/bin/ztcl --allow file,channels,exec,event,clock --tclsh tools/observe-tui.tcl "$PWD/zig-out/bin/ztcl"}
        shell-tui       {}      {zig-out/bin/ztcl --allow exec,channels,file,clock,env,event --tclsh tools/shell-tui.tcl "$PWD/zig-out/bin/ztcl"}
        allow-tui       {}      {zig-out/bin/ztcl --allow exec,channels,file,clock,env,event --tclsh tools/allow-tui.tcl "$PWD/zig-out/bin/ztcl"}
        suite-runner    {}      {%C zig build -Doptimize=ReleaseSafe suite-runner}
        suite-8.6       {}      {%C tools/suite.sh -a -r "$PWD/zig-out/bin/ztcl-suite" -o %L/suite-8.6.tsv}
        suite-8.6-jit   {}      {%C tools/suite.sh -a -j -r "$PWD/zig-out/bin/ztcl-suite" -o %L/suite-8.6-jit.tsv}
        suite-9.1       {}      {%C tools/suite.sh -t core-9-1-0 -r "$PWD/zig-out/bin/ztcl-suite" -o %L/suite-9.1.tsv}
        suite-9.1-jit   {}      {%C tools/suite.sh -t core-9-1-0 -j -r "$PWD/zig-out/bin/ztcl-suite" -o %L/suite-9.1-jit.tsv}
        suite-check-8.6 {}      {%Z tools/suite-check.tcl %L/suite-8.6.tsv %L/suite-8.6-jit.tsv}
        suite-check-9.1 {}      {%Z tools/suite-check.tcl %L/suite-9.1.tsv %L/suite-9.1-jit.tsv docs/dev/suite-counts-9.tsv}
        build-safe      {}      {%C zig build -Doptimize=ReleaseSafe}
        jit-diff        {}      {%C tools/jit-diff.sh}
        build-fast      {}      {%C zig build -Doptimize=ReleaseFast}
        jit-perf        perf    {%C tools/jit-perf.sh --check off}
        diff-tclsh      tclsh8.6 {python3 -I tools/diff-tclsh.py -r "$PWD/zig-out/bin/ztcl" -t tclsh8.6 -n 200 -s 1}
        sqlite-fresh    {}      {%C sh tools/sqlite-fresh.sh}
        size            {}      {sh tools/size-gate.sh}
        check-targets   {}      {%C zig build check-targets}
        wasm            {}      {%C zig build install wasm wasm-threads wasm-shell wasm-host}
        wasm-host       node    {node tools/wasm-host.mjs zig-out/lib/ztcl.wasm zig-out/lib/ztcl-host.wasm}
        wasm-web        node    {node tools/wasm-web.mjs zig-out/lib/ztcl.wasm}
        wasm-shell      node    {node tools/wasm-shell.mjs zig-out/lib/ztcl-shell.wasm}
        wasi            {}      {%C zig build -Dtarget=wasm32-wasi}
        wit             wasm-tools {for d in wit wit/host wit/device; do wasm-tools component wit "$d" > /dev/null || exit 1; done}
        doc-style       {}      {python3 tools/doc-style.py}
        site            markdown {rm -rf %L/site && %P tools/build-docs.py %L/site && sh tests/site.sh %L/site}
        windows         {}      {rm -rf %L/windows && %C zig build -Dtarget=x86_64-windows -p %L/windows}
        pe-imports      {}      {python3 -I tools/pe-imports.py %L/windows/bin/ztcl.exe}
    }]
}

# Gives the reason of a skip, or "" when the machine has what a check
# needs.
proc gate::missing {need} {
    variable python
    switch -- $need {
        {} { return "" }
        node - wasm-tools - tclsh8.6 {
            if {[shell "command -v $need"]} { return "no $need on the PATH" }
        }
        markdown {
            if {[shell "$python -c 'import markdown_it'"]} { return "no markdown_it in $python" }
        }
        perf {
            # jit-perf counts the user instructions with perf of Linux;
            # macOS and Windows have no such counter.
            if {[shell "command -v perf"]} { return "no counter of instructions: no perf on the PATH" }
            if {[shell "perf stat -x, -e instructions:u true 2>&1 | grep -q '^\[0-9\]'"]} { return "no counter of instructions: perf counts no instructions:u here" }
        }
    }
    return ""
}

# Runs a shell command. Gives 1 when it
# fails. The output goes to the file `log`, or nowhere when it is "".
proc gate::shell {command {log ""}} {
    if {$log eq ""} { set log /dev/null }
    return [catch {exec sh -c $command > $log 2>@1}]
}

# Runs a check in the background with the time limit `limit` in
# seconds. Gives ok, fail, or timeout. The shell around the command
# writes its exit status to a file of the logs when the command ends,
# and the gate looks for the file each half second.
proc gate::timed {command log limit} {
    variable logs
    variable seq
    set status [file join $logs .status-[pid]-[incr seq]]
    file delete $status $status.tmp
    set script {sh -c "$1" > "$2" 2>&1; echo $? > "$3.tmp"; mv "$3.tmp" "$3"}
    set top [exec sh -c $script gate $command $log $status &]
    set end [expr {[clock milliseconds] + 1000 * $limit}]
    while {![file exists $status]} {
        if {[clock milliseconds] >= $end} {
            stopTree $top
            file delete $status $status.tmp
            return timeout
        }
        after 500
    }
    set f [open $status r]
    set code [string trim [read $f]]
    close $f
    file delete $status
    return [expr {$code eq "0" ? "ok" : "fail"}]
}

# The process `pid` and each process under it, parents first.
proc gate::tree {pid} {
    set all [list $pid]
    if {![catch {exec pgrep -P $pid} kids]} {
        foreach k [split $kids \n] {
            if {$k ne ""} { lappend all {*}[tree $k] }
        }
    }
    return $all
}

# Stops a check: TERM to each process of its tree, and KILL to each one
# that is still there after 5 s.
proc gate::stopTree {pid} {
    set all [tree $pid]
    foreach p $all { catch {exec kill -TERM $p} }
    for {set i 0} {$i < 10} {incr i} {
        set left {}
        foreach p $all { if {![catch {exec kill -0 $p}]} { lappend left $p } }
        if {![llength $left]} return
        after 500
    }
    foreach p $left { catch {exec kill -KILL $p} }
}

# The prefix of the memory cap: systemd-run when the machine has it and
# it can make a scope.
proc gate::capPrefix {} {
    variable cap
    if {$cap eq "none"} { return "" }
    variable capWords
    if {![info exists capWords]} {
        set capWords "systemd-run --user --scope -q -p MemoryMax=$cap -p MemorySwapMax=0 --"
        if {[shell "$capWords true"]} {
            puts "note: no memory cap, because systemd-run cannot make a user scope here"
            set capWords ""
        }
    }
    return $capWords
}

# The last line of a log that is not empty, cut to 70 characters.
proc gate::lastLine {path} {
    if {[catch {open $path r} f]} { return "" }
    fconfigure $f -encoding utf-8
    set last ""
    foreach line [split [read $f] \n] {
        set line [string trim $line]
        if {$line ne ""} { set last $line }
    }
    close $f
    return [string range $last 0 69]
}

proc gate::run {name need command} {
    variable logs
    variable python
    variable results
    variable timeout
    variable limits
    set why [missing $need]
    if {$why ne ""} {
        puts [format "skip  %-16s %s" $name $why]
        lappend results $name skip
        return 1
    }
    set command [string map [list %L $logs %P $python %C [capPrefix]] $command]
    set log [file join $logs $name.log]
    set start [clock seconds]
    set limit $timeout
    if {[dict exists $limits $name]} { set limit [dict get $limits $name] }
    set state [timed $command $log $limit]
    set secs [expr {[clock seconds] - $start}]
    if {$state eq "timeout"} {
        puts [format "FAIL  %-16s %d s   timeout after %d s" $name $secs $limit]
        lappend results $name fail
        return 0
    }
    if {$state eq "fail"} {
        puts [format "FAIL  %-16s %d s   %s" $name $secs [lastLine $log]]
        lappend results $name fail
        return 0
    }
    puts [format "ok    %-16s %d s" $name $secs]
    lappend results $name ok
    return 1
}

proc gate::usage {} {
    puts stderr "usage: gate.tcl ?--logs DIR? ?--list? ?--only A,B? ?--skip A,B? ?--cap SIZE|none? ?--python PATH? ?--stop? ?--timeout SECS?"
    return 2
}

proc gate::main {argv} {
    variable logs
    variable cap
    variable python
    variable only
    variable skip
    variable stop
    variable list
    variable results
    variable timeout
    for {set i 0} {$i < [llength $argv]} {incr i} {
        set a [lindex $argv $i]
        switch -- $a {
            --list { set list 1 }
            --stop { set stop 1 }
            --logs - --only - --skip - --cap - --python - --timeout {
                if {$i + 1 >= [llength $argv]} { return [usage] }
                set v [lindex $argv [incr i]]
                switch -- $a {
                    --logs { set logs $v }
                    --only { set only [split $v ,] }
                    --skip { set skip [split $v ,] }
                    --cap { set cap $v }
                    --python { set python $v }
                    --timeout {
                        if {![string is integer -strict $v] || $v < 1} { return [usage] }
                        set timeout $v
                    }
                }
            }
            default { return [usage] }
        }
    }
    set names {}
    foreach {name need command} [checks] { lappend names $name }
    foreach n [concat $only $skip] {
        if {$n ni $names} {
            puts stderr "gate.tcl: no check \"$n\": --list gives the names"
            return 2
        }
    }
    if {$list} {
        foreach {name need command} [checks] { puts [format "%-16s %s" $name $command] }
        return 0
    }
    if {![info exists ::env(PATH)]} {
        puts stderr "gate.tcl: no environment: run it with the runner under the name tclsh (see the top of this file)"
        return 2
    }
    if {![file exists build.zig]} {
        puts stderr "gate.tcl: run it at the top of a tree"
        return 2
    }
    set logs [file normalize $logs]
    file mkdir $logs
    foreach {name need command} [checks] {
        if {[llength $only] && $name ni $only} continue
        if {$name in $skip} continue
        if {![run $name $need $command] && $stop} break
    }
    set ok 0; set fail 0; set skipped {}
    foreach {name state} $results {
        switch -- $state {
            ok { incr ok }
            fail { incr fail }
            skip { lappend skipped $name }
        }
    }
    set tail ""
    if {[llength $skipped]} { set tail " ([join $skipped {, }])" }
    puts "gate: $ok ok, $fail failed, [llength $skipped] skipped$tail"
    return [expr {$fail > 0}]
}

exit [gate::main $argv]
