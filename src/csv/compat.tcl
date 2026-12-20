# The tcllib names of the package csv on ztcl::csv (ztcl#1593). Written
# from the manual page of tcllib csv; no tcllib code.
#
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

package require ztcl::csv
namespace eval ::csv {}

# csv::split ?-alternate? line ?sepChar? ?delChar?: the fields of one line.
proc ::csv::split {args} {
    if {[lindex $args 0] eq "-alternate"} {set args [lrange $args 1 end]}
    if {[llength $args] < 1 || [llength $args] > 3} {
        return -code error {wrong # args: should be "csv::split ?-alternate? line ?sepChar? ?delChar?"}
    }
    lassign $args line sep del
    if {$sep eq ""} {set sep ,}
    if {$del eq ""} {set del \"}
    set line [string trimright $line \n]
    if {$line eq ""} {return {}}
    return [lindex [::ztcl::csv read -sep $sep -quote $del $line] 0]
}

# csv::join values ?sepChar? ?delChar? ?delMode?: one line, no line end.
proc ::csv::join {values {sep ,} {del \"} {mode auto}} {
    if {$mode eq "always"} {
        set out {}
        foreach v $values {lappend out $del[string map [list $del $del$del] $v]$del}
        return [::join $out $sep]
    }
    return [string range [::ztcl::csv write -sep $sep -quote $del [list $values]] 0 end-1]
}

# csv::joinlist values ?sepChar? ?delChar? ?delMode?: one line for each
# list of values, each with a line end.
proc ::csv::joinlist {values {sep ,} {del \"} {mode auto}} {
    set out ""
    foreach v $values {append out [join $v $sep $del $mode] \n}
    return $out
}

# csv::iscomplete data: whether data ends outside a quoted field.
proc ::csv::iscomplete {data} {
    expr {[regexp -all \" $data] % 2 == 0}
}

package provide csv 0.8.1
