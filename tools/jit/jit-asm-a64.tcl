# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The AArch64 part of tools/jit/jit-asm-golden.tcl.
#
#   zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/jit/jit-asm-a64.tcl WORK table 0   writes WORK/a64_golden.zig
#   zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/jit/jit-asm-a64.tcl WORK random N  writes WORK/rows.txt
#
# Each form of src/jit/a64.zig has its kinds of registers, its edge
# values, and the text of the assembler. The table mode puts each
# register in each register place with fixed values, then each edge
# value with fixed registers. The random mode picks each field at random
# in its range, from the seed N. `zig cc -target aarch64-linux-gnu -c`
# assembles the text, and the tool reads the word of each row from the
# symbols of the object file.

lassign $argv work mode total

# The register kinds: g a general register, z a general register or the
# zero register, s a general register or sp, d a double register.
set GREGS {}
for {set r 0} {$r < 31} {incr r} {if {$r != 18} {lappend GREGS $r}}
set D {}
for {set r 0} {$r < 32} {incr r} {lappend D $r}
set KINDS [dict create g $GREGS z [concat $GREGS 32] s [concat $GREGS 31] d $D]

proc x {n} {
    if {$n == 31} {return sp}
    if {$n == 32} {return xzr}
    return x$n
}
proc w {n} {
    if {$n == 31} {return wsp}
    if {$n == 32} {return wzr}
    return w$n
}

set SIZES {x w b d}
set SCALE {3 2 0 3}

proc rt {k n} {
    switch [lindex $::SIZES $k] {
        x {x $n}
        w - b {w $n}
        d {return d$n}
    }
}

proc ls {k store unscaled} {
    set z [lindex $::SIZES $k]
    return "[expr {$store ? "st" : "ld"}][expr {$unscaled ? "ur" : "r"}][expr {$z eq "b" ? "b" : ""}]"
}

set OPS {add adds sub subs and orr eor}
set SHIFTS {lsl lsr asr}
set CONDS {eq ne hs lo mi pl vs vc hi ls ge lt gt le}
set FOPS {fadd fsub fmul fdiv}
set MASKS [list 1 3 7 0xFF 0xFFFF 0xFFFFFFFF [expr {(1 << 63) - 1}]]
set MASKS [lmap m $MASKS {expr {$m}}]

# A random integer in [lo, hi), and a random item.
proc rr {lo {hi ""}} {
    if {$hi eq ""} {set hi $lo; set lo 0}
    return [expr {$lo + int(rand() * ($hi - $lo))}]
}
proc rchoice {l} {lindex $l [rr [llength $l]]}

proc u12s {k} {
    set s [lindex $::SCALE $k]
    return [list 0 [expr {1 << $s}] [expr {123 << $s}] [expr {4095 << $s}]]
}

# The forms, in order. Each is {name kinds edges rnd text}: edges is a
# list of {i j k}, rnd is a script that gives {i j k}, and text is a
# script of the variables a b c i j k that gives the text.
set FORMS {}
proc form {name kinds edges rnd text} {
    lappend ::FORMS [list $name $kinds $edges $rnd $text]
}
proc zero {} {return {0 0 0}}
set Z0 {{0 0 0}}

