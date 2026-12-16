//! The JIT compiler: the state of one interpreter, its options, and its
//! counts.
//!
//! The JIT is off by default. An embedder turns it on with
//! `Interp.enableJit`. A script cannot turn it on or see it. Each
//! interpreter has its own state, and a child gets a state only when its
//! parent has one.
//!
//! All memory of the JIT comes from the allocator of the embedder
//! (`counter.child`), outside the heap of the scripts. So `memUsed` and
//! the memory limit of a script do not change when the JIT is on.
//!
//! A `Code` points to its compiled function only through a generation
//! number. `flush` gets a new number, so a `Code` that outlives a flush
//! runs in the interpreter and is never compiled with stale data.
//!
//! The stress modes (`Options.stress`) force the rare paths. Each one
//! keeps the output of a script:
//!
//! - 1: the allocations of the compiler fail in turn. Compile k fails
//!   its allocation `fail_from + k - 1`. After a compile with no failure,
//!   the count starts again. A compile of tier 2 counts as a compile.
//! - 2: each second copy to the executable region fails.
//! - 4: a checksum of each function is taken after the copy and checked
//!   at each `enter` and at `flush`. A difference ends the process. The
//!   code of a tier 2 loop has its own checksum, and `tier_up` and
//!   `flush` check it.
//! - 8: each `enter` runs one instruction with its helper first, then
//!   enters the machine code at the next address. So each reachable
//!   address is an entry. An entry check that fails there ends the
//!   process, because the depth of the verifier and of the compiler
//!   then differ.
//! - 16: the JIT memory limit is 64 KiB.
//!
//! The code of `ztcl build --aot` (docs/dev/aot-tasks/, task 06) is in
//! the code region of the runtime (`jit/aotregion.zig`), and the table of
//! the payload (`jit/aot.zig`) indexes it. `loadAot` reads the table at
//! start, and keeps it only when its layout record is the record of the
//! probe of this process and the hash of the code in the region is the
//! hash of the table. `useAot` gives an interpreter the table. At the
//! first call of a `Code` that is no named code, `prepare` looks up the
//! hash of its bytecode in the table. A match gives a `Fn` whose code is
//! in the region: no copy, no tier 2, and only its record counts toward
//! the JIT memory limit. A state with `no_region` uses only the table and
//! maps no executable memory, so it needs no `mem.selfTest`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const options = @import("build_options");
const interp = @import("interp.zig");

const Allocator = std.mem.Allocator;
const Interp = interp.Interp;
const vm = @import("vm.zig");
const Value = @import("value.zig").Value;

/// The context of one entry into machine code. It lives on the native
/// stack of `enter`. The machine code reads its inputs and writes `pc`,
/// `sp`, and `err` on an error or an exit.
pub const EnterCtx = extern struct {
    it: *Interp,
    code: *const vm.Code,
    frame: *interp.Frame,
    stack: [*]Value,
    helpers: [*]const *const anyopaque,
    /// The address to jump to.
    target: usize,
    pc: u32,
    sp: u32,
    /// `@intFromError` of the error of status 1.
    err: u16,
    /// `Value.empty`, for the code of `push_empty`.
    empty: *const Value,
    /// The pass counters of the loop heads of the function.
    counters: [*]u32,
    /// The function (`Fn`).
    func: *anyopaque,
};

/// True when this target has a backend: x86-64 Linux and Windows, and
/// arm64 Linux and macOS. Each backend has tier 1 and tier 2.
pub const backend = (builtin.cpu.arch == .x86_64 and builtin.os.tag == .linux) or
    (builtin.cpu.arch == .x86_64 and builtin.os.tag == .windows) or
    (builtin.cpu.arch == .aarch64 and builtin.os.tag == .linux) or
    (builtin.cpu.arch == .aarch64 and builtin.os.tag == .macos) or
    (builtin.cpu.arch == .x86_64 and builtin.os.tag == .freestanding);

/// The calling convention of each call between Zig and the machine code:
/// the entry, the helpers, and the tier changes. On x86-64 Windows it is the
/// System V ABI of x86-64 too, so the machine code has one convention.
/// Zig saves `rsi`, `rdi`, and `xmm6` to `xmm15` around such a call,
/// which the Microsoft ABI keeps and System V does not.
pub const cc: std.builtin.CallingConvention = if (builtin.os.tag == .windows and builtin.cpu.arch == .x86_64) .{ .x86_64_sysv = .{} } else .c;
const t2_arm = builtin.cpu.arch == .aarch64;
const tier2_be = if (t2_arm) @import("jit/tier2_a64.zig") else tier2_x64;

/// True when the build has the JIT and the target has a backend.
pub const built = options.jit and backend;

pub const Options = struct {
    /// Calls of a Code before it compiles. 0 compiles before the first run.
    threshold: u32 = 2,
    /// The most bytes for the executable region and all JIT data.
    mem_limit: usize = 16 << 20,
    tier2: bool = true,
    /// The passes of a loop in tier 1 before tier 2 compiles it.
    tier2_count: u32 = 1000,
    /// A set of the `stress_` bits.
    stress: u32 = 0,
    /// Stress mode 1: the allocation that the first compile fails.
    fail_from: u32 = 1,
    /// Gets the bytes of each new function, for a test of the code, with
    /// its `Code` for tier 1 and null for tier 2. The library does no file
    /// I/O: the `ztcl` program writes the files.
    on_code: ?*const fn (ctx: ?*anyopaque, code: ?*const vm.Code, bytes: []const u8) void = null,
    on_code_ctx: ?*anyopaque = null,
};

pub const stress_alloc: u32 = 1;
pub const stress_region: u32 = 2;
pub const stress_sum: u32 = 4;
pub const stress_entry: u32 = 8;
pub const stress_small: u32 = 16;
pub const stress_all: u32 = 31;

pub const Stats = struct {
    compiled: u64 = 0,
    failed: u64 = 0,
    code_bytes: u64 = 0,
    data_bytes: u64 = 0,
    fallbacks: u64 = 0,
    tier2: u64 = 0,
    exits: u64 = 0,
    /// The bytecode instructions of the compiled functions.
    ins: u64 = 0,
    /// The bytes of the functions of named code: pages and records.
    named_bytes: u64 = 0,
    /// The named Code values that stayed in the interpreter because the
    /// part of named code was full.
    named_stops: u64 = 0,
    /// The functions of the code of the AOT table.
    aot: u64 = 0,
};

