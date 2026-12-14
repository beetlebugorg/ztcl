# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Makes the golden table of the AVR assembler (src/avr/enc.zig).
#
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/avr/enc-golden.tcl          writes src/avr/enc_golden.zig
#   ... tools/avr/enc-golden.tcl --check   fails when the file differs
#
# The tool writes each form of enc.zig with no relative field, with each
# legal register in each register place and each edge value of each
# immediate, to an assembly file. `zig cc -target avr-freestanding-none
# -mcpu=atmega2560 -c` assembles it, and `zig objcopy -O binary` gives
# the bytes. The tool splits the bytes by the size of each form and
# writes a Zig table. The unit test of the assembler encodes each row
# and compares the bytes. The assembler of zig cc leaves a relocation in
# place of the field of a relative branch, so `rjmp`, `rcall`, `brbs`,
# and `brbc` have tests of their own in enc.zig.

source [file join [file dirname [file dirname [file normalize [info script]]]] lib run.tcl]
set root [file dirname [file dirname [file dirname [file normalize [info script]]]]]
set out [file join $root src avr enc_golden.zig]
set check [expr {[lindex $argv 0] eq "--check"}]
set work [run::tmpdir ztcl-avr-golden]

proc range {lo hi {step 1}} {
    set l {}
    for {set i $lo} {$i <= $hi} {incr i $step} {lappend l $i}
    return $l
}
set ALL [range 0 31]
set HI [range 16 31]

# Each row is {form a b k text}.
set rows {}
proc row {f a b k text} {lappend ::rows [list $f $a $b $k $text]}

