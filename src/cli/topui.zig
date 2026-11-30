//! The interactive panel of `ztcl top`, on the TUI kit of `src/tui/`.
//!
//! The model holds the last state of each node of the observe service
//! (`observe.zig`) with the last 60 values of its compute units each
//! second, in fixed buffers, so an update allocates nothing that stays.
//! `apply` reads one JSON line of the service: `hello`, a `snapshot`, or
//! an update of the topic `threads`. The panel keeps two models: `live`
//! takes each update, and `shown` is the one that the screen draws. Pause
//! stops the copy from `live` to `shown`, so the view stays still while
//! the collection goes on, and the end of the pause shows the newest
//! state.
//!
//! `draw` draws one frame of a model into a `Screen`, with no I/O: the
//! overview, the detail of a node, the memory, the WebAssembly
//! instances, and the help, and the states of the connection, the pause,
//! the filter, and an empty result. The tests and `--shots` draw a fixed
//! model with it, so each picture of docs/observe.md comes from the same
//! code as the panel.
//!
//! `run` opens the terminal in raw mode on the alternate screen, reads
//! the socket and the keys with short waits, and flushes the screen after
//! each change: only the cells that changed go out.
//!
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const tui = @import("../tui/screen.zig");
const widgets = @import("../tui/widgets.zig");
const keys = @import("../shell/keys.zig");
const localsock = @import("../localsock.zig");
const observe = @import("../observe.zig");
const Screen = tui.Screen;
const Style = tui.Style;

const hist_len = 60;

fn Text(comptime n: usize) type {
    return struct {
        buf: [n]u8 = undefined,
        len: u16 = 0,

        const Self = @This();

        fn set(t: *Self, v: []const u8) void {
            var k = @min(v.len, n);
            // Cut on a boundary of a character.
            while (k > 0 and k < v.len and v[k] & 0xc0 == 0x80) k -= 1;
            @memcpy(t.buf[0..k], v[0..k]);
            t.len = @intCast(k);
        }

        pub fn get(t: *const Self) []const u8 {
            return t.buf[0..t.len];
        }
    };
}

pub const Inst = struct {
    name: Text(16) = .{},
    module: Text(16) = .{},
    pages: u64 = 0,
    calls: u64 = 0,
    host_calls: u64 = 0,
    traps: u64 = 0,
    engine: Text(8) = .{},
};

pub const Node = struct {
    id: u32 = 0,
    kind: Text(8) = .{},
    name: Text(24) = .{},
    parent: u32 = 0,
    busy: bool = false,
    units: u64 = 0,
    units_s: u64 = 0,
    mem: u64 = 0,
    peak: u64 = 0,
    limit: ?u64 = null,
    caps: Text(160) = .{},
    proc: Text(48) = .{},
    line: u32 = 0,
    depth: u32 = 0,
    stack: [8]Text(48) = @splat(.{}),
    stack_n: u8 = 0,
    wasm: [4]Inst = @splat(.{}),
    wasm_n: u8 = 0,
    hist: [hist_len]u64 = @splat(0),
    hist_n: u8 = 0,

    fn push(n: *Node, v: u64) void {
        if (n.hist_n < hist_len) {
            n.hist[n.hist_n] = v;
            n.hist_n += 1;
        } else {
            std.mem.copyForwards(u64, n.hist[0 .. hist_len - 1], n.hist[1..]);
            n.hist[hist_len - 1] = v;
        }
    }

    fn history(n: *const Node) []const u64 {
        return n.hist[0..n.hist_n];
    }
};

pub const Link = enum { connecting, live, ended, refused };

