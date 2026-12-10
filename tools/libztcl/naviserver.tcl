# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The page-load benchmark of libztcl with NaviServer (docs/dev/libztcl.md).
#
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/libztcl/naviserver.tcl build TARBALL KIT OUT
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/libztcl/naviserver.tcl bench KIT OUT [ROUNDS]
#
# build: extracts the NaviServer release TARBALL twice under OUT and
#   builds it with no change, once with --with-tcl=KIT/lib (the kit of
#   `zig build libztcl --prefix KIT`) into OUT/ns-ztcl, and once with the
#   tclConfig.sh of the Tcl of the host into OUT/ns-tcl.
# bench: writes the pages and a config with ports 18001 (Tcl) and 18002
#   (libztcl), and runs tools/libztcl/httpload.zig on each case: a static
#   file of 4 KB, a small ADP page, an ADP page with Tcl work (lists,
#   dicts, strings, and a JSON text of 200 records), and 200 keep-alive
#   connections on the small page. It prints the requests per second,
#   p50, p99, and the resident memory of nsd after the run.
# The source of NaviServer is not read; the script runs its build.

set here [file dirname [file normalize [info script]]]
source $here/../lib/run.tcl
set root [file dirname [file dirname $here]]
set zig [expr {[info exists ::env(ZIG)] && $::env(ZIG) ne "" ? $::env(ZIG) : "zig"}]

# Runs a program with its output in a log file. A failure stops the
# script with the status of the program.
proc logged {log args} {
    if {[catch {exec {*}$args > $log 2>@stderr} - opts]} {exit [run::status $opts]}
}

proc build {tarball kit out} {
    set kit [file normalize $kit]
    set tarball [file normalize $tarball]
    file mkdir $out
    set out [file normalize $out]
    set hostcfg [file dirname [exec tclsh << {puts [info library]}]]
    foreach v {ztcl tcl} {
        file delete -force $out/src-$v
        file mkdir $out/src-$v
        exec tar -C $out/src-$v --strip-components=1 -xzf $tarball
        if {$v eq "ztcl"} {set with $kit/lib} else {set with $hostcfg}
        if {![file exists $with/tclConfig.sh]} {set with /usr/lib}
        cd $out/src-$v
        logged configure.log $out/src-$v/configure --prefix=$out/ns-$v --with-tcl=$with
        logged make.log make -j2
        logged install.log make install
    }
    # The line of ldd with libtcl8.6, as grep prints it.
    foreach line [split [exec ldd $out/ns-ztcl/bin/nsd] \n] {
        if {[string first libtcl8.6 $line] >= 0} {puts $line}
    }
}

proc pages {dir} {
    set p $dir/pages
    set f [open $p/static.txt w]
    puts $f [string repeat x 4096]
    close $f
    set f [open $p/small.adp w]
    puts $f {<html><body><p>Hello <%= [ns_conn url] %> at <%= [clock seconds] %></p></body></html>}
    close $f
    set f [open $p/work.adp w]
    puts -nonewline $f {<%
set rows {}
for {set i 0} {$i < 200} {incr i} {
    lappend rows [dict create id $i name "item-$i" tags [list a b [expr {$i % 7}]] score [expr {$i * 1.5}]]
}
set out {}
foreach r $rows {
    set parts {}
    dict for {k v} $r {
        lappend parts "\"$k\": \"[string map {\" \\\"} $v]\""
    }
    lappend out "{[join $parts {, }]}"
}
set json "\[[join $out {, }]\]"
set counts [dict create]
foreach w [split [string repeat "alpha beta gamma delta " 50]] { if {$w ne ""} { dict incr counts $w } }
ns_adp_puts "<pre>[string length $json] [dict get $counts beta]</pre>"
%>
}
    close $f
}

# The output of a program with the error mixed in, and no failure.
proc quiet {args} {
    catch {exec {*}$args 2>@1} out
    return $out
}

proc bench {kit out {rounds 2}} {
    global zig root
    set kit [file normalize $kit]
    set out [file normalize $out]
    exec $zig build-exe -O ReleaseFast -lc $root/tools/libztcl/httpload.zig -femit-bin=$out/httpload > /dev/null 2>@stderr
    foreach v {tcl ztcl} {
        set port [expr {$v eq "ztcl" ? 18002 : 18001}]
        file mkdir $out/ns-$v/pages
        pages $out/ns-$v
        set text [run::read $out/ns-$v/conf/simple-config.tcl]
        set f [open $out/ns-$v/conf/bench.tcl w]
        puts -nonewline $f [regsub -all {port            8000} $text "port            $port"]
        close $f
    }
    set cases {{static static.txt 30000 20} {small small.adp 10000 20} {work work.adp 2000 8} {keepalive small.adp 20000 200}}
    for {set r 1} {$r <= $rounds} {incr r} {
        foreach v {tcl ztcl} {
            set port 18001
            set lp ""
            if {$v eq "ztcl"} {set port 18002; set lp $kit/lib}
            cd $out/ns-$v
            set ::env(LD_LIBRARY_PATH) $lp
            set pid [exec $out/ns-$v/bin/nsd -f -t conf/bench.tcl > $out/nsd-$v.log 2>@1 &]
            exec sleep 8
            quiet $out/httpload $port work.adp 300 4
            foreach c $cases {
                lassign $c name page count conc
                puts "round $r $v $name [quiet $out/httpload $port $page $count $conc]"
            }
            puts "round $r $v rss_kb=[string trim [exec ps -o rss= -p $pid]]"
            catch {exec kill $pid}
            exec sleep 2
        }
    }
}

set cmd [lindex $argv 0]
switch -- $cmd {
    build {build {*}[lrange $argv 1 end]}
    bench {bench {*}[lrange $argv 1 end]}
    default {
        puts stderr "usage: naviserver.tcl build TARBALL KIT OUT | bench KIT OUT \[ROUNDS\]"
        exit 2
    }
}
