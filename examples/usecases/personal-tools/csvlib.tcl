# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#! The parts of the CSV report that the command line tool and the window
#! share. csv::parse reads RFC 4180 text: fields with quotes can hold
#! commas, newlines, and doubled quotes. report::build sums the amounts of
#! the rows by category and by month, from the columns date (YYYY-MM-DD),
#! category, and amount.

namespace eval csv {}
namespace eval report {}

# Gives a list of rows, each a list of fields. The parser goes through the
# text one character at a time with two states: in quotes and out of them.
proc csv::parse {text} {
    set rows {}
    set row {}
    set field ""
    set inq 0
    set n [string length $text]
    for {set i 0} {$i < $n} {incr i} {
        set c [string index $text $i]
        if {$inq} {
            if {$c eq "\""} {
                if {[string index $text $i+1] eq "\""} {
                    append field "\""
                    incr i
                } else {
                    set inq 0
                }
            } else {
                append field $c
            }
            continue
        }
        switch -- $c {
            "\"" { set inq 1 }
            ","  { lappend row $field; set field "" }
            "\r" {}
            "\n" {
                lappend row $field
                lappend rows $row
                set row {}
                set field ""
            }
            default { append field $c }
        }
    }
    if {$field ne "" || [llength $row]} {
        lappend row $field
        lappend rows $row
    }
    return $rows
}

# Gives a dict: rows, skipped, total, by_category (a dict of sums),
# by_month (a dict of sums), and months (a dict month -> category -> sum).
# An amount is a decimal number; a row with a bad date or amount counts
# in skipped.
proc report::build {rows} {
    set head [lindex $rows 0]
    foreach col {date category amount} {
        set idx($col) [lsearch -exact [string tolower $head] $col]
        if {$idx($col) < 0} { error "the CSV has no column \"$col\"" }
    }
    set n 0
    set skipped 0
    set total 0
    set bycat {}
    set bymonth {}
    foreach r [lrange $rows 1 end] {
        if {[llength $r] < [llength $head]} { incr skipped; continue }
        set date [lindex $r $idx(date)]
        set amt [string map {, ""} [lindex $r $idx(amount)]]
        if {![regexp {^(\d{4}-\d{2})-\d{2}$} $date -> month] || ![string is double -strict $amt]} {
            incr skipped
            continue
        }
        set cat [lindex $r $idx(category)]
        if {$cat eq ""} { set cat uncategorized }
        # Cents as integers, so the sums are exact.
        set cents [expr {round($amt * 100)}]
        dict incr bycat $cat $cents
        dict incr bymonth $month $cents
        incr total $cents
        incr n
    }
    set fmt {apply {{d} {set o {}; dict for {k v} $d {dict set o $k [format %.2f [expr {$v / 100.0}]]}; set o}}}
    return [dict create rows $n skipped $skipped total [format %.2f [expr {$total / 100.0}]] \
        by_category [{*}$fmt [lsort -stride 2 -index 1 -integer $bycat]] \
        by_month [{*}$fmt [lsort -stride 2 $bymonth]]]
}

# Gives the report as aligned text.
proc report::text {r} {
    set out [list [format "%d rows, %d skipped, total %s" [dict get $r rows] [dict get $r skipped] [dict get $r total]] ""]
    lappend out "By category:"
    dict for {k v} [dict get $r by_category] { lappend out [format "  %-16s %12s" $k $v] }
    lappend out "" "By month:"
    dict for {k v} [dict get $r by_month] { lappend out [format "  %-16s %12s" $k $v] }
    return [join $out \n]
}
