# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The package ztcl::template::rt 1.0: the runtime of the templates of
# ztcl::template. The module ztcl::template::rt of src/template/cmd.zig
# has this file.
#
# A compiled template is a plain Tcl proc. Most of its code is inline:
# it appends constant text, reads a dict with "dict exists" and
# "dict get", and escapes with "string map". The proc calls this
# runtime only for these parts:
#
# - Get reads a path that has a number as a step. A step reads a key
#   of a dict, or else an element of a list.
# - The array helpers maps the name of each helper to its command.
#   A compiled call reads the array and calls the command. Helper
#   gives the error "no helper" for a name with no entry.
# - The built-in helpers are procs in ::ztcl::template::rt::h.
#
# The text of the runtime is also in the variable script, so that
# "ztcl::template build -standalone" can put a copy in a file. Then the
# file runs with no ztcl::template, also in tclsh 8.6.

namespace eval ::ztcl::template::rt {variable script {
namespace eval ::ztcl::template::rt {
    variable helpers
    array set helpers {}
}

proc ::ztcl::template::rt::Fail {msg} {
    return -code error -errorcode {ZTCL TEMPLATE} $msg
}

# The value of the path STEPS in the value V. A missing step gives an
# empty string.
proc ::ztcl::template::rt::Get {v steps} {
    foreach s $steps {
        if {[dict exists $v $s]} {
            set v [dict get $v $s]
        } elseif {[string is integer -strict $s] && ![catch {llength $v} len] && $s >= 0 && $s < $len} {
            set v [lindex $v $s]
        } else {
            return ""
        }
    }
    return $v
}

# A call of a helper that had no entry when the template compiled.
proc ::ztcl::template::rt::Helper {name hash args} {
    variable helpers
    if {![info exists helpers($name)]} {Fail "no helper \"$name\""}
    if {[llength $hash]} {return [{*}$helpers($name) {*}$args $hash]}
    return [{*}$helpers($name) {*}$args]
}

proc ::ztcl::template::rt::True {v} {
    expr {$v ne "" && $v ne "0" && $v ne "false"}
}

# ztcl::template::rt::helper NAME ?COMMAND?
# The same as "ztcl::template helper", for a file with no ztcl::template.
proc ::ztcl::template::rt::helper {name args} {
    variable helpers
    if {![llength $args]} {
        if {![info exists helpers($name)]} {Fail "no helper \"$name\""}
        return $helpers($name)
    }
    set cmd [lindex $args 0]
    if {$cmd eq ""} {unset -nocomplain helpers($name)} else {set helpers($name) $cmd}
    return
}

namespace eval ::ztcl::template::rt::h {
    proc eq {a b} {expr {$a eq $b}}
    proc ne {a b} {expr {$a ne $b}}
    proc lt {a b} {expr {$a < $b}}
    proc gt {a b} {expr {$a > $b}}
    proc le {a b} {expr {$a <= $b}}
    proc ge {a b} {expr {$a >= $b}}
    proc not {a} {expr {![::ztcl::template::rt::True $a]}}
    proc and {args} {foreach a $args {if {![::ztcl::template::rt::True $a]} {return 0}}; return 1}
    proc or {args} {foreach a $args {if {[::ztcl::template::rt::True $a]} {return 1}}; return 0}
    proc len {v} {llength $v}
    proc join {v {sep ", "}} {::join $v $sep}
    proc lookup {v key} {if {![catch {dict get $v $key} r]} {return $r}; return ""}
    proc default {v d} {expr {$v eq "" ? $d : $v}}
    proc format {f args} {::format $f {*}$args}
    proc add {a b} {expr {$a + $b}}
}
foreach ::ztcl::template::rt::_h {eq ne lt gt le ge not and or len join lookup default format add} {
    set ::ztcl::template::rt::helpers($::ztcl::template::rt::_h) ::ztcl::template::rt::h::$::ztcl::template::rt::_h
}
unset ::ztcl::template::rt::_h
}}
uplevel #0 $::ztcl::template::rt::script

package provide ztcl::template::rt 1.0
