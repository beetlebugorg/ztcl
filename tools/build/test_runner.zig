//! The test runner of the unit tests of the interpreter: the default
//! runner of Zig with one more argument, `--shard=K/N`.
//!
//! With `--shard=K/N`, the runner gives the build runner only the tests
//! of shard K of N. `zig build test` runs N copies of one test binary at
//! the same time, one for each shard, so the tests use all the cores in
//! place of one. With no `--shard`, the `ztcl` program runs each test, as the
//! default runner does.
//!
//! Each copy makes the same split, from the list of tests alone. A test
//! of the table `slow` costs its time in milliseconds, and each other
//! test costs 100. The tests go in order of cost, the highest first, and
//! each goes to the shard with the lowest sum, the first such shard on a
//! tie. A test that the table does not name is only a test of cost 100.
//!
//! The rest follows the default `ztcl` program of Zig 0.17 (lib/compiler/
//! test_runner.zig): the messages of `std.zig.Server` with `--listen=-`,
//! a new testing allocator and a new testing I/O for each test, and the
//! count of leaks and of logged errors. A run with no `--listen=-`
//! prints one line for each test and exits 1 when a test fails. The
//! runner has no fuzz mode.
//!
//! With `--list=ROOT`, the runner runs no test: it prints `root ROOT`, the
//! root file of the program, and then the name of each test, one on each
//! line. `zig build test-names` uses it.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const builtin = @import("builtin");
const std = @import("std");
const Io = std.Io;
const testing = std.testing;

/// On Windows the tests print no stack for an error.Unexpected (ztcl#2686).
/// A TLS test server of src/tls_package_tests.zig writes until its client
/// has gone, and on Windows that write ends with the status LOCAL_DISCONNECT,
/// which the standard library of Zig 0.17 maps to no error of its own. So it
/// printed the status and a stack each time, the test passed, and the run of
/// its shard counted as failed for the output. A test still gets the error.
pub const std_options: std.Options = .{
    .logFn = log,
    .unexpected_error_tracing = builtin.os.tag != .windows and (std.Options{}).unexpected_error_tracing,
};

/// True when the allocator of the tests keeps the call stack of each
/// allocation, which a leak or a double free prints. On macOS Zig walks a
/// stack with the DWARF data of the program, and that was most of the time
/// of the tests, so it keeps none there. ZTCL_TEST_STACKS=1 brings them
/// back. ZTCL_TEST_STACKS=0 turns them off on Linux: `./dev loop test` does so,
/// as its program has no slots for JIT code (`jit_space`), and each stack through
/// JIT code loads the unwind tables again there. A test that fails names its line
/// in both cases.
fn keepsStacks(environ: std.process.Environ) bool {
    if (builtin.os.tag.isDarwin()) return environ.getPosix("ZTCL_TEST_STACKS") != null;
    if (builtin.os.tag == .linux) if (environ.getPosix("ZTCL_TEST_STACKS")) |v| if (std.mem.eql(u8, v, "0")) return false;
    return std.debug.sys_can_stack_trace and builtin.mode == .debug;
}

var log_err_count: usize = 0;
var fba_buffer: [8192]u8 = undefined;
var fba: std.heap.FixedBufferAllocator = .init(&fba_buffer);
var stdin_buffer: [4096]u8 = undefined;
var stdout_buffer: [4096]u8 = undefined;
var stdin_reader: Io.File.Reader = undefined;
var stdout_writer: Io.File.Writer = undefined;
const runner_io: Io = Io.Threaded.global_single_threaded.io();

/// The indexes in `builtin.test_functions` of the tests of this shard.
var shard: []const u32 = &.{};

/// With `--filter=TEXT`, the ztcl-unit program runs only the tests whose
/// names have TEXT.
var filter: ?[]const u8 = null;

/// The root file of `--list=ROOT`.
var list_root: ?[]const u8 = null;

/// A write to a closed pipe gives an error and no signal, as in the `ztcl`
/// program (`sys.ignorePipeSignal`). The `Io` of a test catches the signal,
/// and puts the old state back when the test ends. With the default state, a
/// late write between two tests ends the process and all its other tests.
fn ignorePipeSignal() void {
    if (comptime std.posix.Sigaction == void or !@hasField(std.posix.SIG, "PIPE")) return;
    std.posix.sigaction(.PIPE, &.{
        .handler = .{ .handler = std.posix.SIG.IGN },
        .mask = std.posix.sigemptyset(),
        .flags = 0,
    }, null);
}

