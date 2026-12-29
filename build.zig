// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
/// The features of `-Ddrop`. ztk reads them with `@import("ztcl")` in its
/// build.zig, to split a drop list between ztcl and ztk.
pub const features_table = @import("src/features_table.zig");

/// Exits with a message when `-Ddrop` names an unknown feature.
/// The files of a Tcl C API level of libztcl (ztcl#1359): the name of
/// the Windows DLL, and the compatibility version and the current
/// version of the macOS library.
const ApiLevel = struct { dll: []const u8, compat: []const u8, current: []const u8 };

/// The levels of `zig build libztcl-all`.
const api_levels = [_][]const u8{ "8.6", "9.0", "9.1" };

fn apiLevel(text: []const u8) ?ApiLevel {
    if (std.mem.eql(u8, text, "8.6")) return .{ .dll = "tcl86t", .compat = "8.6.0", .current = "8.6.16" };
    if (std.mem.eql(u8, text, "9.0")) return .{ .dll = "tcl90", .compat = "9.0.0", .current = "9.0.4" };
    if (std.mem.eql(u8, text, "9.1")) return .{ .dll = "tcl91", .compat = "9.1.0", .current = "9.1.0" };
    return null;
}

var macho_signer: ?*std.Build.Step.Compile = null;

/// `tools/macho-sign`, built once for the host: the ad hoc signer of
/// `ztcl build` (src/cli/macho.zig).
fn machoSigner(b: *std.Build) *std.Build.Step.Compile {
    if (macho_signer) |s| return s;
    const s = b.addExecutable(.{ .name = "macho-sign", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/macho-sign/main.zig"),
        .target = b.graph.host,
        .optimize = .ReleaseSafe,
        .imports = &.{.{ .name = "macho", .module = b.createModule(.{ .root_source_file = b.path("src/cli/macho.zig"), .target = b.graph.host }) }},
    }) });
    macho_signer = s;
    return s;
}

fn checkDrop(drop: []const u8) void {
    var parts = std.mem.splitScalar(u8, drop, ',');
    while (parts.next()) |p| {
        if (p.len == 0) continue;
        if (features_table.index(p) == null) {
            std.debug.print("-Ddrop: no feature \"{s}\" (see src/features_table.zig)\n", .{p});
            std.process.exit(1);
        }
    }
}

