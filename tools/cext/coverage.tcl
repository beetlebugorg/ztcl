# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Writes the coverage table of the stubs tables into docs/dev/cext.md,
# between the lines <!-- coverage --> and <!-- /coverage -->. A slot is
# done in a path when a group file of the path has a pub fn of its name,
# or a pub const of its name from the adapter `wrap.tclSlot`:
# the groups of src/cext/stubs.zig (native) and of
# src/cext/wasm_stubs.zig (WebAssembly).
#
#   zig-out/bin/ztcl --allow file,channels --tclsh tools/cext/coverage.tcl          (write the table)
#   zig-out/bin/ztcl --allow file,channels --tclsh tools/cext/coverage.tcl --check  (fail when the page is old)

set root [file dirname [file dirname [file dirname [file normalize [info script]]]]]
set src [file join $root src cext]

proc slurp {path} {
    set f [open $path rb]
    fconfigure $f -encoding utf-8
    set d [read $f]
    close $f
    return $d
}

# The names of the pub fns of the group files of a path.
proc path_done {name} {
    global src
    set text [slurp [file join $src $name]]
    regexp {const groups = \.\{(.*?)\};} $text - groups
    set files {}
    foreach {- f} [regexp -all -inline {@import\("(\w+\.zig)"\)} $groups] {lappend files $f}
    if {[string first @This() $groups] >= 0} {lappend files $name}
    set out {}
    foreach f $files {
        foreach {- n c} [regexp -all -inline {pub (?:fn (\w+)\(|const (\w+) = wrap\.tclSlot)} [slurp [file join $src $f]]] {
            dict set out $n$c 1
        }
    }
    return $out
}

set done [path_done stubs.zig]
set wdone [path_done wasm_stubs.zig]
set slots [slurp [file join $src slots.zig]]
set labels {}
foreach {- k v} [regexp -all -inline {\.(\w+) => "([^"]+)"} $slots] {dict set labels $k $v}
# The order of the build-out: the use by the corpus of docs/dev/cext.md.
set order {memory packages objects scripts_and_results channels strings_and_encodings
    lists_and_dicts errors interps_and_commands hash_tables variables events
    namespaces threads filesystem zlib}
if {[lsort $order] ne [lsort [dict keys $labels]]} {
    error "the order list needs each area"
}
set pub [regexp -all -inline {\.name = "(\w+)", \.area = \.(\w+)} $slots]
set rows [list "| Area | Slots | Native | WebAssembly | Missing in native |" "|---|---:|---:|---:|---|"]
set tot {0 0 0}
foreach a $order {
    set names {}
    foreach {- n ar} $pub {
        if {$ar eq $a} {lappend names $n}
    }
    set d 0; set w 0; set miss {}
    foreach n $names {
        if {[dict exists $done $n]} {incr d} else {lappend miss $n}
        if {[dict exists $wdone $n]} {incr w}
    }
    lset tot 0 [expr {[lindex $tot 0] + [llength $names]}]
    lset tot 1 [expr {[lindex $tot 1] + $d}]
    lset tot 2 [expr {[lindex $tot 2] + $w}]
    if {![llength $miss]} {
        set m none
    } elseif {[llength $miss] <= 6} {
        set m [join [lmap n $miss {string cat `$n`}] ", "]
    } else {
        set m "[llength $miss] slots"
    }
    lappend rows "| [dict get $labels $a] | [llength $names] | $d | $w | $m |"
}
lassign $tot t0 t1 t2
lappend rows "| **public, all** | **$t0** | **$t1** ([expr {$t1 * 100 / $t0}]%) | **$t2** ([expr {$t2 * 100 / $t0}]%) | |"
proc tab {name} {
    global slots done wdone
    regexp "pub const $name = \\\[_\\\]\\?\\\[\\\]const u8\\{(.*?)\\};" $slots - body
    set names [lmap {- n} [regexp -all -inline {"(\w+)"} $body] {string cat $n}]
    set d 0; set w 0
    foreach n $names {
        if {[dict exists $done $n]} {incr d}
        if {[dict exists $wdone $n]} {incr w}
    }
    return [list [llength $names] $d $w]
}
foreach {name label} {internal internal int_plat {internal platform} plat platform} {
    lassign [tab $name] n d w
    lappend rows "| **$label** | **$n** | **$d** | **$w** | |"
}
set table [join $rows \n]
set page [file join $root docs dev cext.md]
set text [slurp $page]
set open "<!-- coverage -->\n"
set close "<!-- /coverage -->"
set i [string first $open $text]
set j [string first $close $text $i]
if {$i < 0 || $j < 0} {error "no coverage markers in docs/dev/cext.md"}
set new [string range $text 0 [expr {$i + [string length $open] - 1}]]$table\n[string range $text $j end]
if {$argv eq "--check"} {
    if {$new ne $text} {
        puts stderr "docs/dev/cext.md: the coverage table is old. Run zig-out/bin/ztcl --allow file,channels --tclsh tools/cext/coverage.tcl"
        exit 1
    }
} else {
    set f [open $page wb]
    fconfigure $f -encoding utf-8
    puts -nonewline $f $new
    close $f
}
puts "public: native $t1 of $t0, WebAssembly $t2 of $t0"
