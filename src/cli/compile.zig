//! `ztcl compile --wasm`: the file side of the compiler of procs to
//! WebAssembly (`src/wasm_aot/aot.zig`).
//!
//!     ztcl compile --wasm [--no-inline] [--runtime FILE] [--record FILE]... -o OUT [SCRIPT]...
//!
//! The runtime is `ztcl-aot.wasm` from `zig build wasm-aot`. The default
//! is `../lib/ztcl-aot.wasm` next to the folder of the `ztcl` program, or
//! `ztcl-aot.wasm` in that folder. Each
//! script adds the procs that `scan` finds in it. Each `--record` file
//! adds the procs of a run in the record mode of the runtime.
//! `--no-inline` gives each instruction a helper call, with no inline
//! path.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl");
const Io = std.Io;

pub const usage = "usage: ztcl compile --wasm ?--no-inline? ?--runtime FILE? ?--record FILE ...? -o OUT ?SCRIPT ...?\n";

pub fn run(init: std.process.Init, args: []const []const u8) !u8 {
    const arena = init.arena.allocator();
    const io = init.io;
    var err_buf: [4096]u8 = undefined;
    var err_w: Io.File.Writer = .initStreaming(tcl.sys.stdFile(.stderr()), io, &err_buf);
    const err = &err_w.interface;
    defer err.flush() catch {};

    var wasm_on = false;
    var inline_paths = true;
    var runtime: ?[]const u8 = null;
    var out_path: ?[]const u8 = null;
    var scripts: std.ArrayList([]const u8) = .empty;
    var records: std.ArrayList([]const u8) = .empty;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        const has_value = i + 1 < args.len;
        if (std.mem.eql(u8, arg, "--wasm")) {
            wasm_on = true;
        } else if (std.mem.eql(u8, arg, "--no-inline")) {
            inline_paths = false;
        } else if (std.mem.eql(u8, arg, "--runtime") and has_value) {
            i += 1;
            runtime = args[i];
        } else if (std.mem.eql(u8, arg, "--record") and has_value) {
            i += 1;
            try records.append(arena, args[i]);
        } else if (std.mem.eql(u8, arg, "-o") and has_value) {
            i += 1;
            out_path = args[i];
        } else if (arg.len > 0 and arg[0] == '-') {
            try err.writeAll(usage);
            return 2;
        } else try scripts.append(arena, arg);
    }
    if (!wasm_on or out_path == null) {
        try err.writeAll(usage);
        return 2;
    }
    // With no --runtime, the runtime is in ../lib of the folder of the
    // runner (a build tree and a package), or next to the `ztcl` program (a
    // release archive).
    const rt_bytes = if (runtime) |rt_path|
        Io.Dir.cwd().readFileAlloc(io, rt_path, arena, .limited(64 << 20)) catch |e| {
            try err.print("{s}: {s}\n", .{ rt_path, @errorName(e) });
            return 2;
        }
    else blk: {
        const dir = try std.process.executableDirPathAlloc(io, arena);
        const in_lib = try std.fs.path.join(arena, &.{ dir, "..", "lib", "ztcl-aot.wasm" });
        const beside = try std.fs.path.join(arena, &.{ dir, "ztcl-aot.wasm" });
        if (Io.Dir.cwd().readFileAlloc(io, in_lib, arena, .limited(64 << 20))) |bytes| break :blk bytes else |_| {}
        break :blk Io.Dir.cwd().readFileAlloc(io, beside, arena, .limited(64 << 20)) catch |e| {
            try err.print("{s}: {s}. The runtime ztcl-aot.wasm comes with a release, and zig build wasm-aot makes it. Give its path with --runtime.\n", .{ in_lib, @errorName(e) });
            return 2;
        };
    };

    var it: tcl.Interp = undefined;
    try it.init(init.gpa);
    defer it.deinit();
    // The sources point into the arena, and the bytecode is copied, so
    // the scratch interpreter needs no collection.
    it.gc_on = false;
    var sources: std.ArrayList(tcl.wasm_aot.Source) = .empty;
    for (scripts.items) |path| {
        const text = Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(64 << 20)) catch |e| {
            try err.print("{s}: {s}\n", .{ path, @errorName(e) });
            return 2;
        };
        try tcl.wasm_aot.scan(arena, &it, text, &sources, 0);
    }
    for (records.items) |path| {
        const bytes = Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(256 << 20)) catch |e| {
            try err.print("{s}: {s}\n", .{ path, @errorName(e) });
            return 2;
        };
        tcl.wasm_aot.readRecord(arena, bytes, &sources) catch |e| {
            try err.print("{s}: {s}\n", .{ path, @errorName(e) });
            return 2;
        };
    }
    const res = tcl.wasm_aot.compile(init.gpa, &it, rt_bytes, sources.items, .{ .inline_paths = inline_paths }) catch |e| {
        try err.print("compile: {s}\n", .{@errorName(e)});
        return 1;
    };
    defer init.gpa.free(res.bytes);
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = out_path.?, .data = res.bytes });
    try err.print("{s}: {d} procs compiled to {d} functions, {d} skipped\n", .{ out_path.?, res.compiled, res.functions, res.skipped });
    return 0;
}
