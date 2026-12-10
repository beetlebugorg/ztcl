# The module ztcl::wasm::host: import families of ztcl features for
# WebAssembly modules.
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# A family is a set of imports with one wasm module name, such as `vm`.
# `ztcl::wasm::host instantiate` gives a module the families of its
# option -grant, and no other. Each family checks the capability of its
# feature at the grant (its proc `gate`), so a grant never gives a module
# more than the host has. The imports of a family are Tcl procs, so each
# call uses compute units, and the compute limit stops a module in an
# import as in its own code.
#
# The common rules of each family (docs/modules/wasm-host.md):
#
#   - Each function gives an i32. A value of 0 or more is a result. A
#     negative value is an error code of the table `codes` below, and the
#     function `last_error` of the family gives the text of the error.
#   - A handle is a positive i32 from the host, for one instance. A handle
#     is never used again in that instance.
#   - Data is a byte range of the linear memory of the module: a pointer
#     and a length. Each call checks the range against the size of the
#     memory at the time of the call. A pointer and a length are unsigned.
#   - A result of bytes goes to a buffer of the module: a pointer and a
#     capacity. The host writes at most the capacity and gives the full
#     length, so the module can call again with a larger buffer.
#   - A list of words is a byte range. For each word: its byte length as
#     a 32-bit little-endian number, then its UTF-8 bytes.
#
# The state of an instance is a context: the instance handle, the grant
# of each family, and the text of the last error of each family. The
# context exists before the instance, so a start function that calls an
# import gets the error `memory`: the instance has no handle yet.

package require ztcl::wasm

namespace eval ::ztcl::wasm::host {
    # The error codes of each family: the name and the number.
    variable codes {
        failed -1 handle -2 memory -3 too-large -4 timeout -5
        unavailable -6 limit -7 denied -8 args -9 state -10
    }
    # The families of this build, in order: the name and the namespace.
    variable families {}
    # The next context number.
    variable next 0
    # ctx -> the instance handle, or "" before the instantiation.
    variable inst
    array set inst {}
    # instance handle -> ctx.
    variable ctxOf
    array set ctxOf {}
    # ctx,family -> the grant of the family (a dict from its gate).
    variable grant
    array set grant {}
    # ctx,family -> the text of the last error.
    variable lastError
    array set lastError {}
}

# Adds a family. The namespace ns has the procs `gate opts` (gives the
# grant, or an error for a host that cannot grant it), `release ctx`,
# and one proc for each name of `imports`.
proc ::ztcl::wasm::host::Family {name ns imports} {
    variable families
    dict set families $name [list $ns $imports]
}

# Raises the error code `code` of the table with the text msg.
proc ::ztcl::wasm::host::Fail {code msg} {
    return -code error -errorcode [list ZTCL WASMHOST $code] $msg
}

# Runs one import: the proc NAME of the family with the arguments of the
# module. A Tcl error becomes the error code and the text of
# `last_error`. A family maps the error codes of its feature with its
# proc `code` (an errorcode to a name of the table). The compute limit
# and the memory limit are not Tcl errors that `catch` sees, so they end
# the call of the module.
proc ::ztcl::wasm::host::Call {ctx family name args} {
    variable codes; variable families; variable lastError
    set ns [lindex [dict get $families $family] 0]
    if {[catch {${ns}::$name $ctx {*}$args} r opts]} {
        set ec [dict get $opts -errorcode]
        if {[lindex $ec 0] eq "ZTCL" && [lindex $ec 1] eq "WASMHOST"} {
            set code [lindex $ec 2]
        } else {
            set code [${ns}::code $ec]
        }
        set lastError($ctx,$family) $r
        return [dict get $codes $code]
    }
    return $r
}

# The import `last_error(buf, cap)` of each family.
proc ::ztcl::wasm::host::LastError {ctx family ptr cap} {
    variable lastError
    set text ""
    if {[info exists lastError($ctx,$family)]} { set text $lastError($ctx,$family) }
    if {[catch {PutText $ctx $ptr $cap $text} r opts]} {
        variable codes
        set ec [dict get $opts -errorcode]
        if {[lindex $ec 1] eq "WASMHOST"} { return [dict get $codes [lindex $ec 2]] }
        return [dict get $codes failed]
    }
    return $r
}