pub fn build(b: *std.Build) void {
    // ZTCL_CPU names the CPU of a native build when -Dcpu is not given. CI
    // sets it, so each `ztcl` program of a platform makes the same Zig cache keys,
    // and a job reuses the compile of the build job (docs/dev/ci-plan.md).
    const target = b.standardTargetOptions(.{ .default_target = cpuQuery(b) });
    const optimize = b.standardOptimizeOption(.{});

    // `-Dprofile=edge` gives the options below the values of the edge
    // runtime (`edge_drop`, docs/build.md). An option on the command line
    // wins over the profile.
    const profile = b.option(Profile, "profile", "The set of parts: full (the default) or edge, the small runtime of a request handler") orelse .full;
    const edge = profile == .edge;

    // `-Dgc-precise=true` builds the root rules of WebAssembly on a
    // native target, so the stress tests run them with safety checks.
    const gc_options = b.addOptions();
    // The options of libztcl: the same values, with `cext` on.
    const lib_options = b.addOptions();
    // `-Dmemfs=true` gives a wasm32-freestanding build the file and
    // channel commands on a root folder in memory (src/memfs.zig), for an
    // embedder that mounts one, such as the web build of ztk. The other
    // freestanding builds have no files, and stay small.
    const memfs_on = b.option(bool, "memfs", "Give wasm32-freestanding the files and channels of a root folder in memory") orelse false;
    gc_options.addOption(bool, "memfs", memfs_on);
    lib_options.addOption(bool, "memfs", memfs_on);
    // `-Dtzdata=false` leaves the IANA zone data out of the `ztcl` program and
    // libztcl (src/winzone.zig): the zones of Windows, and on Linux and
    // macOS the names that the zoneinfo of the system lacks.
    const tzdata_given = b.option(bool, "tzdata", "Put the IANA zone data in the runner and libztcl: the zones of Windows, and the names that the zoneinfo of the system lacks");
    const tzdata_on = tzdata_given orelse !edge;
    gc_options.addOption(bool, "tzdata", tzdata_on);
    lib_options.addOption(bool, "tzdata", tzdata_on);
    // `-Denc-tables` puts the encoding tables of Tcl in the build
    // (src/encdata.zig). The `ztcl` program and libztcl have them by default.
    // A wasm build leaves them out by default, as they add about 416 KB
    // that a web page loads each time; there each table encoding needs
    // its `.enc` file in a folder of `encoding dirs`, or `-Denc-tables`.
    const enc_tables_given = b.option(bool, "enc-tables", "Put the encoding tables of Tcl in the build, such as shiftjis and cp1252 (default: true, false for wasm)");
    const enc_tables_on = enc_tables_given orelse (!edge and !target.result.cpu.arch.isWasm());
    wasm_enc_tables = enc_tables_given orelse false;
    gc_options.addOption(bool, "enc_tables", enc_tables_on);
    lib_options.addOption(bool, "enc_tables", enc_tables_on);
    const gc_precise = b.option(bool, "gc-precise", "Use the precise roots of WebAssembly") orelse false;
    // `-Dcheck-caches` checks each hit of a cache against a fresh
    // computation, and stops at a difference (method 2 of
    // docs/dev/fast-path-proofs.md).
    const check_caches = b.option(bool, "check-caches", "Check each hit of the call-site caches against a fresh lookup") orelse false;
    gc_options.addOption(bool, "check_caches", check_caches);
    lib_options.addOption(bool, "check_caches", check_caches);
    gc_options.addOption(bool, "gc_precise", gc_precise);
    lib_options.addOption(bool, "gc_precise", gc_precise);
    // `-Dno-inline` starts each interpreter with its inline forms off, so
    // the unit tests run each command in its plain form (ztcl#1241).
    const no_inline = b.option(bool, "no-inline", "Start each interpreter with the inline forms off, for a comparison") orelse false;
    gc_options.addOption(bool, "no_inline", no_inline);
    lib_options.addOption(bool, "no_inline", no_inline);
    // The version of build.zig.zon, for `ztcl version` and `ztcl --version`.
    gc_options.addOption([]const u8, "version", ztcl_version);
    lib_options.addOption([]const u8, "version", ztcl_version);
    // The public key of the manifests of the runtimes and the SDKs of a
    // release (`ztcl runtime`, src/cli/runtimes.zig): -Druntime-key=HEX,
    // else src/cli/runtime-key.txt, the key of ztk too.
    const runtime_key = b.option([]const u8, "runtime-key", "The Ed25519 public key in hex of the manifests of the runtimes (default: src/cli/runtime-key.txt)") orelse
        std.mem.trim(u8, @embedFile("src/cli/runtime-key.txt"), " \t\r\n");
    gc_options.addOption([]const u8, "runtime_key", runtime_key);
    lib_options.addOption([]const u8, "runtime_key", runtime_key);
    // The commit of the source tree, for the line of `ztcl version`. The
    // default is empty: a value from git here changes the options of
    // each build after each commit, and then no build comes from the
    // cache. A release build gives it with `-Dcommit`.
    const commit = b.option([]const u8, "commit", "The commit that `ztcl version` prints (default: none)") orelse "";
    gc_options.addOption([]const u8, "commit", commit);
    lib_options.addOption([]const u8, "commit", commit);
    cext_on = b.option(bool, "cext-wasm", "Add the exports of C packages in WebAssembly to the wasm libraries") orelse false;
    // The runtime of `ztcl compile --wasm` is only a WebAssembly build.
    gc_options.addOption(bool, "aot", false);
    lib_options.addOption(bool, "aot", false);
    // `-Djit=false` builds no JIT code. The default is true on a target
    // with a backend: x86-64 Linux, x86-64 Windows, arm64 Linux, and arm64 macOS.
    const t = target.result;
    // `-Dcext=true` builds `load` of Tcl C packages and links the C
    // library. The default build has no code of it.
    const cext = b.option(bool, "cext", "Build load of Tcl C packages (not sandboxed)") orelse false;
    gc_options.addOption(bool, "cext", cext);
    lib_options.addOption(bool, "cext", true);
    // `-Dtcl-api=9.0` or `9.1` gives libztcl the Tcl C API level of that
    // release, in place of 8.6: its file name, the C ABI of its slots and
    // of `load`, and the release of `Tcl_CreateInterp` (src/cext/api.zig,
    // ztcl#1359, ztcl#1904).
    const tcl_api = b.option([]const u8, "tcl-api", "The Tcl C API level of libztcl and of load: 9.1 (the default), 9.0, or 8.6") orelse "9.1";
    if (apiLevel(tcl_api) == null) {
        std.debug.print("-Dtcl-api must be 8.6, 9.0, or 9.1\n", .{});
        std.process.exit(1);
    }
    gc_options.addOption([]const u8, "tcl_api", tcl_api);
    const jit_backend = (t.cpu.arch == .x86_64 and (t.os.tag == .linux or t.os.tag == .windows)) or (t.cpu.arch == .aarch64 and (t.os.tag == .linux or t.os.tag == .macos or t.os.tag == .freestanding));
    // `-Ddrop=a,b` leaves out the features of src/features_table.zig:
    // groups of commands, capabilities, modules, and the JIT. It is the
    // build of `ztcl build --strip` (docs/strip.md).
    const drop_given = b.option([]const u8, "drop", "The features to leave out, separated by commas (src/features_table.zig)");
    const jit_given = b.option(bool, "jit", "Build the JIT compiler");
    const mods_given = modulesGiven(b);
    const edge_drops = drop_given orelse edgeDrops(b, mods_given, jit_given);
    const drop = drop_given orelse if (edge) edge_drops else "";
    checkDrop(drop);
    drop_all = drop;
    gc_options.addOption([]const u8, "drop", drop);
    lib_options.addOption([]const u8, "drop", drop);
    const jit_on = (jit_given orelse (jit_backend and !edge)) and !features_table.listHas(drop, "jit");
    gc_options.addOption(bool, "jit", jit_on);
    lib_options.addOption(bool, "jit", jit_on);
    // The slots of the JIT in the .bss of a Debug build on Linux
    // (src/jit/mem.zig): a stack trace through JIT code stays fast. The
    // runner of a guest image turns them off, since a guest of 256 MB has
    // no room for 256 MiB of .bss.
    const jit_space = b.option(bool, "jit-space", "Keep the JIT slots in the .bss of a Debug build on Linux (default true)") orelse true;
    gc_options.addOption(bool, "jit_space", jit_space);
    lib_options.addOption(bool, "jit_space", jit_space);
    // `-Djit_bug=true` plants a known bug: the `bin_vv` template of tier 1
    // skips its overflow check. The test of the fuzzer uses it.
    const jit_bug = b.option(bool, "jit_bug", "Plant a known bug in tier 1 for the fuzzer test") orelse false;
    gc_options.addOption(bool, "jit_bug", jit_bug);
    lib_options.addOption(bool, "jit_bug", jit_bug);
    // `-Dcaptree-seeds=N` gives the property test of the capabilities of
    // a tree of interpreters (`src/captree_tests.zig`) N seeds.
    gc_options.addOption(u64, "captree_seeds", b.option(u64, "captree-seeds", "Seeds of the property test of the capabilities of a tree of interpreters (zig build captree)") orelse 0);
    // `-Daot-region` gives the runtime of `ztcl build --aot`: the `ztcl` program
    // with the code region of 1 MiB (src/jit/aotregion.zig).
    const aot_region = b.option(bool, "aot-region", "Add the code region of ztcl build --aot to the runner") orelse false;
    gc_options.addOption(bool, "aot_region", aot_region);
    lib_options.addOption(bool, "aot_region", aot_region);
    // The built-in modules: `-Dbatteries` gives the preset, and
    // `-Dmod-NAME` puts one module in or leaves it out after the preset.
    const batteries_given = b.option(Batteries, "batteries", "The modules: core (none), std (the default), or full");
    const edge_on = moduleFlags(batteries_given orelse .core, edgeModules(mods_given), edge_drops);
    const on = if (edge) edge_on else moduleFlags(batteries_given orelse .std, mods_given, drop);
    sqlite_on = on[moduleIndex("sqlite")];
    sqlite_fts5 = b.option(bool, "sqlite-fts5", "Put the full text search of SQLite (FTS5) in the module sqlite (default true)") orelse true;
    addModuleOptions(b, gc_options, on);
    addModuleOptions(b, lib_options, on);
    // `-Dsize-plant=N` adds N bytes of data to the test module hello. The
    // size report uses it to show that its check fails.
    const size_plant = b.option(usize, "size-plant", "Add bytes to the test module hello, or to an app runtime with no hello") orelse 0;
    gc_options.addOption(usize, "size_plant", size_plant);
    lib_options.addOption(usize, "size_plant", size_plant);
    // `-Dstrip=true` strips the `ztcl` program, for the size report.
    const strip = b.option(bool, "strip", "Strip the runner") orelse false;
    // `-Drunner-optimize` sets the mode of the runner and the suite runner.
    // It follows `-Doptimize` (Debug by default), so a plain `zig build`
    // compiles fast with every safety check. Releases, benchmarks, and the
    // size report pass `-Doptimize=ReleaseFast`.
    const runner_optimize = b.option(std.builtin.OptimizeMode, "runner-optimize", "The mode of the runners (default: -Doptimize)") orelse optimize;
    // `-Dtsan=true` builds each module with ThreadSanitizer and libc, so
    // `std.Thread` uses pthreads, which ThreadSanitizer sees. It needs a
    // target with a libc, for example `-Dtarget=x86_64-linux-gnu`. Run
    // with `TSAN_OPTIONS=suppressions=tools/tsan/tsan.supp`, or run
    // `tools/tsan/tsan.tcl`.
    const tsan = b.option(bool, "tsan", "Build with ThreadSanitizer") orelse false;
    // `-Dtsan-plant=true` plants a race for the check of `tools/tsan/tsan.tcl`:
    // each `tsv::incr` adds 1 to one global word with no lock.
    // The test key of the signed guest images (src/vmimage.zig) in a build
    // that is not a test: for the check of a signature of the test key in
    // the CI of the image.
    const vm_test_key = b.option(bool, "vm-test-key", "Trust the test key of the VM images (Debug builds only)") orelse false;
    // Anyone can sign with the test key, which is in the repository, so a
    // release build never trusts it.
    if (vm_test_key and optimize != .debug) {
        std.debug.print("-Dvm-test-key needs -Doptimize=Debug: a release build never trusts the test key of the VM images\n", .{});
        std.process.exit(1);
    }
    gc_options.addOption(bool, "vm_test_key", vm_test_key);
    lib_options.addOption(bool, "vm_test_key", vm_test_key);
    // The download of `ztcl::vm image fetch` in the `ztcl` program: std.http and
    // its TLS add about 650 KB, past the size budget of the full `ztcl` program,
    // so it is off until the TLS of src/tls (ztcl#312).
    const vm_fetch = b.option(bool, "vm-fetch", "Give the runner the download of ztcl::vm image fetch (std.http)") orelse false;
    gc_options.addOption(bool, "vm_fetch", vm_fetch);
    lib_options.addOption(bool, "vm_fetch", vm_fetch);
    // The observe service of `ztcl top` (src/observe.zig). With it off,
    // `--observe` gives an error and the code is out of the binary.
    const observe_given = b.option(bool, "observe", "Build the observe service of --observe and ztcl top");
    const observe_on = observe_given orelse !edge;
    gc_options.addOption(bool, "observe", observe_on);
    lib_options.addOption(bool, "observe", observe_on);
    const tsan_plant = b.option(bool, "tsan-plant", "Plant a race for the ThreadSanitizer check") orelse false;
    gc_options.addOption(bool, "tsan_plant", tsan_plant);
    lib_options.addOption(bool, "tsan_plant", tsan_plant);
    // The level is the last option of libztcl: `zig build libztcl-all`
    // puts each level after the same text.
    const lib_base = b.dupe(lib_options.contents.items);
    lib_options.addOption([]const u8, "tcl_api", tcl_api);
    // `-Dgpu=true` links the C library, so the GPU backend of
    // `ztcl::tensor` can load libcuda.so.1 with dlopen
    // (docs/dev/tensor-gpu.md). The default runner stays static and has
    // no GPU code.
    const gpu_on = b.option(bool, "gpu", "Build the GPU backend of ztcl::tensor (links libc)") orelse false;
    const libc: ?bool = if (tsan or cext or gpu_on) true else null;
    // The parts that need a code region or the C library are not in the
    // edge runtime.
    if (edge) for ([_]struct { bool, []const u8 }{ .{ cext, "-Dcext" }, .{ aot_region, "-Daot-region" } }) |f| if (f[0]) {
        std.debug.print("-Dprofile=edge cannot have {s}\n", .{f[1]});
        std.process.exit(1);
    };

    const gen = generatedFiles(b);
    gen_files = gen;

    // The WebAssembly engine alone, for a Zig program that runs modules.
    const wasm_engine = b.addModule("wasm", .{
        .root_source_file = b.path("src/wasm_engine.zig"),
        .target = target,
        .optimize = optimize,
        .sanitize_thread = tsan,
        .link_libc = libc,
    });
    wasm_engine.addOptions("build_options", gc_options);
    const wasm_engine_test = b.step("wasm-engine-test", "Run the test of the module wasm for Zig programs");
    wasm_engine_test.dependOn(&b.addRunArtifact(addTest(b, .{ .name = "wasm-engine-test", .root_module = wasm_engine })).step);
    // `-Dengine-only` gives a program that depends on ztcl for the module
    // `wasm` nothing else: such a build does not fetch libghostty-vt.
    if (b.option(bool, "engine-only", "Give the module wasm and its test only (docs/embedding.md)") orelse false) return;

    // The module that other packages import.
    const ztcl = b.addModule("ztcl", .{
        .root_source_file = b.path("src/ztcl.zig"),
        .target = target,
        .optimize = optimize,
        .sanitize_thread = tsan,
        .link_libc = libc,
    });
    ztcl.addOptions("build_options", gc_options);
    addVt(b, ztcl, target, optimize);

    if (aot_region) addAotRegion(b, ztcl, target);

    // The unit tests use the test runner of tools/build/test_runner.zig, which runs
    // one shard of the tests for each `--shard=K/N`. The run of each
    // shard is its own step, so the shards run at the same time.
    const tests = addTest(b, .{ .root_module = ztcl });
    // The build runner runs at most one step less than the count of
    // cores at a time, so a shard more waits for the end of another.
    const shards = b.option(u32, "test-shards", "The count of processes of the unit tests (default: the count of cores less 1, at most 8)") orelse
        @as(u32, @intCast(std.math.clamp((std.Thread.getCpuCount() catch 2) -| 1, 1, 8)));
    // A run that has the unit tests in steps of its own, as the Windows
    // job of CI has, leaves them out of `test`, so that each runs once.
    const test_unit = b.option(bool, "test-unit", "Run the unit tests of ztcl-unit in the step test (default: true)") orelse true;
    // The tests of the SQLite build: SQL in memory, a file below the root
    // folder, a path above it, and the memory limit.
    const sqlite_smoke = b.step("sqlite-smoke", "Run the tests of the SQLite build (needs -Dmod-sqlite=true)");
    if (sqlite_on) {
        sqlite_smoke.dependOn(&b.addRunArtifact(addTest(b, .{ .name = "sqlite-smoke", .root_module = ztcl, .filters = &.{"sqlite"} })).step);
    } else {
        sqlite_smoke.dependOn(&b.addFail("the step sqlite-smoke needs -Dmod-sqlite=true").step);
    }
    if (target.result.abi.isAndroid()) androidPages(tests);
    const test_step = b.step("test", "Run the tests of the interpreter and the shell");
    test_step.dependOn(wasm_engine_test);
    // Files of std code only with long tests: each is the root of its own
    // test binary, so a change of the interpreter does not rebuild or run
    // them again. The unit tests of src/ztcl.zig leave them out.
    for ([_][]const u8{ "src/vm/pgp.zig", "src/image/verity.zig" }) |f| {
        test_step.dependOn(&b.addRunArtifact(addTest(b, .{ .root_module = b.createModule(.{ .root_source_file = b.path(f), .target = target, .optimize = optimize }) })).step);
    }
    // The PDF reader and the deflate decoder are modules of their own
    // (`pdfModules`), so their tests have their own binaries.
    const pdf_mods = pdfModules(b, target, optimize);
    test_step.dependOn(&b.addRunArtifact(addTest(b, .{ .name = "pdf-test", .root_module = pdf_mods.pdf })).step);
    test_step.dependOn(&b.addRunArtifact(addTest(b, .{ .name = "inflate-test", .root_module = pdf_mods.inflate })).step);
    b.step("pdf-test", "Run the tests of the PDF reader").dependOn(&b.addRunArtifact(addTest(b, .{ .name = "pdf-test", .root_module = pdf_mods.pdf })).step);
    // The unit tests as a program, for a run on another system, such as
    // an Android emulator through adb (docs/android.md).
    const test_bin = b.step("test-bin", "Install the unit tests of the interpreter as zig-out/bin/ztcl-unit, and the host of the Tcl unit tests as zig-out/bin/ztcl-tcl-tests");
    test_bin.dependOn(&b.addInstallArtifact(tests, .{ .dest_sub_path = "ztcl-unit" }).step);
    // The host of the Tcl unit tests (src/testhost.zig). It reads the
    // files of tests/unit/ at run time, so a change of a test needs no
    // compile. The run has no output file, so each build runs it again.
    const tcl_host = b.addExecutable(.{ .name = "ztcl-tcl-tests", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/build/tcl_tests.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "ztcl", .module = ztcl }},
    }) });
    test_bin.dependOn(&b.addInstallArtifact(tcl_host, .{}).step);
    const tcl_run = b.addRunArtifact(tcl_host);
    tcl_run.setCwd(b.path("."));
    tcl_run.addArg("tests/unit");
    b.step("tcl-tests", "Run the Tcl unit tests of tests/unit/").dependOn(&tcl_run.step);
    test_step.dependOn(&tcl_run.step);
    // The TLS record layer and key schedule against RFC 8448, RFC 5869,
    // and RFC 8439. `zig build test` runs them too.
    const tls_run = b.addRunArtifact(addTest(b, .{ .root_module = withCrypto(b, b.createModule(.{
        .root_source_file = b.path("src/tls/vectors.zig"),
        .target = target,
        .optimize = optimize,
    })) }));
    b.step("tls-vectors", "Check the TLS record layer and key schedule with the RFC vectors").dependOn(&tls_run.step);
    test_step.dependOn(&tls_run.step);
    test_step.dependOn(&b.addRunArtifact(addTest(b, .{ .root_module = withCrypto(b, b.createModule(.{
        .root_source_file = b.path("src/tls/crypto.zig"),
        .target = target,
        .optimize = optimize,
    })) })).step);
    // The Wycheproof sets of the TLS primitives, from tools/fetch/fetch-wycheproof.tcl.
    const wp = b.addRunArtifact(b.addExecutable(.{ .name = "tls-wycheproof", .root_module = withCrypto(b, b.createModule(.{
        .root_source_file = b.path("src/tls/wycheproof.zig"),
        .target = target,
        .optimize = optimize,
    })) }));
    wp.addPassthruArgs();
    b.step("tls-wycheproof", "Run the Wycheproof sets of the TLS primitives: zig build tls-wycheproof -- DIR").dependOn(&wp.step);
    // The x509-limbo cases of the chain checks, from tools/fetch/fetch-x509-limbo.tcl.
    const limbo = b.addRunArtifact(b.addExecutable(.{ .name = "tls-x509-test", .root_module = withCrypto(b, b.createModule(.{
        .root_source_file = b.path("src/tls/limbo.zig"),
        .target = target,
        .optimize = optimize,
    })) }));
    limbo.addPassthruArgs();
    const x509_fuzz = b.addRunArtifact(b.addExecutable(.{ .name = "x509-fuzz", .root_module = withCrypto(b, b.createModule(.{
        .root_source_file = b.path("src/tls/x509_fuzz.zig"),
        .target = target,
        .optimize = .safe,
    })) }));
    x509_fuzz.addPassthruArgs();
    const virtio_fuzz = b.addRunArtifact(b.addExecutable(.{ .name = "virtio-fuzz", .root_module = b.createModule(.{
        .root_source_file = b.path("src/vm/virtio_fuzz.zig"),
        .target = target,
        .optimize = .safe,
    }) }));
    virtio_fuzz.addPassthruArgs();
    const dns_fuzz = b.addRunArtifact(b.addExecutable(.{ .name = "dns-fuzz", .root_module = b.createModule(.{
        .root_source_file = b.path("src/dns_fuzz.zig"),
        .target = target,
        .optimize = .safe,
    }) }));
    dns_fuzz.addPassthruArgs();
    b.step("dns-fuzz", "Fuzz the reader of DNS answers and of resolv.conf: zig build dns-fuzz -- --seconds N").dependOn(&dns_fuzz.step);
    // The PDF fuzzer, with the runtime safety checks as in each build.
    const pdf_fuzz_mod = b.createModule(.{ .root_source_file = b.path("src/pdf/fuzz.zig"), .target = target, .optimize = .ReleaseSafe });
    pdf_fuzz_mod.addImport("inflate", b.createModule(.{ .root_source_file = b.path("src/inflate.zig"), .target = target, .optimize = .ReleaseSafe }));
    const pdf_fuzz = b.addRunArtifact(b.addExecutable(.{ .name = "pdf-fuzz", .root_module = pdf_fuzz_mod }));
    pdf_fuzz.addPassthruArgs();
    b.step("pdf-fuzz", "Fuzz the PDF reader: zig build pdf-fuzz -- --seconds N").dependOn(&pdf_fuzz.step);
    b.step("virtio-fuzz", "Fuzz the virtio devices of ztcl::vm as a hostile guest: zig build virtio-fuzz -- --seconds N").dependOn(&virtio_fuzz.step);
    b.step("x509-fuzz", "Fuzz the DER, X.509, PEM, and chain code: zig build x509-fuzz -- --seconds N").dependOn(&x509_fuzz.step);
    // The test client of tools/test/tls-interop.tcl.
    const interop = b.addExecutable(.{ .name = "tls-interop", .root_module = withCrypto(b, b.createModule(.{
        .root_source_file = b.path("src/tls/interop.zig"),
        .target = target,
        .optimize = optimize,
    })) });
    b.step("tls-interop", "Build the test client of tools/test/tls-interop.tcl").dependOn(&b.addInstallArtifact(interop, .{}).step);
    // The server side of RFC 8448 and the client of client.zig against
    // the server in memory. `zig build test` runs them too.
    b.step("tls-server-test", "Run the tests of the TLS server").dependOn(&b.addRunArtifact(addTest(b, .{ .root_module = withCrypto(b, b.createModule(.{
        .root_source_file = b.path("src/tls/server_vectors.zig"),
        .target = target,
        .optimize = optimize,
    })) })).step);
    // The speed of the record layer (tools/bench/tls-bench.tcl). Always
    // ReleaseFast; -Dcpu picks the CPU features.
    b.step("tls-bench", "Print the speed of the TLS record layer for each suite").dependOn(&b.addRunArtifact(b.addExecutable(.{ .name = "tls-bench", .root_module = withCrypto(b, b.createModule(.{
        .root_source_file = b.path("src/tls/bench.zig"),
        .target = target,
        .optimize = .fast,
    })) })).step);
    b.step("tls-x509-test", "Run the x509-limbo cases of the chain checks: zig build tls-x509-test -- limbo.json").dependOn(&limbo.step);
    // Stage 1 of JSON alone, with its AVX2 form: with -Dcpu=baseline,
    // `next` takes the AVX2 form by CPUID on a CPU that has it.
    const json_index_test = b.addRunArtifact(addTest(b, .{ .root_module = jsonIndex(b, target, kernelTarget(b, target), optimize) }));
    b.step("json-index-test", "Run the tests of stage 1 of the JSON parser").dependOn(&json_index_test.step);
    test_step.dependOn(&json_index_test.step);
    const tls_test = b.step("tls-test", "Run the unit tests of the TLS code");
    test_step.dependOn(tls_test);
    inline for (.{ "src/tls/aead.zig", "src/tls/record.zig", "src/tls/der.zig", "src/tls/x509.zig", "src/tls/pem.zig", "src/tls/chain.zig", "src/tls/roots.zig", "src/tls/messages.zig", "src/tls/client_vectors.zig", "src/tls/server_vectors.zig" }) |f| {
        tls_test.dependOn(&b.addRunArtifact(addTest(b, .{ .root_module = withCrypto(b, b.createModule(.{
            .root_source_file = b.path(f),
            .target = target,
            .optimize = optimize,
        })) })).step);
    }
    // The vector loops of base64 and hex against scalar code, in
    // ReleaseFast so the LLVM backend builds the vectors.
    test_step.dependOn(&b.addRunArtifact(addTest(b, .{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/crypto/b64_simd.zig"),
        .target = target,
        .optimize = .ReleaseFast,
    }) })).step);
    // HPACK of RFC 7541 (task 28) and the HTTP/2 connection (task 29):
    // the tests in `zig build test` (conn.zig has the HPACK tests too),
    // the HPACK fuzz run in ReleaseSafe, and the h2c test server.
    test_step.dependOn(&b.addRunArtifact(addTest(b, .{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/h2/conn.zig"),
        .target = target,
        .optimize = optimize,
    }) })).step);
    // HTTP/2 over TLS: src/tls/h2.zig with the module `h2`.
    const h2_mod = b.createModule(.{ .root_source_file = b.path("src/h2/conn.zig"), .target = target, .optimize = optimize });
    const h2_tls_test = b.addRunArtifact(addTest(b, .{ .root_module = withCrypto(b, b.createModule(.{
        .root_source_file = b.path("src/tls/h2.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "h2", .module = h2_mod }},
    })) }));
    test_step.dependOn(&h2_tls_test.step);
    b.step("h2-tls-test", "Run the tests of HTTP/2 over TLS").dependOn(&h2_tls_test.step);
    // The HTTP/1.1 parser and writer (#1393): the tests, and the fuzz run
    // in ReleaseSafe.
    const http1_test = b.addRunArtifact(addTest(b, .{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/stdlib/http1/server.zig"),
        .target = target,
        .optimize = optimize,
    }) }));
    test_step.dependOn(&http1_test.step);
    b.step("http1-test", "Run the tests of the HTTP/1.1 parser and writer").dependOn(&http1_test.step);
    if (target.result.os.tag == .linux) {
        const http1_fuzz = b.addRunArtifact(b.addExecutable(.{ .name = "http1-fuzz", .root_module = b.createModule(.{
            .root_source_file = b.path("src/stdlib/http1/fuzz.zig"),
            .target = target,
            .optimize = .safe,
        }) }));
        http1_fuzz.addPassthruArgs();
        b.step("http1-fuzz", "Fuzz HTTP/1.1: zig build http1-fuzz -- --seconds N").dependOn(&http1_fuzz.step);
        const hpack_fuzz = b.addRunArtifact(b.addExecutable(.{ .name = "hpack-fuzz", .root_module = b.createModule(.{
            .root_source_file = b.path("src/h2/hpack_fuzz.zig"),
            .target = target,
            .optimize = .safe,
        }) }));
        hpack_fuzz.addPassthruArgs();
        b.step("hpack-fuzz", "Fuzz HPACK: zig build hpack-fuzz -- --seconds N").dependOn(&hpack_fuzz.step);
        const hpack_corpus = b.addRunArtifact(b.addExecutable(.{ .name = "hpack-corpus", .root_module = b.createModule(.{
            .root_source_file = b.path("src/h2/hpack_corpus.zig"),
            .target = target,
            .optimize = .safe,
        }) }));
        hpack_corpus.addPassthruArgs();
        b.step("hpack-corpus", "Decode the hpack-test-case corpus: zig build hpack-corpus -- DIR").dependOn(&hpack_corpus.step);
        const hpack_bench = b.addRunArtifact(b.addExecutable(.{ .name = "hpack-bench", .root_module = b.createModule(.{
            .root_source_file = b.path("src/h2/hpack_bench.zig"),
            .target = target,
            .optimize = .fast,
        }) }));
        b.step("hpack-bench", "Print the speed of HPACK").dependOn(&hpack_bench.step);
        const h2_fast = b.createModule(.{ .root_source_file = b.path("src/h2/conn.zig"), .target = target, .optimize = .fast });
        const h2_serve = b.addRunArtifact(b.addExecutable(.{ .name = "h2-serve", .root_module = b.createModule(.{
            .root_source_file = b.path("src/h2/serve.zig"),
            .target = target,
            .optimize = .fast,
            .imports = &.{
                .{ .name = "aio", .module = b.createModule(.{ .root_source_file = b.path("src/aio/aio.zig"), .target = target, .optimize = .fast }) },
                .{ .name = "h2", .module = h2_fast },
                .{ .name = "tls_h2", .module = withCrypto(b, b.createModule(.{
                    .root_source_file = b.path("src/tls/h2.zig"),
                    .target = target,
                    .optimize = .fast,
                    .imports = &.{.{ .name = "h2", .module = h2_fast }},
                })) },
            },
        }) }));
        h2_serve.addPassthruArgs();
        b.step("h2-serve", "Run the HTTP/2 test server: zig build h2-serve -- --port N [--tls PEM]").dependOn(&h2_serve.step);
        const h2_load = b.addRunArtifact(b.addExecutable(.{ .name = "h2-load", .root_module = b.createModule(.{
            .root_source_file = b.path("src/h2/load.zig"),
            .target = target,
            .optimize = .fast,
            .imports = &.{.{ .name = "aio", .module = b.createModule(.{ .root_source_file = b.path("src/aio/aio.zig"), .target = target, .optimize = .fast }) }},
        }) }));
        h2_load.addPassthruArgs();
        b.step("h2-load", "Load an h2c server: zig build h2-load -- --port N --conns C --streams S --seconds T").dependOn(&h2_load.step);
        const text_bench = b.addRunArtifact(b.addExecutable(.{ .name = "text-bench", .root_module = b.createModule(.{
            .root_source_file = b.path("src/text/bench.zig"),
            .target = target,
            .optimize = .fast,
        }) }));
        text_bench.addPassthruArgs();
        b.step("text-bench", "Print the speed of the segmenters of ztcl::text: zig build text-bench -- FILE ...").dependOn(&text_bench.step);
    }
    // The I/O loop of task 10 on IOCP (Windows). `aio-test-exe` installs
    // the test program, for a cross build that runs on a Windows host.
    if (target.result.os.tag == .windows) {
        const aio_win = addTest(b, .{ .root_module = b.createModule(.{
            .root_source_file = b.path("src/aio/aio.zig"),
            .target = target,
            .optimize = optimize,
        }) });
        b.step("aio-test", "Run the tests of the aio loop on IOCP").dependOn(&b.addRunArtifact(aio_win).step);
        b.step("aio-test-exe", "Install the tests of the aio loop as zig-out/bin/aio-test.exe").dependOn(&b.addInstallArtifact(aio_win, .{ .dest_sub_path = "aio-test.exe" }).step);
        const stress_win = b.addRunArtifact(b.addExecutable(.{ .name = "aio-stress", .root_module = b.createModule(.{
            .root_source_file = b.path("src/aio/stress.zig"),
            .target = target,
            .optimize = .safe,
        }) }));
        stress_win.addPassthruArgs();
        b.step("aio-stress", "Run the stress test of aio on IOCP: zig build aio-stress -- --conns N --seconds S").dependOn(&stress_win.step);
    }
    // The I/O loop of task 06 on io_uring and epoll (Linux) and of task
    // 09 on kqueue (macOS). The tests run on each backend.
    if (target.result.os.tag == .linux or target.result.os.tag.isDarwin()) {
        const aio_tests = b.addRunArtifact(addTest(b, .{ .root_module = b.createModule(.{
            .root_source_file = b.path("src/aio/aio.zig"),
            .target = target,
            .optimize = optimize,
        }) }));
        b.step("aio-test", "Run the tests of the aio loop on io_uring and epoll, or kqueue").dependOn(&aio_tests.step);
        test_step.dependOn(&aio_tests.step);
        const stress = b.addRunArtifact(b.addExecutable(.{ .name = "aio-stress", .root_module = b.createModule(.{
            .root_source_file = b.path("src/aio/stress.zig"),
            .target = target,
            .optimize = .safe,
        }) }));
        stress.addPassthruArgs();
        b.step("aio-stress", "Run the stress test of aio: zig build aio-stress -- --conns N --seconds S").dependOn(&stress.step);
    }
    // The tests of C packages only, for a build with `-Dcext=true`.
    const captree_tests = addTest(b, .{ .root_module = ztcl, .filters = &.{"captree:"} });
    b.step("captree", "Run the property test of the capabilities of a tree of interpreters: zig build captree -Dcaptree-seeds=N").dependOn(&b.addRunArtifact(captree_tests).step);
    const cext_tests = addTest(b, .{ .root_module = ztcl, .filters = &.{ "cext:", "cext." } });
    b.step("test-cext-native", "Run the tests of the native loader of C packages").dependOn(&b.addRunArtifact(cext_tests).step);

    // libztcl (ztcl#246): a shared library with the C API of the Tcl of
    // `-Dtcl-api` and the file name of that libtcl (ztcl#1359): for 8.6,
    // libtcl8.6.so (also the SONAME), libtcl8.6.dylib, or tcl86t.dll (the
    // name of a Tcl 8.6 with threads on Windows); for 9.0, libtcl9.0.so,
    // libtcl9.0.dylib, or tcl90.dll. docs/dev/libztcl.md has the steps.
    const kit_prefix = b.option([]const u8, "kit-prefix", "The prefix of libztcl that lib/tclConfig.sh names when TCL_BIN_DIR is not set (default /usr/local)") orelse "/usr/local";
    const lib_build: LibztclBuild = .{ .target = target, .optimize = runner_optimize, .aot_region = aot_region, .kit_prefix = kit_prefix };
    const lib_step = b.step("libztcl", "Build libztcl, the drop-in library for the libtcl of -Dtcl-api");
    addLibztcl(b, lib_step, lib_build, tcl_api, lib_options, "");
    // Each level in one call (ztcl#1904), each in a folder of its own: the
    // headers, tclConfig.sh, and tcl.pc have the same names at each level.
    const lib_all_step = b.step("libztcl-all", "Build libztcl of each Tcl C API level: tcl8.6/, tcl9.0/, and tcl9.1/ in the prefix");
    for (api_levels) |api| {
        const opts = b.addOptions();
        opts.contents.appendSlice(b.allocator, lib_base) catch @panic("OOM");
        opts.addOption([]const u8, "tcl_api", api);
        addLibztcl(b, lib_all_step, lib_build, api, opts, b.fmt("tcl{s}", .{api}));
    }
    // libztcl-speech: the C ABI of the speech core (src/speech/capi.zig,
    // bindings/c/ztcl/speech.h) for the C, Go, and Rust bindings.
    {
        const sp = b.addLibrary(.{
            .name = "ztcl-speech",
            .linkage = .dynamic,
            .root_module = b.createModule(.{
                .root_source_file = b.path("src/libspeech.zig"),
                .target = target,
                .optimize = runner_optimize,
                .pic = true,
                // A shared library has no start code of Zig, so a thread needs the
                // TLS setup of libc (pthread) on Linux and macOS.
                .link_libc = t.os.tag != .windows,
            }),
        });
        const sp_step = b.step("libspeech", "Build libztcl-speech, the C ABI of ztcl::speech (bindings/c/ztcl/speech.h)");
        sp_step.dependOn(&b.addInstallArtifact(sp, .{}).step);
    }
    // The stub library of a C extension (src/tclstub.zig). It exports C
    // symbols, so its test has a program of its own.
    test_step.dependOn(&b.addRunArtifact(addTest(b, .{ .name = "tclstub-unit", .root_module = b.createModule(.{
        .root_source_file = b.path("src/tclstub.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    }) })).step);
    // The interactive shell of the `ztcl` program.
    const shell_tests = addTest(b, .{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/shell_tests.zig"),
        .target = target,
        .optimize = optimize,
    }) });
    test_step.dependOn(&b.addRunArtifact(shell_tests).step);
    b.step("test-shell", "Run the tests of the shell").dependOn(&b.addRunArtifact(shell_tests).step);

    // The stubs table of a C package in WebAssembly (docs/dev/cext-tasks/04w-wasm-bridge.md).
    // It links into the package and is never part of ztcl.
    // arm64 Linux and x86-64 Windows have the va_list of src/cext/va.zig.
    const stubs_step = b.step("test-cext", "Run the tests of the stubs table of C packages");
    const stubs_tests = addTest(b, .{ .root_module = addCextStubs(b, target, optimize) });
    test_step.dependOn(&b.addRunArtifact(stubs_tests).step);
    stubs_step.dependOn(&b.addRunArtifact(stubs_tests).step);
    const stubs_lib = b.addLibrary(.{ .name = "ztclstubs", .linkage = .static, .root_module = addCextStubs(
        b,
        b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .wasi }),
        .ReleaseFast,
    ) });
    b.step("cext-stubs", "Build zig-out/lib/libztclstubs.a for C packages in WebAssembly").dependOn(&b.addInstallArtifact(stubs_lib, .{}).step);

    // The check of the async canonical ABI of WASI 0.3 (docs/dev/wasi-tasks/04-async-abi.md).
    // `wasm-tools` makes the component from the core module and the WIT files.
    // `-Dwasi-lift=callback` builds the form with the async lift and a callback.
    const lift = b.option(enum { sync, callback }, "wasi-lift", "The lift of run in wasi-spike: sync (default) or callback") orelse .sync;
    const spike_mod = b.createModule(.{
        .root_source_file = b.path(if (lift == .sync) "tools/wasm/wasi-spike/spike.zig" else "tools/wasm/wasi-spike/callback.zig"),
        .target = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .freestanding }),
        .optimize = .ReleaseSmall,
    });
    spike_mod.addImport("async", b.createModule(.{ .root_source_file = b.path("src/wasi/async.zig") }));
    const spike_core = b.addExecutable(.{ .name = "wasi-spike", .root_module = spike_mod });
    spike_core.entry = .disabled;
    spike_core.root_module.export_symbol_names = if (lift == .sync)
        &.{ "wasi:cli/run@0.3.2#run", "cabi_realloc" }
    else
        &.{ "[async-lift]wasi:cli/run@0.3.2#run", "[callback][async-lift]wasi:cli/run@0.3.2#run", "cabi_realloc" };
    const embed = b.addSystemCommand(&.{ "wasm-tools", "component", "embed", "--world", "spike" });
    embed.addDirectoryArg(b.path("tools/wasm/wasi-spike/wit"));
    embed.addArtifactArg(spike_core);
    embed.addArg("-o");
    const embedded = embed.addOutputFileArg("wasi-spike.embed.wasm");
    const new = b.addSystemCommand(&.{ "wasm-tools", "component", "new" });
    new.addFileArg(embedded);
    new.addArg("-o");
    const component = new.addOutputFileArg("wasi-spike.component.wasm");
    b.step("wasi-spike", "Build zig-out/bin/wasi-spike.component.wasm, the check of WASI 0.3 (needs wasm-tools)")
        .dependOn(&b.addInstallBinFile(component, "wasi-spike.component.wasm").step);

    // The bindings of WASI 0.3 (docs/dev/wasi-tasks/05-wit-bindings.md)
    // and the command table of the shell come from the build (generated
    // below, ztcl#2365). The tests of the generators run here.
    test_step.dependOn(&b.addRunArtifact(addTest(b, .{ .root_module = b.createModule(.{
        .root_source_file = b.path("tools/wasm/witgen/witgen.zig"),
        .target = b.graph.host,
        .imports = &.{.{ .name = "wit", .module = b.createModule(.{ .root_source_file = b.path("src/wasmrt/wit.zig") }) }},
    }) })).step);
    // The table of the Web IDL (#251 task 04): `zig build webidl` writes
    // web/webidl-table.mjs, which is not in git (ztcl#2365). The pages of
    // web/ import it, so `zig build wasm-host` writes it too.
    const webidl_exe = b.addExecutable(.{ .name = "webidl", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/wasm/webidl/main.zig"),
        .target = b.graph.host,
        .optimize = .Debug,
    }) });
    const webidl_run = b.addRunArtifact(webidl_exe);
    webidl_run.setCwd(b.path("."));
    webidl_run.addArgs(&.{ "tools/wasm/webidl/idl", "web/webidl-table.mjs" });
    webidl_run.has_side_effects = true;
    b.step("webidl", "Write web/webidl-table.mjs from tools/wasm/webidl/idl/").dependOn(&webidl_run.step);
    test_step.dependOn(&b.addRunArtifact(addTest(b, .{ .root_module = b.createModule(.{
        .root_source_file = b.path("tools/wasm/webidl/webidl.zig"),
        .target = b.graph.host,
    }) })).step);
    test_step.dependOn(&b.addRunArtifact(addTest(b, .{ .root_module = b.createModule(.{
        .root_source_file = b.path("tools/wasm/wasm-pack.zig"),
        .target = b.graph.host,
    }) })).step);
    // The check of the bindings: a component that imports each function
    // of the WASI 0.3 bindings (needs wasm-tools).
    const bind_mod = b.createModule(.{
        .root_source_file = b.path("tools/wasm/witgen/check.zig"),
        .target = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .freestanding }),
        .optimize = .ReleaseSmall,
    });
    bind_mod.addImport("p3", gen.p3);
    const bind_core = b.addExecutable(.{ .name = "wasi-bindings", .root_module = bind_mod });
    bind_core.entry = .disabled;
    bind_core.root_module.export_symbol_names = &.{ "wasi:cli/run@0.3.2#run", "cabi_realloc" };
    const bind_embed = b.addSystemCommand(&.{ "wasm-tools", "component", "embed", "--world", "ztcl:cli/command" });
    bind_embed.addDirectoryArg(b.path("wit"));
    bind_embed.addArtifactArg(bind_core);
    bind_embed.addArg("-o");
    const bind_embedded = bind_embed.addOutputFileArg("wasi-bindings.embed.wasm");
    const bind_new = b.addSystemCommand(&.{ "wasm-tools", "component", "new" });
    bind_new.addFileArg(bind_embedded);
    bind_new.addArg("-o");
    const bind_component = bind_new.addOutputFileArg("wasi-bindings.component.wasm");
    b.step("wasi-bindings", "Build zig-out/bin/wasi-bindings.component.wasm, the check of the WASI 0.3 bindings (needs wasm-tools)")
        .dependOn(&b.addInstallBinFile(bind_component, "wasi-bindings.component.wasm").step);

    // The `ztcl` command component of WASI 0.3.2 (docs/dev/wasi-tasks/06-native.md):
    // the core module of src/cli/wasi_run.zig imports only WASI 0.3.2
    // functions, and `wasm-tools` makes the component (needs wasm-tools).
    const p3_target = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .wasi });
    const p3_lib = b.createModule(.{ .root_source_file = b.path("src/ztcl.zig"), .target = p3_target, .optimize = .ReleaseFast });
    p3_lib.addOptions("build_options", gc_options);
    addVt(b, p3_lib, p3_target, .ReleaseFast);
    const p3_core = b.addExecutable(.{ .name = "ztcl-p3", .root_module = b.createModule(.{
        .root_source_file = b.path("src/cli/wasi_run.zig"),
        .target = p3_target,
        .optimize = .ReleaseFast,
        .strip = true,
        .imports = &.{
            .{ .name = "ztcl", .module = p3_lib },
            .{ .name = "runner", .module = b.createModule(.{
                .root_source_file = b.path("src/cli/main.zig"),
                .target = p3_target,
                .optimize = .ReleaseFast,
                .imports = &.{.{ .name = "ztcl", .module = p3_lib }},
            }) },
        },
    }) });
    p3_core.entry = .disabled;
    p3_core.stack_size = 8 << 20;
    p3_core.root_module.export_symbol_names = &.{ "wasi:cli/run@0.3.2#run", "cabi_realloc" };
    const p3_embed = b.addSystemCommand(&.{ "wasm-tools", "component", "embed", "--world", "ztcl:cli/command" });
    p3_embed.addDirectoryArg(b.path("wit"));
    p3_embed.addArtifactArg(p3_core);
    p3_embed.addArg("-o");
    const p3_embedded = p3_embed.addOutputFileArg("ztcl.embed.wasm");
    const p3_new = b.addSystemCommand(&.{ "wasm-tools", "component", "new" });
    p3_new.addFileArg(p3_embedded);
    p3_new.addArg("-o");
    const p3_component = p3_new.addOutputFileArg("ztcl.component.wasm");
    const p3_install = b.addInstallBinFile(p3_component, "ztcl.component.wasm");
    b.step("wasi-component", "Build zig-out/bin/ztcl.component.wasm, the command component of WASI 0.3.2 (needs wasm-tools)")
        .dependOn(&p3_install.step);
    // `-Dwasi=p3` with a WASI target: `zig build` installs the command
    // component of WASI 0.3.2 in place of the preview 1 module.
    const wasi_abi = b.option(enum { p1, p3 }, "wasi", "The WASI of -Dtarget=wasm32-wasi: p1 (default, zig-out/bin/ztcl.wasm) or p3 (zig-out/bin/ztcl.component.wasm, needs wasm-tools)") orelse .p1;
    const p3_default = t.os.tag == .wasi and wasi_abi == .p3;

    // The `ztcl` program and the benchmark always build in ReleaseFast.
    const fast = b.createModule(.{
        .root_source_file = b.path("src/ztcl.zig"),
        .target = target,
        .optimize = runner_optimize,
        .sanitize_thread = tsan,
        .link_libc = libc,
    });
    fast.addOptions("build_options", gc_options);
    addVt(b, fast, target, runner_optimize);
    if (aot_region) addAotRegion(b, fast, target);

    const exe = b.addExecutable(.{ .name = "ztcl", .root_module = b.createModule(.{
        .root_source_file = b.path("src/cli/main.zig"),
        .target = target,
        .optimize = runner_optimize,
        .strip = if (strip) true else null,
        .sanitize_thread = tsan,
        .link_libc = libc,
        .imports = &.{.{ .name = "ztcl", .module = fast }},
    }) });
    // The interpreter can use 5 MiB of native stack (`max_native`), as
    // in the WebAssembly library.
    if (t.os.tag == .wasi) exe.stack_size = 8 << 20;
    if (t.os.tag == .macos) exe.headerpad_size = 0x1000;
    if (t.abi.isAndroid()) androidPages(exe);
    if (t.os.tag == .macos) {
        // The macOS ztcl gets a new ad hoc signature with the entitlement
        // of `ztcl::vm`, from the signer of `ztcl build` (src/cli/macho.zig).
        const run = b.addRunArtifact(machoSigner(b));
        run.addArtifactArg(exe);
        const signed = run.addOutputFileArg("ztcl");
        run.addArgs(&.{ "ztcl", "com.apple.security.virtualization", "com.apple.security.cs.allow-jit" });
        if (!edge) b.getInstallStep().dependOn(&b.addInstallBinFile(signed, "ztcl").step);
    } else if (p3_default) {
        b.getInstallStep().dependOn(&p3_install.step);
    } else if (!edge) b.installArtifact(exe);

    // The two steps of `./dev loop` (tools/dev/loop/loop.tcl): the program
    // and the unit tests with the incremental compile of Zig, on its own
    // x86-64 backend. No landing and no release uses them.
    var dev_ready: ?*std.Build.Step = null;
    var dev_module: ?*std.Build.Module = null;
    var dev_root: ?*std.Build.Module = null;
    const dev = b.step("dev", "Build the program of ./dev loop into zig-out/dev (x86-64 Linux)");
    const dev_test = b.step("dev-test", "Build the unit tests of ./dev loop into zig-out/dev (x86-64 Linux)");
    if (t.os.tag == .linux and t.cpu.arch == .x86_64 and runner_optimize == .debug and optimize == .debug) {
        const to: std.Build.Step.InstallArtifact.Options = .{ .dest_dir = .{ .override = .{ .custom = "dev" } } };
        // The two programs of the loop build with the options of the runner,
        // with one change: the JIT slots stay out of the .bss
        // (src/jit/mem.zig). The incremental linker of Zig writes that .bss
        // into the image, and a 32-bit relocation of the image then
        // overflows. A copy of the runner options holds jit_space off for
        // these two steps only; `zig build` keeps the slots.
        const dev_options = b.addOptions();
        dev_options.contents.appendSlice(b.allocator, std.mem.replaceOwned(u8, b.allocator, gc_options.contents.items, "jit_space: bool = true;", "jit_space: bool = false;") catch @panic("OOM")) catch @panic("OOM");
        const dev_lib = b.createModule(.{
            .root_source_file = b.path("src/ztcl.zig"),
            .target = target,
            .optimize = runner_optimize,
            .sanitize_thread = tsan,
            .link_libc = libc,
        });
        dev_lib.addOptions("build_options", dev_options);
        addVt(b, dev_lib, target, runner_optimize);
        if (aot_region) addAotRegion(b, dev_lib, target);
        dev_module = dev_lib;
        const prog = b.addExecutable(.{ .name = "ztcl", .root_module = b.createModule(.{
            .root_source_file = b.path("src/cli/main.zig"),
            .target = target,
            .optimize = runner_optimize,
            .sanitize_thread = tsan,
            .link_libc = libc,
            .imports = &.{.{ .name = "ztcl", .module = dev_lib }},
        }) });
        prog.incremental = true;
        dev_root = prog.root_module;
        const put_prog = b.addInstallArtifact(prog, to);
        const unit = b.addTest(.{ .name = "ztcl-unit", .root_module = dev_lib, .test_runner = .{ .path = b.path("tools/build/test_runner.zig"), .mode = .server } });
        unit.incremental = true;
        const put_unit = b.addInstallArtifact(unit, to);
        // The server of the loop writes a number into zig-out/dev/ask. Both
        // compiles wait for its copy, so they read each edit from before it,
        // and ask-done has it only after both installs.
        const files = b.addWriteFiles();
        const ask = files.addCopyFile(b.path("zig-out/dev/ask"), "ask");
        prog.step.dependOn(&files.step);
        unit.step.dependOn(&files.step);
        const seen = b.addInstallFile(ask, "dev/ask-seen");
        const ready = b.addInstallFile(ask, "dev/ask-done");
        ready.step.dependOn(&put_prog.step);
        ready.step.dependOn(&put_unit.step);
        dev_ready = &ready.step;
        dev.dependOn(&seen.step);
        dev.dependOn(&ready.step);
        dev_test.dependOn(&seen.step);
        dev_test.dependOn(&ready.step);
    } else {
        const fail = b.addFail("./dev loop is for a Debug build of x86-64 Linux");
        dev.dependOn(&fail.step);
        dev_test.dependOn(&fail.step);
    }

    // `zig build book`: the PDF of the book, from book/ with the commands
    // ztcl::pdf and ztcl::typeset of this `ztcl` program. The build runs each
    // example with the flag `run` and fails when its output differs.
    {
        const book = b.addRunArtifact(exe);
        book.addArgs(&.{ "--allow", "channels,file,exec", "--exec-allow", "sh", "--tclsh" });
        book.addFileArg(b.path("book/build.tcl"));
        book.addArtifactArg(exe);
        const pdf_out = book.addOutputFileArg("ztcl-book.pdf");
        book.has_side_effects = true;
        b.step("book", "Build zig-out/book/ztcl-book.pdf from book/ and check its examples").dependOn(&b.addInstallFileWithDir(pdf_out, .{ .custom = "book" }, "ztcl-book.pdf").step);
    }

    // `zig build runtimes`: the `ztcl` program of each target of `ztcl build`,
    // in ReleaseSmall and stripped, in lib/ztcl/runtime/TARGET/.
    const runtimes = b.step("runtimes", "Build the runtime binary of each target of ztcl build");
    var rt_mods: [runtime_targets.len]*std.Build.Module = undefined;
    for (runtime_targets, 0..) |name, ri| {
        const rt = b.resolveTargetQuery(std.Target.Query.parse(.{ .arch_os_abi = name }) catch unreachable);
        const r = rt.result;
        const opts = b.addOptions();
        opts.addOption(bool, "gc_precise", false);
        opts.addOption(bool, "aot", false);
        opts.addOption(bool, "jit", (r.cpu.arch == .x86_64 and (r.os.tag == .linux or r.os.tag == .windows)) or (r.cpu.arch == .aarch64 and (r.os.tag == .linux or r.os.tag == .macos)));
        opts.addOption(bool, "jit_bug", false);
        opts.addOption(bool, "aot_region", false);
        addModuleOptions(b, opts, on);
        opts.addOption(usize, "size_plant", 0);
        opts.addOption(bool, "tsan_plant", false);
        const lib = b.createModule(.{ .root_source_file = b.path("src/ztcl.zig"), .target = rt, .optimize = .small });
        lib.addOptions("build_options", opts);
        addVt(b, lib, rt, .small);
        rt_mods[ri] = lib;
        const rexe = b.addExecutable(.{ .name = "ztcl", .root_module = b.createModule(.{
            .root_source_file = b.path("src/cli/main.zig"),
            .target = rt,
            .optimize = .small,
            .strip = true,
            .imports = &.{.{ .name = "ztcl", .module = lib }},
        }) });
        // Space after the load commands, for the code signature that
        // `ztcl build` adds to a Mach-O file.
        if (r.os.tag == .macos) rexe.headerpad_size = 0x1000;
        const inst = b.addInstallArtifact(rexe, .{ .dest_dir = .{ .override = .{ .custom = b.fmt("lib/ztcl/runtime/{s}", .{name}) } } });
        runtimes.dependOn(&inst.step);
    }

    // `zig build embed`: libztcl-embed.a and include/ztcl.h, the C API of
    // src/capi.zig for this target. `zig build ios`: the library for iOS
    // devices and for the arm64 and x86-64 simulators, in
    // lib/ios/TARGET/. An iOS build has no JIT.
    const embed_step = b.step("embed", "Build zig-out/lib/libztcl-embed.a, the C API of include/ztcl.h");
    embed_step.dependOn(&b.addInstallArtifact(addEmbed(b, target, runner_optimize, on, ztcl_version), .{}).step);
    // The header comes from the model of the C API, in the build: a
    // bindgen of the host writes it, so a build for another target has it.
    const bindgen = bindgenExe(b, gc_options, libc);
    const header_run = b.addRunArtifact(bindgen);
    header_run.setCwd(b.path("."));
    header_run.addArg("-out");
    const header_dir = header_run.addOutputDirectoryArg("bindgen");
    header_run.addArg("-json");
    _ = header_run.addOutputFileArg("ztcl.json");
    header_run.has_side_effects = true;
    const header = header_dir.path(b, "include/ztcl.h");
    embed_step.dependOn(&b.addInstallHeaderFile(header, "ztcl.h").step);
    const ios_step = b.step("ios", "Build libztcl-embed.a for iOS devices and simulators into lib/ios/TARGET");
    for (ios_targets) |name| {
        const it = b.resolveTargetQuery(std.Target.Query.parse(.{ .arch_os_abi = name }) catch unreachable);
        const lib = addEmbed(b, it, optimize, on, ztcl_version);
        ios_step.dependOn(&b.addInstallArtifact(lib, .{ .dest_dir = .{ .override = .{ .custom = b.fmt("lib/ios/{s}", .{name}) } } }).step);
    }
    ios_step.dependOn(&b.addInstallHeaderFile(header, "ztcl.h").step);
    // `zig build ports -Dports-main=FILE`: the Zig program of the ports of
    // the command reference (tools/docs/ports.tcl), with the module ztcl
    // of this checkout, as zig-out/bin/ztcl-ports.
    const ports_step = b.step("ports", "Build the Zig program of the ports of the reference (-Dports-main=FILE)");
    if (b.option([]const u8, "ports-main", "The main.zig of tools/docs/ports.tcl for `zig build ports`")) |main| {
        const pexe = b.addExecutable(.{ .name = "ztcl-ports", .root_module = b.createModule(.{
            .root_source_file = .{ .cwd_relative = main },
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "ztcl", .module = ztcl }},
        }) });
        ports_step.dependOn(&b.addInstallArtifact(pexe, .{}).step);
    }
    const capi_mod = b.createModule(.{ .root_source_file = b.path("src/capi.zig"), .target = target, .optimize = optimize, .link_libc = true, .imports = &.{.{ .name = "ztcl", .module = ztcl }} });
    // `zig build bindgen`: include/ztcl.h and the Go and Rust bindings
    // from the model src/api/ztcl.zig (tools/bindgen/main.zig, #1924),
    // written into the tree. The files are not in git (ztcl#2365): the
    // tag of a release has the Go and Rust files (tools/release/tag.tcl).
    {
        const run_bg = b.addRunArtifact(bindgen);
        run_bg.setCwd(b.path("."));
        run_bg.has_side_effects = true;
        b.step("bindgen", "Write include/ztcl.h and bindings/ from src/api/ztcl.zig").dependOn(&run_bg.step);
    }
    // `zig build api-dump`: the table of the exports of the C API of
    // ztcl, with the C signature and the core function of each one
    // (tools/api-dump.zig), in zig-out/api/ztcl-capi.tsv. It also has the
    // exports of ztcl::speech, the slots of tclSlot at the level of
    // -Dtcl-api, and the commands of tclCommand.
    {
        const dump = b.addExecutable(.{ .name = "api-dump", .root_module = b.createModule(.{
            .root_source_file = b.path("tools/api-dump.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{.{ .name = "capi", .module = capi_mod }},
        }) });
        const run_dump = b.addRunArtifact(dump);
        const out = run_dump.addOutputFileArg("ztcl-capi.tsv");
        const step = b.step("api-dump", "Write zig-out/api/ztcl-capi.tsv: each export of the C API with its C signature and core function");
        step.dependOn(&b.addInstallFileWithDir(out, .prefix, "api/ztcl-capi.tsv").step);
    }
    const capi_run = b.addRunArtifact(addTest(b, .{ .root_module = capi_mod }));
    test_step.dependOn(&capi_run.step);
    b.step("test-capi", "Run the tests of the C API of ztcl (src/capi.zig)").dependOn(&capi_run.step);
    // The shards of the unit tests go after the other tests of the step,
    // so that the build runner starts the compile of the other tests
    // before the runs of the shards fill the cores.
    if (test_unit) {
        for (0..shards) |k| {
            const run = b.addRunArtifact(tests);
            run.addArg(b.fmt("--shard={d}/{d}", .{ k, shards }));
            test_step.dependOn(&run.step);
        }
    }

    // `zig build app-runtime -Dapp-target=T -Ddrop=...`: the runtime of
    // `ztcl build --strip`, in bin/. It runs only a payload, so it has no
    // shell and no tools. ReleaseSmall and stripped, as `runtimes`.
    {
        const app_step = b.step("app-runtime", "Build bin/ztcl, the runtime of ztcl build --strip, with -Ddrop");
        const app_name = b.option([]const u8, "app-target", "The target of zig build app-runtime, such as x86_64-linux (default: the host)");
        const at = if (app_name) |n|
            b.resolveTargetQuery(std.Target.Query.parse(.{ .arch_os_abi = n }) catch @panic("-Dapp-target: unknown target"))
        else if (edge and target.query.cpu_arch != null)
            target
        else
            b.resolveTargetQuery(std.Target.Query.parse(.{ .arch_os_abi = b.fmt("{s}-{s}", .{ @tagName(b.graph.host.result.cpu.arch), @tagName(b.graph.host.result.os.tag) }) }) catch unreachable);
        const r = at.result;
        const app: AppRuntime = .{
            .drop = drop,
            .jit = jit_given orelse !edge,
            .on = on,
            .observe = observe_on,
            .tzdata = tzdata_on,
            .enc_tables = enc_tables_given orelse if (edge) false else null,
            .size_plant = size_plant,
        };
        const app_install = b.addInstallArtifact(addAppRuntime(b, at, app), .{});
        app_step.dependOn(&app_install.step);
        // With the profile edge, `zig build` installs the app runtime.
        if (edge) b.getInstallStep().dependOn(&app_install.step);

        // `zig build edge-runtimes`: the runtime of -Dprofile=edge for each
        // target of `edge_targets`, in lib/ztcl/runtime-edge/TARGET/. A
        // folder has the name of the target of `ztcl build`, so
        // ZTCL_RUNTIME_DIR can name lib/ztcl/runtime-edge.
        const edge_step = b.step("edge-runtimes", "Build the runtime of -Dprofile=edge for x86-64 and arm64 Linux and for WASI, and print the sizes");
        const sizes = b.addRunArtifact(b.addExecutable(.{ .name = "print-size", .root_module = b.createModule(.{
            .root_source_file = b.path("tools/build/print_size.zig"),
            .target = b.graph.host,
            .optimize = .Debug,
        }) }));
        sizes.has_side_effects = true;
        sizes.stdio = .inherit;
        for (edge_targets) |et| {
            const rt = b.resolveTargetQuery(std.Target.Query.parse(.{ .arch_os_abi = et.query }) catch unreachable);
            var cfg = app;
            cfg.drop = edge_drops;
            cfg.jit = jit_given orelse false;
            cfg.on = edge_on;
            cfg.observe = observe_given orelse false;
            cfg.tzdata = tzdata_given orelse false;
            cfg.enc_tables = enc_tables_given orelse false;
            const eexe = addAppRuntime(b, rt, cfg);
            edge_step.dependOn(&b.addInstallArtifact(eexe, .{ .dest_dir = .{ .override = .{ .custom = b.fmt("lib/ztcl/runtime-edge/{s}", .{et.name}) } } }).step);
            sizes.addArg(b.fmt("edge-{s}", .{et.name}));
            sizes.addArtifactArg(eexe);
        }
        edge_step.dependOn(&sizes.step);

        // `zig build runtime-lib`: lib/libztcl-runtime.a, the runtime as a
        // static library that exports `main`, for the native extensions
        // of a project (ztcl#2379, src/native_ext.zig). `ztcl build`
        // links it with the archives of the extensions and a table of
        // them (`ztcl_native_langs`). Position-independent, for the PIE
        // of a linker such as the one of cargo.
        const lopts = b.addOptions();
        lopts.addOption(bool, "gc_precise", false);
        lopts.addOption(bool, "aot", false);
        lopts.addOption(bool, "jit", !features_table.listHas(drop, "jit") and ((r.cpu.arch == .x86_64 and (r.os.tag == .linux or r.os.tag == .windows)) or (r.cpu.arch == .aarch64 and (r.os.tag == .linux or r.os.tag == .macos))));
        lopts.addOption(bool, "jit_bug", false);
        lopts.addOption(bool, "aot_region", false);
        addModuleOptions(b, lopts, on);
        lopts.addOption(usize, "size_plant", 0);
        lopts.addOption(bool, "tsan_plant", false);
        lopts.addOption([]const u8, "drop", drop);
        lopts.addOption(bool, "app_only", true);
        lopts.addOption(bool, "native_ext", true);
        const llib = b.createModule(.{ .root_source_file = b.path("src/ztcl.zig"), .target = at, .optimize = .small, .link_libc = true, .pic = true });
        llib.addOptions("build_options", lopts);
        addVt(b, llib, at, .small);
        const rlib = b.addLibrary(.{ .name = "ztcl-runtime", .linkage = .static, .root_module = b.createModule(.{
            .root_source_file = b.path("src/cli/main.zig"),
            .target = at,
            .optimize = .small,
            .link_libc = true,
            .pic = true,
            .imports = &.{.{ .name = "ztcl", .module = llib }},
        }) });
        rlib.bundle_compiler_rt = true;
        b.step("runtime-lib", "Build lib/libztcl-runtime.a, the runtime of the native extensions, with -Dapp-target").dependOn(&b.addInstallArtifact(rlib, .{}).step);
    }

    const run = b.addRunArtifact(exe);
    run.addPassthruArgs();
    b.step("run", "Run a script: zig build run -- script.tcl").dependOn(&run.step);

    const bench_exe = b.addExecutable(.{ .name = "ztcl-bench", .root_module = b.createModule(.{
        .root_source_file = b.path("bench/bench.zig"),
        .target = target,
        .optimize = .fast,
        .imports = &.{.{ .name = "ztcl", .module = fast }},
    }) });
    const bench_run = b.addRunArtifact(bench_exe);
    bench_run.addPassthruArgs();
    const bench_step = b.step("bench", "Run the benchmarks of the point procs and of the metrics");
    bench_step.dependOn(&bench_run.step);
    // The time of one record of the metrics core (docs/dev/metrics.md).
    // It runs after the point procs, so that each one has the CPU alone.
    const metrics_exe = b.addExecutable(.{ .name = "metrics-bench", .root_module = b.createModule(.{
        .root_source_file = b.path("src/metrics/bench.zig"),
        .target = target,
        .optimize = .fast,
    }) });
    const metrics_run = b.addRunArtifact(metrics_exe);
    metrics_run.step.dependOn(&bench_run.step);
    bench_step.dependOn(&metrics_run.step);
    b.step("metrics-bench", "Run the benchmark of the metrics").dependOn(&b.addRunArtifact(metrics_exe).step);

    // The load client of `ztcl serve` (#1394).
    if (target.result.os.tag == .linux or target.result.os.tag == .macos) {
        b.step("serve-load", "Install zig-out/bin/serve-load, the load client of ztcl serve").dependOn(&b.addInstallArtifact(b.addExecutable(.{ .name = "serve-load", .root_module = b.createModule(.{
            .root_source_file = b.path("tools/test/serve-load.zig"),
            .target = target,
            .optimize = .fast,
            .imports = &.{.{ .name = "aio", .module = b.createModule(.{ .root_source_file = b.path("src/aio/aio.zig"), .target = target, .optimize = .fast }) }},
        }) }), .{}).step);
    }

    // The full compile of an app (tools/bench/compile-bench.zig).
    const cbench_exe = b.addExecutable(.{ .name = "compile-bench", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/bench/compile-bench.zig"),
        .target = target,
        .optimize = .fast,
        .imports = &.{.{ .name = "ztcl", .module = fast }},
    }) });
    const cbench_run = b.addRunArtifact(cbench_exe);
    cbench_run.addPassthruArgs();
    b.step("compile-bench", "Print the time of the full compile of an app: zig build compile-bench -- FILE... [-- FILE...]").dependOn(&cbench_run.step);
    b.step("compile-bench-exe", "Install zig-out/bin/compile-bench").dependOn(&b.addInstallArtifact(cbench_exe, .{}).step);

    // The suite runner: the runner with the test commands of
    // tools/build/suite_cmds.zig. Only `zig build suite-runner` builds it.
    const runner_mod = b.createModule(.{
        .root_source_file = b.path("src/cli/main.zig"),
        .target = target,
        .optimize = runner_optimize,
        .imports = &.{.{ .name = "ztcl", .module = fast }},
    });
    const suite_exe = b.addExecutable(.{ .name = "ztcl-suite", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/build/suite_cmds.zig"),
        .target = target,
        .optimize = runner_optimize,
        .imports = &.{ .{ .name = "ztcl", .module = fast }, .{ .name = "runner", .module = runner_mod } },
    }) });
    if (t.abi.isAndroid()) androidPages(suite_exe);
    b.step("suite-runner", "Build the runner with the test commands").dependOn(&b.addInstallArtifact(suite_exe, .{}).step);

    // The census of loops for tier 2.
    const census_exe = b.addExecutable(.{ .name = "jit-census", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/jit/jit-census.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "ztcl", .module = ztcl }},
    }) });
    const census_run = b.addRunArtifact(census_exe);
    census_run.setCwd(b.path("."));
    census_run.addPassthruArgs();
    b.step("jit-census", "Count the loops that tier 2 can compile").dependOn(&census_run.step);

    // The hot machine code of the JIT from samples of perf.
    const hot_exe = b.addExecutable(.{ .name = "jit-hot", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/jit/jit-hot.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "ztcl", .module = ztcl }},
    }) });
    const hot_run = b.addRunArtifact(hot_exe);
    hot_run.setCwd(b.path("."));
    hot_run.addPassthruArgs();
    b.step("jit-hot", "Print the hot machine code of the JIT from samples of perf").dependOn(&hot_run.step);

    // The proofs of the rules of the JIT for x86-64.
    const prove_exe = b.addExecutable(.{ .name = "jit-prove", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/jit/jit-prove.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "ztcl", .module = ztcl }},
    }) });
    const prove_run = b.addRunArtifact(prove_exe);
    prove_run.setCwd(b.path("."));
    prove_run.addPassthruArgs();
    b.step("jit-prove", "Prove the rules of the JIT for x86-64").dependOn(&prove_run.step);

    // A sample disk of the writers of boot images, for the checks of the
    // tools of the system (the check image-writers of ./dev check).
    const image_exe = b.addExecutable(.{ .name = "image-sample", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/build/image-sample.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "ztcl", .module = ztcl }},
    }) });
    const image_run = b.addRunArtifact(image_exe);
    image_run.addPassthruArgs();
    b.step("image-sample", "Write a sample boot disk of the image writers: zig build image-sample -- OUT").dependOn(&image_run.step);

    // The zone data of the build from a folder of zic (tools/fetch/tzdata-update.tcl).
    const tzpack_exe = b.addExecutable(.{ .name = "tzpack", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/gen/tzpack.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "ztcl", .module = ztcl }},
    }) });
    const tzpack_run = b.addRunArtifact(tzpack_exe);
    tzpack_run.addPassthruArgs();
    b.step("tzpack", "Pack a folder of TZif files into the zone data: zig build tzpack -- DIR VERSION OUT").dependOn(&tzpack_run.step);

    // The encoding tables of the build from library/encoding of Tcl.
    const encpack_exe = b.addExecutable(.{ .name = "encpack", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/gen/encpack.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "ztcl", .module = ztcl }},
    }) });
    const encpack_run = b.addRunArtifact(encpack_exe);
    encpack_run.addPassthruArgs();
    b.step("encpack", "Pack the .enc files of Tcl into the encoding tables: zig build encpack -- DIR VERSION OUT").dependOn(&encpack_run.step);

    // ztinit, the first process of a boot image: a static program with no
    // libc for x86-64 and arm64 Linux, with the settings file and the
    // kernel command line of src/image/ (the check ztinit of ./dev check).
    const ztinit_step = b.step("ztinit", "Build ztinit, the first process of a boot image, for x86-64 and arm64 Linux");
    for ([_]std.Target.Cpu.Arch{ .x86_64, .aarch64 }) |arch| {
        const tgt = b.resolveTargetQuery(.{ .cpu_arch = arch, .os_tag = .linux, .abi = .musl });
        const part = struct {
            fn mod(bb: *std.Build, file: []const u8, rt: std.Build.ResolvedTarget) *std.Build.Module {
                return bb.createModule(.{ .root_source_file = bb.path(file), .target = rt, .optimize = .ReleaseSmall });
            }
        };
        const init_exe = b.addExecutable(.{ .name = b.fmt("ztinit-{s}", .{@tagName(arch)}), .root_module = b.createModule(.{
            .root_source_file = b.path("tools/boot/ztinit.zig"),
            .target = tgt,
            .optimize = .ReleaseSmall,
            .strip = true,
            .imports = &.{
                .{ .name = "bootconf", .module = part.mod(b, "src/image/bootconf.zig", tgt) },
                .{ .name = "cmdline", .module = part.mod(b, "src/image/cmdline.zig", tgt) },
            },
        }) });
        ztinit_step.dependOn(&b.addInstallArtifact(init_exe, .{}).step);
    }

    // The guest agent of ztcl::vm (tools/vm-guest/agent.zig,
    // docs/dev/vm-agent.md): a static program with no libc for x86-64 and
    // arm64 Linux. A project that boots its own root disk with
    // `init=/sbin/ztcl-agent` builds it from the package of ztcl with
    // `dep.artifact("ztcl-agent-x86_64")` (ztcl#2341).
    const agent_step = b.step("vm-agent", "Build the guest agent of ztcl::vm for x86-64 and arm64 Linux");
    for ([_]std.Target.Cpu.Arch{ .x86_64, .aarch64 }) |arch| {
        const agent_exe = b.addExecutable(.{ .name = b.fmt("ztcl-agent-{s}", .{@tagName(arch)}), .root_module = b.createModule(.{
            .root_source_file = b.path("tools/vm-guest/agent.zig"),
            .target = b.resolveTargetQuery(.{ .cpu_arch = arch, .os_tag = .linux, .abi = .musl }),
            .optimize = .ReleaseSmall,
            .strip = true,
        }) });
        agent_step.dependOn(&b.addInstallArtifact(agent_exe, .{}).step);
    }

    // The differential fuzzer of the JIT. It uses the mode of -Doptimize.
    const fuzz_exe = b.addExecutable(.{ .name = "jit-fuzz", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/fuzz/jit-fuzz.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "ztcl", .module = ztcl }},
    }) });
    const fuzz_run = b.addRunArtifact(fuzz_exe);
    fuzz_run.addPassthruArgs();
    b.step("jit-fuzz", "Run the differential fuzzer of the JIT").dependOn(&fuzz_run.step);

    // `zig build oom-fuzz -- FILE.tcl ...`: the scripts of the unit tests
    // with one allocation after the other refused (ztcl#2613).
    const oom_exe = b.addExecutable(.{ .name = "oom-fuzz", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/fuzz/oom-fuzz.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "ztcl", .module = ztcl }},
    }) });
    const oom_run = b.addRunArtifact(oom_exe);
    oom_run.addPassthruArgs();
    b.step("oom-fuzz", "Refuse each allocation of the scripts of the unit tests").dependOn(&oom_run.step);

    // `zig build vm-image-verify -- DIR`: the check of a guest image
    // release with the verifier of ztcl (tools/vm-image-verify).
    const vmiv_exe = b.addExecutable(.{ .name = "vm-image-verify", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/vm-image-verify/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "ztcl", .module = ztcl }},
    }) });
    const vmiv_run = b.addRunArtifact(vmiv_exe);
    vmiv_run.addPassthruArgs();
    b.step("vm-image-verify", "Check a signed guest image release").dependOn(&vmiv_run.step);
    b.step("vm-image-verify-exe", "Build vm-image-verify").dependOn(&b.addInstallArtifact(vmiv_exe, .{}).step);

    // The JSON tools: JSONTestSuite and the fuzzer, the Markdown tools,
    // and the fuzzer of procs. They use the mode of -Doptimize.
    inline for (.{ .{ "json-test", "tools/test/json-test.zig", "Run the files of JSONTestSuite: zig build json-test -- DIR" }, .{ "json-fuzz", "tools/fuzz/json-fuzz.zig", "Run the fuzzer of the JSON parser" }, .{ "markdown-spec", "tools/test/markdown-spec.zig", "Run the spec examples of the Markdown reader (tools/test/markdown-spec.tcl)" }, .{ "markdown-fuzz", "tools/fuzz/markdown-fuzz.zig", "Run the fuzzer of the Markdown reader: zig build markdown-fuzz -- ?--count N? ?--seed N?" }, .{ "proc-fuzz", "tools/fuzz/proc-fuzz.zig", "Compare random procs in the interpreter, the JIT, AOT code, and tclsh: zig build proc-fuzz -- ?--seconds N? ?--seed N?" } }) |jt| {
        const e = b.addExecutable(.{ .name = jt[0], .root_module = b.createModule(.{
            .root_source_file = b.path(jt[1]),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "ztcl", .module = ztcl }},
        }) });
        const r = b.addRunArtifact(e);
        r.addPassthruArgs();
        b.step(jt[0], jt[2]).dependOn(&r.step);
    }
    // The HTML parser (src/html/, ztcl#2112) is a module of its own: it
    // imports only std, so `zig build html-test` compiles it alone, and the
    // job html of CI runs it with no build of ztcl. The step runs its unit
    // tests and the conformance tests of tests/html5lib/.
    const html = b.addModule("html", .{ .root_source_file = b.path("src/html/html.zig"), .target = target, .optimize = optimize, .imports = &.{.{ .name = "bytescan", .module = bytescanModule(b, target, optimize) }} });
    const html_test = b.step("html-test", "Run the tests of the HTML parser: its unit tests and html5lib-tests (tests/html5lib/)");
    // `zig build test` runs the unit tests too (ztcl#2588).
    const html_unit = b.addRunArtifact(addTest(b, .{ .name = "html-unit", .root_module = html }));
    html_test.dependOn(&html_unit.step);
    test_step.dependOn(&html_unit.step);
    const h5 = b.addRunArtifact(b.addExecutable(.{ .name = "html5lib", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/test/html5lib.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "html", .module = html }},
    }) }));
    h5.addDirectoryArg(b.path("tests/html5lib"));
    h5.addPassthruArgs();
    html_test.dependOn(&h5.step);
    // The tests of the vector scan of bytes (src/bytescan.zig), which the
    // tokenizer uses, and the fuzzer and the benchmark of the tokenizer.
    // The benchmark builds in ReleaseFast.
    const bytescan_unit = b.addRunArtifact(addTest(b, .{ .name = "bytescan-unit", .root_module = b.createModule(.{ .root_source_file = b.path("src/bytescan.zig"), .target = target, .optimize = optimize }) }));
    html_test.dependOn(&bytescan_unit.step);
    test_step.dependOn(&bytescan_unit.step);
    const html_fuzz = b.addRunArtifact(b.addExecutable(.{ .name = "html-fuzz", .root_module = b.createModule(.{ .root_source_file = b.path("tools/fuzz/html-fuzz.zig"), .target = target, .optimize = optimize, .imports = &.{.{ .name = "html", .module = html }} }) }));
    html_fuzz.addPassthruArgs();
    b.step("html-fuzz", "Run the fuzzer of the HTML tokenizer: zig build html-fuzz -- ?--seconds N? ?--count N? ?--seed N?").dependOn(&html_fuzz.step);
    const html_fast = b.createModule(.{ .root_source_file = b.path("src/html/html.zig"), .target = target, .optimize = .ReleaseFast, .imports = &.{.{ .name = "bytescan", .module = bytescanModule(b, target, .ReleaseFast) }} });
    const html_bench = b.addRunArtifact(b.addExecutable(.{ .name = "html-bench", .root_module = b.createModule(.{ .root_source_file = b.path("tools/bench/html-bench.zig"), .target = target, .optimize = .ReleaseFast, .imports = &.{.{ .name = "html", .module = html_fast }} }) }));
    html_bench.addPassthruArgs();
    b.step("html-bench", "Print the speed of the HTML tokenizer: zig build html-bench -- FILE|DIR ...").dependOn(&html_bench.step);
    // The spec tests of the wasm engine of `ztcl::wasm` (docs/dev/wasm-engine.md).
    const wspec = b.addExecutable(.{ .name = "wasm-spec", .root_module = b.createModule(.{
        .root_source_file = b.path("src/wasm_spec.zig"),
        .target = target,
        .optimize = .ReleaseSafe,
    }) });
    // src/jit/mem.zig reads the option jit_space of build_options.
    wspec.root_module.addOptions("build_options", gc_options);
    const wspec_run = b.addRunArtifact(wspec);
    wspec_run.addPassthruArgs();
    b.step("wasm-spec", "Run the spec tests of the wasm engine: zig build wasm-spec -- FILE.json...").dependOn(&wspec_run.step);
    // The differential fuzzer of the wasm JIT: interpreter against JIT.
    const wfuzz = b.addExecutable(.{ .name = "wasm-fuzz", .root_module = b.createModule(.{
        .root_source_file = b.path("src/wasm_fuzz.zig"),
        .target = target,
        .optimize = .ReleaseSafe,
    }) });
    wfuzz.root_module.addOptions("build_options", gc_options);
    const wfuzz_run = b.addRunArtifact(wfuzz);
    wfuzz_run.addPassthruArgs();
    b.step("wasm-fuzz", "Compare the wasm JIT with the interpreter on random modules: zig build wasm-fuzz -- ?-seed N? ?-count N?").dependOn(&wfuzz_run.step);
    // The speed bench of the wasm engine: interpreter and JIT on WASI programs.
    const wbench = b.addExecutable(.{ .name = "wasm-bench", .root_module = b.createModule(.{
        .root_source_file = b.path("src/wasm_bench.zig"),
        .target = target,
        .optimize = .ReleaseFast,
    }) });
    wbench.root_module.addOptions("build_options", gc_options);
    const wbench_run = b.addRunArtifact(wbench);
    wbench_run.addPassthruArgs();
    b.step("wasm-bench", "Time the wasm engine on WASI programs: zig build wasm-bench -- ?-runs N? FILE.wasm...").dependOn(&wbench_run.step);
    const wtools = b.step("wasm-bench-exe", "Install wasm-bench, wasm-spec, and wasm-fuzz in zig-out/bin");
    wtools.dependOn(&b.addInstallArtifact(wbench, .{}).step);
    wtools.dependOn(&b.addInstallArtifact(wspec, .{}).step);
    wtools.dependOn(&b.addInstallArtifact(wfuzz, .{}).step);
    // The probe of executable memory: `zig build jit-probe`.
    const probe_exe = b.addExecutable(.{ .name = "jit-probe", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/jit/jit-probe.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "ztcl", .module = ztcl }},
    }) });
    b.step("jit-probe", "Print the state of the executable memory of the JIT").dependOn(&b.addRunArtifact(probe_exe).step);
    // The probe has no meaning on WASI, which has no executable memory.
    if (t.abi.isAndroid()) androidPages(probe_exe);
    if (t.os.tag != .wasi) b.installArtifact(probe_exe);

    var point_mods = std.ArrayList(*std.Build.Module).empty;
    point_mods.appendSlice(b.allocator, &.{ ztcl, fast }) catch @panic("OOM");
    point_mods.appendSlice(b.allocator, &rt_mods) catch @panic("OOM");
    if (dev_module) |m| point_mods.append(b.allocator, m) catch @panic("OOM");
    addPointRuntime(b, point_mods.items, fast);

    // The WebAssembly library: zig-out/lib/ztcl.wasm.
    const wasm = addWasm(b, "ztcl", .none, gc_precise, size_plant, on, false, false);
    b.step("wasm", "Build the WebAssembly library").dependOn(installWasm(b, wasm));

    // The library with the shell of the `ztcl` program (src/wasm_shell.zig):
    // zig-out/lib/ztcl-shell.wasm, for the shell of the site.
    const wasm_shell = addWasm(b, "ztcl-shell", .none, gc_precise, size_plant, on, false, true);
    b.step("wasm-shell", "Build the WebAssembly library with the shell").dependOn(installWasm(b, wasm_shell));

    // The library with wasm SIMD: zig-out/lib/ztcl-simd.wasm. `ztcl.wasm`
    // stays the strict form for a runtime with no SIMD.
    const wasm_simd = addWasmSimd(b, "ztcl-simd", .none, gc_precise, size_plant, on, false, false, true);
    b.step("wasm-simd", "Build the WebAssembly library with SIMD").dependOn(installWasm(b, wasm_simd));

    // The library with the imports of the host: zig-out/lib/ztcl-host.wasm.
    const wasm_host = addWasmForm(b, "ztcl-host", .none, gc_precise, size_plant, on, false, false, false, true);
    // `-Dwasm-names=true` keeps the name section and the debug sections of
    // ztcl-host.wasm, for the size table of tools/bench/wasm-size.tcl. The code
    // and the data stay the same.
    if (b.option(bool, "wasm-names", "Keep the names in ztcl-host.wasm, for tools/bench/wasm-size.tcl") orelse false) wasm_host.root_module.strip = false;
    const wasm_host_step = b.step("wasm-host", "Build the WebAssembly library with the imports of the host");
    wasm_host_step.dependOn(installWasm(b, wasm_host));
    wasm_host_step.dependOn(&webidl_run.step);

    // The runtime of `ztcl compile --wasm`: zig-out/lib/ztcl-aot.wasm.
    // It is the library with the helpers of the JIT as exports.
    const wasm_aot = addWasm(b, "ztcl-aot", .none, gc_precise, size_plant, on, true, false);
    b.step("wasm-aot", "Build the runtime of ztcl compile --wasm").dependOn(installWasm(b, wasm_aot));

    // The core of the VBS enclave of Windows: zig-out/lib/ztcl-enclave-core.lib.
    // See docs/dev/enclave.md.
    const enclave_core = addEnclaveCore(b, size_plant);
    b.step("enclave-core", "Build the library of the VBS enclave of Windows").dependOn(&b.addInstallFile(enclave_core.getEmittedBin(), "lib/ztcl-enclave-core.lib").step);

    // The ztcl unikernel of ztcl#471: zig-out/bin/ztcl-unikernel, an ELF
    // image that `thread::create -isolation vm` boots on KVM.
    const unikernel = addUnikernel(b, size_plant, target);
    b.step("unikernel", "Build the ztcl unikernel for -isolation vm").dependOn(&b.addInstallArtifact(unikernel, .{}).step);

    // The Tcl OS of ztcl#2440 for the board of `-Dboard`:
    // zig-out/tclos/BOARD/ has kernel8.img, kernel8.elf, and config.txt.
    // `-Dtclos-script=FILE` is the script in the image.
    const tclos_board = b.option([]const u8, "board", "The board of the Tcl OS (zig build tclos): pizero2w") orelse "pizero2w";
    const tclos_script = b.option([]const u8, "tclos-script", "The script that the Tcl OS image runs") orelse "tests/tclos/hello.tcl";
    const tclos_exit = b.option(bool, "tclos-qemu-exit", "End QEMU with semihosting after the script of the Tcl OS") orelse false;
    const tclos_fb_test = b.option(bool, "tclos-fb-test", "Draw the test pattern of the framebuffer after the script of the Tcl OS") orelse false;
    const tclos_sd_test = b.option(bool, "tclos-sd-test", "Attach, read, and detach the SD card three times after the script of the Tcl OS") orelse false;
    const tclos_linux_test = b.option(bool, "tclos-linux-test", "Run tests/tclos/program.zig on core 2 after the script of the Tcl OS") orelse false;
    const tclos_boot_test = b.option(bool, "tclos-boot-test", "Start each device of an app on the Tcl OS, draw the test pattern, and write the time of each stage") orelse false;
    const tclos_step = b.step("tclos", "Build the Tcl OS image for a Raspberry Pi: zig build tclos -Dboard=pizero2w");
    if (!std.mem.eql(u8, tclos_board, "pizero2w")) {
        tclos_step.dependOn(&b.addFail(b.fmt("no board {s}: the boards are pizero2w", .{tclos_board})).step);
    } else {
        const tclos = addTclos(b, size_plant, b.path(tclos_script), tclos_exit, tclos_fb_test, tclos_sd_test, tclos_linux_test, tclos_boot_test, ztcl_version);
        const dir = b.fmt("tclos/{s}", .{tclos_board});
        const img = b.addObjCopy(tclos.getEmittedBin(), .{ .format = .binary });
        tclos_step.dependOn(&b.addInstallFile(img.getOutput(), b.fmt("{s}/kernel8.img", .{dir})).step);
        tclos_step.dependOn(&b.addInstallFile(tclos.getEmittedBin(), b.fmt("{s}/kernel8.elf", .{dir})).step);
        tclos_step.dependOn(&b.addInstallFile(b.path("src/uk/pi/config.txt"), b.fmt("{s}/config.txt", .{dir})).step);
    }

    // The libraries of the capability `thread` on the web (task 14):
    // ztcl-threads.wasm shares one memory between the workers, and
    // ztcl-async.wasm gives each worker its own memory.
    const threads_step = b.step("wasm-threads", "Build the WebAssembly libraries with threads");
    for ([_]struct { []const u8, WebThreads }{ .{ "ztcl-threads", .shared }, .{ "ztcl-async", .async } }) |wt| {
        const w = addWasm(b, wt[0], wt[1], gc_precise, size_plant, on, false, false);
        const bin = packedWasm(b, w);
        threads_step.dependOn(&b.addInstallFileWithDir(bin, .lib, b.fmt("{s}.wasm", .{wt[0]})).step);
        // A program that embeds ztcl in its own WebAssembly module, as the
        // web build of ztk, runs its threads in workers of this library:
        // `dependency("ztcl", .{}).namedLazyPath("ztcl-async.wasm")`.
        if (wt[1] == .async) b.addNamedLazyPath("ztcl-async.wasm", bin);
    }
    // Last: each module of src/ in each step gets the shared modules.
    addShared(b);
    addTestNames(b, test_step);
    addCompileStep(b);
    // Last: each part above can add an import.
    if (dev_ready) |ready| copyGenerated(b, dev_root orelse exe.root_module, ready);
}

