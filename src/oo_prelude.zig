// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause

//! The part of TclOO that Tcl 9.1 writes in Tcl: the classes
//! `oo::abstract`, `oo::singleton`, and `oo::configurable`, with their
//! helpers. `oo.zig` runs the text at the first use of TclOO.

/// The helpers of TclOO in Tcl 9.1 that need no native support: `callback`,
/// `mymethod`, `classvariable`, `link`, `initialise`, and the metaclasses
/// `oo::singleton` and `oo::abstract` (TIP 478 and its follow-ups). The
/// text is a script that the first use of TclOO runs once. The procs follow
/// `library/tclOOScript.tcl` of Tcl 9.1.0 (tag `core-9-1-0`), which
/// `generic/tclOOScript.h` embeds, and the error texts of its singleton and
/// abstract metaclasses. Credit: docs/references/tcl.md.
///
/// `oo::configurable` and `oo::configuresupport` (TIP 558) follow the
/// manual page doc/configurable.n of Tcl 9.1.0 and the behavior of
/// tclsh 9.1: a mixin class with `configure`, and the word `property`
/// in two definition namespaces (TIP 524). The property lists are the
/// four native slots of `makeSlots`.
pub const script =
    \\namespace eval ::oo::Helpers {
    \\    proc callback {method args} {
    \\        list [uplevel 1 {namespace which my}] $method {*}$args
    \\    }
    \\    proc mymethod {method args} {
    \\        list [uplevel 1 {namespace which my}] $method {*}$args
    \\    }
    \\    proc classvariable {args} {
    \\        set ns [info object namespace [uplevel 1 {self class}]]
    \\        set vs {}
    \\        foreach v $args {
    \\            if {[string match *(*) $v]} {
    \\                return -code error -errorcode {TCL UPVAR LOCAL_ELEMENT} "bad variable name \"$v\": can't create a scalar variable that looks like an array element"
    \\            }
    \\            if {[string match *::* $v]} {
    \\                return -code error -errorcode {TCL UPVAR LOCAL_ELEMENT} "bad variable name \"$v\": can't create a local variable with a namespace separator in it"
    \\            }
    \\            lappend vs $v $v
    \\        }
    \\        uplevel 1 [list namespace upvar $ns {*}$vs]
    \\    }
    \\    proc LinkDrop {cmd old new op} {
    \\        catch {rename $cmd {}}
    \\    }
    \\    proc link {args} {
    \\        set my [uplevel 1 {namespace which my}]
    \\        set ns [uplevel 1 {namespace current}]
    \\        foreach link $args {
    \\            if {[llength $link] == 2} {
    \\                lassign $link cmd method
    \\            } elseif {[llength $link] == 1} {
    \\                set cmd [set method [lindex $link 0]]
    \\            } else {
    \\                return -code error -errorcode {TCL WRONGARGS} "bad link specification \"$link\""
    \\            }
    \\            if {![string match ::* $cmd]} {
    \\                set cmd [string trimright $ns :]::$cmd
    \\            }
    \\            interp alias {} $cmd {} $my $method
    \\            trace add command $my delete [list ::oo::Helpers::LinkDrop $cmd]
    \\        }
    \\        return
    \\    }
    \\}
    \\proc ::oo::define::initialise {body} {
    \\    set clsns [info object namespace [uplevel 1 self]]
    \\    tailcall apply [list {} $body $clsns]
    \\}
    \\proc ::oo::define::initialize {body} {
    \\    set clsns [info object namespace [uplevel 1 self]]
    \\    tailcall apply [list {} $body $clsns]
    \\}
    \\::oo::class create ::oo::abstract {
    \\    superclass ::oo::class
    \\    unexport create new createWithNamespace
    \\}
    \\::oo::class create ::oo::SingletonInstance {
    \\    method destroy {} {
    \\        return -code error -errorcode {TCL OO SINGLETON} "may not destroy a singleton object"
    \\    }
    \\    method <cloned> {original} {
    \\        return -code error -errorcode {TCL OO SINGLETON} "may not clone a singleton object"
    \\    }
    \\}
    \\::oo::class create ::oo::singleton {
    \\    superclass ::oo::class
    \\    variable object
    \\    unexport create createWithNamespace
    \\    method new args {
    \\        if {![info exists object] || ![info object isa object $object]} {
    \\            set object [next {*}$args]
    \\            ::oo::objdefine $object mixin ::oo::SingletonInstance {*}[info object mixins $object]
    \\        }
    \\        return $object
    \\    }
    \\}
    \\namespace eval ::oo::define {}
    \\namespace eval ::oo::objdefine {}
    \\namespace eval ::oo::configuresupport {
    \\    namespace eval configurableclass {
    \\        namespace path ::oo::define
    \\        namespace export property
    \\    }
    \\    namespace eval configurableobject {
    \\        namespace path ::oo::objdefine
    \\        namespace export property
    \\    }
    \\    # The words of `property`: each name and its options, then the
    \\    # methods and the slots of each property.
    \\    proc PropertyDef {definer readslot writeslot args} {
    \\        if {[llength $args] == 0} return
    \\        set i 0
    \\        set n [llength $args]
    \\        while {$i < $n} {
    \\            set prop [lindex $args $i]
    \\            incr i
    \\            if {[string match -* $prop]} {
    \\                return -code error -errorcode {TCL OO PROPERTY_FORMAT} "bad property name \"$prop\": must not begin with -"
    \\            }
    \\            if {$prop ne [list $prop] || $prop eq ""} {
    \\                return -code error -errorcode {TCL OO PROPERTY_FORMAT} "bad property name \"$prop\": must be a simple word"
    \\            }
    \\            if {[string first :: $prop] >= 0} {
    \\                return -code error -errorcode {TCL OO PROPERTY_FORMAT} "bad property name \"$prop\": must not contain namespace separators"
    \\            }
    \\            if {[string first ( $prop] >= 0 || [string first ) $prop] >= 0} {
    \\                return -code error -errorcode {TCL OO PROPERTY_FORMAT} "bad property name \"$prop\": must not contain parentheses"
    \\            }
    \\            set kind readwrite
    \\            set get {}
    \\            set set {}
    \\            set hasget 0
    \\            set hasset 0
    \\            while {$i < $n && [string match -* [lindex $args $i]]} {
    \\                set opt [tcl::prefix match -message option -error [list -level 0 -errorcode [list TCL LOOKUP INDEX option [lindex $args $i]]] {-get -kind -set} [lindex $args $i]]
    \\                if {$i + 1 >= $n} {
    \\                    return -code error -errorcode {TCL WRONGARGS} "missing [string map {-get body -set body -kind {kind value}} $opt] to go with $opt option"
    \\                }
    \\                set val [lindex $args [expr {$i + 1}]]
    \\                incr i 2
    \\                switch -- $opt {
    \\                    -get {set get $val; set hasget 1}
    \\                    -set {set set $val; set hasset 1}
    \\                    -kind {
    \\                        set kind [tcl::prefix match -message kind -error [list -level 0 -errorcode [list TCL LOOKUP INDEX kind $val]] {readable readwrite writable} $val]
    \\                    }
    \\                }
    \\            }
    \\            if {!$hasget} {
    \\                set get [string map [list @ [list $prop]] {
    \\                    my variable @
    \\                    if {![info exists @]} {
    \\                        return -code error -errorcode {TCL READ VARNAME} "can't read \"@\": no such variable"
    \\                    }
    \\                    ::set @
    \\                }]
    \\            }
    \\            if {!$hasset} {
    \\                set set [string map [list @ [list $prop]] {my variable @; ::set @ $value; return}]
    \\            }
    \\            set r [expr {$kind ne "writable"}]
    \\            set w [expr {$kind ne "readable"}]
    \\            if {$r || $hasget} {
    \\                uplevel 1 [list $definer <ReadProp-$prop> -unexport {} $get]
    \\            }
    \\            if {$w || $hasset} {
    \\                uplevel 1 [list $definer <WriteProp-$prop> -unexport value $set]
    \\            }
    \\            uplevel 1 [list $readslot -remove -$prop]
    \\            uplevel 1 [list $writeslot -remove -$prop]
    \\            if {$r} {uplevel 1 [list $readslot -append -$prop]}
    \\            if {$w} {uplevel 1 [list $writeslot -append -$prop]}
    \\        }
    \\        return
    \\    }
    \\    proc configurableclass::property args {
    \\        if {[catch {uplevel 1 [list ::oo::configuresupport::PropertyDef ::oo::define::method \
    \\            ::oo::configuresupport::readableproperties \
    \\            ::oo::configuresupport::writableproperties {*}$args]} msg opts]} {
    \\            return -code error -errorcode [dict get $opts -errorcode] $msg
    \\        }
    \\    }
    \\    proc configurableclass::properties args {
    \\        tailcall property {*}$args
    \\    }
    \\    proc configurableobject::property args {
    \\        if {[catch {uplevel 1 [list ::oo::configuresupport::PropertyDef ::oo::objdefine::method \
    \\            ::oo::configuresupport::objreadableproperties \
    \\            ::oo::configuresupport::objwritableproperties {*}$args]} msg opts]} {
    \\            return -code error -errorcode [dict get $opts -errorcode] $msg
    \\        }
    \\    }
    \\    proc configurableobject::properties args {
    \\        tailcall property {*}$args
    \\    }
    \\    # The result of a getter or a setter of property P, as configure
    \\    # of Tcl 9.1 gives it: a break or a continue is an error, and a
    \\    # return with -level 2 or more leaves configure too.
    \\    proc Result {what p code v o} {
    \\        switch -- $code {
    \\            0 {return $v}
    \\            3 {return -code error -errorcode {TCL OO PROPERTY_BREAK} "property $what for $p did a break"}
    \\            4 {return -code error -errorcode {TCL OO PROPERTY_CONTINUE} "property $what for $p did a continue"}
    \\            2 {
    \\                # The getter or the setter of Tcl 9.1 runs in C, so its
    \\                # levels skip configure: here they skip this proc and
    \\                # configure too.
    \\                dict incr o -level 2
    \\            }
    \\        }
    \\        return -options $o $v
    \\    }
    \\    ::oo::class create configurable {
    \\        private method Match {props others word what} {
    \\            if {![catch {tcl::prefix match -message property $props $word} p o]} {
    \\                return $p
    \\            }
    \\            if {![catch {tcl::prefix match $others $word} q]} {
    \\                return -code error -errorcode [list TCL LOOKUP INDEX property $word] "property \"$q\" is $what only"
    \\            }
    \\            return -code error -errorcode [dict get $o -errorcode] $p
    \\        }
    \\        method configure args {
    \\            set self [self]
    \\            set rd [info object properties $self -all -readable]
    \\            if {[llength $args] == 0} {
    \\                set out {}
    \\                foreach p $rd {
    \\                    set code [catch {::oo::configuresupport::Held 0 [list my <ReadProp$p>]} v o]
    \\                    dict set out $p [::oo::configuresupport::Result getter $p $code $v $o]
    \\                }
    \\                return $out
    \\            }
    \\            if {[llength $args] == 1} {
    \\                if {[catch {my Match $rd [info object properties $self -all -writable] [lindex $args 0] write} p o]} {
    \\                    return -code error -errorcode [dict get $o -errorcode] $p
    \\                }
    \\                set code [catch {::oo::configuresupport::Held 0 [list my <ReadProp$p>]} v o]
    \\                return [::oo::configuresupport::Result getter $p $code $v $o]
    \\            }
    \\            if {[llength $args] % 2} {
    \\                return -code error -errorcode {TCL WRONGARGS} "wrong # args: should be \"$self configure ?-option value ...?\""
    \\            }
    \\            set wr [info object properties $self -all -writable]
    \\            foreach {k v} $args {
    \\                if {[catch {my Match $wr $rd $k read} p o]} {
    \\                    return -code error -errorcode [dict get $o -errorcode] $p
    \\                }
    \\                set code [catch {::oo::configuresupport::Held 0 [list my <WriteProp$p> $v]} r o]
    \\                ::oo::configuresupport::Result setter $p $code $r $o
    \\            }
    \\            return
    \\        }
    \\        definitionnamespace -class ::oo::configuresupport::configurableclass
    \\        definitionnamespace -instance ::oo::configuresupport::configurableobject
    \\    }
    \\}
    \\::oo::class create ::oo::configurable {
    \\    superclass ::oo::class
    \\    constructor {{definitionScript ""}} {
    \\        ::oo::define [self] {mixin -append ::oo::configuresupport::configurable}
    \\        next $definitionScript
    \\    }
    \\    definitionnamespace -class ::oo::configuresupport::configurableclass
    \\}
;
