# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Runs the outside benchmarks of the standard library modules.
#
#   ztcl --allow file,channels,exec,socket,env,clock --tclsh tools/bench/bench-stdlib.tcl
#        ?--only json,http,tls,sqlite? ?--others-only? ?--check GATES?
#        ?--dry-run? ?--ztcl PATH? ?--data DIR? ?--out DIR? ?--quick?
#
# The tool runs in ztcl and in tclsh 8.6. Each measure runs 5 times, and
# the table keeps the best run. The tool writes bench.md (Markdown) and
# bench.tsv to OUT (the default is zig-out/bench) and adds the table to the
# job summary in CI.
#
# --check GATES compares the ratio of ztcl to each other runtime with the
# minimum ratio of each row of GATES (bench/stdlib/gates.tsv). A gate fails
# when the ratio is below its minimum, or when a row has no ztcl number.
# --dry-run reads the last bench.tsv and runs no program. It prints each
# comparison, and only a malformed gate file fails it.
#
# The group json-cpu has the cycles and the instructions of user space for
# each byte of input of each ztcl JSON mode, from `perf stat`. The rows
# are absent when perf is absent or cannot count. BENCH_CPU_OPS sets the
# count of operations of a run (20 by default).
#
# A runtime that is absent gives a row with the value "absent" and its
# reason. The tool fetches the data and the C parsers with
# bench/stdlib/fetch.sh, which checks a SHA-256 of each file. The programs
# of the other runtimes stay in their own languages: the peers of the
# table are Python, Go, Node, C, and tclsh programs. Python is a peer
# here and not a tool: the tool runs it only to measure it.

set HERE [file dirname [file dirname [file normalize [info script]]]]
set TOP [file dirname $HERE]
set BENCH [file join $TOP bench stdlib]
set JSON_FILES {twitter.json canada.json citm_catalog.json}
set JSON_MODES {validate parse query read3 walk encode}
set RUNS 5
if {[info exists env(BENCH_RUNS)]} {set RUNS $env(BENCH_RUNS)}
set CPU_OPS 20
if {[info exists env(BENCH_CPU_OPS)]} {set CPU_OPS $env(BENCH_CPU_OPS)}
set rows {}

proc log {msg} {
    puts stderr $msg
}

proc which {name} {
    auto_execok $name
}

# Runs a command and gives its standard output, or raises an error.
# VARS is a list of NAME=VALUE for the environment, and CWD the folder.
proc run {cmd {vars {}} {cwd {}}} {
    set full $cmd
    if {[llength $vars]} {set full [concat env $vars $cmd]}
    set err [file join $::tmpdir run.err]
    set old [pwd]
    if {$cwd ne ""} {cd $cwd}
    set rc [catch {exec {*}$full 2> $err} out]
    if {$cwd ne ""} {cd $old}
    if {$rc} {
        set f [open $err rb]
        set e [read $f]
        close $f
        set tail [string range "$e$out" end-399 end]
        error "[join $cmd { }]: $tail"
    }
    return $out
}

# The first group of PATTERN in the text of a command, or its first line.
proc versionOf {cmd {pattern {(\S+)}}} {
    if {[catch {exec {*}$cmd 2>@1} text]} {
        if {[lindex $::errorCode 0] ne "CHILDSTATUS"} {return ""}
    }
    set text [string trim $text]
    if {[regexp $pattern $text - g]} {return $g}
    return [lindex [split $text \n] 0]
}

proc tclshVersion {} {
    if {[catch {exec tclsh << "puts \[info patchlevel\]\n"} v]} {return ""}
    return [string trim $v]
}

proc add {group measure case runtime version value unit} {
    lappend ::rows [list $group $measure $case $runtime $version $value $unit]
    log [format "%-6s %-9s %-18s %-24s %s %s" $group $measure $case $runtime $value $unit]
}

