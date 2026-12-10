# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Reports where the bytes of a WebAssembly module are.
#
#   zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/bench/wasm-size.tcl FILE.wasm [--top N] [--match TEXT] [--tsv]
#   zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/bench/wasm-size.tcl FILE.wasm --parts [--same STRIPPED.wasm]
#
# It prints the size of each section, the exports, the largest functions,
# the code bytes for each group of functions, and the largest data
# segments. A group is the first part of the name of a function in the
# name section: for Zig code, that is the source file of the root module
# (`interp` for src/interp.zig) or the first namespace of a library
# (`fmt` for std.fmt). `--match TEXT` lists each function with TEXT in
# its name. `--tsv` prints one line for each function: size, group, name.
#
# `--parts` prints the tables of docs/dev/wasm-size.md for #1261, in
# Markdown: the code and the data of each part (PARTS below), with gzip,
# and the generic functions with the most copies. The data of a part is
# an estimate: the code of each function is decoded, each address of the
# data segment that it uses (an i32.const or the offset of a load or a
# store) is a start, and the bytes from a start to the next one go to
# the parts of the functions that use the start. A slice in the data
# (an address of the segment and a length) is a start too, for the parts
# of the range that holds the slice. A range of 512 bytes or more that is
# mostly printable goes to the row of texts. `--same STRIPPED.wasm`
# first checks that the build with names has the code and the data of
# the stripped build, so the tables hold for the shipped file.
#
# The sizes with gzip -9 come from the program gzip, which can differ by
# some bytes from the zlib library.
#
# The module needs its name section, so build it with no strip
# (`zig build wasm-host -Dwasm-names=true` for ztcl-host.wasm).

array set SECTIONS {0 custom 1 type 2 import 3 function 4 table 5 memory 6 global
    7 export 8 start 9 element 10 code 11 data 12 {data count} 13 tag}

proc die {msg} {
    puts stderr $msg
    exit 1
}

# The module as a binary string DATA, and a list of its bytes B.
proc load {path} {
    global DATA B at
    set f [open $path rb]
    set DATA [read $f]
    close $f
    binary scan $DATA cu* B
    set at 0
}

proc byte {} {
    global B at
    set b [lindex $B $at]
    incr at
    return $b
}

proc u32 {} {
    global B at
    set n 0
    set shift 0
    while 1 {
        set b [lindex $B $at]
        incr at
        set n [expr {$n | (($b & 0x7F) << $shift)}]
        if {$b < 0x80} {return $n}
        incr shift 7
    }
}

proc sleb {} {
    global B at
    set n 0
    set shift 0
    while 1 {
        set b [lindex $B $at]
        incr at
        set n [expr {$n | (($b & 0x7F) << $shift)}]
        incr shift 7
        if {$b < 0x80} {
            if {$b & 0x40} {set n [expr {$n - (1 << $shift)}]}
            return $n
        }
    }
}

proc name {} {
    global DATA at
    set n [u32]
    set s [string range $DATA $at [expr {$at + $n - 1}]]
    incr at $n
    return [encoding convertfrom utf-8 $s]
}

proc skip_init {} {
    while 1 {
        set op [byte]
        if {$op == 0x0B} return
        if {$op == 0x41 || $op == 0x42 || $op == 0x23 || $op == 0xD2} {
            u32
        } elseif {$op == 0x43} {
            incr ::at 4
        } elseif {$op == 0x44} {
            incr ::at 8
        } elseif {$op == 0xD0} {
            byte
        }
    }
}

# `interp.Interp.findVar` -> interp. A generic keeps the name of its
# type function: `array_list.Aligned(u8,null).append` -> array_list.
proc group_of {name} {
    if {[regexp {^[A-Za-z_][A-Za-z0-9_]*} $name m]} {return $m}
    return "(no name)"
}

