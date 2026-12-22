# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Makes the golden table of the x86-64 or the AArch64 assembler of the JIT.
#
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/jit/jit-asm-golden.tcl            writes src/jit/x64_golden.zig
#   ... tools/jit/jit-asm-golden.tcl --check    fails when the file differs
#   ... tools/jit/jit-asm-golden.tcl --random N checks N random instructions
#   ... tools/jit/jit-asm-golden.tcl --arch aarch64 [--check | --random N]
#                                           the same for src/jit/a64.zig and
#                                           src/jit/a64_golden.zig
#
# The tool writes each instruction form of src/jit/x64.zig, with each
# register in each operand place and each displacement and immediate of
# a fixed edge set, to an assembly file. `zig cc -c` assembles it. The
# tool reads the bytes of each row from the symbols of the object file
# and writes a Zig table. The unit test of the assembler encodes each
# row and compares the bytes.
#
# With --random N, the tool makes N random instructions of the same
# forms, with random registers, displacements, and immediates in the
# range of each field. `zig cc -c` assembles them, and
# `zig build jit-fuzz -- --asm FILE` encodes each one with x64.zig and
# compares the bytes. The exit code is 1 when a row differs. The rows
# depend on N: the same N gives the same rows in one runner.
#
# With --arch aarch64, `zig cc -target aarch64-linux-gnu` assembles the
# forms of a64.zig, so the check runs on any host. Each AArch64 row has
# the fields `a b c i j k`: three register numbers (0 to 30, 31 for
# `sp`, 32 for the zero register), an offset or an immediate, a shift,
# and an operation, a size, or a condition. No row uses `x18`. The rows
# of AArch64 come from tools/jit/jit-asm-a64.tcl.

source [file join [file dirname [file dirname [file normalize [info script]]]] lib run.tcl]
set here [file dirname [file dirname [file normalize [info script]]]]
set root [file dirname $here]
set arch x86_64
if {[lindex $argv 0] eq "--arch"} {
    if {[llength $argv] < 2} {puts stderr "--arch needs x86_64 or aarch64"; exit 1}
    set arch [lindex $argv 1]
    set argv [lrange $argv 2 end]
}
set out [file join $root src jit x64_golden.zig]
set check [expr {[lindex $argv 0] eq "--check"}]
set work [run::tmpdir ztcl-golden]
proc finish {code} {
    file delete -force $::work
    exit $code
}
proc cmpFiles {a b} {
    expr {[run::readBinary $a] eq [run::readBinary $b]}
}
proc finishTable {name out} {
    if {$::check} {
        if {[cmpFiles $::work/$name $out]} {
            puts "golden table: same"
        } else {
            puts "golden table: DIFFERS"
            finish 1
        }
    } else {
        file copy -force $::work/$name $out
        puts "wrote $out"
    }
    finish 0
}

if {$arch eq "aarch64"} {
    set out [file join $root src jit a64_golden.zig]
    set mode table
    set n 0
    if {[lindex $argv 0] eq "--random"} {
        set mode random
        if {[llength $argv] < 2} {puts stderr "--random needs a count"; finish 1}
        set n [lindex $argv 1]
    }
    if {[run::inherit [info nameofexecutable] --allow file,channels,exec --tclsh [file join $here jit jit-asm-a64.tcl] $work $mode $n] != 0} {finish 1}
    if {$mode eq "random"} {
        cd $root
        finish [run::inherit zig build jit-fuzz -- --asm-a64 $work/rows.txt]
    }
    finishTable a64_golden.zig $out
}

set r64 {rax rcx rdx rbx rsp rbp rsi rdi r8 r9 r10 r11 r12 r13 r14 r15}
set r32 {eax ecx edx ebx esp ebp esi edi r8d r9d r10d r11d r12d r13d r14d r15d}
set r8 {al cl dl bl spl bpl sil dil r8b r9b r10b r11b r12b r13b r14b r15b}
set xmm {}
for {set i 0} {$i < 16} {incr i} {lappend xmm xmm$i}
set alus {{add 0} {or 1} {and 4} {sub 5} {xor 6} {cmp 7}}
set conds {o no b ae e ne be a s ns p np l ge le g}
set sses {{addsd 0x58} {mulsd 0x59} {subsd 0x5C} {divsd 0x5E}}
set sses [lmap s $sses {list [lindex $s 0] [expr [lindex $s 1]]}]