pub const Data = struct {
    program: Text(48) = .{},
    pid: u32 = 0,
    hz: u32 = 10,
    /// The ms of the service at the last update.
    t: u64 = 0,
    nodes: [64]Node = @splat(.{}),
    n: usize = 0,

    fn find(d: *Data, id: u32) ?*Node {
        for (d.nodes[0..d.n]) |*x| if (x.id == id) return x;
        return null;
    }

    fn remove(d: *Data, id: u32) void {
        for (d.nodes[0..d.n], 0..) |x, i| if (x.id == id) {
            std.mem.copyForwards(Node, d.nodes[i .. d.n - 1], d.nodes[i + 1 .. d.n]);
            d.n -= 1;
            return;
        };
    }

    /// Reads the fields of `o` into the node of its id, a new one when
    /// there is none and room.
    fn upsert(d: *Data, o: std.json.ObjectMap) void {
        const id: u32 = @intCast(int(o, "id"));
        const n = d.find(id) orelse blk: {
            if (d.n == d.nodes.len) return;
            d.nodes[d.n] = .{ .id = id };
            d.n += 1;
            break :blk &d.nodes[d.n - 1];
        };
        n.kind.set(str(o, "kind"));
        n.name.set(str(o, "name"));
        n.parent = @intCast(int(o, "parent"));
        n.busy = std.mem.eql(u8, str(o, "state"), "busy");
        n.units = @intCast(int(o, "units"));
        n.units_s = @intCast(int(o, "units_s"));
        n.mem = @intCast(int(o, "mem"));
        n.peak = @intCast(int(o, "mem_peak"));
        n.limit = if (o.get("mem_limit")) |v| (if (v == .integer) @as(u64, @intCast(v.integer)) else null) else null;
        n.caps.len = 0;
        if (o.get("caps")) |v| if (v == .array) {
            var buf: [160]u8 = undefined;
            var k: usize = 0;
            for (v.array.items, 0..) |c, i| {
                if (c != .string) continue;
                const part = std.fmt.bufPrint(buf[k..], "{s}{s}", .{ if (i > 0) "," else "", c.string }) catch break;
                k += part.len;
            }
            n.caps.set(buf[0..k]);
        };
        n.proc.set(str(o, "proc"));
        n.line = @intCast(int(o, "line"));
        n.depth = @intCast(int(o, "depth"));
        n.stack_n = 0;
        if (o.get("stack")) |v| if (v == .array) for (v.array.items) |x| {
            if (n.stack_n == n.stack.len or x != .string) break;
            n.stack[n.stack_n].set(x.string);
            n.stack_n += 1;
        };
        n.wasm_n = 0;
        if (o.get("wasm")) |v| if (v == .array) for (v.array.items) |x| {
            if (n.wasm_n == n.wasm.len or x != .object) break;
            const w = &n.wasm[n.wasm_n];
            w.name.set(str(x.object, "name"));
            w.module.set(str(x.object, "module"));
            w.pages = @intCast(int(x.object, "pages"));
            w.calls = @intCast(int(x.object, "calls"));
            w.host_calls = @intCast(int(x.object, "host_calls"));
            w.traps = @intCast(int(x.object, "traps"));
            w.engine.set(str(x.object, "engine"));
            n.wasm_n += 1;
        };
    }

    /// Reads one line of the service. A line that is no message of the
    /// service is no error: the panel shows what it has.
    pub fn apply(d: *Data, a: std.mem.Allocator, line: []const u8) bool {
        const v = std.json.parseFromSliceLeaky(std.json.Value, a, line, .{}) catch return false;
        if (v != .object) return false;
        const o = v.object;
        if (o.get("hello") != null) {
            d.program.set(str(o, "program"));
            d.pid = @intCast(int(o, "pid"));
            return true;
        }
        if (o.get("snapshot")) |sv| {
            if (sv != .object) return false;
            const so = sv.object;
            d.t = @intCast(int(so, "t"));
            d.hz = @intCast(@max(int(so, "hz"), 1));
            // Nodes that the snapshot does not have ended.
            var keep: [64]u32 = undefined;
            var k: usize = 0;
            if (so.get("nodes")) |nv| if (nv == .array) for (nv.array.items) |x| {
                if (x != .object) continue;
                d.upsert(x.object);
                if (k < keep.len) {
                    keep[k] = @intCast(int(x.object, "id"));
                    k += 1;
                }
            };
            var i: usize = 0;
            while (i < d.n) {
                if (std.mem.indexOfScalar(u32, keep[0..k], d.nodes[i].id) == null) d.remove(d.nodes[i].id) else i += 1;
            }
            return true;
        }
        if (o.get("topic")) |tv| {
            if (tv != .string or !std.mem.eql(u8, tv.string, "threads")) return false;
            d.t = @intCast(int(o, "t"));
            if (o.get("nodes")) |nv| if (nv == .array) for (nv.array.items) |x| {
                if (x == .object) d.upsert(x.object);
            };
            if (o.get("gone")) |gv| if (gv == .array) for (gv.array.items) |x| {
                if (x == .integer) d.remove(@intCast(x.integer));
            };
            for (d.nodes[0..d.n]) |*n| n.push(n.units_s);
            return true;
        }
        return false;
    }
};

fn str(o: std.json.ObjectMap, k: []const u8) []const u8 {
    const v = o.get(k) orelse return "";
    return if (v == .string) v.string else "";
}

fn int(o: std.json.ObjectMap, k: []const u8) i64 {
    const v = o.get(k) orelse return 0;
    return if (v == .integer) @max(v.integer, 0) else 0;
}

pub const View = enum { overview, detail, memory, wasm, help };

