# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Reads the published API models of one service and writes the table of
# that service in the format ztcl-cloud-table 1 (docs/dev/cloud-table.md).
#
#     zig-out/bin/ztcl --allow file,channels --tclsh tools/gen/cloud-models.tcl FOLDER SERVICE > OUT.tbl
#
# FOLDER has service-2.json and, when the service has them,
# paginators-1.json and waiters-2.json, as botocore publishes them. SERVICE
# is the short name of the service in ztcl, such as ec2. The tool writes
# the table to standard output and each warning to standard error.
#
# The table is UTF-8 text with one record on each line. The fields of a
# record are separated by one space. A value escapes %, space, tab,
# newline, and = as %25, %20, %09, %0A, and %3D. The first records are
#
#     ztcl-cloud-table 1
#     provider aws
#     service NAME protocol=P version=V prefix=E sign=v4 signname=S target=T json=J xmlns=X
#
# Then comes one "op NAME METHOD URI in=SHAPE out=SHAPE wrap=W" for each
# operation, with " root=R" when the input has a locationName, sorted by
# name. Then comes one "shape" record for each shape that an operation
# reaches, sorted by name, each with its member records in the order of the
# model. Then comes one "page" record for each paginator that the table
# can use, sorted by operation, and one "wait" record for each waiter that
# the table can use, sorted by name, each with its acceptor records. A
# paginator with a list token or result, or with no operation, and a waiter
# with a path argument outside the path form are left out with a warning.
# The documentation text of the model is never written.
#
# The model is read as a typed JSON tree (ztcl::json parse -typed): an
# object is {object {KEY TREE ...}}, an array {array {TREE ...}}, a string
# {string S}, a number {number TEXT}, and a boolean {bool true}.

package require ztcl::json

set PATH_ARG {^[A-Za-z0-9_]+(\[\])?(\.[A-Za-z0-9_]+(\[\])?)*$}

proc esc {value} {
    string map {% %25 { } %20 \t %09 \n %0A = %3D} $value
}

proc warn {message} {
    puts stderr "cloud-models: $message"
}

proc fail {path message} {
    puts stderr "cloud-models: $path: $message"
    exit 1
}

# The typed tree of a JSON file. An optional file that is absent gives "".
proc load {path required} {
    if {!$required && ![file exists $path]} {return ""}
    if {[catch {
        set f [open $path r]
        fconfigure $f -encoding utf-8
        set text [read $f]
        close $f
    } err]} {
        fail $path [expr {[file exists $path] ? $err : "No such file or directory"}]
    }
    if {[catch {ztcl::json parse -typed $text} tree]} {
        fail $path "not JSON: $tree"
    }
    return $tree
}

proc isobj {t} {expr {[lindex $t 0] eq "object"}}
proc isarr {t} {expr {[lindex $t 0] eq "array"}}

# The member KEY of the object tree T, or the tree of the empty object.
proc jmember {t key} {
    if {[isobj $t] && [dict exists [lindex $t 1] $key]} {return [dict get [lindex $t 1] $key]}
    return {}
}
proc jhas {t key} {expr {[isobj $t] && [dict exists [lindex $t 1] $key]}}
proc jkeys {t} {expr {[isobj $t] ? [dict keys [lindex $t 1]] : {}}}

# The text of a scalar tree, as Python `str` gives it: a bool is
# True or False there, but the table has the lower-case forms of JSON.
proc jtext {t {default -}} {
    switch -- [lindex $t 0] {
        string - number - bool {return [lindex $t 1]}
        default {return $default}
    }
}

# A member that is a string, or the default when it is absent.
proc jstr {t key {default -}} {
    if {![jhas $t $key]} {return $default}
    return [jtext [jmember $t $key] $default]
}

