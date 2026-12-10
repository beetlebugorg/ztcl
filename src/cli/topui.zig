//! The interactive panel of `ztcl top`, on the TUI kit of `src/tui/`.
//!
//! The model holds the last state of each node of the observe service
//! (`observe.zig`) with the last 60 values of its compute units each
//! second, in fixed buffers, so an update allocates nothing that stays.
//! `Data.apply` reads one JSON line of the service: `hello`, a
//! `snapshot`, or an update of the topic `threads`. The panel keeps two
//! models: `live` takes each update, and `shown` is the one that the
//! screen draws. Pause stops the copy from `live` to `shown`, so the view
//! stays still while the collection goes on.
//!
//! `draw` draws one frame into a `Screen`, with no I/O, from the panel,
//! a palette, and the time in ms:
//!
//! - A header band: the state dot, the program, its pid and uptime, the
//!   totals (interpreters, WebAssembly instances, compute units each
//!   second, collections each second), and one meter of all the memory.
//! - The threads as a tree: a child interpreter and a WebAssembly
//!   instance under their interpreter, with guides and fold marks. The
//!   rows sort by compute units, memory, or name, with a mark in the
//!   head of the column. Each row has a sparkline of its trend, scaled
//!   to its own low and high, with its peak marked, a thin memory meter
//!   that turns amber at 70 % and red at 90 %, and the innermost proc.
//! - A pane with the detail of the cursor row, at the bottom at 30 rows
//!   and more, or at the right at 140 columns and more.
//! - A footer: the mode as a chip, then the keys as chips.
//!
//! The cursor row has an accent bar at the left and a soft background,
//! so its charts keep their colors. Values ease toward each new sample,
//! a value that jumps flashes for a moment, and an idle row that has not
//! changed for 5 seconds dims. A palette has one color for each role, in
//! a light and a dark form; each state also has a mark or a style, so 16
//! colors and no color keep the meaning.
//!
//! `run` opens the terminal in raw mode on the alternate screen with the
//! mouse on, reads the socket and the input with short waits, and
//! flushes the screen after each change: only the cells that changed go
//! out. A click picks a row or sorts by a column, and the wheel moves.
//! The tests and `--shots` draw a fixed model, so each picture of
//! docs/observe.md comes from this code.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const tui = @import("../tui/screen.zig");
const keys = @import("../shell/keys.zig");
const localsock = @import("../localsock.zig");
const observe = @import("../observe.zig");
const Screen = tui.Screen;
const Style = tui.Style;

const hist_len = 60;
/// A row idle with no change for this long dims.
const stale_ms = 5000;
/// A value that jumps flashes for this long.
const flash_ms = 400;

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
    gcs: u64 = 0,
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
    /// The ms of the panel at the last change of the counts, and the end
    /// of the flash of a jump.
    changed: u64 = 0,
    flash_until: u64 = 0,
    /// The compute units each second on the screen, which ease toward
    /// `units_s`.
    shown_s: f64 = 0,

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

    fn memFrac(n: *const Node) ?f64 {
        const l = n.limit orelse return null;
        return @as(f64, @floatFromInt(n.mem)) / @as(f64, @floatFromInt(@max(l, 1)));
    }
};

pub const Link = enum { connecting, live, ended, refused };

