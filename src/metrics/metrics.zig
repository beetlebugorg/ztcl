//! Metrics (ztcl#1299): counters, gauges, and histograms with a record
//! that has no lock and no allocation. The file has no Tcl and reads no
//! clock. `docs/dev/metrics.md` has the design and the numbers.
//!
//! A `Registry` has a fixed limit of series and of cells. A cell is a
//! u64. A counter has 1 cell, and a histogram has `Histogram.cells`.
//! Each thread that records joins the registry and gets a `Local`: one
//! block with a copy of each cell, on cache lines of its own. Only the
//! owner writes to a `Local`, so a record is a load, an add, and a
//! store, with no locked instruction. A gauge is one shared cell on a
//! cache line of its own, because the last `set` of any thread gives its
//! value.
//!
//! The lock of the registry covers the table of series, the list of the
//! `Local` blocks, and the cells of the ended threads. `leave` adds the
//! cells of a block to the ended cells under the lock. `snapshot` adds
//! the ended cells and each block under the same lock, so a count is in
//! a snapshot one time.
//!
//! A histogram has buckets of base 2 with `1 << sub_bits` equal parts in
//! each power of 2. A value below `2 << sub_bits` has a bucket of its
//! own. A larger bucket is at most `1 / (1 << sub_bits)` of its lowest
//! value wide, so its middle is at most `1 / (2 << sub_bits)` away from
//! each value in it, as a part of that value.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;

/// The distance between two writers that share no cache line.
const line = std.atomic.cache_line;

pub const Kind = enum { counter, gauge, histogram };

/// The declaration of a metric. The registry copies each text.
pub const Desc = struct {
    /// A letter, then letters, digits, `_`, and `.`.
    name: []const u8,
    /// The unit of the values, such as `ns` or `bytes`.
    unit: []const u8 = "",
    help: []const u8 = "",
    /// The names of the labels: a letter or `_`, then letters, digits,
    /// and `_`.
    labels: []const []const u8 = &.{},
};

pub const Options = struct {
    /// The most series of the registry.
    series: u32 = 256,
    /// The most cells of the counters and the histograms. Each thread
    /// has 8 bytes for each one.
    cells: u32 = 8192,
};

pub const DeclareError = error{
    /// The registry has `Options.series` series.
    SeriesFull,
    /// The registry has too few cells left for the metric.
    CellsFull,
    /// The name has a metric of another kind, unit, or set of labels.
    Mismatch,
    /// The count of label values is not the count of labels.
    LabelCount,
    BadName,
    BadLabel,
    /// A text is longer than its limit.
    TooLong,
} || Allocator.Error;

/// The message of an error of a declaration.
pub fn message(e: DeclareError) []const u8 {
    return switch (e) {
        error.SeriesFull => "the table of metric series is full",
        error.CellsFull => "the registry has no room for the cells of the metric",
        error.Mismatch => "the metric exists with another kind, unit, or set of labels",
        error.LabelCount => "the metric needs one value for each label",
        error.BadName => "a metric name is a letter, then letters, digits, \"_\", and \".\"",
        error.BadLabel => "a label name is a letter or \"_\", then letters, digits, and \"_\", and occurs one time",
        error.TooLong => "a text of the metric is too long",
        error.OutOfMemory => "out of memory",
    };
}

/// The longest name, unit, label name, and label value, in bytes.
pub const max_text = 128;
pub const max_help = 1024;
pub const max_labels = 8;

pub const Counter = struct {
    cell: u32,
};

/// A gauge has one value for all threads. `set` and `add` can run on any
/// thread, with no `Local`.
pub const Gauge = struct {
    shared: *Shared,

    const Shared = struct { v: i64 align(line) = 0 };

    pub inline fn set(g: Gauge, v: i64) void {
        if (builtin.single_threaded) g.shared.v = v else @atomicStore(i64, &g.shared.v, v, .monotonic);
    }

    pub inline fn add(g: Gauge, d: i64) void {
        if (builtin.single_threaded) g.shared.v +%= d else _ = @atomicRmw(i64, &g.shared.v, .Add, d, .monotonic);
    }

    pub inline fn get(g: Gauge) i64 {
        return if (builtin.single_threaded) g.shared.v else @atomicLoad(i64, &g.shared.v, .monotonic);
    }
};

