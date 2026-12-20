# Module `ztcl::csv`

`ztcl::csv` reads and writes CSV text (RFC 4180). A first pass finds the ends of the fields 64 bytes at a time with vectors: one bit mask for the quotes, the separators, and the line feeds of each block, and a prefix XOR of the quotes marks the bytes inside quoted fields. A second pass cuts the fields at those places. The module needs no capability.

<!-- run -->
```tcl
package require ztcl::csv
set rows [ztcl::csv read "name,tags\nztcl,\"tcl,zig\"\n"]
puts [lindex $rows 1 1]            ;# tcl,zig
foreach row [ztcl::csv read -header 1 "k,v\na,1\nb,2\n"] {
    puts [dict get $row v]         ;# 1, then 2
}
puts -nonewline [ztcl::csv write {{a b} {{x,y} {say "hi"}}}]
```

## Commands

[//]: # (commands ztcl::csv)
[//]: # (end commands)

`ztcl::csv read ?-sep C? ?-quote C? ?-header BOOL? TEXT` gives a list of rows, each a list of fields:

- A field that starts with the quote loses its quotes, and each doubled quote in it becomes one quote. A quoted field can hold the separator and line ends.
- A line ends with a line feed, or with a carriage return and a line feed. The last line needs no line end.
- A separator at the end of a line gives one more empty field. An empty line is a row with one empty field.
- A quote in a field that does not start with one, text after the closing quote, and a quoted field with no closing quote are errors with the code `ZT CSV QUOTE`, the row, and the column.
- With `-header 1`, the first row gives the keys, and each other row is a dict. A short row gets empty values; a long row gets the keys `N` of the extra columns, from 1.

`ztcl::csv write ?-sep C? ?-quote C? ROWS` gives CSV text with a line feed after each row. It quotes only a field with the separator, the quote, a carriage return, or a line feed.

`ztcl::csv gets ?-sep C? ?-quote C? CHAN VARNAME` reads lines of a channel until the quotes close, puts the fields of the row in VARNAME, and gives their count, or -1 at the end of the channel, as `gets` does. It reads a large file a row at a time.

`-sep` is `,` and `-quote` is `"` by default. Each is one byte other than a line end, and they differ. An error of an option has the code `ZT CSV OPTION`.

## Limits

A read costs one compute unit for each 4,096 bytes and one for each row, and it checks the memory limit after each 4,096 rows. A write costs one unit for each 4,096 bytes and one for each row. A text of 4 GiB or more is an error with the code `ZT CSV LIMIT`.

## tcllib

`package require csv` gives the tcllib names `csv::split`, `csv::join`, `csv::joinlist`, and `csv::iscomplete` on these commands, with the arguments of tcllib csv 0.8.1. `csv::split2matrix` and the other names of tcllib csv are not there.