pub const State = struct {
    options: Options,
    stats: Stats = .{},
    /// The allocator of the embedder.
    backing: Allocator,
    /// The generation of the compiled functions. Each flush and each new
    /// state gets a new number from `next_gen`.
    gen: u64,
    /// The facts of the layout probe.
    layout: layout_mod.Layout,
    /// The executable region. The first compile reserves it.
    region: ?mem.Region = null,
    /// Each compiled function, for `flush`.
    fns: std.ArrayList(*tier1.Fn) = .empty,
    /// The state of the parent interpreter. The JIT memory limit holds
    /// for an interpreter and its children together.
    parent: ?*State = null,
    /// The bytes of the pages and the records of this state.
    used: usize = 0,
    /// The bytes of this state and of each child state.
    family: usize = 0,
    /// The bytes of the named code of this state, and of this state and
    /// each child state. Named code has a quarter of the JIT memory
    /// limit, so the procs always have the rest.
    named_used: usize = 0,
    named_family: usize = 0,
    /// True after a named Code did not fit in the part of named code.
    named_full: bool = false,
    /// True after a system call of the region failed.
    stopped: bool = false,
    /// True when the state maps no executable memory: it gives only the
    /// functions of the AOT table.
    no_region: bool = false,
    /// True when `prepare` looks up the AOT table.
    aot: bool = false,
    /// The error of the last entry that failed.
    err: u16 = 0,
    /// Stress mode 1: the allocation of the next compile that fails.
    fail_next: u32 = 0,

    /// The JIT memory limit of this state.
    fn limit(s: *const State) usize {
        return if (s.options.stress & stress_small != 0) 64 << 10 else s.options.mem_limit;
    }

    fn root(s: *State) *State {
        var r = s;
        while (r.parent) |p| r = p;
        return r;
    }

    fn charge(s: *State, n: usize, named: bool) void {
        s.used += n;
        s.root().family += n;
        if (!named) return;
        s.named_used += n;
        s.root().named_family += n;
    }

    fn uncharge(s: *State) void {
        s.root().family -= s.used;
        s.used = 0;
        s.root().named_family -= s.named_used;
        s.named_used = 0;
        s.named_full = false;
    }

    /// The bytes left in the part of named code.
    fn namedBudget(s: *State) usize {
        return @min(s.budget(), (s.limit() / 4) -| s.root().named_family);
    }

    fn budget(s: *State) usize {
        return s.limit() -| s.root().family;
    }
};

const layout_mod = @import("jit/layout.zig");
const mem = @import("jit/mem.zig");
const tier1 = @import("jit/tier1.zig");
const helpers = @import("jit/helpers.zig");
const gc = @import("gc.zig");

pub const Fn = tier1.Fn;

/// The parts of the JIT for the tests and the fuzzers of
/// `tools/fuzz/jit-fuzz.zig`. An embedder does not use them.
pub const parts = struct {
    pub const vm = @import("vm.zig");
    pub const verify = @import("jit/verify.zig");
    pub const x64 = @import("jit/x64.zig");
    pub const a64 = @import("jit/a64.zig");
    pub const mem = @import("jit/mem.zig");
    pub const tier1 = @import("jit/tier1.zig");
    pub const aot = @import("jit/aot.zig");
    pub const aotregion = @import("jit/aotregion.zig");
    pub const layout = @import("jit/layout.zig");
    pub const x64_dis = @import("jit/x64_dis.zig");
};

/// The result of the checks of `usable`, for the whole process.
var usable_state = std.atomic.Value(u8).init(0);

/// True when the layout probe passes and a function in executable
/// memory returns its constant. The result stays for the process.
fn usable() ?layout_mod.Layout {
    const l = layout_mod.probe() orelse return null;
    switch (usable_state.load(.acquire)) {
        1 => return l,
        2 => return null,
        else => {},
    }
    const ok = mem.selfTest();
    usable_state.store(if (ok) 1 else 2, .release);
    return if (ok) l else null;
}

/// The source of generation numbers. Zero is never used, so a `Code`
/// with generation zero has no function.
var next_gen = std.atomic.Value(u64).init(1);

fn newGen() u64 {
    return next_gen.fetchAdd(1, .monotonic);
}

/// Turns the JIT on for `it`. Returns false and changes no state when
/// the build has no JIT, the layout probe fails, or the system has no
/// executable memory. A build with the precise roots of WebAssembly
/// (`-Dgc-precise`) has no JIT.
/// Why an interpreter runs with no JIT, for `--jit-stats` and the
/// embedder. A script cannot read it.
pub const Availability = enum {
    on,
    /// The target has no backend, or the build has `-Djit=false` or
    /// `-Dgc-precise`.
    not_built,
    /// The system refused executable memory, or the layout probe failed:
    /// for example SELinux `deny_execmem`, `PR_SET_MDWE`, or a hardened
    /// macOS runtime with no `allow-jit` entitlement.
    refused,
    /// The embedder or the user turned it off.
    off,
};

pub fn availability(it: *const Interp) Availability {
    if (!built or gc.precise) return .not_built;
    if (it.jit != null) return .on;
    if (usable_state.load(.acquire) == 2 or layout_mod.probe() == null) return .refused;
    return .off;
}

pub fn enable(it: *Interp, opts: Options) bool {
    // The counter of a child wraps the counted allocator of its root. So
    // the JIT data of each interpreter comes from the allocator of the
    // embedder under the root, outside the memory count of the scripts.
    return enableWith(it, opts, rootAlloc(it));
}

fn enableWith(it: *Interp, opts: Options, a: Allocator) bool {
    if (!built or gc.precise) return false;
    if (it.jit) |s| {
        s.options = opts;
        return true;
    }
    const l = usable() orelse return false;
    return newState(it, opts, a, l, false);
}

fn newState(it: *Interp, opts: Options, a: Allocator, l: layout_mod.Layout, no_region: bool) bool {
    const s = a.create(State) catch return false;
    s.* = .{ .options = opts, .backing = a, .gen = newGen(), .layout = l, .no_region = no_region };
    it.jit = s;
    return true;
}

fn rootAlloc(it: *Interp) Allocator {
    var root: *Interp = it;
    while (root.parent) |p| root = p;
    return root.counter.child;
}