form mov_rr sz $Z0 zero {format "mov %s, %s" [x $a] [x $b]}
form mov_rr32 gz $Z0 zero {format "mov %s, %s" [w $a] [w $b]}
foreach name {movz movk movn} {
    set e {}
    foreach i {0 1 0x7FFF 0xFFFF} {foreach j {0 16 32 48} {lappend e [list [expr {$i}] $j 0]}}
    form $name g $e {list [rr 65536] [rchoice {0 16 32 48}] 0} "format {$name %s, #%s, lsl #%s} \[x \$a\] \$i \$j"
}
form movz_w g {{0 0 0} {42 0 0} {65535 0 0}} {list [rr 65536] 0 0} {format "movz %s, #%s" [w $a] $i}
foreach {name store} {ldr_u 0 str_u 1} {
    set e {}
    for {set k 0} {$k < 4} {incr k} {foreach i [u12s $k] {lappend e [list $i 0 $k]}}
    form $name gs $e {set k [rr 4]; list [expr {[rr 4096] << [lindex $::SCALE $k]}] 0 $k} \
        "format {%s %s, \[%s, #%s\]} \[ls \$k $store 0\] \[rt \$k \$a\] \[x \$b\] \$i"
}
foreach {name store} {ldur 0 stur 1} {
    set e {}
    for {set k 0} {$k < 4} {incr k} {foreach i {-256 -1 0 1 255} {lappend e [list $i 0 $k]}}
    form $name gs $e {list [rr -256 256] 0 [rr 4]} \
        "format {%s %s, \[%s, #%s\]} \[ls \$k $store 1\] \[rt \$k \$a\] \[x \$b\] \$i"
}
foreach {name store} {ldr_r 0 str_r 1} {
    form $name gsz {{0 0 0} {0 0 1} {0 0 2} {0 0 3}} {list 0 0 [rr 4]} \
        "format {%s %s, \[%s, %s\]} \[ls \$k $store 0\] \[rt \$k \$a\] \[x \$b\] \[x \$c\]"
}
set pairs {-512 -8 0 8 504}
set pe [lmap i $pairs {list $i 0 0}]
set rpair {list [expr {8 * [rr -64 64]}] 0 0}
form stp_pre zzs $pe $rpair {format "stp %s, %s, \[%s, #%s\]!" [x $a] [x $b] [x $c] $i}
form stp_post zzs $pe $rpair {format "stp %s, %s, \[%s\], #%s" [x $a] [x $b] [x $c] $i}
form stp_off zzs $pe $rpair {format "stp %s, %s, \[%s, #%s\]" [x $a] [x $b] [x $c] $i}
# A load pair needs two different registers.
form ldp_pre ggs $pe $rpair {format "ldp %s, %s, \[%s, #%s\]!" [x $a] [x $b] [x $c] $i}
form ldp_post ggs $pe $rpair {format "ldp %s, %s, \[%s\], #%s" [x $a] [x $b] [x $c] $i}
form ldp_off ggs $pe $rpair {format "ldp %s, %s, \[%s, #%s\]" [x $a] [x $b] [x $c] $i}
set imm12 {}
foreach i {0 1 4095} {foreach j {0 1} {lappend imm12 [list $i $j 0]}}
set rimm12 {list [rr 4096] [rr 2] 0}
proc sh12 {j} {expr {$j ? ", lsl #12" : ""}}
form add_i ss $imm12 $rimm12 {format "add %s, %s, #%s%s" [x $a] [x $b] $i [sh12 $j]}
form sub_i ss $imm12 $rimm12 {format "sub %s, %s, #%s%s" [x $a] [x $b] $i [sh12 $j]}
form adds_i gs $imm12 $rimm12 {format "adds %s, %s, #%s%s" [x $a] [x $b] $i [sh12 $j]}
form subs_i gs $imm12 $rimm12 {format "subs %s, %s, #%s%s" [x $a] [x $b] $i [sh12 $j]}
set ce {{0 0 0} {1 0 0} {4095 0 0}}
form cmp_i s $ce {list [rr 4096] 0 0} {format "cmp %s, #%s" [x $a] $i}
form cmp_wi s $ce {list [rr 4096] 0 0} {format "cmp %s, #%s" [w $a] $i}
form cmp_wr zz $Z0 zero {format "cmp %s, %s" [w $a] [w $b]}
set e {}
for {set k 0} {$k < [llength $OPS]} {incr k} {for {set j 0} {$j < 3} {incr j} {foreach i {0 1 63} {lappend e [list $i $j $k]}}}
form op_r zzz $e {list [rr 64] [rr 3] [rr [llength $::OPS]]} \
    {format "%s %s, %s, %s, %s #%s" [lindex $::OPS $k] [x $a] [x $b] [x $c] [lindex $::SHIFTS $j] $i}
set e {}
for {set j 0} {$j < 3} {incr j} {foreach i {0 1 63} {lappend e [list $i $j 0]}}
form cmp_r zz $e {list [rr 64] [rr 3] 0} {format "cmp %s, %s, %s #%s" [x $a] [x $b] [lindex $::SHIFTS $j] $i}
set me [lmap m $MASKS {list $m 0 0}]
form and_i sg $me {list [expr {(1 << [rr 1 64]) - 1}] 0 0} {format "and %s, %s, #%s" [x $a] [x $b] $i}
form tst_i g $me {list [expr {(1 << [rr 1 64]) - 1}] 0 0} {format "tst %s, #%s" [x $a] $i}
foreach name {mul smulh sdiv} {
    form $name zzz $Z0 zero "format {$name %s, %s, %s} \[x \$a\] \[x \$b\] \[x \$c\]"
}
form msub zzz {{0 0 0} {0 5 0} {0 30 0} {0 32 0}} {list 0 [rchoice [dict get $::KINDS z]] 0} \
    {format "msub %s, %s, %s, %s" [x $a] [x $b] [x $c] [x $j]}
