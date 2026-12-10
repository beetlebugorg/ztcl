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
//! The text of the service goes to a terminal, so each string of a reply
//! goes through `clean` in the table: no C0 control, no DEL, no C1
//! control, and `?` for a byte that is not UTF-8. `--json` prints the
//! line through `safeJson`, which writes DEL and C1 as `\u` escapes. A
//! field of the reply that is missing or of another type is
//! error.Protocol.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const observe = @import("../observe.zig");
const localsock = @import("../localsock.zig");

pub const usage =
    \\usage: ztcl top ?--once | --json? ?--ascii? PID|ADDRESS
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

pub const Error = observe.ClientError || std.Io.Writer.Error;

/// The address of `target`: a PID gives the default address of the
/// process.
pub fn address(a: std.mem.Allocator, target: []const u8, env: *const fn ([]const u8) ?[]const u8) std.mem.Allocator.Error![]const u8 {
    const pid = std.fmt.parseInt(u32, target, 10) catch return target;
    return observe.defaultAddress(a, pid, env);
}

/// Connects, sends the token, and gives the line of the snapshot.
pub fn snapshot(a: std.mem.Allocator, addr: []const u8, env: *const fn ([]const u8) ?[]const u8) Error![]u8 {
    return observe.snapshotOf(a, addr, env);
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

/// Writes `text` with no C0 control, DEL, or C1 control, and `?` for
/// each byte that is not part of UTF-8: a name of a script can hold the
/// codes of a terminal.
pub fn clean(w: *std.Io.Writer, text: []const u8) std.Io.Writer.Error!void {
    var i: usize = 0;
    while (i < text.len) {
        const len = std.unicode.utf8ByteSequenceLength(text[i]) catch {
            try w.writeByte('?');
            i += 1;
            continue;
        };
        if (i + len > text.len) {
            try w.writeByte('?');
            i += 1;
            continue;
        }
        const c = std.unicode.utf8Decode(text[i..][0..len]) catch {
            try w.writeByte('?');
            i += 1;
            continue;
        };
        if (!control(c)) try w.writeAll(text[i..][0..len]);
        i += len;
    }
}

fn control(c: u21) bool {
    return c < 0x20 or (c >= 0x7f and c <= 0x9f);
}

/// `clean` of `text` in `buf`, cut at the end of `buf`.
fn cleaned(buf: []u8, text: []const u8) []const u8 {
    var w: std.Io.Writer = .fixed(buf);
    clean(&w, text) catch {};
    return w.buffered();
}

/// The line of the snapshot for `--json`: valid JSON, with DEL and each
/// C1 control as a `\u` escape and a tab or a carriage return between
/// the tokens as a space. JSON has no other control byte outside an
/// escape.
pub fn safeJson(a: std.mem.Allocator, line: []const u8) Error![]u8 {
    if (!std.unicode.utf8ValidateSlice(line)) return error.Protocol;
    _ = std.json.parseFromSliceLeaky(std.json.Value, a, line, .{}) catch return error.Protocol;
    var out: std.Io.Writer.Allocating = .init(a);
    var it = (std.unicode.Utf8View.init(line) catch return error.Protocol).iterator();
    while (it.nextCodepointSlice()) |cs| {
        const c = std.unicode.utf8Decode(cs) catch return error.Protocol;
        if (c == '\t' or c == '\r') {
            try out.writer.writeByte(' ');
        } else if (c < 0x20) {
            return error.Protocol;
        } else if (control(c)) {
            try out.writer.print("\\u{x:0>4}", .{c});
        } else try out.writer.writeAll(cs);
    }
    return out.written();
}

fn field(o: std.json.ObjectMap, key: []const u8) Error!std.json.Value {
    return o.get(key) orelse error.Protocol;
}

fn str(o: std.json.ObjectMap, key: []const u8) Error![]const u8 {
    const v = try field(o, key);
    return if (v == .string) v.string else error.Protocol;
}

fn int(o: std.json.ObjectMap, key: []const u8) Error!i64 {
    const v = try field(o, key);
    return if (v == .integer) v.integer else error.Protocol;
}

fn object(v: std.json.Value) Error!std.json.ObjectMap {
    return if (v == .object) v.object else error.Protocol;
}

fn array(o: std.json.ObjectMap, key: []const u8) Error![]std.json.Value {
    const v = try field(o, key);
    return if (v == .array) v.array.items else error.Protocol;
}

/// Writes the table of the snapshot `line`.
pub fn table(a: std.mem.Allocator, w: *std.Io.Writer, line: []const u8) Error!void {
    const v = std.json.parseFromSliceLeaky(std.json.Value, a, line, .{}) catch return error.Protocol;
    const o = try object(try field(try object(v), "snapshot"));
    var b1: [256]u8 = undefined;
    var b2: [64]u8 = undefined;
    var b3: [64]u8 = undefined;
    var b4: [64]u8 = undefined;
    try w.print("{s}  pid {d}  protocol {d}\n", .{ cleaned(&b1, try str(o, "program")), try int(o, "pid"), try int(o, "protocol") });
    try w.writeAll(" ID  NAME            KIND    STATE  CU/S      UNITS     MEM/LIMIT MiB  PROC\n");
    for (try array(o, "nodes")) |node| {
        const n = try object(node);
        var cell: [32]u8 = undefined;
        var cw: std.Io.Writer = .fixed(&cell);
        const id = std.math.cast(u64, try int(n, "id")) orelse return error.Protocol;
        try w.print("{d: >3}  {s: <15} {s: <7} {s: <6} ", .{ id, cleaned(&b1, try str(n, "name")), cleaned(&b2, try str(n, "kind")), cleaned(&b3, try str(n, "state")) });
        try units(&cw, try int(n, "units_s"));
        try w.print("{s: <9} ", .{cw.buffered()});
        cw = .fixed(&cell);
        try units(&cw, try int(n, "units"));
        try w.print("{s: <9} ", .{cw.buffered()});
        cw = .fixed(&cell);
        try mib(&cw, try int(n, "mem"));
        switch (try field(n, "mem_limit")) {
            .integer => |l| {
                try cw.writeByte('/');
                try mib(&cw, l);
            },
            .null => try cw.writeAll("/none"),
            else => return error.Protocol,
        }
        // The innermost proc and its line, from the last sample.
        const proc = cleaned(&b4, if (n.get("proc")) |p| (if (p == .string) p.string else "") else "");
        const at = try int(n, "line");
        if (proc.len > 0) {
            try w.print("{s: <14} {s}", .{ cw.buffered(), proc[0..@min(proc.len, 32)] });
            // Line 0: no line is known, as in code of the JIT.
            if (at > 0) try w.print(":{d}", .{at});
        } else try w.writeAll(std.mem.trimEnd(u8, cw.buffered(), " "));
        try w.writeByte('\n');
        // One line for each WebAssembly instance of the interpreter.
        if (n.get("wasm")) |list| if (list == .array) for (list.array.items) |x| {
            const i = try object(x);
            try w.print("     {s} {s}  pages {d}  calls {d}  to Tcl {d}  traps {d}  {s}\n", .{
                cleaned(&b1, try str(i, "name")),
                cleaned(&b2, try str(i, "module")),
                try int(i, "pages"),
                try int(i, "calls"),
                try int(i, "host_calls"),
                try int(i, "traps"),
                cleaned(&b3, try str(i, "engine")),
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

test "top: the text of the service has no control codes" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var out: std.Io.Writer.Allocating = .init(a);
    // Names with ESC, BEL, DEL, and the C1 code CSI (U+009B): the JSON
    // escapes give the first three.
    try table(
        a,
        &out.writer,
        "{\"snapshot\":{\"protocol\":1,\"program\":\"a\\u001b[2Jb\",\"pid\":1,\"nodes\":[{\"id\":1,\"kind\":\"interp\",\"name\":\"x\\u0007\\u007f\xc2\x9byz\",\"state\":\"busy\",\"units\":1,\"units_s\":1,\"mem\":0,\"mem_limit\":null,\"proc\":\"\\u001b]0;t\\u0007p\",\"line\":0,\"wasm\":[]}]}}",
    );
    const got = out.written();
    for (got) |c| try std.testing.expect(c == '\n' or (c >= 0x20 and c != 0x7f));
    try std.testing.expect(std.mem.indexOf(u8, got, "\xc2\x9b") == null);
    try std.testing.expect(std.mem.indexOf(u8, got, "a[2Jb  pid 1") != null);
    try std.testing.expect(std.mem.indexOf(u8, got, "xyz") != null);
    try std.testing.expect(std.mem.indexOf(u8, got, "]0;tp") != null);
    // A byte that is not UTF-8, a cut sequence, and an overlong form.
    var buf: [32]u8 = undefined;
    try std.testing.expectEqualStrings("a?b??", cleaned(&buf, "a\xffb\xe2\x82"));
    try std.testing.expectEqualStrings("??x", cleaned(&buf, "\xc0\x80x"));
    // A raw byte 0x9B, the 8-bit CSI, is no UTF-8.
    try std.testing.expectEqualStrings("\xe2\x82\xac ok?", cleaned(&buf, "\xe2\x82\xac\x1b ok\x9b"));
}

test "top: a reply with a field missing or of another type is a protocol error" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var out: std.Io.Writer.Allocating = .init(a);
    const node = "{\"id\":1,\"kind\":\"k\",\"name\":\"n\",\"state\":\"s\",\"units\":1,\"units_s\":1,\"mem\":0,\"mem_limit\":null,\"line\":0}";
    const bad = [_][]const u8{
        "[]",
        "{}",
        "{\"snapshot\":3}",
        "{\"snapshot\":{\"program\":\"p\",\"pid\":1,\"protocol\":1}}",
        "{\"snapshot\":{\"program\":1,\"pid\":1,\"protocol\":1,\"nodes\":[]}}",
        "{\"snapshot\":{\"program\":\"p\",\"pid\":\"1\",\"protocol\":1,\"nodes\":[]}}",
        "{\"snapshot\":{\"program\":\"p\",\"pid\":1,\"protocol\":1,\"nodes\":{}}}",
        "{\"snapshot\":{\"program\":\"p\",\"pid\":1,\"protocol\":1,\"nodes\":[7]}}",
        "{\"snapshot\":{\"program\":\"p\",\"pid\":1,\"protocol\":1,\"nodes\":[{\"id\":-1,\"kind\":\"k\",\"name\":\"n\",\"state\":\"s\",\"units\":1,\"units_s\":1,\"mem\":0,\"mem_limit\":null,\"line\":0}]}}",
        "{\"snapshot\":{\"program\":\"p\",\"pid\":1,\"protocol\":1,\"nodes\":[{\"id\":1,\"kind\":\"k\",\"state\":\"s\",\"units\":1,\"units_s\":1,\"mem\":0,\"mem_limit\":null,\"line\":0}]}}",
        "{\"snapshot\":{\"program\":\"p\",\"pid\":1,\"protocol\":1,\"nodes\":[{\"id\":1,\"kind\":\"k\",\"name\":\"n\",\"state\":\"s\",\"units\":1,\"units_s\":1,\"mem\":0,\"mem_limit\":\"x\",\"line\":0}]}}",
        "{\"snapshot\":{\"program\":\"p\",\"pid\":1,\"protocol\":1,\"nodes\":[{\"id\":1,\"kind\":\"k\",\"name\":\"n\",\"state\":\"s\",\"units\":1,\"units_s\":1,\"mem\":0,\"mem_limit\":null,\"line\":0,\"wasm\":[{\"name\":\"w\"}]}]}}",
        "not json",
    };
    for (bad) |line| try std.testing.expectError(error.Protocol, table(a, &out.writer, line));
    const good = try std.fmt.allocPrint(a, "{{\"snapshot\":{{\"program\":\"p\",\"pid\":1,\"protocol\":1,\"nodes\":[{s}]}}}}", .{node});
    try table(a, &out.writer, good);
}

test "top: the JSON of --json has no control codes" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("{\"a\":\"x\\u001by\\u007f\\u009bz\"}", try safeJson(a, "{\"a\":\"x\\u001by\x7f\xc2\x9bz\"}"));
    try std.testing.expectEqualStrings("{\"a\": 1}", try safeJson(a, "{\"a\":\t1}"));
    try std.testing.expectError(error.Protocol, safeJson(a, "{\"a\":\"\x1b\"}"));
    try std.testing.expectError(error.Protocol, safeJson(a, "{\"a\":\"\xff\"}"));
    try std.testing.expectError(error.Protocol, safeJson(a, "{\"a\":"));
}