/// The step `compile`: each compile step that the steps of -Dcompile
/// reach, with no run of a test or a tool. CI compiles them in its build
/// job, and the other jobs run `zig build STEP` on that Zig cache, so no
/// job compiles again (docs/dev/ci-plan.md). A run step on the way, such
/// as a generator of source, runs when a compile step needs its output.
fn cpuQuery(b: *std.Build) std.Target.Query {
    const cpu = b.graph.environ_map.get("ZTCL_CPU") orelse return .{};
    if (cpu.len == 0) return .{};
    // The cache of the configuration does not see the environment: each
    // run with ZTCL_CPU configures again.
    b.graph.poisonCache();
    var query = std.Target.Query.parse(.{ .cpu_features = cpu }) catch std.debug.panic("ZTCL_CPU={s}: not a CPU of this host", .{cpu});
    // A native target has the kernel version and the glibc version of
    // the host, and each compile hash has them. The runners of CI have
    // other kernels, so a job missed each compile of the build job. On
    // Linux the OS and the ABI are named, so the build has the default
    // versions of Zig on each runner.
    if (@import("builtin").os.tag == .linux) {
        query.cpu_arch = @import("builtin").cpu.arch;
        query.os_tag = .linux;
        query.abi = @import("builtin").abi;
    }
    // The tools that run in the build, such as the generators of the
    // ghostty package, are built for the host. A generator of another CPU
    // writes its output to another cache path, and each compile that reads
    // that output misses the cache, so the host gets the CPU too.
    b.graph.host = b.resolveTargetQuery(query);
    return query;
}

