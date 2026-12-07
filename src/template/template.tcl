# SPDX-License-Identifier: BSD-2-Clause
#
# The package ztcl::template 1.0: templates in the style of Handlebars
# for Tcl values. src/template/cmd.zig has this file.
#
# This file is the thin Tcl layer. The parse of a template and the Tcl
# code of its proc come from the native command
# ztcl::template::_body TEXT HELPERS ?NS? (src/template/parse.zig and
# gen.zig). HELPERS is the list of the names of the helpers that exist
# when the template compiles, and NS is the namespace of a built file.
#
# "compile" makes a plain Tcl proc from that code, once for each text.
# The proc has no parse and no eval at run time, so the bytecode
# compiler and the JIT run it as any proc. "build" writes the same procs
# to a Tcl file, which needs only the small runtime of
# src/template/rt.tcl, so it runs in tclsh 8.6 and 9 too.
#
# Tcl values have no type: a dict and a list of an even length can be
# the same string. So the template says which one it reads: a path step
# reads a key of a dict, or with a number, an element of a list;
# {{#each x}} walks a list; and {{#each pairs x as |value key|}} walks
# the keys of a dict. A value is false in {{#if}} when it is empty, 0,
# or false.

# The runtime: the module ztcl::template::rt (src/template/rt.tcl).
package require ztcl::template::rt 1.0

namespace eval ::ztcl::template {
    variable count 0
    variable cache
    variable partials
    variable texts
    array set cache {}
    array set partials {}
    array set texts {}
    namespace export build compile render eval partial helper
    namespace ensemble create -subcommands {build compile render eval partial helper}
}

proc ::ztcl::template::Fail {msg} {
    return -code error -errorcode {ZTCL TEMPLATE} $msg
}

# The Tcl code of the body of the proc of TEXT, from the native parser.
# In a proc in memory (ns empty), the code calls the helpers and the
# partials of now directly.
proc ::ztcl::template::Body {text} {
    variable ns
    variable partials
    if {$ns ne ""} {return [_body $text [array get ::ztcl::template::rt::helpers] $ns]}
    return [_body $text [array get ::ztcl::template::rt::helpers] "" [array names partials]]
}

# Compiles each cached template and each partial again, under the same
# names, after a change of the helpers or of a partial.
proc ::ztcl::template::Again {} {
    variable cache
    variable texts
    variable ns ""
    foreach {name text} [array get texts] {proc ::ztcl::template::p::$name {data args} [Body $text]}
    foreach {text cmd} [array get cache] {proc $cmd {data args} [Body $text]}
}

namespace eval ::ztcl::template {variable ns ""}
namespace eval ::ztcl::template::p {}

# ---- Run --------------------------------------------------------------

proc ::ztcl::template::Partial {name data root} {
    variable partials
    if {![info exists partials($name)]} {Fail "no partial \"$name\""}
    return [$partials($name) $data $root]
}

# ---- Commands ---------------------------------------------------------

# ztcl::template compile TEXT
# Gives the name of a command that renders the template: CMD DATA.
proc ::ztcl::template::compile {text} {
    variable cache
    variable count
    variable ns ""
    if {[info exists cache($text)]} {return $cache($text)}
    set body [Body $text]
    set name ::ztcl::template::t[incr count]
    proc $name {data args} $body
    set cache($text) $name
    return $name
}

# ztcl::template render TEXT DATA
proc ::ztcl::template::render {text data} {
    return [[compile $text] $data]
}

# ztcl::template eval TEXT ?DATA?
# Renders TEXT with the variables of the caller as the context, when no
# DATA is given.
proc ::ztcl::template::eval {text args} {
    if {[llength $args] > 1} {return -code error -errorcode {TCL WRONGARGS} "wrong # args: should be \"ztcl::template eval text ?data?\""}
    if {[llength $args]} {return [render $text [lindex $args 0]]}
    set data {}
    foreach v [uplevel 1 {info vars}] {
        upvar 1 $v x
        if {[array exists x]} {dict set data $v [array get x]} elseif {[info exists x]} {dict set data $v $x}
    }
    return [render $text $data]
}