proc mem {b d} {
    # No `format %d`: ztcl prints 2147483648 as -2147483648 with it.
    return "\[[lindex $::r64 $b] [expr {$d >= 0 ? "+" : "-"}] [expr {abs($d)}]\]"
}
# The kinds of each form: r a register, d a displacement, i an imm32, j an
# imm8, a an ALU, c a condition, s an SSE operation.
set kindsOf {
    mov_rr64 rr mov_rr32 rr movzx_rr8 rr test_rr32 rr imul_rr64 rr movapd rr ucomisd rr cvtsi2sd rr movq_xr rr movq_rx rr punpcklqdq rr
    alu_rr64 rra sse rrs
    mov_rm64 rrd mov_rm32 rrd movzx_rm8 rrd movsxd_rm rrd lea rrd imul_rm64 rrd movsd_xm rrd alu_rm64 rrda alu_rm32 rrda
    mov_mr64 rrd mov_mr32 rrd mov_mr8 rrd movsd_mx rrd movups_mx rrd
    mov_mi64 rdi mov_mi32 rdi alu_mi64 rdia alu_mi32 rdia mov_mi8 rdj cmp_mi8 rdj test_mi8 rdj
    inc_m64 rd dec_m64 rd jmp_m rd call_m rd
    mov_ri32 ri and_ri32 ri alu_ri64 ria alu_ri32 ria imul_rri64 rri
    neg_r64 r idiv_r64 r div_r32 r jmp_r64 r call_r64 r push r pop r setcc rc jcc c
    jmp_rel32 {} cqo {} ret {} int3 {} ud2 {} nop {}
}
# The text of an instruction form. K is the index of the operation.
proc text {f a b d i k} {
    global r64 r32 r8 xmm alus sses conds
    set A64 [lindex $r64 $a]; set B64 [lindex $r64 $b]
    set A32 [lindex $r32 $a]; set B32 [lindex $r32 $b]
    set B8 [lindex $r8 $b]
    set AX [lindex $xmm $a]; set BX [lindex $xmm $b]
    switch -- $f {
        mov_rr64 {return "mov $A64, $B64"}
        mov_rr32 {return "mov $A32, $B32"}
        movzx_rr8 {return "movzx $A32, $B8"}
        test_rr32 {return "test $A32, $B32"}
        imul_rr64 {return "imul $A64, $B64"}
        imul_rri64 {return "imul $A64, $B64, $i"}
        movapd {return "movapd $AX, $BX"}
        ucomisd {return "ucomisd $AX, $BX"}
        cvtsi2sd {return "cvtsi2sd $AX, $B64"}
        movq_xr {return "movq $AX, $B64"}
        movq_rx {return "movq $A64, $BX"}
        punpcklqdq {return "punpcklqdq $AX, $BX"}
        alu_rr64 {return "[lindex $alus $k 0] $A64, $B64"}
        sse {return "[lindex $sses $k 0] $AX, $BX"}
        mov_rm64 {return "mov $A64, qword ptr [mem $b $d]"}
        mov_rm32 {return "mov $A32, dword ptr [mem $b $d]"}
        movzx_rm8 {return "movzx $A32, byte ptr [mem $b $d]"}
        movsxd_rm {return "movsxd $A64, dword ptr [mem $b $d]"}
        lea {return "lea $A64, [mem $b $d]"}
        imul_rm64 {return "imul $A64, qword ptr [mem $b $d]"}
        movsd_xm {return "movsd $AX, qword ptr [mem $b $d]"}
        alu_rm64 {return "[lindex $alus $k 0] $A64, qword ptr [mem $b $d]"}
        alu_rm32 {return "[lindex $alus $k 0] $A32, dword ptr [mem $b $d]"}
        mov_mr64 {return "mov qword ptr [mem $a $d], $B64"}
        mov_mr32 {return "mov dword ptr [mem $a $d], $B32"}
        mov_mr8 {return "mov byte ptr [mem $a $d], $B8"}
        movsd_mx {return "movsd qword ptr [mem $a $d], $BX"}
        movups_mx {return "movups xmmword ptr [mem $a $d], $BX"}
        mov_mi64 {return "mov qword ptr [mem $a $d], $i"}
        mov_mi32 {return "mov dword ptr [mem $a $d], $i"}
        alu_mi64 {return "[lindex $alus $k 0] qword ptr [mem $a $d], $i"}
        alu_mi32 {return "[lindex $alus $k 0] dword ptr [mem $a $d], $i"}
        mov_mi8 {return "mov byte ptr [mem $a $d], $i"}
        cmp_mi8 {return "cmp byte ptr [mem $a $d], $i"}
        test_mi8 {return "test byte ptr [mem $a $d], $i"}
        inc_m64 {return "inc qword ptr [mem $a $d]"}
        dec_m64 {return "dec qword ptr [mem $a $d]"}
        jmp_m {return "jmp qword ptr [mem $a $d]"}
        call_m {return "call qword ptr [mem $a $d]"}
        mov_ri32 {return "mov $A32, $i"}
        and_ri32 {return "and $A32, $i"}
        alu_ri64 {return "[lindex $alus $k 0] $A64, $i"}
        alu_ri32 {return "[lindex $alus $k 0] $A32, $i"}
        neg_r64 {return "neg $A64"}
        idiv_r64 {return "idiv $A64"}
        div_r32 {return "div $A32"}
        jmp_r64 {return "jmp $A64"}
        call_r64 {return "call $A64"}
        push {return "push $A64"}
        pop {return "pop $A64"}
        setcc {return "set[lindex $conds $k] [lindex $r8 $a]"}
        jcc {return "{disp32} j[lindex $conds $k] NEXT"}
        jmp_rel32 {return "{disp32} jmp NEXT"}
        default {return $f}
    }
}
# The rows: a list of {fields text}, where the fields are the form and the
# values a b d i k that the table keeps (k is the number of the ALU and
# SSE operation of x64.zig).
set rows {}
proc add {f text a b d i kf} {lappend ::rows [list [list $f $a $b $d $i $kf] $text]}
# Row of an index K of the operation.
proc addForm {f a b d i k} {
    set kinds [dict get $::kindsOf $f]
    if {[string first a $kinds] >= 0} {
        set kf [lindex $::alus $k 1]
    } elseif {[string first s $kinds] >= 0} {
        set kf [lindex $::sses $k 1]
    } else {
        set kf $k
    }
    add $f [text $f $a $b $d $i $k] $a $b $d $i $kf
}