pub fn main(init: std.process.Init.Minimal) void {
    ignorePipeSignal();
    const args = init.args.toSlice(fba.allocator()) catch |err| std.debug.panic("unable to parse command line args: {t}", .{err});
    var listen = false;
    var k: u32 = 0;
    var n: u32 = 1;
    for (args[1..]) |arg| {
        if (std.mem.eql(u8, arg, "--listen=-")) {
            listen = true;
        } else if (std.mem.startsWith(u8, arg, "--seed=")) {
            testing.random_seed = std.fmt.parseUnsigned(u32, arg["--seed=".len..], 0) catch @panic("bad --seed");
        } else if (std.mem.startsWith(u8, arg, "--list=")) {
            list_root = arg["--list=".len..];
        } else if (std.mem.startsWith(u8, arg, "--filter=")) {
            filter = arg["--filter=".len..];
        } else if (std.mem.startsWith(u8, arg, "--shard=")) {
            const v = arg["--shard=".len..];
            const slash = std.mem.indexOfScalar(u8, v, '/') orelse @panic("bad --shard: give K/N");
            k = std.fmt.parseUnsigned(u32, v[0..slash], 10) catch @panic("bad --shard");
            n = std.fmt.parseUnsigned(u32, v[slash + 1 ..], 10) catch @panic("bad --shard");
            if (n == 0 or k >= n) @panic("bad --shard: K must be below N");
        } else if (std.mem.startsWith(u8, arg, "--cache-dir")) {
            // The build runner gives it for fuzz tests only.
        } else {
            std.debug.panic("unrecognized command line argument: {s}", .{arg});
        }
    }
    shard = split(std.heap.page_allocator, k, n) catch @panic("out of memory");
    if (list_root) |root| {
        printNames(root) catch @panic("cannot write the names of the tests");
        return;
    }
    if (listen) {
        mainServer(init) catch |err| std.debug.panic("internal test runner failure: {t}", .{err});
    } else {
        mainTerminal(init);
    }
}

/// Prints the name of each test. A name with a line end is on one line.
fn printNames(root: []const u8) !void {
    stdout_writer = .initStreaming(.stdout(), runner_io, &stdout_buffer);
    const w = &stdout_writer.interface;
    try w.print("root {s}\n", .{root});
    for (builtin.test_functions) |t| {
        for (t.name) |c| switch (c) {
            '\n' => try w.writeAll("\\n"),
            else => try w.writeByte(c),
        };
        try w.writeByte('\n');
    }
    try w.flush();
}