# Two register places: each register in place a with b fixed, then in b.
proc pair {forms ra rb fixa fixb} {
    foreach f $forms {
        set m [string trimleft $f @\"]
        set m [string trimright $m \"]
        foreach a $ra {row $f $a $fixb 0 "$m r$a, r$fixb"}
        foreach b $rb {row $f $fixa $b 0 "$m r$fixa, r$b"}
    }
}
pair {add adc sub sbc @"and" @"or" eor mov cp cpc cpse mul} $ALL $ALL 3 17
pair {muls} $HI $HI 17 30
pair {mulsu fmul fmuls fmulsu} [range 16 23] [range 16 23] 17 22
pair {movw} [range 0 30 2] [range 0 30 2] 2 28

set KS {0 1 15 16 171 255}
foreach f {ldi cpi subi sbci andi ori} {
    foreach a $HI {row $f $a 0 171 "$f r$a, 171"}
    foreach k $KS {row $f 20 0 $k "$f r20, $k"}
}
foreach f {com neg swap inc dec asr lsr ror push pop} {
    foreach a $ALL {row $f $a 0 0 "$f r$a"}
}
# The pointer forms: {form mnemonic pointer registers that are undefined}.
foreach {f m p bad} {
    lpm_z lpm Z {} lpm_zp lpm Z+ {30 31} elpm_z elpm Z {} elpm_zp elpm Z+ {30 31}
    ld_x ld X {} ld_xp ld X+ {26 27} ld_mx ld -X {26 27}
    ld_yp ld Y+ {28 29} ld_my ld -Y {28 29} ld_zp ld Z+ {30 31} ld_mz ld -Z {30 31}
    st_x st X {} st_xp st X+ {26 27} st_mx st -X {26 27}
    st_yp st Y+ {28 29} st_my st -Y {28 29} st_zp st Z+ {30 31} st_mz st -Z {30 31}
} {
    foreach a $ALL {
        if {$a in $bad} continue
        if {$m eq "st"} {row $f $a 0 0 "st $p, r$a"} else {row $f $a 0 0 "$m r$a, $p"}
    }
}
foreach f {adiw sbiw} {
    foreach a {24 26 28 30} {row $f $a 0 33 "$f r$a, 33"}
    foreach k {0 1 15 16 32 48 63} {row $f 26 0 $k "$f r26, $k"}
}
foreach {f p} {ldd_y Y ldd_z Z std_y Y std_z Z} {
    set m [string range $f 0 2]
    foreach a $ALL {
        if {$m eq "std"} {row $f $a 0 37 "std $p+37, r$a"} else {row $f $a 0 37 "ldd r$a, $p+37"}
    }
    foreach k {0 1 7 8 16 24 32 63} {
        if {$m eq "std"} {row $f 5 0 $k "std $p+$k, r5"} else {row $f 5 0 $k "ldd r5, $p+$k"}
    }
}
foreach f {lds sts} {
    foreach a $ALL {
        if {$f eq "sts"} {row $f $a 0 4660 "sts 4660, r$a"} else {row $f $a 0 4660 "lds r$a, 4660"}
    }
    foreach k {0 255 256 8703 65535} {
        if {$f eq "sts"} {row $f 7 0 $k "sts $k, r7"} else {row $f 7 0 $k "lds r7, $k"}
    }
}
foreach f {in out} {
    foreach a $ALL {
        if {$f eq "out"} {row $f $a 0 42 "out 42, r$a"} else {row $f $a 0 42 "in r$a, 42"}
    }
    foreach k {0 1 15 16 32 48 63} {
        if {$f eq "out"} {row $f 9 0 $k "out $k, r9"} else {row $f 9 0 $k "in r9, $k"}
    }
}
foreach f {sbi cbi sbic sbis} {
    foreach k [range 0 31] {row $f 0 5 $k "$f $k, 5"}
    foreach b [range 0 7] {row $f 0 $b 21 "$f 21, $b"}
}
foreach f {bld bst sbrc sbrs} {
    foreach a $ALL {row $f $a 6 0 "$f r$a, 6"}
    foreach b [range 0 7] {row $f 12 $b 0 "$f r12, $b"}
}
foreach f {bset bclr} {
    foreach b [range 0 7] {row $f 0 $b 0 "$f $b"}
}
foreach f {nop ret reti sleep @"break" wdr ijmp eijmp icall eicall lpm elpm spm} {
    set m [string trim $f @\"]
    row $f 0 0 0 $m
}
# jmp and call take a byte address in the text and a word address in k.
foreach f {jmp call} {
    foreach k {0 1 0x1234 0xffff 0x10000 0x1ffff 0x20000 0x3fffff} {
        set k [expr {$k}]
        row $f 0 0 $k "$f [expr {$k * 2}]"
    }
}

set two {lds sts jmp call}
set s [open $work/t.s w]
foreach r $rows {puts $s [lindex $r 4]}
close $s
exec zig cc -target avr-freestanding-none -mcpu=atmega2560 -c $work/t.s -o $work/t.o 2>@1
exec zig objcopy -O binary $work/t.o $work/t.bin
set data [run::readBinary $work/t.bin]

set o [open $work/enc_golden.zig w]
puts $o {//! The bytes of `zig cc` for each form of `enc.zig` with no relative
//! field.
//!
//! tools/avr/enc-golden.tcl writes this file. Do not change it by hand.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const Row = @import("enc.zig").Row;
}
puts $o "pub const rows = \[_\]Row\{"
set at 0
foreach r $rows {
    lassign $r f a b k
    set n [expr {$f in $two ? 4 : 2}]
    binary scan [string range $data $at [expr {$at + $n - 1}]] cu* bytes
    incr at $n
    set esc [join [lmap x $bytes {format {\x%02x} $x}] ""]
    set fields ".f = .$f"
    if {$a} {append fields ", .a = $a"}
    if {$b} {append fields ", .b = $b"}
    if {$k} {append fields ", .k = $k"}
    puts $o "    .{ $fields, .bytes = \"$esc\" },"
}
puts -nonewline $o "};\n"
close $o
if {$at != [string length $data]} {
    puts stderr "the object has [string length $data] bytes, and the rows have $at"
    file delete -force $work
    exit 1
}
puts stderr "rows: [llength $rows]"
set code 0
if {$check} {
    if {[run::readBinary $work/enc_golden.zig] eq [run::readBinary $out]} {
        puts "golden table: same"
    } else {
        puts "golden table: DIFFERS"
        set code 1
    }
} else {
    file copy -force $work/enc_golden.zig $out
    puts "wrote $out"
}
file delete -force $work
exit $code