fn addCompileStep(b: *std.Build) void {
    const names = b.option([]const []const u8, "compile", "The steps for the step compile: their compile steps, with no run (repeat it for each step)") orelse &.{};
    const step = b.step("compile", "Compile the steps of -Dcompile and run none of their tests or tools");
    var seen: std.AutoHashMapUnmanaged(*std.Build.Step, void) = .empty;
    for (names) |name| {
        const top = b.top_level_steps.get(name) orelse {
            step.dependOn(&b.addFail(b.fmt("compile: no step {s}", .{name})).step);
            continue;
        };
        collectCompiles(b, &top.step, step, &seen);
    }
}

fn collectCompiles(b: *std.Build, s: *std.Build.Step, out: *std.Build.Step, seen: *std.AutoHashMapUnmanaged(*std.Build.Step, void)) void {
    if ((seen.getOrPut(b.allocator, s) catch @panic("OOM")).found_existing) return;
    if (s.cast(std.Build.Step.Compile) != null) {
        out.dependOn(s);
        return;
    }
    for (s.dependencies.items) |d| collectCompiles(b, d, out, seen);
}

/// The host program of tools/wasm/wasm-pack.zig, made on the first call of
/// `installWasm`.
var wasm_pack_exe: ?*std.Build.Step.Compile = null;
var wasm_pack_on: ?bool = null;