pub const Panel = struct {
    live: Data = .{},
    shown: Data = .{},
    link: Link = .connecting,
    address: Text(96) = .{},
    view: View = .overview,
    /// The view under the help.
    back: View = .overview,
    /// The row of the cursor among the rows that the filter keeps.
    sel: usize = 0,
    filter: Text(32) = .{},
    editing: bool = false,
    paused: bool = false,
    quit: bool = false,

    /// Takes one line of the service into `live`, and into `shown` when
    /// the panel is not paused.
    pub fn feed(p: *Panel, a: std.mem.Allocator, line: []const u8) void {
        if (p.live.apply(a, line)) {
            if (p.link == .connecting) p.link = .live;
            if (!p.paused) p.shown = p.live;
        }
    }

    /// The indexes of the nodes of `shown` that the filter keeps.
    fn rows(p: *const Panel, out: *[64]usize) []usize {
        var k: usize = 0;
        for (p.shown.nodes[0..p.shown.n], 0..) |*n, i| {
            if (!matches(n, p.filter.get())) continue;
            out[k] = i;
            k += 1;
        }
        return out[0..k];
    }

    fn selected(p: *const Panel) ?*const Node {
        var buf: [64]usize = undefined;
        const r = p.rows(&buf);
        if (r.len == 0) return null;
        return &p.shown.nodes[r[@min(p.sel, r.len - 1)]];
    }

    /// Handles one key.
    pub fn key(p: *Panel, k: keys.Key) void {
        if (p.editing) {
            switch (k.code) {
                .char => |c| if (c < 0x80 and p.filter.len < p.filter.buf.len) {
                    p.filter.buf[p.filter.len] = @intCast(c);
                    p.filter.len += 1;
                    p.sel = 0;
                },
                .special => |s| switch (s) {
                    .enter => p.editing = false,
                    .escape => {
                        p.editing = false;
                        p.filter.len = 0;
                    },
                    .backspace => p.filter.len -|= 1,
                    else => {},
                },
                .ctrl => |c| if (c == 'c') {
                    p.quit = true;
                },
                else => {},
            }
            return;
        }
        if (p.view == .help) {
            p.view = p.back;
            return;
        }
        switch (k.code) {
            .char => |c| switch (c) {
                'q' => p.quit = true,
                'j' => p.move(1),
                'k' => p.move(-1),
                'p', ' ' => p.togglePause(),
                '/' => {
                    p.editing = true;
                    p.view = .overview;
                },
                'm' => p.view = if (p.view == .memory) .overview else .memory,
                'w' => p.view = if (p.view == .wasm) .overview else .wasm,
                '?' => {
                    p.back = p.view;
                    p.view = .help;
                },
                else => {},
            },
            .ctrl => |c| if (c == 'c') {
                p.quit = true;
            },
            .special => |s| switch (s) {
                .up => p.move(-1),
                .down => p.move(1),
                .page_up => p.move(-10),
                .page_down => p.move(10),
                .enter, .right => if (p.view == .overview and p.selected() != null) {
                    p.view = .detail;
                },
                .escape, .left, .backspace => p.view = .overview,
                else => {},
            },
            .paste => {},
        }
    }

    fn move(p: *Panel, by: i64) void {
        var buf: [64]usize = undefined;
        const n = p.rows(&buf).len;
        if (n == 0) return;
        const v = @as(i64, @intCast(p.sel)) + by;
        p.sel = @intCast(std.math.clamp(v, 0, @as(i64, @intCast(n - 1))));
    }

    fn togglePause(p: *Panel) void {
        p.paused = !p.paused;
        if (!p.paused) p.shown = p.live;
    }
};

fn matches(n: *const Node, filter: []const u8) bool {
    if (filter.len == 0) return true;
    for ([_][]const u8{ n.name.get(), n.kind.get(), n.proc.get() }) |t| {
        if (std.ascii.findIgnoreCase(t, filter) != null) return true;
    }
    return false;
}

// ---- Drawing ----

const accent: Style = .{ .fg = 0x3d72d8 };
const ok: Style = .{ .fg = 0x2f9e5b };
const warn: Style = .{ .fg = 0xc08a1e };
const bad: Style = .{ .fg = 0xd0503e };
const dim: Style = .{ .dim = true };
const bold: Style = .{ .bold = true };
const sel_style: Style = .{ .reverse = true };

fn units(buf: []u8, n: u64) []const u8 {
    const f: f64 = @floatFromInt(n);
    return (if (n >= 1_000_000_000)
        std.fmt.bufPrint(buf, "{d:.1}G", .{f / 1e9})
    else if (n >= 1_000_000)
        std.fmt.bufPrint(buf, "{d:.1}M", .{f / 1e6})
    else if (n >= 10_000)
        std.fmt.bufPrint(buf, "{d}K", .{n / 1000})
    else
        std.fmt.bufPrint(buf, "{d}", .{n})) catch "";
}

fn mib(buf: []u8, n: u64) []const u8 {
    const f: f64 = @floatFromInt(n);
    if (n >= 100 << 20) return std.fmt.bufPrint(buf, "{d:.0}", .{f / (1 << 20)}) catch "";
    return std.fmt.bufPrint(buf, "{d:.1}", .{f / (1 << 20)}) catch "";
}

/// The cut text of `t` in `w` columns, with `…` at the end of a cut.
fn clip(buf: []u8, t: []const u8, w: usize) []const u8 {
    const n = std.unicode.utf8CountCodepoints(t) catch t.len;
    if (n <= w) return t;
    if (w == 0) return "";
    var view = std.unicode.Utf8View.initUnchecked(t);
    var it = view.iterator();
    var k: usize = 0;
    var bytes: usize = 0;
    while (k + 1 < w) : (k += 1) bytes += (it.nextCodepointSlice() orelse break).len;
    const out = std.fmt.bufPrint(buf, "{s}…", .{t[0..bytes]}) catch return t[0..bytes];
    return out;
}

/// Draws one frame of `p` into `s`.
pub fn draw(p: *const Panel, s: *Screen) void {
    s.clear(.{});
    const d = &p.shown;
    // The top line: the program and the state of the link.
    var x = s.put(1, 0, "ztcl top", bold) + 3;
    if (d.program.len > 0) {
        x += s.put(x, 0, d.program.get(), accent) + 2;
        x += s.print(x, 0, dim, "pid {d}", .{d.pid}) + 3;
    }
    switch (p.link) {
        .connecting => _ = s.put(x, 0, "… connecting", warn),
        .refused => _ = s.put(x, 0, "✕ refused", bad),
        .ended => _ = s.put(x, 0, "○ ended: the program closed the connection", bad),
        .live => if (p.paused) {
            _ = s.print(x, 0, .{ .fg = 0xc08a1e, .bold = true }, "‖ paused at {d:.1} s (live {d:.1} s)", .{ msToS(d.t), msToS(p.live.t) });
        } else {
            _ = s.print(x, 0, ok, "● live {d} Hz", .{d.hz});
        },
    }
    if (p.link == .connecting or p.link == .refused) {
        const msg = if (p.link == .connecting) "connecting to the observe service of" else "the service refused the token of";
        _ = s.put(2, 3, msg, .{});
        _ = s.put(2, 4, p.address.get(), accent);
        _ = s.put(2, 6, "Start the program with --observe, then give its pid or its address.", dim);
        keysLine(s, " q quit");
        return;
    }
    switch (p.view) {
        .overview => overview(p, s),
        .detail => detail(p, s),
        .memory => memory(p, s),
        .wasm => wasmView(p, s),
        .help => {
            var under = p.*;
            under.view = p.back;
            draw(&under, s);
            help(s);
        },
    }
}