/// The tests that take more than 1 s in a Debug build on x86-64 Linux,
/// with their time in milliseconds. The test "the table of the slow tests"
/// (src/limits_tests.zig) finds a name that no test has any more.
pub const slow = [_]struct { []const u8, u32 }{
    .{ "text.bidi_tests.test.BidiTest-18.0.0, part 1 of 8", 16300 },
    .{ "text.bidi_tests.test.BidiTest-18.0.0, part 2 of 8", 16300 },
    .{ "text.bidi_tests.test.BidiTest-18.0.0, part 3 of 8", 16300 },
    .{ "text.bidi_tests.test.BidiTest-18.0.0, part 4 of 8", 16300 },
    .{ "text.bidi_tests.test.BidiTest-18.0.0, part 5 of 8", 16300 },
    .{ "text.bidi_tests.test.BidiTest-18.0.0, part 6 of 8", 16300 },
    .{ "text.bidi_tests.test.BidiTest-18.0.0, part 7 of 8", 16300 },
    .{ "text.bidi_tests.test.BidiTest-18.0.0, part 8 of 8", 16300 },
    .{ "text.bidi_tests.test.BidiCharacterTest-18.0.0, part 1 of 2", 9700 },
    .{ "text.bidi_tests.test.BidiCharacterTest-18.0.0, part 2 of 2", 9700 },
    .{ "vm.pgp.test.fuzz: no changed signature passes or crashes", 17430 },
    .{ "search.cmd_tests.test.ztcl::search: a changed segment gives an error, not a bad read", 2586 },
    .{ "dns_tests.test.dns: a name below local goes to mDNS with no search name, and the policy holds", 2554 },
    .{ "template.ac.test.template ac: next equals indexOfPos for each delimiter", 1914 },
    .{ "avr.gen_tests.test.moves of many lengths at many speeds end on the target with no overshoot", 1813 },
    .{ "jit.tests.test.the compute limit bounds the CPU time of each step: scripts 1 to 8", 9997 },
    .{ "jit.tests.test.the compute limit bounds the CPU time of each step: scripts 17 and on", 7624 },
    .{ "gc_tests.test.the body of each command at the top level reaches a collection", 5917 },
    .{ "jit.a64_dis.test.a64_dis: each row of the golden table decodes to its own word", 5829 },
    .{ "cli.caphint.test.caphint: one command of each capability that has commands", 1200 },
    .{ "jit.tests.test.a read of a guard page of the region faults", 10146 },
    .{ "limits_tests.test.ztcl::vt feed and resize pay compute units for the cells of the screen", 4322 },
    .{ "jit.tests.test.one command that builds a large result stops below twice the memory limit", 3703 },
    .{ "filesync_tests.test.ztcl::file sync flushes and syncs a file", 3409 },
    .{ "dns_tests.test.dns: socket -async returns before the answer, and the channel gets its result", 3007 },
    .{ "jit.tests.test.jit: compiled code with a collection at each allocation", 2815 },
    .{ "jit.tests.test.the compute limit bounds the CPU time of each step: scripts 9 to 16", 2360 },
    .{ "audio.cmd_test.test.audio pattern: each beat at 120 BPM is a multiple of 24,000 frames after 10 minutes", 2147 },
    .{ "fetch.tests.test.ztcl::fetch get: the lines of a reply that are no data have a limit", 2090 },
    .{ "fetch.tests.test.ztcl::fetch get: -timeout and -idle end a request to a server that sends nothing", 1770 },
    .{ "exec_tests.test.ztcl::process wait: the end and the peak memory of a background process", 1710 },
    .{ "fetch.tests.test.ztcl::fetch get: -timeout and -idle end the handshake of https", 1000 },
    .{ "fetch.liar_tests.test.ztcl::fetch get: a reply with no end stops at a limit", 5000 },
    .{ "fetch.liar_tests.test.ztcl::fetch extract: 200,000 empty folders, and two files with one name", 4000 },
    .{ "limits_tests.test.the memory limit stops a script at the same point when the allocator grows a block in place or copies it", 2044 },
    .{ "audio.cmd_test.test.audio pattern: a tempo change at a frame keeps the position, and the beats stay exact", 1960 },
    .{ "limits_tests.test.the pages of a ztcl::vt terminal count toward the memory limit", 1705 },
    .{ "watch_tests.test.ztcl::watch gives the one pair of an overflow", 1630 },
    .{ "observe_tests.test.observe: the output, units, memory, and collections are the same with the service on, with and without the JIT", 1578 },
    .{ "dns_tests.test.dns: an answer for a name of a host rule cannot point at this machine or its network", 1507 },
    .{ "jit.tests.test.jit: stress mode 1 fails the allocations of tier 2 compiles in turn", 1457 },
    .{ "gc_tests.test.a child that runs a coroutine keeps the values of each stack", 1342 },
    .{ "zipread.test.zipread: malformed archives are errors", 1299 },
    .{ "dns_tests.test.dns: rounds of the fuzz of the answer reader (dns_fuzz.zig)", 1244 },
    .{ "jit.tests.test.jit: named code of events stays in its part of the JIT memory", 1091 },
    .{ "tensor.tests.test.linear has the bits of matmul with the transpose, on each count of threads", 1027 },
    .{ "http_package_tests.test.http: the limits of the headers of a reply", 15847 },
    .{ "strings_tests.test.a short part of a long string does not hold the string (ztcl#2667)", 12657 },
    .{ "typeset.subset.test.a changed byte of a font with CFF outlines gives an error or a subset, and no crash (#1561)", 12617 },
    .{ "wasmrt.tests.test.ztcl::wasm: GC objects count toward the memory limit (#2537)", 11117 },
    .{ "child_tests.test.a child with its own heap stops at the same step whatever garbage the parent made (#2569)", 9825 },
    .{ "wasmrt.cont_tests.test.ztcl::wasm: the limits of continuations (#2553)", 8450 },
    .{ "wasmrt.gc_tests.test.ztcl::wasm: objects that no root reaches are freed (#2565)", 7346 },
    .{ "highlight.tests.test.highlight: the work is linear in the text", 6734 },
    .{ "edge.wait_tests.test.edge: each wait for a peer that says nothing ends at the limit (#2673)", 4494 },
    .{ "edge.wait_tests.test.edge: a cancel ends each wait, also in a catch and in a child (#2673)", 4339 },
    .{ "speech.cmd_tests.test.speech: a script of a stream can close the stream (ztcl#2597)", 4246 },
    .{ "http_package_tests.test.http: -timeout ends a connect that gets no answer, and timers run in that time (#2646)", 4236 },
    .{ "edge.handler_tests.test.edge: a child, a file, and a module work after each kind of state", 3742 },
    .{ "cloud.aws_boot.test.the script of a host sends the result of each task", 3700 },
    .{ "child_tests.test.a call between two heaps keeps the values of each caller on the native stack (#2569)", 3678 },
    .{ "sockets_tests.test.socket: a long queue of output comes in order, in each buffering mode", 3641 },
    .{ "jit.tests.test.tier 2: a small proc runs inline, and each change of it exits (#2449)", 3633 },
    .{ "child_tests.test.a script of a safe child with its own heap stops at the same step whatever garbage the parent made (#2569)", 3537 },
    .{ "tls_package_tests.test.ztcl::tls: a write with -blocking 0 does not wait for the peer (#2666)", 2771 },
    .{ "child_tests.test.a coroutine between two heaps keeps the values on the stack that it left (#2569)", 2622 },
    .{ "websocket_package_tests.test.websocket: a full queue of recv stops the reader and loses no message", 2587 },
    .{ "http_package_tests.test.http: -timeout ends the TLS handshake with a server that never answers (#2646)", 2548 },
    .{ "websocket_package_tests.test.websocket: a peer cannot send much more than recv takes", 2547 },
    .{ "child_tests.test.interp create -capabilities: a child gets no command of another capability (#2601)", 2310 },
    .{ "websocket_package_tests.test.websocket: a silent client does not hold the event loop", 2193 },
    .{ "http_package_tests.test.http: a socket with data left over does not serve the next request", 2159 },
    .{ "edge.serve_tests.test.serve: a client that never reads holds no worker", 2100 },
    .{ "websocket_package_tests.test.websocket: the handshake key and the frame mask are unpredictable", 2048 },
    .{ "exec_tests.test.the time limit of exec kills a process that calls setsid", 2022 },
};