/// Turns the JIT on for a new child when its parent has it.
pub fn inherit(child: *Interp, parent: *const Interp) void {
    if (!built) return;
    const p = parent.jit orelse return destroy(child);
    if (p.no_region) {
        destroy(child);
        if (!newState(child, p.options, rootAlloc(child), p.layout, true)) return;
    } else if (!enable(child, p.options)) return;
    child.jit.?.parent = p;
    child.jit.?.aot = p.aot;
}

// ---- The code of the AOT table ----

const aot = @import("jit/aot.zig");
const aotregion = @import("jit/aotregion.zig");

/// The AOT table of the payload and the code that it indexes, for the
/// whole process. `loadAot` sets them one time at start.
var aot_table: ?aot.Table = null;
var aot_code: []const u8 = &.{};

/// The result of `loadAot`.
pub const AotLoad = enum {
    loaded,
    /// The build has no JIT, or the binary has no code region.
    no_region,
    /// The bytes are no table.
    bad_table,
    /// The layout record of the table is not the record of this process.
    other_layout,
    /// The code in the region does not have the hash of the table.
    other_code,
};

/// Reads the AOT table `bytes` of the payload. `a` keeps the table for
/// the process.
pub fn loadAot(a: Allocator, bytes: []const u8) Allocator.Error!AotLoad {
    if (!built or gc.precise) return .no_region;
    const region = aotregion.code() orelse return .no_region;
    const t = (try aot.readTable(a, bytes)) orelse return .bad_table;
    const l = layout_mod.probe();
    if (l == null or !std.mem.eql(u8, &t.record, &layout_mod.encode(l.?))) {
        t.free(a);
        return .other_layout;
    }
    if (t.code_len > region.len or std.hash.Wyhash.hash(0, region[0..t.code_len]) != t.code_sum) {
        t.free(a);
        return .other_code;
    }
    aot_table = t;
    aot_code = region[0..t.code_len];
    return .loaded;
}

/// Gives `it` the functions of the AOT table of `loadAot`. With `jit_on`
/// the JIT compiles each other `Code` when the system has executable
/// memory. Without it the state maps no executable memory. False when
/// no table is loaded or the layout probe fails.
pub fn useAot(it: *Interp, jit_on: bool) bool {
    if (!built or gc.precise or aot_table == null) return false;
    if (!jit_on) destroy(it);
    if (it.jit == null) {
        const l = layout_mod.probe() orelse return false;
        if (!newState(it, .{}, rootAlloc(it), l, true)) return false;
    }
    it.jit.?.aot = true;
    return true;
}

/// The function of the AOT table for `code`, or null.
fn aotFn(s: *State, code: *vm.Code) ?*Fn {
    const t = if (aot_table) |*t| t else return null;
    const e = t.find(aot.codeHash(code)) orelse return null;
    if (e.entries.len != code.ins.len) return null;
    const a = s.backing;
    s.fns.ensureUnusedCapacity(a, 1) catch return null;
    // The verifier gives the depths of the entry checks of `enter`.
    const info = (verify.verify(a, code) catch return null) orelse return null;
    a.free(info.reachable);
    a.free(info.loop_heads);
    const entries = a.dupe(u32, e.entries) catch {
        a.free(info.depth);
        return null;
    };
    const f = a.create(Fn) catch {
        a.free(info.depth);
        a.free(entries);
        return null;
    };
    f.* = .{
        .base = aot_code.ptr + e.off,
        .len = e.len,
        .entries = entries,
        .depth = info.depth,
        .helpers = helpers.tableFor(code),
        .min_vars = @intCast(code.names.len),
    };
    s.fns.appendAssumeCapacity(f);
    s.charge(f.bytes(), false);
    s.stats.aot += 1;
    s.stats.ins += code.ins.len;
    code.jit = f;
    code.jit_gen = s.gen;
    code.jit_state = .ready;
    return f;
}

/// Frees each compiled function of `it` and its executable region. The
/// state and its options stay. Call it only when no script of `it`
/// runs, and when no `Code` of the old generation can run again.
pub fn flush(it: *Interp) void {
    if (!built) return;
    const s = it.jit orelse return;
    for (s.fns.items) |f| {
        if (s.options.stress & stress_sum != 0) {
            checkSum(f);
            for (f.loops) |*rec| checkLoopSum(rec);
        }
        f.free(s.backing);
    }
    s.fns.clearAndFree(s.backing);
    if (s.region) |*r| r.deinit();
    s.region = null;
    s.uncharge();
    s.gen = newGen();
}

/// Frees the state of `it`.
pub fn destroy(it: *Interp) void {
    if (!built) return;
    const s = it.jit orelse return;
    flush(it);
    it.jit = null;
    s.backing.destroy(s);
}

/// True when `code` has a loop. Each loop of the bytecode compiler has a
/// `step`, a `foreach_next`, or a `foreach_next_lists`. A jump back
/// from a cold block is no loop.
fn hasLoop(code: *const vm.Code) bool {
    for (code.ins) |i| {
        if (i.op == .step or i.op == .foreach_next or i.op == .foreach_next_lists) return true;
        if (i.op == .guard_n and i.x == 0) return true;
    }
    return false;
}

/// The function of a Code whose state is `ready`, when it is of the
/// current generation. `prepare` gives the same function for it.
pub inline fn readyFn(it: *Interp, code: *vm.Code) ?*Fn {
    if (code.jit_gen != it.jit.?.gen) return null;
    return @ptrCast(@alignCast(code.jit.?));
}

/// The function of `code`, after a compile when the count of calls
/// reaches the threshold. Null runs the interpreter. No failure is an
/// error of a script.
pub fn prepare(it: *Interp, code: *vm.Code) ?*Fn {
    const s = it.jit.?;
    switch (code.jit_state) {
        .ready => {
            // A function of another generation or another state is never
            // read. The code then stays in the interpreter.
            if (code.jit_gen != s.gen) return null;
            return @ptrCast(@alignCast(code.jit.?));
        },
        .failed => return null,
        .untried => {},
    }
    // A body with probes stays in the interpreter. The body compiles
    // again with no probe when the last probe goes.
    if (code.probed != null or code.probe_top) {
        code.jit_state = .failed;
        return null;
    }
    code.jit_calls +|= 1;
    // A proc body of the AOT table runs its code from the first call.
    if (s.aot and code.jit_calls == 1 and !code.named) {
        if (aotFn(s, code)) |f| return f;
    }
    if (s.no_region) {
        code.jit_state = .failed;
        return null;
    }
    // A body with a loop compiles at its first call, so a later call
    // needs no scan.
    if (code.jit_calls < s.options.threshold and (code.jit_calls > 1 or !hasLoop(code))) return null;
    return compileCode(s, code);
}