proc truthy {t} {
    switch -- [lindex $t 0] {
        bool {return [expr {[lindex $t 1] eq "true"}]}
        string {return [expr {[lindex $t 1] ne ""}]}
        number {return [expr {[lindex $t 1] != 0}]}
        array - object {return [expr {[llength [lindex $t 1]] > 0}]}
        default {return 0}
    }
}

proc cap_first {text} {
    string toupper [string index $text 0]
}

proc number_text {t} {
    switch -- [lindex $t 0] {
        bool {return [lindex $t 1]}
        number {
            set v [lindex $t 1]
            if {[string is integer -strict $v]} {return [expr {$v}]}
            if {[string is double -strict $v]} {
                set d [expr {double($v)}]
                if {$d == floor($d) && abs($d) < 1e18} {return [expr {int($d)}]}
                return $d
            }
            return $v
        }
        string {return [lindex $t 1]}
        default {return -}
    }
}

proc member_record {name member required protocol} {
    set shape [jstr $member shape -]
    if {$protocol eq "ec2"} {
        if {[jhas $member queryName]} {
            set in_name [jstr $member queryName]
        } elseif {[jhas $member locationName]} {
            set ln [jstr $member locationName]
            set in_name "[cap_first $ln][string range $ln 1 end]"
        } else {
            set in_name $name
        }
    } else {
        set in_name [expr {[jhas $member locationName] ? [jstr $member locationName] : $name}]
    }
    set out_name [expr {[jhas $member locationName] ? [jstr $member locationName] : $name}]
    set parts [list m [esc $name] [esc $shape]]
    if {$in_name ne $name} {lappend parts in=[esc $in_name]}
    if {$out_name ne $name} {lappend parts out=[esc $out_name]}
    if {[jhas $member location]} {lappend parts loc=[esc [jstr $member location]]}
    if {$name in $required} {lappend parts req}
    if {[truthy [jmember $member flattened]]} {lappend parts flat}
    if {[truthy [jmember $member xmlAttribute]]} {lappend parts attr}
    return [join $parts " "]
}

# The records of one shape: its own line, then its member lines.
proc shape_records {name shape protocol} {
    set kind [jstr $shape type -]
    if {$kind eq "structure"} {
        set line "shape [esc $name] structure"
        if {[jhas $shape payload]} {append line " payload=[esc [jstr $shape payload]]"}
        set lines [list $line]
        set required {}
        if {[jhas $shape required]} {
            foreach r [lindex [jmember $shape required] 1] {lappend required [jtext $r]}
        }
        set members [jmember $shape members]
        # A deprecated member can have the wire name of the member that
        # replaced it. The table keeps the new one.
        set names {}
        foreach mn [jkeys $members] {
            set m [jmember $members $mn]
            if {![truthy [jmember $m deprecated]]} {dict set names [jstr $m location body],[jstr $m locationName $mn] 1}
        }
        foreach mn [jkeys $members] {
            set m [jmember $members $mn]
            if {[truthy [jmember $m deprecated]] && [dict exists $names [jstr $m location body],[jstr $m locationName $mn]]} {
                warn "skip the member $name.$mn: another member has its name"
                continue
            }
            lappend lines [member_record $mn $m $required $protocol]
        }
        return $lines
    }
    if {$kind eq "list"} {
        set member [jmember $shape member]
        set line "shape [esc $name] list [esc [jstr $member shape -]]"
        if {[jhas $member locationName]} {append line " m=[esc [jstr $member locationName]]"}
        # botocore puts `flattened` on the list, and the fixture on its member.
        if {[truthy [jmember $shape flattened]] || [truthy [jmember $member flattened]]} {append line " flat"}
        return [list $line]
    }
    if {$kind eq "map"} {
        set key [jmember $shape key]
        set value [jmember $shape value]
        set line "shape [esc $name] map [esc [jstr $key shape -]] [esc [jstr $value shape -]]"
        if {[jhas $key locationName]} {append line " k=[esc [jstr $key locationName]]"}
        if {[jhas $value locationName]} {append line " v=[esc [jstr $value locationName]]"}
        if {[truthy [jmember $shape flattened]]} {append line " flat"}
        return [list $line]
    }
    set line "shape [esc $name] [esc $kind]"
    if {[jhas $shape timestampFormat]} {append line " ts=[esc [jstr $shape timestampFormat]]"}
    return [list $line]
}

