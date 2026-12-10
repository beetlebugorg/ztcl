# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Makes src/h2/hpack_tables.zig from the text of RFC 7541: the static
# table (appendix A), the Huffman code (appendix B), and the examples
# of appendix C (the header list, the encoded bytes, and the dynamic
# table after each one).
#
#   zig-out/bin/ztcl --allow file,channels --tclsh tools/gen/hpack-tables.tcl rfc7541.txt > src/h2/hpack_tables.zig

proc die {msg} {
    puts stderr $msg
    exit 1
}

proc check {cond msg} {
    if {![uplevel 1 [list expr $cond]]} {die "assertion failed: $msg"}
}

set f [open [lindex $argv 0] rb]
set lines [split [read $f] \n]
close $f
# Drop the page breaks: the footer, the form feed, and the header.
set text {}
foreach l $lines {
    if {[string index $l 0] eq "\f" || [regexp {^Peon & Ruellan} $l] || [regexp {^RFC 7541 } $l]} continue
    lappend text $l
}

proc section {start end} {
    global text
    set n [llength $text]
    for {set i 0} {$i < $n} {incr i} {
        if {[string first $start [lindex $text $i]] == 0} break
    }
    if {$i == $n} {die "no section $start"}
    for {set j [expr {$i + 1}]} {$j < $n} {incr j} {
        if {[string first $end [lindex $text $j]] == 0} break
    }
    if {$j == $n} {die "no section $end"}
    return [lrange $text $i $j-1]
}

set static {}
foreach l [section "Appendix A.  Static" "Appendix B."] {
    if {[regexp {^\s+\| (\d+)\s+\| (\S+)\s+\| (.*)\|$} $l - n name value]} {
        scan $n %d n
        lappend static [list $n $name [string trimright $value]]
    }
}
set idx {}
for {set i 1} {$i <= 61} {incr i} {lappend idx $i}
check {[lmap s $static {lindex $s 0}] eq $idx} "static [llength $static]"

set huff {}
foreach l [section "Appendix B.  Huffman" "Appendix C."] {
    if {[regexp {^\s+(?:'.'\s+|EOS\s+)?\(\s*(\d+)\)\s+\|([01|]+)\s+([0-9a-f]+)\s+\[\s*(\d+)\]} $l - sym bits code n]} {
        set bits [string map {| {}} $bits]
        scan $sym %d sym
        scan $n %d n
        set code [expr {"0x$code"}]
        check {[string length $bits] == $n && [expr "0b$bits"] == $code} "huffman $sym"
        lappend huff [list $sym $code $n]
    }
}
set idx {}
for {set i 0} {$i <= 256} {incr i} {lappend idx $i}
check {[lmap h $huff {lindex $h 0}] eq $idx} "huffman [llength $huff]"
# The code is canonical: sorted by length and then by symbol, each code
# is the one before plus one, shifted to its length.
set order [lsort -integer -index 0 $huff]
set order [lsort -integer -index 2 $order]
set code 0
set prev [lindex $order 0 2]
set k 0
foreach h $order {
    lassign $h s c n
    if {$k > 0} {set code [expr {($code + 1) << ($n - $prev)}]}
    check {$c == $code} "canonical $s"
    set prev $n
    incr k
}