fn msToS(ms: u64) f64 {
    return @as(f64, @floatFromInt(ms)) / 1000;
}

fn keysLine(s: *Screen, text: []const u8) void {
    const y = s.h -| 1;
    s.fill(0, y, s.w, 1, ' ', dim);
    _ = s.put(0, y, text, dim);
}

fn crumb(s: *Screen, parts: []const []const u8) void {
    var x: u16 = 1;
    for (parts, 0..) |t, i| {
        if (i > 0) x += s.put(x, 1, " › ", dim);
        x += s.put(x, 1, t, if (i + 1 == parts.len) bold else dim);
    }
}

fn overview(p: *const Panel, s: *Screen) void {
    const d = &p.shown;
    crumb(s, &.{"threads"});
    // At 100 columns and more, the kind has a column and the trend is
    // wider; at 80, the detail has the kind.
    const wide = s.w >= 100;
    const c: struct { name: u16, kind: u16, state: u16, cus: u16, trend: u16, trend_w: u16, meter: u16, mem: u16, proc: u16 } =
        if (wide) .{ .name = 6, .kind = 22, .state = 30, .cus = 38, .trend = 46, .trend_w = 24, .meter = 72, .mem = 78, .proc = 90 } else .{ .name = 6, .kind = 0, .state = 21, .cus = 29, .trend = 36, .trend_w = 14, .meter = 51, .mem = 57, .proc = 68 };
    _ = s.put(1, 2, " ID", bold);
    _ = s.put(c.name, 2, "NAME", bold);
    if (wide) _ = s.put(c.kind, 2, "KIND", bold);
    _ = s.put(c.state, 2, "STATE", bold);
    _ = s.put(c.cus, 2, "CU/S", bold);
    _ = s.put(c.trend, 2, "TREND", bold);
    _ = s.put(c.meter, 2, "MEM / LIMIT MiB", bold);
    _ = s.put(c.proc, 2, "PROC", bold);
    var buf: [64]usize = undefined;
    const r = p.rows(&buf);
    var y: u16 = 3;
    var tb: [64]u8 = undefined;
    for (r, 0..) |idx, k| {
        if (y >= s.h -| 2) break;
        const n = &d.nodes[idx];
        const is_sel = k == @min(p.sel, r.len -| 1);
        _ = s.print(1, y, dim, "{d: >3}", .{n.id});
        _ = s.put(c.name, y, clip(&tb, n.name.get(), if (wide) 15 else 14), .{});
        if (wide) _ = s.put(c.kind, y, n.kind.get(), dim);
        _ = s.put(c.state, y, if (n.busy) "● busy" else "○ idle", if (n.busy) ok else dim);
        _ = s.put(c.cus, y, units(&tb, n.units_s), .{});
        widgets.sparkline(s, c.trend, y, c.trend_w, n.history(), accent);
        const frac: f64 = if (n.limit) |l| @as(f64, @floatFromInt(n.mem)) / @as(f64, @floatFromInt(@max(l, 1))) else 0;
        widgets.meter(s, c.meter, y, 5, frac, if (frac > 0.8) bad else if (frac > 0.5) warn else ok);
        var mb: [16]u8 = undefined;
        var lb: [16]u8 = undefined;
        _ = s.print(c.mem, y, .{}, "{s}/{s}", .{ mib(&mb, n.mem), if (n.limit) |l| mib(&lb, l) else "none" });
        if (n.proc.len > 0 and s.w > c.proc + 1) _ = s.put(c.proc, y, clip(&tb, n.proc.get(), s.w - c.proc - 1), .{});
        if (is_sel) s.restyle(0, y, s.w, sel_style);
        y += 1;
        // The instances of WebAssembly of the node, under its row.
        for (n.wasm[0..n.wasm_n]) |*w| {
            if (y >= s.h -| 2) break;
            _ = s.print(6, y, dim, "└ {s} {s}  calls {d}  to Tcl {d}  traps {d}  {s}", .{ w.name.get(), w.module.get(), w.calls, w.host_calls, w.traps, w.engine.get() });
            y += 1;
        }
    }
    if (r.len == 0) {
        if (p.filter.len > 0) {
            _ = s.print(2, 4, .{}, "No interpreter matches “{s}”.", .{p.filter.get()});
            _ = s.put(2, 5, "Press / and esc to clear the filter.", dim);
        } else _ = s.put(2, 4, "The program has no interpreter yet.", dim);
    }
    if (p.editing) {
        const yb = s.h -| 1;
        s.fill(0, yb, s.w, 1, ' ', .{});
        const n = s.put(0, yb, " / ", bold);
        const m = s.put(n, yb, p.filter.get(), .{});
        _ = s.put(n + m, yb, "▏", accent);
        _ = s.put(n + m + 3, yb, "enter keep  esc clear", dim);
    } else if (p.filter.len > 0) {
        var kb: [128]u8 = undefined;
        keysLine(s, std.fmt.bufPrint(&kb, " filter “{s}”   ↑↓ move  enter detail  / edit  p pause  ? help  q quit", .{p.filter.get()}) catch "");
    } else keysLine(s, " ↑↓ move  enter detail  m memory  w wasm  / filter  p pause  ? help  q quit");
}