# How a request of an operation is signed: v4, none, or "" for a form that
# the client does not have.
proc signing {operation} {
    if {[jhas $operation auth]} {
        set names {}
        foreach t [lindex [jmember $operation auth] 1] {lappend names [jtext $t]}
        if {"aws.auth#sigv4" in $names} {return v4}
        return [expr {"smithy.api#noAuth" in $names ? "none" : ""}]
    }
    switch -- [jstr $operation authtype v4] {
        v4 - v4-unsigned-body {return v4}
        none {return none}
        default {return ""}
    }
}

# The names of the shapes that SHAPE reaches, in a dict.
proc reach {shapes name} {
    global reached
    if {[dict exists $reached $name] || ![jhas $shapes $name]} return
    dict set reached $name 1
    set shape [jmember $shapes $name]
    switch -- [jstr $shape type {}] {
        structure {
            set members [jmember $shape members]
            foreach mn [jkeys $members] {
                set m [jmember $members $mn]
                if {[jhas $m shape]} {reach $shapes [jstr $m shape]}
            }
        }
        list {
            set m [jmember $shape member]
            if {[jhas $m shape]} {reach $shapes [jstr $m shape]}
        }
        map {
            foreach part {key value} {
                set m [jmember $shape $part]
                if {[jhas $m shape]} {reach $shapes [jstr $m shape]}
            }
        }
    }
}

if {[llength $argv] != 2} {
    puts stderr "usage: cloud-models.tcl FOLDER SERVICE"
    exit 2
}
lassign $argv folder service
set service_path [file join $folder service-2.json]
set model [load $service_path 1]
set metadata [jmember $model metadata]
set protocol [jstr $metadata protocol ""]
if {$protocol eq ""} {fail $service_path "no metadata.protocol"}

set operations [jmember $model operations]
set shapes [jmember $model shapes]
set endpoint [jstr $metadata endpointPrefix -]
set signname [expr {[jhas $metadata signingName] ? [jstr $metadata signingName] : $endpoint}]

# The XML namespace of the service. The model of S3 has it only on the
# elements at the root of a body: the input of an operation, or a member.
# A namespace with a prefix is that of an attribute.
proc xmlns {metadata operations shapes} {
    if {[jhas $metadata xmlNamespace]} {return [jstr $metadata xmlNamespace]}
    set places {}
    foreach name [jkeys $operations] {lappend places [jmember [jmember $operations $name] input]}
    foreach name [jkeys $shapes] {
        set members [jmember [jmember $shapes $name] members]
        foreach m [jkeys $members] {lappend places [jmember $members $m]}
    }
    set found {}
    foreach place $places {
        set ns [jmember $place xmlNamespace]
        if {[jhas $ns uri] && ![jhas $ns prefix]} {dict set found [jstr $ns uri] 1}
    }
    return [expr {[dict size $found] == 1 ? [lindex $found 0] : "-"}]
}

set lines [list "ztcl-cloud-table 1" "provider aws" \
    "service [esc $service] protocol=[esc $protocol] version=[esc [jstr $metadata apiVersion -]] prefix=[esc $endpoint] sign=v4 signname=[esc $signname] target=[esc [jstr $metadata targetPrefix -]] json=[esc [jstr $metadata jsonVersion -]] xmlns=[esc [xmlns $metadata $operations $shapes]]"]

