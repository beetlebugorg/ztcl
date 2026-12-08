# The full scan of a table through the sqlite3 command of ztcl, for the
# compare with the page reader of src/search/sqlite_pages.zig. It reads
# one column of each row with db eval and a script, and prints the rows,
# the bytes, and the time of the wall clock.
#
#   ztcl --allow sqlite,file,clock --tclsh bench/search/sqlite-scan.tcl DB SQL
#
# SPDX-License-Identifier: BSD-2-Clause

lassign $argv path sql
sqlite3 db $path -readonly 1
set rows 0
set bytes 0
set t0 [clock microseconds]
db eval $sql row {
    incr rows
    incr bytes [string length $row(body)]
}
set dt [expr {([clock microseconds] - $t0) / 1e6}]
puts [format "tcl-scan\trows=%d\tchars=%d\tsec=%.2f\tMB/s=%.1f\tkrows/s=%.1f" \
    $rows $bytes $dt [expr {$bytes / $dt / 1e6}] [expr {$rows / $dt / 1e3}]]
db close
