//! A reset that keeps the commands: a copying collection of the arena.
//!
//! `run` copies all state that a script can reach to a new arena, and
//! then frees the old arena. The state is the commands, the procs, the
//! namespaces, the point programs, the global and namespace variables,
//! and the values of the embedder in `roots`. The caches and the
//! compiled forms stay behind. A proc compiles again at its next call.
//! The probes of `ztcl::probe` and their records stay: the probes move
//! to the new arena, and each attaches to the copy of its target.
//!
//! The walk uses a work list, so a deep list uses no native stack. A map
//! from each old list object to its copy keeps shared lists shared.
//! Strings copy last: the walk records each string field, sorts the
//! byte ranges, and merges the ranges that overlap. Each merged range
//! copies once, so the copy of the strings is never larger than the
//! original bytes.
//!
//! The copy goes to a new arena before any state changes. After an
//! error, the interpreter and the roots stay as they were.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("interp/interp.zig");
const value = @import("value.zig");
const ns = @import("ns.zig");
const point = @import("point.zig");
const Allocator = std.mem.Allocator;
const Heap = @import("heap.zig").Heap;
const Value = value.Value;
const Interp = interp.Interp;
const Var = interp.Var;

pub const Error = error{
    OutOfMemory,
    /// A script is running. Call `compact` between evaluations.
    InterpBusy,
};

pub const Options = struct {
    /// What happens to the global and namespace variables.
    vars: enum { keep, clear } = .keep,
};