# Assembles the rows with zig cc, and gives the list of the bytes (hex) of each row.
proc assemble {name} {
    set s [open $::work/$name.s w]
    puts $s ".intel_syntax noprefix\n.text"
    set n 0
    foreach row $::rows {
        puts $s "g$n: [string map [list NEXT g[expr {$n + 1}]] [lindex $row 1]]"
        incr n
    }
    puts $s "g$n: nop"
    close $s
    exec zig cc -target x86_64-linux-gnu -c -x assembler $::work/$name.s -o $::work/$name.o >@stdout 2>@stderr
    set data [run::readBinary $::work/$name.o]
    binary scan $data @40wu shoff
    binary scan $data @58sususu shentsize shnum shstrndx
    set secs {}
    for {set s 0} {$s < $shnum} {incr s} {
        binary scan $data @[expr {$shoff + $s * $shentsize}]iuiuwuwuwuwuiuiuwuwu nm type flags addr off size link info align entsize
        lappend secs [list $nm $type $flags $addr $off $size $link $info $align $entsize]
    }
    # The name of a section.
    set strsec [lindex $secs $shstrndx]
    foreach sec $secs {
        set base [lindex $strsec 4]
        set start [expr {$base + [lindex $sec 0]}]
        set end [string first \0 $data $start]
        if {[string range $data $start [expr {$end - 1}]] eq ".text"} {set text $sec}
        if {[lindex $sec 1] == 2} {set symtab $sec}
    }
    set strtab [lindex $secs [lindex $symtab 6]]
    set code [string range $data [lindex $text 4] [expr {[lindex $text 4] + [lindex $text 5] - 1}]]
    set pos [dict create]
    set symStart [lindex $symtab 4]
    for {set off $symStart} {$off < $symStart + [lindex $symtab 5]} {incr off 24} {
        binary scan $data @${off}iucucsuwuwu nameOff info other shndx value size
        set start [expr {[lindex $strtab 4] + $nameOff}]
        set end [string first \0 $data $start]
        set sym [string range $data $start [expr {$end - 1}]]
        if {[regexp {^g([0-9]+)$} $sym - num]} {dict set pos [scan $num %d] $value}
    }
    set res {}
    set n 0
    foreach row $::rows {
        set from [dict get $pos $n]
        set to [dict get $pos [expr {$n + 1}]]
        binary scan [string range $code $from [expr {$to - 1}]] H* hex
        lappend res $hex
        incr n
    }
    return $res
}