# The best of RUNS runs of a program that prints seconds or "skip".
proc bestSeconds {cmd {vars {}}} {
    set best ""
    for {set i 0} {$i < $::RUNS} {incr i} {
        set lines [split [string trim [run $cmd $vars]] \n]
        set last [lindex $lines end]
        if {$last eq "" || $last eq "skip"} {return ""}
        if {$best eq "" || $last < $best} {set best $last}
    }
    return $best
}

proc fileSize {p} {file size $p}

# ---- setup -------------------------------------------------------------

# Builds the C parsers, the Go programs, the tclsh packages, and a Python
# environment with orjson, pysimdjson, and uvicorn. Gives a dict of the tools.
proc setup {data out} {
    set bindir [file join $out bin]
    set tools [dict create bindir $bindir]
    file mkdir $bindir
    # simdjson and yyjson, compiled for the build machine.
    set exe [file join $bindir bench_c]
    if {![file exists $exe]} {
        # simdjson selects its kernel at run time, so the build needs no
        # -march. A C++ compiler of the system goes first.
        set cxx {}
        foreach c {c++ g++ clang++} {
            set p [which $c]
            if {$p ne ""} {set cxx [list $p]; break}
        }
        if {![llength $cxx]} {set cxx {zig c++}}
        if {[catch {run [concat $cxx [list -O3 -std=c++17 -DNDEBUG -x c++ -I $data \
                [file join $::BENCH json bench_c.cpp] [file join $data simdjson.cpp] \
                -x c [file join $data yyjson.c] -o $exe]]} e]} {
            log "cannot build the C parsers: $e"
        }
    }
    if {[file exists $exe]} {dict set tools bench_c $exe}
    # Python with the outside libraries.
    set venv [file join $out venv]
    set py [file join $venv bin python3]
    if {![file exists $py]} {
        if {[catch {
            run [list python3 -m venv $venv]
            # The newest releases have wheels for the newest Python. The
            # table records the version of each.
            foreach pkg {orjson pysimdjson uvicorn} {
                if {[catch {run [list $py -m pip install -q --only-binary :all: $pkg]} e]} {
                    log "cannot install $pkg: $e"
                }
            }
        } e]} {
            log "cannot make the Python environment: $e"
        }
    }
    dict set tools python [expr {[file exists $py] ? $py : "python3"}]
    # tcllib json for tclsh: the module files of tcllib 2.0.
    set tcllib [file join $data tcllib]
    set tgz [file join $data tcllib.tar.gz]
    if {![file isdirectory $tcllib] && [file exists $tgz]} {
        file mkdir [file join $tcllib json]
        run [list tar -xzf $tgz -C [file join $tcllib json] --strip-components=3 --wildcards */modules/json/*]
    }
    if {[file isdirectory $tcllib]} {dict set tools tcllib $tcllib}
    # The sqlite3 package of tclsh and the C program, from SQLite 3.54.0.
    set tclsqlite [file join $out tclsqlite]
    set src [file join $out sqlite-autoconf-3540000]
    set sqtgz [file join $data sqlite-autoconf-3540000.tar.gz]
    if {![file isdirectory $src] && [file exists $sqtgz]} {
        run [list tar -xzf $sqtgz -C $out]
    }
    if {[file isdirectory $src] && ![file isdirectory $tclsqlite]} {
        if {[catch {
            file mkdir $tclsqlite
            run [list zig cc -O2 -shared -fPIC -DUSE_TCL_STUBS -DSQLITE_THREADSAFE=0 \
                -I $src -I/usr/include -I/usr/include/tcl8.6 \
                [file join $src tea generic tclsqlite3.c] \
                -L/usr/lib -L/usr/lib/x86_64-linux-gnu -ltclstub8.6 \
                -o [file join $tclsqlite libtclsqlite3.so]]
            set f [open [file join $tclsqlite pkgIndex.tcl] w]
            puts $f {package ifneeded sqlite3 3.54.0 [list load [file join $dir libtclsqlite3.so] Sqlite3]}
            close $f
            run [list zig cc -O2 -DSQLITE_THREADSAFE=0 -I $src \
                [file join $::BENCH sqlite bench.c] [file join $src sqlite3.c] \
                -o [file join $bindir sqlite_c]]
        } e]} {
            log "cannot build the sqlite3 package: $e"
            file delete -force $tclsqlite
        }
    }
    if {[file exists [file join $tclsqlite libtclsqlite3.so]]} {dict set tools tclsqlite $tclsqlite}
    # The Go programs.
    foreach {name d files} {go_json json bench.go go_http http . go_tls tls server.go go_bulk tls bulk.go} {
        set exe [file join $bindir $name]
        if {![file exists $exe] && [which go] ne ""} {
            if {[catch {
                run [concat go build -o $exe $files] GOFLAGS=-mod=mod [file join $::BENCH $d]
            } e]} {
                log "cannot build $name: $e"
            }
        }
        if {[file exists $exe]} {dict set tools $name $exe}
    }
    return $tools
}

# ---- JSON ---------------------------------------------------------------

proc benchJson {data tools ztcl othersOnly} {
    global BENCH JSON_FILES JSON_MODES
    set sizes [dict create]
    foreach f $JSON_FILES {dict set sizes $f [fileSize [file join $data $f]]}
    # The ztcl script reads its files in the root folder DATA.
    foreach name {paths.json bench_ztcl.tcl} {
        file copy -force [file join $BENCH json $name] [file join $data $name]
    }
    set py [dict get $tools python]
    set jb [file join $BENCH json]
    set pyver [versionOf [list $py --version] {Python (\S+)}]
    set goVer [versionOf {go version} {go(\d\S*)}]
    set tcl [tclshVersion]
    set haveC [dict exists $tools bench_c]
    set cbin [expr {$haveC ? [dict get $tools bench_c] : ""}]
    # Each program: name, version, a command with MODE and FILE in it, and
    # whether it is there.
    set progs [list \
        [list node [versionOf {node --version}] [list node $jb/bench.js MODE FILE] [expr {[which node] ne ""}]] \
        [list "go encoding/json" $goVer [list [expr {[dict exists $tools go_json] ? [dict get $tools go_json] : "none"}] MODE FILE] [dict exists $tools go_json]] \
        [list "python json" $pyver [list $py -I $jb/bench.py json MODE FILE] 1] \
        [list "python orjson" [versionOf [list $py -c "import orjson; print(orjson.__version__)"]] [list $py -I $jb/bench.py orjson MODE FILE] 1] \
        [list "python pysimdjson" [versionOf [list $py -c "import importlib.metadata as m; print(m.version('pysimdjson'))"]] [list $py -I $jb/bench.py simdjson MODE FILE] 1] \
        [list "tclsh tcllib json" [expr {$tcl ne "" ? "$tcl, tcllib 2.0" : ""}] [list tclsh $jb/bench_tcllib.tcl MODE FILE] [expr {[which tclsh] ne "" && [dict exists $tools tcllib]}]] \
        [list "simdjson dom" 4.2.0 [list $cbin simdjson-dom MODE FILE] $haveC] \
        [list "simdjson ondemand" 4.2.0 [list $cbin simdjson-ondemand MODE FILE] $haveC] \
        [list yyjson 0.12.0 [list $cbin yyjson MODE FILE] $haveC]]
    set zver ""
    if {!$othersOnly} {
        set zver [versionOf [list git -C $::TOP rev-parse --short HEAD]]
        set progs [linsert $progs 0 [list ztcl $zver [list $ztcl --allow channels,clock --root $data --tclsh bench_ztcl.tcl MODE FILE] [expr {$ztcl ne "" && [file exists $ztcl]}]]]
    }
    set tl [expr {[dict exists $tools tcllib] ? [dict get $tools tcllib] : ""}]
    set vars [list TCLLIB=$tl BENCH_JSON_DIR=$jb]
    foreach p $progs {
        lassign $p name ver cmd ok
        foreach mode $JSON_MODES {
            foreach f $JSON_FILES {
                set case [file rootname $f]
                if {!$ok} {
                    if {$mode eq [lindex $JSON_MODES 0] && $f eq [lindex $JSON_FILES 0]} {
                        add json all - $name $ver absent MB/s
                    }
                    continue
                }
                set arg [expr {$name eq "ztcl" ? $f : [file join $data $f]}]
                set full [string map [list MODE $mode FILE $arg] $cmd]
                if {[catch {bestSeconds $full $vars} s]} {
                    log "$name $mode $f: $s"
                    add json $mode $case $name $ver error MB/s
                    continue
                }
                if {$s eq ""} continue
                add json $mode $case $name $ver [format %.1f [expr {[dict get $sizes $f] / 1e6 / $s}]] MB/s
            }
        }
    }
    if {!$othersOnly && $ztcl ne "" && [file exists $ztcl]} {
        benchJsonCpu $data $ztcl $sizes $zver
    }
}

# The least cycles and instructions of user space of RUNS runs, or "".
proc perfCounts {cmd} {
    set best ""
    for {set i 0} {$i < $::RUNS} {incr i} {
        set err [file join $::tmpdir perf.err]
        if {[catch {exec perf stat -x, -e cycles:u,instructions:u -- {*}$cmd 2> $err} out]} {
            error "perf: [string range $out end-399 end]"
        }
        set f [open $err rb]
        set e [read $f]
        close $f
        set out [string trim $out]
        if {$out ne "done" && $out ne "skip"} {error "perf: unexpected output: [string range $out 0 99]"}
        if {$out eq "skip"} {return ""}
        set got [dict create]
        foreach line [split $e \n] {
            set parts [split $line ,]
            if {[llength $parts] > 2 && [string is digit -strict [lindex $parts 0]]} {
                dict set got [lindex [split [lindex $parts 2] :] 0] [lindex $parts 0]
            }
        }
        if {![dict exists $got cycles] || ![dict exists $got instructions]} {
            error "perf gave no count of cycles: [string range $e end-399 end]"
        }
        set n [list [dict get $got cycles] [dict get $got instructions]]
        if {$best eq "" || [lindex $n 0] < [lindex $best 0]} {set best $n}
    }
    return $best
}

# Cycles and instructions for each byte of input of each ztcl JSON mode,
# from perf. A change of the cycles with the same instructions is a change
# of the code layout or of the machine, not of the code. The run with a
# count of 0 gives the cost of the start, the read of the file, and the
# setup of the mode.
proc benchJsonCpu {data ztcl sizes zver} {
    if {[which perf] eq ""} {
        log "json cycles: skip, no perf"
        return
    }
    foreach mode $::JSON_MODES {
        foreach f $::JSON_FILES {
            set cmd [list $ztcl --allow channels --root $data --tclsh bench_ztcl.tcl $mode $f]
            if {[catch {
                set full [perfCounts [concat $cmd $::CPU_OPS]]
                set base [perfCounts [concat $cmd 0]]
            } e]} {
                log "json cycles: skip, $e"
                return
            }
            if {$full eq "" || $base eq ""} continue
            set n [expr {$::CPU_OPS * [dict get $sizes $f]}]
            set r [file rootname $f]
            add json-cpu $mode $r ztcl $zver [format %.3f [expr {([lindex $full 0] - [lindex $base 0]) / double($n)}]] cycles/B
            add json-cpu $mode-instr $r ztcl $zver [format %.3f [expr {([lindex $full 1] - [lindex $base 1]) / double($n)}]] instr/B
        }
    }
}

# ---- HTTP ---------------------------------------------------------------

proc freePort {} {
    set s [socket -server {apply {{args} {}}} -myaddr 127.0.0.1 0]
    set port [lindex [fconfigure $s -sockname] 2]
    close $s
    return $port
}

proc alive {pid} {
    expr {![catch {exec kill -0 $pid}]}
}

proc waitPort {port pid {seconds 30}} {
    set end [expr {[clock seconds] + $seconds}]
    while {[clock seconds] < $end} {
        if {![alive $pid]} {return 0}
        if {![catch {socket 127.0.0.1 $port} s]} {
            close $s
            return 1
        }
        exec sleep 0.1
    }
    return 0
}

# Starts a server on the CPUs CPUS and waits for its port. Gives the PID.
proc start {cmd port cpus} {
    if {[which taskset] ne ""} {set cmd [concat taskset -c $cpus $cmd]}
    set pid [exec {*}$cmd > /dev/null 2> /dev/null &]
    if {![waitPort $port $pid]} {
        stop $pid
        error "the server did not start: [join $cmd { }]"
    }
    return $pid
}

proc stop {pid} {
    catch {exec kill $pid}
    for {set i 0} {$i < 100} {incr i} {
        if {![alive $pid]} return
        exec sleep 0.1
    }
    catch {exec kill -9 $pid}
}

proc splitCpus {} {
    set n [string trim [exec nproc]]
    set half [expr {max(1, $n / 2)}]
    return [list 0-[expr {$half - 1}] $half-[expr {$n - 1}] $half]
}

proc withTaskset {cmd cpus} {
    if {[which taskset] ne ""} {return [concat taskset -c $cpus $cmd]}
    return $cmd
}

# Runs wrk and gives {requests-per-second p99-in-ms}.
proc wrk {url seconds clientCpus threads pipeline} {
    set cmd [list wrk -t$threads -c256 -d${seconds}s --latency $url]
    if {$pipeline} {
        set cmd [list wrk -t$threads -c256 -d${seconds}s --latency -s [file join $::BENCH http pipeline.lua] $url -- 16]
    }
    set out [run [withTaskset $cmd $clientCpus]]
    if {![regexp {Requests/sec:\s+([\d.]+)} $out - rps]} {error "no Requests/sec in the output of wrk"}
    set p99 ""
    if {[regexp {99%\s+([\d.]+)(us|ms|s)} $out - v u]} {
        set p99 [expr {$v * [dict get {us 1e-3 ms 1.0 s 1e3} $u]}]
    }
    return [list $rps $p99]
}

proc benchHttp {tools quick} {
    global BENCH
    set seconds [expr {$quick ? 5 : 30}]
    lassign [splitCpus] serverCpus clientCpus half
    set py [dict get $tools python]
    set uv [versionOf [list $py -c "import uvicorn; print(uvicorn.__version__)"]]
    set goHttp [expr {[dict exists $tools go_http] ? [dict get $tools go_http] : ""}]
    set goVer [versionOf {go version} {go(\d\S*)}]
    set servers [list \
        [list "go net/http" $goVer [list $goHttp PORT] [dict exists $tools go_http]] \
        [list "node http" [versionOf {node --version}] [list node [file join $BENCH http server.js] PORT] [expr {[which node] ne ""}]] \
        [list "python uvicorn" $uv [list $py -m uvicorn --app-dir [file join $BENCH http] --log-level warning --no-access-log --port PORT app:app] [expr {$uv ne ""}]]]
    set hasWrk [expr {[which wrk] ne ""}]
    foreach s $servers {
        lassign $s name ver cmd ok
        foreach {case path pipe} {plaintext /plaintext 1 json /json 0} {
            if {!$ok || !$hasWrk} {
                add http rps $case $name [expr {$ok ? $ver : ""}] [expr {$ok ? "absent (no wrk)" : "absent"}] req/s
                continue
            }
            set port [freePort]
            if {[catch {start [string map [list PORT $port] $cmd] $port $serverCpus} pid]} {
                log $pid
                add http rps $case $name $ver error req/s
                continue
            }
            if {[catch {
                lassign [wrk http://127.0.0.1:$port$path $seconds $clientCpus [expr {max(1, $half)}] $pipe] rps p99
                add http rps $case $name $ver [format %.0f $rps] req/s
                if {$p99 ne ""} {add http p99 $case $name $ver [format %.2f $p99] ms}
            } e]} {
                log "$name $case: $e"
                add http rps $case $name $ver error req/s
            }
            stop $pid
        }
    }
    # HTTP/2 with h2load against Go h2c.
    set gver [lindex [lindex $servers 0] 1]
    if {$goHttp ne "" && [which h2load] ne ""} {
        set port [freePort]
        set pid [start [list $goHttp $port h2c] $port $serverCpus]
        if {[catch {
            set cmd [list h2load -c 256 -m 16 -t $half -D $seconds http://127.0.0.1:$port/plaintext]
            set out [run [withTaskset $cmd $clientCpus]]
            if {![regexp {finished in [\d.]+\w+, ([\d.]+) req/s} $out - rps]} {error "no rate in the output of h2load"}
            add http h2-rps plaintext "go net/http h2c" $gver [format %.0f $rps] req/s
        } e]} {
            log "h2load: $e"
            add http h2-rps plaintext "go net/http h2c" $gver error req/s
        }
        stop $pid
    } else {
        add http h2-rps plaintext "go net/http h2c" "" "absent (no h2load)" req/s
    }
}

# ---- TLS ----------------------------------------------------------------

proc benchTls {tools out quick} {
    set seconds [expr {$quick ? 3 : 10}]
    set sslver [versionOf {openssl version} {OpenSSL (\S+)}]
    set gover [versionOf {go version} {go(\d\S*)}]
    if {[which openssl] eq ""} {
        foreach m {handshake resumed bulk} {add tls $m - openssl "" absent ""}
        return
    }
    set key [file join $out tls-key.pem]
    set cert [file join $out tls-cert.pem]
    if {![file exists $cert]} {
        run [list openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes \
            -keyout $key -out $cert -days 2 -subj /CN=localhost]
    }
    lassign [splitCpus] serverCpus clientCpus -
    set goTls [expr {[dict exists $tools go_tls] ? [dict get $tools go_tls] : ""}]
    set servers [list \
        [list "go crypto/tls" $gover [list $goTls PORT $cert $key] [dict exists $tools go_tls]] \
        [list "openssl s_server" $sslver [list openssl s_server -quiet -accept PORT -cert $cert -key $key -tls1_3 -groups X25519 -www] 1]]
    foreach s $servers {
        lassign $s name ver cmd ok
        foreach {measure flag} {handshake -new resumed -reuse} {
            if {!$ok} {
                add tls $measure x25519-p256 $name "" absent conn/s
                continue
            }
            set port [freePort]
            set pid [start [string map [list PORT $port] $cmd] $port $serverCpus]
            if {[catch {
                set best 0.0
                for {set i 0} {$i < ($quick ? 1 : 3)} {incr i} {
                    set c [withTaskset [list openssl s_time -connect 127.0.0.1:$port $flag -time $seconds] $clientCpus]
                    set o [run $c]
                    if {![regexp {(\d+) connections in (\d+) real seconds} $o - n t]} {error "no count in the output of s_time"}
                    set rate [expr {double([scan $n %d]) / max(1, [scan $t %d])}]
                    if {$rate > $best} {set best $rate}
                }
                add tls $measure x25519-p256 $name $ver [format %.0f $best] conn/s
            } e]} {
                log "$name $measure: $e"
                add tls $measure x25519-p256 $name $ver error conn/s
            }
            stop $pid
        }
    }
    foreach alg {aes-128-gcm chacha20-poly1305} {
        if {[catch {
            set o [run [list openssl speed -evp $alg -bytes 16384 -seconds [expr {$quick ? 1 : 3}] -mr]]
            if {![regexp -line {^\+F:\d+:[^:]+:([\d.]+)} $o - v]} {error "no rate in the output of openssl speed"}
            add tls bulk $alg "openssl speed" $sslver [format %.1f [expr {$v / 1e6}]] MB/s
        } e]} {
            log "openssl speed $alg: $e"
            add tls bulk $alg "openssl speed" $sslver error MB/s
        }
    }
    if {[dict exists $tools go_bulk]} {
        foreach line [split [string trim [run [list [dict get $tools go_bulk]]]] \n] {
            lassign $line alg mb
            add tls bulk $alg "go crypto" $gover $mb MB/s
        }
    } else {
        add tls bulk - "go crypto" "" absent MB/s
    }
}

# ---- SQLite -------------------------------------------------------------

proc benchSqlite {tools quick} {
    set nrows [expr {$quick ? 100000 : 1000000}]
    set c {}
    if {[catch {
        set c [split [string trim [run [list [file join [dict get $tools bindir] sqlite_c] $nrows]]] \n]
        set cd [dict create]
        foreach l $c {lassign $l k v; dict set cd $k $v}
    } e]} {
        log "sqlite C: $e"
        set cd {}
    }
    if {[dict size $cd]} {
        foreach m {select insert} {
            add sqlite $m per-row "C API" 3.54.0 [format %.1f [expr {[dict get $cd $m] / $nrows * 1e9}]] ns/row
        }
    } else {
        add sqlite select per-row "C API" "" absent ns/row
    }
    if {![dict exists $tools tclsqlite] || [which tclsh] eq "" || ![dict size $cd]} {
        add sqlite select per-row "tclsh sqlite3" "" absent ns/row
        return
    }
    set t [dict create]
    foreach l [split [string trim [run [list tclsh [file join $::BENCH sqlite bench.tcl] $nrows] [list TCLSQLITE=[dict get $tools tclsqlite]]]] \n] {
        lassign $l k v
        dict set t $k $v
    }
    set ver "[tclshVersion], sqlite3 3.54.0"
    foreach m {select insert} {
        # The cost of the binding: the time of each row above the C API.
        add sqlite $m per-row "tclsh sqlite3" $ver [format %.1f [expr {([dict get $t $m] - [dict get $cd $m]) / $nrows * 1e9}]] ns/row
    }
}

# ---- the table and the check -------------------------------------------

proc writeTable {out} {
    set f [open [file join $out bench.tsv] w]
    puts $f "group\tmeasure\tcase\truntime\tversion\tvalue\tunit"
    foreach r $::rows {puts $f [join $r \t]}
    close $f
    set md [list "| Group | Measure | Case | Runtime | Version | Value | Unit |" "|---|---|---|---|---|---:|---|"]
    foreach r $::rows {lappend md "| [join $r { | }] |"}
    set text "[join $md \n]\n"
    set f [open [file join $out bench.md] w]
    puts -nonewline $f $text
    close $f
    if {[info exists ::env(GITHUB_STEP_SUMMARY)]} {
        set f [open $::env(GITHUB_STEP_SUMMARY) a]
        puts -nonewline $f "### The outside benchmarks\n\n$text"
        close $f
    }
    puts $text
}

proc readTsv {path} {
    set f [open $path]
    set lines [split [read $f] \n]
    close $f
    set out {}
    foreach line [lrange $lines 1 end] {
        if {$line eq ""} continue
        lappend out [split $line \t]
    }
    return $out
}

# Each gate row: group, measure, case (or *), other runtime, the minimum
# ratio, and higher or lower (which side is better). Gives the count of
# failed gates.
proc checkGates {gatesPath table dryRun {groups {}}} {
    set gates {}
    set f [open $gatesPath]
    set lines [split [read $f] \n]
    close $f
    set n 0
    foreach line $lines {
        incr n
        set line [string trim $line]
        if {$line eq "" || [string index $line 0] eq "#"} continue
        set parts [split $line \t]
        if {[lindex $parts 0] eq "group"} continue
        if {[llength $parts] != 6 || [lindex $parts 5] ni {higher lower} || ![string is double -strict [lindex $parts 4]]} {
            puts stderr "$gatesPath:$n: a row needs 6 fields: group measure case other ratio higher|lower"
            exit 1
        }
        lappend gates $parts
    }
    set values [dict create]
    foreach r $table {
        set v [lindex $r 5]
        if {[string is double -strict $v]} {dict set values [list [lindex $r 0] [lindex $r 1] [lindex $r 2] [lindex $r 3]] $v}
    }
    set bad 0
    foreach g $gates {
        lassign $g group measure case other ratio better
        if {[llength $groups] && $group ni $groups} continue
        if {$case eq "*"} {
            set cases {}
            foreach k [dict keys $values] {
                if {[lindex $k 0] eq $group && [lindex $k 1] eq $measure && [lindex $k 2] ni $cases} {lappend cases [lindex $k 2]}
            }
            set cases [lsort $cases]
            if {![llength $cases]} {set cases [list $case]}
        } else {
            set cases [list $case]
        }
        foreach c $cases {
            set z None
            set o None
            if {[dict exists $values [list $group $measure $c ztcl]]} {set z [dict get $values [list $group $measure $c ztcl]]}
            if {[dict exists $values [list $group $measure $c $other]]} {set o [dict get $values [list $group $measure $c $other]]}
            if {$z eq "None" || $o eq "None"} {
                puts [format "%-6s %-9s %-14s ztcl/%-20s no number (ztcl %s, other %s)" $group $measure $c $other $z $o]
                if {!$dryRun} {incr bad}
                continue
            }
            set r [expr {$better eq "higher" ? double($z) / $o : double($o) / $z}]
            set ok [expr {$r >= $ratio}]
            puts [format "%-6s %-9s %-14s ztcl/%-20s %.2f (gate %s) %s" $group $measure $c $other $r $ratio [expr {$ok ? "ok" : "FAIL"}]]
            if {!$ok && !$dryRun} {incr bad}
        }
    }
    return $bad
}

proc usage {} {
    puts stderr "usage: bench-stdlib.tcl ?--only GROUPS? ?--others-only? ?--check GATES? ?--dry-run? ?--ztcl PATH? ?--data DIR? ?--out DIR? ?--quick?"
    exit 2
}

set A [dict create only json,http,tls,sqlite othersOnly 0 check "" dryRun 0 ztcl [file join $TOP zig-out bin ztcl] data "" out [file join $TOP zig-out bench] quick 0]
for {set i 0} {$i < [llength $argv]} {incr i} {
    set o [lindex $argv $i]
    switch -- $o {
        --others-only {dict set A othersOnly 1}
        --dry-run {dict set A dryRun 1}
        --quick {dict set A quick 1}
        --only - --check - --ztcl - --data - --out {
            incr i
            if {$i >= [llength $argv]} usage
            dict set A [string range $o 2 end] [lindex $argv $i]
        }
        default usage
    }
}
set out [file normalize [dict get $A out]]
file mkdir $out
set tmpdir [file join $out tmp-[pid]]
file mkdir $tmpdir

proc main {} {
    global A rows
    set out [file normalize [dict get $A out]]
    if {[dict get $A check] ne "" && [dict get $A dryRun]} {
        set tsv [file join $out bench.tsv]
        set table [expr {[file exists $tsv] ? [readTsv $tsv] : {}}]
        checkGates [dict get $A check] $table 1
        return 0
    }
    set fetch [list sh [file join $::BENCH fetch.sh]]
    if {[dict get $A data] ne ""} {lappend fetch [dict get $A data]}
    set data [string trim [run $fetch]]
    set tools [setup $data $out]
    set ztcl [expr {[dict get $A othersOnly] ? "" : [file normalize [dict get $A ztcl]]}]
    set groups [split [dict get $A only] ,]
    if {"json" in $groups} {benchJson $data $tools $ztcl [dict get $A othersOnly]}
    if {"http" in $groups} {benchHttp $tools [dict get $A quick]}
    if {"tls" in $groups} {benchTls $tools $out [dict get $A quick]}
    if {"sqlite" in $groups} {benchSqlite $tools [dict get $A quick]}
    writeTable $out
    if {[dict get $A check] ne ""} {
        return [expr {[checkGates [dict get $A check] $rows 0 $groups] ? 1 : 0}]
    }
    return 0
}

set rc [catch main status]
file delete -force $tmpdir
if {$rc} {
    puts stderr $::errorInfo
    exit 2
}
exit $status