/// An allocator that fails allocation number `at` of the compiler, for
/// stress mode 1. A larger resize counts as an allocation.
const FailAlloc = struct {
    child: Allocator,
    n: u32 = 0,
    at: u32,
    failed: bool = false,

    fn allocator(fa: *FailAlloc) Allocator {
        return .{ .ptr = fa, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn fails(fa: *FailAlloc) bool {
        fa.n += 1;
        if (fa.n != fa.at) return false;
        fa.failed = true;
        return true;
    }

    fn alloc(ctx: *anyopaque, len: usize, al: std.mem.Alignment, ra: usize) ?[*]u8 {
        const fa: *FailAlloc = @ptrCast(@alignCast(ctx));
        if (fa.fails()) return null;
        return fa.child.rawAlloc(len, al, ra);
    }

    fn resize(ctx: *anyopaque, m: []u8, al: std.mem.Alignment, n: usize, ra: usize) bool {
        const fa: *FailAlloc = @ptrCast(@alignCast(ctx));
        if (n > m.len and fa.fails()) return false;
        return fa.child.rawResize(m, al, n, ra);
    }

    fn remap(ctx: *anyopaque, m: []u8, al: std.mem.Alignment, n: usize, ra: usize) ?[*]u8 {
        const fa: *FailAlloc = @ptrCast(@alignCast(ctx));
        if (n > m.len and fa.fails()) return null;
        return fa.child.rawRemap(m, al, n, ra);
    }

    fn free(ctx: *anyopaque, m: []u8, al: std.mem.Alignment, ra: usize) void {
        const fa: *FailAlloc = @ptrCast(@alignCast(ctx));
        fa.child.rawFree(m, al, ra);
    }
};

/// The checksum of the bytes of a function.
fn sumOf(f: *const Fn) u64 {
    return std.hash.Wyhash.hash(0, f.base[0..f.len]);
}

/// Ends the process when the bytes of `f` changed after the copy.
fn checkSum(f: *const Fn) void {
    if (sumOf(f) != f.sum) @panic("the bytes of a JIT function changed");
}

/// The bytes of the tier 2 code of a loop.
fn loopBytes(rec: *const tier1.Loop) []const u8 {
    const c = rec.code orelse return &.{};
    return c[0..rec.len];
}

/// Ends the process when the bytes of the tier 2 code of a loop changed
/// after the copy.
fn checkLoopSum(rec: *const tier1.Loop) void {
    if (rec.code == null) return;
    if (std.hash.Wyhash.hash(0, loopBytes(rec)) != rec.sum) @panic("the bytes of a tier 2 loop changed");
}

/// The allocator of one compile. In stress mode 1 it fails one
/// allocation of the schedule.
fn compileAlloc(s: *State, fa: *FailAlloc) Allocator {
    if (s.options.stress & stress_alloc == 0) return s.backing;
    if (s.fail_next == 0) s.fail_next = s.options.fail_from;
    fa.* = .{ .child = s.backing, .at = s.fail_next };
    return fa.allocator();
}

/// Moves the schedule of stress mode 1 after one compile.
fn compileDone(s: *State, fa: *const FailAlloc) void {
    if (s.options.stress & stress_alloc == 0) return;
    s.fail_next = if (fa.failed) s.fail_next + 1 else s.options.fail_from;
}

fn compileCode(s: *State, code: *vm.Code) ?*Fn {
    code.jit_state = .failed;
    if (s.stopped or s.no_region) return null;
    // An event script parses its script again at each event, so the
    // bodies of its loops are new named Code values at each event. They
    // have their own part of the JIT memory.
    if (code.named and s.named_full) {
        s.stats.named_stops += 1;
        return null;
    }
    if (s.region == null) {
        s.region = mem.Region.init(s.limit()) orelse {
            s.stopped = true;
            return null;
        };
    }
    const r = &s.region.?;
    r.fail_second = s.options.stress & stress_region != 0;
    var fa: FailAlloc = .{ .child = s.backing, .at = 0 };
    const a = compileAlloc(s, &fa);
    defer compileDone(s, &fa);
    s.fns.ensureUnusedCapacity(a, 1) catch {
        s.stats.failed += 1;
        return null;
    };
    // A named Code stays in tier 1. Tier 2 reads each slot from its cell
    // in the frame, and a named Code reads each variable by its name.
    const tier2_count: u32 = if (s.options.tier2 and !code.named) @max(s.options.tier2_count, 1) else 0;
    const bud = if (code.named) s.namedBudget() else s.budget();
    switch (tier1.compile(a, r, s.layout, code, bud, tier2_count)) {
        .ok => |f| {
            if (s.options.stress & stress_sum != 0) f.sum = sumOf(f);
            f.enter_stress = s.options.stress & (stress_sum | stress_entry) != 0;
            if (s.options.on_code) |cb| cb(s.options.on_code_ctx, code, f.base[0..f.len]);
            s.fns.appendAssumeCapacity(f);
            const n = f.pages(r.page) + f.bytes();
            s.charge(n, code.named);
            if (code.named) s.stats.named_bytes += n;
            s.stats.compiled += 1;
            s.stats.code_bytes += f.len;
            s.stats.data_bytes += f.bytes();
            s.stats.ins += code.ins.len;
            code.jit = f;
            code.jit_gen = s.gen;
            code.jit_state = .ready;
            return f;
        },
        .stopped => s.stopped = true,
        .full => if (code.named) {
            s.named_full = true;
            s.stats.named_stops += 1;
        },
        .failed => {},
    }
    s.stats.failed += 1;
    return null;
}

const Error = interp.Error;

/// The result of `enter`.
pub const Status = enum { done, failed, fallback };

/// Runs the function `f` of `code` from `pc.*` with depth `sp.*`.
/// `.done`: the result is at `stack[sp.* - 1]`. `.failed`: `lastError`
/// gives the error, and `pc.*` and `sp.*` are its place, as with `exec`.
/// `.fallback`: the entry is not valid, or the code exits, and `exec`
/// runs at `pc.*` and `sp.*`.
pub fn enter(it: *Interp, f: *Fn, code: *vm.Code, stack: [*]Value, pc: *u32, sp: *u32) Status {
    // One byte of the record keeps the stress checks off the path of
    // each proc call.
    if (f.enter_stress) {
        if (enterStress(it, f, code, stack, pc, sp)) |st| return st;
    }
    const p = pc.*;
    const frame = it.frame;
    if (p >= code.ins.len or p >= f.entries.len) return fallback(it);
    const off = f.entries[p];
    if (off == tier1.no_entry or off >= f.len) return fallback(it);
    if (sp.* != f.depth[p]) return fallback(it);
    // A named Code runs in any frame: its variables go by name, so its
    // record has no least frame size.
    if (frame.vars.items.len < f.min_vars) return fallback(it);
    return call(it, f, code, frame, stack, off, pc, sp);
}

/// `enter` at address 0 with an empty value stack, for a proc call that
/// bound each name of the body in a new frame. The compiler gives
/// address 0 an entry at depth 0, and the frame has `min_vars` entries,
/// so the checks of `enter` on `pc`, `sp`, and the frame hold.
pub inline fn enterStart(it: *Interp, f: *Fn, code: *vm.Code, stack: [*]Value, pc: *u32, sp: *u32) Status {
    if (f.enter_stress or f.entries.len == 0 or f.entries[0] >= f.len) return enter(it, f, code, stack, pc, sp);
    return call(it, f, code, it.frame, stack, f.entries[0], pc, sp);
}

/// Calls the function `f` at the byte offset `off` of the address
/// `pc.*`, after the checks of the entry.
inline fn call(it: *Interp, f: *Fn, code: *vm.Code, frame: *interp.Frame, stack: [*]Value, off: u32, pc: *u32, sp: *u32) Status {
    var ctx: EnterCtx = .{
        .it = it,
        .code = code,
        .frame = frame,
        .stack = stack,
        .helpers = f.helpers,
        .target = @intFromPtr(f.base) + off,
        .pc = pc.*,
        .sp = sp.*,
        .err = 0,
        .empty = &Value.empty,
        .counters = f.counters.ptr,
        .func = f,
    };
    const func: *const fn (*EnterCtx) callconv(cc) u32 = @ptrCast(@alignCast(f.base));
    mem.checkClosed();
    const status = func(&ctx);
    pc.* = ctx.pc;
    sp.* = ctx.sp;
    return statusOf(it, status, &ctx);
}

/// The `Status` of the status word `raw` of a function that ran with
/// the context `ctx`.
pub inline fn statusOf(it: *Interp, raw: u32, ctx: *const EnterCtx) Status {
    if (raw == tier1.status_done) return .done;
    if (raw == tier1.status_error) {
        it.jit.?.err = ctx.err;
        return .failed;
    }
    return fallback(it);
}

/// Stress modes 4 and 8 at an entry. A status ends the entry.
noinline fn enterStress(it: *Interp, f: *Fn, code: *vm.Code, stack: [*]Value, pc: *u32, sp: *u32) ?Status {
    const stress = it.jit.?.options.stress;
    if (stress & stress_sum != 0) checkSum(f);
    if (stress & stress_entry != 0) return stepOne(it, f, code, stack, pc, sp);
    return null;
}

/// Stress mode 8: runs instruction `pc.*` with its helper, as `exec`
/// does, and moves `pc.*` and `sp.*` to the next instruction. A status
/// ends the entry: `ret`, an error, or an entry check that fails.
fn stepOne(it: *Interp, f: *Fn, code: *vm.Code, stack: [*]Value, pc: *u32, sp: *u32) ?Status {
    const p = pc.*;
    if (p >= code.ins.len or p >= f.entries.len or f.entries[p] == tier1.no_entry) return null;
    if (sp.* != f.depth[p] or (!code.named and it.frame.vars.items.len < code.names.len)) return null;
    const i = &code.ins[p];
    const h = helpers.forIns(i) orelse return .done;
    var ctx: EnterCtx = .{
        .it = it,
        .code = code,
        .frame = it.frame,
        .stack = stack,
        .helpers = helpers.tableFor(code),
        .target = 0,
        .pc = p,
        .sp = sp.*,
        .err = 0,
        .empty = &Value.empty,
        .counters = f.counters.ptr,
        .func = f,
    };
    const func: helpers.Fn = @ptrCast(@alignCast(helpers.tableFor(code)[@backingInt(h)]));
    const r = func(&ctx, p, sp.*);
    if (r == helpers.failed) {
        it.jit.?.err = ctx.err;
        return .failed;
    }
    const n = helpers.next(i, p, r);
    if (n >= f.entries.len or f.entries[n] == tier1.no_entry) @panic("stress mode 8: the next address has no entry");
    pc.* = n;
    sp.* = f.depth[n];
    return null;
}

// ---- Tier 2 ----

const tier2 = @import("jit/tier2.zig");
const tier2_x64 = @import("jit/tier2_x64.zig");
const verify = @import("jit/verify.zig");

/// The helper `tier_up`: the counter of the loop head `pc` reached zero.
/// The first call compiles the loop. The result is the address of its
/// tier 2 code, or 0. The address comes from the record of the loop in
/// the function of the context, so it is the entry of a tier 2 function
/// of this loop.
pub fn tierUp(ctx: *EnterCtx, pc: u32, sp: u32) callconv(cc) usize {
    _ = sp;
    const s = ctx.it.jit orelse return 0;
    const f: *Fn = @ptrCast(@alignCast(ctx.func));
    const k = std.mem.indexOfScalar(u32, f.heads, pc) orelse return 0;
    const rec = &f.loops[k];
    if (rec.exits >= max_exits) {
        f.counters[k] = std.math.maxInt(u32);
        return 0;
    }
    if (!rec.tried) {
        rec.tried = true;
        if (compileLoop(s, ctx.it, ctx.code, ctx.frame, pc, @intCast(k), @intCast(f.heads.len), &rec.counts)) |placed| {
            rec.code = placed.ptr;
            rec.len = @intCast(placed.len);
            if (s.options.stress & stress_sum != 0) rec.sum = std.hash.Wyhash.hash(0, placed);
        } else if (!s.stopped and retryLater(f, k, pc)) return 0;
    }
    if (s.options.stress & stress_sum != 0) checkLoopSum(rec);
    // A loop with calls that runs few passes for each entry uses more
    // instructions in tier 2 than in tier 1: the entry block, the exit,
    // and the calls of `tier_up` and `resume_at`. After `probe_entries`
    // entries, such a loop runs in tier 1 only.
    if (rec.code != null and rec.counts) {
        rec.entries +|= 1;
        if (rec.entries == probe_entries and f.counters.len == 2 * f.loops.len + 1 and
            f.counters[f.loops.len + 1 + k] < probe_entries * min_passes)
        {
            rec.code = null;
        }
    }
    // A compiled loop runs in tier 2 again at the next pass of its head
    // in tier 1. A loop that does not compile runs in tier 1 only.
    const c = rec.code orelse {
        f.counters[k] = std.math.maxInt(u32);
        return 0;
    };
    mem.checkClosed();
    f.counters[k] = 1;
    return @intFromPtr(c);
}

/// The stress mode of tier 2: each guard fails on a schedule.
pub const stress_guards: u32 = 32;

/// The failed guards of one loop before the loop runs in tier 1 only.
pub const max_exits = 8;

/// The compiles of one loop after the first: the kinds of its cells can
/// change, so a loop that failed to compile or exited `max_exits` times
/// compiles again later (#2447).
pub const max_retries = 4;

/// Waits before the next compile of loop `k`, at head `pc`: 128 passes
/// of tier 1 after the first try, 4 times more after each next one, and
/// a part of up to a half more from a hash of the head, so loops that
/// fail together do not compile again together (as the penalty cache
/// of LuaJIT does). False after `max_retries`: the loop then runs in
/// tier 1 only, as it does when the JIT memory is full. Each compile
/// counts its code in `jit_mem_limit`: the region frees no code. The wait counts passes, so the compute units and the
/// output do not depend on it.
fn retryLater(f: *Fn, k: usize, pc: u32) bool {
    const rec = &f.loops[k];
    if (rec.retries >= max_retries) return false;
    const wait: u32 = @as(u32, 128) << @intCast(2 * rec.retries);
    rec.retries += 1;
    rec.tried = false;
    rec.exits = 0;
    const h: u32 = @truncate(std.hash.Wyhash.hash(rec.retries, std.mem.asBytes(&pc)));
    f.counters[k] = wait + h % (wait / 2);
    return true;
}

/// Drops the tier 2 code of the body of `f` after `max_exits` failed
/// guards. It compiles again after a wait of calls, 4 times longer at
/// each try, and after `max_retries` tries the body runs in tier 1 only.
fn bodyDrop(it: *Interp, f: *Fn) void {
    f.body.code = null;
    f.body.exits = 0;
    const full = if (it.jit) |st| st.stopped else true;
    if (full or f.body.retries >= max_retries) return;
    const wait: u32 = @as(u32, 128) << @intCast(2 * f.body.retries);
    f.body.retries += 1;
    f.body.tried = false;
    f.body_wait = wait;
}

/// The entries of a loop with calls before the check of its passes, and
/// the least mean count of passes for each entry that keeps it in tier 2.
pub const probe_entries = 64;
pub const min_passes = 16;

/// The helper `resume_at`: the address of the tier 1 code of `pc` when
/// the entry checks of `enter` pass. Else it writes `pc` and `sp` to the
/// context and gives 0, and the code returns status 2. `kind` has the
/// number of the loop in its low bits and the kind of the exit in its
/// high bits. After `max_exits` failed guards that the stress mode did
/// not force, the loop is dropped, and compiles again after a wait
/// (`retryLater`).
/// After an exit at a loop head, tier 1 runs one pass of that loop
/// before it calls `tier_up` again.
pub fn resumeAt(ctx: *EnterCtx, pc: u32, sp: u32, kind: u32) callconv(cc) usize {
    const f: *Fn = @ptrCast(@alignCast(ctx.func));
    const k = kind & 0xFFFF;
    if (kind & (tier2_x64.exit_guard | tier2_x64.exit_forced) != 0) {
        if (ctx.it.jit) |s| s.stats.exits += 1;
    }
    if (k == f.loops.len and f.counters.len == 2 * f.loops.len + 1) {
        // An exit of the tier 2 code of the whole body.
        if (kind & tier2_x64.exit_forced != 0) {
            f.stress_at = @intCast((f.stress_at + 1) % tier1.stress_counts.len);
            f.counters[f.loops.len] = tier1.stress_counts[f.stress_at];
        } else if (kind & tier2_x64.exit_guard != 0) {
            f.body.exits +|= 1;
            if (f.body.exits >= max_exits) bodyDrop(ctx.it, f);
        }
    } else if (k < f.loops.len and f.counters.len == 2 * f.loops.len + 1) {
        if (kind & tier2_x64.exit_forced != 0) {
            f.stress_at = @intCast((f.stress_at + 1) % tier1.stress_counts.len);
            f.counters[f.loops.len] = tier1.stress_counts[f.stress_at];
        } else if (kind & tier2_x64.exit_guard != 0) {
            const rec = &f.loops[k];
            rec.exits +|= 1;
            if (rec.exits >= max_exits) {
                rec.code = null;
                const full = if (ctx.it.jit) |st| st.stopped else true;
                if (full or !retryLater(f, k, pc)) f.counters[k] = std.math.maxInt(u32);
            }
        } else if (std.mem.indexOfScalar(u32, f.heads, pc) == null) {
            // The loop ran to its end in tier 2: only failed guards in a
            // row drop it. A loop of a proc can fail a guard one time in
            // each call, so a count of all failed guards dropped such a
            // loop after `max_exits` calls (#1596).
            f.loops[k].exits = 0;
        }
        // An exit at a loop head resumes at the pass counter of tier 1,
        // which comes before the step check of the head. With a counter
        // of 1, tier 1 calls `tier_up` at once, and a step check that
        // failed in tier 2 fails again with no step taken. A counter of
        // 2 makes tier 1 run one pass with its own step checks first.
        if (std.mem.indexOfScalar(u32, f.heads, pc)) |j| {
            if (f.counters[j] < 2) f.counters[j] = 2;
        }
    }
    if (pc < f.entries.len and pc < f.depth.len and f.depth[pc] == sp) {
        const off = f.entries[pc];
        if (off != tier1.no_entry and off < f.len) return @intFromPtr(f.base) + off;
    }
    ctx.pc = pc;
    ctx.sp = sp;
    return 0;
}

/// The cell of `slot` with one link followed, as tier 2 follows it.
fn linkedCell(frame: *const interp.Frame, slot: usize) ?*interp.Var {
    if (slot >= frame.vars.items.len) return null;
    const cell = frame.vars.items[slot].cell;
    return if (cell.v == .link) cell.v.link else cell;
}

/// Compiles the loop at `head` with the kinds of the cells of `frame`
/// now. Null when the loop is not eligible or a step fails.
fn compileLoop(s: *State, it: *Interp, code: *const vm.Code, frame: *interp.Frame, head: u32, loop: u32, heads: u32, counts: *bool) ?[]const u8 {
    if (s.stopped or code.named) return null;
    var fa: FailAlloc = .{ .child = s.backing, .at = 0 };
    const a = compileAlloc(s, &fa);
    defer compileDone(s, &fa);
    var info = (verify.verify(a, code) catch return null) orelse return null;
    defer info.deinit(a);
    const kinds = entryKinds(a, code, frame) orelse return null;
    defer a.free(kinds);
    const back = tier2.backOf(code, head) orelse return null;
    const results = a.alloc(tier2.Kind, back - head + 1) catch return null;
    defer a.free(results);
    for (results, head..) |*r, pc| r.* = if (code.ins[pc].op == .lindex_slots) itemKind(code, frame, code.tables[code.ins[pc].a]) else .any;
    const sites = inlineSites(a, it, code, head, back) catch return null;
    defer a.free(sites);
    // The region flushes the instruction cache of the new code on arm64.
    var buf = if (t2_arm) @import("jit/a64.zig").Asm.init(a) else @import("jit/x64.zig").Asm.init(a);
    defer buf.deinit();
    // A plan with inline calls that has no room for them runs again with
    // none.
    var tries: []const tier2.InlineSite = sites;
    while (true) {
        var p = (tier2.planInline(a, code, &info, head, kinds, results, tries) catch return null) orelse return null;
        defer p.deinit();
        if (tier2_be.eligible(code, &info, &p)) {
            counts.* = p.calls;
            buf.deinit();
            buf = if (t2_arm) @import("jit/a64.zig").Asm.init(a) else @import("jit/x64.zig").Asm.init(a);
            if (tier2_be.assemble(a, &buf, code, &info, &p, s.layout, loop, heads, s.options.stress & stress_guards != 0)) |_| break else |err| {
                if (err != error.Layout or tries.len == 0) return null;
            }
        } else if (tries.len == 0) return null;
        tries = &.{};
    }
    return placeTier2(s, code, buf.bytes());
}

/// Puts the tier 2 code `bytes` of `code` in the executable region.
fn placeTier2(s: *State, code: *const vm.Code, bytes: []const u8) ?[]const u8 {
    const r = &(s.region orelse return null);
    const pages = std.mem.alignForward(usize, bytes.len, r.page);
    // Tier 2 code counts in the part of named code as tier 1 code does.
    // A named Code does not get here now, but the count stays right.
    if (pages > (if (code.named) s.namedBudget() else s.budget())) return null;
    const placed = r.append(bytes) orelse {
        if (r.stopped) s.stopped = true;
        return null;
    };
    if (s.options.on_code) |cb| cb(s.options.on_code_ctx, null, placed);
    s.charge(pages, code.named);
    if (code.named) s.stats.named_bytes += pages;
    s.stats.tier2 += 1;
    s.stats.code_bytes += placed.len;
    return placed;
}

/// Counts a direct call of the body `code` with the function `f`
/// (`call.direct`), with the frame of the call. At `tier2_count` calls,
/// it compiles the whole body in tier 2 (docs/dev/tier2-procs.md). The
/// count is of calls, so the compute units and the output do not depend
/// on it.
pub inline fn bodyTick(it: *Interp, f: *Fn, code: *vm.Code) void {
    if (f.body.code != null or f.body.tried) return;
    if (f.body_wait > 1) {
        f.body_wait -= 1;
        return;
    }
    bodyCompile(it, f, code);
}

const dbg = false;

noinline fn bodyCompile(it: *Interp, f: *Fn, code: *vm.Code) void {
    const s = it.jit orelse return;
    if (f.body_wait == 0) {
        f.body_wait = @max(s.options.tier2_count, 1);
        return;
    }
    f.body.tried = true;
    // The stress counter of tier 2 follows the pass counters, so a body
    // compiles only with the counters of tier 2.
    if (dbg) std.debug.print("DBG body try t2={} cnt={d} loops={d} named={}\n", .{ s.options.tier2, f.counters.len, f.loops.len, code.named });
    if (!s.options.tier2 or builtin.cpu.arch != .x86_64 or gc.precise or f.counters.len != 2 * f.loops.len + 1) return;
    const placed = compileBody(s, it, code, it.frame, @intCast(f.loops.len), @intCast(f.heads.len), f.body.retries) orelse return;
    if (dbg) std.debug.print("DBG body ok {d} bytes\n", .{placed.len});
    f.body.code = placed.ptr;
    f.body.len = @intCast(placed.len);
    if (s.options.stress & stress_sum != 0) f.body.sum = std.hash.Wyhash.hash(0, placed);
}

/// Compiles the whole body `code` in tier 2 with the kinds of the cells
/// of `frame` now: the frame of a call, with the arguments in the cells
/// of the parameters. The result of each call of a proc gets the kind
/// `int` at the first try, and the code checks it after the call; a
/// later try gives it the kind `any`. Null when the body is not
/// eligible.
fn compileBody(s: *State, it: *Interp, code: *const vm.Code, frame: *interp.Frame, loop: u32, heads: u32, retries: u8) ?[]const u8 {
    _ = it;
    if (s.stopped or code.named) return null;
    var fa: FailAlloc = .{ .child = s.backing, .at = 0 };
    const a = compileAlloc(s, &fa);
    defer compileDone(s, &fa);
    var info = (verify.verify(a, code) catch return null) orelse return null;
    defer info.deinit(a);
    const kinds = entryKinds(a, code, frame) orelse return null;
    defer a.free(kinds);
    const end = tier2.mainEnd(code);
    const results = a.alloc(tier2.Kind, end) catch return null;
    defer a.free(results);
    for (results, 0..) |*r, pc| {
        r.* = .any;
        const i = code.ins[pc];
        if (retries > 0 or i.op != .invoke or i.a >= code.sites.len) continue;
        const cmd = code.sites[i.a].resolved orelse continue;
        if (cmd.impl == .proc) r.* = .int;
    }
    if (dbg) std.debug.print("DBG kinds {any} end {d}\n", .{ kinds, end });
    var p = (tier2.planBody(a, code, &info, kinds, results) catch return null) orelse {
        if (dbg) std.debug.print("DBG plan null\n", .{});
        return null;
    };
    defer p.deinit();
    if (!tier2_be.eligible(code, &info, &p)) {
        if (dbg) std.debug.print("DBG not eligible\n", .{});
        return null;
    }
    var buf = @import("jit/x64.zig").Asm.init(a);
    defer buf.deinit();
    tier2_x64.assemble(a, &buf, code, &info, &p, s.layout, loop, heads, s.options.stress & stress_guards != 0) catch |err| {
        if (dbg) std.debug.print("DBG asm {t}\n", .{err});
        return null;
    };
    return placeTier2(s, code, buf.bytes());
}

/// The kind of each slot of `code` from the cells of `frame` now.
fn entryKinds(a: Allocator, code: *const vm.Code, frame: *interp.Frame) ?[]tier2.Kind {
    const kinds = a.alloc(tier2.Kind, code.names.len) catch return null;
    for (kinds, 0..) |*kd, slot| {
        kd.* = .any;
        if (slot >= frame.vars.items.len) continue;
        // A slot that links to a plain cell (`upvar`, `global`,
        // `variable`) gets the kind of that cell: the code of tier 2
        // follows one link, as tier 1 does.
        const cell = linkedCell(frame, slot) orelse continue;
        if (cell.v != .val) continue;
        kd.* = switch (cell.v.val) {
            .int => .int,
            .double => .double,
            else => .any,
        };
    }
    // Two slots that reach one cell stay in their cells: a register of
    // one would miss the writes of the other. The entry checks the same.
    const links = for (frame.vars.items) |v| {
        if (v.cell.v == .link) break true;
    } else false;
    if (links) for (kinds, 0..) |*kd, slot| {
        if (kd.* == .any) continue;
        const cell = linkedCell(frame, slot) orelse continue;
        for (0..@min(kinds.len, frame.vars.items.len)) |other| {
            if (other != slot and linkedCell(frame, other) == cell) kd.* = .any;
        }
    };
    return kinds;
}

/// The calls of the loop from `head` to `back` that tier 2 on x86-64 can
/// run inline (task 44): a site that resolves now to a proc whose body
/// `tier2.inlineBody` takes, with as many words as parameters and no
/// `args`. The plan decides with the kinds of the arguments, and the code
/// checks the site and the id of the proc each time.
fn inlineSites(a: Allocator, it: *Interp, code: *const vm.Code, head: u32, back: u32) Allocator.Error![]tier2.InlineSite {
    var out: std.ArrayList(tier2.InlineSite) = .empty;
    errdefer out.deinit(a);
    if (builtin.cpu.arch != .x86_64 or gc.precise) return out.toOwnedSlice(a);
    for (code.ins[head .. back + 1]) |i| {
        if (i.op != .invoke or i.a >= code.sites.len or out.items.len >= 2) continue;
        const c = code.sites[i.a];
        const cmd = c.resolved orelse continue;
        if (c.epoch != it.epoch or c.ns != it.ns.ptr) continue;
        const p = switch (cmd.impl) {
            .proc => |p| p,
            .native => continue,
        };
        const body_code = p.code orelse continue;
        if (p.has_args or p.id == 0 or i.b < 1 or p.params.len != i.b - 1) continue;
        _ = tier2.inlineBody(body_code, i.b - 1) orelse continue;
        // The first slots of a body are its parameters.
        const in_order = for (p.params, 0..) |par, j| {
            if (!std.mem.eql(u8, body_code.names[j], par.name)) break false;
        } else true;
        if (!in_order) continue;
        var steps: u32 = 1;
        for (body_code.ins) |bi| {
            if (bi.op == .ret) break;
            if (tier2.isCheck(bi.op)) steps += 1;
        }
        try out.append(a, .{ .site = i.a, .code = body_code, .id = p.id, .steps = steps });
    }
    return out.toOwnedSlice(a);
}

/// The kind of the item that `lindex_slots` with `table` reads in
/// `frame` now: a read of plain cells with integer indexes inside their
/// lists, or `any`. It changes nothing.
fn itemKind(code: *const vm.Code, frame: *interp.Frame, table: []const u32) tier2.Kind {
    const plainAt = struct {
        fn f(c: *const vm.Code, fr: *interp.Frame, t: u32) ?Value {
            if (t & vm.lit_bit != 0) return c.lits[t & ~vm.lit_bit];
            if (t >= fr.vars.items.len) return null;
            const cell = fr.vars.items[t].cell;
            return if (cell.v == .val) cell.v.val else null;
        }
    }.f;
    var cur = plainAt(code, frame, table[0]) orelse return .any;
    for (table[1..]) |t| {
        const at = plainAt(code, frame, t) orelse return .any;
        if (cur != .list or at != .int or at.int < 0 or at.int >= cur.list.len) return .any;
        cur = cur.list.items()[@intCast(at.int)];
    }
    return switch (cur) {
        .int => .int,
        .double => .double,
        else => .any,
    };
}

/// The error of the last `enter` with the result `.failed`.
pub fn lastError(it: *const Interp) Error {
    return @errorCast(@errorFromInt(it.jit.?.err));
}

fn fallback(it: *Interp) Status {
    it.jit.?.stats.fallbacks += 1;
    return .fallback;
}

/// Writes the counts to stderr in the form of `--jit-stats`.
pub fn printStats(it: *const Interp) void {
    const st: Stats = if (it.jit) |s| s.stats else .{};
    std.debug.print("jit compiled={d} failed={d} code_bytes={d} data_bytes={d} fallbacks={d} tier2={d} exits={d} named_bytes={d} named_stops={d} aot={d} state={t}\n", .{
        st.compiled, st.failed, st.code_bytes, st.data_bytes, st.fallbacks, st.tier2, st.exits, st.named_bytes, st.named_stops, st.aot, availability(it),
    });
}
