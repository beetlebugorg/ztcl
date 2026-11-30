//! `ztcl top [--json] PID|ADDRESS`: one view of a program that runs with
//! `--observe` (docs/observe.md).
//!
//! The command finds the address of the service: the default address of
//! the process PID (`observe.defaultAddress`), or the path of a socket
//! or the name of a pipe. It reads the token from the file next to the
//! address, sends it, reads the `hello` of the service, and asks for a
//! `snapshot`. `--json` prints the line of the snapshot as the service
//! sends it. With no flag, the command prints a table: one row for each
//! interpreter and thread, with its state, compute units each second,
//! total units, memory against its limit, and its innermost proc, then
//! one line for each WebAssembly instance of the interpreter.
//!
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const observe = @import("../observe.zig");
const localsock = @import("../localsock.zig");

pub const usage =
    \\usage: ztcl top [--once | --json] [--ascii] PID|ADDRESS
    \\The threads of a program that runs with --observe: their state, compute
    \\units, memory, procs, and WebAssembly instances. On a terminal, a panel
    \\with keys (? lists them); else one table. PID is the process of the
    \\program; ADDRESS is the address that --observe=ADDRESS named.
    \\  --once    print one table and end
    \\  --json    print the snapshot of the service as JSON
    \\  --ascii   draw the panel with ASCII characters only
    \\
;

pub const Options = struct {
    json: bool = false,
    once: bool = false,
    ascii: bool = false,
    target: []const u8 = "",
    /// `--shots DIR`: the pictures of docs/observe.md, with no program.
    shots: ?[]const u8 = null,
};

/// Reads the words after `top`.
pub fn parse(words: []const []const u8) error{Usage}!Options {
    var o: Options = .{};
    var i: usize = 0;
    while (i < words.len) : (i += 1) {
        const w = words[i];
        if (std.mem.eql(u8, w, "--json")) {
            o.json = true;
        } else if (std.mem.eql(u8, w, "--once")) {
            o.once = true;
        } else if (std.mem.eql(u8, w, "--ascii")) {
            o.ascii = true;
        } else if (std.mem.eql(u8, w, "--shots") and i + 1 < words.len) {
            i += 1;
            o.shots = words[i];
        } else if (std.mem.startsWith(u8, w, "-") or o.target.len > 0) {
            return error.Usage;
        } else o.target = w;
    }
    if (o.target.len == 0 and o.shots == null) return error.Usage;
    return o;
}

pub const Error = error{ NoService, BadToken, Protocol, OutOfMemory } || std.Io.Writer.Error;

/// The address of `target`: a PID gives the default address of the
/// process.
pub fn address(a: std.mem.Allocator, target: []const u8, env: *const fn ([]const u8) ?[]const u8) std.mem.Allocator.Error![]const u8 {
    const pid = std.fmt.parseInt(u32, target, 10) catch return target;
    return observe.defaultAddress(a, pid, env);
}

/// Connects, sends the token, and gives the line of the snapshot.
pub fn snapshot(a: std.mem.Allocator, addr: []const u8, env: *const fn ([]const u8) ?[]const u8) Error![]u8 {
    var tbuf: [128]u8 = undefined;
    const token = localsock.readSecret(try observe.tokenPath(a, addr, env), &tbuf) catch return error.NoService;
    var c = localsock.connect(addr) catch return error.NoService;
    defer c.close();
    const first = std.fmt.allocPrint(a, "{{\"token\":\"{s}\"}}\n{{\"id\":1,\"op\":\"snapshot\"}}\n", .{std.mem.trim(u8, token, " \r\n")}) catch return error.OutOfMemory;
    localsock.writeAll(&c, first) catch return error.NoService;
    var buf: std.ArrayList(u8) = .empty;
    var lines: usize = 0;
    var start: usize = 0;
    while (true) {
        if (!c.wait(5000)) return error.Protocol;
        try buf.ensureUnusedCapacity(a, 16 << 10);
        const n = c.read(buf.unusedCapacitySlice()) catch return error.Protocol;
        if (n == 0) return if (lines == 0) error.BadToken else error.Protocol;
        buf.items.len += n;
        while (std.mem.indexOfScalarPos(u8, buf.items, start, '\n')) |end| {
            const line = buf.items[start..end];
            start = end + 1;
            lines += 1;
            if (lines == 1) {
                if (!std.mem.startsWith(u8, line, "{\"hello\":")) return error.Protocol;
                continue;
            }
            return a.dupe(u8, line);
        }
    }
}

fn units(w: *std.Io.Writer, n: i64) std.Io.Writer.Error!void {
    const f: f64 = @floatFromInt(n);
    if (n >= 1_000_000_000) return w.print("{d:.1}G", .{f / 1e9});
    if (n >= 1_000_000) return w.print("{d:.1}M", .{f / 1e6});
    if (n >= 10_000) return w.print("{d}K", .{@divTrunc(n, 1000)});
    return w.print("{d}", .{n});
}