fn cost(name: []const u8) u32 {
    for (slow) |e| if (std.mem.eql(u8, e[0], name)) return e[1];
    return 100;
}

/// The indexes of the tests of shard `k` of `n`, in the order of the
/// list of tests.
fn split(a: std.mem.Allocator, k: u32, n: u32) ![]const u32 {
    const fns = builtin.test_functions;
    const order = try a.alloc(u32, fns.len);
    defer a.free(order);
    for (order, 0..) |*o, i| o.* = @intCast(i);
    std.sort.pdq(u32, order, {}, struct {
        fn more(_: void, x: u32, y: u32) bool {
            const cx = cost(builtin.test_functions[x].name);
            const cy = cost(builtin.test_functions[y].name);
            return cx > cy or (cx == cy and x < y);
        }
    }.more);
    const load = try a.alloc(u64, n);
    defer a.free(load);
    @memset(load, 0);
    const mine = try a.alloc(bool, fns.len);
    defer a.free(mine);
    @memset(mine, false);
    for (order) |i| {
        const s = std.mem.indexOfMin(u64, load);
        load[s] += cost(fns[i].name);
        if (s == k) mine[i] = true;
    }
    var list: std.ArrayList(u32) = .empty;
    for (mine, 0..) |m, i| if (m) try list.append(a, @intCast(i));
    return list.toOwnedSlice(a);
}

/// Sets up the testing allocator and the testing I/O for one test.
fn begin(init: std.process.Init.Minimal) void {
    testing.allocator_instance = .init(std.heap.page_allocator, .{
        .canary = 0xc3a701ba,
        .check_write_after_free = true,
        .stack_trace_frames = if (keepsStacks(init.environ)) 7 else 0,
    });
    testing.io_instance = .init(testing.allocator, .{
        .argv0 = .init(init.args),
        .environ = init.environ,
    });
    testing.environ = init.environ;
    log_err_count = 0;
}