if {[lindex $argv 0] eq "--random"} {
    if {[llength $argv] < 2} {puts stderr "--random needs a count"; finish 1}
    set total [lindex $argv 1]
    expr {srand($total)}
    proc rnd {n} {expr {int(rand() * $n)}}
    proc i32 {} {
        switch [rnd 4] {
            0 {lindex {0 1 -1 127 128 -128 -129 2147483647 -2147483648} [rnd 9]}
            1 {expr {[rnd 256] - 128}}
            2 {expr {[rnd 8192] - 4096}}
            default {expr {[rnd 4294967296] - 2147483648}}
        }
    }
    set names [lsort [dict keys $kindsOf]]
    for {set n 0} {$n < $total} {incr n} {
        set f [lindex $names [rnd [llength $names]]]
        set kinds [dict get $kindsOf $f]
        set a [expr {[string first r $kinds] >= 0 ? [rnd 16] : 0}]
        set cnt [expr {[llength [regexp -all -inline r $kinds]]}]
        set b [expr {$cnt == 2 ? [rnd 16] : 0}]
        set d [expr {[string first d $kinds] >= 0 ? [i32] : 0}]
        set i 0
        if {[string first i $kinds] >= 0} {set i [i32]} elseif {[string first j $kinds] >= 0} {set i [expr {[rnd 256] - 128}]}
        set k 0
        if {[string first a $kinds] >= 0} {set k [rnd [llength $alus]]}
        if {[string first c $kinds] >= 0} {set k [rnd 16]}
        if {[string first s $kinds] >= 0} {set k [rnd [llength $sses]]}
        addForm $f $a $b $d $i $k
    }
    set bytes [assemble r]
    set o [open $work/rows.txt w]
    foreach row $rows hex $bytes {
        lassign [lindex $row 0] f a b d i kf
        puts $o "$f $a $b $d $i $kf $hex"
    }
    close $o
    puts stderr "random rows: [llength $rows]"
    cd $root
    finish [run::inherit zig build jit-fuzz -- --asm $work/rows.txt]
}