# Sets the globals: sections {label size}, exports {name kind index},
# funcs {size name}, segments {offset n bytes}, and body_at.
proc parse {} {
    global DATA B at SECTIONS sections exports funcs segments body_at
    if {[string range $DATA 0 3] ne "\0asm"} {die "not a WebAssembly module"}
    set at 8
    set sections {}
    set imports 0
    set exports {}
    set bodies {}
    set segments {}
    set names {}
    set total [llength $B]
    while {$at < $total} {
        set sid [byte]
        set size [u32]
        set start $at
        set end [expr {$start + $size}]
        set label [expr {[info exists SECTIONS($sid)] ? $SECTIONS($sid) : $sid}]
        if {$sid == 0} {
            set label "custom: [name]"
            if {$label eq "custom: name"} {
                while {$at < $end} {
                    set sub [byte]
                    set sub_end [expr {[u32] + $at}]
                    if {$sub == 1} {
                        for {set c [u32]} {$c > 0} {incr c -1} {
                            set index [u32]
                            dict set names $index [name]
                        }
                    }
                    set at $sub_end
                }
            }
        } elseif {$sid == 2} {
            for {set c [u32]} {$c > 0} {incr c -1} {
                name; name
                set kind [byte]
                if {$kind == 0} {
                    u32
                    incr imports
                } elseif {$kind == 1} {
                    byte
                    set flags [byte]
                    u32
                    if {$flags & 1} u32
                } elseif {$kind == 2} {
                    set flags [byte]
                    u32
                    if {$flags & 1} u32
                } elseif {$kind == 3} {
                    byte; byte
                }
            }
        } elseif {$sid == 7} {
            for {set c [u32]} {$c > 0} {incr c -1} {
                set n [name]
                set kind [byte]
                lappend exports [list $n $kind [u32]]
            }
        } elseif {$sid == 10} {
            for {set c [u32]} {$c > 0} {incr c -1} {
                set n [u32]
                lappend bodies [list $n $at]
                incr at $n
            }
        } elseif {$sid == 11} {
            for {set c [u32]} {$c > 0} {incr c -1} {
                set flags [u32]
                set offset ""
                if {$flags & 2} u32
                if {($flags & 1) == 0} {
                    set a0 $at
                    skip_init
                    if {[lindex $B $a0] == 0x41} {
                        set save $at
                        set at [expr {$a0 + 1}]
                        set offset [u32]
                        set at $save
                    }
                }
                set n [u32]
                lappend segments [list $offset $n [string range $DATA $at [expr {$at + $n - 1}]]]
                incr at $n
            }
        }
        lappend sections [list $label $size]
        set at $end
    }
    set funcs {}
    set body_at {}
    set i 0
    foreach b $bodies {
        lassign $b size a
        set idx [expr {$imports + $i}]
        lappend funcs [list $size [dict getdef $names $idx "func\[$idx\]"]]
        lappend body_at $a
        incr i
    }
}

# The parts of #1261: each group (the first part of a function name) goes
# to one part. A group that is in no list is "other".
set PARTS {
    {"bytecode loop and compiler" {vm}}
    {"interpreter core" {interp ns value parse gc gccmd infoframe location datastruct pagepool fsroot tcl9}}
    {"core commands" {cmds more extra dict listcmd listsort stringcmd child trace coro pkg}}
    {"TclOO" {oo}}
    {"expr and math" {expr expr_diag mathns math9 bigint}}
    {"format and scan" {format scan}}
    {"regexp" {regex regexp}}
    {"clock" {clock}}
    {"Unicode" {unicode ucd}}
    {"meters" {meter metercmd}}
    {"files and channels of the wasm build" {wasmfiles wasmbundle}}
    {"DOM, events, and the entry points" {wasm wasmdom event}}
    {"Web IDL bridge (web::)" {wasmweb}}
    {"device groups (ztcl::device and the sensors)" {device audio motion location notify launch mac wincred winfolder microvm}}
    {"point procs and noise" {point noise simd}}
    {"module vt (libghostty-vt)" {vt terminal}}
    {"module json" {json}}
    {"module markdown" {markdown}}
    {"module tui" {tui}}
    {"module crypto" {crypto}}
    {"modules: tensor, text, hello" {tensor text hello modules}}
    {"Zig std: fmt (float print and parse)" {fmt}}
    {"Zig std: tables and heap" {array_hash_map hash_map array_list multi_array_list heap mem sort hash base64 Io math lib}}
    {"compiler_rt" {compiler_rt}}
}
set PART_OF {}
foreach p $PARTS {
    lassign $p label groups
    foreach g $groups {dict set PART_OF $g $label}
}