fn detail(p: *const Panel, s: *Screen) void {
    const n = p.selected() orelse return overview(p, s);
    crumb(s, &.{ "threads", n.name.get() });
    var tb: [64]u8 = undefined;
    var x = s.put(1, 3, n.name.get(), bold) + 3;
    x += s.put(x, 3, n.kind.get(), dim) + 2;
    x += s.put(x, 3, if (n.busy) "● busy" else "○ idle", if (n.busy) ok else dim) + 3;
    _ = s.print(x, 3, dim, "caps {s}", .{if (n.caps.len > 0) n.caps.get() else "none"});
    _ = s.put(1, 5, "COMPUTE", bold);
    _ = s.print(10, 5, .{}, "{s} cu/s", .{units(&tb, n.units_s)});
    var tb2: [32]u8 = undefined;
    _ = s.print(26, 5, dim, "total {s} units", .{units(&tb2, n.units)});
    widgets.sparkline(s, 10, 6, @min(60, s.w -| 12), n.history(), accent);
    _ = s.put(1, 8, "MEMORY", bold);
    var mb: [16]u8 = undefined;
    var lb: [16]u8 = undefined;
    var pb: [16]u8 = undefined;
    _ = s.print(10, 8, .{}, "{s} / {s} MiB", .{ mib(&mb, n.mem), if (n.limit) |l| mib(&lb, l) else "none" });
    _ = s.print(30, 8, dim, "peak {s} MiB", .{mib(&pb, n.peak)});
    const frac: f64 = if (n.limit) |l| @as(f64, @floatFromInt(n.mem)) / @as(f64, @floatFromInt(@max(l, 1))) else 0;
    widgets.meter(s, 10, 9, 30, frac, if (frac > 0.8) bad else if (frac > 0.5) warn else ok);
    _ = s.print(1, 11, bold, "STACK", .{});
    _ = s.print(10, 11, dim, "depth {d}", .{n.depth});
    var y: u16 = 12;
    if (n.stack_n == 0) {
        _ = s.put(3, y, "no proc: the interpreter is at the top level or idle", dim);
        y += 1;
    }
    for (n.stack[0..n.stack_n], 0..) |*f, i| {
        if (y >= s.h -| 6) break;
        const w = s.put(3, y, f.get(), if (i == 0) Style{ .bold = true } else Style{});
        if (i == 0 and n.line > 0) _ = s.print(4 + w, y, dim, "line {d}", .{n.line});
        if (i == 0) _ = s.put(4 + w + (if (n.line > 0) @as(u16, 10) else 0), y, "← innermost", dim);
        y += 1;
    }
    y += 1;
    if (n.wasm_n > 0 and y + 2 < s.h) {
        _ = s.put(1, y, "WEBASSEMBLY", bold);
        y += 1;
        _ = s.put(3, y, "NAME     MODULE     PAGES  CALLS   TO TCL  TRAPS  ENGINE", dim);
        y += 1;
        for (n.wasm[0..n.wasm_n]) |*w| {
            if (y >= s.h -| 1) break;
            _ = s.print(3, y, .{}, "{s: <8} {s: <10} {d: >5}  {d: >5}   {d: >6}  {d: >5}  {s}", .{ w.name.get(), w.module.get(), w.pages, w.calls, w.host_calls, w.traps, w.engine.get() });
            y += 1;
        }
    }
    keysLine(s, " esc back  ↑↓ next thread  p pause  ? help  q quit");
}

fn memory(p: *const Panel, s: *Screen) void {
    const d = &p.shown;
    crumb(s, &.{ "threads", "memory" });
    _ = s.put(1, 2, " NAME            USED MiB  PEAK MiB  LIMIT MiB  USE", bold);
    var buf: [64]usize = undefined;
    var y: u16 = 3;
    var tb: [64]u8 = undefined;
    for (p.rows(&buf)) |idx| {
        if (y >= s.h -| 2) break;
        const n = &d.nodes[idx];
        var a: [16]u8 = undefined;
        var b: [16]u8 = undefined;
        var c: [16]u8 = undefined;
        _ = s.put(2, y, clip(&tb, n.name.get(), 15), .{});
        _ = s.print(18, y, .{}, "{s: >8}  {s: >8}  {s: >9}", .{ mib(&a, n.mem), mib(&b, n.peak), if (n.limit) |l| mib(&c, l) else "none" });
        const frac: f64 = if (n.limit) |l| @as(f64, @floatFromInt(n.mem)) / @as(f64, @floatFromInt(@max(l, 1))) else 0;
        widgets.meter(s, 50, y, 16, frac, if (frac > 0.8) bad else if (frac > 0.5) warn else ok);
        _ = s.print(67, y, dim, "{d: >3} %", .{@as(u32, @intFromFloat(@round(frac * 100)))});
        y += 1;
    }
    keysLine(s, " esc back  m threads  p pause  ? help  q quit");
}