set examples {}
set body [section "Appendix C.  Examples" "Authors' Addresses"]
set nb [llength $body]
set k 0
while {$k < $nb} {
    if {![regexp {^(C\.[3-6]\.\d)\.\s+(.*)$} [lindex $body $k] - id title]} {
        incr k
        continue
    }
    set name "$id $title"
    incr k
    while {![string match "Header list to encode*" [string trim [lindex $body $k]]]} {incr k}
    incr k 2
    set headers {}
    while {[string trim [lindex $body $k]] ne ""} {
        set l [string trim [lindex $body $k]]
        set i [string first ": " $l 1]
        lappend headers [list [string range $l 0 $i-1] [string range $l $i+2 end]]
        incr k
    }
    while {![string match "Hex dump*" [string trim [lindex $body $k]]]} {incr k}
    incr k 2
    set hex ""
    while {[string trim [lindex $body $k]] ne ""} {
        set hexpart [lindex [split [lindex $body $k] |] 0]
        append hex [string map {" " ""} $hexpart]
        incr k
    }
    while {![string match "Dynamic Table (after decoding)*" [string trim [lindex $body $k]]]} {incr k}
    incr k 2
    set table {}
    while 1 {
        set l [string trim [lindex $body $k]]
        if {[regexp {^\[\s*\d+\] \(s =\s*(\d+)\) (.*)$} $l - sz e]} {
            set i [string first ": " $e 1]
            lappend table [list [string range $e 0 $i-1] [string range $e $i+2 end] $sz]
            incr k
            continue
        }
        if {![regexp {^Table size:\s*(\d+)$} $l - size]} {
            # A long entry goes on to the next line.
            lset table end 1 "[lindex $table end 1] $l"
            incr k
            continue
        }
        break
    }
    set tot 0
    foreach t $table {
        lassign $t n v sz
        check {[string length $n] + [string length $v] + 32 == $sz} "$n $v $sz"
        incr tot $sz
    }
    scan $size %d size
    check {$tot == $size} "table size"
    lappend examples [list $name $headers $hex [lmap t $table {lrange $t 0 1}] $size]
}
check {[llength $examples] == 12} "examples [llength $examples]"

proc zs {s} {
    return "\"[string map [list \\ \\\\ \" \\\"] $s]\""
}

set out {}
lappend out "//! The tables and the examples of RFC 7541, from"
lappend out "//! tools/gen/hpack-tables.tcl. Do not edit."
lappend out "//!"
lappend out "//! Copyright (c) 2026 Jeremy Collins"
lappend out "//! SPDX-License-Identifier: BSD-2-Clause"
lappend out ""
lappend out "pub const Field = struct \{ name: \[\]const u8, value: \[\]const u8 \};"
lappend out ""
lappend out "/// Appendix A: the entries 1 to 61 of the static table."
lappend out "pub const static = \[61\]Field\{"
foreach s $static {
    lassign $s i n v
    lappend out "    .\{ .name = [zs $n], .value = [zs $v] \},"
}
lappend out "\};"
lappend out ""
lappend out "/// Appendix B: the code of each symbol (0 to 255, and 256 for EOS),"
lappend out "/// aligned to the least significant bit, and its length in bits."
lappend out "pub const huffman_code = \[257\]u32\{"
foreach h $huff {lappend out [format "    0x%x," [lindex $h 1]]}
lappend out "\};"
lappend out "pub const huffman_len = \[257\]u8\{"
set row [lmap h $huff {lindex $h 2}]
for {set i 0} {$i < 257} {incr i 16} {
    lappend out "    [join [lrange $row $i [expr {$i + 15}]] {, }],"
}
lappend out "\};"
lappend out ""
lappend out "pub const Example = struct \{"
lappend out "    name: \[\]const u8,"
lappend out "    headers: \[\]const Field,"
lappend out "    encoded: \[\]const u8,"
lappend out "    /// The dynamic table after the block, newest entry first."
lappend out "    table: \[\]const Field,"
lappend out "    table_size: usize,"
lappend out "\};"
lappend out ""
lappend out "/// Appendix C.3 to C.6: four groups of three blocks. Each group uses one"
lappend out "/// encoder and one decoder. C.4 and C.6 use the Huffman code for each"
lappend out "/// string, and C.5 and C.6 have a table of 256 bytes."
lappend out "pub const examples = \[12\]Example\{"
foreach e $examples {
    lassign $e name headers hex table size
    lappend out "    .\{"
    lappend out "        .name = [zs $name],"
    lappend out "        .headers = &.\{"
    foreach h $headers {lappend out "            .\{ .name = [zs [lindex $h 0]], .value = [zs [lindex $h 1]] \},"}
    lappend out "        \},"
    lappend out "        .encoded = \"[regsub -all {..} $hex {\\x&}]\","
    lappend out "        .table = &.\{"
    foreach t $table {lappend out "            .\{ .name = [zs [lindex $t 0]], .value = [zs [lindex $t 1]] \},"}
    lappend out "        \},"
    lappend out "        .table_size = $size,"
    lappend out "    \},"
}
lappend out "\};"
puts [join $out \n]