/// Copies reachable state to the arena `a`. `temp` holds the work lists.
pub const Copier = struct {
    a: Allocator,
    temp: Allocator,
    /// The element links that the copy has.
    elem_links: u32 = 0,
    /// The live element links, in the new heap.
    links: std.ArrayListUnmanaged(*interp.ElemLink) = .empty,
    lists: std.AutoHashMapUnmanaged(*value.ListObj, *value.ListObj) = .empty,
    /// Each tensor and each block of elements has one copy, so a value
    /// that is in many places and the views of `reshape` stay shared.
    tensors: std.AutoHashMapUnmanaged(*value.Tensor, *value.Tensor) = .empty,
    tensor_data: std.AutoHashMapUnmanaged([*]u8, []u8) = .empty,
    /// Each long integer has one copy too. Its text stays behind.
    bigs: std.AutoHashMapUnmanaged(*value.Bigint, *value.Bigint) = .empty,
    cells: std.AutoHashMapUnmanaged(*Var, *Var) = .empty,
    commands: std.AutoHashMapUnmanaged(*interp.Command, *interp.Command) = .empty,
    /// The copy of each proc, for the probes. A proc that two commands
    /// share has the copy of its first command here.
    procs: std.AutoHashMapUnmanaged(*interp.Proc, *interp.Proc) = .empty,
    list_work: std.ArrayList(*value.ListObj) = .empty,
    cell_work: std.ArrayList(CellJob) = .empty,
    fixups: std.ArrayList(*[]const u8) = .empty,

    const CellJob = struct { old: *Var, new: *Var };

    /// Records a string field. `finish` points it at the new bytes.
    pub fn text(c: *Copier, p: *[]const u8) Allocator.Error!void {
        try c.fixups.append(c.temp, p);
    }

    /// Makes the value at `p` refer to copies in the new arena.
    pub fn val(c: *Copier, p: *Value) Allocator.Error!void {
        switch (p.*) {
            .str => try c.text(&p.str),
            .list => |l| p.* = .{ .list = .{ .obj = try c.listObj(l.obj), .len = l.len } },
            .tensor => |t| p.* = .{ .tensor = try c.tensor(t) },
            .bytes => |b| p.* = try value.newBytes(c.a, try c.a.dupe(u8, b.data)),
            .series => |sr| {
                const n = try c.a.create(value.Series);
                n.* = sr.*;
                if (sr.list) |l| n.list = .{ .obj = try c.listObj(l.obj), .len = l.len };
                p.* = .{ .series = n };
            },
            .big => |b| {
                if (c.bigs.get(b)) |n| {
                    p.* = .{ .big = n };
                    return;
                }
                const n = try c.a.create(value.Bigint);
                const bytes = try c.a.dupe(u8, std.mem.sliceAsBytes(b.limbs));
                n.* = .{ .limbs = std.mem.bytesAsSlice(std.math.big.Limb, bytes), .positive = b.positive, .heap = b.heap };
                try c.bigs.put(c.temp, b, n);
                p.* = .{ .big = n };
            },
            .int, .double => {},
        }
    }

    fn tensor(c: *Copier, old: *value.Tensor) Allocator.Error!*value.Tensor {
        const gop = try c.tensors.getOrPut(c.temp, old);
        if (gop.found_existing) return gop.value_ptr.*;
        if (old.dev != null) {
            // A tensor on the GPU comes to the new arena as a tensor on
            // the host. The sweep then frees its buffer.
            const n = value.tensor.create(c.a, old.dtype, old.dims()) catch return error.OutOfMemory;
            @memcpy(n.bytes(), try value.tensor.hostBytes(old, c.a));
            gop.value_ptr.* = n;
            return n;
        }
        const dop = try c.tensor_data.getOrPut(c.temp, old.data);
        var n: *value.Tensor = undefined;
        // Two tensors on one block of `tv.Room` have one data address and
        // two counts, so only a tensor that fits the copy shares it.
        if (dop.found_existing and dop.value_ptr.len >= old.bytes().len) {
            const shared: value.Tensor = .{ .dtype = old.dtype, .rank = 0, .shape = @splat(0), .count = old.count, .data = dop.value_ptr.ptr };
            n = try value.tensor.view(c.a, &shared, old.dims());
        } else {
            n = value.tensor.create(c.a, old.dtype, old.dims()) catch return error.OutOfMemory;
            @memcpy(n.bytes(), old.bytes());
            dop.value_ptr.* = n.data[0..old.bytes().len];
        }
        gop.value_ptr.* = n;
        return n;
    }

    /// A copy of a slice of values, with each value copied.
    pub fn vals(c: *Copier, items: []const Value) Allocator.Error![]const Value {
        const out = try c.a.dupe(Value, items);
        for (out) |*v| try c.val(v);
        return out;
    }

    fn listObj(c: *Copier, old: *value.ListObj) Allocator.Error!*value.ListObj {
        const gop = try c.lists.getOrPut(c.temp, old);
        if (gop.found_existing) return gop.value_ptr.*;
        const obj = try c.a.create(value.ListObj);
        obj.* = .{
            .buf = try c.a.dupe(Value, old.buf[0..old.used]),
            .used = old.used,
            .dict_len = old.dict_len,
            .own_stamp = old.own_stamp,
        };
        gop.value_ptr.* = obj;
        try c.list_work.append(c.temp, obj);
        return obj;
    }

    /// A copy of the array `m` in a new box, with its default.
    fn array(c: *Copier, m: *interp.ArrayMap) Allocator.Error!*interp.ArrayMap {
        const map = try interp.newArray(c.a);
        try map.ensureTotalCapacity(c.a, m.count());
        for (m.keys(), m.values()) |k, v| map.putAssumeCapacity(k, v);
        for (map.keys()) |*k| try c.text(k);
        for (map.values()) |*v| try c.val(v);
        const d = interp.arrayDefault(map);
        d.* = interp.arrayDefault(m).*;
        if (d.*) |*v| try c.val(v);
        return map;
    }

    fn cell(c: *Copier, old: *Var) Allocator.Error!*Var {
        const gop = try c.cells.getOrPut(c.temp, old);
        if (gop.found_existing) return gop.value_ptr.*;
        const new = try c.a.create(Var);
        new.* = .{};
        gop.value_ptr.* = new;
        try c.cell_work.append(c.temp, .{ .old = old, .new = new });
        return new;
    }

    fn copyCell(c: *Copier, job: CellJob) Allocator.Error!void {
        switch (job.old.v) {
            .undef => {},
            .dead => |d| job.new.v = .{ .dead = d },
            .val => |v| {
                job.new.v = .{ .val = v };
                try c.val(&job.new.v.val);
            },
            .owned => |v| {
                job.new.v = .{ .val = v };
                try c.val(&job.new.v.val);
            },
            .link => |t| job.new.v = .{ .link = try c.cell(t) },
            .elem => |e| {
                const link = try c.a.create(interp.ElemLink);
                link.* = e.*;
                link.array = try c.cell(e.array);
                try c.text(&link.name);
                try c.text(&link.index);
                job.new.v = .{ .elem = link };
                c.elem_links += 1;
                if (!link.dead) try c.links.append(c.a, link);
            },
            // A compact drops the traces and keeps the value.
            .traced => |t| if (t.precision) {
                const copy = try c.a.create(@import("trace.zig").Traced);
                // The value moves with the heap. The script traces go
                // away, as for each other variable.
                copy.* = .{ .inner = t.inner, .precision = true, .prec = t.prec, .from_parent = t.from_parent };
                switch (copy.inner) {
                    .val => |*v| try c.val(v),
                    .undef => {},
                    // Each array command on this name fails, and a test
                    // checks that. The default value is the safe result.
                    .arr => copy.inner = .{ .val = .{ .int = 0 } },
                }
                job.new.v = .{ .traced = copy };
            } else if (t.constant and t.inner == .val) {
                // A constant of `const` stays a constant.
                const copy = try c.a.create(@import("trace.zig").Traced);
                copy.* = .{ .inner = t.inner, .constant = true, .counted = false };
                try c.val(&copy.inner.val);
                job.new.v = .{ .traced = copy };
            } else switch (t.inner) {
                .undef => {},
                .val => |v| {
                    job.new.v = .{ .val = v };
                    try c.val(&job.new.v.val);
                },
                .arr => |m| {
                    const map = try c.array(m);
                    job.new.v = .{ .arr = map };
                },
            },
            .arr => |m| {
                const map = try c.array(m);
                job.new.v = .{ .arr = map };
            },
        }
    }

    fn command(c: *Copier, old: *interp.Command) Allocator.Error!*interp.Command {
        const gop = try c.commands.getOrPut(c.temp, old);
        if (gop.found_existing) return gop.value_ptr.*;
        const new = try c.a.create(interp.Command);
        gop.value_ptr.* = new;
        new.* = old.*;
        // A compact drops the traces, so the wrapper goes away.
        new.traces = null;
        if (old.traces) |t| if (t.orig) |orig| {
            new.impl = orig;
        };
        try c.text(&new.name);
        switch (new.impl) {
            .proc => |p| new.impl = .{ .proc = try c.proc(p) },
            .native => |f| if (ns.isEnsemble(f)) {
                new.ctx = try ns.copyEnsemble(c, old.ctx.?);
            },
        }
        return new;
    }

    fn proc(c: *Copier, old: *interp.Proc) Allocator.Error!*interp.Proc {
        const new = try c.a.create(interp.Proc);
        const first = try c.procs.getOrPut(c.temp, old);
        if (!first.found_existing) first.value_ptr.* = new;
        new.* = old.*;
        new.script = null;
        new.code = null;
        const params = try c.a.dupe(interp.Param, old.params);
        for (params) |*p| {
            try c.text(&p.name);
            if (p.default != null) try c.val(&p.default.?);
        }
        new.params = params;
        try c.val(&new.body);
        try c.val(&new.params_text);
        try c.text(&new.ns);
        return new;
    }

    /// Runs the work lists until they are empty.
    fn drain(c: *Copier) Allocator.Error!void {
        while (true) {
            if (c.list_work.pop()) |obj| {
                for (obj.buf) |*v| try c.val(v);
            } else if (c.cell_work.pop()) |job| {
                try c.copyCell(job);
            } else return;
        }
    }

    const Span = struct {
        start: usize,
        end: usize,
        base: [*]u8 = undefined,

        fn less(_: void, x: Span, y: Span) bool {
            return x.start < y.start;
        }
    };

    /// Copies the bytes of all recorded strings, one time for each
    /// merged range, and updates the fields.
    fn finish(c: *Copier) Allocator.Error!void {
        var spans = try c.temp.alloc(Span, c.fixups.items.len);
        var n: usize = 0;
        for (c.fixups.items) |p| {
            if (p.len == 0) continue;
            const start = @intFromPtr(p.ptr);
            spans[n] = .{ .start = start, .end = start + p.len };
            n += 1;
        }
        spans = spans[0..n];
        std.mem.sort(Span, spans, {}, Span.less);
        var m: usize = 0;
        for (spans) |s| {
            if (m > 0 and s.start <= spans[m - 1].end) {
                spans[m - 1].end = @max(spans[m - 1].end, s.end);
            } else {
                spans[m] = s;
                m += 1;
            }
        }
        spans = spans[0..m];
        for (spans) |*s| {
            const src: [*]const u8 = @ptrFromInt(s.start);
            const bytes = try c.a.dupe(u8, src[0 .. s.end - s.start]);
            s.base = bytes.ptr;
        }
        for (c.fixups.items) |p| {
            if (p.len == 0) {
                p.* = "";
                continue;
            }
            const start = @intFromPtr(p.ptr);
            var lo: usize = 0;
            var hi: usize = spans.len;
            while (hi - lo > 1) {
                const mid = lo + (hi - lo) / 2;
                if (spans[mid].start <= start) lo = mid else hi = mid;
            }
            p.* = spans[lo].base[start - spans[lo].start ..][0..p.len];
        }
    }
};