fn wasmView(p: *const Panel, s: *Screen) void {
    const d = &p.shown;
    crumb(s, &.{ "threads", "webassembly" });
    _ = s.put(1, 2, " INTERP          NAME     MODULE     PAGES  CALLS   TO TCL  TRAPS  ENGINE", bold);
    var y: u16 = 3;
    var any = false;
    var tb: [64]u8 = undefined;
    for (d.nodes[0..d.n]) |*n| {
        for (n.wasm[0..n.wasm_n]) |*w| {
            if (y >= s.h -| 2) break;
            any = true;
            _ = s.put(2, y, clip(&tb, n.name.get(), 15), dim);
            _ = s.print(18, y, .{}, "{s: <8} {s: <10} {d: >5}  {d: >5}   {d: >6}  {d: >5}  {s}", .{ w.name.get(), w.module.get(), w.pages, w.calls, w.host_calls, w.traps, w.engine.get() });
            if (w.traps > 0) _ = s.print(18 + 49, y, bad, "{d: >5}", .{w.traps});
            y += 1;
        }
    }
    if (!any) _ = s.put(2, 4, "No interpreter has an instance of ztcl::wasm.", dim);
    keysLine(s, " esc back  w threads  p pause  ? help  q quit");
}

fn help(s: *Screen) void {
    const lines = [_][2][]const u8{
        .{ "↑ ↓  j k", "move the cursor" },
        .{ "PgUp PgDn", "move 10 rows" },
        .{ "enter  →", "the detail of the thread" },
        .{ "esc  ←", "back to the threads" },
        .{ "m", "the memory of each interpreter" },
        .{ "w", "the WebAssembly instances" },
        .{ "/", "filter by name, kind, or proc" },
        .{ "p  space", "pause the view; the data still comes" },
        .{ "?", "this help" },
        .{ "q  ctrl-c", "quit" },
    };
    const w: u16 = 52;
    const h: u16 = lines.len + 4;
    const x = (s.w -| w) / 2;
    const y = (s.h -| h) / 2;
    widgets.box(s, x, y, w, h, "Keys", .{});
    for (lines, 0..) |l, i| {
        const yy = y + 2 + @as(u16, @intCast(i));
        _ = s.put(x + 3, yy, l[0], bold);
        _ = s.put(x + 16, yy, l[1], .{});
    }
}

// ---- The terminal ----

/// The color depth of the terminal: NO_COLOR or TERM=dumb gives mono,
/// COLORTERM truecolor or 24bit (or Windows Terminal) gives 24-bit
/// color, a TERM with 256color gives 256 colors, and each other terminal
/// gives 16.
pub fn depthOf(env: *const fn ([]const u8) ?[]const u8) tui.Depth {
    if (env("NO_COLOR")) |v| if (v.len > 0) return .mono;
    const term = env("TERM") orelse "";
    if (std.mem.eql(u8, term, "dumb")) return .mono;
    if (env("COLORTERM")) |v| if (std.mem.eql(u8, v, "truecolor") or std.mem.eql(u8, v, "24bit")) return .truecolor;
    if (env("WT_SESSION") != null) return .truecolor;
    if (std.mem.indexOf(u8, term, "256color") != null) return .c256;
    return .c16;
}

pub const Options = struct {
    depth: tui.Depth = .c16,
    ascii: bool = false,
};

/// Runs the panel on the terminal until `q`. `token` is the text of the
/// token file.
pub fn run(gpa: std.mem.Allocator, address: []const u8, token: []const u8, o: Options) !void {
    const Term = @import("../shell/term.zig").Term;
    var term = Term.init();
    if (!term.enableRaw()) return error.NoTerminal;
    @import("../shell/term.zig").watchResize();
    term.write("\x1b[?1049h\x1b[?25l");
    defer {
        term.write("\x1b[0m\x1b[?25h\x1b[?1049l");
        term.restore();
    }
    var p = try gpa.create(Panel);
    defer gpa.destroy(p);
    p.* = .{};
    p.address.set(address);
    var size = term.size();
    var s = try Screen.init(gpa, @intCast(@max(size.cols, 20)), @intCast(@max(size.rows, 5)));
    defer s.deinit();
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    var dec = keys.Decoder.init(gpa);
    defer dec.deinit();

    var conn: ?localsock.Conn = localsock.connect(address) catch null;
    defer if (conn) |*c| c.close();
    if (conn) |*c| {
        var first: [256]u8 = undefined;
        localsock.writeAll(c, std.fmt.bufPrint(&first, "{{\"token\":\"{s}\"}}\n{{\"id\":1,\"op\":\"snapshot\"}}\n{{\"id\":2,\"op\":\"subscribe\",\"topic\":\"threads\",\"hz\":10}}\n", .{token}) catch "") catch {
            p.link = .refused;
        };
    } else p.link = .refused;
    var line_buf: std.ArrayList(u8) = .empty;
    defer line_buf.deinit(gpa);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var dirty = true;
    var kb: [256]u8 = undefined;
    while (!p.quit) {
        // The lines of the service, with no wait.
        if (conn) |*c| while (c.wait(0)) {
            var rb: [16 << 10]u8 = undefined;
            const n = c.read(&rb) catch 0;
            if (n == 0) {
                p.link = if (p.link == .connecting) .refused else .ended;
                c.close();
                conn = null;
                dirty = true;
                break;
            }
            try line_buf.appendSlice(gpa, rb[0..n]);
            while (std.mem.indexOfScalar(u8, line_buf.items, '\n')) |end| {
                _ = arena.reset(.retain_capacity);
                p.feed(arena.allocator(), line_buf.items[0..end]);
                std.mem.copyForwards(u8, line_buf.items, line_buf.items[end + 1 ..]);
                line_buf.items.len -= end + 1;
                dirty = true;
            }
        };
        // The keys, with a wait of 50 ms at most.
        if (term.read(&kb, 50)) |n| {
            try dec.feed(kb[0..n]);
            while (try dec.next(true)) |k| {
                p.key(k);
                dirty = true;
            }
        }
        const now = term.size();
        if (now.cols != size.cols or now.rows != size.rows) {
            size = now;
            try s.resize(@intCast(@max(size.cols, 20)), @intCast(@max(size.rows, 5)));
            dirty = true;
        }
        if (!dirty) continue;
        draw(p, &s);
        out.clearRetainingCapacity();
        try s.flush(&out.writer, o.depth, o.ascii);
        term.write(out.written());
        dirty = false;
    }
}