fn mib(w: *std.Io.Writer, n: i64) std.Io.Writer.Error!void {
    const f: f64 = @floatFromInt(n);
    return w.print("{d:.1}", .{f / (1 << 20)});
}

/// Writes the table of the snapshot `line`.
pub fn table(a: std.mem.Allocator, w: *std.Io.Writer, line: []const u8) Error!void {
    const v = std.json.parseFromSliceLeaky(std.json.Value, a, line, .{}) catch return error.Protocol;
    const snap = (if (v == .object) v.object.get("snapshot") else null) orelse return error.Protocol;
    const o = snap.object;
    try w.print("{s}  pid {d}  protocol {d}\n", .{ o.get("program").?.string, o.get("pid").?.integer, o.get("protocol").?.integer });
    try w.writeAll(" ID  NAME            KIND    STATE  CU/S      UNITS     MEM/LIMIT MiB  PROC\n");
    for (o.get("nodes").?.array.items) |node| {
        const n = node.object;
        var cell: [32]u8 = undefined;
        var cw: std.Io.Writer = .fixed(&cell);
        try w.print("{d: >3}  {s: <15} {s: <7} {s: <6} ", .{ @as(u64, @intCast(n.get("id").?.integer)), n.get("name").?.string, n.get("kind").?.string, n.get("state").?.string });
        try units(&cw, n.get("units_s").?.integer);
        try w.print("{s: <9} ", .{cw.buffered()});
        cw = .fixed(&cell);
        try units(&cw, n.get("units").?.integer);
        try w.print("{s: <9} ", .{cw.buffered()});
        cw = .fixed(&cell);
        try mib(&cw, n.get("mem").?.integer);
        switch (n.get("mem_limit").?) {
            .integer => |l| {
                try cw.writeByte('/');
                try mib(&cw, l);
            },
            else => try cw.writeAll("/none"),
        }
        // The innermost proc and its line, from the last sample.
        const proc: []const u8 = if (n.get("proc")) |p| (if (p == .string) p.string else "") else "";
        const at = n.get("line").?.integer;
        if (proc.len > 0) {
            try w.print("{s: <14} {s}", .{ cw.buffered(), proc[0..@min(proc.len, 32)] });
            // Line 0: no line is known, as in code of the JIT.
            if (at > 0) try w.print(":{d}", .{at});
        } else try w.writeAll(std.mem.trimEnd(u8, cw.buffered(), " "));
        try w.writeByte('\n');
        // One line for each WebAssembly instance of the interpreter.
        if (n.get("wasm")) |list| if (list == .array) for (list.array.items) |x| {
            const i = x.object;
            try w.print("     {s} {s}  pages {d}  calls {d}  to Tcl {d}  traps {d}  {s}\n", .{
                i.get("name").?.string,
                i.get("module").?.string,
                i.get("pages").?.integer,
                i.get("calls").?.integer,
                i.get("host_calls").?.integer,
                i.get("traps").?.integer,
                i.get("engine").?.string,
            });
        };
    }
}

test "top: the words and the table" {
    try std.testing.expectError(error.Usage, parse(&.{}));
    try std.testing.expectError(error.Usage, parse(&.{ "1", "2" }));
    try std.testing.expectError(error.Usage, parse(&.{"--watch"}));
    const o = try parse(&.{ "--json", "4821" });
    try std.testing.expect(o.json);
    try std.testing.expectEqualStrings("4821", o.target);

    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var out: std.Io.Writer.Allocating = .init(arena.allocator());
    try table(arena.allocator(), &out.writer,
        \\{"id":1,"snapshot":{"protocol":1,"program":"app.tcl","pid":4821,"t":10,"hz":10,"nodes":[{"id":1,"kind":"interp","name":"main","parent":0,"state":"busy","units":1500000,"units_s":12000,"mem":41943040,"mem_peak":41943040,"mem_limit":268435456,"caps":[],"proc":"","line":0,"depth":0,"stack":[],"wasm":[{"name":"wasm0","module":"wasmmod0","pages":1,"max_pages":65536,"calls":2,"host_calls":2,"traps":0,"engine":"jit"}]},{"id":2,"kind":"thread","name":"tid0x2","parent":0,"state":"idle","units":40,"units_s":0,"mem":1048576,"mem_peak":1048576,"mem_limit":null,"caps":[],"proc":"::net::poll","line":14,"depth":2,"stack":["::net::poll","::app::fetchAll"],"wasm":[]}]}}
    );
    try std.testing.expectEqualStrings(
        \\app.tcl  pid 4821  protocol 1
        \\ ID  NAME            KIND    STATE  CU/S      UNITS     MEM/LIMIT MiB  PROC
        \\  1  main            interp  busy   12K       1.5M      40.0/256.0
        \\     wasm0 wasmmod0  pages 1  calls 2  to Tcl 2  traps 0  jit
        \\  2  tid0x2          thread  idle   0         40        1.0/none       ::net::poll:14
        \\
    , out.written());
}
