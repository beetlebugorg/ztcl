# The csv task with the package csv of tcllib: csv::split reads each
# line. On ztcl the name csv is ztcl::csv, which finds the field ends
# with vectors (#1593); tclsh needs tcllib from --tcl-deps.
package require csv
# The work is in a proc: Tcl compiles the variables of a proc to slots.
proc main {argv} {
    set f [open [file join [lindex $argv 0] sales.csv]]
    gets $f
    set totalQty 0
    set totalRev 0.0
    while {[gets $f line] >= 0} {
        lassign [csv::split $line] date region product qty price
        set rev [expr {$qty * $price}]
        set key $region|$product
        if {![info exists sumQty($key)]} {
            set sumQty($key) 0
            set sumRev($key) 0.0
        }
        incr sumQty($key) $qty
        set sumRev($key) [expr {$sumRev($key) + $rev}]
        incr totalQty $qty
        set totalRev [expr {$totalRev + $rev}]
    }
    close $f
    foreach key [lsort [array names sumQty]] {
        puts [format "%s|%d|%.2f" $key $sumQty($key) $sumRev($key)]
    }
    puts [format "TOTAL|%d|%.2f" $totalQty $totalRev]
}
main $argv