# The instance of a context.
proc ::ztcl::wasm::host::Inst {ctx} {
    variable inst
    if {![info exists inst($ctx)] || $inst($ctx) eq ""} {
        Fail memory "the instance has no handle yet: a start function cannot use the memory"
    }
    return $inst($ctx)
}

# An i32 of the module as an unsigned number.
proc ::ztcl::wasm::host::U32 {v} {
    return [expr {$v & 0xffffffff}]
}

# Checks the range ptr, len against the memory of the module and the
# limit max. Gives the unsigned pointer.
proc ::ztcl::wasm::host::Range {ctx ptr len max} {
    set w [Inst $ctx]
    set ptr [U32 $ptr]
    set len [U32 $len]
    if {$len > $max} { Fail too-large "the length $len is more than the limit of $max bytes" }
    if {[catch {ztcl::wasm memory $w size} pages]} { Fail memory $pages }
    set size [expr {$pages * 65536}]
    if {$ptr + $len > $size} { Fail memory "the range $ptr to [expr {$ptr + $len}] is outside the memory of $size bytes" }
    return $ptr
}

# The len bytes at ptr, as a byte string.
proc ::ztcl::wasm::host::Bytes {ctx ptr len max} {
    set ptr [Range $ctx $ptr $len $max]
    set len [U32 $len]
    if {$len == 0} { return "" }
    return [ztcl::wasm memory [Inst $ctx] read $ptr $len]
}

# The UTF-8 text of the len bytes at ptr.
proc ::ztcl::wasm::host::Text {ctx ptr len max} {
    set ptr [Range $ctx $ptr $len $max]
    set len [U32 $len]
    if {$len == 0} { return "" }
    return [ztcl::wasm memory [Inst $ctx] string $ptr $len]
}

# The list of words at ptr (see the rules above).
proc ::ztcl::wasm::host::Words {ctx ptr len max} {
    set ptr [Range $ctx $ptr $len $max]
    set len [U32 $len]
    set buf [Bytes $ctx $ptr $len $max]
    set w [Inst $ctx]
    set words {}
    set at 0
    while {$at < $len} {
        if {$at + 4 > $len} { Fail args "the list of words ends in the length of a word" }
        binary scan $buf @${at}iu n
        incr at 4
        if {$n > $len - $at} { Fail args "a word of $n bytes is longer than the rest of the list" }
        if {$n == 0} {
            lappend words ""
        } else {
            lappend words [ztcl::wasm memory $w string [expr {$ptr + $at}] $n]
        }
        incr at $n
    }
    return $words
}

# Writes at most cap bytes of the byte string data at ptr. Gives the
# full length of data.
proc ::ztcl::wasm::host::PutBytes {ctx ptr cap data} {
    set n [string length $data]
    set cap [U32 $cap]
    set part [expr {min($n, $cap)}]
    set ptr [Range $ctx $ptr $part $part]
    if {$part > 0} {
        ztcl::wasm memory [Inst $ctx] write $ptr [string range $data 0 [expr {$part - 1}]]
    }
    return $n
}

# The UTF-8 bytes of text, as a byte string.
proc ::ztcl::wasm::host::Utf8 {text} {
    set out ""
    foreach c [split $text ""] {
        set u [scan $c %c]
        if {$u < 0x80} {
            append out $c
        } elseif {$u < 0x800} {
            append out [binary format cc [expr {0xc0 | ($u >> 6)}] [expr {0x80 | ($u & 0x3f)}]]
        } elseif {$u < 0x10000} {
            append out [binary format ccc [expr {0xe0 | ($u >> 12)}] [expr {0x80 | (($u >> 6) & 0x3f)}] [expr {0x80 | ($u & 0x3f)}]]
        } else {
            append out [binary format cccc [expr {0xf0 | ($u >> 18)}] [expr {0x80 | (($u >> 12) & 0x3f)}] [expr {0x80 | (($u >> 6) & 0x3f)}] [expr {0x80 | ($u & 0x3f)}]]
        }
    }
    return $out
}

