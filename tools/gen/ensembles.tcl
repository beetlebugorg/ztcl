# Writes src/builtinens_table.zig: the built-in ensembles of Tcl 8.6
# and 9.1, as tclsh gives them (ztcl#1492).
#
#   tclsh9.1 tools/gen/ensembles.tcl TCLSH86 TCLSH91 > src/builtinens_table.zig
#
# It runs itself with `-dump` in each tclsh. The dump prints each
# ensemble command of the global namespace and of the namespaces below
# it, with its configuration, the map in the order of tclsh. The table
# keeps the ensembles of the commands that ztcl has (`bases`) and the
# ensembles that their maps name, such as ::tcl::binary::encode.
#
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

proc walk {ns} {
    set out {}
    foreach c [info commands ${ns}::*] {
        if {[catch {namespace ensemble exists $c} e] || !$e} continue
        lappend out $c
    }
    foreach child [namespace children $ns] {lappend out {*}[walk $child]}
    return $out
}

if {[lindex $argv 0] eq "-dump"} {
    foreach c [lsort -unique [walk ::]] {
        puts [list [string trimleft $c :] [namespace ensemble configure $c]]
    }
    exit
}

# The commands of ztcl whose ensembles the table has.
set bases {array binary chan clock dict encoding file info namespace string tcl::prefix zipfs}

proc trim {name} {string trimleft $name :}

# The entries of one tclsh: a list of {name ns prefixes words map}, and
# a list of {target words}.
proc entries {tclsh} {
    set dump {}
    foreach line [split [exec $tclsh [info script] -dump] \n] {
        if {$line ne ""} {dict set dump [lindex $line 0] [lindex $line 1]}
    }
    set ens {}
    set targets {}
    set todo {}
    foreach b $::bases {
        if {[dict exists $dump $b]} {lappend todo $b [list $b]}
    }
    while {[llength $todo]} {
        set todo [lassign $todo name words]
        set cfg [dict get $dump $name]
        set ns [trim [dict get $cfg -namespace]]
        set map {}
        foreach {sub target} [dict get $cfg -map] {
            set t [trim [lindex $target 0]]
            lappend map $sub $t
            # A target in the namespace of the ensemble or below its
            # name, or an ensemble of its own, is a command that ztcl
            # makes. Another target,
            # such as ::fconfigure, is a command of its own.
            if {$t eq "${ns}::$sub" || $t eq "${name}::$sub" || [dict exists $dump $t]} {
                lappend targets [list $t [list {*}$words $sub]]
            }
            if {[dict exists $dump $t]} {lappend todo $t [list {*}$words $sub]}
        }
        lappend ens [list $name $ns [dict get $cfg -prefixes] $words $map]
    }
    return [list $ens $targets]
}

proc zstr {s} {return "\"$s\""}
proc zlist {l} {
    set out {}
    foreach s $l {lappend out [zstr $s]}
    if {[llength $out] == 1} {return "&.{[lindex $out 0]}"}
    return "&.{ [join $out {, }] }"
}

proc table {version tclsh} {
    lassign [entries $tclsh] ens targets
    puts "pub const ens_$version = \[_\]Ens\{"
    foreach e $ens {
        lassign $e name ns prefixes words map
        set pairs {}
        foreach {s t} $map {lappend pairs ".{ [zstr $s], [zstr $t] }"}
        puts "    .{ .name = [zstr $name], .ns = [zstr $ns], .prefixes = [expr {$prefixes ? "true" : "false"}], .words = [zlist $words], .map = &.{ [join $pairs {, }] } },"
    }
    puts "\};\n"
    puts "pub const targets_$version = \[_\]Target\{"
    foreach t $targets {
        lassign $t name words
        puts "    .{ .name = [zstr $name], .words = [zlist $words] },"
    }
    puts "\};\n"
}

lassign $argv t86 t91
# The names of the commands of the maps of both releases and their
# namespaces, for the test of a missing command name.
set names {}
foreach t [list $t86 $t91] {
    foreach target [lindex [entries $t] 1] {
        set n [lindex $target 0]
        lappend names $n [string range $n 0 [expr {[string last :: $n] - 1}]]
    }
}
puts {//! The built-in ensembles of Tcl 8.6 and 9.1 (ztcl#1492), from
//! `tools/gen/ensembles.tcl` run with tclsh 8.6.16 and 9.1.0. Do not edit:
//! run the tool again. `builtinens.zig` has the algorithm.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

/// An ensemble: its name and namespace with no leading "::", whether
/// it takes a unique prefix of a subcommand, the words of the commands
/// of ztcl that a call of it stands for (the command, then the
/// subcommands), and its map: pairs of a subcommand and a command.
pub const Ens = struct {
    name: []const u8,
    ns: []const u8,
    prefixes: bool,
    words: []const []const u8,
    map: []const [2][]const u8,
};

/// A command of a map that ztcl makes: its name, and the words of the
/// commands of ztcl that it stands for.
pub const Target = struct {
    name: []const u8,
    words: []const []const u8,
};
}
table 8_6 $t86
table 9_1 $t91
puts "/// The names of the commands of the maps of both releases, and the"
puts "/// namespaces that hold them."
puts "pub const names = \[_\]\[\]const u8\{"
foreach n [lsort -unique $names] {puts "    [zstr $n],"}
puts "\};"
