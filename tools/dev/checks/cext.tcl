# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The checks of the area cext: the C packages of Tcl in the `ztcl` program and in
# wasm, the kit of libztcl, and the wasm engine with the spec tests
# (docs/dev/dev-tool.md). The check of the C packages in wasm builds
# zig-out/lib/ztcl-host.wasm with C packages, so it is the last check.

namespace eval dev::check {

# The C packages of tests/cext/ build against the stubs and load in a
# runner with -Dcext. The coverage of the C API is a metric.
check cext cext -needs tclsh8.6 {
    set d [file join [env DEV_RUN] cext]
    zig build install test-cext-native -Dcext=true -p $d
    # The packages build with the headers of Tcl 8.6 and run beside
    # tclsh 8.6, so the `ztcl` program of the comparison has the C API
    # of 8.6: the default of libztcl is 9.1 (#1505).
    set d86 [file join [env DEV_RUN] cext86]
    zig build install -Dcext=true -Dtcl-api=8.6 -p $d86
    sh -cases TCLSH=tclsh8.6 [shellQuote [runner]] --allow file,channels,exec,env --tclsh tools/cext/check.tcl $d86/bin/ztcl
    set out [ztcl tools/cext/coverage.tcl]
    if {[regexp {native (\d+) of (\d+), WebAssembly (\d+)} $out - n all w]} {
        metric native $n "" -better high
        metric wasm $w "" -better high
        metric api $all
    }
}

# The kits of libztcl, 9.1 and 8.6: a C program and an extension link
# with each and run, and tclsh 8.6 with the kit of 8.6. A C program runs
# on the library of each level of `zig build libztcl-all` (ztcl#1904).
check libztcl cext -needs tclsh8.6 {
    set run [env DEV_RUN]
    zig build libztcl-all --prefix $run/levels
    sh -cases [shellQuote [runner]] --allow file,channels,exec,env --tclsh tools/libztcl/levels.tcl $run/levels
    # The kit of 8.6, with a ztcl of 8.6 and the tclsh of the host.
    zig build install -Dcext=true -Dtcl-api=8.6 -p $run/kit-ztcl
    zig build libztcl -Dtcl-api=8.6
    sh -cases TCLSH=tclsh8.6 [shellQuote [runner]] --allow file,channels,exec,env --tclsh tools/libztcl/check.tcl
    sh -cases TCLSH=tclsh8.6 [shellQuote [runner]] --allow file,channels,exec,env --tclsh tools/libztcl/tclsh.tcl
    zig build libztcl -Dtcl-api=8.6 --prefix $run/kit
    # The examples of the pages of the Tcl C API, on Tcl and on libztcl.
    sh -cases LIBZTCL=$run/kit/lib [shellQuote [runner]] --allow file,channels,exec,env --tclsh tools/docs/capi-check.tcl
    sh -cases TCLSH=tclsh8.6 [shellQuote [runner]] --allow file,channels,exec,env --tclsh tools/libztcl/kit.tcl $run/kit $run/kit-ztcl/bin/ztcl
    # The kit of 9.1, the default, with a ztcl of 9.1.
    zig build install -Dcext=true -p $run/kit-ztcl9
    zig build libztcl --prefix $run/kit9
    sh -cases TCLSH=tclsh8.6 [shellQuote [runner]] --allow file,channels,exec,env --tclsh tools/libztcl/kit.tcl $run/kit9 $run/kit-ztcl9/bin/ztcl
    foreach f [glob -nocomplain $run/kit/lib/*] {
        if {[file isfile $f]} {metric size-[file tail $f] [expr {[file size $f] / 1024}] KiB}
    }
}

# The C tests of libztcl at the levels 8.6, 9.0, and 9.1.
check libztcl-c cext -needs cc {
    sh -cases sh tools/libztcl/size9.sh
}

# The cases of the delete of an interp on the real Tcl 8.6 of the host, so
# that the logs of tests/libztcl/deleted.c stay those of Tcl. The library
# is the one beside tclsh8.6, else the one that the linker finds.
check deleted-tcl cext -needs {cc tclsh8.6} {
    set exe [file join [env DEV_RUN] deleted-tcl]
    set lib [exec tclsh8.6 << {puts [file join [file dirname [file dirname [file normalize [info nameofexecutable]/.]]] lib]}]
    sh cc -DTCL86 -o [shellQuote $exe] tests/libztcl/deleted.c -L[shellQuote $lib] -Wl,-rpath,[shellQuote $lib] -ltcl8.6
    sh -cases [shellQuote $exe]
}

# bindgen writes include/ztcl.h and the Go and Rust bindings from the
# model of the C API (src/api/ztcl.zig) with no error. The files are not
# in git (ztcl#2365).
check bindgen cext {
    zig build bindgen
}

# The tests of the C API and of its Go and Rust bindings, on the library
# of `zig build embed`: tests/capi/api.c, bindings/go/ztcl/ztcl_test.go,
# and bindings/rust/ztcl/tests/.
check bindings cext -needs {cc go cargo} {
    zig build embed bindgen
    set inc [shellQuote [file normalize zig-out/include]]
    set lib [shellQuote [file normalize zig-out/lib]]
    set bin [shellQuote [file join [tmp capi] api]]
    sh "cc -Wall -I$inc tests/capi/api.c -L$lib -lztcl-embed -lm -lpthread -o $bin 2>&1 && $bin"
    sh "CGO_CFLAGS=-I$inc CGO_LDFLAGS=-L$lib go -C bindings/go test ./ztcl 2>&1"
    sh "ZTCL_LIB_DIR=$lib CARGO_TARGET_DIR=[shellQuote [tmp cargo]] cargo test -q --manifest-path bindings/rust/ztcl/Cargo.toml 2>&1"
}

# The wasm engine: the fuzzer and the programs of tests/wasm/ in C, Zig,
# and Go, against wasmtime where it is.
check wasm-engine cext {
    zig build wasm-fuzz -- -seed 1 -count 300
    sh -cases [shellQuote [runner]] --allow file,channels,exec,env --tclsh tests/wasm/run.tcl [shellQuote [file normalize [runner]]]
}

# The core tests of the WebAssembly spec, with and without the JIT.
check wasm-spec cext -needs wasm-tools {
    set d [file join [env DEV_RUN] wasm-spec]
    # The tests of WebAssembly 3.0: each file of test/core and of its
    # folders. A file of a folder gets the name of the folder as a
    # prefix, as gc-struct, and keeps no name of the core.
    set commit 281d7a72812a99624ab144b791c8349833ec2bb8
    step "fetch the spec at $commit"
    file delete -force $d
    sh git init -q $d
    sh git -C $d remote add origin https://github.com/WebAssembly/spec.git
    sh git -C $d fetch -q --depth 1 origin $commit
    sh git -C $d checkout -q FETCH_HEAD -- test/core
    step "convert the tests"
    set core $d/test/core
    set files [glob $core/*.wast]
    foreach dir [glob -type d $core/*] {
        lappend files {*}[glob -nocomplain $dir/*.wast]
    }
    foreach f [lsort $files] {
        set n [file rootname [file tail $f]]
        set dir [file dirname $f]
        if {$dir ne $core} {set n [file tail $dir]-$n}
        file mkdir $d/json/$n
        sh wasm-tools json-from-wast $f -o $d/json/$n/$n.json --wasm-dir $d/json/$n > /dev/null
    }
    # The wide arithmetic, from the repository of the proposal.
    set wide 93d0a5a7f5a2e09671fd1a6f1320d6af97a10b0a
    step "fetch the wide-arithmetic proposal at $wide"
    sh git init -q $d/wide
    sh git -C $d/wide remote add origin https://github.com/WebAssembly/wide-arithmetic.git
    sh git -C $d/wide fetch -q --depth 1 origin $wide
    sh git -C $d/wide checkout -q FETCH_HEAD -- test/core/wide-arithmetic.wast
    file mkdir $d/json/wide-arithmetic
    sh wasm-tools json-from-wast $d/wide/test/core/wide-arithmetic.wast -o $d/json/wide-arithmetic/wide-arithmetic.json --wasm-dir $d/json/wide-arithmetic > /dev/null
    # The threads, from the repository of the proposal: the files of
    # test/core/threads with the prefix threads-.
    set threads cc535ada1aa21cfaa3cabf3ac73b89acef78a0a0
    step "fetch the threads proposal at $threads"
    sh git init -q $d/threads
    sh git -C $d/threads remote add origin https://github.com/WebAssembly/threads.git
    sh git -C $d/threads fetch -q --depth 1 origin $threads
    sh git -C $d/threads checkout -q FETCH_HEAD -- test/core/threads
    foreach f [lsort [glob $d/threads/test/core/threads/*.wast]] {
        set n threads-[file rootname [file tail $f]]
        file mkdir $d/json/$n
        sh wasm-tools json-from-wast $f -o $d/json/$n/$n.json --wasm-dir $d/json/$n > /dev/null
    }
    # The stack switching, from the repository of the proposal: the
    # files of test/core/stack-switching and test/core/switch.wast, with
    # the prefix stack-switching-.
    set ss f0b43efd4952e6520592e4d601f2c271ea6cd659
    step "fetch the stack-switching proposal at $ss"
    sh git init -q $d/ss
    sh git -C $d/ss remote add origin https://github.com/WebAssembly/stack-switching.git
    sh git -C $d/ss fetch -q --depth 1 origin $ss
    sh git -C $d/ss checkout -q FETCH_HEAD -- test/core/stack-switching test/core/switch.wast
    foreach f [lsort [list {*}[glob $d/ss/test/core/stack-switching/*.wast] $d/ss/test/core/switch.wast]] {
        set n stack-switching-[file rootname [file tail $f]]
        file mkdir $d/json/$n
        sh wasm-tools json-from-wast $f -o $d/json/$n/$n.json --wasm-dir $d/json/$n > /dev/null
    }
    # The custom page sizes, from the repository of the proposal.
    set pages 61c873a1860acad2772539164f284cc5110f1b1b
    step "fetch the custom-page-sizes proposal at $pages"
    sh git init -q $d/pages
    sh git -C $d/pages remote add origin https://github.com/WebAssembly/custom-page-sizes.git
    sh git -C $d/pages fetch -q --depth 1 origin $pages
    sh git -C $d/pages checkout -q FETCH_HEAD -- test/core/custom-page-sizes
    foreach f [lsort [glob $d/pages/test/core/custom-page-sizes/*.wast]] {
        set n [file rootname [file tail $f]]
        file mkdir $d/json/$n
        sh wasm-tools json-from-wast $f -o $d/json/$n/$n.json --wasm-dir $d/json/$n > /dev/null
    }
    set json [lsort [glob $d/json/*/*.json]]
    metric files [llength $json]
    step "run with the JIT"
    vectors [zig build wasm-spec -- {*}$json]
    step "run with no JIT"
    zig build wasm-spec -- -nojit {*}$json
}

# The C engine of the stubs: the C packages run in the engine of ztcl.
check cext-engine cext -needs tclsh8.6 {
    zig build cext-stubs
    sh -cases TCLSH=tclsh8.6 [shellQuote [runner]] --allow file,channels,exec,env --tclsh tools/cext/engine-check.tcl
}

# The C packages in wasm, in the host library.
check cext-wasm cext -needs tclsh8.6 {
    zig build cext-stubs wasm-host -Dcext-wasm=true
    sh -cases TCLSH=tclsh8.6 [shellQuote [runner]] --allow file,channels,exec,env --tclsh tools/cext/wasm-check.tcl
}

}