fn mainServer(init: std.process.Init.Minimal) !void {
    stdin_reader = .initStreaming(.stdin(), runner_io, &stdin_buffer);
    stdout_writer = .initStreaming(.stdout(), runner_io, &stdout_buffer);
    var server: std.zig.Server = .{ .in = &stdin_reader.interface, .out = &stdout_writer.interface };
    try server.serveStringMessage(.zig_version, builtin.zig_version_string);
    while (true) {
        const hdr = try server.receiveMessage();
        switch (hdr.tag) {
            .exit => std.process.exit(0),
            .query_test_metadata => {
                var sa: std.heap.SafeAllocator = .init(std.heap.page_allocator, .{});
                defer if (sa.deinit() != 0) @panic("internal test runner memory leak");
                const gpa = sa.allocator();
                var string_bytes: std.ArrayList(u8) = .empty;
                defer string_bytes.deinit(gpa);
                try string_bytes.append(gpa, 0);
                const names = try gpa.alloc(u32, shard.len);
                defer gpa.free(names);
                const panics = try gpa.alloc(u32, shard.len);
                defer gpa.free(panics);
                for (shard, names, panics) |i, *name, *p| {
                    const t = builtin.test_functions[i];
                    name.* = @intCast(string_bytes.items.len);
                    try string_bytes.appendSlice(gpa, t.name);
                    try string_bytes.append(gpa, 0);
                    p.* = 0;
                }
                try server.serveTestMetadata(.{ .names = names, .expected_panic_msgs = panics, .string_bytes = string_bytes.items });
            },
            .run_test => {
                begin(init);
                const index = try server.receiveBody_u32();
                const test_fn = builtin.test_functions[shard[index]];
                try server.serveStringMessage(.test_started, &.{});
                const TestResults = std.zig.Server.Message.TestResults;
                const status: TestResults.Status = if (test_fn.func()) |_| .pass else |err| switch (err) {
                    error.SkipZigTest => .skip,
                    else => s: {
                        if (@errorReturnTrace()) |trace| std.debug.dumpErrorReturnTrace(trace);
                        break :s .fail;
                    },
                };
                testing.io_instance.deinit();
                const leak_count = testing.allocator_instance.deinit();
                try server.serveTestResults(.{ .index = index, .flags = .{
                    .status = status,
                    .fuzz = false,
                    .log_err_count = std.math.lossyCast(@FieldType(TestResults.Flags, "log_err_count"), log_err_count),
                    .leak_count = std.math.lossyCast(@FieldType(TestResults.Flags, "leak_count"), leak_count),
                } });
            },
            else => {
                std.debug.print("unsupported message: {x}\n", .{@backingInt(hdr.tag)});
                std.process.exit(1);
            },
        }
    }
}

fn mainTerminal(init: std.process.Init.Minimal) void {
    var ok: usize = 0;
    var skipped: usize = 0;
    var failed: usize = 0;
    var leaks: usize = 0;
    var logged: usize = 0;
    for (shard, 1..) |i, num| {
        const test_fn = builtin.test_functions[i];
        if (filter) |f| if (std.mem.indexOf(u8, test_fn.name, f) == null) {
            skipped += 1;
            continue;
        };
        begin(init);
        testing.log_level = .warn;
        std.debug.print("{d}/{d} {s}...", .{ num, shard.len, test_fn.name });
        if (test_fn.func()) |_| {
            ok += 1;
            std.debug.print("OK\n", .{});
        } else |err| switch (err) {
            error.SkipZigTest => {
                skipped += 1;
                std.debug.print("SKIP\n", .{});
            },
            else => {
                failed += 1;
                std.debug.print("FAIL ({t})\n", .{err});
                if (@errorReturnTrace()) |trace| std.debug.dumpErrorReturnTrace(trace);
            },
        }
        logged += log_err_count;
        testing.io_instance.deinit();
        if (testing.allocator_instance.deinit() != 0) leaks += 1;
    }
    if (ok == shard.len) {
        std.debug.print("All {d} tests passed.\n", .{ok});
    } else {
        std.debug.print("{d} passed; {d} skipped; {d} failed.\n", .{ ok, skipped, failed });
    }
    if (logged != 0) std.debug.print("{d} errors were logged.\n", .{logged});
    if (leaks != 0) std.debug.print("{d} tests leaked memory.\n", .{leaks});
    if (leaks != 0 or logged != 0 or failed != 0) std.process.exit(1);
}

pub fn log(
    comptime level: std.log.Level,
    comptime scope: @EnumLiteral(),
    comptime format: []const u8,
    args: anytype,
) void {
    if (@backingInt(level) <= @backingInt(std.log.Level.err)) log_err_count +|= 1;
    if (@backingInt(level) <= @backingInt(testing.log_level)) {
        std.debug.print("[" ++ @tagName(scope) ++ "] (" ++ @tagName(level) ++ "): " ++ format ++ "\n", args);
    }
}