form asr_i zz {{0 0 0} {1 0 0} {63 0 0}} {list [rr 64] 0 0} {format "asr %s, %s, #%s" [x $a] [x $b] $i}
form lsl_i zz {{1 0 0} {3 0 0} {63 0 0}} {list [rr 1 64] 0 0} {format "lsl %s, %s, #%s" [x $a] [x $b] $i}
set ke {}
for {set k 0} {$k < 14} {incr k} {lappend ke [list 0 0 $k]}
form cset g $ke {list 0 0 [rr 14]} {format "cset %s, %s" [x $a] [lindex $::CONDS $k]}
form b {} $Z0 zero {return "b NEXT"}
form bcond {} $ke {list 0 0 [rr 14]} {format "b.%s NEXT" [lindex $::CONDS $k]}
form cbz z $Z0 zero {format "cbz %s, NEXT" [x $a]}
form cbnz z $Z0 zero {format "cbnz %s, NEXT" [x $a]}
form cbz_w z $Z0 zero {format "cbz %s, NEXT" [w $a]}
form cbnz_w z $Z0 zero {format "cbnz %s, NEXT" [w $a]}
form br g $Z0 zero {format "br %s" [x $a]}
form blr g $Z0 zero {format "blr %s" [x $a]}
form ret {} $Z0 zero {return ret}
form brk {} {{0 0 0} {1 0 0} {65535 0 0}} {list [rr 65536] 0 0} {format "brk #%s" $i}
form udf {} {{0 0 0} {1 0 0} {65535 0 0}} {list [rr 65536] 0 0} {format "udf #%s" $i}
form nop {} $Z0 zero {return nop}
form fmov_dd dd $Z0 zero {format "fmov d%s, d%s" $a $b}
form fmov_dx dz $Z0 zero {format "fmov d%s, %s" $a [x $b]}
form fmov_xd zd $Z0 zero {format "fmov %s, d%s" [x $a] $b}
form fop ddd {{0 0 0} {0 0 1} {0 0 2} {0 0 3}} {list 0 0 [rr 4]} {format "%s d%s, d%s, d%s" [lindex $::FOPS $k] $a $b $c}
form fcmp dd $Z0 zero {format "fcmp d%s, d%s" $a $b}
form scvtf dz $Z0 zero {format "scvtf d%s, %s" $a [x $b]}

proc formtext {name a b c i j k} {
    foreach f $::FORMS {
        if {[lindex $f 0] eq $name} {
            return [apply [list {a b c i j k} [lindex $f 4]] $a $b $c $i $j $k]
        }
    }
}

# The registers of the edge rows: x1, x2, x3 (sp for a base place).
proc fixed_regs {kinds} {
    return [lrange {1 2 3} 0 [expr {[string length $kinds] - 1}]]
}

proc valid {name kinds regs} {
    # sp and the zero register cannot meet in one move.
    if {$name eq "mov_rr" && [lsort -integer [lrange $regs 0 1]] eq {31 32}} {return 0}
    if {[string match ldp* $name] && [lindex $regs 0] == [lindex $regs 1]} {return 0}
    # A load with write-back from its own base is unpredictable.
    if {$name in {ldp_pre ldp_post stp_pre stp_post} && [lindex $regs 2] in [lrange $regs 0 1]} {return 0}
    set p 0
    foreach kd [split $kinds ""] {
        if {[lindex $regs $p] ni [dict get $::KINDS $kd]} {return 0}
        incr p
    }
    return 1
}

set rows {}
proc add {name kinds regs vals} {
    global rows
    while {[llength $regs] < 3} {lappend regs 0}
    lassign $regs a b c
    lassign $vals i j k
    lappend rows [list $name $a $b $c $i $j $k [formtext $name $a $b $c $i $j $k]]
}