# An operation whose host starts with a value of the request, or with
# another prefix, does not go to the host of the service.
set opnames {}
foreach name [lsort -ascii [jkeys $operations]] {
    set operation [jmember $operations $name]
    if {[jhas [jmember $operation endpoint] hostPrefix]} {
        warn "skip the operation $name: it has a host prefix"
    } elseif {[signing $operation] eq ""} {
        warn "skip the operation $name: its signature is not v4"
    } else {
        lappend opnames $name
    }
}
foreach name $opnames {
    set operation [jmember $operations $name]
    set http [jmember $operation http]
    set inputs [jmember $operation input]
    set outputs [jmember $operation output]
    set line "op [esc $name] [esc [jstr $http method -]] [esc [jstr $http requestUri -]] in=[esc [jstr $inputs shape -]] out=[esc [jstr $outputs shape -]] wrap=[esc [jstr $outputs resultWrapper -]]"
    if {[jhas $inputs locationName]} {append line " root=[esc [jstr $inputs locationName]]"}
    if {[signing $operation] eq "none"} {append line " auth=none"}
    lappend lines $line
}

set reached {}
foreach name $opnames {
    set operation [jmember $operations $name]
    foreach part {input output} {
        set s [jstr [jmember $operation $part] shape ""]
        if {$s ne ""} {reach $shapes $s}
    }
}
foreach name [lsort -ascii [dict keys $reached]] {
    lappend lines {*}[shape_records $name [jmember $shapes $name] $protocol]
}

set paginators_model [load [file join $folder paginators-1.json] 0]
set pagination [jmember $paginators_model pagination]
foreach name [lsort -ascii [jkeys $pagination]] {
    set paginator [jmember $pagination $name]
    set tok_in [jmember $paginator input_token]
    set tok_out [jmember $paginator output_token]
    set result [jmember $paginator result_key]
    set results {}
    foreach t [expr {[isarr $result] ? [lindex $result 1] : [list $result]}] {lappend results [jtext $t]}
    set simple 1
    foreach member [list [jtext $tok_in] [jtext $tok_out] {*}$results] {
        if {![regexp {^[A-Za-z0-9_]+$} $member]} {set simple 0}
    }
    if {$name ni $opnames || !$simple} {
        warn "skip the pages of $name"
        continue
    }
    lappend lines "page [esc $name] in=[esc [jstr $paginator input_token -]] out=[esc [jstr $paginator output_token -]] limit=[esc [jstr $paginator limit_key -]] result=[join $results ,]"
}

set waiters_model [load [file join $folder waiters-2.json] 0]
set waiters [jmember $waiters_model waiters]
foreach name [lsort -ascii [jkeys $waiters]] {
    set waiter [jmember $waiters $name]
    set acceptors {}
    if {[jhas $waiter acceptors]} {set acceptors [lindex [jmember $waiter acceptors] 1]}
    set bad 0
    foreach acceptor $acceptors {
        if {[jstr $acceptor matcher ""] in {path pathAll pathAny}} {
            if {![regexp $PATH_ARG [jstr $acceptor argument ""]]} {set bad 1; break}
        }
    }
    if {$bad || [jstr $waiter operation -] ni $opnames} {
        warn "skip the waiter $name"
        continue
    }
    lappend lines "wait [esc $name] op=[esc [jstr $waiter operation -]] delay=[expr {[jhas $waiter delay] ? [number_text [jmember $waiter delay]] : {-}}] max=[expr {[jhas $waiter maxAttempts] ? [number_text [jmember $waiter maxAttempts]] : {-}}]"
    foreach acceptor $acceptors {
        set matcher [jstr $acceptor matcher -]
        if {$matcher in {status error}} {
            set argument -
        } else {
            set argument [jstr $acceptor argument -]
        }
        set expected [expr {[jhas $acceptor expected] ? [number_text [jmember $acceptor expected]] : {-}}]
        lappend lines "a [esc [jstr $acceptor state -]] [esc $matcher] [esc $argument] [esc $expected]"
    }
}

fconfigure stdout -encoding utf-8 -translation lf
puts -nonewline stdout "[join $lines \n]\n"
