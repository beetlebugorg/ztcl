# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Downloads the four IDX files of MNIST into data/mnist. The folder data/
# is not in git. The request has a plain user agent and no other data.
# It starts curl and gzip.
#
#   ztcl --allow file,channels,exec --tclsh get-mnist.tcl

set dir [file join [file dirname [file normalize [info script]]] data mnist]
file mkdir $dir
set bases {https://storage.googleapis.com/cvdf-datasets/mnist https://ossci-datasets.s3.amazonaws.com/mnist}
foreach f {train-images-idx3-ubyte train-labels-idx1-ubyte t10k-images-idx3-ubyte t10k-labels-idx1-ubyte} {
    set path [file join $dir $f]
    if {[file exists $path]} continue
    foreach base $bases {
        if {![catch {exec curl -fsSL -A curl --max-time 120 -o $path.gz $base/$f.gz}]} {
            exec gzip -d $path.gz
            break
        }
    }
    if {![file exists $path]} {
        puts stderr "cannot download $f"
        exit 1
    }
}
foreach f [lsort [glob -directory $dir *]] {
    puts [format {%-24s %d} [file tail $f] [file size $f]]
}