/// A histogram of u64 values. The first cell is the sum of the values,
/// and the buckets follow it.
pub const Histogram = struct {
    cell: u32,

    pub const sub_bits = 3;
    pub const buckets = (65 - sub_bits) << sub_bits;
    pub const cells = 1 + buckets;

    /// The bucket of a value.
    pub inline fn bucketOf(v: u64) u32 {
        const top: u6 = @intCast(63 - @clz(v | (1 << sub_bits)));
        const shift = top - sub_bits;
        return (@as(u32, shift) << sub_bits) + @as(u32, @intCast(v >> shift));
    }

    /// The lowest and the highest value of a bucket.
    pub fn range(b: u32) struct { low: u64, high: u64 } {
        assert(b < buckets);
        if (b < 1 << sub_bits) return .{ .low = b, .high = b };
        const shift: u6 = @intCast((b >> sub_bits) - 1);
        const part: u64 = (b & ((1 << sub_bits) - 1)) | (1 << sub_bits);
        const low = part << shift;
        return .{ .low = low, .high = low + ((@as(u64, 1) << shift) - 1) };
    }

    /// The value that stands for each value of a bucket: its middle.
    pub fn middle(b: u32) u64 {
        const r = range(b);
        return r.low + (r.high - r.low) / 2;
    }
};

/// The cells of one thread. One thread at a time records in it.
pub const Local = struct {
    prev: ?*Local = null,
    next: ?*Local = null,
    len: u32,

    /// The cells start at the first cache line after the fields.
    const cells_at = std.mem.alignForward(usize, @sizeOf(Local), line);

    fn size(n: usize) usize {
        return std.mem.alignForward(usize, cells_at + n * @sizeOf(u64), line);
    }

    fn block(l: *Local) []align(line) u8 {
        const p: [*]align(line) u8 = @ptrCast(@alignCast(l));
        return p[0..size(l.len)];
    }

    inline fn at(l: *Local, i: u32) *u64 {
        assert(i < l.len);
        const p: [*]u8 = @ptrCast(l);
        const c: [*]u64 = @ptrCast(@alignCast(p + cells_at));
        return &c[i];
    }

    /// Only the owner stores in a cell, so the load and the store need
    /// no locked instruction, and a reader gets a full u64.
    inline fn bump(c: *u64, n: u64, comptime order: std.builtin.AtomicOrder) void {
        if (builtin.single_threaded) {
            c.* +%= n;
        } else @atomicStore(u64, c, @atomicLoad(u64, c, .monotonic) +% n, order);
    }

    /// Adds `n` to a counter.
    pub inline fn add(l: *Local, c: Counter, n: u64) void {
        bump(l.at(c.cell), n, .monotonic);
    }

    /// Adds one value to a histogram. The sum goes first, and the store
    /// of the bucket is a release, so a reader that sees the bucket also
    /// sees the sum.
    pub inline fn record(l: *Local, h: Histogram, v: u64) void {
        bump(l.at(h.cell), v, .monotonic);
        bump(l.at(h.cell + 1 + Histogram.bucketOf(v)), 1, .release);
    }

    /// Adds the cells to `out`. It reads from the last cell to the first,
    /// so it reads the buckets of a histogram before the sum.
    fn addTo(l: *Local, out: []u64) void {
        var i: u32 = @intCast(out.len);
        while (i > 0) {
            i -= 1;
            out[i] +%= if (builtin.single_threaded) l.at(i).* else @atomicLoad(u64, l.at(i), .acquire);
        }
    }
};

/// The numbers of the registries, so that `diff` finds snapshots of two
/// registries.
var next_id: std.atomic.Value(usize) = .init(1);

