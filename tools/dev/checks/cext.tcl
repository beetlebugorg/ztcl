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
# with each and run, and tclsh 8.6 with the kit of 8.6.
check libztcl cext -needs tclsh8.6 {
    set run [env DEV_RUN]
    # The kit of 8.6, with a ztcl of 8.6 and the tclsh of the host.
    zig build install -Dcext=true -Dtcl-api=8.6 -p $run/kit-ztcl
    zig build libztcl -Dtcl-api=8.6
    sh -cases TCLSH=tclsh8.6 [shellQuote [runner]] --allow file,channels,exec,env --tclsh tools/libztcl/check.tcl
    sh -cases TCLSH=tclsh8.6 [shellQuote [runner]] --allow file,channels,exec,env --tclsh tools/libztcl/tclsh.tcl
    zig build libztcl -Dtcl-api=8.6 --prefix $run/kit
    sh -cases TCLSH=tclsh8.6 [shellQuote [runner]] --allow file,channels,exec,env --tclsh tools/libztcl/kit.tcl $run/kit $run/kit-ztcl/bin/ztcl
    # The kit of 9.1, the default, with a ztcl of 9.1.
    zig build install -Dcext=true -p $run/kit-ztcl9
    zig build libztcl --prefix $run/kit9
    sh -cases TCLSH=tclsh8.6 [shellQuote [runner]] --allow file,channels,exec,env --tclsh tools/libztcl/kit.tcl $run/kit9 $run/kit-ztcl9/bin/ztcl
    foreach f [glob -nocomplain $run/kit/lib/*] {
        if {[file isfile $f]} {metric size-[file tail $f] [expr {[file size $f] / 1024}] KiB}
    }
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
    set commit fffc6e12fa454e475455a7b58d3b5dc343980c10
    step "fetch the spec at $commit"
    file delete -force $d
    sh git init -q $d
    sh git -C $d remote add origin https://github.com/WebAssembly/spec.git
    sh git -C $d fetch -q --depth 1 origin $commit
    sh git -C $d checkout -q FETCH_HEAD -- test/core
    step "convert the tests"
    foreach f [lsort [glob $d/test/core/*.wast $d/test/core/simd/*.wast]] {
        set n [file rootname [file tail $f]]
        file mkdir $d/json/$n
        sh wasm-tools json-from-wast $f -o $d/json/$n/$n.json --wasm-dir $d/json/$n > /dev/null
    }
    # The tests of the proposals of WebAssembly 3.0 that the engine has,
    # each a folder of test/core at a newer commit. The core files stay
    # at the commit above until the engine has the other parts of 3.0.
    # Each entry: a folder, then the files it leaves out until the
    # engine has what they need. In exceptions, cast.wast and the type
    # recursion of tag.wast need typed references and GC, and the module
    # of try_table.wast uses return_call (tail calls).
    set proposals {exceptions {cast tag try_table}}
    set dirs [dict keys $proposals]
    if {[llength $dirs]} {
        set p [file join [env DEV_RUN] wasm-spec-3]
        set commit3 281d7a72812a99624ab144b791c8349833ec2bb8
        step "fetch the proposal tests at $commit3"
        file delete -force $p
        sh git init -q $p
        sh git -C $p remote add origin https://github.com/WebAssembly/spec.git
        sh git -C $p fetch -q --depth 1 origin $commit3
        sh git -C $p checkout -q FETCH_HEAD -- {*}[lmap x $dirs {string cat test/core/ $x}]
        dict for {dir out} $proposals {
            foreach f [lsort [glob $p/test/core/$dir/*.wast]] {
                if {[file rootname [file tail $f]] in $out} continue
                set n $dir-[file rootname [file tail $f]]
                file mkdir $d/json/$n
                sh wasm-tools json-from-wast $f -o $d/json/$n/$n.json --wasm-dir $d/json/$n > /dev/null
            }
        }
    }
    # The tail calls, from the repository of the proposal: the files of
    # the spec at the commit above use typed references, which the engine
    # does not read yet.
    set tail a6003d06aefef41e20a3e36fe2e500062555c895
    step "fetch the tail-call proposal at $tail"
    sh git init -q $d/tail-call
    sh git -C $d/tail-call remote add origin https://github.com/WebAssembly/tail-call.git
    sh git -C $d/tail-call fetch -q --depth 1 origin $tail
    sh git -C $d/tail-call checkout -q FETCH_HEAD -- test/core
    foreach n {return_call return_call_indirect} {
        file mkdir $d/json/$n
        sh wasm-tools json-from-wast $d/tail-call/test/core/$n.wast -o $d/json/$n/$n.json --wasm-dir $d/json/$n > /dev/null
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
    # Multiple memories and memory64, from the repositories of the
    # proposals. The files of multiple memories take the place of the
    # files of the core that read a memory index as a zero byte.
    foreach {name commit} {
        multi-memory cf8b5aa27257311b8eac80ae83f4ba22ee308064
        memory64 9003cd5e24e53b84cd9027ea3dd7ae57159a6db1
    } {
        step "fetch the $name proposal at $commit"
        sh git init -q $d/$name
        sh git -C $d/$name remote add origin https://github.com/WebAssembly/$name.git
        sh git -C $d/$name fetch -q --depth 1 origin $commit
        sh git -C $d/$name checkout -q FETCH_HEAD -- test/core
    }
    set mm $d/multi-memory/test/core
    set files [glob $mm/multi-memory/*.wast]
    foreach n {align binary imports memory memory-multi} {
        file delete -force $d/json/$n
        lappend files $mm/$n.wast
    }
    foreach n {address64 align64 endianness64 float_memory64 load64 memory64 memory_grow64 memory_redundancy64 memory_trap64} {
        lappend files $d/memory64/test/core/$n.wast
    }
    foreach f [lsort $files] {
        set n [file rootname [file tail $f]]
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
    # The typed function references, from the files of the spec of
    # WebAssembly 3.0. The files with the name of a file of the core get
    # the prefix fr-.
    set spec3 281d7a72812a99624ab144b791c8349833ec2bb8
    step "fetch the spec tests of 3.0 at $spec3"
    sh git init -q $d/spec3
    sh git -C $d/spec3 remote add origin https://github.com/WebAssembly/spec.git
    sh git -C $d/spec3 fetch -q --depth 1 origin $spec3
    sh git -C $d/spec3 checkout -q FETCH_HEAD -- test/core
    foreach n {call_ref return_call_ref br_on_null br_on_non_null ref_as_non_null local_init ref ref_is_null ref_func func select table} {
        set j [expr {$n in {ref_is_null ref_func func select table} ? "fr-$n" : $n}]
        file mkdir $d/json/$j
        sh wasm-tools json-from-wast $d/spec3/test/core/$n.wast -o $d/json/$j/$j.json --wasm-dir $d/json/$j > /dev/null
    }
    # The GC types: the files of test/core/gc with the prefix gc-, and
    # the files of 3.0 that take the place of the core files: a constant
    # expression of 3.0 reads each earlier global, not only an import.
    sh git -C $d/spec3 checkout -q FETCH_HEAD -- test/core/gc
    foreach f [lsort [glob $d/spec3/test/core/gc/*.wast]] {
        set j gc-[file rootname [file tail $f]]
        file mkdir $d/json/$j
        sh wasm-tools json-from-wast $f -o $d/json/$j/$j.json --wasm-dir $d/json/$j > /dev/null
    }
    foreach n {ref_null type-equivalence global data elem} {
        file delete -force $d/json/$n
        file mkdir $d/json/$n
        sh wasm-tools json-from-wast $d/spec3/test/core/$n.wast -o $d/json/$n/$n.json --wasm-dir $d/json/$n > /dev/null
    }
    # The relaxed SIMD, from the repository of the proposal.
    set relaxed c3f9359af2cd607cc46b0a3274f90ea52543a2f2
    step "fetch the relaxed-simd proposal at $relaxed"
    sh git init -q $d/relaxed
    sh git -C $d/relaxed remote add origin https://github.com/WebAssembly/relaxed-simd.git
    sh git -C $d/relaxed fetch -q --depth 1 origin $relaxed
    sh git -C $d/relaxed checkout -q FETCH_HEAD -- test/core/relaxed-simd
    foreach f [lsort [glob $d/relaxed/test/core/relaxed-simd/*.wast]] {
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