/// Installs a WebAssembly library to zig-out/lib after the pass of
/// tools/wasm/wasm-pack.zig, which writes the numbers of the code section in
/// their shortest form (#294). `-Dwasm-pack=false` installs the output
/// of the linker.
fn installWasm(b: *std.Build, wasm: *std.Build.Step.Compile) *std.Build.Step {
    if (wasm_pack_on == null) wasm_pack_on = b.option(bool, "wasm-pack", "Write short numbers in the code of the WebAssembly libraries (default true)") orelse true;
    if (!wasm_pack_on.?) return &b.addInstallArtifact(wasm, .{ .dest_dir = .{ .override = .lib } }).step;
    return &b.addInstallFileWithDir(packedWasm(b, wasm), .lib, b.fmt("{s}.wasm", .{wasm.name})).step;
}

/// The file of a WebAssembly library after wasm-pack, or the file of the
/// compiler with `-Dwasm-pack=false`.
fn packedWasm(b: *std.Build, wasm: *std.Build.Step.Compile) std.Build.LazyPath {
    if (wasm_pack_on == null) wasm_pack_on = b.option(bool, "wasm-pack", "Write short numbers in the code of the WebAssembly libraries (default true)") orelse true;
    if (!wasm_pack_on.?) return wasm.getEmittedBin();
    const exe = wasm_pack_exe orelse blk: {
        const e = b.addExecutable(.{ .name = "wasm-pack", .root_module = b.createModule(.{
            .root_source_file = b.path("tools/wasm/wasm-pack.zig"),
            .target = b.graph.host,
            .optimize = .ReleaseSafe,
        }) });
        wasm_pack_exe = e;
        break :blk e;
    };
    const run = b.addRunArtifact(exe);
    run.addArtifactArg(wasm);
    return run.addOutputFileArg(b.fmt("{s}.wasm", .{wasm.name}));
}

/// The runtime of compiled point procs: `src/point_rt.zig` for wasm32
/// with no imports, in a SIMD form and a scalar form. The modules embed
/// the bytes for `ztcl compile`. `zig build point-rt` installs both and
/// the native reference tool of `tests/web/point-rt-diff.mjs`.
fn addPointRuntime(b: *std.Build, mods: []const *std.Build.Module, fast: *std.Build.Module) void {
    const step = b.step("point-rt", "Build the runtime of compiled point procs");
    for ([_]struct { []const u8, bool }{ .{ "point_rt", true }, .{ "point_rt_scalar", false } }) |form| {
        var query: std.Target.Query = .{ .cpu_arch = .wasm32, .os_tag = .freestanding };
        if (form[1]) query.cpu_features_add = std.Target.wasm.featureSet(&.{.simd128});
        if (!form[1]) query.cpu_features_sub = std.Target.wasm.featureSet(&.{.simd128});
        const rt = b.addExecutable(.{ .name = form[0], .root_module = b.createModule(.{
            .root_source_file = b.path("src/point_rt.zig"),
            .target = b.resolveTargetQuery(query),
            .optimize = .fast,
            .single_threaded = true,
            .strip = true,
        }) });
        rt.entry = .disabled;
        rt.rdynamic = true;
        rt.stack_size = 64 << 10;
        for (mods) |m| m.addAnonymousImport(b.fmt("{s}.wasm", .{form[0]}), .{ .root_source_file = rt.getEmittedBin() });
        step.dependOn(&b.addInstallArtifact(rt, .{ .dest_dir = .{ .override = .lib } }).step);
    }
    const ref = b.addExecutable(.{ .name = "point-rt-ref", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/jit/point-rt-ref.zig"),
        .target = fast.resolved_target.?,
        .optimize = .fast,
        .imports = &.{.{ .name = "ztcl", .module = fast }},
    }) });
    step.dependOn(&b.addInstallArtifact(ref, .{}).step);
    // The native side of tests/web/point-wasm-diff.mjs.
    const wasm_ref = b.addExecutable(.{ .name = "point-wasm-ref", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/jit/point-wasm-ref.zig"),
        .target = fast.resolved_target.?,
        .optimize = .fast,
        .imports = &.{.{ .name = "ztcl", .module = fast }},
    }) });
    step.dependOn(&b.addInstallArtifact(wasm_ref, .{}).step);
    // The differential fuzzer: zig build point-wasm-fuzz -- --count N.
    const fuzz = b.addExecutable(.{ .name = "point-wasm-fuzz", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/fuzz/point-wasm-fuzz.zig"),
        .target = fast.resolved_target.?,
        .optimize = .fast,
        .imports = &.{.{ .name = "ztcl", .module = fast }},
    }) });
    const fuzz_run = b.addRunArtifact(fuzz);
    fuzz_run.setCwd(b.path("."));
    fuzz_run.addPassthruArgs();
    b.step("point-wasm-fuzz", "Run the differential fuzzer of compiled point procs").dependOn(&fuzz_run.step);
}

/// The thread model of a WebAssembly build. `none` has no thread
/// command. `shared` runs each thread in a worker on one shared memory.
/// `async` runs each thread in a worker with its own memory, and only
/// the commands that do not wait work.
const WebThreads = enum { none, shared, async };

fn addWasm(b: *std.Build, name: []const u8, threads: WebThreads, gc_precise: bool, size_plant: usize, on: [all_modules.len]bool, aot: bool, shell: bool) *std.Build.Step.Compile {
    return addWasmSimd(b, name, threads, gc_precise, size_plant, on, aot, shell, false);
}

/// `addWasm` with the SIMD instructions of wasm (`simd128`) when `simd`
/// is true, so the compiler can use them in the loops of `Program.run`.
fn addWasmSimd(b: *std.Build, name: []const u8, threads: WebThreads, gc_precise: bool, size_plant: usize, on: [all_modules.len]bool, aot: bool, shell: bool, simd: bool) *std.Build.Step.Compile {
    return addWasmForm(b, name, threads, gc_precise, size_plant, on, aot, shell, simd, false);
}

/// `addWasmSimd` with the imports of the module `ztcl_host` when `host`
/// is true (docs/dev/wasm-host-tasks/README.md).
/// The value of `-Dcext-wasm`. The bridge of C packages is off by default
/// (docs/dev/cext-tasks/04w-wasm-bridge.md).
/// The `-Ddrop` list, for the WebAssembly builds.
var drop_all: []const u8 = "";
var cext_on = false;
/// True with `-Denc-tables=true`: the WebAssembly libraries get the
/// encoding tables of Tcl, about 416 KB, that they leave out by default.
var wasm_enc_tables = false;
/// True with the module sqlite (`-Dmod-sqlite=true`): each native module
/// of ztcl gets the C source of SQLite (`addSqlite`).
var sqlite_on = false;
/// False with `-Dsqlite-fts5=false`: SQLite with no FTS5, about 154 KB
/// less on x86-64 Linux.
var sqlite_fts5 = true;

fn addWasmForm(b: *std.Build, name: []const u8, threads: WebThreads, gc_precise: bool, size_plant: usize, on: [all_modules.len]bool, aot: bool, shell: bool, simd: bool, host: bool) *std.Build.Step.Compile {
    var query: std.Target.Query = .{ .cpu_arch = .wasm32, .os_tag = .freestanding };
    if (simd) query.cpu_features_add = std.Target.wasm.featureSet(&.{.simd128});
    if (threads == .shared) query.cpu_features_add = std.Target.wasm.featureSet(&.{ .atomics, .bulk_memory });
    const wasm = b.addExecutable(.{ .name = name, .root_module = b.createModule(.{
        .root_source_file = b.path("src/wasm.zig"),
        .target = b.resolveTargetQuery(query),
        .optimize = .small,
        .single_threaded = threads != .shared,
    }) });
    // The WebAssembly build has no JIT.
    const wasm_options = b.addOptions();
    wasm_options.addOption(bool, "gc_precise", gc_precise);
    wasm_options.addOption(bool, "jit", false);
    wasm_options.addOption(bool, "aot", aot);
    wasm_options.addOption(bool, "shell", shell);
    wasm_options.addOption(bool, "jit_bug", false);
    wasm_options.addOption(bool, "aot_region", false);
    wasm_options.addOption(bool, "tsan_plant", false);
    wasm_options.addOption(usize, "size_plant", size_plant);
    wasm_options.addOption(WebThreads, "web_threads", threads);
    // The point procs of task 01 of #26, in the SIMD form and the host
    // form only: they do not fit in the size limit of ztcl.wasm.
    wasm_options.addOption(bool, "wasm_point", simd or host);
    wasm_options.addOption(bool, "wasm_host", host);
    wasm_options.addOption(bool, "cext", cext_on);
    wasm_options.addOption(bool, "enc_tables", wasm_enc_tables);
    wasm_options.addOption([]const u8, "drop", drop_all);
    // libghostty-vt uses `std.heap.wasm_allocator`, which has no form for
    // a shared memory, so the build with shared threads has no `ztcl::vt`.
    var mods_on = on;
    if (threads == .shared) mods_on[moduleIndex("vt")] = false;
    // ztcl.wasm has a size limit (tools/bench/size-report.tcl), so `ztcl::probe`
    // is only in the shell build of the site, which has the live examples.
    if (!shell) mods_on[moduleIndex("probe")] = false;
    if (!shell) mods_on[moduleIndex("disasm")] = false;
    if (!shell) mods_on[moduleIndex("highlight")] = false;
    // ztcl::typeset and ztcl::pdf are in the shell build only, for the
    // live examples of the site.
    if (!shell) mods_on[moduleIndex("typeset")] = false;
    // ztcl::keys is only where a terminal is: the shell build.
    if (!shell) mods_on[moduleIndex("keys")] = false;
    // The browser has no TCP sockets, so no wasm build has `ztcl::tls`.
    mods_on[moduleIndex("tls")] = false;
    addModuleOptions(b, wasm_options, mods_on);
    wasm.root_module.addOptions("build_options", wasm_options);
    if (threads != .shared) addVt(b, wasm.root_module, wasm.root_module.resolved_target.?, .small);
    wasm.entry = .disabled;
    wasm.rdynamic = true;
    // Link-time optimization: 43,101 bytes less in ztcl.wasm, and no
    // loss of speed (ztcl#1306).
    wasm.lto = .full;
    // The interpreter can use 1.5 MiB of native stack (`native_stack` of
    // src/wasm.zig, and 5 MiB in a thread of the threads module).
    wasm.stack_size = 8 << 20;
    if (threads == .shared) {
        // The host makes the memory and gives it to each instance.
        wasm.import_memory = true;
        wasm.shared_memory = true;
        // web/ztcl-threads.mjs makes the memory with these sizes.
        wasm.initial_memory = 32 << 20;
        wasm.max_memory = 2 << 30;
    }
    return wasm;
}