pub const Registry = struct {
    /// The allocator of the table and of each `Local`. It must allow
    /// calls from each thread that joins.
    gpa: Allocator,
    id: usize,
    limits: Options,
    lock: std.atomic.Mutex = .unlocked,
    /// The texts of the metrics, the gauges, and the keys.
    arena: std.heap.ArenaAllocator.State = .{},
    metrics: std.StringHashMapUnmanaged(*const Metric) = .empty,
    /// The series by the key of `seriesKey`, as an index of `series`.
    index: std.StringHashMapUnmanaged(u32) = .empty,
    /// In the order of the declarations. No series goes away.
    series: std.ArrayList(Entry) = .empty,
    cells_used: u32 = 0,
    /// The sums of the cells of the threads that left.
    ended: []u64,
    locals: ?*Local = null,
    snapshots: u64 = 0,

    const Metric = struct { kind: Kind, desc: Desc };
    const Place = union(Kind) { counter: Counter, gauge: Gauge, histogram: Histogram };
    const Entry = struct { metric: *const Metric, values: []const []const u8, place: Place };

    pub fn init(gpa: Allocator, limits: Options) Allocator.Error!Registry {
        const ended = try gpa.alloc(u64, limits.cells);
        @memset(ended, 0);
        return .{ .gpa = gpa, .id = next_id.fetchAdd(1, .monotonic), .limits = limits, .ended = ended };
    }

    /// Frees the registry and the blocks that did not leave. No thread
    /// uses the registry, a `Local`, or a `Gauge` of it after the call.
    pub fn deinit(r: *Registry) void {
        while (r.locals) |l| {
            r.locals = l.next;
            r.gpa.free(l.block());
        }
        r.gpa.free(r.ended);
        r.series.deinit(r.gpa);
        r.index.deinit(r.gpa);
        r.metrics.deinit(r.gpa);
        r.arena.promote(r.gpa).deinit();
        r.* = undefined;
    }

    fn acquire(r: *Registry) void {
        while (!r.lock.tryLock()) std.atomic.spinLoopHint();
    }

    /// Declares a series, or finds the series of an earlier declaration
    /// with the same name and label values.
    pub fn counter(r: *Registry, desc: Desc, values: []const []const u8) DeclareError!Counter {
        return (try r.declare(.counter, desc, values)).counter;
    }

    pub fn gauge(r: *Registry, desc: Desc, values: []const []const u8) DeclareError!Gauge {
        return (try r.declare(.gauge, desc, values)).gauge;
    }

    pub fn histogram(r: *Registry, desc: Desc, values: []const []const u8) DeclareError!Histogram {
        return (try r.declare(.histogram, desc, values)).histogram;
    }

    fn declare(r: *Registry, kind: Kind, desc: Desc, values: []const []const u8) DeclareError!Place {
        try check(desc, values);
        // The longest key has a fixed size, so a lookup allocates nothing.
        var key_buf: [(max_labels + 1) * (max_text + 1)]u8 = undefined;
        const key = seriesKey(&key_buf, desc.name, values);

        r.acquire();
        defer r.lock.unlock();
        const old = r.metrics.get(desc.name);
        if (old) |m| {
            if (m.kind != kind or !std.mem.eql(u8, m.desc.unit, desc.unit) or !sameTexts(m.desc.labels, desc.labels)) return error.Mismatch;
            if (r.index.get(key)) |i| return r.series.items[i].place;
        }
        const need: u32 = switch (kind) {
            .counter => 1,
            .gauge => 0,
            .histogram => Histogram.cells,
        };
        if (r.series.items.len >= r.limits.series) return error.SeriesFull;
        if (need > r.limits.cells - r.cells_used) return error.CellsFull;

        try r.series.ensureUnusedCapacity(r.gpa, 1);
        try r.index.ensureUnusedCapacity(r.gpa, 1);
        try r.metrics.ensureUnusedCapacity(r.gpa, 1);
        var arena = r.arena.promote(r.gpa);
        defer r.arena = arena.state;
        const a = arena.allocator();
        const metric = old orelse m: {
            const m = try a.create(Metric);
            m.* = .{ .kind = kind, .desc = try copyDesc(a, desc) };
            break :m m;
        };
        const place: Place = switch (kind) {
            .counter => .{ .counter = .{ .cell = r.cells_used } },
            .histogram => .{ .histogram = .{ .cell = r.cells_used } },
            .gauge => g: {
                const s = try a.create(Gauge.Shared);
                s.* = .{};
                break :g .{ .gauge = .{ .shared = s } };
            },
        };
        const entry: Entry = .{ .metric = metric, .values = try copyTexts(a, values), .place = place };
        const own_key = try a.dupe(u8, key);
        // No step after this line fails.
        if (old == null) r.metrics.putAssumeCapacity(metric.desc.name, metric);
        r.index.putAssumeCapacity(own_key, @intCast(r.series.items.len));
        r.series.appendAssumeCapacity(entry);
        r.cells_used += need;
        return place;
    }

    /// Gives the calling thread its cells. `leave` ends them.
    pub fn join(r: *Registry) Allocator.Error!*Local {
        const mem = try r.gpa.alignedAlloc(u8, .fromByteUnits(line), Local.size(r.limits.cells));
        @memset(mem, 0);
        const l: *Local = @ptrCast(mem.ptr);
        l.* = .{ .len = r.limits.cells };
        r.acquire();
        defer r.lock.unlock();
        l.next = r.locals;
        if (r.locals) |n| n.prev = l;
        r.locals = l;
        return l;
    }

    /// Keeps the counts of `l` in the registry and frees it. The owner
    /// calls it before its thread ends, or another thread after a join of
    /// the owner.
    pub fn leave(r: *Registry, l: *Local) void {
        {
            r.acquire();
            defer r.lock.unlock();
            l.addTo(r.ended[0..r.cells_used]);
            if (l.next) |n| n.prev = l.prev;
            if (l.prev) |p| p.next = l.next else r.locals = l.next;
        }
        r.gpa.free(l.block());
    }

    /// A copy of each series, from any thread. The copy has its own
    /// memory and can outlive the registry.
    pub fn snapshot(r: *Registry, gpa: Allocator) Allocator.Error!Snapshot {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        errdefer arena.deinit();
        const a = arena.allocator();
        r.acquire();
        defer r.lock.unlock();
        const sums = try a.dupe(u64, r.ended[0..r.cells_used]);
        const out = try a.alloc(Series, r.series.items.len);
        var last: ?*const Metric = null;
        var desc: Desc = undefined;
        for (r.series.items, out) |e, *s| {
            // The series of one metric often follow each other, and they
            // share one copy of the texts.
            if (last != e.metric) desc = try copyDesc(a, e.metric.desc);
            last = e.metric;
            s.* = .{ .desc = desc, .values = try copyTexts(a, e.values), .value = undefined };
        }
        var l = r.locals;
        while (l) |x| : (l = x.next) x.addTo(sums);
        for (r.series.items, out) |e, *s| s.value = switch (e.place) {
            .counter => |c| .{ .counter = sums[c.cell] },
            .gauge => |g| .{ .gauge = g.get() },
            .histogram => |h| .{ .histogram = .{ .sum = sums[h.cell], .buckets = sums[h.cell + 1 ..][0..Histogram.buckets] } },
        };
        r.snapshots += 1;
        return .{ .arena = arena.state, .gpa = gpa, .registry = r.id, .number = r.snapshots, .series = out };
    }
};