proc part_of {g} {
    global PART_OF
    return [dict getdef $PART_OF $g other]
}

# The opcodes with one LEB immediate, and the types of a block.
set ONE_U32 {}
foreach x {0x0C 0x0D 0x10 0x20 0x21 0x22 0x23 0x24 0x25 0x26 0xD2} {lappend ONE_U32 [expr {$x}]}
set VALTYPES {}
foreach x {0x40 0x7F 0x7E 0x7D 0x7C 0x7B 0x70 0x6F} {lappend VALTYPES [expr {$x}]}

# The addresses in [lo, hi) that the code body at `a` uses.
proc data_refs {a size lo hi} {
    global B at ONE_U32 VALTYPES
    set at $a
    set end [expr {$a + $size}]
    set out {}
    for {set c [u32]} {$c > 0} {incr c -1} {u32; byte}
    while {$at < $end} {
        set op [byte]
        if {$op in {2 3 4}} {
            if {[lindex $B $at] in $VALTYPES} {
                incr at
            } else {
                sleb
            }
        } elseif {$op in $ONE_U32} {
            u32
        } elseif {$op == 0x0E} {
            for {set c [expr {[u32] + 1}]} {$c > 0} {incr c -1} u32
        } elseif {$op == 0x11} {
            u32; u32
        } elseif {$op == 0x1C} {
            incr at [u32]
        } elseif {$op >= 0x28 && $op <= 0x3E} {
            u32
            set off [u32]
            if {$off >= $lo && $off < $hi} {dict set out $off 1}
        } elseif {$op == 0x3F || $op == 0x40 || $op == 0xD0} {
            byte
        } elseif {$op == 0x41} {
            set v [expr {[sleb] & 0xFFFFFFFF}]
            if {$v >= $lo && $v < $hi} {dict set out $v 1}
        } elseif {$op == 0x42} {
            sleb
        } elseif {$op == 0x43} {
            incr at 4
        } elseif {$op == 0x44} {
            incr at 8
        } elseif {$op == 0xFC} {
            set sub [u32]
            if {$sub in {8 12 14}} {
                u32
                if {$sub == 8} byte else u32
            } elseif {$sub == 10} {
                incr at 2
            } elseif {$sub == 11} {
                byte
            } elseif {$sub in {9 13 15 16 17}} {
                u32
            }
        } elseif {$op == 0xFD || $op == 0xFE} {
            die [format "--parts: the opcode 0x%02x (SIMD or atomics) is not decoded" $op]
        }
    }
    return [dict keys $out]
}

set TEXTS "texts: embedded Tcl scripts, help, and messages of 512 bytes or more"

# True for a range of 512 bytes or more that is mostly printable.
proc is_text {b} {
    set n [string length $b]
    if {$n < 512} {return 0}
    set printable [regexp -all {[\x20-\x7e\x09\x0a\x0d]} $b]
    return [expr {$printable >= 0.9 * $n}]
}

# The size of B with gzip -9.
proc gz {b} {
    if {$b eq ""} {return 0}
    set name [file join [pwd] .wasm-size-[pid].bin]
    set f [open $name wb]
    puts -nonewline $f $b
    close $f
    set n [string trim [exec sh -c {gzip -9 -n -c "$1" | wc -c} sh $name]]
    file delete $name
    return $n
}

proc commas {n} {
    while {[regsub {^(-?\d+)(\d{3})} $n {\1,\2} n]} {}
    return $n
}