pub const Data = struct {
    program: Text(48) = .{},
    pid: u32 = 0,
    hz: u32 = 10,
    /// The ms of the service at the last update: the uptime.
    t: u64 = 0,
    nodes: [64]Node = @splat(.{}),
    n: usize = 0,
    /// The collections of all the heaps, and each second.
    gcs: u64 = 0,
    gc_rate: f64 = 0,

    fn find(d: *Data, id: u32) ?*Node {
        for (d.nodes[0..d.n]) |*x| if (x.id == id) return x;
        return null;
    }

    fn findConst(d: *const Data, id: u32) ?*const Node {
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
    /// there is none and room. `now` is the ms of the panel.
    fn upsert(d: *Data, o: std.json.ObjectMap, now: u64) void {
        const id: u32 = @intCast(int(o, "id"));
        const fresh = d.find(id) == null;
        const n = d.find(id) orelse blk: {
            if (d.n == d.nodes.len) return;
            d.nodes[d.n] = .{ .id = id, .changed = now };
            d.n += 1;
            break :blk &d.nodes[d.n - 1];
        };
        const old_s = n.units_s;
        const old_busy = n.busy;
        const old_units = n.units;
        const old_mem = n.mem;
        n.kind.set(str(o, "kind"));
        n.name.set(str(o, "name"));
        n.parent = @intCast(int(o, "parent"));
        n.busy = std.mem.eql(u8, str(o, "state"), "busy");
        n.units = @intCast(int(o, "units"));
        n.units_s = @intCast(int(o, "units_s"));
        n.mem = @intCast(int(o, "mem"));
        n.peak = @intCast(int(o, "mem_peak"));
        n.gcs = @intCast(int(o, "gcs"));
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
        if (fresh) {
            n.shown_s = @floatFromInt(n.units_s);
            return;
        }
        if (n.units != old_units or n.mem != old_mem or n.busy != old_busy) n.changed = now;
        // A jump of a quarter, or a new state, flashes.
        const a: f64 = @floatFromInt(old_s);
        const b: f64 = @floatFromInt(n.units_s);
        if (n.busy != old_busy or @abs(b - a) > 0.25 * @max(a, b, 1)) n.flash_until = now + flash_ms;
    }

    /// Reads one line of the service at the ms `now` of the panel. A line
    /// that is no message of the service is no error: the panel shows
    /// what it has.
    pub fn apply(d: *Data, a: std.mem.Allocator, line: []const u8, now: u64) bool {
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
                d.upsert(x.object, now);
                if (k < keep.len) {
                    keep[k] = @intCast(int(x.object, "id"));
                    k += 1;
                }
            };
            var i: usize = 0;
            while (i < d.n) {
                if (std.mem.indexOfScalar(u32, keep[0..k], d.nodes[i].id) == null) d.remove(d.nodes[i].id) else i += 1;
            }
            d.gcs = d.gcTotal();
            return true;
        }
        if (o.get("topic")) |tv| {
            if (tv != .string or !std.mem.eql(u8, tv.string, "threads")) return false;
            const t0 = d.t;
            d.t = @intCast(int(o, "t"));
            if (o.get("nodes")) |nv| if (nv == .array) for (nv.array.items) |x| {
                if (x == .object) d.upsert(x.object, now);
            };
            if (o.get("gone")) |gv| if (gv == .array) for (gv.array.items) |x| {
                if (x == .integer) d.remove(@intCast(x.integer));
            };
            for (d.nodes[0..d.n]) |*n| n.push(n.units_s);
            const g = d.gcTotal();
            if (d.t > t0) d.gc_rate = @as(f64, @floatFromInt(g -| d.gcs)) * 1000 / @as(f64, @floatFromInt(d.t - t0));
            d.gcs = g;
            return true;
        }
        return false;
    }

    /// The collections of the roots: a child shares the heap of its root.
    fn gcTotal(d: *const Data) u64 {
        var g: u64 = 0;
        for (d.nodes[0..d.n]) |*n| if (!std.mem.eql(u8, n.kind.get(), "child")) {
            g += n.gcs;
        };
        return g;
    }

    /// Moves each shown value a part of the way to its sample. Gives true
    /// while one still moves.
    fn ease(d: *Data) bool {
        var moving = false;
        for (d.nodes[0..d.n]) |*n| {
            const target: f64 = @floatFromInt(n.units_s);
            const gap = target - n.shown_s;
            if (@abs(gap) <= @max(1, 0.01 * target)) {
                n.shown_s = target;
            } else {
                n.shown_s += gap * 0.35;
                moving = true;
            }
        }
        return moving;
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

// ---- The panel ----

pub const View = enum { threads, detail, memory, wasm, help };
pub const Sort = enum { cpu, mem, name };

/// One row of the tree of the threads: a node, or a WebAssembly instance
/// of a node.
const Row = struct {
    node: u32,
    /// The index of the instance in its node, or null for the node.
    inst: ?u8 = null,
    depth: u8 = 0,
    /// For each level, true when the row of that level is the last of
    /// its siblings: the guides.
    last: [6]bool = @splat(false),
    children: bool = false,
};

pub const Panel = struct {
    live: Data = .{},
    shown: Data = .{},
    link: Link = .connecting,
    address: Text(96) = .{},
    view: View = .threads,
    /// The view under the help.
    back: View = .threads,
    sort: Sort = .cpu,
    /// The id of the node at the cursor; it stays on that node when the
    /// rows move.
    cursor: u32 = 0,
    /// The first row on the screen.
    top: usize = 0,
    folded: [16]u32 = @splat(0),
    filter: Text(32) = .{},
    editing: bool = false,
    /// The text of `/` and its match mark; true while it is typed.
    search: Text(32) = .{},
    searching: bool = false,
    /// The first key of `gg` or of a `z` command, or 0.
    prefix: u8 = 0,
    paused: bool = false,
    quit: bool = false,
    /// The screen rows of the last frame: the row of the head, and the
    /// node of each line of the list, for the mouse.
    head_y: u16 = 0,
    line_ids: [96]u32 = @splat(0),
    line_y0: u16 = 0,
    lines: u16 = 0,
    /// The width of the last frame, for the columns of a click.
    screen_w: u16 = 80,

    /// Takes one line of the service into `live`, and into `shown` when
    /// the panel is not paused.
    pub fn feed(p: *Panel, a: std.mem.Allocator, line: []const u8, now: u64) void {
        if (p.live.apply(a, line, now)) {
            if (p.link == .connecting) p.link = .live;
            if (!p.paused) p.shown = p.live;
            if (p.cursor == 0 and p.shown.n > 0) p.cursor = p.shown.nodes[0].id;
        }
    }

    fn isFolded(p: *const Panel, id: u32) bool {
        return std.mem.indexOfScalar(u32, &p.folded, id) != null;
    }

    fn toggleFold(p: *Panel, id: u32, fold: bool) void {
        if (std.mem.indexOfScalar(u32, &p.folded, id)) |i| {
            if (!fold) p.folded[i] = 0;
        } else if (fold) {
            if (std.mem.indexOfScalar(u32, &p.folded, 0)) |i| p.folded[i] = id;
        }
    }

    /// The rows of the threads view, in the order of the sort, with the
    /// filter: the rows that match, with no tree.
    fn rows(p: *const Panel, out: []Row) []Row {
        const d = &p.shown;
        var k: usize = 0;
        if (p.filter.len > 0) {
            var idx: [64]u32 = undefined;
            var m: usize = 0;
            for (d.nodes[0..d.n]) |*n| if (matches(n, p.filter.get())) {
                idx[m] = n.id;
                m += 1;
            };
            p.order(idx[0..m]);
            for (idx[0..m]) |id| {
                if (k == out.len) break;
                out[k] = .{ .node = id };
                k += 1;
            }
            return out[0..k];
        }
        var roots: [64]u32 = undefined;
        var m: usize = 0;
        for (d.nodes[0..d.n]) |*n| if (n.parent == 0 or d.findConst(n.parent) == null) {
            roots[m] = n.id;
            m += 1;
        };
        p.order(roots[0..m]);
        for (roots[0..m], 0..) |id, i| p.walk(id, 0, @splat(false), i + 1 == m, out, &k);
        return out[0..k];
    }

    fn walk(p: *const Panel, id: u32, depth: u8, last_in: [6]bool, last: bool, out: []Row, k: *usize) void {
        if (k.* == out.len) return;
        const d = &p.shown;
        const n = d.findConst(id) orelse return;
        var kids: [64]u32 = undefined;
        var m: usize = 0;
        for (d.nodes[0..d.n]) |*c| if (c.parent == id) {
            kids[m] = c.id;
            m += 1;
        };
        p.order(kids[0..m]);
        var lasts = last_in;
        if (depth > 0 and depth <= lasts.len) lasts[depth - 1] = last;
        out[k.*] = .{ .node = id, .depth = depth, .last = lasts, .children = m + n.wasm_n > 0 };
        k.* += 1;
        if (p.isFolded(id)) return;
        const child_depth = @min(depth + 1, 5);
        for (kids[0..m], 0..) |c, i| p.walk(c, child_depth, lasts, i + 1 == m and n.wasm_n == 0, out, k);
        for (0..n.wasm_n) |i| {
            if (k.* == out.len) return;
            var l2 = lasts;
            l2[child_depth - 1] = i + 1 == n.wasm_n;
            out[k.*] = .{ .node = id, .inst = @intCast(i), .depth = child_depth, .last = l2 };
            k.* += 1;
        }
    }

    /// Sorts ids by the sort of the panel.
    fn order(p: *const Panel, ids: []u32) void {
        const Ctx = struct {
            d: *const Data,
            sort: Sort,
            fn less(c: @This(), a: u32, b: u32) bool {
                const x = c.d.findConst(a).?;
                const y = c.d.findConst(b).?;
                return switch (c.sort) {
                    .cpu => if (x.units_s != y.units_s) x.units_s > y.units_s else x.id < y.id,
                    .mem => if (x.mem != y.mem) x.mem > y.mem else x.id < y.id,
                    .name => std.mem.order(u8, x.name.get(), y.name.get()) == .lt,
                };
            }
        };
        std.mem.sort(u32, ids, Ctx{ .d = &p.shown, .sort = p.sort }, Ctx.less);
    }

    fn cursorIndex(p: *const Panel, r: []const Row) usize {
        for (r, 0..) |row, i| if (row.inst == null and row.node == p.cursor) return i;
        return 0;
    }

    fn selected(p: *const Panel) ?*const Node {
        return p.shown.findConst(p.cursor) orelse (if (p.shown.n > 0) &p.shown.nodes[0] else null);
    }

    /// Moves the cursor by `by` node rows.
    fn move(p: *Panel, by: i64) void {
        var buf: [128]Row = undefined;
        const r = p.rows(&buf);
        var ids: [128]u32 = undefined;
        var m: usize = 0;
        for (r) |row| if (row.inst == null) {
            ids[m] = row.node;
            m += 1;
        };
        if (m == 0) return;
        const at = std.mem.indexOfScalar(u32, ids[0..m], p.cursor) orelse 0;
        const v = std.math.clamp(@as(i64, @intCast(at)) + by, 0, @as(i64, @intCast(m - 1)));
        p.cursor = ids[@intCast(v)];
    }

    fn togglePause(p: *Panel) void {
        p.paused = !p.paused;
        if (!p.paused) p.shown = p.live;
    }

    /// Handles one key. The keys of vim work beside the arrows: `j` `k`
    /// move, `h` `l` fold and unfold (and `h` goes back from a view),
    /// `gg` and `G` go to the first and the last row, Ctrl-d and Ctrl-u
    /// move half a page, Ctrl-f and Ctrl-b a page, `/` searches and `n`
    /// `N` go to the next and the last match, and `za` `zo` `zc` `zR` `zM`
    /// fold. `f` filters the rows.
    pub fn key(p: *Panel, k: keys.Key) void {
        if (p.editing or p.searching) return p.typeKey(k);
        if (p.view == .help) {
            p.view = p.back;
            return;
        }
        const half: i64 = @max(1, @as(i64, p.lines / 2));
        const page: i64 = @max(1, @as(i64, p.lines -| 1));
        // The second key of `gg` and of the `z` commands.
        const prefix = p.prefix;
        p.prefix = 0;
        if (prefix != 0) if (k.code == .char) {
            const c = k.code.char;
            switch (prefix) {
                'g' => if (c == 'g') return p.move(-100_000),
                'z' => switch (c) {
                    'a' => return p.toggleFold(p.cursor, !p.isFolded(p.cursor)),
                    'o' => return p.toggleFold(p.cursor, false),
                    'c' => return p.toggleFold(p.cursor, true),
                    'R' => {
                        p.folded = @splat(0);
                        return;
                    },
                    'M' => return p.foldAll(),
                    else => {},
                },
                else => {},
            }
        };
        switch (k.code) {
            .char => |c| switch (c) {
                'q' => p.quit = true,
                'j' => p.move(1),
                'k' => p.move(-1),
                'g', 'z' => p.prefix = @intCast(c),
                'G' => p.move(100_000),
                'h' => if (p.view == .threads) p.toggleFold(p.cursor, true) else {
                    p.view = .threads;
                },
                'l' => if (p.view == .threads) p.toggleFold(p.cursor, false),
                'p', ' ' => p.togglePause(),
                '/' => {
                    p.searching = true;
                    p.search.len = 0;
                    p.view = .threads;
                },
                'n' => p.nextMatch(1),
                'N' => p.nextMatch(-1),
                'f' => {
                    p.editing = true;
                    p.view = .threads;
                },
                's' => p.sort = switch (p.sort) {
                    .cpu => .mem,
                    .mem => .name,
                    .name => .cpu,
                },
                'c' => p.sort = .cpu,
                'm' => p.sort = .mem,
                '1' => p.view = .threads,
                '2' => p.view = .memory,
                '3' => p.view = .wasm,
                '?' => {
                    p.back = p.view;
                    p.view = .help;
                },
                else => {},
            },
            .ctrl => |c| switch (c) {
                'c' => p.quit = true,
                'd' => p.move(half),
                'u' => p.move(-half),
                'f' => p.move(page),
                'b' => p.move(-page),
                else => {},
            },
            .special => |sp| switch (sp) {
                .up => p.move(-1),
                .down => p.move(1),
                .page_up => p.move(-page),
                .page_down => p.move(page),
                .home => p.move(-100_000),
                .end => p.move(100_000),
                .tab => p.view = switch (p.view) {
                    .threads, .detail => .memory,
                    .memory => .wasm,
                    else => .threads,
                },
                .enter => if (p.view == .threads and p.selected() != null) {
                    p.view = .detail;
                },
                .right => if (p.view == .threads) p.toggleFold(p.cursor, false),
                .left => if (p.view == .threads) p.toggleFold(p.cursor, true) else {
                    p.view = .threads;
                },
                .escape => {
                    p.view = .threads;
                    p.search.len = 0;
                },
                .backspace => p.view = .threads,
                else => {},
            },
            .paste => {},
        }
    }

    /// A key while the panel takes the text of a filter or a search.
    fn typeKey(p: *Panel, k: keys.Key) void {
        const t = if (p.searching) &p.search else &p.filter;
        switch (k.code) {
            .char => |c| if (c < 0x80 and t.len < t.buf.len) {
                t.buf[t.len] = @intCast(c);
                t.len += 1;
                // A search moves to its first match as it grows.
                if (p.searching) p.nextMatch(0);
            },
            .special => |sp| switch (sp) {
                .enter => {
                    p.editing = false;
                    p.searching = false;
                },
                .escape => {
                    p.editing = false;
                    p.searching = false;
                    t.len = 0;
                },
                .backspace => t.len -|= 1,
                else => {},
            },
            .ctrl => |c| if (c == 'c') {
                p.quit = true;
            },
            else => {},
        }
    }

    /// Moves the cursor to the next node row that matches the search, in
    /// the direction `dir` (0: the cursor row itself first).
    fn nextMatch(p: *Panel, dir: i64) void {
        if (p.search.len == 0) return;
        var buf: [128]Row = undefined;
        const r = p.rows(&buf);
        if (r.len == 0) return;
        const at: i64 = @intCast(p.cursorIndex(r));
        const step: i64 = if (dir < 0) -1 else 1;
        var i: i64 = if (dir == 0) 0 else 1;
        while (i <= r.len) : (i += 1) {
            const k: usize = @intCast(@mod(at + step * i, @as(i64, @intCast(r.len))));
            const row = r[k];
            if (row.inst != null) continue;
            const n = p.shown.findConst(row.node) orelse continue;
            if (matches(n, p.search.get())) {
                p.cursor = row.node;
                return;
            }
        }
    }

    fn foldAll(p: *Panel) void {
        var k: usize = 0;
        for (p.shown.nodes[0..p.shown.n]) |*n| {
            if (k == p.folded.len) break;
            const kids = for (p.shown.nodes[0..p.shown.n]) |*c| {
                if (c.parent == n.id) break true;
            } else n.wasm_n > 0;
            if (kids) {
                p.folded[k] = n.id;
                k += 1;
            }
        }
    }

    /// A press of the left button at a cell, or a turn of the wheel.
    pub fn mouse(p: *Panel, button: u16, x: u16, y: u16) void {
        if (p.view == .help) {
            p.view = p.back;
            return;
        }
        switch (button) {
            64 => p.move(-3),
            65 => p.move(3),
            0 => {
                if (p.view != .threads) return;
                if (y == p.head_y) {
                    const c = cols(p.screen_w);
                    if (x >= c.cus and x < c.trend) p.sort = .cpu else if (x >= c.mem and x < c.proc) p.sort = .mem else if (x >= c.name and x < c.state) p.sort = .name;
                    return;
                }
                if (y < p.line_y0 or y >= p.line_y0 + p.lines) return;
                const id = p.line_ids[y - p.line_y0];
                if (id == 0) return;
                // A second click on the cursor row opens its detail.
                if (id == p.cursor) p.view = .detail else p.cursor = id;
            },
            else => {},
        }
    }
};

fn matches(n: *const Node, filter: []const u8) bool {
    if (filter.len == 0) return true;
    for ([_][]const u8{ n.name.get(), n.kind.get(), n.proc.get() }) |t| {
        if (std.ascii.findIgnoreCase(t, filter) != null) return true;
    }
    return false;
}

// ---- Colors ----

/// The colors of the panel, one for each role. The text and the plain
/// background are the defaults of the terminal.
pub const Palette = struct {
    accent: u24,
    ok: u24,
    warn: u24,
    bad: u24,
    chart: u24,
    peak: u24,
    guide: u24,
    band: u24,
    sel: u24,
    chip: u24,
    flash: u24,

    pub const light: Palette = .{ .accent = 0x2a64c8, .ok = 0x23885a, .warn = 0xa86a10, .bad = 0xc0392b, .chart = 0x4f84dc, .peak = 0x173f8a, .guide = 0xb4ac9c, .band = 0xebe5d8, .sel = 0xdce5f4, .chip = 0xe2dccd, .flash = 0xf6e7a8 };
    pub const dark: Palette = .{ .accent = 0x6fa3ff, .ok = 0x4cc48c, .warn = 0xe2a640, .bad = 0xff6f5e, .chart = 0x5d8fe8, .peak = 0xb9d2ff, .guide = 0x56524a, .band = 0x2b2925, .sel = 0x24314a, .chip = 0x37342e, .flash = 0x5a4a1c };

    fn fg(_: Palette, c: u24) Style {
        return .{ .fg = c };
    }

    /// The color of a share of a limit: green, amber from 70 %, red from 90 %.
    fn level(pal: Palette, frac: f64) u24 {
        return if (frac >= 0.9) pal.bad else if (frac >= 0.7) pal.warn else pal.ok;
    }
};

const dim: Style = .{ .dim = true };
const bold: Style = .{ .bold = true };

// ---- Text helpers ----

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

/// A size in bytes: `840K`, `18M`, `1.2G`.
fn bytes(buf: []u8, n: u64) []const u8 {
    const f: f64 = @floatFromInt(n);
    return (if (n >= 1 << 30)
        std.fmt.bufPrint(buf, "{d:.1}G", .{f / (1 << 30)})
    else if (n >= 10 << 20)
        std.fmt.bufPrint(buf, "{d}M", .{n >> 20})
    else if (n >= 1 << 20)
        std.fmt.bufPrint(buf, "{d:.1}M", .{f / (1 << 20)})
    else
        std.fmt.bufPrint(buf, "{d}K", .{n >> 10})) catch "";
}

/// The cut text of `t` in `w` columns, with `…` at the end of a cut.
fn clip(buf: []u8, t: []const u8, w: usize) []const u8 {
    const n = std.unicode.utf8CountCodepoints(t) catch t.len;
    if (n <= w) return t;
    if (w == 0) return "";
    var view = std.unicode.Utf8View.initUnchecked(t);
    var it = view.iterator();
    var k: usize = 0;
    var used: usize = 0;
    while (k + 1 < w) : (k += 1) used += (it.nextCodepointSlice() orelse break).len;
    return std.fmt.bufPrint(buf, "{s}…", .{t[0..used]}) catch t[0..used];
}

fn width(t: []const u8) u16 {
    return @intCast(std.unicode.utf8CountCodepoints(t) catch t.len);
}

/// Writes `t` so that it ends before column `end`.
fn right(s: *Screen, end: u16, y: u16, t: []const u8, st: Style) void {
    _ = s.put(end -| width(t), y, t, st);
}

fn uptime(buf: []u8, ms: u64) []const u8 {
    const sec = ms / 1000;
    if (sec >= 3600) return std.fmt.bufPrint(buf, "{d}:{d:0>2}:{d:0>2}", .{ sec / 3600, sec / 60 % 60, sec % 60 }) catch "";
    return std.fmt.bufPrint(buf, "{d}:{d:0>2}", .{ sec / 60, sec % 60 }) catch "";
}

// ---- Widgets of the panel ----

const levels = [_]u21{ '▁', '▂', '▃', '▄', '▅', '▆', '▇', '█' };

/// The last `w` values, the newest at the right, scaled from their low
/// to their high, with the cell of the peak in `peak`. All zero shows a
/// dim baseline.
fn spark(s: *Screen, x: u16, y: u16, w: u16, vals: []const u64, base: Style, peak: Style, keep_bg: ?u24) void {
    const n: u16 = @intCast(@min(vals.len, w));
    const shown = vals[vals.len - n ..];
    var lo: u64 = std.math.maxInt(u64);
    var hi: u64 = 0;
    var at_peak: usize = 0;
    for (shown, 0..) |v, i| {
        lo = @min(lo, v);
        if (v >= hi) {
            hi = v;
            at_peak = i;
        }
    }
    const start = x + (w - n);
    for (shown, 0..) |v, i| {
        const c = s.at(start + @as(u16, @intCast(i)), y) orelse return;
        var st = if (i == at_peak and hi > 0) peak else base;
        st.bg = keep_bg;
        if (hi == 0) {
            c.* = .{ .ch = '▁', .style = .{ .dim = true, .bg = keep_bg } };
            continue;
        }
        // The low is the floor, so a busy row with a small swing still
        // shows its shape; a level of 0 is the lowest block.
        const span = hi - @min(lo, hi);
        const lv: usize = if (span == 0) 3 else @min(7, ((v - @min(lo, hi)) * 7 + span / 2) / span);
        c.* = .{ .ch = levels[lv], .style = st };
    }
}

/// A thin meter: `━` for the share in the color of its level, `─` for
/// the rest.
fn thin(s: *Screen, x: u16, y: u16, w: u16, frac: f64, pal: Palette, keep_bg: ?u24) void {
    const f = std.math.clamp(frac, 0, 1);
    const full: u16 = @intFromFloat(@round(f * @as(f64, @floatFromInt(w))));
    var i: u16 = 0;
    while (i < w) : (i += 1) {
        const c = s.at(x + i, y) orelse return;
        c.* = if (i < full or (i == 0 and f > 0))
            .{ .ch = '━', .style = .{ .fg = pal.level(f), .bg = keep_bg } }
        else
            .{ .ch = '─', .style = .{ .fg = pal.guide, .bg = keep_bg } };
    }
}

/// A key chip and its label; gives the columns used, or 0 when they do
/// not fit before `end`.
fn chip(s: *Screen, x: u16, y: u16, end: u16, k: []const u8, label: []const u8, pal: Palette) u16 {
    const need = width(k) + 2 + 1 + width(label) + 2;
    if (x + need > end) return 0;
    _ = s.put(x, y, " ", .{ .bg = pal.chip });
    const kw = s.put(x + 1, y, k, .{ .bold = true, .bg = pal.chip });
    _ = s.put(x + 1 + kw, y, " ", .{ .bg = pal.chip });
    _ = s.put(x + 2 + kw + 1, y, label, dim);
    return need;
}

fn rule(s: *Screen, x: u16, y: u16, w: u16, title: []const u8, pal: Palette) void {
    s.fill(x, y, w, 1, '─', .{ .fg = pal.guide });
    if (title.len > 0) {
        _ = s.put(x + 1, y, " ", .{});
        const n = s.put(x + 2, y, title, bold);
        _ = s.put(x + 2 + n, y, " ", .{});
    }
}

// ---- Layout ----

const Cols = struct { name: u16, name_w: u16, kind: ?u16, state: u16, cus: u16, cus_end: u16, trend: u16, trend_w: u16, mem: u16, mem_end: u16, meter: u16, meter_w: u16, pct_end: u16, proc: u16 };

fn cols(w: u16) Cols {
    if (w >= 110) return .{ .name = 2, .name_w = 19, .kind = 22, .state = 30, .cus = 37, .cus_end = 44, .trend = 46, .trend_w = 24, .mem = 72, .mem_end = 83, .meter = 85, .meter_w = 10, .pct_end = 100, .proc = 102 };
    return .{ .name = 2, .name_w = 16, .kind = null, .state = 19, .cus = 26, .cus_end = 32, .trend = 34, .trend_w = 14, .mem = 49, .mem_end = 54, .meter = 55, .meter_w = 7, .pct_end = 67, .proc = 69 };
}

// ---- Drawing ----

/// Draws one frame of `p` into `s` with `pal`, at the ms `now`.
pub fn draw(p: *Panel, s: *Screen, pal: Palette, now: u64) void {
    s.clear(.{});
    p.screen_w = s.w;
    header(p, s, pal);
    switch (p.link) {
        .connecting => return message(s, pal, "Connecting", p.address.get(), "Start the program with --observe, then give its pid or its address."),
        .refused => return message(s, pal, "No observe service", p.address.get(), "The program ended, or it runs with no --observe."),
        else => {},
    }
    switch (p.view) {
        .threads => threads(p, s, pal, now),
        .detail => detail(p, s, pal),
        .memory => memory(p, s, pal),
        .wasm => wasmView(p, s, pal),
        .help => {
            p.view = p.back;
            draw(p, s, pal, now);
            p.view = .help;
            help(s, pal);
        },
    }
    if (p.link == .ended and p.view != .help) {
        const y = s.h -| 2;
        s.fill(0, y, s.w, 1, ' ', .{ .bg = pal.band });
        const n = s.put(1, y, "○ The program ended.", .{ .fg = pal.bad, .bold = true, .bg = pal.band });
        _ = s.put(2 + n, y, "This is its last state; q quits.", .{ .dim = true, .bg = pal.band });
    }
}

/// The band of the first two rows.
fn header(p: *const Panel, s: *Screen, pal: Palette) void {
    const d = &p.shown;
    const band: Style = .{ .bg = pal.band };
    s.fill(0, 0, s.w, 2, ' ', band);
    const dot: Style = switch (p.link) {
        .live => .{ .fg = if (p.paused) pal.warn else pal.ok, .bg = pal.band },
        .connecting => .{ .fg = pal.warn, .bg = pal.band },
        else => .{ .fg = pal.bad, .bg = pal.band },
    };
    var x = s.put(1, 0, if (p.link == .live) "●" else "○", dot) + 2;
    x += s.put(x, 0, if (d.program.len > 0) d.program.get() else "ztcl top", .{ .bold = true, .bg = pal.band }) + 2;
    var tb: [32]u8 = undefined;
    if (d.pid != 0) x += s.print(x, 0, .{ .dim = true, .bg = pal.band }, "pid {d}  up {s}", .{ d.pid, uptime(&tb, d.t) }) + 2;
    if (p.paused) x += s.print(x, 0, .{ .fg = pal.warn, .bold = true, .bg = pal.band }, "‖ paused at {s}", .{uptime(&tb, d.t)});
    // The totals, at the right.
    // With no data yet, the band has only the name and the state.
    if (p.link == .connecting or p.link == .refused) return;
    var interps: usize = 0;
    var insts: usize = 0;
    var cus: u64 = 0;
    var used: u64 = 0;
    var limit: u64 = 0;
    for (d.nodes[0..d.n]) |*n| {
        interps += 1;
        insts += n.wasm_n;
        cus += n.units_s;
        if (!std.mem.eql(u8, n.kind.get(), "child")) {
            used += n.mem;
            limit += n.limit orelse 0;
        }
    }
    var ub: [16]u8 = undefined;
    var tot: [96]u8 = undefined;
    // The totals at the right: in full, short, or none, by the room that
    // the left part leaves.
    const full = std.fmt.bufPrint(&tot, "{d} interp{s} · {d} wasm · {s} cu/s · {d:.0} gc/s", .{ interps, if (interps == 1) "" else "s", insts, units(&ub, cus), d.gc_rate }) catch "";
    var short_buf: [48]u8 = undefined;
    const short = std.fmt.bufPrint(&short_buf, "{d} interp{s} · {s} cu/s", .{ interps, if (interps == 1) "" else "s", units(&ub, cus) }) catch "";
    const room = (s.w -| 1) -| (x + 1);
    if (width(full) <= room) right(s, s.w -| 1, 0, full, .{ .bg = pal.band }) else if (width(short) <= room) right(s, s.w -| 1, 0, short, .{ .bg = pal.band });
    // The memory of all the roots.
    _ = s.put(1, 1, "MEM", .{ .bold = true, .bg = pal.band });
    const frac: f64 = if (limit > 0) @as(f64, @floatFromInt(used)) / @as(f64, @floatFromInt(limit)) else 0;
    thin(s, 5, 1, 20, frac, pal, pal.band);
    var a: [16]u8 = undefined;
    var b: [16]u8 = undefined;
    _ = s.print(26, 1, .{ .bg = pal.band }, "{s} / {s}  {d:.0} %", .{ bytes(&a, used), if (limit > 0) bytes(&b, limit) else "none", frac * 100 });
    // The view and the sort, at the right.
    const view_name = switch (p.view) {
        .threads, .help => "threads",
        .detail => "thread",
        .memory => "memory",
        .wasm => "webassembly",
    };
    var vb: [48]u8 = undefined;
    const vt = std.fmt.bufPrint(&vb, "{s} · sort {s}", .{ view_name, @tagName(p.sort) }) catch "";
    right(s, s.w -| 1, 1, vt, .{ .dim = true, .bg = pal.band });
}

/// A message in the middle of the screen, with a hint.
fn message(s: *Screen, pal: Palette, title: []const u8, sub: []const u8, hint: []const u8) void {
    const y = s.h / 2 -| 2;
    _ = s.put((s.w -| width(title)) / 2, y, title, .{ .bold = true });
    var tb: [128]u8 = undefined;
    const t = clip(&tb, sub, s.w -| 4);
    _ = s.put((s.w -| width(t)) / 2, y + 1, t, .{ .fg = pal.accent });
    _ = s.put((s.w -| width(hint)) / 2, y + 3, hint, dim);
    footer(s, pal, " WAIT ", pal.warn, &.{.{ "q", "quit" }});
}

/// The footer: the mode as a chip, then the keys that fit.
fn footer(s: *Screen, pal: Palette, mode: []const u8, mode_color: u24, items: []const [2][]const u8) void {
    const y = s.h -| 1;
    s.fill(0, y, s.w, 1, ' ', .{});
    var x = s.put(0, y, mode, .{ .bold = true, .reverse = true, .fg = mode_color }) + 1;
    for (items) |it| {
        const n = chip(s, x, y, s.w, it[0], it[1], pal);
        if (n == 0) break;
        x += n;
    }
}

fn threads(p: *Panel, s: *Screen, pal: Palette, now: u64) void {
    const d = &p.shown;
    const c = cols(s.w);
    // A pane with the detail of the cursor row: at the right on a wide
    // screen, at the bottom on a tall one.
    const side = s.w >= 140;
    const bottom = !side and s.h >= 30;
    const list_w: u16 = if (side) s.w - 46 else s.w;
    const pane_h: u16 = if (bottom) 9 else 0;
    // The head of the columns, with the mark of the sort.
    const hy: u16 = 3;
    p.head_y = hy;
    const head: Style = .{ .bold = true, .dim = true };
    _ = s.put(c.name, hy, if (p.sort == .name) "NAME ▼" else "NAME", if (p.sort == .name) bold else head);
    if (c.kind) |k| _ = s.put(k, hy, "KIND", head);
    _ = s.put(c.state, hy, "STATE", head);
    right(s, c.cus_end, hy, if (p.sort == .cpu) "▼ CU/S" else "CU/S", if (p.sort == .cpu) bold else head);
    _ = s.put(c.trend, hy, "TREND", head);
    right(s, c.mem_end, hy, if (p.sort == .mem) "▼ MEM" else "MEM", if (p.sort == .mem) bold else head);
    right(s, c.pct_end, hy, "USE ", head);
    if (list_w > c.proc + 4) _ = s.put(c.proc, hy, "PROC", head);

    var buf: [128]Row = undefined;
    const r = p.rows(&buf);
    const first: u16 = hy + 1;
    const avail: u16 = (s.h -| 1) -| pane_h -| first -| @as(u16, if (p.link == .ended) 1 else 0);
    const at = p.cursorIndex(r);
    if (at < p.top) p.top = at;
    if (at >= p.top + avail) p.top = at + 1 - avail;
    p.line_y0 = first;
    p.lines = 0;
    var y = first;
    var tb: [64]u8 = undefined;
    for (r[@min(p.top, r.len)..]) |row| {
        if (y >= first + avail) break;
        const n = d.findConst(row.node) orelse continue;
        const sel = row.inst == null and row.node == p.cursor;
        const bg: ?u24 = if (sel) pal.sel else null;
        if (sel) {
            s.fill(0, y, list_w, 1, ' ', .{ .bg = pal.sel });
            _ = s.put(0, y, "┃", .{ .fg = pal.accent, .bold = true, .bg = pal.sel });
        }
        p.line_ids[y - first] = if (row.inst == null) row.node else 0;
        p.lines += 1;
        // The guides of the tree.
        var x = c.name;
        if (row.depth > 0) {
            var lv: u8 = 0;
            while (lv + 1 < row.depth) : (lv += 1) {
                x += s.put(x, y, if (row.last[lv]) "   " else "│  ", .{ .fg = pal.guide, .bg = bg });
            }
            x += s.put(x, y, if (row.last[row.depth - 1]) "└─ " else "├─ ", .{ .fg = pal.guide, .bg = bg });
        }
        const room = (c.name + c.name_w) -| x;
        if (row.inst) |ii| {
            const w = &n.wasm[ii];
            _ = s.put(x, y, "◆ ", .{ .fg = pal.accent, .bg = bg });
            _ = s.put(x + 2, y, clip(&tb, w.name.get(), room -| 2), .{ .bg = bg });
            var cb: [16]u8 = undefined;
            var hb: [16]u8 = undefined;
            _ = s.print(c.state, y, .{ .dim = true, .bg = bg }, "{s} · {s} calls · {s} to Tcl · {d} traps · {s}", .{ w.module.get(), units(&cb, w.calls), units(&hb, w.host_calls), w.traps, w.engine.get() });
            if (w.traps > 0) s.restyle(c.state, y, list_w -| c.state, .{ .fg = pal.bad, .bg = bg });
            y += 1;
            continue;
        }
        const stale = !n.busy and now > n.changed + stale_ms;
        const text: Style = .{ .dim = stale, .bold = sel, .bg = bg };
        if (row.children) {
            x += s.put(x, y, if (p.isFolded(n.id)) "▸ " else "▾ ", .{ .fg = pal.guide, .bg = bg });
        }
        // A match of the search is in the accent color.
        const hit = p.search.len > 0 and matches(n, p.search.get());
        _ = s.put(x, y, clip(&tb, n.name.get(), (c.name + c.name_w) -| x), if (hit) Style{ .fg = pal.accent, .bold = true, .bg = bg } else text);
        if (c.kind) |k| _ = s.put(k, y, n.kind.get(), .{ .dim = true, .bg = bg });
        _ = s.put(c.state, y, if (n.busy) "● busy" else "○ idle", .{ .fg = if (n.busy) pal.ok else null, .dim = !n.busy, .bg = bg });
        var ub: [16]u8 = undefined;
        const flashing = now < n.flash_until;
        const cus_text = units(&ub, @intFromFloat(@max(n.shown_s, 0)));
        right(s, c.cus_end, y, cus_text, .{ .dim = stale, .bold = flashing, .bg = if (flashing) pal.flash else bg });
        spark(s, c.trend, y, c.trend_w, n.history(), .{ .fg = pal.chart }, .{ .fg = pal.peak, .bold = true }, bg);
        var mb: [16]u8 = undefined;
        right(s, c.mem_end, y, bytes(&mb, n.mem), .{ .dim = stale, .bg = bg });
        if (n.memFrac()) |f| {
            thin(s, c.meter, y, c.meter_w, f, pal, bg);
            var pb: [16]u8 = undefined;
            const mark = if (f >= 0.9) "!" else " ";
            right(s, c.pct_end, y, std.fmt.bufPrint(&pb, "{d:.0}%{s}", .{ f * 100, mark }) catch "", .{ .fg = if (f >= 0.7) pal.level(f) else null, .dim = f < 0.7, .bg = bg });
        } else {
            right(s, c.pct_end, y, "none ", .{ .dim = true, .bg = bg });
        }
        if (n.proc.len > 0 and list_w > c.proc + 4) _ = s.put(c.proc, y, clip(&tb, n.proc.get(), list_w - c.proc - 1), .{ .dim = stale, .bg = bg });
        y += 1;
    }
    if (r.len == 0) {
        if (p.filter.len > 0) {
            var fb: [64]u8 = undefined;
            const t = std.fmt.bufPrint(&fb, "No interpreter matches “{s}”.", .{p.filter.get()}) catch "";
            _ = s.put((list_w -| width(t)) / 2, first + 2, t, .{ .bold = true });
            const h = "Press / and esc to clear the filter.";
            _ = s.put((list_w -| width(h)) / 2, first + 3, h, dim);
        } else {
            const t = "The program has no interpreter yet.";
            _ = s.put((list_w -| width(t)) / 2, first + 2, t, dim);
        }
    }
    if (p.selected()) |n| {
        if (side) pane(n, s, s.w - 45, 3, 45, s.h -| 4, pal);
        if (bottom) pane(n, s, 0, s.h -| (pane_h + 1), s.w, pane_h, pal);
    }
    // The footer.
    if (p.editing or p.searching) {
        const fy = s.h -| 1;
        s.fill(0, fy, s.w, 1, ' ', .{});
        var x = s.put(0, fy, if (p.searching) " SEARCH " else " FILTER ", .{ .bold = true, .reverse = true, .fg = pal.accent }) + 1;
        x += s.put(x, fy, if (p.searching) "/" else "", .{ .fg = pal.accent });
        x += s.put(x, fy, (if (p.searching) p.search else p.filter).get(), .{});
        _ = s.put(x, fy, "▏", .{ .fg = pal.accent });
        const k = chip(s, x + 3, fy, s.w, "enter", "keep", pal);
        _ = chip(s, x + 3 + k, fy, s.w, "esc", "clear", pal);
        return;
    }
    if (p.search.len > 0) {
        var sb: [48]u8 = undefined;
        footer(s, pal, std.fmt.bufPrint(&sb, " /{s} ", .{p.search.get()}) catch " SEARCH ", pal.accent, &.{
            .{ "n", "next" },
            .{ "N", "last" },
            .{ "esc", "clear" },
            .{ "enter", "detail" },
            .{ "?", "help" },
            .{ "q", "quit" },
        });
        return;
    }
    const mode = if (p.paused) " PAUSED " else if (p.filter.len > 0) " FILTER " else " THREADS ";
    footer(s, pal, mode, if (p.paused) pal.warn else pal.accent, &.{
        // In the order of need: the ones that do not fit drop at the end,
        // and the help lists each key.
        .{ "↑↓", "move" },
        .{ "enter", "detail" },
        .{ "?", "help" },
        .{ "q", "quit" },
        .{ "p", "pause" },
        .{ "/", "search" },
        .{ "f", "filter" },
        .{ "s", "sort" },
        .{ "←→", "fold" },
        .{ "tab", "views" },
    });
}

/// The detail of a node in a box: its stack, memory, capabilities, and
/// instances.
fn pane(n: *const Node, s: *Screen, x: u16, y: u16, w: u16, h: u16, pal: Palette) void {
    var tb: [96]u8 = undefined;
    const title = std.fmt.bufPrint(&tb, "{s} · {s}", .{ n.name.get(), n.kind.get() }) catch "";
    rule(s, x, y, w, title, pal);
    const left_w: u16 = if (w >= 80) w / 2 else w;
    var ly = y + 1;
    _ = s.print(x + 1, ly, bold, "STACK", .{});
    _ = s.print(x + 8, ly, dim, "depth {d}", .{n.depth});
    ly += 1;
    if (n.stack_n == 0) {
        _ = s.put(x + 3, ly, "no proc: the top level, or idle", dim);
        ly += 1;
    }
    for (n.stack[0..n.stack_n], 0..) |*f, i| {
        if (ly >= y + h) break;
        var cb: [64]u8 = undefined;
        const name = clip(&cb, f.get(), left_w -| 14);
        const fw = s.put(x + 3, ly, name, if (i == 0) bold else .{});
        if (i == 0 and n.line > 0) _ = s.print(x + 4 + fw, ly, dim, "line {d}", .{n.line});
        ly += 1;
    }
    // The second column, or below on a narrow pane.
    var rx = x + left_w;
    var ry = y + 1;
    if (left_w == w) {
        rx = x;
        ry = ly + 1;
    }
    if (ry >= y + h) return;
    var a: [16]u8 = undefined;
    var b: [16]u8 = undefined;
    var c: [16]u8 = undefined;
    _ = s.put(rx + 1, ry, "MEMORY", bold);
    _ = s.print(rx + 9, ry, .{}, "{s} of {s}", .{ bytes(&a, n.mem), if (n.limit) |l| bytes(&b, l) else "no limit" });
    _ = s.print(rx + 25, ry, dim, "peak {s}", .{bytes(&c, n.peak)});
    if (n.memFrac()) |f| {
        if (ry + 1 < y + h) thin(s, rx + 9, ry + 1, @min(24, w -| (rx - x) -| 10), f, pal, null);
    }
    ry += 2;
    if (ry < y + h) {
        _ = s.put(rx + 1, ry, "CAPS", bold);
        var kb: [96]u8 = undefined;
        _ = s.put(rx + 9, ry, clip(&kb, if (n.caps.len > 0) n.caps.get() else "none", w -| (rx - x) -| 10), dim);
        ry += 1;
    }
    if (ry < y + h) {
        var ub1: [16]u8 = undefined;
        var ub2: [16]u8 = undefined;
        _ = s.put(rx + 1, ry, "UNITS", bold);
        _ = s.print(rx + 9, ry, .{}, "{s} each second · {s} in all", .{ units(&ub1, n.units_s), units(&ub2, n.units) });
        ry += 1;
    }
    for (n.wasm[0..n.wasm_n]) |*wi| {
        if (ry >= y + h) break;
        var cb: [16]u8 = undefined;
        _ = s.put(rx + 1, ry, "◆", .{ .fg = pal.accent });
        _ = s.print(rx + 3, ry, .{}, "{s} {s} · {d} pages · {s} calls · {d} traps", .{ wi.name.get(), wi.module.get(), wi.pages, units(&cb, wi.calls), wi.traps });
        ry += 1;
    }
}

fn detail(p: *Panel, s: *Screen, pal: Palette) void {
    const n = p.selected() orelse return;
    var tb: [96]u8 = undefined;
    rule(s, 0, 3, s.w, std.fmt.bufPrint(&tb, "{s} · {s}", .{ n.name.get(), n.kind.get() }) catch "", pal);
    _ = s.put(2, 5, if (n.busy) "● busy" else "○ idle", .{ .fg = if (n.busy) pal.ok else null, .dim = !n.busy });
    _ = s.print(11, 5, dim, "caps {s}", .{if (n.caps.len > 0) n.caps.get() else "none"});
    _ = s.put(2, 7, "COMPUTE", bold);
    var ub1: [16]u8 = undefined;
    var ub2: [16]u8 = undefined;
    _ = s.print(11, 7, .{}, "{s} each second", .{units(&ub1, n.units_s)});
    _ = s.print(32, 7, dim, "{s} in all", .{units(&ub2, n.units)});
    spark(s, 11, 8, @min(60, s.w -| 13), n.history(), .{ .fg = pal.chart }, .{ .fg = pal.peak, .bold = true }, null);
    _ = s.put(2, 10, "MEMORY", bold);
    var a: [16]u8 = undefined;
    var b: [16]u8 = undefined;
    var c: [16]u8 = undefined;
    _ = s.print(11, 10, .{}, "{s} of {s}", .{ bytes(&a, n.mem), if (n.limit) |l| bytes(&b, l) else "no limit" });
    _ = s.print(32, 10, dim, "peak {s}", .{bytes(&c, n.peak)});
    if (n.memFrac()) |f| {
        thin(s, 11, 11, 30, f, pal, null);
        var pb: [16]u8 = undefined;
        _ = s.put(42, 11, std.fmt.bufPrint(&pb, "{d:.0} %", .{f * 100}) catch "", .{ .fg = pal.level(f) });
    }
    _ = s.put(2, 13, "STACK", bold);
    _ = s.print(11, 13, dim, "depth {d}, innermost first", .{n.depth});
    var y: u16 = 14;
    if (n.stack_n == 0) {
        _ = s.put(4, y, "no proc: the interpreter is at the top level or idle", dim);
        y += 1;
    }
    for (n.stack[0..n.stack_n], 0..) |*f, i| {
        if (y >= s.h -| 6) break;
        const fw = s.put(4, y, f.get(), if (i == 0) bold else .{});
        if (i == 0 and n.line > 0) _ = s.print(5 + fw, y, dim, "line {d}", .{n.line});
        y += 1;
    }
    y += 1;
    if (n.wasm_n > 0 and y + 2 < s.h) {
        _ = s.put(2, y, "WEBASSEMBLY", bold);
        y += 1;
        _ = s.put(4, y, "NAME      MODULE      PAGES    CALLS   TO TCL  TRAPS  ENGINE", .{ .bold = true, .dim = true });
        y += 1;
        for (n.wasm[0..n.wasm_n]) |*w| {
            if (y >= s.h -| 1) break;
            _ = s.print(4, y, .{}, "{s: <9} {s: <10} {d: >6} {d: >8} {d: >8} {d: >6}  {s}", .{ w.name.get(), w.module.get(), w.pages, w.calls, w.host_calls, w.traps, w.engine.get() });
            y += 1;
        }
    }
    footer(s, pal, " THREAD ", pal.accent, &.{ .{ "esc", "back" }, .{ "↑↓", "next" }, .{ "p", "pause" }, .{ "?", "help" }, .{ "q", "quit" } });
}

fn memory(p: *Panel, s: *Screen, pal: Palette) void {
    const d = &p.shown;
    const head: Style = .{ .bold = true, .dim = true };
    _ = s.put(2, 3, "NAME", head);
    right(s, 28, 3, "USED", head);
    right(s, 38, 3, "PEAK", head);
    right(s, 48, 3, "LIMIT", head);
    _ = s.put(51, 3, "USE", head);
    var ids: [64]u32 = undefined;
    for (d.nodes[0..d.n], 0..) |n, i| ids[i] = n.id;
    const saved = p.sort;
    p.sort = .mem;
    p.order(ids[0..d.n]);
    p.sort = saved;
    var y: u16 = 4;
    var tb: [64]u8 = undefined;
    for (ids[0..d.n]) |id| {
        if (y >= s.h -| 2) break;
        const n = d.findConst(id).?;
        var a: [16]u8 = undefined;
        var b: [16]u8 = undefined;
        var c: [16]u8 = undefined;
        _ = s.put(2, y, clip(&tb, n.name.get(), 16), .{});
        right(s, 28, y, bytes(&a, n.mem), .{});
        right(s, 38, y, bytes(&b, n.peak), dim);
        right(s, 48, y, if (n.limit) |l| bytes(&c, l) else "none", dim);
        if (n.memFrac()) |f| {
            thin(s, 51, y, 20, f, pal, null);
            var pb: [16]u8 = undefined;
            right(s, 78, y, std.fmt.bufPrint(&pb, "{d:.0} %", .{f * 100}) catch "", .{ .fg = if (f >= 0.7) pal.level(f) else null, .dim = f < 0.7 });
        }
        y += 1;
    }
    footer(s, pal, " MEMORY ", pal.accent, &.{ .{ "tab", "views" }, .{ "1", "threads" }, .{ "p", "pause" }, .{ "?", "help" }, .{ "q", "quit" } });
}

fn wasmView(p: *Panel, s: *Screen, pal: Palette) void {
    const d = &p.shown;
    const head: Style = .{ .bold = true, .dim = true };
    _ = s.put(2, 3, "INTERP          INSTANCE  MODULE      PAGES    CALLS   TO TCL  TRAPS  ENGINE", head);
    var y: u16 = 4;
    var any = false;
    var tb: [64]u8 = undefined;
    for (d.nodes[0..d.n]) |*n| {
        for (n.wasm[0..n.wasm_n]) |*w| {
            if (y >= s.h -| 2) break;
            any = true;
            _ = s.put(2, y, clip(&tb, n.name.get(), 15), dim);
            _ = s.print(18, y, .{}, "{s: <9} {s: <10} {d: >6} {d: >8} {d: >8} ", .{ w.name.get(), w.module.get(), w.pages, w.calls, w.host_calls });
            _ = s.print(65, y, .{ .fg = if (w.traps > 0) pal.bad else null, .bold = w.traps > 0 }, "{d: >5}", .{w.traps});
            _ = s.put(72, y, w.engine.get(), dim);
            y += 1;
        }
    }
    if (!any) {
        const t = "No interpreter has an instance of ztcl::wasm.";
        _ = s.put((s.w -| width(t)) / 2, s.h / 2, t, dim);
    }
    footer(s, pal, " WASM ", pal.accent, &.{ .{ "tab", "views" }, .{ "1", "threads" }, .{ "p", "pause" }, .{ "?", "help" }, .{ "q", "quit" } });
}

fn help(s: *Screen, pal: Palette) void {
    const lines = [_][2][]const u8{
        .{ "↑ ↓  j k", "move the cursor" },
        .{ "^d ^u  ^f ^b", "half a page, a page" },
        .{ "gg  G", "the first row, the last row" },
        .{ "enter", "the detail of the thread" },
        .{ "← →  h l", "fold or unfold; h goes back" },
        .{ "za zo zc", "toggle, open, close a fold" },
        .{ "zR  zM", "open all, close all" },
        .{ "/  n  N", "search, next match, last match" },
        .{ "f", "filter by name, kind, or proc" },
        .{ "s  c  m", "sort: next, compute, memory" },
        .{ "tab  1 2 3", "threads, memory, WebAssembly" },
        .{ "p  space", "pause; the data still comes" },
        .{ "esc", "back" },
        .{ "mouse", "click a row or a head, wheel" },
        .{ "q", "quit" },
    };
    const w: u16 = 58;
    const h: u16 = lines.len + 4;
    const x = (s.w -| w) / 2;
    const y = (s.h -| h) / 2;
    s.fill(x, y, w, h, ' ', .{ .bg = pal.band });
    s.fill(x + 1, y, w - 2, 1, '─', .{ .fg = pal.guide, .bg = pal.band });
    s.fill(x + 1, y + h - 1, w - 2, 1, '─', .{ .fg = pal.guide, .bg = pal.band });
    s.fill(x, y + 1, 1, h - 2, '│', .{ .fg = pal.guide, .bg = pal.band });
    s.fill(x + w - 1, y + 1, 1, h - 2, '│', .{ .fg = pal.guide, .bg = pal.band });
    for ([_][2]u16{ .{ x, y }, .{ x + w - 1, y }, .{ x, y + h - 1 }, .{ x + w - 1, y + h - 1 } }, [_]u21{ '╭', '╮', '╰', '╯' }) |pos, ch| {
        if (s.at(pos[0], pos[1])) |cell| cell.* = .{ .ch = ch, .style = .{ .fg = pal.guide, .bg = pal.band } };
    }
    _ = s.put(x + 3, y, " Keys ", .{ .bold = true, .bg = pal.band });
    for (lines, 0..) |l, i| {
        const yy = y + 2 + @as(u16, @intCast(i));
        _ = s.put(x + 3, yy, l[0], .{ .bold = true, .fg = pal.accent, .bg = pal.band });
        _ = s.put(x + 18, yy, l[1], .{ .bg = pal.band });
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

/// The palette for the background of the terminal: COLORFGBG ends in
/// the color of the background (7 or 15 is light); dark otherwise.
pub fn paletteOf(env: *const fn ([]const u8) ?[]const u8) Palette {
    const v = env("COLORFGBG") orelse return Palette.dark;
    const bg = v[(std.mem.lastIndexOfScalar(u8, v, ';') orelse return Palette.dark) + 1 ..];
    return if (std.mem.eql(u8, bg, "7") or std.mem.eql(u8, bg, "15")) Palette.light else Palette.dark;
}

pub const Options = struct {
    depth: tui.Depth = .c16,
    ascii: bool = false,
    palette: Palette = Palette.dark,
};

fn nowMs() u64 {
    return @import("../meter.zig").monoNs() / std.time.ns_per_ms;
}

/// Takes the SGR mouse reports (`ESC [ < b ; x ; y M`) out of `in` and
/// gives them to the panel; gives the rest, for the keys.
fn takeMouse(p: *Panel, in: []u8) []u8 {
    var out: usize = 0;
    var i: usize = 0;
    while (i < in.len) {
        if (in[i] == 0x1b and i + 2 < in.len and in[i + 1] == '[' and in[i + 2] == '<') {
            var j = i + 3;
            var nums: [3]u16 = .{ 0, 0, 0 };
            var k: usize = 0;
            while (j < in.len and k < 3) : (j += 1) {
                const c = in[j];
                if (c >= '0' and c <= '9') {
                    nums[k] = nums[k] *| 10 +| (c - '0');
                } else if (c == ';') {
                    k += 1;
                } else break;
            }
            if (j < in.len and (in[j] == 'M' or in[j] == 'm')) {
                if (in[j] == 'M') p.mouse(nums[0], nums[1] -| 1, nums[2] -| 1);
                i = j + 1;
                continue;
            }
        }
        in[out] = in[i];
        out += 1;
        i += 1;
    }
    return in[0..out];
}

/// Runs the panel on the terminal until `q`. `token` is the text of the
/// token file.
pub fn run(gpa: std.mem.Allocator, address: []const u8, token: []const u8, o: Options) !void {
    const Term = @import("../shell/term.zig").Term;
    var term = Term.init();
    if (!term.enableRaw()) return error.NoTerminal;
    @import("../shell/term.zig").watchResize();
    term.write("\x1b[?1049h\x1b[?25l\x1b[?1000h\x1b[?1006h");
    defer {
        term.write("\x1b[?1006l\x1b[?1000l\x1b[0m\x1b[?25h\x1b[?1049l");
        term.restore();
    }
    var p = try gpa.create(Panel);
    defer gpa.destroy(p);
    p.* = .{};
    p.address.set(address);
    var size = term.size();
    var s = try Screen.init(gpa, @intCast(@max(size.cols, 20)), @intCast(@max(size.rows, 6)));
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
    var moving = false;
    var flashing = false;
    var kb: [512]u8 = undefined;
    while (!p.quit) {
        const now = nowMs();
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
            // A reply longer than the limit of a client ends the link.
            const first_end = std.mem.indexOfScalar(u8, line_buf.items, '\n') orelse line_buf.items.len;
            if (first_end > observe.max_reply) {
                p.link = .ended;
                c.close();
                conn = null;
                dirty = true;
                break;
            }
            while (std.mem.indexOfScalar(u8, line_buf.items, '\n')) |end| {
                if (end > observe.max_reply) break;
                _ = arena.reset(.retain_capacity);
                p.feed(arena.allocator(), line_buf.items[0..end], now);
                std.mem.copyForwards(u8, line_buf.items, line_buf.items[end + 1 ..]);
                line_buf.items.len -= end + 1;
                dirty = true;
            }
        };
        // The keys and the mouse: a short wait while a value moves or
        // flashes, else up to 50 ms.
        if (term.read(&kb, if (moving or flashing) 16 else 50)) |n| {
            const rest = takeMouse(p, kb[0..n]);
            if (rest.len != n) dirty = true;
            try dec.feed(rest);
            while (try dec.next(true)) |k| {
                p.key(k);
                dirty = true;
            }
        }
        const sz = term.size();
        if (sz.cols != size.cols or sz.rows != size.rows) {
            size = sz;
            try s.resize(@intCast(@max(size.cols, 20)), @intCast(@max(size.rows, 6)));
            dirty = true;
        }
        moving = p.shown.ease();
        flashing = false;
        for (p.shown.nodes[0..p.shown.n]) |*n| if (now < n.flash_until + 50) {
            flashing = true;
        };
        if (!dirty and !moving and !flashing) continue;
        draw(p, &s, o.palette, nowMs());
        if (o.ascii) for (s.cells) |*c| {
            c.ch = tui.asciiOf(c.ch);
        };
        out.clearRetainingCapacity();
        try s.flush(&out.writer, o.depth, false);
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
            "{\"id\":1,\"kind\":\"interp\",\"name\":\"main\",\"parent\":0,\"state\":\"busy\",\"units\":1520400,\"units_s\":12100,\"mem\":41943040,\"mem_peak\":46137344,\"mem_limit\":268435456,\"gcs\":118,\"caps\":[\"channels\",\"event\",\"thread\"],\"proc\":\"::ui::tick\",\"line\":12,\"depth\":1,\"stack\":[\"::ui::tick\"],\"wasm\":[{\"name\":\"wasm0\",\"module\":\"wasmmod0\",\"pages\":17,\"max_pages\":65536,\"calls\":9120,\"host_calls\":9120,\"traps\":0,\"engine\":\"jit\"}]}," ++
            "{\"id\":2,\"kind\":\"thread\",\"name\":\"tid0x2\",\"parent\":0,\"state\":\"busy\",\"units\":88400000,\"units_s\":1200000,\"mem\":18874368,\"mem_peak\":23068672,\"mem_limit\":67108864,\"gcs\":41,\"caps\":[\"channels\",\"socket\",\"event\"],\"proc\":\"::net::poll\",\"line\":14,\"depth\":2,\"stack\":[\"::net::poll\",\"::app::fetchAll\"],\"wasm\":[]}," ++
            "{\"id\":3,\"kind\":\"thread\",\"name\":\"tid0x3\",\"parent\":0,\"state\":\"idle\",\"units\":40200,\"units_s\":0,\"mem\":9437184,\"mem_peak\":9437184,\"mem_limit\":33554432,\"gcs\":3,\"caps\":[],\"proc\":\"\",\"line\":0,\"depth\":0,\"stack\":[],\"wasm\":[]}," ++
            "{\"id\":4,\"kind\":\"child\",\"name\":\"interp4\",\"parent\":1,\"state\":\"busy\",\"units\":300100,\"units_s\":3000,\"mem\":56623104,\"mem_peak\":56623104,\"mem_limit\":62914560,\"gcs\":118,\"caps\":[],\"proc\":\"::sandbox::run\",\"line\":3,\"depth\":1,\"stack\":[\"::sandbox::run\"],\"wasm\":[]}," ++
            "{\"id\":5,\"kind\":\"thread\",\"name\":\"tid0x5\",\"parent\":0,\"state\":\"busy\",\"units\":2100000,\"units_s\":48000,\"mem\":61865984,\"mem_peak\":62914560,\"mem_limit\":67108864,\"gcs\":96,\"caps\":[\"channels\"],\"proc\":\"::db::flush\",\"line\":40,\"depth\":3,\"stack\":[\"::db::flush\",\"::db::write\",\"::app::save\"],\"wasm\":[]}" ++
            "]}}",
    };
    for (lines) |l| p.feed(a, l, 1000);
    p.live.gc_rate = 3;
    // The trend of 60 samples of each node.
    for (p.live.nodes[0..p.live.n]) |*n| {
        n.hist_n = 0;
        for (0..hist_len) |i| {
            const fi: f64 = @floatFromInt(i);
            const v: f64 = switch (n.id) {
                1 => 9000 + 3000 * @sin(fi / 5),
                2 => 900_000 + 300_000 * @sin(fi / 3) + 4000 * fi,
                4 => if (i > 40) 3000 + 400 * @sin(fi) else 0,
                5 => 30_000 + 18_000 * @sin(fi / 7) + (if (i % 13 == 0) @as(f64, 25_000) else 0),
                else => 0,
            };
            n.push(@intFromFloat(@max(v, 0)));
        }
        n.changed = 1000;
    }
    p.shown = p.live;
    p.cursor = 2;
    p.link = .live;
}

pub const Shot = struct { name: []const u8, w: u16 = 80, h: u16 = 24, mono: bool = false, ascii: bool = false, setup: *const fn (*Panel) void };

fn none(_: *Panel) void {}

pub const shots = [_]Shot{
    .{ .name = "overview", .setup = none },
    .{ .name = "overview-tall", .h = 32, .setup = none },
    .{ .name = "overview-wide", .w = 150, .h = 30, .setup = none },
    .{ .name = "overview-mono", .mono = true, .setup = none },
    .{ .name = "overview-ascii", .mono = true, .ascii = true, .setup = none },
    .{ .name = "sorted-mem", .setup = struct {
        fn f(p: *Panel) void {
            p.sort = .mem;
        }
    }.f },
    .{ .name = "folded", .setup = struct {
        fn f(p: *Panel) void {
            p.cursor = 1;
            p.toggleFold(1, true);
        }
    }.f },
    .{ .name = "detail", .setup = struct {
        fn f(p: *Panel) void {
            p.view = .detail;
        }
    }.f },
    .{ .name = "detail-wasm", .setup = struct {
        fn f(p: *Panel) void {
            p.cursor = 1;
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
            p.back = .threads;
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
    .{ .name = "search", .setup = struct {
        fn f(p: *Panel) void {
            p.search.set("tid");
            p.cursor = 5;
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
            p.shown = .{};
        }
    }.f },
};

/// The time of the pictures: after the last change of the fixture by
/// less than the time of a stale row, and after each flash.
const shot_now: u64 = 3000;

/// Writes NAME.txt, NAME-light.svg, and NAME-dark.svg of each shot into
/// `dir`.
pub fn writeShots(gpa: std.mem.Allocator, io: std.Io, dir: std.Io.Dir) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try a.create(Panel);
    for (shots) |shot| {
        for ([_]struct { []const u8, tui.Theme, Palette }{ .{ "light", tui.Theme.light, Palette.light }, .{ "dark", tui.Theme.dark, Palette.dark } }, 0..) |t, k| {
            fixture(p, a);
            shot.setup(p);
            var s = try Screen.init(a, shot.w, shot.h);
            draw(p, &s, t[2], shot_now);
            if (shot.mono) for (s.cells) |*c| {
                c.style.fg = null;
                c.style.bg = null;
            };
            if (shot.ascii) for (s.cells) |*c| {
                c.ch = tui.asciiOf(c.ch);
            };
            var out: std.Io.Writer.Allocating = .init(a);
            if (k == 0) {
                try s.plain(&out.writer, false);
                try dir.writeFile(io, .{ .sub_path = try std.fmt.allocPrint(a, "{s}.txt", .{shot.name}), .data = out.written() });
                out.clearRetainingCapacity();
            }
            try s.svg(&out.writer, t[1]);
            try dir.writeFile(io, .{ .sub_path = try std.fmt.allocPrint(a, "{s}-{s}.svg", .{ shot.name, t[0] }), .data = out.written() });
        }
    }
}

test "the panel draws the threads as a tree, the detail, and its states" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try a.create(Panel);
    fixture(p, a);
    var s = try Screen.init(a, 80, 24);
    draw(p, &s, Palette.dark, shot_now);
    var out: std.Io.Writer.Allocating = .init(a);
    try s.plain(&out.writer, false);
    const t = out.written();
    try std.testing.expect(std.mem.startsWith(u8, t, " ● app.tcl  pid 48211  up 12:40"));
    // Sorted by compute: the busiest thread first, the child under main.
    const at2 = std.mem.indexOf(u8, t, "tid0x2").?;
    const at1 = std.mem.indexOf(u8, t, "▾ main").?;
    try std.testing.expect(at2 < at1);
    try std.testing.expect(std.mem.indexOf(u8, t, "├─ interp4") != null);
    try std.testing.expect(std.mem.indexOf(u8, t, "└─ ◆ wasm0") != null);
    // The cursor row has the bar and the soft background.
    const row = std.mem.count(u8, t[0..at2], "\n");
    try std.testing.expectEqual(@as(u21, '┃'), s.at(0, @intCast(row)).?.ch);
    try std.testing.expectEqual(@as(?u24, Palette.dark.sel), s.at(10, @intCast(row)).?.style.bg);

    // Sort by name (s twice from compute), then fold main.
    p.key(keys.Key.ch('s'));
    p.key(keys.Key.ch('s'));
    p.key(keys.Key.sp(.home));
    draw(p, &s, Palette.dark, shot_now);
    out.clearRetainingCapacity();
    try s.plain(&out.writer, false);
    try std.testing.expect(std.mem.indexOf(u8, out.written(), "NAME ▼") != null);
    try std.testing.expectEqual(@as(u32, 1), p.cursor);
    p.cursor = 1;
    p.key(keys.Key.sp(.left));
    draw(p, &s, Palette.dark, shot_now);
    out.clearRetainingCapacity();
    try s.plain(&out.writer, false);
    try std.testing.expect(std.mem.indexOf(u8, out.written(), "▸ main") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.written(), "interp4") == null);

    // A click on the head of MEM sorts by memory; a click on a row moves
    // the cursor, and a second click opens its detail.
    p.mouse(0, cols(80).mem + 1, p.head_y);
    try std.testing.expectEqual(Sort.mem, p.sort);
    draw(p, &s, Palette.dark, shot_now);
    p.mouse(0, 5, p.line_y0);
    const first = p.cursor;
    p.mouse(0, 5, p.line_y0);
    try std.testing.expectEqual(View.detail, p.view);
    try std.testing.expectEqual(first, p.cursor);

    // Pause keeps the view while a new update comes.
    p.key(keys.Key.sp(.escape));
    p.key(keys.Key.ch('p'));
    p.feed(a, "{\"topic\":\"threads\",\"t\":770000,\"nodes\":[],\"gone\":[3]}", 4000);
    try std.testing.expectEqual(@as(usize, 5), p.shown.n);
    try std.testing.expectEqual(@as(usize, 4), p.live.n);
    p.key(keys.Key.ch('p'));
    try std.testing.expectEqual(@as(usize, 4), p.shown.n);

    // A filter with no match.
    p.key(keys.Key.ch('f'));
    for ("gpu") |c| p.key(keys.Key.ch(c));
    p.key(keys.Key.sp(.enter));
    draw(p, &s, Palette.dark, shot_now);
    out.clearRetainingCapacity();
    try s.plain(&out.writer, false);
    try std.testing.expect(std.mem.indexOf(u8, out.written(), "No interpreter matches “gpu”.") != null);
}

test "a value eases toward its sample, and a jump flashes" {
    var d: Data = .{};
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    _ = d.apply(arena.allocator(), "{\"id\":1,\"snapshot\":{\"t\":0,\"hz\":10,\"nodes\":[{\"id\":1,\"kind\":\"interp\",\"name\":\"main\",\"state\":\"busy\",\"units_s\":1000}]}}", 0);
    try std.testing.expectEqual(@as(f64, 1000), d.nodes[0].shown_s);
    _ = d.apply(arena.allocator(), "{\"topic\":\"threads\",\"t\":100,\"nodes\":[{\"id\":1,\"kind\":\"interp\",\"name\":\"main\",\"state\":\"busy\",\"units_s\":3000}],\"gone\":[]}", 100);
    try std.testing.expect(d.nodes[0].flash_until > 100);
    try std.testing.expect(d.ease());
    try std.testing.expect(d.nodes[0].shown_s > 1000 and d.nodes[0].shown_s < 3000);
    var k: usize = 0;
    while (d.ease()) : (k += 1) {}
    try std.testing.expectEqual(@as(f64, 3000), d.nodes[0].shown_s);
    try std.testing.expect(k < 30);
}

test "the mouse reports go to the panel, and the rest stays for the keys" {
    var p: Panel = .{};
    var buf = "a\x1b[<65;3;4Mb\x1b[<0;10;6mc".*;
    const rest = takeMouse(&p, &buf);
    try std.testing.expectEqualStrings("abc", rest);
}

test "the keys of vim move, fold, and search" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try a.create(Panel);
    fixture(p, a);
    var s = try Screen.init(a, 80, 24);
    draw(p, &s, Palette.dark, shot_now);
    // The order by compute: tid0x2, tid0x5, main, interp4, tid0x3.
    p.key(keys.Key.ch('G'));
    try std.testing.expectEqual(@as(u32, 3), p.cursor);
    p.key(keys.Key.ch('g'));
    p.key(keys.Key.ch('g'));
    try std.testing.expectEqual(@as(u32, 2), p.cursor);
    p.key(keys.Key.ch('j'));
    p.key(keys.Key.ch('j'));
    try std.testing.expectEqual(@as(u32, 1), p.cursor);
    // zc folds main, and its child goes out of the rows; zo opens it.
    p.key(keys.Key.ch('z'));
    p.key(keys.Key.ch('c'));
    try std.testing.expect(p.isFolded(1));
    p.key(keys.Key.ch('j'));
    try std.testing.expectEqual(@as(u32, 3), p.cursor);
    p.key(keys.Key.ch('k'));
    p.key(keys.Key.ch('z'));
    p.key(keys.Key.ch('o'));
    try std.testing.expect(!p.isFolded(1));
    p.key(keys.Key.ch('z'));
    p.key(keys.Key.ch('M'));
    try std.testing.expect(p.isFolded(1));
    p.key(keys.Key.ch('z'));
    p.key(keys.Key.ch('R'));
    try std.testing.expect(!p.isFolded(1));
    // Ctrl-d moves half the rows of the last frame.
    p.key(keys.Key.ch('g'));
    p.key(keys.Key.ch('g'));
    p.key(keys.Key.ctl('d'));
    try std.testing.expect(p.cursor != 2);
    // A search moves to its first match as it grows; n and N go on.
    p.key(keys.Key.ch('g'));
    p.key(keys.Key.ch('g'));
    p.key(keys.Key.ch('/'));
    for ("tid") |c| p.key(keys.Key.ch(c));
    p.key(keys.Key.sp(.enter));
    try std.testing.expectEqual(@as(u32, 2), p.cursor);
    p.key(keys.Key.ch('n'));
    try std.testing.expectEqual(@as(u32, 5), p.cursor);
    p.key(keys.Key.ch('n'));
    try std.testing.expectEqual(@as(u32, 3), p.cursor);
    p.key(keys.Key.ch('N'));
    try std.testing.expectEqual(@as(u32, 5), p.cursor);
    // h goes back from a view.
    p.key(keys.Key.sp(.enter));
    try std.testing.expectEqual(View.detail, p.view);
    p.key(keys.Key.ch('h'));
    try std.testing.expectEqual(View.threads, p.view);
}