/// The buckets of a histogram at the time of a snapshot, or their change.
pub const Distribution = struct {
    /// The sum of the values, modulo 2^64.
    sum: u64,
    buckets: *const [Histogram.buckets]u64,

    pub fn count(d: Distribution) u64 {
        var n: u64 = 0;
        for (d.buckets) |b| n +%= b;
        return n;
    }

    /// The value at the nearest rank of `q`, from 0 to 1, or null with no
    /// value. The error is at most 1 / (2 << Histogram.sub_bits) of the
    /// true value.
    pub fn quantile(d: Distribution, q: f64) ?u64 {
        const n = d.count();
        if (n == 0) return null;
        const want = @ceil(std.math.clamp(q, 0, 1) * @as(f64, @floatFromInt(n)));
        const rank = std.math.clamp(std.math.lossyCast(u64, want), 1, n);
        var seen: u64 = 0;
        for (d.buckets, 0..) |b, i| {
            seen += b;
            if (seen >= rank) return Histogram.middle(@intCast(i));
        }
        unreachable;
    }
};

pub const Series = struct {
    desc: Desc,
    /// The value of each label of `desc.labels`.
    values: []const []const u8,
    value: union(Kind) { counter: u64, gauge: i64, histogram: Distribution },
};

pub const Snapshot = struct {
    arena: std.heap.ArenaAllocator.State,
    gpa: Allocator,
    registry: usize,
    /// The count of snapshots of the registry, with this one.
    number: u64,
    /// In the order of the declarations.
    series: []const Series,

    pub fn deinit(s: *Snapshot) void {
        s.arena.promote(s.gpa).deinit();
        s.* = undefined;
    }

    pub fn find(s: *const Snapshot, name: []const u8, values: []const []const u8) ?*const Series {
        for (s.series) |*x| {
            if (std.mem.eql(u8, x.desc.name, name) and sameTexts(x.values, values)) return x;
        }
        return null;
    }
};