set disps {0 1 -1 127 128 -128 -129 2147483647}
set imms $disps
set imm8s {0 1 -1 127 -128}
for {set a 0} {$a < 32} {incr a} {
    # Each register in the first place, then each in the second place.
    if {$a < 16} {set a_ $a; set b_ 1} else {set a_ 2; set b_ [expr {$a - 16}]}
    foreach f {mov_rr64 mov_rr32 movzx_rr8 test_rr32 imul_rr64 movapd ucomisd cvtsi2sd movq_xr movq_rx punpcklqdq} {
        addForm $f $a_ $b_ 0 0 0
    }
    for {set k 0} {$k < [llength $alus]} {incr k} {addForm alu_rr64 $a_ $b_ 0 0 $k}
    for {set k 0} {$k < [llength $sses]} {incr k} {addForm sse $a_ $b_ 0 0 $k}
}
# Each register with a fixed memory operand, then each base with each displacement.
set regmem {}
for {set a 0} {$a < 16} {incr a} {lappend regmem [list $a 3 8]}
for {set b 0} {$b < 16} {incr b} {foreach d $disps {lappend regmem [list 1 $b $d]}}
foreach t $regmem {
    lassign $t a b d
    foreach f {mov_rm64 mov_rm32 movzx_rm8 movsxd_rm lea imul_rm64 movsd_xm} {addForm $f $a $b $d 0 0}
    for {set k 0} {$k < [llength $alus]} {incr k} {
        addForm alu_rm64 $a $b $d 0 $k
        addForm alu_rm32 $a $b $d 0 $k
    }
    # The store forms: memory first.
    foreach f {mov_mr64 mov_mr32 mov_mr8 movsd_mx movups_mx} {addForm $f $a $b $d 0 0}
}
proc memimm {vals} {
    set res {}
    for {set b 0} {$b < 16} {incr b} {foreach d $::disps {lappend res [list $b $d [lindex $vals 1]]}}
    foreach i $vals {lappend res [list 3 0 $i]}
    return $res
}
foreach t [memimm $imms] {
    lassign $t b d i
    addForm mov_mi64 $b 0 $d $i 0
    addForm mov_mi32 $b 0 $d $i 0
    for {set k 0} {$k < [llength $alus]} {incr k} {
        addForm alu_mi64 $b 0 $d $i $k
        addForm alu_mi32 $b 0 $d $i $k
    }
}
foreach t [memimm $imm8s] {
    lassign $t b d i
    foreach f {mov_mi8 cmp_mi8 test_mi8} {addForm $f $b 0 $d $i 0}
}
for {set b 0} {$b < 16} {incr b} {
    foreach d $disps {
        foreach f {inc_m64 dec_m64 jmp_m call_m} {addForm $f $b 0 $d 0 0}
    }
}
for {set a 0} {$a < 16} {incr a} {
    foreach i $imms {
        addForm mov_ri32 $a 0 0 $i 0
        addForm and_ri32 $a 0 0 $i 0
        for {set k 0} {$k < [llength $alus]} {incr k} {
            addForm alu_ri64 $a 0 0 $i $k
            addForm alu_ri32 $a 0 0 $i $k
        }
    }
}
for {set a 0} {$a < 32} {incr a} {
    # Each register in each place, with each immediate.
    if {$a < 16} {set a_ $a; set b_ 1} else {set a_ 2; set b_ [expr {$a - 16}]}
    foreach i $imms {addForm imul_rri64 $a_ $b_ 0 $i 0}
}
for {set a 0} {$a < 16} {incr a} {
    foreach f {neg_r64 idiv_r64 div_r32 jmp_r64 call_r64 push pop} {addForm $f $a 0 0 0 0}
    for {set k 0} {$k < 16} {incr k} {addForm setcc $a 0 0 0 $k}
}
for {set k 0} {$k < 16} {incr k} {addForm jcc 0 0 0 0 $k}
addForm jmp_rel32 0 0 0 0 0
foreach f {cqo ret int3 ud2 nop} {addForm $f 0 0 0 0 0}

set bytes [assemble g]
set o [open $work/x64_golden.zig w]
fconfigure $o -translation lf
puts -nonewline $o "//! The bytes of `zig cc` for each instruction form of `x64.zig`.\n//!\n//! tools/jit/jit-asm-golden.tcl writes this file. Do not change it by hand.\n//!\n//! Copyright (c) 2026 Jeremy Collins\n//! SPDX-License-Identifier: BSD-2-Clause\n\nconst Row = @import(\"x64.zig\").Row;\n\npub const rows = \[_\]Row{\n"
foreach row $rows hex $bytes {
    lassign [lindex $row 0] f a b d i k
    set parts [list ".f = .$f"]
    if {$a} {lappend parts ".a = $a"}
    if {$b} {lappend parts ".b = $b"}
    if {$d} {lappend parts ".d = $d"}
    if {$i} {lappend parts ".i = $i"}
    if {$k} {lappend parts ".k = $k"}
    lappend parts ".bytes = \"[regsub -all {..} $hex {\\x&}]\""
    puts -nonewline $o "    .{ [join $parts {, }] },\n"
}
puts -nonewline $o "};\n"
close $o
puts stderr "rows: [llength $rows]"
finishTable x64_golden.zig $out