proc parts_report {} {
    global DATA funcs segments body_at TEXTS
    set code 0
    foreach f $funcs {incr code [lindex $f 0]}
    set rows {}    ;# part -> {size count bodies}
    set others {}  ;# group -> size, in the order of the first sight
    set i 0
    foreach f $funcs {
        lassign $f size name
        set a [lindex $body_at $i]
        incr i
        set g [group_of $name]
        set part [part_of $g]
        if {$part eq "other"} {dict incr others $g $size}
        if {![dict exists $rows $part]} {dict set rows $part [list 0 0 ""]}
        lassign [dict get $rows $part] s c bodies
        dict set rows $part [list [expr {$s + $size}] [expr {$c + 1}] "$bodies[string range $DATA $a [expr {$a + $size - 1}]]"]
    }
    # The data: the starts that the code uses, and the parts that use each.
    set seg {}
    foreach s $segments {
        if {[lindex $s 0] ne "" && ($seg eq "" || [lindex $s 1] > [lindex $seg 1])} {set seg $s}
    }
    lassign $seg lo segn segdata
    set hi [expr {$lo + $segn}]
    set users [dict create]
    set i 0
    foreach f $funcs {
        lassign $f size name
        set a [lindex $body_at $i]
        incr i
        set part [part_of [group_of $name]]
        foreach addr [data_refs $a $size $lo $hi] {
            dict set users $addr $part 1
        }
    }
    # A slice in the data (an address of the segment and a length, as a
    # table of names or an embedded file has) is a start too. It goes to
    # the parts of the range that holds the word. Two passes, so a table
    # that a table points to gets a part too.
    binary scan $segdata iu* words
    set nwords [llength $words]
    for {set pass 0} {$pass < 2} {incr pass} {
        set starts [lsort -integer [dict keys $users]]
        set ns [llength $starts]
        set add [dict create]
        set j 0
        for {set w 0} {$w < $segn - 3} {incr w 4} {
            set v [lindex $words [expr {$w / 4}]]
            if {!($v >= $lo && $v < $hi) || [dict exists $users $v]} continue
            # Only a slice: the address and a length that ends in the
            # segment. Other words in the range are often numbers.
            set k [expr {$w / 4 + 1}]
            set size [expr {$k < $nwords ? [lindex $words $k] : 0}]
            if {!(0 < $size && $size <= $hi - $v)} continue
            while {$j + 1 < $ns && [lindex $starts $j+1] <= $lo + $w} {incr j}
            if {$ns && [lindex $starts $j] <= $lo + $w} {
                dict for {p -} [dict get $users [lindex $starts $j]] {dict set add $v $p 1}
            }
        }
        dict for {v who} $add {
            dict for {p -} $who {dict set users $v $p 1}
        }
    }
    set starts [lsort -integer [dict keys $users]]
    set dparts {}  ;# label -> {size bodies}
    set texts {}
    set first [expr {[llength $starts] ? [lindex $starts 0] : $hi}]
    proc dadd {label n body} {
        upvar dparts dparts
        if {![dict exists $dparts $label]} {dict set dparts $label [list 0 ""]}
        lassign [dict get $dparts $label] s b
        dict set dparts $label [list [expr {$s + $n}] "$b$body"]
    }
    if {$first > $lo} {
        dadd "(before the first address that code uses)" [expr {$first - $lo}] [string range $segdata 0 [expr {$first - $lo - 1}]]
    }
    set n [llength $starts]
    for {set i 0} {$i < $n} {incr i} {
        set a [lindex $starts $i]
        set b [expr {$i + 1 < $n ? [lindex $starts $i+1] : $hi}]
        set who [dict keys [dict get $users $a]]
        set body [string range $segdata [expr {$a - $lo}] [expr {$b - $lo - 1}]]
        set label [expr {[llength $who] == 1 ? [lindex $who 0] : "(used by more than one part)"}]
        if {[is_text $body]} {
            set label $TEXTS
            lappend texts $body
        }
        dadd $label [expr {$b - $a}] $body
    }
    puts "| Part | Functions | Code | Code, gzip -9 | Data (estimate) | Data, gzip -9 |"
    puts "|---|---|---|---|---|---|"
    set labels [lsort -unique [concat [dict keys $rows] [dict keys $dparts]]]
    set keyed {}
    foreach l $labels {
        set cs [expr {[dict exists $rows $l] ? [lindex [dict get $rows $l] 0] : 0}]
        set ds [expr {[dict exists $dparts $l] ? [lindex [dict get $dparts $l] 0] : 0}]
        lappend keyed [list $l [expr {$cs + $ds}]]
    }
    foreach k [lsort -integer -decreasing -index 1 $keyed] {
        set l [lindex $k 0]
        lassign [dict getdef $rows $l {0 0 ""}] cs cc cb
        lassign [dict getdef $dparts $l {0 ""}] ds db
        puts "| $l | $cc | [commas $cs] | [commas [gz $cb]] | [commas $ds] | [commas [gz $db]] |"
    }
    set allcode ""
    set i 0
    foreach f $funcs {
        set a [lindex $body_at $i]
        incr i
        append allcode [string range $DATA $a [expr {$a + [lindex $f 0] - 1}]]
    }
    puts "| All | [llength $funcs] | [commas $code] | [commas [gz $allcode]] | [commas $segn] | [commas [gz $segdata]] |"
    puts ""
    set o {}
    dict for {g n} $others {lappend o [list $g $n]}
    puts "The groups of \"other\": [join [lmap x [lsort -integer -decreasing -index 1 $o] {format "%s %s" [lindex $x 0] [commas [lindex $x 1]]}] {, }]"
    puts ""
    puts "| Data | Bytes | gzip -9 |"
    puts "|---|---|---|"
    puts "| The data segment | [commas $segn] | [commas [gz $segdata]] |"
    puts "| Its zero bytes | [commas [regexp -all {\x00} $segdata]] | |"
    puts ""
    puts "| The largest texts (first line) | Bytes | gzip -9 |"
    puts "|---|---|---|"
    set sorted [lsort -integer -decreasing -command {apply {{a b} {expr {[string length $a] - [string length $b]}}}} $texts]
    foreach t [lrange $sorted 0 14] {
        set line [lindex [split [string trimleft $t "\x00\n"] \n] 0]
        set line [string map {| \\|} [encoding convertfrom utf-8 [string range $line 0 79]]]
        puts "| $line | [commas [string length $t]] | [commas [gz $t]] |"
    }
    # Generic functions: a name with a parameter list in parentheses, or
    # a `__anon_N`/`__N` suffix, without that part.
    set gen {}
    foreach f $funcs {
        lassign $f size name
        regsub -all {\([^()]*(\([^()]*\)[^()]*)*\)} $name {(...)} base
        regsub {__(anon_)?\d+$} $base {} base
        if {$base ne $name} {
            lassign [dict getdef $gen $base {0 0}] c s
            dict set gen $base [list [expr {$c + 1}] [expr {$s + $size}]]
        }
    }
    puts ""
    puts "| Generic function (the parameters as `(...)`) | Copies | Code |"
    puts "|---|---|---|"
    set g {}
    dict for {base v} $gen {lappend g [list $base {*}$v]}
    foreach x [lrange [lsort -integer -decreasing -index 2 $g] 0 19] {
        lassign $x base n size
        if {$n > 1} {
            puts "| `[string map {| \\|} [string range $base 0 109]]` | $n | [commas $size] |"
        }
    }
}