if {$mode eq "table"} {
    foreach f $FORMS {
        lassign $f name kinds edges
        set base [fixed_regs $kinds]
        # Each register in each place.
        set p 0
        foreach kd [split $kinds ""] {
            foreach r [dict get $KINDS $kd] {
                set regs $base
                lset regs $p $r
                if {[valid $name $kinds $regs]} {add $name $kinds $regs [lindex $edges 0]}
            }
            incr p
        }
        # Each edge value with the fixed registers.
        foreach v [lrange $edges 1 end] {
            if {[valid $name $kinds $base]} {add $name $kinds $base $v}
        }
    }
} else {
    expr {srand($total)}
    set names [lsort [lmap f $FORMS {lindex $f 0}]]
    while {[llength $rows] < $total} {
        set name [rchoice $names]
        foreach f $FORMS {if {[lindex $f 0] eq $name} break}
        lassign $f - kinds - rval
        set regs [lmap kd [split $kinds ""] {rchoice [dict get $KINDS $kd]}]
        if {![valid $name $kinds $regs]} continue
        add $name $kinds $regs [eval $rval]
    }
}

set s [open $work/g.s w]
puts -nonewline $s ".text\n"
set n 0
foreach row $rows {
    puts -nonewline $s "g$n: [string map [list NEXT g[expr {$n + 1}]] [lindex $row 7]]\n"
    incr n
}
puts -nonewline $s "g[llength $rows]: nop\n"
close $s
exec zig cc -target aarch64-linux-gnu -c -x assembler $work/g.s -o $work/g.o 2>@stderr

set f [open $work/g.o rb]
set data [read $f]
close $f
binary scan $data @40wu shoff
binary scan $data @58sususu shentsize shnum shstrndx
set secs {}
for {set n 0} {$n < $shnum} {incr n} {
    binary scan $data @[expr {$shoff + $n * $shentsize}]iuiuwuwuwuwuiuiuwuwu name type flags addr off size link info align entsize
    lappend secs [list $name $type $flags $addr $off $size $link $info]
}
proc cstr {off} {
    global data
    set end [string first "\0" $data $off]
    return [encoding convertfrom utf-8 [string range $data $off $end-1]]
}
set shstr [lindex $secs $shstrndx 4]
foreach s $secs {
    if {[cstr [expr {$shstr + [lindex $s 0]}]] eq ".text"} {set text $s; break}
}
foreach s $secs {if {[lindex $s 1] == 2} {set symtab $s; break}}
set strtab [lindex $secs [lindex $symtab 6]]
set code [string range $data [lindex $text 4] [expr {[lindex $text 4] + [lindex $text 5] - 1}]]
set pos {}
for {set off [lindex $symtab 4]} {$off < [lindex $symtab 4] + [lindex $symtab 5]} {incr off 24} {
    binary scan $data @${off}iucucusuwuwu name_off info other shndx value size
    set nm [cstr [expr {[lindex $strtab 4] + $name_off}]]
    if {[regexp {^g(\d+)$} $nm - num]} {dict set pos [scan $num %d] $value}
}
proc bytes_of {n} {
    global code pos
    binary scan [string range $code [dict get $pos $n] [expr {[dict get $pos [expr {$n + 1}]] - 1}]] H* hex
    return $hex
}

if {$mode eq "random"} {
    set out [open $work/rows.txt w]
    set n 0
    foreach row $rows {
        puts -nonewline $out "[join [lrange $row 0 6] { }] [bytes_of $n]\n"
        incr n
    }
    close $out
    puts stderr "random rows: [llength $rows]"
    exit 0
}

set out {}
lappend out "//! The words of `zig cc` for each instruction form of `a64.zig`.\n"
lappend out "//!\n"
lappend out "//! tools/jit/jit-asm-golden.tcl --arch aarch64 writes this file. Do not\n"
lappend out "//! change it by hand.\n"
lappend out "//!\n"
lappend out "//! Copyright (c) 2026 Jeremy Collins"
lappend out "//! SPDX-License-Identifier: BSD-2-Clause\n\n"
lappend out "const Row = @import(\"a64.zig\").Row;\n\n"
lappend out "pub const rows = \[_\]Row\{\n"
set n 0
foreach row $rows {
    lassign [lrange $row 0 6] f a b c i j k
    set parts [list ".f = .$f"]
    foreach {nm v} [list a $a b $b c $c i $i j $j k $k] {
        if {$v != 0} {lappend parts ".$nm = $v"}
    }
    binary scan [string range $code [dict get $pos $n] [expr {[dict get $pos [expr {$n + 1}]] - 1}]] cu* bs
    lappend parts ".bytes = \"[join [lmap v $bs {format {\x%02x} $v}] {}]\""
    lappend out "    .\{ [join $parts {, }] \},\n"
    incr n
}
lappend out "\};\n"
set o [open $work/a64_golden.zig w]
puts -nonewline $o [join $out ""]
close $o
puts stderr "rows: [llength $rows]"