const Batteries = enum { core, std, full };

/// A row of the module table. `std` is true when `-Dbatteries=std` puts
/// the module in. `needs` lists the modules that it needs.
const Mod = struct {
    name: []const u8,
    std: bool,
    needs: []const []const u8 = &.{},
};

/// The modules. src/modules.zig reads the flag `mod_NAME` of each one.
const all_modules = [_]Mod{
    .{ .name = "hello", .std = true },
    .{ .name = "json", .std = true },
    // CSV with a SIMD index (ztcl#1593).
    .{ .name = "csv", .std = true },
    // URIs of RFC 3986 (ztcl#672).
    .{ .name = "uri", .std = true },
    .{ .name = "vt", .std = true },
    // The highlighter of source code (src/highlight/, ztcl#1377).
    .{ .name = "highlight", .std = true },
    .{ .name = "probe", .std = true },
    .{ .name = "disasm", .std = true },
    .{ .name = "tls", .std = true },
    .{ .name = "agent", .std = true },
    // The client of the Messages API (src/ai.tcl, ztcl#2531).
    .{ .name = "ai", .std = true },
    .{ .name = "code", .std = true },
    // Downloads with a hash check, and tar archives (src/fetch/, ztcl#1693).
    .{ .name = "fetch", .std = true },
    .{ .name = "wasmrt", .std = true },
    .{ .name = "text", .std = true },
    .{ .name = "crypto", .std = true },
    .{ .name = "markdown", .std = true },
    // The HTML parser (src/html/, ztcl#2112).
    .{ .name = "html", .std = true },
    .{ .name = "typeset", .std = true },
    .{ .name = "tensor", .std = true },
    // Speech to text (docs/modules/speech.md): native code only.
    .{ .name = "speech", .std = true, .needs = &.{"tensor"} },
    .{ .name = "template", .std = true },
    // The key decoder of the shell for scripts (src/keys/, ztcl#1378).
    .{ .name = "keys", .std = true },
    // Full-text search in one byte string (ztcl#2366).
    .{ .name = "search", .std = true },
    // The `udp` package of tcludp on `ztcl::socket udp` (ztcl#1298).
    .{ .name = "udp", .std = true },
    // `ztcl::dns resolve` on the resolver of `socket` (ztcl#2598).
    .{ .name = "dns", .std = true },
    // The compiler of the AVR subset of Tcl (docs/modules/avr.md).
    .{ .name = "avr", .std = true },
    // The compiler of the 6502 subset of Tcl, for the C64 and the C128
    // (docs/modules/c64.md).
    .{ .name = "c64", .std = true },
    // SQLite (ztcl#1218): the amalgamation, compiled with no C library.
    // Off by default, and never in the WebAssembly builds.
    .{ .name = "sqlite", .std = false },
};

/// The flag of each module after the preset, the flags, and the rule
/// that a module that another module needs is in the build too.
/// Adds the import `ghostty-vt`: the terminal module of libghostty-vt,
/// built from source with `-Dsimd=false`, so it needs no libc and no
/// C++ code. The module is Zig code in the program, so each target
/// links it statically. `src/vt.zig` is the only user.
/// The module of `src/cext/wasm_stubs.zig`, with its root in
/// `src/cext_stubs.zig`. It uses only the value helpers of
/// `src/value.zig`, the scanner of `src/scan.zig`, and the C library of
/// the target.
fn addCextStubs(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Module {
    const m = b.createModule(.{
        .root_source_file = b.path("src/cext_stubs.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        // The scanner of `src/scan.zig` (`cext/parse.zig`) finds bytes with it.
        .imports = &.{.{ .name = "bytescan", .module = bytescanModule(b, target, optimize) }},
    });
    // The C packages in WebAssembly have the ABI of Tcl 8.6.
    const opts = b.addOptions();
    opts.addOption([]const u8, "tcl_api", "8.6");
    opts.addOption(bool, "cext_stubs", true);
    opts.addOption(bool, "gc_precise", false);
    m.addOptions("build_options", opts);
    return m;
}

/// Links an Android binary with LLVM and LLD, with its segments aligned
/// to 16 KiB. Android 15 and later can run with pages of 16 KiB, and a
/// segment with a smaller alignment does not load there. The ELF linker
/// of Zig 0.17 keeps 4 KiB and writes no PT_PHDR: on a kernel with pages
/// of 16 KiB its binary crashes at start or reads a wrong thread-local
/// value, and the loader of bionic refuses its PIE.
fn androidPages(c: *std.Build.Step.Compile) void {
    c.use_llvm = true;
    c.use_lld = true;
    c.link_z_max_page_size = 16384;
}

/// Gives an Android binary that links the C library the bionic of the
/// NDK: the headers and the libraries of the sysroot for the target and
/// its API level. Zig has no bionic of its own. The NDK comes from
/// ANDROID_NDK_HOME, the variable that the build of libghostty-vt also
/// reads. With no NDK, the step of the binary fails with the reason.
fn androidLibc(b: *std.Build, c: *std.Build.Step.Compile) void {
    const t = c.rootModuleTarget();
    const ndk = b.graph.environ_map.get("ANDROID_NDK_HOME") orelse {
        c.step.dependOn(&b.addFail("an Android build of libztcl needs the NDK: set ANDROID_NDK_HOME to its folder (NDK r28c or later)").step);
        return;
    };
    const host = switch (b.graph.host.result.os.tag) {
        .linux => "linux-x86_64",
        .macos => "darwin-x86_64",
        .windows => "windows-x86_64",
        else => {
            c.step.dependOn(&b.addFail("the NDK has no toolchain for this host").step);
            return;
        },
    };
    const triple = switch (t.cpu.arch) {
        .aarch64 => "aarch64-linux-android",
        .x86_64 => "x86_64-linux-android",
        else => {
            c.step.dependOn(&b.addFail("ztcl builds Android only for aarch64 and x86_64").step);
            return;
        },
    };
    const sysroot = b.pathJoin(&.{ ndk, "toolchains", "llvm", "prebuilt", host, "sysroot" });
    const crt = b.pathJoin(&.{ sysroot, "usr", "lib", triple, b.fmt("{d}", .{t.os.version_range.linux.android}) });
    // Zig 0.17 wants each key in the file, and a cc_dir for Linux.
    const text = b.fmt(
        \\include_dir={s}
        \\sys_include_dir={s}
        \\cc_dir={s}
        \\crt_dir={s}
        \\msvc_lib_dir=
        \\kernel32_lib_dir=
        \\darwin_sdk_dir=
        \\
    , .{ b.pathJoin(&.{ sysroot, "usr", "include" }), b.pathJoin(&.{ sysroot, "usr", "include", triple }), crt, crt });
    c.setLibCFile(b.addWriteFiles().add("android-libc.txt", text));
}

/// The build of libztcl that each level shares.
const LibztclBuild = struct {
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    aot_region: bool,
    /// `-Dkit-prefix`.
    kit_prefix: []const u8,
};

/// The folder `dir` of an install in the folder `sub` of the prefix, or
/// the folder of the prefix itself when `sub` is empty.
fn subDir(b: *std.Build, sub: []const u8, dir: std.Build.InstallDir) std.Build.InstallDir {
    if (sub.len == 0) return dir;
    return .{ .custom = switch (dir) {
        .prefix => sub,
        .lib => b.pathJoin(&.{ sub, "lib" }),
        .bin => b.pathJoin(&.{ sub, "bin" }),
        .header => b.pathJoin(&.{ sub, "include" }),
        .custom => |c| b.pathJoin(&.{ sub, c }),
    } };
}

/// Installs a library in the folder `sub` of the prefix: a DLL in bin,
/// and each other library in lib.
fn installLib(b: *std.Build, lib: *std.Build.Step.Compile, sub: []const u8) *std.Build.Step {
    if (sub.len == 0) return &b.addInstallArtifact(lib, .{}).step;
    return &b.addInstallArtifact(lib, .{
        .dest_dir = .{ .override = subDir(b, sub, if (lib.isDll()) .bin else .lib) },
        .implib_dir = if (lib.producesImplib()) .{ .override = subDir(b, sub, .lib) } else .default,
    }).step;
}

/// Adds libztcl of the level `api` and its kit to `step`, in the folder
/// `sub` of the prefix.
fn addLibztcl(b: *std.Build, step: *std.Build.Step, c: LibztclBuild, api: []const u8, options: *std.Build.Step.Options, sub: []const u8) void {
    const t = c.target.result;
    const level = apiLevel(api).?;
    const mod = b.createModule(.{
        .root_source_file = b.path("src/libztcl.zig"),
        .target = c.target,
        .optimize = c.optimize,
        .link_libc = true,
        .pic = true,
    });
    mod.addOptions("build_options", options);
    addVt(b, mod, c.target, c.optimize);
    if (c.aot_region) addAotRegion(b, mod, c.target);
    const lib = b.addLibrary(.{
        .name = if (t.os.tag == .windows) level.dll else b.fmt("tcl{s}", .{api}),
        .linkage = .dynamic,
        .root_module = mod,
    });
    if (t.abi.isAndroid()) {
        androidPages(lib);
        androidLibc(b, lib);
    }
    if (t.os.tag == .macos) {
        const dylib = b.fmt("libtcl{s}.dylib", .{api});
        lib.install_name = b.fmt("@rpath/{s}", .{dylib});
        lib.headerpad_size = 0x1000;
        // The linker of Zig writes no compatibility version, so the signer
        // of src/cli/macho.zig writes both versions of the level into
        // LC_ID_DYLIB and signs the library again.
        const run = b.addRunArtifact(machoSigner(b));
        run.addArgs(&.{ "--dylib-versions", level.compat, level.current });
        run.addArtifactArg(lib);
        const signed = run.addOutputFileArg(dylib);
        run.addArg(dylib[0 .. dylib.len - ".dylib".len]);
        step.dependOn(&b.addInstallFileWithDir(signed, subDir(b, sub, .lib), dylib).step);
    } else step.dependOn(installLib(b, lib, sub));
    // libtommath.dll of the 9 levels on Windows (ztcl#1363): the bignum
    // functions with the names of libtommath, as jumps to the Tcl DLL.
    if (t.os.tag == .windows and api[0] == '9') {
        const tm = b.addLibrary(.{ .name = "libtommath", .linkage = .dynamic, .root_module = b.createModule(.{
            .root_source_file = b.path("src/libtommath.zig"),
            .target = c.target,
            .optimize = c.optimize,
        }) });
        tm.root_module.linkLibrary(lib);
        step.dependOn(installLib(b, tm, sub));
    }
    // The kit has the headers and the files of Tcl 8.6, 9.0, or 9.1.
    addKit(b, step, c.target, api, level, c.kit_prefix, sub);
}

/// The development kit of libztcl (docs/libztcl.md): the headers of Tcl
/// 9.1.0 (or 8.6.16) in include and include/tcl9.1 (or include/tcl8.6),
/// the stub library lib/libtclstub.a (or lib/libtclstub8.6.a),
/// lib/tclConfig.sh for TEA, and lib/pkgconfig/tcl.pc and ztcl.pc.
/// tclConfig.sh finds the prefix from TCL_BIN_DIR, else uses
/// `-Dkit-prefix`. The .pc files find the prefix from their own folder.
/// With `sub`, the kit goes in that folder of the prefix.
fn addKit(b: *std.Build, step: *std.Build.Step, target: std.Build.ResolvedTarget, api: []const u8, level: ApiLevel, kit_prefix: []const u8, sub: []const u8) void {
    const os = target.result.os.tag;
    const nine = api[0] == '9';
    // The names of Tcl on Windows: tcl86t.lib or tcl91.lib, the import
    // library of the DLL, and tclstub86.lib or tclstub.lib (Tcl 9).
    const win = os == .windows;
    const stub_name = if (nine) "tclstub" else if (win) "tclstub86" else "tclstub8.6";
    const stub_file = if (win) b.fmt("{s}.lib", .{stub_name}) else b.fmt("lib{s}.a", .{stub_name});
    const lib_name = if (win) level.dll else b.fmt("tcl{s}", .{api});
    const stub = b.addLibrary(.{ .name = stub_name, .linkage = .static, .root_module = b.createModule(.{
        .root_source_file = b.path("src/tclstub.zig"),
        .target = target,
        .optimize = .ReleaseSmall,
        .pic = true,
        .strip = true,
    }) });
    step.dependOn(installLib(b, stub, sub));
    // Debian and Homebrew put the headers in include/tclX.Y, and Arch and
    // the build of Tcl in include. A configure script of TEA looks in
    // both, so the kit has both.
    const inc_sub = b.fmt("tcl{s}", .{api});
    for ([_][]const u8{ inc_sub, "" }) |inc| {
        step.dependOn(&b.addInstallDirectory(.{
            .source_dir = b.path(if (nine) b.fmt("packaging/libztcl/include{s}", .{api}) else "packaging/libztcl/include"),
            .install_dir = subDir(b, sub, .header),
            .install_subdir = inc,
        }).step);
    }
    step.dependOn(&b.addInstallFileWithDir(b.path("licenses/tcl-license.txt"), subDir(b, sub, .prefix), "share/doc/libztcl/tcl-license.txt").step);

    const prefix = if (sub.len == 0) kit_prefix else b.fmt("{s}/{s}", .{ kit_prefix, sub });
    const mac = os == .macos;
    const so = if (mac) ".dylib" else if (win) ".dll" else ".so";
    const cfg = b.fmt(
        \\# tclConfig.sh of libztcl: ztcl {[ztcl]s} with the C API of Tcl {[api]s}.
        \\# The build of ztcl writes this file (build.zig, addKit). TEA sets
        \\# TCL_BIN_DIR to the folder of the file before it sources it, so the
        \\# prefix is the parent of that folder. Else it is {[p]s}.
        \\if [ -n "${{TCL_BIN_DIR:-}}" ] && [ -f "${{TCL_BIN_DIR}}/tclConfig.sh" ]; then
        \\    ztcl_prefix=$(cd "${{TCL_BIN_DIR}}/.." && pwd)
        \\else
        \\    ztcl_prefix='{[p]s}'
        \\fi
        \\TCL_VERSION='{[api]s}'
        \\TCL_MAJOR_VERSION='{[major]s}'
        \\TCL_MINOR_VERSION='{[minor]s}'
        \\TCL_PATCH_LEVEL='{[patch]s}'
        \\TCL_CC='cc'
        \\TCL_DEFS='-DTCL_THREADS=1'
        \\TCL_DBGX=
        \\TCL_CFLAGS_DEBUG='-g'
        \\TCL_CFLAGS_OPTIMIZE='-O2'
        \\TCL_LDFLAGS_DEBUG=''
        \\TCL_LDFLAGS_OPTIMIZE=''
        \\TCL_SHARED_BUILD=1
        \\TCL_LIB_FILE='{[lib_file]s}'
        \\TCL_LIBS='{[libs]s}'
        \\TCL_PREFIX="${{ztcl_prefix}}"
        \\TCL_EXEC_PREFIX="${{ztcl_prefix}}"
        \\TCL_SHLIB_CFLAGS='{[pic]s}'
        \\TCL_CFLAGS_WARNING='-Wall'
        \\TCL_EXTRA_CFLAGS=''
        \\TCL_SHLIB_LD='{[shlib_ld]s}'
        \\TCL_STLIB_LD='${{AR}} cr'
        \\TCL_SHLIB_LD_LIBS='${{LIBS}}'
        \\TCL_SHLIB_SUFFIX='{[so]s}'
        \\TCL_DL_LIBS=''
        \\TCL_LD_FLAGS=''
        \\TCL_CC_SEARCH_FLAGS='{[search]s}'
        \\TCL_LD_SEARCH_FLAGS='{[search]s}'
        \\TCL_COMPAT_OBJS=''
        \\TCL_RANLIB='ranlib'
        \\TCL_LIB_FLAG='-l{[lib]s}'
        \\TCL_BUILD_LIB_SPEC="-L${{ztcl_prefix}}/lib -l{[lib]s}"
        \\TCL_LIB_SPEC="-L${{ztcl_prefix}}/lib -l{[lib]s}"
        \\TCL_INCLUDE_SPEC="-I${{ztcl_prefix}}/include/tcl{[api]s}"
        \\TCL_LIB_VERSIONS_OK='ok'
        \\TCL_SHARED_LIB_SUFFIX='{[shared_suffix]s}'
        \\TCL_UNSHARED_LIB_SUFFIX='${{VERSION}}.a'
        \\TCL_SRC_DIR="${{ztcl_prefix}}/include/tcl{[api]s}"
        \\TCL_PACKAGE_PATH="${{ztcl_prefix}}/lib"
        \\TCL_SUPPORTS_STUBS=1
        \\TCL_STUB_LIB_FILE='{[stub_file]s}'
        \\TCL_STUB_LIB_FLAG='-l{[stub]s}'
        \\TCL_BUILD_STUB_LIB_SPEC="-L${{ztcl_prefix}}/lib -l{[stub]s}"
        \\TCL_STUB_LIB_SPEC="-L${{ztcl_prefix}}/lib -l{[stub]s}"
        \\TCL_BUILD_STUB_LIB_PATH="${{ztcl_prefix}}/lib/{[stub_file]s}"
        \\TCL_STUB_LIB_PATH="${{ztcl_prefix}}/lib/{[stub_file]s}"
        \\TCL_THREADS=1
        \\TCL_BIN_DIR="${{ztcl_prefix}}/lib"
        \\
    , .{
        .ztcl = ztcl_version,
        .api = api,
        .major = api[0..1],
        .minor = api[2..3],
        .patch = level.current[3..],
        .so = so,
        .p = prefix,
        .libs = if (mac or win) "" else "-lpthread -lm",
        .shlib_ld = if (mac) "${CC} -dynamiclib ${CFLAGS} ${LDFLAGS} -Wl,-single_module" else "${CC} ${CFLAGS} ${LDFLAGS} -shared",
        .lib = lib_name,
        .lib_file = if (win) b.fmt("{s}.lib", .{level.dll}) else b.fmt("libtcl{s}{s}", .{ api, so }),
        .stub = stub_name,
        .stub_file = stub_file,
        .pic = if (win) "" else "-fPIC",
        .shared_suffix = if (win) "${NODOT_VERSION}.dll" else b.fmt("${{VERSION}}{s}", .{so}),
        .search = if (mac or win) "" else "\"-Wl,-rpath,${LIB_RUNTIME_DIR}\"",
    });
    const wf = b.addWriteFiles();
    step.dependOn(&b.addInstallFileWithDir(wf.add("tclConfig.sh", cfg), subDir(b, sub, .lib), "tclConfig.sh").step);
    for ([_][2][]const u8{ .{ "tcl", "Tool Command Language, as ztcl" }, .{ "ztcl", b.fmt("ztcl with the C API of Tcl {s}", .{api}) } }) |pc| {
        const text = b.fmt(
            \\prefix=${{pcfiledir}}/../..
            \\exec_prefix=${{prefix}}
            \\libdir=${{prefix}}/lib
            \\includedir=${{prefix}}/include/tcl{[api]s}
            \\libfile={[libfile]s}
            \\
            \\Name: {[name]s}
            \\Description: {[desc]s}
            \\URL: https://github.com/beetlebugorg/ztcl
            \\Version: {[v]s}
            \\Libs: -L${{libdir}} -l{[lib]s} -l{[stub]s}
            \\Cflags: -I${{includedir}}
            \\
        , .{ .api = api, .libfile = if (win) b.fmt("{s}.dll", .{level.dll}) else b.fmt("libtcl{s}{s}", .{ api, so }), .lib = lib_name, .stub = stub_name, .name = pc[0], .desc = pc[1], .v = if (std.mem.eql(u8, pc[0], "tcl")) level.current else ztcl_version });
        step.dependOn(&b.addInstallFileWithDir(wf.add(b.fmt("{s}.pc", .{pc[0]}), text), subDir(b, sub, .lib), b.fmt("pkgconfig/{s}.pc", .{pc[0]})).step);
    }
}

/// The version of ztcl in build.zig.zon.
const ztcl_version = @import("build.zig.zon").version;

/// Gives a module of the interpreter the VT module and the modules of
/// src/crypto (addCrypto), so each module that can reach src/tls has
/// them.
/// The targets of `zig build ios`: devices, and the simulators of Apple
/// silicon and of Intel Macs.
const ios_targets = [_][]const u8{ "aarch64-ios", "aarch64-ios-simulator", "x86_64-ios-simulator" };

/// libztcl-embed.a: the static library of src/capi.zig for `target`, with
/// the JIT on a target with a backend.
fn addEmbed(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, on: [all_modules.len]bool, version: []const u8) *std.Build.Step.Compile {
    const r = target.result;
    const opts = b.addOptions();
    opts.addOption([]const u8, "version", version);
    opts.addOption(bool, "gc_precise", false);
    opts.addOption(bool, "aot", false);
    opts.addOption(bool, "jit", (r.cpu.arch == .x86_64 and (r.os.tag == .linux or r.os.tag == .windows)) or (r.cpu.arch == .aarch64 and (r.os.tag == .linux or r.os.tag == .macos)));
    opts.addOption(bool, "jit_bug", false);
    opts.addOption(bool, "aot_region", false);
    // libghostty-vt needs the iOS SDK when the build is configured, also
    // for a step with no iOS target, so an iOS library has no `ztcl::vt`.
    var mods_on = on;
    const ios = r.os.tag == .ios;
    if (ios) mods_on[moduleIndex("vt")] = false;
    addModuleOptions(b, opts, mods_on);
    opts.addOption(usize, "size_plant", 0);
    opts.addOption(bool, "tsan_plant", false);
    const lib = b.createModule(.{ .root_source_file = b.path("src/ztcl.zig"), .target = target, .optimize = optimize, .link_libc = true, .pic = true });
    lib.addOptions("build_options", opts);
    if (ios) addCrypto(b, lib) else addVt(b, lib, target, optimize);
    const m = b.createModule(.{ .root_source_file = b.path("src/capi.zig"), .target = target, .optimize = optimize, .link_libc = true, .pic = true, .imports = &.{.{ .name = "ztcl", .module = lib }} });
    const out = b.addLibrary(.{ .name = "ztcl-embed", .linkage = .static, .root_module = m });
    // A C, Go, or Rust program links the archive with its own linker,
    // which has no compiler_rt of Zig: the archive brings it, for the
    // f128 compares of the JSON reader and the other calls of it.
    out.bundle_compiler_rt = true;
    return out;
}

/// Adds the ELF form of the code region of `-Daot-region`
/// (src/jit/aotregion_elf.S) to a module for an ELF target. Mach-O has
/// the region in the global assembly of src/jit/aotregion.zig.
fn addAotRegion(b: *std.Build, m: *std.Build.Module, target: std.Build.ResolvedTarget) void {
    if (target.result.ofmt == .elf) m.addAssemblyFile(b.path("src/jit/aotregion_elf.S"));
}

fn addVt(b: *std.Build, m: *std.Build.Module, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) void {
    addSqlite(b, m, target);
    addCrypto(b, m);
    const dep = b.lazyDependency("ghostty", .{ .target = target, .optimize = optimize, .simd = false, .@"emit-lib-vt" = true, .@"vt-features" = @as([]const u8, "-kitty_graphics") }) orelse return;
    m.addImport("ghostty-vt", dep.module("ghostty-vt"));
}

/// The flags of SQLite (docs/dev/stdlib.md, "SQLite"): the VFS and the
/// C functions are Zig code (src/sqlite), each temporary file is in
/// memory, and no extension loads.
const sqlite_flags = [_][]const u8{
    "-DSQLITE_OS_OTHER=1",
    "-DSQLITE_THREADSAFE=0",
    "-DSQLITE_TEMP_STORE=3",
    "-DSQLITE_OMIT_LOAD_EXTENSION",
    "-DSQLITE_DQS=0",
    "-DSQLITE_DEFAULT_MEMSTATUS=0",
    "-DSQLITE_OMIT_DEPRECATED",
    "-DSQLITE_OMIT_SHARED_CACHE",
    "-DSQLITE_OMIT_LOCALTIME",
    "-DNDEBUG",
    "-Os",
    "-fno-sanitize=undefined",
};

/// Adds the C source of SQLite to a native module of ztcl, with the
/// module sqlite. The amalgamation is a lazy dependency of
/// build.zig.zon, so a build with no SQLite does not fetch it. A target
/// with no C library (Linux, Windows) gets the headers of
/// src/sqlite/include, which declare only the functions of
/// src/sqlite/libc.zig.
fn addSqlite(b: *std.Build, m: *std.Build.Module, target: std.Build.ResolvedTarget) void {
    if (!sqlite_on or target.result.cpu.arch.isWasm()) return;
    const dep = b.lazyDependency("sqlite", .{}) orelse return;
    if (!target.result.os.tag.isDarwin() and !(m.link_libc orelse false)) m.addIncludePath(b.path("src/sqlite/include"));
    m.addCSourceFile(.{ .file = dep.path("sqlite3.c"), .flags = if (sqlite_fts5) &(sqlite_flags ++ .{"-DSQLITE_ENABLE_FTS5"}) else &sqlite_flags });
}

/// The modules of src/crypto, compiled with more CPU features than the
/// target (src/tls/aead.zig checks the CPU at run time). Each module
/// that has src/tls gets them.
fn withCrypto(b: *std.Build, m: *std.Build.Module) *std.Build.Module {
    addCrypto(b, m);
    return m;
}

fn addCrypto(b: *std.Build, m: *std.Build.Module) void {
    const t = m.resolved_target orelse return;
    inline for (shared_names) |name| {
        if (m.import_table.get(name) == null) m.addImport(name, sharedModule(b, name, t, m.optimize));
    }
}

/// The modules that the code of src/ imports by name in each build: the
/// kernels of src/crypto, compiled with more CPU features than the target
/// (src/tls/aead.zig and src/more.zig check the CPU at run time), and
/// stage 1 of the JSON parser. `addShared` gives them to each module of
/// src/ in the build, so a new one goes here and in `sharedModule`.
/// `inflate` and `pdf` are the deflate decoder and the PDF reader
/// (`pdfModules`). `bytescan` is the vector scan of bytes
/// (`bytescanModule`), and `html` the HTML parser (`htmlModule`).
/// `speech_*` are the loops of ztcl::speech for each kind of CPU
/// (`speechModule`).
const shared_names = [_][]const u8{ "crypto_x86_avx2", "crypto_arm_aes", "json_index", "b64_simd", "inflate", "pdf", "bytescan", "html", "speech_matmul", "speech_avx2", "speech_avxvnni", "speech_avx512", "speech_dotprod" };

/// The modules of the PDF reader and of the deflate decoder for each
/// target and mode: one of each, as a file is in one module of a
/// compile. Both have the runtime safety checks in each mode, as they
/// read untrusted files (docs/dev/pdf.md, "Security and robustness").
const PdfModules = struct { t: std.Build.ResolvedTarget, opt: ?std.builtin.OptimizeMode, inflate: *std.Build.Module, pdf: *std.Build.Module };
var pdf_modules: std.ArrayList(PdfModules) = .empty;

fn pdfModules(b: *std.Build, t: std.Build.ResolvedTarget, opt: ?std.builtin.OptimizeMode) PdfModules {
    for (pdf_modules.items) |m| {
        if (m.opt == opt and std.meta.eql(m.t.query, t.query)) return m;
    }
    // Debug and ReleaseSafe keep their mode; the others are ReleaseSafe.
    const safe: ?std.builtin.OptimizeMode = if (opt) |o| switch (o) {
        .Debug, .ReleaseSafe => o,
        .ReleaseFast, .ReleaseSmall => .ReleaseSafe,
    } else null;
    const inflate = b.createModule(.{ .root_source_file = b.path("src/inflate.zig"), .target = t, .optimize = safe });
    const pdf = b.createModule(.{ .root_source_file = b.path("src/pdf/pdf.zig"), .target = t, .optimize = safe });
    pdf.addImport("inflate", inflate);
    const m: PdfModules = .{ .t = t, .opt = opt, .inflate = inflate, .pdf = pdf };
    pdf_modules.append(b.allocator, m) catch @panic("OOM");
    return m;
}

fn sharedModule(b: *std.Build, comptime name: []const u8, t: std.Build.ResolvedTarget, opt: ?std.builtin.OptimizeMode) *std.Build.Module {
    if (comptime std.mem.eql(u8, name, "inflate")) return pdfModules(b, t, opt).inflate;
    if (comptime std.mem.eql(u8, name, "pdf")) return pdfModules(b, t, opt).pdf;
    if (comptime std.mem.eql(u8, name, "bytescan")) return bytescanModule(b, t, opt);
    if (comptime std.mem.eql(u8, name, "html")) return htmlModule(b, t, opt);
    if (comptime std.mem.startsWith(u8, name, "speech_")) return speechModule(b, t, opt, name["speech_".len..]);
    const kt = kernelTarget(b, t);
    if (comptime std.mem.eql(u8, name, "json_index")) return jsonIndex(b, t, kt, opt);
    const file = comptime if (std.mem.eql(u8, name, "crypto_x86_avx2"))
        "src/crypto/x86_avx2.zig"
    else if (std.mem.eql(u8, name, "crypto_arm_aes"))
        "src/crypto/arm_aes.zig"
    else if (std.mem.eql(u8, name, "b64_simd"))
        "src/crypto/b64_simd.zig"
    else
        @compileError("no shared module " ++ name);
    // The vector loops of base64: the AVX2 features of crypto_x86_avx2
    // on x86-64 (src/more.zig checks the CPU), else the target.
    const mt = if (comptime std.mem.eql(u8, name, "b64_simd")) (if (t.result.cpu.arch == .x86_64) kt else t) else kt;
    return b.createModule(.{ .root_source_file = b.path(file), .target = mt, .optimize = opt });
}

/// True for a module of the interpreter: a root file in src/ of this
/// build, other than the shared modules, the module of their AVX2 JSON
/// form, and the HTML parser (src/html/), which imports only `bytescan`.
fn isSrcModule(b: *std.Build, m: *std.Build.Module) bool {
    if (m.resolved_target == null) return false;
    const root = m.root_source_file orelse return false;
    const raw = switch (root) {
        .src_path => |sp| if (sp.owner == b) sp.sub_path else return false,
        else => return false,
    };
    // `b.path` gives the separators of the host: `src\wasm.zig` on Windows.
    const p = b.allocator.dupe(u8, raw) catch @panic("OOM");
    std.mem.replaceScalar(u8, p, '\\', '/');
    if (!std.mem.startsWith(u8, p, "src/")) return false;
    return !std.mem.startsWith(u8, p, "src/crypto/") and !std.mem.eql(u8, p, "src/json/index.zig") and
        !std.mem.startsWith(u8, p, "src/pdf/") and !std.mem.eql(u8, p, "src/inflate.zig") and !std.mem.eql(u8, p, "src/bytescan.zig") and
        !std.mem.startsWith(u8, p, "src/html/") and !std.mem.eql(u8, p, "src/speech/matmul.zig") and !std.mem.startsWith(u8, p, "src/speech/cpu_");
}

/// Gives each module of src/ in each compile step of the build each
/// shared module that it lacks (`addCrypto`), so a new artifact, target,
/// or shared module cannot miss one. Then adds `check-targets`: a copy of
/// each compile step with no output file, so the step checks each
/// artifact of each target with no link.
/// The program bindgen (tools/bindgen/main.zig) for the host, in Debug,
/// on a module of the interpreter of its own: the header of the C API
/// comes from it in a build for each target.
fn bindgenExe(b: *std.Build, options: *std.Build.Step.Options, libc: ?bool) *std.Build.Step.Compile {
    const host = b.graph.host;
    const m = b.createModule(.{ .root_source_file = b.path("src/ztcl.zig"), .target = host, .optimize = .Debug, .link_libc = libc });
    m.addOptions("build_options", options);
    addVt(b, m, host, .Debug);
    return b.addExecutable(.{ .name = "bindgen", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/bindgen/main.zig"),
        .target = host,
        .optimize = .Debug,
        .imports = &.{.{ .name = "ztcl", .module = m }},
    }) });
}