/// A copy of the record of a namespace, with its exports, its path, and
/// its unknown handler in the new heap, at `rec`, which stays in place
/// until `Copier.finish`. The caller sets the parent.
fn copyNsRecord(c: *Copier, a: Allocator, rec: *ns.Namespace, old: *const ns.Namespace) Allocator.Error!void {
    rec.* = .{ .name = old.name, .parent = null, .mark = old.mark };
    if (old.path) |path| {
        const items = try a.dupe([]const u8, path);
        for (items) |*s| try c.text(s);
        rec.path = items;
    }
    const om = old.more orelse return;
    const m = try a.create(ns.NsMore);
    m.* = .{};
    rec.more = m;
    if (om.exports.items.len > 0) {
        m.exports = .fromOwnedSlice(try a.dupe([]const u8, om.exports.items));
        for (m.exports.items) |*s| try c.text(s);
    }
    m.unknown = om.unknown;
    if (m.unknown) |*u| try c.val(u);
}

/// See the comment at the top of the file. `roots` are values of the
/// embedder that stay valid: each gets its new address. Any other value
/// from before the call is invalid after it. `it.result` becomes empty.
pub fn run(it: *Interp, roots: []Value, opts: Options) Error!void {
    it.dropElem();
    // A suspended coroutine has pointers on its native stack. The state of
    // TclOO has no copy routine, so an interpreter with objects stays.
    if (it.frame != &it.global or it.nest != 0 or it.depth != 0 or it.coro_count != 0 or it.children.count() != 0 or it.capabilities & ~@backingInt(interp.Capability.clock) != 0 or it.oo != null or it.commands.base != null) return error.InterpBusy;

    // The copy makes each Code again, so the machine code goes.
    @import("jit.zig").flush(it);
    var next = Heap.init(it.heap.backing);
    errdefer next.deinit();
    var temp_arena = std.heap.ArenaAllocator.init(it.counter.child);
    defer temp_arena.deinit();
    const a = next.allocator();
    const temp = temp_arena.allocator();
    var c: Copier = .{ .a = a, .temp = temp };

    var commands: @TypeOf(it.commands) = .empty;
    try commands.ensureTotalCapacity(a, it.commands.count());
    // The stored keys, each with its leading "::".
    var cit = it.commands.map.iterator();
    while (cit.next()) |e| {
        const gop = commands.getOrPutAssumeCapacity(e.key_ptr.*);
        gop.value_ptr.* = try c.command(e.value_ptr.*);
        try c.text(@constCast(gop.key_ptr));
    }

    // The records of the namespaces, in the same order. A parent comes
    // from the new table by its name.
    var namespaces: @TypeOf(it.spaces.names) = .empty;
    try namespaces.ensureTotalCapacity(a, it.spaces.names.count());
    for (it.spaces.names.keys(), it.spaces.names.values()) |k, old| {
        const rec = try a.create(ns.Namespace);
        try copyNsRecord(&c, a, rec, old);
        namespaces.putAssumeCapacity(k, rec);
    }
    for (namespaces.keys(), namespaces.values()) |*k, rec| {
        try c.text(k);
        try c.text(&rec.name);
    }
    var global_ns: ns.Namespace = undefined;
    try copyNsRecord(&c, a, &global_ns, &it.spaces.global);

    var declared: @TypeOf(it.declared) = .empty;
    try declared.ensureTotalCapacity(a, it.declared.count());
    for (it.declared.keys()) |k| declared.putAssumeCapacity(k, {});
    for (declared.keys()) |*k| try c.text(k);

    var import_from: @TypeOf(it.import_from) = .empty;
    try import_from.ensureTotalCapacity(a, it.import_from.count());
    var iit = it.import_from.iterator();
    while (iit.next()) |e| {
        const gop = import_from.getOrPutAssumeCapacity(e.key_ptr.*);
        gop.value_ptr.* = e.value_ptr.*;
        try c.text(@constCast(gop.key_ptr));
        try c.text(gop.value_ptr);
    }

    // The execution hooks stay: the package that made a hook still has it.
    var hooks: @TypeOf(it.traces.hooks) = .empty;
    try hooks.ensureTotalCapacity(a, it.traces.hooks.items.len);
    for (it.traces.hooks.items) |h| {
        const n = try a.create(@import("trace.zig").ExecHook);
        n.* = h.*;
        try c.text(&n.cmd);
        // A command value of a C package moves with the heap. Its data is
        // the id of the C command, outside the heap.
        if (h.target) |t| {
            const x = try a.create(@import("interp/interp.zig").Command);
            x.* = t.*;
            n.target = x;
        }
        hooks.appendAssumeCapacity(n);
    }

    var globals: @TypeOf(it.global.vars) = .empty;
    if (opts.vars == .keep) {
        try globals.ensureTotalCapacity(a, it.global.vars.items.len);
        for (it.global.vars.items) |e| globals.appendAssumeCapacity(.{ .name = e.name, .cell = try c.cell(e.cell) });
        for (globals.items) |*e| try c.text(&e.name);
    }

    var error_code = it.err.code;
    try c.val(&error_code);
    // The name of the system encoding of a child or of `encoding system`
    // is in the arena.
    var sys_encoding = it.sys_encoding;
    try c.text(&sys_encoding);

    // The catalogs of msgcat and the zone of `clock configure`, with the
    // capability `clock` (on by default, ztcl#2556). The zone cache is
    // made again at the next use.
    var locales: @TypeOf(it.clock.locales) = .empty;
    {
        try locales.ensureTotalCapacity(a, it.clock.locales.count());
        var lit = it.clock.locales.iterator();
        while (lit.next()) |e| {
            var inner: @TypeOf(e.value_ptr.*) = .empty;
            try inner.ensureTotalCapacity(a, e.value_ptr.count());
            var kit = e.value_ptr.iterator();
            while (kit.next()) |m| {
                const gop = inner.getOrPutAssumeCapacity(m.key_ptr.*);
                gop.value_ptr.* = m.value_ptr.*;
                try c.text(@constCast(gop.key_ptr));
                try c.val(gop.value_ptr);
            }
            const gop = locales.getOrPutAssumeCapacity(e.key_ptr.*);
            gop.value_ptr.* = inner;
            try c.text(@constCast(gop.key_ptr));
        }
    }
    var setup_tz = it.clock.setup_tz;
    try c.text(&setup_tz);

    // The table of `package`: the small `package` of a build with modules
    // and the package msgcat of `clock` fill it in a new interpreter.
    const Pkg = @import("pkg.zig").Pkg;
    var pkgs: @TypeOf(it.pkg.table) = .empty;
    try pkgs.ensureTotalCapacity(a, it.pkg.table.count());
    for (it.pkg.table.keys(), it.pkg.table.values()) |k, old| {
        const n = try a.create(Pkg);
        n.* = .{ .version = old.version, .loading = old.loading, .from = old.from };
        if (n.version) |*v| try c.text(v);
        if (n.loading) |*v| try c.text(v);
        if (n.from) |*v| try c.text(v);
        try n.needed.ensureTotalCapacity(a, old.needed.items.len);
        for (old.needed.items) |pair| {
            const e = n.needed.addOneAssumeCapacity();
            e.* = pair;
            try c.val(&e[0]);
            try c.val(&e[1]);
        }
        try n.files.ensureTotalCapacity(a, old.files.items.len);
        for (old.files.items) |f| {
            const e = n.files.addOneAssumeCapacity();
            e.* = f;
            try c.val(e);
        }
        pkgs.putAssumeCapacity(k, n);
    }
    for (pkgs.keys()) |*k| try c.text(k);
    var pkg_unknown = it.pkg.unknown;
    if (pkg_unknown) |*u| try c.val(u);

    const new_roots = try temp.dupe(Value, roots);
    for (new_roots) |*v| try c.val(v);

    var programs: @TypeOf(@as(point.State, undefined).programs) = .empty;
    if (it.points) |s| programs = try point.copyPrograms(s, &c);

    var probes: ?*@import("probe.zig").State = null;
    if (comptime @import("probe.zig").enabled) {
        if (it.traces.probes) |s| probes = try @import("probe.zig").copyState(s, &c);
    }
    errdefer if (probes) |s| s.bases.deinit(s.gpa);

    try c.drain();
    try c.finish();

    // The copy is complete. No step below can fail before the swap.
    @memcpy(roots, new_roots);
    if (it.points) |s| s.programs = programs;
    if (comptime @import("probe.zig").enabled) {
        if (it.traces.probes) |s| s.bases.deinit(s.gpa);
        it.traces.probes = probes;
    }
    it.commands = commands;
    it.sys_encoding = sys_encoding;
    it.pkg.table = pkgs;
    it.pkg.unknown = pkg_unknown;
    it.pkg.loads = .empty;
    it.clock.locales = locales;
    it.clock.zones = .empty;
    it.clock.setup_tz = setup_tz;
    it.spaces.names = namespaces;
    for (namespaces.values()) |rec| {
        const at = std.mem.lastIndexOf(u8, rec.name, "::") orelse {
            rec.parent = &it.spaces.global;
            continue;
        };
        rec.parent = namespaces.get(rec.name[0..at]);
    }
    it.spaces.global = global_ns;
    it.declared = declared;
    var dying: @TypeOf(it.spaces.dying) = .empty;
    for (it.spaces.dying.items) |d| try dying.append(a, .{ .name = try a.dupe(u8, d.name) });
    it.spaces.dying = dying;
    if (it.spaces.hidden.len > 0) it.spaces.hidden = try a.dupe(u8, it.spaces.hidden);
    it.script_name = "";
    it.re_memo = .empty;
    it.re_bits = .empty;
    it.re_dirty = .empty;
    it.coro_stacks = .empty;
    it.coro_spaces = .empty;
    it.coro_new = .empty;
    // The address of each held value changes, and the embedder has only
    // the old one. A value that must stay goes in `roots`.
    it.held.clear();
    // Pending tail call words point into the old heap.
    it.tail_words = null;
    it.pending_during = null;
    it.last_during = null;
    it.last_info = Value.empty;
    it.import_from = import_from;
    it.traces.hooks = hooks;
    it.searches = .empty;
    it.traces.vars = c.elem_links;
    it.elem_list = c.links;
    if (opts.vars != .keep) {
        it.precision = 0;
        value.precision = 0;
    }
    it.global.vars = globals;
    // The index of the members of the namespaces names the old heap.
    it.spaces.index.invalidate();
    it.global.index = .empty;
    it.global.indexed = 0;
    it.err.code = error_code;
    it.result = Value.empty;
    it.err.info = .empty;
    it.err.active = false;
    it.err.skip_info = false;
    it.err.opts = &.{};
    it.endEvaluation();
    it.setNs("");
    it.global.argv = &.{};
    it.free_vars = null;
    it.free_frames = null;
    it.freeCaches();
    if (it.caches.list) |lc| lc.* = .{};
    if (it.caches.fixed) |f| {
        f.subst = .{};
        f.regex = @splat(.{});
    }
    it.chunks = .empty;
    it.chunk = 0;
    it.top = 0;
    it.tails = @splat(.{});
    @import("proctmpl.zig").forget(it);
    it.next_tail = 0;
    it.epoch +%= 1;
    const old = it.own_heap.?.*;
    next.stress = old.stress;
    next.stress_alloc = old.stress_alloc;
    next.collections = old.collections;
    it.own_heap.?.* = next;
    it.setRoots();
    var dead = old;
    dead.deinit();
    it.counter.releaseSpare();
    if (comptime @import("probe.zig").enabled) @import("probe.zig").attachAll(it);
    // The counts of the links name the old cells: count them again in
    // the new heap. With no new count, an unset keeps each global entry.
    it.var_links = .empty;
    it.var_link_zeros = 0;
    it.countLinks() catch {
        it.var_links_lost = true;
    };

    if (opts.vars == .clear) {
        const steps = it.compute_limit;
        defer it.compute_limit = steps;
        try it.startVars();
    }
}