pub const DiffError = error{
    /// The snapshots come from two registries, or `b` is older than `a`.
    NotLater,
} || Allocator.Error;

/// The change from snapshot `a` to the later snapshot `b`. A counter and
/// a histogram get the counts between the two, and a gauge keeps its
/// value in `b`. A series that is new in `b` keeps its full counts.
pub fn diff(gpa: Allocator, a: *const Snapshot, b: *const Snapshot) DiffError!Snapshot {
    if (a.registry != b.registry or a.number > b.number) return error.NotLater;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    errdefer arena.deinit();
    const al = arena.allocator();
    const out = try al.alloc(Series, b.series.len);
    for (b.series, out, 0..) |now, *s, i| {
        s.* = .{ .desc = try copyDesc(al, now.desc), .values = try copyTexts(al, now.values), .value = now.value };
        // No series goes away, so the series `i` of `a` is the same one.
        const before: ?*const Series = if (i < a.series.len) &a.series[i] else null;
        switch (now.value) {
            .counter => |n| if (before) |x| {
                s.value = .{ .counter = n -% x.value.counter };
            },
            .gauge => {},
            .histogram => |h| {
                const bs = try al.create([Histogram.buckets]u64);
                bs.* = h.buckets.*;
                var sum = h.sum;
                if (before) |x| {
                    for (bs, x.value.histogram.buckets) |*p, q| p.* -%= q;
                    sum -%= x.value.histogram.sum;
                }
                s.value = .{ .histogram = .{ .sum = sum, .buckets = bs } };
            },
        }
    }
    return .{ .arena = arena.state, .gpa = gpa, .registry = b.registry, .number = b.number, .series = out };
}

// ---- The texts ----

fn check(desc: Desc, values: []const []const u8) DeclareError!void {
    if (desc.name.len > max_text or desc.unit.len > max_text or desc.help.len > max_help) return error.TooLong;
    if (!isName(desc.name, false)) return error.BadName;
    if (desc.labels.len > max_labels) return error.TooLong;
    if (values.len != desc.labels.len) return error.LabelCount;
    for (desc.labels, values, 0..) |k, v, i| {
        if (k.len > max_text or v.len > max_text) return error.TooLong;
        if (!isName(k, true)) return error.BadLabel;
        for (desc.labels[0..i]) |other| if (std.mem.eql(u8, k, other)) return error.BadLabel;
    }
}

fn isName(s: []const u8, label: bool) bool {
    if (s.len == 0) return false;
    for (s, 0..) |c, i| {
        const ok = std.ascii.isAlphabetic(c) or (label and c == '_') or
            (i > 0 and (std.ascii.isDigit(c) or c == '_' or (!label and c == '.')));
        if (!ok) return false;
    }
    return true;
}

/// The name and the label values, each after its length.
fn seriesKey(buf: []u8, name: []const u8, values: []const []const u8) []const u8 {
    comptime assert(max_text <= std.math.maxInt(u8));
    var n: usize = 0;
    for (0..values.len + 1) |i| {
        const s = if (i == 0) name else values[i - 1];
        buf[n] = @intCast(s.len);
        @memcpy(buf[n + 1 ..][0..s.len], s);
        n += 1 + s.len;
    }
    return buf[0..n];
}

fn sameTexts(a: []const []const u8, b: []const []const u8) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| if (!std.mem.eql(u8, x, y)) return false;
    return true;
}

fn copyTexts(a: Allocator, list: []const []const u8) Allocator.Error![]const []const u8 {
    const out = try a.alloc([]const u8, list.len);
    for (list, out) |s, *o| o.* = try a.dupe(u8, s);
    return out;
}

fn copyDesc(a: Allocator, d: Desc) Allocator.Error!Desc {
    return .{
        .name = try a.dupe(u8, d.name),
        .unit = try a.dupe(u8, d.unit),
        .help = try a.dupe(u8, d.help),
        .labels = try copyTexts(a, d.labels),
    };
}
