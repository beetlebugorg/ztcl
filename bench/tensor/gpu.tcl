# The speed of matmul on the GPU and on the CPU, in GFLOP/s
# (docs/dev/tensor-gpu.md). Run it with a runner of -Dgpu=true:
#
#   zig-out/bin/ztcl --allow gpu,clock --gpu-memory 4000000000 \
#       --tensor-threads 8 bench/tensor/gpu.tcl
#
# Each line has the size N of the square matrices, the precision, the
# GFLOP/s, and the speedup over the CPU at the count of threads of
# --tensor-threads. A size above 2048 skips the CPU.
#
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

package require ztcl::tensor
namespace path ::ztcl::tensor

proc gflops {n reps us} {
    expr {2.0 * $n * $n * $n * $reps / $us / 1000.0}
}

if {![gpu available]} {
    puts "no GPU: [dict get [gpu info] reason]"
    exit 1
}
set info [gpu info]
puts "[dict get $info name], compute capability [dict get $info cc], driver [dict get $info driver]"
foreach n {512 1024 2048 4096} {
    set a [randn [list $n $n] -seed 1]
    set b [randn [list $n $n] -seed 2]
    set cpu 0
    if {$n <= 2048} {
        set reps [expr {$n <= 512 ? 4 : 1}]
        set t0 [clock microseconds]
        for {set i 0} {$i < $reps} {incr i} { matmul $a $b }
        set cpu [gflops $n $reps [expr {[clock microseconds] - $t0}]]
        puts [format "%5d  cpu   %9.1f GFLOP/s" $n $cpu]
    }
    set ga [to gpu $a]
    set gb [to gpu $b]
    foreach p {fp32 fma bf16 fp16} {
        gpu configure -matmul $p
        # The first call loads the module of the kernel.
        matmul $ga $gb
        gpu sync
        set reps [expr {max(3, 2 * 4096 / $n)}]
        set t0 [clock microseconds]
        for {set i 0} {$i < $reps} {incr i} { set c [matmul $ga $gb] }
        gpu sync
        set g [gflops $n $reps [expr {[clock microseconds] - $t0}]]
        set speed [expr {$cpu > 0 ? [format "%.0fx" [expr {$g / $cpu}]] : "-"}]
        puts [format "%5d  %-5s %9.1f GFLOP/s  %s" $n $p $g $speed]
    }
}
gpu configure -matmul fp32