/// The files that the build makes, which are not in git (ztcl#2365).
const Generated = struct {
    /// The command table of the shell from docs/reference/*.tcl, for
    /// `@embedFile("reference.txt")` of src/shell/reftable.zig.
    reftable: std.Build.LazyPath,
    /// The WASI 0.3 bindings from wit/ and tools/wasm/witgen/needed.txt,
    /// the module `wasi_p3`.
    p3: *std.Build.Module,
};

var gen_files: ?Generated = null;

/// Copies each generated file that `root` or a module below it imports into
/// zig-out/dev/gen/, before the step `ready`. The path of such a file in the
/// cache has a hash of its inputs, and a compiler that stays up does not get
/// a new path, so the loop compares the copies with the file of the compiler.
/// Two modules can have imports of one name: the copies are NAME/0, NAME/1.
fn copyGenerated(b: *std.Build, root: *std.Build.Module, ready: *std.Build.Step) void {
    var modules: std.array_hash_map.Auto(*std.Build.Module, void) = .empty;
    var names: std.array_hash_map.String(usize) = .empty;
    modules.put(b.allocator, root, {}) catch @panic("OOM");
    var i: usize = 0;
    while (i < modules.count()) : (i += 1) {
        const imports = &modules.keys()[i].import_table;
        for (imports.keys(), imports.values()) |name, m| {
            if ((modules.getOrPut(b.allocator, m) catch @panic("OOM")).found_existing) continue;
            const file = m.root_source_file orelse continue;
            if (file != .generated) continue;
            const n = names.getOrPutValue(b.allocator, name, 0) catch @panic("OOM");
            ready.dependOn(&b.addInstallFile(file, b.fmt("dev/gen/{s}/{d}", .{ name, n.value_ptr.* })).step);
            n.value_ptr.* += 1;
        }
    }
}

/// Makes each file of the folder `dir` an input of `run`, so that the build
/// of `./dev loop` sees a change of one. A new file needs a new start of the
/// build, and `./dev loop` does that.
fn watchFolder(b: *std.Build, run: *std.Build.Step.Run, dir: []const u8) void {
    const io = b.graph.io;
    var top = b.root.root_dir.handle.openDir(io, b.root.joinString(b.allocator, dir) catch @panic("OOM"), .{ .iterate = true }) catch return;
    defer top.close(io);
    var w = top.walk(b.allocator) catch @panic("OOM");
    defer w.deinit();
    while (w.next(io) catch null) |f| {
        if (f.kind == .file) run.addFileInput(b.path(b.pathJoin(&.{ dir, f.path })));
    }
}

/// The steps of the generated files. Each generator reads a folder, and
/// the cache does not see a new file in a folder, so each one runs in
/// each build: each takes a few milliseconds, and a compile that embeds
/// the output runs again only when the output changes.
fn generatedFiles(b: *std.Build) Generated {
    const ref_exe = b.addExecutable(.{ .name = "reftable", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/build/reftable.zig"),
        .target = b.graph.host,
        .optimize = .Debug,
    }) });
    const ref_run = b.addRunArtifact(ref_exe);
    const table = ref_run.addOutputFileArg("reference.txt");
    ref_run.addDirectoryArg(b.path("docs/reference"));
    watchFolder(b, ref_run, "docs/reference");
    ref_run.has_side_effects = true;
    b.step("reftable", "Write zig-out/share/ztcl/reference.txt, the command table of the shell")
        .dependOn(&b.addInstallFileWithDir(table, .{ .custom = "share/ztcl" }, "reference.txt").step);

    const witgen_exe = b.addExecutable(.{ .name = "witgen", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/wasm/witgen/main.zig"),
        .target = b.graph.host,
        .optimize = .Debug,
        .imports = &.{.{ .name = "wit", .module = b.createModule(.{ .root_source_file = b.path("src/wasmrt/wit.zig") }) }},
    }) });
    const witgen_run = b.addRunArtifact(witgen_exe);
    witgen_run.addDirectoryArg(b.path("wit"));
    watchFolder(b, witgen_run, "wit");
    witgen_run.addFileArg(b.path("tools/wasm/witgen/needed.txt"));
    const p3 = witgen_run.addOutputFileArg("p3.zig");
    witgen_run.has_side_effects = true;
    b.step("witgen", "Write zig-out/share/ztcl/p3.zig, the WASI 0.3 bindings")
        .dependOn(&b.addInstallFileWithDir(p3, .{ .custom = "share/ztcl" }, "p3.zig").step);
    return .{ .reftable = table, .p3 = b.createModule(.{ .root_source_file = p3 }) };
}

/// Gives a module of src/ the generated files.
fn addGenerated(m: *std.Build.Module, g: Generated) void {
    m.addAnonymousImport("reference.txt", .{ .root_source_file = g.reftable });
    m.addImport("wasi_p3", g.p3);
}

/// A test program with the runner of tools/build/test_runner.zig, which
/// can print the names of its tests.
fn addTest(b: *std.Build, options: std.Build.TestOptions) *std.Build.Step.Compile {
    var o = options;
    if (o.test_runner == null) o.test_runner = .{ .path = b.path("tools/build/test_runner.zig"), .mode = .server };
    return b.addTest(o);
}

/// `zig build test-names`: the names of the tests of each test program of
/// the step `test`, one file for each program in zig-out/test-names/. The
/// check `dead-tests` compares them with the tests of src/ (ztcl#2588).
fn addTestNames(b: *std.Build, test_step: *std.Build.Step) void {
    const a = b.allocator;
    const names = b.step("test-names", "Write the names of the tests of zig build test to zig-out/test-names/");
    var seen: std.AutoHashMapUnmanaged(*std.Build.Step, void) = .empty;
    var steps: std.ArrayList(*std.Build.Step) = .empty;
    steps.append(a, test_step) catch @panic("OOM");
    var n: usize = 0;
    while (steps.pop()) |s| {
        if ((seen.getOrPut(a, s) catch @panic("OOM")).found_existing) continue;
        steps.appendSlice(a, s.dependencies.items) catch @panic("OOM");
        const c = s.cast(std.Build.Step.Compile) orelse continue;
        if (c.kind != .@"test") continue;
        const root = switch (c.root_module.root_source_file orelse continue) {
            .src_path => |sp| sp.sub_path,
            else => continue,
        };
        const run = std.Build.Step.Run.create(b, b.fmt("test names of {s}", .{root}));
        run.addArtifactArg(c);
        run.addArg(b.fmt("--list={s}", .{root}));
        const out = run.captureStdOut(.{});
        names.dependOn(&b.addInstallFileWithDir(out, .prefix, b.fmt("test-names/{d}.txt", .{n})).step);
        n += 1;
    }
}

fn addShared(b: *std.Build) void {
    const a = b.allocator;
    var seen: std.AutoHashMapUnmanaged(*std.Build.Step, void) = .empty;
    var compiles: std.ArrayList(*std.Build.Step.Compile) = .empty;
    var steps: std.ArrayList(*std.Build.Step) = .empty;
    for (b.top_level_steps.values()) |tl| steps.append(a, &tl.step) catch @panic("OOM");
    while (steps.pop()) |s| {
        if ((seen.getOrPut(a, s) catch @panic("OOM")).found_existing) continue;
        if (s.cast(std.Build.Step.Compile)) |c| compiles.append(a, c) catch @panic("OOM");
        steps.appendSlice(a, s.dependencies.items) catch @panic("OOM");
    }
    var done: std.AutoHashMapUnmanaged(*std.Build.Module, void) = .empty;
    var mods: std.ArrayList(*std.Build.Module) = .empty;
    for (compiles.items) |c| mods.append(a, c.root_module) catch @panic("OOM");
    while (mods.pop()) |m| {
        if ((done.getOrPut(a, m) catch @panic("OOM")).found_existing) continue;
        mods.appendSlice(a, m.import_table.values()) catch @panic("OOM");
        if (isSrcModule(b, m)) {
            addCrypto(b, m);
            if (gen_files) |g| addGenerated(m, g);
        }
    }
    const check = b.step("check-targets", "Compile each artifact of each target with no output file");
    for (compiles.items) |c| {
        const copy = std.Build.Step.Compile.create(b, .{
            .name = c.name,
            .root_module = c.root_module,
            .kind = c.kind,
            .linkage = c.linkage,
            .use_llvm = c.use_llvm,
            .use_lld = c.use_lld,
        });
        check.dependOn(&copy.step);
    }
}