# --- main -----------------------------------------------------------------

set top 30
set match ""
set hasmatch 0
set tsv 0
set path ""
set parts 0
set same ""
set args $argv
while {[llength $args]} {
    set args [lassign $args a]
    switch -- $a {
        --top {set args [lassign $args top]}
        --match {set args [lassign $args match]; set hasmatch 1}
        --tsv {set tsv 1}
        --parts {set parts 1}
        --same {set args [lassign $args same]}
        default {set path $a}
    }
}
if {$path eq ""} {die "usage: wasm-size.tcl FILE.wasm \[--top N\] \[--match TEXT\] \[--tsv\]"}
load $path
parse
set filedata $DATA
set filelen [string length $DATA]
if {$same ne ""} {
    set mfuncs $funcs
    set msegs $segments
    load $same
    parse
    set otherlen [string length $DATA]
    if {[llength $mfuncs] != [llength $funcs] || [lmap s $msegs {lindex $s 1}] ne [lmap s $segments {lindex $s 1}]} {
        die "--same: the functions or the data segments of $path differ from $same"
    }
    set diff 0
    set mine 0
    set theirs 0
    foreach a $mfuncs b $funcs {
        if {[lindex $a 0] != [lindex $b 0]} {incr diff}
        incr mine [lindex $a 0]
        incr theirs [lindex $b 0]
    }
    set changed 0
    foreach a $msegs b $segments {
        binary scan [lindex $a 2] cu* x
        binary scan [lindex $b 2] cu* y
        foreach p $x q $y {if {$p != $q} {incr changed}}
    }
    puts [format "%s: %s bytes. Same functions; %d bodies differ in size, code %+d bytes; data the same size, %d bytes differ." $same [commas $otherlen] $diff [expr {$theirs - $mine}] $changed]
    puts ""
    # Back to the first module.
    load $path
    parse
}
if {$parts} {
    parts_report
    exit 0
}
set sortedf [lsort -integer -decreasing -index 0 [lsort -decreasing -index 1 $funcs]]
if {$tsv} {
    foreach f $sortedf {puts "[lindex $f 0]\t[group_of [lindex $f 1]]\t[lindex $f 1]"}
    exit 0
}
if {$hasmatch} {
    set total 0
    foreach f $sortedf {
        lassign $f size name
        if {[string first $match $name] >= 0} {
            incr total $size
            puts [format "%8d  %s" $size [string range $name 0 149]]
        }
    }
    puts [format "%8d  total" $total]
    exit 0
}
puts "file: $filelen bytes, gzip -9: [gz $filedata] bytes"
puts "\nsections"
foreach s $sections {puts [format "%10d  %s" [lindex $s 1] [lindex $s 0]]}
set nf 0
foreach e $exports {if {[lindex $e 1] == 0} {incr nf}}
puts "\nexports: $nf functions, [expr {[llength $exports] - $nf}] others"
set code 0
foreach f $funcs {incr code [lindex $f 0]}
puts "\nfunctions: [llength $funcs], $code bytes of code"
set groups {}
foreach f $funcs {
    lassign $f size name
    set g [group_of $name]
    lassign [dict getdef $groups $g {0 0}] s c
    dict set groups $g [list [expr {$s + $size}] [expr {$c + 1}]]
}
puts "\ncode bytes for each group (the first $top)"
set gl {}
dict for {g v} $groups {lappend gl [list $g {*}$v]}
foreach x [lrange [lsort -integer -decreasing -index 1 $gl] 0 $top-1] {
    lassign $x g size count
    puts [format "%10d  %5.1f %%  %5d functions  %s" $size [expr {100.0 * $size / $code}] $count $g]
}
puts "\nthe largest functions (the first $top)"
foreach f [lrange $sortedf 0 $top-1] {puts [format "%10d  %s" [lindex $f 0] [string range [lindex $f 1] 0 149]]}
set tot 0
foreach s $segments {incr tot [lindex $s 1]}
puts "\ndata segments: [llength $segments], $tot bytes"
foreach s [lrange [lsort -integer -decreasing -index 1 $segments] 0 7] {
    lassign $s offset n body
    set zeros [regexp -all {\x00} $body]
    set where [expr {$offset eq "" ? "passive" : "at $offset"}]
    puts [format "%10d  %s, %d zero bytes, gzip -9 %d" $n $where $zeros [gz $body]]
}