# ztcl::template partial NAME TEXT
# A partial is the proc ::ztcl::template::p::NAME, so a template that
# calls it directly gets the new text of the partial.
proc ::ztcl::template::partial {name text} {
    variable partials
    variable texts
    variable ns ""
    set new [expr {![info exists partials($name)]}]
    if {[regexp {^[A-Za-z0-9_.-]+$} $name]} {
        set texts($name) $text
        set partials($name) ::ztcl::template::p::$name
        proc ::ztcl::template::p::$name {data args} [Body $text]
    } else {
        set partials($name) [compile $text]
    }
    # A new partial: the templates that called it by its name call it
    # directly now.
    if {$new} Again
    return
}

# ztcl::template helper NAME ?COMMAND?
# COMMAND gets the arguments of the call, and a dict of the hash pairs
# as a last argument when the call has some. With no COMMAND, gives it.
# An empty COMMAND removes the helper.
proc ::ztcl::template::helper {name args} {
    if {[llength $args] > 1} {return -code error -errorcode {TCL WRONGARGS} "wrong # args: should be \"ztcl::template helper name ?command?\""}
    set r [::ztcl::template::rt::helper $name {*}$args]
    if {[llength $args]} Again
    return $r
}

# ztcl::template build ?-namespace NS? ?-standalone? ?-o FILE? NAME TEXT ?NAME TEXT ...?
# ztcl::template build ?-namespace NS? ?-standalone? ?-o FILE? FOLDER
# Gives the text of a Tcl file with a proc NS::NAME for each template,
# or writes it to FILE. A FOLDER gives a template for each file NAME.hbs.
proc ::ztcl::template::build {args} {
    variable ns "::tpl"
    set usage "wrong # args: should be \"ztcl::template build ?-namespace ns? ?-standalone? ?-o file? name text ?name text ...?\""
    set file ""
    set standalone 0
    while {[llength $args] && [string match -* [lindex $args 0]]} {
        set args [lassign $args opt]
        switch -- $opt {
            -namespace - -o {
                if {![llength $args]} {return -code error -errorcode {TCL WRONGARGS} $usage}
                set args [lassign $args val]
                if {$opt eq "-o"} {set file $val} else {set ns ::[string trim $val :]}
            }
            -standalone {set standalone 1}
            -- break
            default {Fail "bad option \"$opt\": must be -namespace, -o, or -standalone"}
        }
    }
    if {[llength $args] == 1} {
        set dir [lindex $args 0]
        set args {}
        foreach f [lsort [glob -nocomplain -directory $dir -types f *.hbs]] {
            set ch [open $f r]
            lappend args [file rootname [file tail $f]] [read $ch]
            close $ch
        }
        if {![llength $args]} {Fail "no file *.hbs in \"$dir\""}
    } elseif {![llength $args] || [llength $args] % 2} {
        return -code error -errorcode {TCL WRONGARGS} $usage
    }
    set out "# The procs of templates, from ztcl::template build. A new build\n# replaces this file.\n"
    if {$standalone} {
        append out "if {!\[namespace exists ::ztcl::template::rt\]} {$::ztcl::template::rt::script}\n"
    } else {
        append out "package require ztcl::template::rt 1.0\n"
    }
    append out "namespace eval [list $ns] {}\n"
    foreach {name text} $args {
        if {[catch {Body $text} body]} {Fail "template \"$name\": $body"}
        append out "\nproc [list ${ns}::$name] {data args} [list \n$body\n]\n"
    }
    if {$file eq ""} {return $out}
    set ch [open $file w]
    puts -nonewline $ch $out
    close $ch
    return
}

package provide ztcl::template 1.0