// ---- The pictures of the docs ----

/// A panel with a fixed program: the model of the tests and the pictures.
pub fn fixture(p: *Panel, a: std.mem.Allocator) void {
    p.* = .{};
    p.address.set("/run/user/1000/ztcl/observe-48211.sock");
    const lines = [_][]const u8{
        "{\"hello\":1,\"level\":\"read\",\"pid\":48211,\"program\":\"app.tcl\"}",
        "{\"id\":1,\"snapshot\":{\"protocol\":1,\"program\":\"app.tcl\",\"pid\":48211,\"t\":760400,\"hz\":10,\"nodes\":[" ++
            "{\"id\":1,\"kind\":\"interp\",\"name\":\"main\",\"parent\":0,\"state\":\"busy\",\"units\":1520400,\"units_s\":12100,\"mem\":41943040,\"mem_peak\":46137344,\"mem_limit\":268435456,\"caps\":[\"channels\",\"event\",\"thread\"],\"proc\":\"::ui::tick\",\"line\":12,\"depth\":1,\"stack\":[\"::ui::tick\"],\"wasm\":[{\"name\":\"wasm0\",\"module\":\"wasmmod0\",\"pages\":17,\"max_pages\":65536,\"calls\":9120,\"host_calls\":9120,\"traps\":0,\"engine\":\"jit\"}]}," ++
            "{\"id\":2,\"kind\":\"thread\",\"name\":\"tid0x2\",\"parent\":0,\"state\":\"busy\",\"units\":88400000,\"units_s\":1200000,\"mem\":18874368,\"mem_peak\":23068672,\"mem_limit\":67108864,\"caps\":[\"channels\",\"socket\",\"event\"],\"proc\":\"::net::poll\",\"line\":14,\"depth\":2,\"stack\":[\"::net::poll\",\"::app::fetchAll\"],\"wasm\":[]}," ++
            "{\"id\":3,\"kind\":\"thread\",\"name\":\"tid0x3\",\"parent\":0,\"state\":\"idle\",\"units\":40200,\"units_s\":0,\"mem\":9437184,\"mem_peak\":9437184,\"mem_limit\":33554432,\"caps\":[],\"proc\":\"\",\"line\":0,\"depth\":0,\"stack\":[],\"wasm\":[]}," ++
            "{\"id\":4,\"kind\":\"child\",\"name\":\"interp4\",\"parent\":1,\"state\":\"busy\",\"units\":300100,\"units_s\":3000,\"mem\":56623104,\"mem_peak\":56623104,\"mem_limit\":62914560,\"caps\":[],\"proc\":\"::sandbox::run\",\"line\":3,\"depth\":1,\"stack\":[\"::sandbox::run\"],\"wasm\":[]}" ++
            "]}}",
    };
    for (lines) |l| p.feed(a, l);
    // The trend of 60 samples: a wave for the thread, a slow rise for main.
    for (p.live.nodes[0..p.live.n]) |*n| {
        n.hist_n = 0;
        for (0..hist_len) |i| {
            const fi: f64 = @floatFromInt(i);
            const v: f64 = switch (n.id) {
                1 => 9000 + 3000 * @sin(fi / 5),
                2 => 900_000 + 300_000 * @sin(fi / 3) + 4000 * fi,
                4 => if (i > 40) 3000 else 0,
                else => 0,
            };
            n.push(@intFromFloat(@max(v, 0)));
        }
    }
    p.shown = p.live;
    p.link = .live;
}

pub const Shot = struct { name: []const u8, setup: *const fn (*Panel) void };

