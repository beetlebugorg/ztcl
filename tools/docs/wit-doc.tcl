# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Writes the reference of the import families of the device APIs from
# their WIT files:
#
#   zig-out/bin/ztcl --allow file,channels --tclsh tools/docs/wit-doc.tcl ?--check?
#
# docs/modules/wasm-device.md is docs/modules/wasm-device-intro.md, then
# a section for each interface of wit/device/: info, location, motion,
# and audio. Each section has a table of the imports (the core name, the
# core type, and the comment of the function in the WIT file) and a
# table of the enums with the number of each value. --check writes
# nothing, and exits with 1 when the page differs from what the files
# give, as the CI does.
#
# The parser reads the subset of WIT that the files use: package,
# interface, type, enum (on one line or with one value on each line),
# func, and comments of `//`. A comment just before a function or an
# enum is its text.

set root [file dirname [file dirname [file dirname [file normalize [info script]]]]]
set check [expr {[lindex $argv 0] eq "--check"}]

# The core type of a WIT type, given the aliases of the interface.
proc core {type aliases} {
    while {[dict exists $aliases $type]} { set type [dict get $aliases $type] }
    switch -glob -- $type {
        f64 { return f64 }
        f32 { return f32 }
        string - list<* { return {i32 i32} }
        default { return i32 }
    }
}

# The interfaces of one file: a list of dicts with name, funcs, and enums.
proc parse {path} {
    set f [open $path r]
    fconfigure $f -encoding utf-8
    set lines [split [read $f] \n]
    close $f
    set out {}
    set doc {}
    set iface ""
    set enum ""
    foreach line $lines {
        set t [string trim $line]
        if {$enum ne ""} {
            # A value of a long enum, with its own comments.
            if {$t eq "\}"} {
                dict lappend cur enums [list $enum $members $enumDoc]
                set enum ""
                continue
            }
            if {[string match //* $t]} continue
            if {[regexp {^([a-z0-9-]+),?$} $t -> v]} { lappend members $v }
            continue
        }
        if {[regexp {^interface ([a-z0-9-]+) \{$} $t -> iface]} {
            set cur [dict create name $iface funcs {} enums {} aliases {}]
            set doc {}
            continue
        }
        if {$iface eq ""} continue
        if {[string match //* $t]} {
            lappend doc [string trim [string range $t 2 end]]
            continue
        }
        if {$t eq ""} {
            set doc {}
            continue
        }
        if {$t eq "\}"} {
            lappend out $cur
            set iface ""
            continue
        }
        if {[regexp {^type ([a-z0-9-]+) = (.+);$} $t -> name type]} {
            dict set cur aliases $name $type
            set doc {}
            continue
        }
        if {[regexp {^enum ([a-z0-9-]+) \{ (.*) \}$} $t -> name values]} {
            dict lappend cur enums [list $name [lmap v [split $values ,] {string trim $v}] [join $doc " "]]
            set doc {}
            continue
        }
        if {[regexp {^enum ([a-z0-9-]+) \{$} $t -> enum]} {
            set members {}
            set enumDoc [join $doc " "]
            set doc {}
            continue
        }
        if {[regexp {^([a-z0-9-]+): func\((.*)\)(?: -> ([a-z0-9<>-]+))?;$} $t -> name params result]} {
            set ps {}
            foreach p [split $params ,] {
                set p [string trim $p]
                if {$p eq ""} continue
                lassign [split $p :] pname ptype
                lappend ps [list [string trim [string trimleft $pname %]] [string trim $ptype]]
            }
            dict lappend cur funcs [list $name $ps $result [join $doc " "]]
            set doc {}
            continue
        }
        error "$path: a line that the parser does not read: $t"
    }
    return $out
}

# The Markdown of one interface.
proc section {i} {
    set aliases [dict get $i aliases]
    set name [dict get $i name]
    set md "### $name\n\n"
    append md "The interface `$name` of [link $name]: each import is `$name.NAME` of the module.\n\n"
    append md "| Import | Core type | What it does |\n|---|---|---|\n"
    foreach fn [dict get $i funcs] {
        lassign $fn fname params result doc
        set core {}
        set names {}
        foreach p $params {
            lassign $p pn pt
            lappend core {*}[core $pt $aliases]
            lappend names [string map {- _} $pn]
        }
        set r [expr {$result eq "" ? "" : [core $result $aliases]}]
        set sig "([join $core { }])[expr {$r eq "" ? "" : " -> $r"}]"
        set doc [string map {| \\|} $doc]
        append md "| `[string map {- _} $fname]([join $names {, }])` | `$sig` | $doc |\n"
    }
    append md "\n| Enum | Values |\n|---|---|\n"
    foreach e [dict get $i enums] {
        lassign $e ename values
        if {$ename eq "error-code"} continue
        set vs {}
        set n 0
        foreach v $values { lappend vs "`$v` $n"; incr n }
        append md "| `$ename` | [join $vs {, }] |\n"
    }
    return $md\n
}

proc link {name} {
    return "\[wit/device/$name.wit\](../../wit/device/$name.wit)"
}

set f [open [file join $root docs modules wasm-device-intro.md] r]
fconfigure $f -encoding utf-8
set page [string trimright [read $f]]\n\n
close $f
append page "## Reference\n\n"
append page "The tables come from the WIT files. The core type is that of `ztcl::wasm`: a pointer and a length are two `i32`. The error codes of each family are those of \[the rules of each family\](wasm-host.md#the-rules-of-each-family).\n\n"
foreach name {info location motion audio} {
    foreach i [parse [file join $root wit device $name.wit]] { append page [section $i] }
}
set page [string trimright $page]\n
set out [file join $root docs modules wasm-device.md]
if {$check} {
    set f [open $out r]
    fconfigure $f -encoding utf-8
    set old [read $f]
    close $f
    if {$old ne $page} {
        puts stderr "docs/modules/wasm-device.md differs from the WIT files: run tools/docs/wit-doc.tcl"
        exit 1
    }
    puts "docs/modules/wasm-device.md is current"
    exit 0
}
set f [open $out w]
fconfigure $f -encoding utf-8 -translation lf
puts -nonewline $f $page
close $f
puts "wrote docs/modules/wasm-device.md"