# Writes the UTF-8 bytes of text as PutBytes does. A cut can end in the
# middle of a character.
proc ::ztcl::wasm::host::PutText {ctx ptr cap text} {
    return [PutBytes $ctx $ptr $cap [Utf8 $text]]
}

# The grant of a family for the context.
proc ::ztcl::wasm::host::Grant {ctx family} {
    variable grant
    return $grant($ctx,$family)
}

# Frees a context: the release of each family, then its state.
proc ::ztcl::wasm::host::Release {ctx} {
    variable families; variable grant; variable lastError; variable inst; variable ctxOf
    dict for {family spec} $families {
        if {[info exists grant($ctx,$family)]} {
            catch {[lindex $spec 0]::release $ctx}
            unset grant($ctx,$family)
        }
        unset -nocomplain lastError($ctx,$family)
    }
    if {[info exists inst($ctx)]} {
        unset -nocomplain ctxOf($inst($ctx))
        unset inst($ctx)
    }
}

proc ::ztcl::wasm::host::instantiate {args} {
    variable families; variable next; variable inst; variable ctxOf; variable grant
    set use {wrong # args: should be "ztcl::wasm::host instantiate module ?-grant dict? ?option value ...?"}
    if {[llength $args] < 1 || [llength $args] % 2 != 1} {
        return -code error -errorcode {TCL WRONGARGS} $use
    }
    set rest [lassign $args module]
    set grants {}
    set imports {}
    set pass {}
    foreach {k v} $rest {
        switch -- $k {
            -grant { set grants $v }
            -imports { set imports $v }
            default { lappend pass $k $v }
        }
    }
    set ctx [incr next]
    set inst($ctx) ""
    if {[catch {
        dict for {family opts} $grants {
            if {![dict exists $families $family]} {
                return -code error -errorcode [list ZTCL WASM GRANT $family] "no import family \"$family\": must be [join [dict keys $families] {, }]"
            }
            if {[dict exists $imports $family]} {
                return -code error -errorcode [list ZTCL WASM GRANT $family] "the module name \"$family\" is in -imports and in -grant"
            }
            lassign [dict get $families $family] ns names
            set grant($ctx,$family) [${ns}::gate $opts]
            set map [dict create last_error [list ::ztcl::wasm::host::LastError $ctx $family]]
            foreach name $names {
                dict set map $name [list ::ztcl::wasm::host::Call $ctx $family $name]
            }
            dict set imports $family $map
        }
        set w [ztcl::wasm instantiate $module -imports $imports {*}$pass]
    } r opts]} {
        Release $ctx
        return -options $opts $r
    }
    set inst($ctx) $w
    set ctxOf($w) $ctx
    return $w
}

proc ::ztcl::wasm::host::delete {args} {
    variable ctxOf
    foreach w $args {
        if {[info exists ctxOf($w)]} { Release $ctxOf($w) }
        ztcl::wasm delete $w
    }
    return
}

proc ::ztcl::wasm::host::families {args} {
    variable families
    if {[llength $args]} {
        return -code error -errorcode {TCL WRONGARGS} {wrong # args: should be "ztcl::wasm::host families"}
    }
    return [dict keys $families]
}

proc ::ztcl::wasm::host {args} {
    if {[llength $args] < 1} {
        return -code error -errorcode {TCL WRONGARGS} {wrong # args: should be "ztcl::wasm::host delete|families|instantiate ?arg ...?"}
    }
    set sub [lindex $args 0]
    if {$sub ni {delete families instantiate}} {
        return -code error -errorcode {TCL LOOKUP INDEX subcommand} "unknown subcommand \"$sub\": must be delete, families, or instantiate"
    }
    tailcall ::ztcl::wasm::host::$sub {*}[lrange $args 1 end]
}