pub const shots = [_]Shot{
    .{ .name = "overview", .setup = struct {
        fn f(_: *Panel) void {}
    }.f },
    .{ .name = "detail", .setup = struct {
        fn f(p: *Panel) void {
            p.sel = 1;
            p.view = .detail;
        }
    }.f },
    .{ .name = "detail-wasm", .setup = struct {
        fn f(p: *Panel) void {
            p.view = .detail;
        }
    }.f },
    .{ .name = "memory", .setup = struct {
        fn f(p: *Panel) void {
            p.view = .memory;
        }
    }.f },
    .{ .name = "wasm", .setup = struct {
        fn f(p: *Panel) void {
            p.view = .wasm;
        }
    }.f },
    .{ .name = "help", .setup = struct {
        fn f(p: *Panel) void {
            p.back = .overview;
            p.view = .help;
        }
    }.f },
    .{ .name = "paused", .setup = struct {
        fn f(p: *Panel) void {
            p.paused = true;
            p.live.t += 8750;
        }
    }.f },
    .{ .name = "filter", .setup = struct {
        fn f(p: *Panel) void {
            p.editing = true;
            p.filter.set("net");
        }
    }.f },
    .{ .name = "no-match", .setup = struct {
        fn f(p: *Panel) void {
            p.filter.set("gpu");
        }
    }.f },
    .{ .name = "ended", .setup = struct {
        fn f(p: *Panel) void {
            p.link = .ended;
        }
    }.f },
    .{ .name = "connecting", .setup = struct {
        fn f(p: *Panel) void {
            p.link = .connecting;
        }
    }.f },
};

/// Writes NAME.txt, NAME-light.svg, and NAME-dark.svg of each shot at
/// 80x24 into `dir`, and the overview in the ASCII mode and at 120x30.
pub fn writeShots(gpa: std.mem.Allocator, io: std.Io, dir: std.Io.Dir) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try a.create(Panel);
    const Variant = struct { suffix: []const u8, w: u16, h: u16, ascii: bool };
    for (shots) |shot| {
        for ([_]Variant{ .{ .suffix = "", .w = 80, .h = 24, .ascii = false }, .{ .suffix = "-ascii", .w = 80, .h = 24, .ascii = true }, .{ .suffix = "-wide", .w = 120, .h = 30, .ascii = false } }) |v| {
            if (v.ascii and !std.mem.eql(u8, shot.name, "overview")) continue;
            if (v.w == 120 and !std.mem.eql(u8, shot.name, "overview")) continue;
            fixture(p, a);
            shot.setup(p);
            var s = try Screen.init(a, v.w, v.h);
            draw(p, &s);
            if (v.ascii) asciiCells(&s);
            var out: std.Io.Writer.Allocating = .init(a);
            try s.plain(&out.writer, false);
            try writeFile(io, dir, try std.fmt.allocPrint(a, "{s}{s}.txt", .{ shot.name, v.suffix }), out.written());
            for ([_]struct { []const u8, tui.Theme }{ .{ "light", tui.Theme.light }, .{ "dark", tui.Theme.dark } }) |t| {
                out.clearRetainingCapacity();
                try s.svg(&out.writer, t[1]);
                try writeFile(io, dir, try std.fmt.allocPrint(a, "{s}{s}-{s}.svg", .{ shot.name, v.suffix, t[0] }), out.written());
            }
        }
    }
}

fn asciiCells(s: *Screen) void {
    for (s.cells) |*c| c.ch = tui.asciiOf(c.ch);
}

fn writeFile(io: std.Io, dir: std.Io.Dir, name: []const u8, bytes: []const u8) !void {
    try dir.writeFile(io, .{ .sub_path = name, .data = bytes });
}

test "the panel draws the threads, the detail, and its states" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try a.create(Panel);
    fixture(p, a);
    var s = try Screen.init(a, 80, 24);
    draw(p, &s);
    var out: std.Io.Writer.Allocating = .init(a);
    try s.plain(&out.writer, false);
    const t = out.written();
    try std.testing.expect(std.mem.startsWith(u8, t, " ztcl top  app.tcl  pid 48211   ● live 10 Hz\n"));
    try std.testing.expect(std.mem.indexOf(u8, t, "   2  tid0x2         ● busy  1.2M") != null);
    try std.testing.expect(std.mem.indexOf(u8, t, "└ wasm0 wasmmod0  calls 9120  to Tcl 9120  traps 0  jit") != null);
    try std.testing.expect(std.mem.indexOf(u8, t, " ↑↓ move  enter detail  m memory  w wasm  / filter  p pause  ? help  q quit") != null);
    // The cursor row is in reverse.
    try std.testing.expect(s.at(1, 3).?.style.reverse);

    // A key moves the cursor; enter opens the detail of the thread.
    p.key(keys.Key.sp(.down));
    p.key(keys.Key.sp(.enter));
    draw(p, &s);
    out.clearRetainingCapacity();
    try s.plain(&out.writer, false);
    try std.testing.expect(std.mem.indexOf(u8, out.written(), "threads › tid0x2") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.written(), "::net::poll line 14   ← innermost") != null);

    // Pause keeps the view while a new update comes.
    p.key(keys.Key.sp(.escape));
    p.key(keys.Key.ch('p'));
    p.feed(a, "{\"topic\":\"threads\",\"t\":770000,\"nodes\":[],\"gone\":[3]}");
    try std.testing.expectEqual(@as(usize, 4), p.shown.n);
    try std.testing.expectEqual(@as(usize, 3), p.live.n);
    p.key(keys.Key.ch('p'));
    try std.testing.expectEqual(@as(usize, 3), p.shown.n);

    // A filter with no match.
    p.key(keys.Key.ch('/'));
    for ("gpu") |c| p.key(keys.Key.ch(c));
    p.key(keys.Key.sp(.enter));
    draw(p, &s);
    out.clearRetainingCapacity();
    try s.plain(&out.writer, false);
    try std.testing.expect(std.mem.indexOf(u8, out.written(), "No interpreter matches “gpu”.") != null);
}