/// The loops of ztcl::speech (src/speech/matmul.zig), and their forms for
/// newer CPUs than the target (src/speech/cpu_*.zig), one module of each
/// for a target and mode. src/speech/cpu.zig checks the CPU at run time:
/// a feature that goes in here needs its test there.
fn speechModule(b: *std.Build, t: std.Build.ResolvedTarget, opt: ?std.builtin.OptimizeMode, comptime name: []const u8) *std.Build.Module {
    for (speech_mods.items) |e| {
        if (e.opt == opt and std.meta.eql(e.t.query, t.query) and std.mem.eql(u8, e.name, name)) return e.m;
    }
    const loops = comptime std.mem.eql(u8, name, "matmul");
    var q = std.Target.Query.fromTarget(&t.result);
    if (t.result.cpu.arch == .x86_64 and !loops) {
        const F = std.Target.x86.Feature;
        const x = std.Target.x86.featureSet;
        q.cpu_features_add.addFeatureSet(x(&[_]F{ .sse3, .ssse3, .sse4_1, .sse4_2, .popcnt, .avx, .avx2, .bmi, .bmi2, .fma }));
        if (comptime std.mem.eql(u8, name, "avxvnni")) q.cpu_features_add.addFeatureSet(x(&[_]F{.avxvnni}));
        if (comptime std.mem.eql(u8, name, "avx512")) {
            q.cpu_features_add.addFeatureSet(x(&[_]F{ .avx512f, .avx512dq, .avx512bw, .avx512vl, .avx512vnni }));
            // The tuning of some CPUs splits each vector of 512 bits.
            q.cpu_features_sub.addFeatureSet(x(&[_]F{.prefer_256_bit}));
        }
    }
    if (t.result.cpu.arch == .aarch64 and comptime std.mem.eql(u8, name, "dotprod")) {
        q.cpu_features_add.addFeatureSet(std.Target.aarch64.featureSet(&[_]std.Target.aarch64.Feature{.dotprod}));
    }
    const m = b.createModule(.{ .root_source_file = b.path("src/speech/" ++ (if (loops) "" else "cpu_") ++ name ++ ".zig"), .target = if (loops) t else b.resolveTargetQuery(q), .optimize = opt });
    if (!loops) m.addImport("speech_matmul", speechModule(b, t, opt, "matmul"));
    speech_mods.append(b.allocator, .{ .t = t, .opt = opt, .name = name, .m = m }) catch @panic("OOM");
    return m;
}

var speech_mods: std.ArrayList(struct { t: std.Build.ResolvedTarget, opt: ?std.builtin.OptimizeMode, name: []const u8, m: *std.Build.Module }) = .empty;

/// The target of the kernel modules: the CPU of `t`, with its model,
/// and more features.
fn kernelTarget(b: *std.Build, t: std.Build.ResolvedTarget) std.Build.ResolvedTarget {
    var q = std.Target.Query.fromTarget(&t.result);
    if (t.result.cpu.arch == .x86_64) {
        const F = std.Target.x86.Feature;
        q.cpu_features_add.addFeatureSet(std.Target.x86.featureSet(&[_]F{ .sse3, .ssse3, .sse4_1, .sse4_2, .popcnt, .pclmul, .aes, .avx, .avx2, .bmi, .bmi2 }));
    }
    if (t.result.cpu.arch == .aarch64) {
        q.cpu_features_add.addFeatureSet(std.Target.aarch64.featureSet(&[_]std.Target.aarch64.Feature{.aes}));
    }
    return b.resolveTargetQuery(q);
}

/// Stage 1 of the JSON parser (src/json/index.zig) as a module, with
/// the module of its AVX2 form (src/crypto/x86_json.zig) compiled for
/// `kt`. The two import each other. One pair serves each target and
/// mode, so a compilation never has two modules of the same file.
var json_mods: std.ArrayList(struct { t: std.Build.ResolvedTarget, opt: ?std.builtin.OptimizeMode, m: *std.Build.Module }) = .empty;

/// The module of src/bytescan.zig for each target and mode: one, as a
/// file is in one module of a compile. It has the CPU of the target, with
/// no check at run time.
fn bytescanModule(b: *std.Build, t: std.Build.ResolvedTarget, opt: ?std.builtin.OptimizeMode) *std.Build.Module {
    for (bytescan_mods.items) |e| {
        if (e.opt == opt and std.meta.eql(e.t.query, t.query)) return e.m;
    }
    const m = b.createModule(.{ .root_source_file = b.path("src/bytescan.zig"), .target = t, .optimize = opt });
    bytescan_mods.append(b.allocator, .{ .t = t, .opt = opt, .m = m }) catch @panic("OOM");
    return m;
}

var bytescan_mods: @TypeOf(json_mods) = .empty;

/// The HTML parser (src/html/) of the interpreter for a target and mode:
/// one of each, as a file is in one module of a compile. It reads
/// untrusted pages, so it keeps the runtime safety checks in each mode,
/// as the PDF reader does: Debug and ReleaseSafe keep their mode, and the
/// others are ReleaseSafe. It imports the `bytescan` of the mode of the
/// interpreter, which the interpreter imports too.
fn htmlModule(b: *std.Build, t: std.Build.ResolvedTarget, opt: ?std.builtin.OptimizeMode) *std.Build.Module {
    for (html_mods.items) |e| {
        if (e.opt == opt and std.meta.eql(e.t.query, t.query)) return e.m;
    }
    const safe: ?std.builtin.OptimizeMode = if (opt) |o| switch (o) {
        .Debug, .ReleaseSafe => o,
        .ReleaseFast, .ReleaseSmall => .ReleaseSafe,
    } else null;
    const m = b.createModule(.{ .root_source_file = b.path("src/html/html.zig"), .target = t, .optimize = safe });
    m.addImport("bytescan", bytescanModule(b, t, opt));
    html_mods.append(b.allocator, .{ .t = t, .opt = opt, .m = m }) catch @panic("OOM");
    return m;
}

var html_mods: @TypeOf(json_mods) = .empty;

fn jsonIndex(b: *std.Build, t: std.Build.ResolvedTarget, kt: std.Build.ResolvedTarget, opt: ?std.builtin.OptimizeMode) *std.Build.Module {
    for (json_mods.items) |e| {
        if (e.opt == opt and std.meta.eql(e.t.query, t.query)) return e.m;
    }
    const idx = b.createModule(.{ .root_source_file = b.path("src/json/index.zig"), .target = t, .optimize = opt });
    const x86 = b.createModule(.{ .root_source_file = b.path("src/crypto/x86_json.zig"), .target = kt, .optimize = opt });
    idx.addImport("json_x86", x86);
    x86.addImport("json_index", idx);
    json_mods.append(b.allocator, .{ .t = t, .opt = opt, .m = idx }) catch @panic("OOM");
    return idx;
}

/// The targets of `zig build runtimes` and `ztcl build --target`.
const runtime_targets = [_][]const u8{ "x86_64-linux", "aarch64-linux", "x86_64-macos", "aarch64-macos", "x86_64-windows", "aarch64-windows" };

/// The values of `-Dprofile`.
const Profile = enum { full, edge };

/// The features that `-Dprofile=edge` leaves out (ztcl#1387). It keeps
/// regexp, binary, zlib, json, and the capabilities clock, event, and
/// socket with tls.
const edge_drop = "oo,coroutine,interp,launch,exec,thread,vm,meter,linux,screen,notify,device,location,motion,audio,mic,tui,sysinfo,signal,watch,appdata,filesync,registry,credential,folder,keychain,defaults,jit,hello,vt,probe,disasm,service,opt,safe,cookiejar,cdp,browser";

/// The targets of `zig build edge-runtimes`: the name of the folder and
/// the target of Zig.
const edge_targets = [_]struct { name: []const u8, query: []const u8 }{
    .{ .name = "x86_64-linux", .query = "x86_64-linux-musl" },
    .{ .name = "aarch64-linux", .query = "aarch64-linux-musl" },
    .{ .name = "wasm32-wasi", .query = "wasm32-wasi" },
};

/// `edge_drop` without the parts that a flag of the command line turns on:
/// `-Dmod-NAME=true` and `-Djit=true`.
fn edgeDrops(b: *std.Build, given: [all_modules.len]?bool, jit: ?bool) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    var it = std.mem.splitScalar(u8, edge_drop, ',');
    next: while (it.next()) |name| {
        if (jit == true and std.mem.eql(u8, name, "jit")) continue;
        for (all_modules, given) |m, g| if (g == true and std.mem.eql(u8, name, m.name)) continue :next;
        if (out.items.len > 0) out.append(b.allocator, ',') catch @panic("OOM");
        out.appendSlice(b.allocator, name) catch @panic("OOM");
    }
    return out.items;
}

/// The flags of the modules of `-Dprofile=edge`: json and tls are on.
fn edgeModules(given: [all_modules.len]?bool) [all_modules.len]?bool {
    var v = given;
    inline for (.{ "json", "tls" }) |name| {
        const i = moduleIndex(name);
        if (v[i] == null) v[i] = true;
    }
    return v;
}

/// The options of an app runtime: the binary that runs only the payload
/// of `ztcl build`.
const AppRuntime = struct {
    drop: []const u8,
    /// Builds the JIT on a target that has one.
    jit: bool,
    on: [all_modules.len]bool,
    observe: bool,
    tzdata: bool,
    /// Null for the default of the target: true, and false for wasm.
    enc_tables: ?bool,
    size_plant: usize,
};

/// The app runtime for the target `at`, in ReleaseSmall and stripped, as
/// `runtimes`. It prints a panic with no stack trace, so it has no unwind
/// tables.
fn addAppRuntime(b: *std.Build, at: std.Build.ResolvedTarget, o: AppRuntime) *std.Build.Step.Compile {
    const r = at.result;
    const opts = b.addOptions();
    opts.addOption(bool, "gc_precise", false);
    opts.addOption(bool, "aot", false);
    opts.addOption(bool, "jit", o.jit and !features_table.listHas(o.drop, "jit") and ((r.cpu.arch == .x86_64 and (r.os.tag == .linux or r.os.tag == .windows)) or (r.cpu.arch == .aarch64 and (r.os.tag == .linux or r.os.tag == .macos))));
    opts.addOption(bool, "jit_bug", false);
    opts.addOption(bool, "aot_region", false);
    addModuleOptions(b, opts, o.on);
    opts.addOption(usize, "size_plant", o.size_plant);
    opts.addOption(bool, "tsan_plant", false);
    opts.addOption(bool, "observe", o.observe);
    opts.addOption(bool, "tzdata", o.tzdata);
    if (o.enc_tables) |v| opts.addOption(bool, "enc_tables", v);
    opts.addOption([]const u8, "drop", o.drop);
    opts.addOption(bool, "app_only", true);
    const lib = b.createModule(.{ .root_source_file = b.path("src/ztcl.zig"), .target = at, .optimize = .small, .unwind_tables = .none });
    lib.addOptions("build_options", opts);
    addVt(b, lib, at, .small);
    const exe = b.addExecutable(.{
        .name = "ztcl",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/cli/main.zig"),
            .target = at,
            .optimize = .small,
            .strip = true,
            // `panic` of main.zig prints no stack trace, so nothing reads them.
            .unwind_tables = .none,
            .imports = &.{.{ .name = "ztcl", .module = lib }},
        }),
    });
    // The interpreter can use 5 MiB of native stack, as in the `ztcl` program.
    if (r.os.tag == .wasi) exe.stack_size = 8 << 20;
    if (r.os.tag == .macos) exe.headerpad_size = 0x1000;
    return exe;
}

/// The `-Dmod-NAME` flags of the command line, or null for each module
/// that has none.
fn modulesGiven(b: *std.Build) [all_modules.len]?bool {
    var given: [all_modules.len]?bool = undefined;
    for (all_modules, &given) |m, *g| g.* = b.option(bool, b.fmt("mod-{s}", .{m.name}), b.fmt("Put the module {s} in the build or leave it out", .{m.name}));
    return given;
}

fn moduleFlags(batteries: Batteries, given: [all_modules.len]?bool, drop: []const u8) [all_modules.len]bool {
    // `ztcl build --strip` can leave out only what has a row in the table of the
    // features. A new module with no row would stay in each program (#2620).
    comptime for (all_modules) |m| if (m.std and features_table.index(m.name) == null) @compileError("the module " ++ m.name ++ " has no row in src/features_table.zig");
    var on: [all_modules.len]bool = undefined;
    for (all_modules, 0..) |m, i| {
        on[i] = given[i] orelse switch (batteries) {
            .core => false,
            .std => m.std,
            .full => true,
        };
        if (features_table.listHas(drop, m.name)) on[i] = false;
    }
    var changed = true;
    while (changed) {
        changed = false;
        for (all_modules, 0..) |m, i| {
            if (!on[i]) continue;
            for (m.needs) |need| {
                const j = for (all_modules, 0..) |n, k| {
                    if (std.mem.eql(u8, n.name, need)) break k;
                } else @panic("a module needs an unknown module");
                if (!on[j]) {
                    on[j] = true;
                    changed = true;
                    std.debug.print("the module {s} is in the build because {s} needs it\n", .{ need, m.name });
                }
            }
        }
    }
    return on;
}

/// The index of a module in `all_modules`.
/// The interpreter with no capability as one COFF library for x86_64 with
/// no import, for `ztcl-enclave.dll`. The target is UEFI, so the
/// library calls no function of Windows.
fn addEnclaveCore(b: *std.Build, size_plant: usize) *std.Build.Step.Compile {
    const obj = b.addLibrary(.{ .name = "ztcl-enclave-core", .linkage = .static, .root_module = b.createModule(.{
        .root_source_file = b.path("src/enclave_core.zig"),
        .target = b.resolveTargetQuery(.{ .cpu_arch = .x86_64, .os_tag = .uefi }),
        .optimize = .ReleaseSmall,
        .single_threaded = true,
        .stack_check = false,
        .red_zone = false,
    }) });
    const opts = b.addOptions();
    opts.addOption(bool, "gc_precise", true);
    opts.addOption(bool, "jit", false);
    opts.addOption(bool, "aot", false);
    opts.addOption(bool, "shell", false);
    opts.addOption(bool, "jit_bug", false);
    opts.addOption(bool, "aot_region", false);
    opts.addOption(bool, "tsan_plant", false);
    opts.addOption(usize, "size_plant", size_plant);
    opts.addOption(WebThreads, "web_threads", .none);
    opts.addOption(bool, "wasm_point", false);
    opts.addOption(bool, "wasm_host", false);
    var off: [all_modules.len]bool = @splat(false);
    off[moduleIndex("json")] = true;
    addModuleOptions(b, opts, off);
    obj.root_module.addOptions("build_options", opts);
    // The enclave CRT has no helpers of 128-bit floats.
    obj.bundle_compiler_rt = true;
    return obj;
}

/// The ztcl unikernel (src/unikernel.zig): x86-64 with no operating
/// system, at the address of src/uk/link.ld, with the JIT. Interrupts come on the
/// stack of the code that runs, so the code has no red zone.
fn addUnikernel(b: *std.Build, size_plant: usize, host: std.Build.ResolvedTarget) *std.Build.Step.Compile {
    // The CPU of the `ztcl` program, so the guest code is the same code as the
    // code of the host.
    var query: std.Target.Query = .{ .cpu_arch = .x86_64, .os_tag = .freestanding, .abi = .none };
    if (host.result.cpu.arch == .x86_64) {
        query.cpu_model = .{ .explicit = host.result.cpu.model };
        query.cpu_features_add = host.result.cpu.features;
    }
    const exe = b.addExecutable(.{ .name = "ztcl-unikernel", .root_module = b.createModule(.{
        .root_source_file = b.path("src/unikernel.zig"),
        .target = b.resolveTargetQuery(query),
        .optimize = .ReleaseFast,
        .single_threaded = true,
        .stack_check = false,
        .red_zone = false,
        .pic = false,
    }) });
    exe.pie = false;
    exe.setLinkerScript(b.path("src/uk/link.ld"));
    const opts = b.addOptions();
    opts.addOption(bool, "gc_precise", false);
    opts.addOption(bool, "jit", true);
    opts.addOption(bool, "aot", false);
    opts.addOption(bool, "shell", false);
    opts.addOption(bool, "jit_bug", false);
    opts.addOption(bool, "aot_region", false);
    opts.addOption(bool, "tsan_plant", false);
    opts.addOption(usize, "size_plant", size_plant);
    opts.addOption(WebThreads, "web_threads", .none);
    opts.addOption(bool, "wasm_point", false);
    opts.addOption(bool, "wasm_host", false);
    opts.addOption(bool, "cext", false);
    opts.addOption(bool, "vm_test_key", false);
    opts.addOption(bool, "vm_fetch", false);
    const off: [all_modules.len]bool = @splat(false);
    addModuleOptions(b, opts, off);
    exe.root_module.addOptions("build_options", opts);
    exe.bundle_compiler_rt = true;
    return exe;
}

/// The Tcl OS (src/tclos.zig): the AArch64 unikernel for the Cortex-A53
/// of the BCM2710, at the address of src/uk/pi/link.ld, with
/// no JIT and no module.
fn addTclos(b: *std.Build, size_plant: usize, script: std.Build.LazyPath, qemu_exit: bool, fb_test: bool, sd_test: bool, linux_test: bool, boot_test: bool, version: []const u8) *std.Build.Step.Compile {
    const query: std.Target.Query = .{
        .cpu_arch = .aarch64,
        .os_tag = .freestanding,
        .abi = .none,
        .cpu_model = .{ .explicit = &std.Target.aarch64.cpu.cortex_a53 },
    };
    const exe = b.addExecutable(.{ .name = "kernel8", .root_module = b.createModule(.{
        .root_source_file = b.path("src/tclos.zig"),
        .target = b.resolveTargetQuery(query),
        .optimize = .ReleaseSafe,
        .single_threaded = true,
        .stack_check = false,
        .pic = false,
    }) });
    exe.pie = false;
    exe.entry = .{ .symbol_name = "_start" };
    exe.setLinkerScript(b.path("src/uk/pi/link.ld"));
    exe.root_module.addAnonymousImport("tclos_script", .{ .root_source_file = script });
    if (linux_test) {
        // A program for Linux, at the address of `uk/pi/linux.zig`
        const program = b.addExecutable(.{ .name = "program", .root_module = b.createModule(.{
            .root_source_file = b.path("tests/tclos/program.zig"),
            .target = b.resolveTargetQuery(.{ .cpu_arch = .aarch64, .os_tag = .linux, .abi = .musl, .cpu_model = .{ .explicit = &std.Target.aarch64.cpu.cortex_a53 } }),
            .optimize = .ReleaseSmall,
            .strip = true,
        }) });
        program.image_base = 0x8000_0000;
        exe.root_module.addAnonymousImport("tclos_program", .{ .root_source_file = program.getEmittedBin() });
    }
    const opts = b.addOptions();
    opts.addOption(bool, "gc_precise", false);
    opts.addOption(bool, "jit", false);
    opts.addOption(bool, "aot", false);
    opts.addOption(bool, "shell", false);
    opts.addOption(bool, "jit_bug", false);
    opts.addOption(bool, "aot_region", false);
    opts.addOption(bool, "tsan_plant", false);
    opts.addOption(usize, "size_plant", size_plant);
    opts.addOption(WebThreads, "web_threads", .none);
    opts.addOption(bool, "wasm_point", false);
    opts.addOption(bool, "wasm_host", false);
    opts.addOption(bool, "cext", false);
    opts.addOption(bool, "vm_test_key", false);
    opts.addOption(bool, "vm_fetch", false);
    opts.addOption(bool, "tclos_qemu_exit", qemu_exit);
    opts.addOption(bool, "tclos_fb_test", fb_test);
    opts.addOption(bool, "tclos_sd_test", sd_test);
    opts.addOption(bool, "tclos_linux_test", linux_test);
    opts.addOption(bool, "tclos_boot_test", boot_test);
    opts.addOption([]const u8, "version", version);
    const off: [all_modules.len]bool = @splat(false);
    addModuleOptions(b, opts, off);
    exe.root_module.addOptions("build_options", opts);
    exe.bundle_compiler_rt = true;
    return exe;
}

fn moduleIndex(comptime name: []const u8) usize {
    inline for (all_modules, 0..) |m, i| {
        if (comptime std.mem.eql(u8, m.name, name)) return i;
    }
    @compileError("no module " ++ name);
}

/// Adds `mod_NAME` for each module and `modules`, the names in the build.
fn addModuleOptions(b: *std.Build, opts: *std.Build.Step.Options, on: [all_modules.len]bool) void {
    var names: std.ArrayList(u8) = .empty;
    for (all_modules, on) |m, v| {
        opts.addOption(bool, b.fmt("mod_{s}", .{m.name}), v);
        if (!v) continue;
        if (names.items.len > 0) names.append(b.allocator, ' ') catch @panic("OOM");
        names.appendSlice(b.allocator, m.name) catch @panic("OOM");
    }
    opts.addOption([]const u8, "modules", names.items);
}
