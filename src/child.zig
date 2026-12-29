//! The optional `interp` command (capability `interp`).
//!
//! A child interpreter has its own commands and variables. Its memory
//! comes through the counter of its parent, so the memory limit of the
//! parent also counts the child. A call into a child takes the step
//! limit, the nesting counts, and the native stack base of the caller,
//! and gives the compute limit back, so a chain of interpreters has the
//! same bounds as one interpreter. A child has at most the capabilities
//! of its parent. A safe child has none.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const infoframe = @import("infoframe.zig");
const std = @import("std");
const interp = @import("interp/interp.zig");
const value = @import("value.zig");
const cmds = @import("cmds.zig");
const Value = value.Value;
const Interp = interp.Interp;
const Cmd = interp.Cmd;
const Error = interp.Error;

pub const Child = struct {
    name: []const u8,
    it: *Interp,
    /// The child is deleted, and `it` can be gone. A copy of the command,
    /// such as an import, can still have this record.
    gone: bool = false,
};

const Alias = struct {
    /// The name of the alias for `interp aliases` and `interp alias`:
    /// the name it was made with, which a `rename` does not change, as
    /// in Tcl.
    token: []const u8,
    target: *Interp,
    words: []const Value,
    source_name: []const u8,
    prefix: Value,
};

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

/// The string form of a value of `from` for the interpreter `to`. The
/// interpreters of one tree share one heap, and the collector marks the
/// roots of each interpreter of the tree. So `to` gets the bytes of
/// `from` with no copy (#2473): a string does not change while it
/// lives. An interpreter with another heap gets a copy in its heap.
/// Only bytes in a span of the heap go with no copy. An embedder can
/// give a string in its own memory, which it can free or change while
/// the other interpreter keeps the value, so those bytes get a copy.
/// The memory limit sees the shared bytes as a copy: the check of the
/// hard cap runs on their length, as for an allocation. So a result
/// above the limit of the caller stops the script, as a copy did.
/// A text that cannot fit in the memory limit of `from` is an error in both.
fn carry(from: *Interp, to: *Interp, v: Value) Error!Value {
    limit.textCheck(from, v) catch |e| {
        to.result = from.result;
        to.err.code = from.err.code;
        to.err.active = false;
        return e;
    };
    const s = from.str(v) catch |e| return capError(from, to, e);
    if (from.heap == to.heap and (s.len == 0 or from.heap.find(@intFromPtr(s.ptr)) != null)) {
        const root = to.heapRoot();
        if (!root.counter.admits(s.len)) return error.OutOfMemory;
        return .{ .str = s };
    }
    return .{ .str = try to.alloc().dupe(u8, s) };
}

/// The error in `to` of a request that the hard cap of the memory limit of
/// `from` refused. `leave` lets `to` go on, so the error gets its text here.
fn capError(from: *Interp, to: *Interp, e: Error) Error {
    if (e != error.OutOfMemory or from.heap.capped == null) return e;
    to.result = .{ .str = "memory limit exceeded" };
    to.err.code = .{ .str = "TCL LIMIT MEMORY" };
    to.err.active = false;
    return error.TclError;
}

const Saved = struct {
    /// The coroutine that ran in the caller, held up to `leave`.
    coro: ?*@import("coro.zig").Coro,
    depth: u32,
    nest: u32,
    lev: u32,
    lev_base: u32,
    base: usize,
    native: usize,
    limit: usize,
    scope: u32,
    prev: ?*Interp,
    open: bool,
    mark: u64,
    /// A call back into `to` while it runs: `leave` keeps its count.
    rebased: bool = false,
    /// The call put `to` in the list of the interpreters that run.
    listed: bool = false,
    /// The forms of a number and of a list in the release of the caller.
    octal_zero: bool,
    list_join_halves: bool,
    /// The interpreter whose roots a collection of the heap of `to` marked.
    roots: *anyopaque,
};

const ns = @import("ns.zig");
const limit = @import("interplimit.zig");
const limits = @import("interp/limits.zig");
const trace = @import("trace.zig");

/// Whether the command `pc` of the parent goes in the place of the
/// command `cc` of a child: the `load` of the capability package (no
/// loader of C packages) gives way to another `load` of the parent, such
/// as the `load` of an embedder that has its own static packages.
fn replacesLoad(cc: *const interp.Command, pc: *const interp.Command) bool {
    const own = @import("pkg.zig").cmdLoad;
    return cc.impl == .native and cc.impl.native == own and !(pc.impl == .native and pc.impl.native == own);
}

/// Whether a child with the list `caps` of `-capabilities` gets the `load`
/// command `pc` of its parent. The loader of C packages needs `cext`, and
/// each other `load` needs `cext` or `package`.
fn listHasLoad(pc: *const interp.Command, caps: ?u64) bool {
    const keep = caps orelse return true;
    const c = @backingInt(interp.Capability.cext);
    const own = if (comptime !interp.cext_mod.supported) false else pc.impl == .native and pc.impl.native == interp.cext_mod.cmdLoad;
    return keep & (if (own) c else c | @backingInt(interp.Capability.package)) != 0;
}

/// A call from `from` into `to`. A call into an interpreter that is not
/// below `from`, such as an alias into a parent, starts a new chain of
/// limits, and its units do not count in `from`.
pub inline fn enter(from: *Interp, to: *Interp) Saved {
    return enterWith(from, to, !inTree(from, to), stackBelow());
}

/// `enter` with no limit of the chain of `from`: the callback of a limit.
pub inline fn enterOpen(from: *Interp, to: *Interp) Saved {
    return enterWith(from, to, true, stackBelow());
}

/// The address below which each function that the running one calls has its
/// frame. The frame address of a callee is not that: on Windows and on
/// arm64 Linux it is inside the frame, below the saved registers. On x86-64
/// Windows, a callee also owns the 32 bytes above its return address.
inline fn stackBelow() usize {
    return switch (@import("builtin").cpu.arch) {
        .x86_64 => asm volatile ("movq %%rsp, %[sp]"
            : [sp] "=r" (-> usize),
        ) + if (@import("builtin").os.tag == .windows) 32 else 0,
        .aarch64 => asm volatile ("mov %[sp], sp"
            : [sp] "=r" (-> usize),
        ),
        else => @frameAddress(),
    };
}

/// `sp` is `stackBelow` of the caller, whose frame has the slot of the
/// result: a look at the stack leaves it out (`interplimit.strayBytes`).
fn enterWith(from: *Interp, to: *Interp, open: bool, sp: usize) Saved {
    const real = from.compute_limit + from.lim_hold;
    // The call must end before the coroutine of the caller can stop:
    // `leave` gives `to` its state back in the order of the calls.
    if (from.coro) |c| c.held += 1;
    var s: Saved = .{ .coro = from.coro, .depth = to.depth, .nest = to.nest, .lev = to.lev, .lev_base = to.lev_base, .base = to.native_base, .native = to.max_native, .limit = limits.realMemLimit(to), .scope = to.gc.scope, .prev = to.lim_prev, .open = open, .mark = real, .octal_zero = value.octal_zero, .list_join_halves = value.list_join_halves, .roots = to.heap.roots_ctx };
    // An alias or an event runs in `to` with no `evalTop` of it, and `to`
    // can follow another release of Tcl.
    value.octal_zero = !to.tcl9();
    value.list_join_halves = to.tcl == .v8_6;
    to.lim_prev = if (open) null else from;
    s.listed = limits.startRun(to);
    // A call back into an interpreter that runs, such as an alias of a
    // child into its parent, starts a new chain: `info cmdcount` of
    // `to` keeps its count and adds the units of the call. A root
    // interpreter runs with `active` 0, below `Interp.eval`.
    const back = open and (to.active > 0 or inTree(to, from));
    if (to.active == 0) {
        to.entry_sp = sp;
        // A root interpreter with a compute limit that no `Interp.eval`
        // entered has no count yet: it starts from its saved count. With
        // no limit, the base of `maxInt` counts as it is.
        const unset = to.cmd_base == std.math.maxInt(u64) and to.compute_limit + to.lim_hold < std.math.maxInt(u64) / 2;
        if (!back or unset) to.cmd_base = to.cmd_saved +| real;
        limit.started(to, real);
    }
    to.active += 1;
    limit.apply(to, real);
    // The count of `to` runs on the units of the chain of `from` until
    // here, and on its own new chain from here; after the call, on the
    // units that `leave` gives back to `from`.
    if (back) {
        s.rebased = true;
        to.cmd_base = (to.cmd_base -| real) +| (to.compute_limit + to.lim_hold);
    }
    // The units of a child with a meter count from here.
    if (to.meter != null) to.meter_mark = to.compute_limit;
    // The counts of `from` already contain those of `to` when `to` runs
    // further up in the chain of calls, so the greater one counts and
    // not the sum: a sum doubles at each call back. `nest` goes above
    // both, so no `clean_nest` of an outer frame equals it (gc.zig).
    to.depth = @max(to.depth, from.depth);
    to.nest = @max(to.nest, from.nest) + 1;
    // The levels of the recursion limit count from here: a child has
    // its own count, as in Tcl.
    to.lev = @max(to.lev, from.lev);
    to.lev_base = to.depth + to.lev;
    to.native_base = from.native_base;
    to.max_native = from.max_native;
    to.gc.scope = from.gc.scope;
    to.heap.roots_ctx = to;
    if (to.heap == from.heap) to.heap.setOwner(ownOf(to));
    // A child counts in its parent, so the room of the child is the
    // limit of the parent less the rest of the memory of the parent.
    if (to.parent == from) limits.setMemLimit(to, @min(limits.realMemLimit(to), limits.realMemLimit(from) -| (from.memUsed() -| to.memUsed())));
    return s;
}

pub fn leave(from: *Interp, to: *Interp, s: Saved) void {
    if (to.meter != null) @import("meter.zig").sync(to);
    const real = to.compute_limit + to.lim_hold;
    if (s.coro) |c| c.held -= 1;
    to.lim_prev = s.prev;
    if (s.open) from.cmd_base -|= s.mark -| real;
    to.depth = s.depth;
    to.nest = s.nest;
    to.lev = s.lev;
    to.lev_base = s.lev_base;
    to.native_base = s.base;
    to.max_native = s.native;
    to.gc.scope = s.scope;
    // A child with a heap of its own keeps its roots: with the roots of
    // `from`, the next collection of that heap frees all of it (ztcl#2569).
    to.heap.roots_ctx = if (to.heap == from.heap) from else s.roots;
    if (to.heap == from.heap) to.heap.setOwner(ownOf(from));
    to.heapRoot().counter.leaveCap(&from.heapRoot().counter, ownOf(from));
    value.precision = @import("trace.zig").currentPrecision(from);
    value.octal_zero = s.octal_zero;
    value.list_join_halves = s.list_join_halves;
    to.active -= 1;
    if (s.listed) limits.endRun(to);
    limits.setMemLimit(to, s.limit);
    // A script of `to` that waits further up stops too. The unwind stopped
    // only the call that ends here, and a `catch` in another interpreter
    // can take its error.
    if (to.active != 0 or (to.parent == null and s.rebased)) limits.unwindOuter(to);
    if (to.active == 0 and !s.rebased) to.cmd_saved = to.cmd_base -| real;
    limit.apply(from, real);
    // The next call into the child runs on the same stack (ztcl#2624). The
    // frame of the caller of this function is a part of it: the slot of the
    // result keeps old pointers in the words that a small value does not set.
    // So the stack gets its zeros after that frame ended (`scrubNative`).
    if (to.scrub_leave) {
        to.scrub_leave = false;
        from.scrub_level = Interp.scrub_all;
        from.scrub_count +%= 1;
    }
    reap(to);
}

/// Gives the error of `to` to `from`.
pub fn passError(from: *Interp, to: *Interp, e: Error) Error {
    const given = capError(to, from, giveError(from, to, e));
    if (given == error.TclError) try limits.cancelWithError(from);
    return given;
}

/// The result of a call from `from` that ended well. A cancel of `from` in
/// the call is an error of the call, so a `catch` around it sees it, as in
/// Tcl. After a delete, only the next command fails.
fn unlessCanceled(from: *Interp, out: Error!Value) Error!Value {
    const v = try out;
    if (!from.doomed) try limits.cancelAfterCall(from);
    return v;
}

fn giveError(from: *Interp, to: *Interp, e: Error) Error {
    if (e == error.OutOfMemory) return e;
    from.result = carry(to, from, to.result) catch |x| return x;
    from.err.code = carry(to, from, to.err.code) catch |x| return x;
    if (e == error.TclError) {
        const opts = from.alloc().alloc(Value, to.err.opts.len) catch return error.OutOfMemory;
        for (to.err.opts, opts) |v, *o| o.* = carry(to, from, v) catch |x| return x;
        from.giveAgain(opts, false) catch return error.OutOfMemory;
        const info = to.getVarPlain("::errorInfo") catch to.result;
        const text = carry(to, from, info) catch |x| return x;
        from.err.active = true;
        from.err.info = .empty;
        from.err.info.appendSlice(from.alloc(), text.str) catch return error.OutOfMemory;
    }
    if (e == error.TclCustom) from.err.custom_code = to.err.custom_code;
    if (e == error.TclReturn) {
        from.ret_code = to.ret_code;
        from.ret_level = to.ret_level;
    }
    return e;
}

/// `interp cancel ?-unwind? ?--? ?path? ?result?`.
fn cancelCmd(it: *Interp, args: []const Value) Error!Value {
    var unwind = false;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const o = try it.str(args[i]);
        if (o.len == 0 or o[0] != '-') break;
        const opts = [_][]const u8{ "-unwind", "--" };
        var hit: ?usize = null;
        var n: usize = 0;
        for (opts, 0..) |name, k| {
            if (eql(name, o)) {
                hit = k;
                n = 1;
                break;
            }
            if (std.mem.startsWith(u8, name, o)) {
                hit = k;
                n += 1;
            }
        }
        if (n != 1) return it.failCode(try std.fmt.allocPrint(it.alloc(), "TCL LOOKUP INDEX option {s}", .{o}), "{s} option \"{s}\": must be -unwind or --", .{ if (n > 1) "ambiguous" else "bad", o });
        if (hit.? == 1) {
            i += 1;
            break;
        }
        unwind = true;
    }
    if (i + 2 < args.len) return it.wrongArgs("interp cancel ?-unwind? ?--? ?path? ?result?");
    const target = if (i < args.len) try resolve(it, args[i]) else it;
    const text: ?[]const u8 = if (i + 1 < args.len) try it.str(args[i + 1]) else null;
    try target.cancelEval(unwind, text);
    limits.cancelIdleBelow(target, unwind);
    // Tcl delivers a cancel of the current interpreter at the command
    // itself, so a `catch` around `interp cancel` sees it.
    if (target == it) try it.cancelPoint();
    return Value.empty;
}

/// Finds an interpreter by a path relative to `it`.
pub fn resolve(it: *Interp, path: Value) Error!*Interp {
    var cur = it;
    for (try it.list(path)) |w| {
        const name = try it.str(w);
        const c = cur.children.get(name) orelse
            return it.failCode(try std.fmt.allocPrint(it.alloc(), "TCL LOOKUP INTERP {s}", .{try it.str(path)}), "could not find interpreter \"{s}\"", .{try it.str(path)});
        cur = c.it;
    }
    return cur;
}

/// `caps`, from `-capabilities`, keeps only those capabilities of the
/// parent (ztcl#2532). Null keeps each one.
fn create(it: *Interp, safe: bool, strict: bool, ver: interp.TclVersion, caps: ?u64) Error!*Interp {
    // The handler of a channel of a child runs while the child ends, and an
    // alias brings it here. `destroyAll` would never end.
    if (it.ending) return it.fail("cannot create an interpreter: the interpreter ends", .{});
    const a = it.alloc();
    const raw = it.heap.backing;
    const child = raw.create(Interp) catch return error.OutOfMemory;
    const own_heap = it.child_own_heap;
    (if (own_heap) child.initChildOwn(it) else child.initChild(it)) catch {
        raw.destroy(child);
        return error.OutOfMemory;
    };
    child.parent = it;
    child.child_own_heap = own_heap;
    // The stress mode of the tests reaches each heap.
    if (own_heap) child.setGcStress(it.heap.stress);
    // An error of the setup below frees the child.
    errdefer release(child);
    // The library of the child runs inside this function, and the frames of
    // this function hold tables of the heap of the child. So the setup is
    // one entry of that heap, as on the heap of the parent: a scan reads
    // the frames, and a precise build, which reads none, does not collect.
    if (own_heap) {
        child.nest = it.nest + 1;
        child.native_base = it.native_base;
        child.gc.scope = it.gc.scope;
        child.heap.scopes = 1;
    }
    defer if (own_heap) {
        child.nest = 0;
        child.gc.scope = 0;
        child.heap.scopes = 0;
    };
    child.is_safe = safe or it.is_safe;
    child.safe_strict = strict or it.safe_strict;
    // A safe interp has no standard channel: `interp share` gives one.
    if (child.is_safe) {
        stdClosed(child);
        if (comptime @hasField(@TypeOf(child.chans), "limit")) child.chans.limit = @import("chanlimit.zig").default;
    }
    // A cancel that waits in `it` holds its field at 0.
    child.mem_limit = limits.realMemLimit(it);
    // A child starts with the recursion limit of its parent, as in Tcl.
    child.max_depth = it.max_depth;
    child.compute_limit = it.compute_limit;
    child.tensor_threads = it.tensor_threads;
    child.output = it.output;
    // The system encoding is one for the process in Tcl.
    child.sys_encoding = try child.alloc().dupe(u8, it.sys_encoding);
    child.user = it.user;
    child.noise_seed = it.noise_seed;
    try child.setTclVersion(ver);
    if (!child.is_safe) {
        // A child has the `tcl_platform` of its parent, as in Tcl, also
        // the values of the host in a tclsh.
        const saved = it.result;
        // The end of the compute limit or of the memory is an error of
        // the parent; each other error leaves the copy out.
        if (it.eval("array get ::tcl_platform")) |plat| {
            const words = [_]Value{ .{ .str = "array" }, .{ .str = "set" }, .{ .str = "::tcl_platform" }, try carry(it, child, plat) };
            _ = child.callWords(&words) catch |e| {
                if (e == error.OutOfMemory) return it.limitError(e);
            };
        } else |e| if (e == error.OutOfMemory or it.uncatchable()) return it.limitError(e);
        it.result = saved;
    } else {
        // A safe child knows less of the host, as in Tcl.
        _ = child.eval("unset -nocomplain ::tcl_platform(machine) ::tcl_platform(os) ::tcl_platform(osVersion) ::tcl_platform(user)") catch {};
    }
    // A child runs no interactive shell.
    try child.setVar("::tcl_interactive", .{ .int = 0 });
    child.tclsh_init = it.tclsh_init;
    // TCL_INTERP_DEBUG_FRAME in the environment turns on `interp debug
    // -frame` in a new interpreter, as in Tcl.
    if (it.getVarQuiet("::env(TCL_INTERP_DEBUG_FRAME)") catch null) |_| child.debug_frame = true;
    child.hosts.clock = it.hosts.clock;
    child.hosts.event = it.hosts.event;
    child.hosts.launch = it.hosts.launch;
    child.hosts.random = it.hosts.random;
    child.hosts.registry_allow = it.hosts.registry_allow;
    child.hosts.credential_allow = it.hosts.credential_allow;
    child.hosts.keychain_allow = it.hosts.keychain_allow;
    child.hosts.dde_allow = it.hosts.dde_allow;
    child.dde_strict = it.dde_strict;
    child.hosts.vm = it.hosts.vm;
    child.hosts.defaults_allow = it.hosts.defaults_allow;
    child.hosts.services_allow = it.hosts.services_allow;
    child.hosts.exec = it.hosts.exec;
    child.hosts.env = it.hosts.env;
    child.hosts.dbus_session = it.hosts.dbus_session;
    child.exec_env_array = it.exec_env_array;
    // A child has the network policy of its parent. No command of a
    // script changes it.
    child.hosts.net = it.hosts.net;
    // A child has the JIT only when its parent has it.
    @import("jit.zig").inherit(child, it);
    if (!child.is_safe) {
        // A child shares the jail of its parent through its own descriptor.
        if (comptime @import("fsroot.zig").files) {
            if (comptime @hasField(@TypeOf(it.chans), "limit")) try @import("chanlimit.zig").roomForChild(it, it);
            try @import("fsroot.zig").shareRoot(it, child);
            child.fs.cwd = try child.alloc().dupe(u8, it.fs.cwd);
            child.fs.path = try child.alloc().dupe(u8, it.fs.path);
        }
        // A child has no `thread` capability: a thread has one
        // interpreter that gets its messages. A child has no `vm`, so
        // the limits of `vm_host` count the guests of one interpreter.
        const no_thread = ~@as(u64, @backingInt(interp.Capability.thread) | @backingInt(interp.Capability.vm));
        const keep = caps orelse std.math.maxInt(u64);
        try child.allow((if (child.fs_ok()) it.capabilities else it.capabilities & ~@as(u64, 8 | 16)) & no_thread & keep);
        // `exit` and `load` of the parent, which no capability gives:
        // Tcl gives each child both. A parent with neither gives none.
        for ([_][]const u8{ "exit", "load" }) |n| {
            const pc = it.commands.get(n) orelse continue;
            if (eql(n, "load") and !listHasLoad(pc, caps)) continue;
            if (child.commands.get(n)) |cc| if (!replacesLoad(cc, pc)) continue;
            const ca = child.alloc();
            const c = try ca.create(interp.Command);
            c.* = .{ .name = n, .impl = pc.impl, .ctx = pc.ctx };
            try child.putCommand(ca, n, c);
        }
    }
    // A safe child has the event loop of its parent. A timer reaches
    // no host data. It gets each other capability of its parent as
    // hidden commands, as Tcl hides `exec`, `open`, and `file` in a safe
    // interpreter. A capability that the parent lacks gives no command,
    // not even a hidden one.
    if (child.is_safe) {
        const event = @backingInt(interp.Capability.event);
        const reach = (it.capabilities | it.hidden_caps) & (caps orelse std.math.maxInt(u64));
        try child.allow(reach & event);
        const no = event | @backingInt(interp.Capability.thread) | @backingInt(interp.Capability.vm);
        try giveCaps(it, child, reach & ~@as(u64, no), caps);
    }
    if (child.tclsh_init and !child.is_safe) try initScript(it, child);
    // A safe child reads the plain natives that it has in common with
    // the other safe children of `it` from one table (#2554). The first
    // safe child gives the table; it has run no script yet. The records
    // of the table are copies in the heap of `it`, which outlives each
    // child, so a child with a heap of its own reads them too (ztcl#2569).
    if (child.is_safe) {
        const base = it.safe_base orelse blk: {
            const b = try child.commands.makeBase(a);
            it.safe_base = b;
            break :blk b;
        };
        try child.commands.share(child.alloc(), base);
        child.epoch +%= 1;
    }
    return child;
}

const Claim = enum { ok, gone, exists };

/// Puts the new child `child` of `it` under its name. The command that has
/// the name goes first, with its delete traces, as in Tcl. A script of
/// them can delete `it` or make a child of the same name: the new child
/// ends then. `own` is true when `it` is the interpreter that runs the
/// command: its record stays to the end of the command.
fn claim(it: *Interp, name: []const u8, child: *Interp, caps: ?u64, own: bool) Error!Claim {
    errdefer release(child);
    // As Tcl_CreateObjCommand of Tcl 8.6 (tclBasic.c): a name with `::`,
    // such as `a::i` or `[namespace current]::i`, is relative to the
    // current namespace, and a plain name goes in the global namespace.
    const key = if (std.mem.indexOf(u8, name, "::") != null) try it.qualify(name) else name;
    _ = if (own) try cmds.replace(it, key) else try cmds.replaceGlobal(it, key);
    const end: Claim = if (!own and @import("event.zig").deleted(it)) .gone else if (it.children.contains(name)) .exists else .ok;
    if (end == .ok) try install(it, name, key, child, caps) else release(child);
    return end;
}

/// Makes the record and the command of the child `child` of `it`.
fn install(it: *Interp, name: []const u8, key: []const u8, child: *Interp, caps: ?u64) Error!void {
    const a = it.alloc();
    const c = try a.create(Child);
    c.* = .{ .name = try a.dupe(u8, name), .it = child };
    try it.children.put(a, c.name, c);
    // An error below frees the child, so the table drops it first.
    errdefer _ = it.children.remove(c.name);
    // A safe child of Tcl 8.6 runs `clock`, `min()`, and `max()` as
    // aliases to the commands of its parent (safe-2.3). A safe child of
    // Tcl 9 has only the alias `clock`, and keeps its own `clock` as a
    // hidden command, with the hidden subcommands `tcl:clock:add`,
    // `tcl:clock:format`, and `tcl:clock:scan` (ztcl#2427).
    if (child.is_safe) {
        const t9 = child.tcl9();
        for ([_][]const u8{ "::tcl::mathfunc::max", "::tcl::mathfunc::min", "clock" }) |n| {
            const plain = if (std.mem.startsWith(u8, n, "::")) n[2..] else n;
            if (t9 and !eql(plain, "clock")) continue;
            // `-capabilities` with no `clock` gives no alias either.
            if (eql(plain, "clock")) if (caps) |keep| if (keep & @backingInt(interp.Capability.clock) == 0) continue;
            if (!it.commands.contains(plain)) continue;
            const own = child.commands.fetchRemove(plain);
            if (t9 and !child.safe_strict) if (own) |kv| {
                try child.hidden.put(child.alloc(), "clock", kv.value);
                for ([_][]const u8{ "add", "format", "scan" }) |sub| try addSub(child, kv.value, sub, "tcl:clock:");
            };
            _ = try makeAlias(it, child, n, it, &.{.{ .str = n }});
        }
        // Tcl 9 hides `::tcl::unsupported::corotype` too.
        if (t9 and !child.safe_strict) if (child.commands.fetchRemove("tcl::unsupported::corotype")) |kv| {
            try child.hidden.put(child.alloc(), "tcl:unsupported:corotype", kv.value);
            child.epoch += 1;
        };
    }
    const cmd = try a.create(interp.Command);
    cmd.* = .{ .name = key, .impl = .{ .native = childCmd }, .ctx = c, .on_delete = childCmdGone };
    if (std.mem.lastIndexOf(u8, key, "::")) |ix| _ = try it.internNs(key[0..ix]);
    const prev = it.commands.get(key);
    try it.putCommand(a, key, cmd);
    it.epoch += 1;
    try cmds.takeImports(it, key, prev, cmd);
    // A child with a heap of its own starts from its live bytes: the
    // garbage of its setup does not count toward its limit (ztcl#2569).
    // The pages of that garbage go back to the system: this heap has no
    // sibling that uses them.
    if (child.isRoot()) {
        child.collect();
        if (child.heap.pool) |*p| _ = p.trim(0);
    }
}

/// In tclsh, a new child sources `init.tcl` of the folder of
/// TCL_LIBRARY when the variable is set and the file is there, as Tcl
/// finds its library (init.test 0.2). It needs `env` and `file`, and an
/// error of the script is no error of `interp create`. With no
/// TCL_LIBRARY, no `init.tcl` of the current folder is read.
fn initScript(it: *Interp, child: *Interp) Error!void {
    const need = @backingInt(interp.Capability.env) | @backingInt(interp.Capability.file);
    if (child.capabilities & need != need) return;
    const saved = it.result;
    defer it.result = saved;
    const lib = (it.getVarQuiet("::env(TCL_LIBRARY)") catch null) orelse return;
    const dir = try it.str(lib);
    if (dir.len == 0) return;
    const path = try std.fmt.allocPrint(child.alloc(), "{s}/init.tcl", .{dir});
    const words = [_]Value{ .{ .str = "file" }, .{ .str = "isfile" }, .{ .str = path } };
    const is = child.callWords(&words) catch return;
    if (!eql(try child.str(is), "1")) return;
    const src = [_]Value{ .{ .str = "source" }, .{ .str = path } };
    _ = child.callWords(&src) catch {};
    child.result = Value.empty;
}

/// The visible commands of a safe interpreter of Tcl 8.6 that a
/// capability of ztcl gives (`interp create -safe; info commands`).
pub const tcl_visible = std.StaticStringMap(void).initComptime(.{
    .{"chan"},                    .{"close"},                 .{"eof"},              .{"fblocked"},          .{"fcopy"},                   .{"flush"},            .{"gets"},                          .{"read"},           .{"seek"},           .{"tell"},
    .{"clock"},                   .{"time"},                  .{"pid"},              .{"interp"},            .{"after"},                   .{"timer"},            .{"update"},                        .{"vwait"},          .{"fileevent"},      .{"package"},
    // The package msgcat, which a safe interpreter of Tcl can load. Its
    // script is Tcl only, and runs with the commands of the child (ztcl#2634).
    .{"msgcat::mc"},              .{"msgcat::mcexists"},      .{"msgcat::mcflmset"}, .{"msgcat::mcflset"},   .{"msgcat::mcload"},          .{"msgcat::mclocale"}, .{"msgcat::mcloadedlocales"},       .{"msgcat::mcmax"},  .{"msgcat::mcmset"}, .{"msgcat::mcpackageconfig"},
    .{"msgcat::mcpackagelocale"}, .{"msgcat::mcpreferences"}, .{"msgcat::mcset"},    .{"msgcat::mcunknown"}, .{"msgcat::mcforgetpackage"}, .{"msgcat::mcn"},      .{"msgcat::mcpackagenamespaceget"}, .{"msgcat::mcutil"},
});

/// The hidden commands of a safe interpreter of Tcl 8.6
/// (`interp create -safe; interp hidden`), less `tcl:encoding:dirs` and
/// `tcl:file:*`, which `giveCaps` makes.
const tcl_hidden = std.StaticStringMap(void).initComptime(.{
    .{"cd"}, .{"encoding"}, .{"exec"}, .{"exit"}, .{"fconfigure"}, .{"file"}, .{"glob"}, .{"load"}, .{"open"}, .{"pwd"}, .{"socket"}, .{"source"}, .{"unload"},
});

/// The subcommands of `file` that Tcl hides in a safe interpreter, as
/// `tcl:file:NAME`. The others (`channels`, `join`, `pathtype`,
/// `separator`, `split`, `system`) read no file.
pub const file_hidden = [_][]const u8{
    "atime",    "attributes", "copy",  "delete", "dirname",    "executable", "exists",  "extension", "isdirectory", "isfile",
    "link",     "lstat",      "mkdir", "mtime",  "nativename", "normalize",  "owned",   "readable",  "readlink",    "rename",
    "rootname", "size",       "stat",  "tail",   "tempfile",   "type",       "volumes", "writable",
};

/// The subcommands of `file` that a safe interpreter of Tcl 9 also hides.
pub const file_hidden9 = [_][]const u8{ "home", "tempdir", "tildeexpand" };

pub fn fileHidden(it: *const Interp, sub: []const u8) bool {
    for (file_hidden) |n| if (eql(n, sub)) return true;
    if (it.tcl9()) for (file_hidden9) |n| if (eql(n, sub)) return true;
    return false;
}

/// A hidden command of one subcommand, such as `tcl:file:atime`: it runs
/// the command `base` with the subcommand first.
const SubCmd = struct { base: *interp.Command, sub: []const u8 };

fn subCall(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    // The command by its name: a hidden one, or one that `interp expose`
    // made visible.
    const name = try it.str(argv[0]);
    const self = it.hidden.get(name) orelse it.findCommand(name) orelse return it.fail("invalid command name \"{s}\"", .{name});
    if (self.impl != .native or self.impl.native != &subCall) return it.fail("invalid command name \"{s}\"", .{name});
    const sc: *SubCmd = @ptrCast(@alignCast(self.ctx.?));
    const words = try it.alloc().alloc(Value, argv.len + 1);
    words[0] = .{ .str = sc.base.name };
    words[1] = .{ .str = sc.sub };
    @memcpy(words[2..], argv[1..]);
    const guard = it.file_guard;
    it.file_guard = false;
    defer it.file_guard = guard;
    return it.call(sc.base, words, null);
}

/// Gives the safe interpreter `child` the commands of the capabilities
/// `bits`. One capability at a time, `allow` adds the commands, and the
/// bits that the call added leave the capabilities of the child for
/// `hidden_caps`, so no visible command gets them; `needs` of each new
/// command holds them.
///
/// With `safe_strict`, each new command is hidden: a command of a
/// namespace gets the token of Tcl, `ztcl:file` for `::ztcl::file`.
/// Else the child gets what the safe interpreter of Tcl has: a command of
/// its visible list stays visible, a command of its hidden list is
/// hidden, and another command goes. Then `file` hides its subcommands as
/// `tcl:file:NAME`, `encoding dirs` is `tcl:encoding:dirs`, and `exit`
/// and `load` of the parent are hidden commands of the child.
///
/// `listed` is the list of `-capabilities`, for `load`.
///
/// A command that the child had stays as it was, and a global variable
/// that a capability made goes (`env`, `auto_path`).
fn giveCaps(parent: *Interp, child: *Interp, bits: u64, listed: ?u64) Error!void {
    const a = child.alloc();
    const strict = child.safe_strict;
    const file_bits = @backingInt(interp.Capability.file) | @backingInt(interp.Capability.channels);
    if (comptime @import("fsroot.zig").files) {
        if (bits & file_bits != 0 and parent.fs_ok()) {
            if (comptime @hasField(@TypeOf(parent.chans), "limit")) try @import("chanlimit.zig").roomForChild(parent, parent);
            try @import("fsroot.zig").shareRoot(parent, child);
            child.fs.cwd = try a.dupe(u8, parent.fs.cwd);
            child.fs.path = try a.dupe(u8, parent.fs.path);
        }
    }
    const saved_result = child.result;
    defer child.result = saved_result;
    // The library of `package` sets `package unknown` to its procs,
    // which go below: the child keeps the handler that it had, as a
    // safe interpreter of Tcl has no library (#2443).
    const saved_unknown = child.pkg.unknown;
    defer child.pkg.unknown = saved_unknown;
    const vars_before = child.eval("info vars ::*") catch |e| blk: {
        try keepGoing(child, e);
        break :blk Value.empty;
    };
    const old_vars = try child.list(vars_before);
    var before: std.StringHashMapUnmanaged(*interp.Command) = .empty;
    var drop: std.ArrayList([]const u8) = .empty;
    // The commands of the child before: a new key of one of them (a
    // `rename` of the library) goes with no delete of the command.
    var first: std.AutoHashMapUnmanaged(*interp.Command, void) = .empty;
    var fi = child.commands.iterator();
    while (fi.next()) |e| try first.put(a, e.value_ptr.*, {});
    var rest = bits;
    while (rest != 0) {
        const bit = rest & (~rest +% 1);
        rest &= ~bit;
        before.clearRetainingCapacity();
        var iter = child.commands.iterator();
        while (iter.next()) |e| try before.put(a, e.key_ptr.*, e.value_ptr.*);
        const caps = child.capabilities;
        try child.allow(bit);
        const got = child.capabilities & ~caps;
        child.capabilities = caps;
        child.hidden_caps |= got;
        var moved: std.ArrayList([]const u8) = .empty;
        var now = child.commands.iterator();
        while (now.next()) |e| {
            if (before.get(e.key_ptr.*)) |was| {
                // The full `package` takes the place of the small one,
                // as a safe child of Tcl has it.
                if (was != e.value_ptr.* and !@import("pkg.zig").isSmall(was)) e.value_ptr.* = was;
            } else if (first.contains(e.value_ptr.*)) {
                // A new name of a command that the child had.
                try drop.append(a, e.key_ptr.*);
            } else {
                e.value_ptr.*.needs |= got;
                const key = e.key_ptr.*;
                if (strict or tcl_hidden.has(key)) {
                    try moved.append(a, key);
                } else if (!tcl_visible.has(key)) try drop.append(a, key);
            }
        }
        for (moved.items) |key| {
            const kv = child.commands.fetchRemove(key) orelse continue;
            const token = try std.mem.replaceOwned(u8, a, std.mem.trimStart(u8, key, ":"), "::", ":");
            try child.hidden.put(a, token, kv.value);
            @import("builtinens.zig").noteHidden(child, kv.value, true);
        }
    }
    // The commands that the safe interpreter of Tcl does not have go,
    // as `rename` deletes them.
    for (drop.items) |key| {
        const c = child.commands.get(key) orelse continue;
        if (first.contains(c)) {
            _ = child.commands.remove(key);
            continue;
        }
        const words = [_]Value{ .{ .str = "rename" }, .{ .str = try std.mem.concat(a, u8, &.{ "::", key }) }, .{ .str = "" } };
        _ = child.callWords(&words) catch |e| try keepGoing(child, e);
    }
    // Where the commands of msgcat are hidden (`safe_strict`), the child
    // does not say that it has the package (ztcl#2634).
    if (child.commands.get("msgcat::mc") == null) {
        _ = child.eval("if {[llength [info commands ::package]]} {catch {::package forget msgcat}}") catch |e| try keepGoing(child, e);
    }
    if (!strict) {
        if (child.hidden.get("file")) |f| {
            for (file_hidden) |sub| try addSub(child, f, sub, "tcl:file:");
            if (child.tcl9()) {
                for (file_hidden9) |sub| try addSub(child, f, sub, "tcl:file:");
                // Tcl 9 also hides two subcommands of `info`.
                if (child.commands.get("info")) |info| {
                    for ([_][]const u8{ "cmdtype", "nameofexecutable" }) |sub| try addSub(child, info, sub, "tcl:info:");
                }
            }
            // `file` itself reads no file: the subcommands that do are
            // the hidden ones.
            f.needs = 0;
            child.file_guard = true;
        }
        if (child.hidden.get("encoding")) |e| {
            try addSub(child, e, "dirs", "tcl:encoding:");
            if (child.tcl9()) try addSub(child, e, "system", "tcl:encoding:");
        }
        // `exit` and `load` of the parent, which no capability gives.
        for ([_][]const u8{ "exit", "load" }) |n| {
            if (child.commands.contains(n)) continue;
            const pc = parent.commands.get(n) orelse continue;
            if (eql(n, "load") and !listHasLoad(pc, listed)) continue;
            if (child.hidden.get(n)) |cc| if (!replacesLoad(cc, pc)) continue;
            const c = try a.create(interp.Command);
            c.* = .{ .name = n, .impl = pc.impl, .ctx = pc.ctx };
            try child.hidden.put(a, n, c);
        }
    }
    child.epoch += 1;
    // The variables that the capabilities made go.
    const vars_after = child.eval("info vars ::*") catch |e| blk: {
        try keepGoing(child, e);
        break :blk Value.empty;
    };
    for (try child.list(vars_after)) |v| {
        const n = try child.str(v);
        var old = false;
        for (old_vars) |o| {
            if (eql(try child.str(o), n)) old = true;
        }
        if (!old) {
            const words = [_]Value{ .{ .str = "unset" }, .{ .str = "-nocomplain" }, v };
            _ = child.callWords(&words) catch |e| try keepGoing(child, e);
        }
    }
}

/// A script of `giveCaps` that fails goes on to the next one, as a
/// `catch` in Tcl does, but an allocation error or the end of the memory
/// limit stops the create.
fn keepGoing(child: *Interp, e: Error) Error!void {
    if (e == error.OutOfMemory) return child.limitError(e);
}

/// Adds the hidden command PREFIX+SUB of `child`, which runs `base SUB`.
fn addSub(child: *Interp, base: *interp.Command, sub: []const u8, prefix: []const u8) Error!void {
    const a = child.alloc();
    const sc = try a.create(SubCmd);
    sc.* = .{ .base = base, .sub = sub };
    const token = try std.mem.concat(a, u8, &.{ prefix, sub });
    const c = try a.create(interp.Command);
    c.* = .{ .name = token, .impl = .{ .native = subCall }, .ctx = sc, .needs = base.needs };
    try child.hidden.put(a, token, c);
}

fn inTree(top: *const Interp, x: *const Interp) bool {
    var cur: ?*const Interp = x;
    while (cur) |c| : (cur = c.parent) {
        if (c == top) return true;
    }
    return false;
}

/// Removes each alias in the tree under `at` that goes into `gone`.
/// The count of commands of each interpreter in the tree under `at`.
fn treeCommands(at: *const Interp) usize {
    var n: usize = at.commands.count();
    var kids = at.children.valueIterator();
    while (kids.next()) |c| n +|= treeCommands(c.*.it);
    return n;
}

/// The alias of the command `c`, or null when `c` is no alias. An
/// execution trace puts its wrapper on the command, and the alias is
/// then under it.
fn aliasIn(c: *const interp.Command) ?*Alias {
    const impl = if (c.traces) |x| x.orig orelse c.impl else c.impl;
    if (impl != .native or impl.native != &aliasCall) return null;
    return @ptrCast(@alignCast(c.ctx.?));
}

fn dropAliases(at: *Interp, gone: *const Interp) void {
    var keys: std.ArrayList([]const u8) = .empty;
    var iter = at.commands.iterator();
    while (iter.next()) |e| {
        if (aliasIn(e.value_ptr.*)) |al| {
            if (inTree(gone, al.target)) keys.append(at.alloc(), e.key_ptr.*) catch {};
        }
    }
    for (keys.items) |k| _ = at.commands.remove(k);
    if (keys.items.len > 0) at.epoch += 1;
    // A hidden alias goes too: `interp expose` can make it a command again.
    keys.clearRetainingCapacity();
    var hid = at.hidden.iterator();
    while (hid.next()) |e| {
        if (aliasIn(e.value_ptr.*)) |al| {
            if (inTree(gone, al.target)) keys.append(at.alloc(), e.key_ptr.*) catch {};
        }
    }
    for (keys.items) |k| _ = interp.fetchGone(&at.hidden, k);
    var kids = at.children.valueIterator();
    while (kids.next()) |c| {
        if (c.*.it != gone) dropAliases(c.*.it, gone);
    }
}

/// True when code of the interpreter or of a descendant is running, also
/// of a deleted one, which is no longer in `children`.
fn busy(x: *const Interp) bool {
    if (x.active != 0 or x.leaving != 0) return true;
    var kids = x.children.valueIterator();
    while (kids.next()) |c| {
        if (busy(c.*.it)) return true;
    }
    return false;
}

/// The heap owner of `x`: null for the root of its tree.
pub fn ownOf(x: *Interp) ?*@import("heap.zig").Owner {
    return x.mem_own;
}

/// Keeps `x` in memory while a command works on it: a trace or a handler that
/// runs in the command can delete `x`, also when no script runs in `x`.
pub fn hold(x: *Interp) void {
    x.leaving += 1;
}

/// The end of `hold`. It frees `x` when a delete of it, or of one above, waited.
pub fn unhold(x: *Interp) void {
    x.leaving -= 1;
    if (x.doomed) reap(x);
}

fn rootOf(x: *Interp) *Interp {
    var root = x;
    while (root.parent) |p| root = p;
    return root;
}

/// `x` is no child of its parent any more, and is not free yet.
fn setApart(x: *Interp) void {
    if (x.is_apart) return;
    const root = rootOf(x);
    x.is_apart = true;
    x.apart_next = root.apart;
    root.apart = x;
}

fn endApart(x: *Interp) void {
    var at = &rootOf(x).apart;
    while (at.*) |y| : (at = &y.apart_next) if (y == x) {
        at.* = x.apart_next;
        return;
    };
}

/// Ends and frees `x`, which is no child of its parent any more.
fn release(x: *Interp) void {
    const owner = x.parent.?;
    setApart(x);
    // Runs last: the code below still reads `x`.
    defer {
        endApart(x);
        owner.heap.backing.destroy(x);
    }
    if (x.isRoot()) {
        // A child with a heap of its own (ztcl#2569) frees the heap.
        x.deinit();
        x.counter.detach();
        return;
    }
    const own = x.mem_own.?;
    const bytes = own.bytes;
    // The end of a channel runs its handler, which can call an alias of
    // the parent and so make `own` current again (ztcl#2579).
    x.deinit();
    if (x.heap.own == own) x.heap.setOwner(ownOf(owner));
    x.heap.dropOwner(own);
    // A collection in `x`, also one in its set-up, left it as the start of
    // the heap, and `grow_fn` writes there.
    if (x.heap.roots_ctx == @as(*anyopaque, @ptrCast(x))) x.heap.roots_ctx = owner;
    const root = owner.heapRoot();
    // The next safe point collects, and its sweep gives the pages of the
    // child back to the system (#2567).
    if (root.heap.giveBack(bytes)) root.counter.rearm(0);
    for (root.kids.items, 0..) |k, i| {
        if (k == x) {
            _ = root.kids.swapRemove(i);
            break;
        }
    }
}

/// Frees `x` and the interpreters above it that were deleted while they
/// ran, once nothing runs in them. A delete from inside a running
/// interpreter ends here. The lower one goes first: it still uses its
/// parent, which waits for it (`Interp.leaving`).
fn reap(x: *Interp) void {
    var cur: ?*Interp = x;
    while (cur) |c| {
        // The embedder frees a root, and `deinit` has no second start.
        const up = c.parent orelse return;
        if (c.ending) return;
        // The last call out of a deleted interpreter ends its children too.
        if (c.doomed and c.active == 0) doom(c);
        if (c.cut) {
            if (busy(c)) return;
            release(c);
            up.leaving -= 1;
        }
        cur = up;
    }
}

/// Marks `x` deleted, and stops the script that runs in it with the
/// error of Tcl. A child of `x` goes with `x`: when `x` runs, the script
/// of the child runs on until `x` ends, and else it stops now, as in Tcl
/// (tclInterp.c, Tcl_DeleteInterp, DeleteInterpProc).
fn doom(x: *Interp) void {
    x.doomed = true;
    if (x.active != 0) return x.cancelSelf(Interp.deleted_text);
    var kids = x.children.valueIterator();
    while (kids.next()) |c| if (busy(c.*.it)) doom(c.*.it);
}

/// True for the command of the child `c`, also below an execution trace.
fn isCommandOf(cmd: *const interp.Command, c: *Child) bool {
    const impl = if (cmd.traces) |x| x.orig orelse cmd.impl else cmd.impl;
    return impl == .native and impl.native == &childCmd and cmd.ctx == @as(?*anyopaque, @ptrCast(c));
}

/// Removes a child and frees it, or frees it later when it is running.
pub fn destroy(it: *Interp, name: []const u8) void {
    hold(it);
    defer unhold(it);
    const c = it.children.get(name) orelse return;
    dropCommand(it, c, true);
    // A delete trace can have deleted the child, and made a new one with
    // its name.
    if (it.children.get(name) == c) destroyOnly(it, name);
}

/// Removes the command of the child `c`, under the name it has now. With
/// `imports`, its imports go too, and their delete traces run. When a limit
/// stops that, the rest gives an error (`Child.gone`).
fn dropCommand(it: *Interp, c: *Child, imports: bool) void {
    var iter = it.commands.iterator();
    while (iter.next()) |e| {
        if (!isCommandOf(e.value_ptr.*, c)) continue;
        const key = e.key_ptr.*;
        // An import is another key of the same command.
        if (it.import_from.contains(key)) continue;
        _ = it.commands.remove(key);
        // The imports of a deleted command go away.
        if (imports) ns.dropImportsOf(it, key) catch {};
        break;
    }
    var hid = it.hidden.iterator();
    while (hid.next()) |e| if (isCommandOf(e.value_ptr.*, c)) {
        _ = it.hidden.remove(e.key_ptr.*);
        break;
    };
}

/// The delete of the command of a child deletes the child, as in Tcl.
fn childCmdGone(it: *Interp, cmd: *interp.Command) void {
    const c: *Child = @ptrCast(@alignCast(cmd.ctx.?));
    if (!c.gone) destroyOnly(it, c.name);
}

/// Removes a child and frees it, but not its command.
fn destroyOnly(it: *Interp, name: []const u8) void {
    // A handler of the child can delete `it` while the child ends.
    hold(it);
    defer unhold(it);
    const kv = interp.fetchGone(&it.children, name) orelse return;
    const child = kv.value.it;
    kv.value.gone = true;
    it.epoch += 1;
    const root = rootOf(it);
    dropAliases(root, child);
    // One in the tree of the child keeps its aliases until its own end.
    var apart = root.apart;
    while (apart) |x| : (apart = x.apart_next) if (!inTree(child, x)) dropAliases(x, child);
    limit.forget(root, child);
    @import("event.zig").forget(child);
    if (busy(child)) {
        // The script that runs in it stops at its next command, as in
        // Tcl, where each eval in a deleted interpreter fails.
        child.cut = true;
        setApart(child);
        it.leaving += 1;
        doom(child);
        return;
    }
    release(child);
    // An old copy of the command can keep this record. The next large
    // block can get the memory of the child, and the address in the
    // record then kept that block (ztcl#2630).
    @memset(std.mem.asBytes(kv.value), 0);
    kv.value.gone = true;
}

/// Frees all children, for `deinit` and `reset`. No delete trace runs: one
/// that makes a new child each time would never end.
pub fn destroyAll(it: *Interp) void {
    const was = it.ending;
    it.ending = true;
    defer it.ending = was;
    while (it.children.count() > 0) {
        var iter = it.children.keyIterator();
        const k = iter.next().?.*;
        dropCommand(it, it.children.get(k).?, false);
        destroyOnly(it, k);
    }
}

/// Lets the scan of the heap of `to` end at the `evalTop` that comes next.
/// `evalIn` holds nothing of that heap but the script or the words of the
/// call, and `evalTopBody` pins them for the owner of a heap. True for the
/// first entry into a heap by its owner.
fn markEntry(from: *Interp, to: *Interp) bool {
    if (to.heap == from.heap or !to.isRoot() or to.heap.scopes != 0) return false;
    to.heap.entry = @TypeOf(to.heap.*).entry_next;
    return true;
}

fn evalIn(it: *Interp, target: *Interp, words: []const Value, argv: []const Value, site: ?*Cmd) Error!Value {
    limits.dropIdleBelow(target);
    const a = target.alloc();
    // A pure list is one command: its items go to the child as words,
    // with no text and no parse, as `eval` runs it in one interpreter
    // (ztcl#2114).
    if (target != it and words.len == 1 and words[0] == .list and words[0].list.obj.str_for != words[0].list.len and words[0].list.len > 0) {
        const items = words[0].list.items();
        const copy = try a.alloc(Value, items.len);
        for (items, copy) |v, *o| o.* = try carry(it, target, v);
        const mark = try it.beginBodies(argv, &.{@intFromPtr(copy.ptr)});
        defer it.endProcBody(mark);
        const s = enter(it, target);
        target.gc.token = mark != null;
        const first = markEntry(it, target);
        target.allow_exceptions = true;
        const r = target.evalTopWords(copy);
        target.allow_exceptions = false;
        if (first) target.heap.entry = 0;
        const out = if (r) |v| carry(target, it, v) else |e| passErrorAfter(it, target, e);
        leave(it, target, s);
        return unlessCanceled(it, out);
    }
    var text: std.ArrayList(u8) = .empty;
    for (words, 0..) |v, i| {
        if (i > 0) try text.append(a, ' ');
        try text.appendSlice(a, try it.str(v));
    }
    if (target == it) return it.evalScript(try it.compile(text.items));
    // A literal word of a file keeps its place in the child, as in Tcl.
    var place: ?infoframe.FileLine = null;
    if (words.len == 1) if (site) |c| {
        const lo = @intFromPtr(argv.ptr);
        const w = @intFromPtr(words.ptr);
        if (w >= lo and w < lo + argv.len * @sizeOf(Value)) place = try infoframe.wordFileLine(it, c, (w - lo) / @sizeOf(Value));
    };
    const script = try target.compile(try a.dupe(u8, text.items));
    if (place) |pl| {
        script.place_line = pl.line;
        script.place_file = try a.dupe(u8, pl.file);
        script.place_cont_src = try a.dupe(u8, pl.cont_src);
        script.place_cont_val = try a.dupe(u8, pl.cont_val);
    }
    // A direct call of a precise build keeps the clean chain in the child,
    // so a child on the heap of its parent collects while it runs. With no
    // collection, the limit of `interp limit memory` counted the values that
    // the child dropped (ztcl#2624). After the pins, this frame holds no
    // other value of the heap that it reads again.
    const mark = try it.beginBodies(argv, &.{@intFromPtr(script)});
    defer it.endProcBody(mark);
    var unwind: limits.IdleUnwind = .{};
    unwind.of(target);
    const s = enter(it, target);
    target.gc.token = mark != null;
    const first = markEntry(it, target);
    target.allow_exceptions = true;
    const r = target.evalTop(script);
    target.allow_exceptions = false;
    if (first) target.heap.entry = 0;
    if (r) |_| {} else |e| if (e == error.TclError) try evalContext(target);
    const out = if (r) |v| carry(target, it, v) else |e| passErrorAfter(it, target, e);
    leave(it, target, s);
    unwind.back(target);
    return unlessCanceled(it, out);
}

/// The trace of an error of `interp eval` in the child:
/// Tcl 9 adds the line of the command in the script when it is not line
/// 1 and the trace does not end with a line already (generic/tclResult.c:
/// TclTransferResult, interp-26.9, safe-15.2).
fn evalContext(t: *Interp) Error!void {
    if (!t.tcl9()) return;
    const a = t.alloc();
    const info = t.str(t.getVarPlain("::errorInfo") catch return) catch return;
    if (t.err.proc_line <= 1 or info.len == 0 or info[info.len - 1] == ')') return;
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, info);
    try out.print(a, "\n    (\"interp eval\" body line {d})", .{t.err.proc_line});
    t.setVar("::errorInfo", .{ .str = out.items }) catch {};
}

/// Runs a command in `target`, as `interp eval` does, and gives the
/// result or the error to `it`. The words are `prefix`, which are values
/// of `target`, and then `words`, which are values of `it`. A handler of
/// a channel runs so in the interpreter that made it.
pub fn callIn(it: *Interp, target: *Interp, prefix: []const Value, words: []const Value) Error!Value {
    const copy = try target.alloc().alloc(Value, prefix.len + words.len);
    @memcpy(copy[0..prefix.len], prefix);
    if (target == it) {
        @memcpy(copy[prefix.len..], words);
        return it.callWords(copy);
    }
    for (words, copy[prefix.len..]) |v, *o| o.* = try carry(it, target, v);
    const s = enter(it, target);
    defer leave(it, target, s);
    const was = target.allow_exceptions;
    target.allow_exceptions = true;
    defer target.allow_exceptions = was;
    return if (target.evalTopWords(copy)) |v| carry(target, it, v) else |e| passError(it, target, e);
}

fn passErrorAfter(from: *Interp, to: *Interp, e: Error) Error!Value {
    return passError(from, to, e);
}

pub fn aliasCall(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    const self = try it.selfCommand(argv) orelse return it.fail("invalid command name \"{s}\"", .{try it.str(argv[0])});
    const al: *Alias = @ptrCast(@alignCast(self.ctx.?));
    return aliasRun(it, argv, al) catch |e| {
        if (e == error.TclError) try rewriteWrongArgs(it, al, argv[0]);
        return e;
    };
}

/// The message of a `wrong # args` error of the target of an alias, in
/// the words of the call, as Tcl gives it: the words that the alias
/// inserted become the name of the alias. With `interp alias {} a {}
/// setx` and `proc setx x`, `a 1 2` gives "wrong # args: should be "a
/// x"". The usage must start with the target, so the error of a command
/// that the target runs keeps its message.
fn rewriteWrongArgs(it: *Interp, al: *const Alias, name: Value) Error!void {
    if (al.words.len == 0) return;
    const code = it.str(it.err.code) catch return;
    if (!eql(code, "TCL WRONGARGS")) return;
    const head = "wrong # args: should be \"";
    const msg = it.str(it.result) catch return;
    if (!std.mem.startsWith(u8, msg, head) or msg.len < head.len + 1 or msg[msg.len - 1] != '"') return;
    // A usage that is no list, such as two forms with "or" between them,
    // keeps the message: the failed parse must not replace it (safe-11.7).
    const saved = .{ it.result, it.err.code };
    const shown = it.list(.{ .str = msg[head.len .. msg.len - 1] }) catch {
        it.result, it.err.code = saved;
        return;
    };
    if (shown.len < al.words.len) return;
    if (!ns.sameCommand(try it.str(shown[0]), try al.target.str(al.words[0]))) return;
    const a = it.alloc();
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, head);
    try ns.addWord(a, &out, try it.str(name), true);
    for (shown[al.words.len..]) |w| try ns.addWord(a, &out, try it.str(w), false);
    try out.append(a, '"');
    it.result = .{ .str = out.items };
    // The trace of an alias into another interpreter starts with the
    // message of the target: it gets the new message too.
    if (std.mem.startsWith(u8, it.err.info.items, msg)) {
        var info: std.ArrayList(u8) = .empty;
        try info.appendSlice(a, out.items);
        try info.appendSlice(a, it.err.info.items[msg.len..]);
        it.err.info = info;
    }
}

fn aliasRun(it: *Interp, argv: []const Value, al: *const Alias) Error!Value {
    try it.checkNative();
    if (it.nest >= it.max_nest) return it.levelFail();
    if (al.target == it) {
        it.nest += 1;
        defer it.nest -= 1;
        const words = try it.alloc().alloc(Value, al.words.len + argv.len - 1);
        @memcpy(words[0..al.words.len], al.words);
        @memcpy(words[al.words.len..], argv[1..]);
        // The target of an alias is a name of the global namespace, as
        // in Tcl, also when the alias runs in another namespace.
        const keep = trace.passKeep(it, argv, words);
        defer it.traces.keep = keep;
        return callTarget(it, words, false);
    }
    const t = al.target;
    // Each eval in a deleted interpreter fails, as in Tcl.
    if (t.doomed) return it.failCode("TCL IDELETE {" ++ Interp.deleted_text ++ "}", Interp.deleted_text, .{});
    const words = try t.alloc().alloc(Value, al.words.len + argv.len - 1);
    if (t.heap == it.heap) @memcpy(words[0..al.words.len], al.words) else {
        for (al.words, words[0..al.words.len]) |v, *o| o.* = try carry(it, t, v);
    }
    for (argv[1..], words[al.words.len..]) |v, *o| o.* = try carry(it, t, v);
    const s = enter(it, t);
    const r = callTarget(t, words, true) catch |e| blk: {
        // The target is at level 0 when no eval runs in it: a return
        // there ends as in `evalTopInner`, as in Tcl_EvalObjv (generic/tclBasic.c).
        if (s.nest == 0 and s.depth == 0) switch (e) {
            error.TclReturn => if (t.ret_level <= 1) switch (t.ret_code) {
                .ok => break :blk t.result,
                .@"error", .@"return" => {},
                else => break :blk t.unexpectedResult(e),
            } else break :blk t.unexpectedCode(e),
            // A break, a continue, or another code is an error at level
            // 0, as in TEOV_Exception (generic/tclBasic.c, core-8-6-16).
            error.TclBreak, error.TclContinue, error.TclCustom => break :blk t.unexpectedResult(e),
            else => {},
        };
        break :blk e;
    };
    const out = if (r) |v| carry(t, it, v) else |e| blk: {
        if (e == error.TclError) t.finishError() catch {};
        break :blk passErrorAfter(it, t, e);
    };
    leave(it, t, s);
    return unlessCanceled(it, out);
}

/// Calls the target of an alias in `t`. The command name counts from the
/// global namespace, as in Tcl (AliasObjCmd). The namespace of `t` stays.
fn callTarget(t: *Interp, words: []Value, other: bool) Error!Value {
    const tname = try t.str(words[0]);
    if (!std.mem.startsWith(u8, tname, "::")) {
        const full = try std.mem.concat(t.alloc(), u8, &.{ "::", tname });
        if (t.findCommand(full)) |c| {
            // The words keep the name of the alias target for the traces.
            // A command with traces finds itself by the full name.
            return trace.callNamed(t, c, full, words, null);
        }
    }
    // A missing target finds the name of its unknown handler from the
    // global namespace (namespace-52.11).
    _ = other;
    if (t.findCommand(tname) == null) t.spaces.unknown_global = true;
    defer t.spaces.unknown_global = false;
    return t.callWords(words);
}

pub fn makeAlias(it: *Interp, src: *Interp, src_name: []const u8, target: *Interp, words: []const Value) Error!Value {
    const a = src.alloc();
    if (words.len > 0) try checkLoop(it, src, src_name, target, try it.str(words[0]));
    // The words live in the heap of the alias record, the heap of
    // `src`: a target with a heap of its own gets copies at each call
    // (`aliasRun`), so no record of one heap points into another
    // (ztcl#2569).
    const home = if (src.heap == target.heap) target else src;
    const copy = try home.alloc().alloc(Value, words.len);
    for (words, copy) |v, *o| o.* = try carry(it, home, v);
    const al = try a.create(Alias);
    // The name of an alias counts from the global namespace, as in Tcl,
    // also when the command runs in another namespace.
    const name = try src.qualify(if (std.mem.startsWith(u8, src_name, "::")) src_name else try std.mem.concat(a, u8, &.{ "::", src_name }));
    // `findAlias` finds the alias at its token only when both names agree.
    if (!eql(std.mem.trimStart(u8, src_name, ":"), std.mem.trimStart(u8, name, ":"))) src.alias_moved = true;
    // A token that a renamed alias has already becomes the full name,
    // as in Tcl.
    const token = if (findAlias(src, src_name, name)) |_| try std.mem.concat(a, u8, &.{ "::", std.mem.trimStart(u8, name, ":") }) else try a.dupe(u8, src_name);
    al.* = .{ .token = token, .target = target, .words = copy, .source_name = name, .prefix = try value.newList(a, blk: {
        const tmp = try a.alloc(Value, words.len);
        for (words, tmp) |v, *o| o.* = try carry(it, src, v);
        break :blk tmp;
    }) };
    try @import("builtinens.zig").defining(src, name);
    // A namespace that is missing comes with the alias, as in Tcl.
    const key = std.mem.trimStart(u8, name, ":");
    if (std.mem.lastIndexOf(u8, key, "::")) |k| _ = try src.internNs(try a.dupe(u8, key[0..k]));
    // The alias deletes the command that it replaces, as in Tcl. A script
    // of the delete, or the end of the command of a child, can delete
    // `src` or the target, which stays in memory until `reap`.
    var prev: ?*interp.Command = null;
    target.active += 1;
    const kept = cmds.replaceIn(it, src, name, &prev);
    const lost = @import("event.zig").deleted(target);
    target.active -= 1;
    reap(target);
    if (lost) {
        if (kept catch false) {
            _ = src.commands.remove(name);
            src.epoch += 1;
        }
        return it.failCode("TCL OPERATION INTERP ALIAS", "cannot define or rename alias \"{s}\": interpreter deleted", .{src_name});
    }
    if (!try kept) return .{ .str = src_name };
    const cmd = try a.create(interp.Command);
    cmd.* = .{ .name = name, .impl = .{ .native = aliasCall }, .ctx = al };
    try src.putCommand(a, name, cmd);
    src.epoch += 1;
    try cmds.takeImports(src, name, prev, cmd);
    return .{ .str = try it.alloc().dupe(u8, src_name) };
}

/// Fails when an alias `name` of `src` with the target command `first`
/// of `target` would call itself: the chain of aliases from the target
/// comes back to `name` of `src`. Names count from the global
/// namespace, as `aliasCall` finds them.
fn checkLoop(it: *Interp, src: *Interp, name: []const u8, target: *Interp, first: []const u8) Error!void {
    const own = std.mem.trimStart(u8, name, ":");
    var t = target;
    var cmd = first;
    var steps: usize = 0;
    while (steps < 1000) : (steps += 1) {
        const bare = std.mem.trimStart(u8, cmd, ":");
        if (t == src and eql(bare, own)) {
            return it.failCode("TCL OPERATION INTERP ALIASLOOP", "cannot define or rename alias \"{s}\": would create a loop", .{name});
        }
        const c = t.findCommand(try std.mem.concat(it.alloc(), u8, &.{ "::", bare })) orelse return;
        const al = aliasIn(c) orelse return;
        if (al.words.len == 0) return;
        t = al.target;
        cmd = try al.target.str(al.words[0]);
    }
}

/// The check of `rename` for an alias: the new name must not make a
/// loop. Other commands pass.
pub fn checkRename(it: *Interp, c: *const interp.Command, new_name: []const u8) Error!void {
    const al = aliasIn(c) orelse return;
    it.alias_moved = true;
    if (al.words.len == 0) return;
    try checkLoop(it, it, new_name, al.target, try al.target.str(al.words[0]));
}

fn aliasInfo(it: *Interp, src: *Interp, name: []const u8) Error!Value {
    // A name that is not an alias gives an empty list, as in Tcl 8.6.
    const found = findAlias(src, name, null) orelse return Value.empty;
    return carry(src, it, found.al.prefix);
}

/// The alias of `src` with the token `token`, and its key in the table
/// of commands. `skip` is a key to leave out: the command that a new
/// alias replaces.
fn findAlias(src: *Interp, token: []const u8, skip: ?[]const u8) ?struct { key: []const u8, al: *Alias, hidden: bool } {
    // An alias has its token as its name, until a rename, a hide, or an
    // expose moves it. So one lookup finds it, and a walk of the table is
    // for the moved ones only.
    const plain = std.mem.trimStart(u8, token, ":");
    const left_out = if (skip) |k| eql(plain, std.mem.trimStart(u8, k, ":")) else false;
    if (!left_out) if (src.commands.get(plain)) |c| if (aliasIn(c)) |al| {
        if (eql(al.token, token)) return .{ .key = src.commands.getKey(plain).?, .al = al, .hidden = false };
    };
    if (!src.alias_moved) return null;
    // A hidden alias is still an alias of the interpreter, as in Tcl.
    inline for ([_]bool{ false, true }) |in_hidden| {
        var iter = if (in_hidden) src.hidden.iterator() else src.commands.iterator();
        while (iter.next()) |e| {
            const c = e.value_ptr.*;
            if (!in_hidden) if (skip) |k| if (eql(e.key_ptr.*, std.mem.trimStart(u8, k, ":"))) continue;
            // An import is another key of the same command.
            if (!in_hidden and src.import_from.contains(e.key_ptr.*)) continue;
            const al = aliasIn(c) orelse continue;
            if (eql(al.token, token)) return .{ .key = e.key_ptr.*, .al = al, .hidden = in_hidden };
        }
    }
    return null;
}

/// `interp alias PATH TOKEN {}`: deletes the command of the alias with
/// that token, also after a rename.
fn deleteAlias(it: *Interp, src: *Interp, token: []const u8) Error!Value {
    const found = findAlias(src, token, null) orelse return it.failCode(try std.fmt.allocPrint(it.alloc(), "TCL LOOKUP ALIAS {s}", .{token}), "alias \"{s}\" not found", .{token});
    if (found.hidden) _ = src.hidden.remove(found.key) else {
        const key = try src.alloc().dupe(u8, found.key);
        _ = src.commands.remove(key);
        // The imports of a deleted command go away.
        try @import("ns.zig").dropImportsOf(src, key);
    }
    src.epoch += 1;
    return Value.empty;
}

/// The target interpreter and the words of alias `name` of `src`, for
/// `Tcl_GetAlias` of a C package. Null when `name` is not an alias.
pub fn aliasOf(src: *Interp, name_in: []const u8) Error!?struct { target: *Interp, words: []const Value } {
    const name = if (std.mem.startsWith(u8, name_in, "::")) name_in else try std.mem.concat(src.alloc(), u8, &.{ "::", name_in });
    const c = src.findCommand(name) orelse return null;
    const al = aliasIn(c) orelse return null;
    return .{ .target = al.target, .words = al.words };
}

/// The target interpreter and the words of the alias command `c`, or
/// null when `c` is no alias (`captree_tests.zig`).
pub fn aliasOfCommand(c: *const interp.Command) ?struct { target: *Interp, words: []const Value } {
    const al = aliasIn(c) orelse return null;
    return .{ .target = al.target, .words = al.words };
}

fn aliasNames(it: *Interp, src: *Interp) Error!Value {
    var out: std.ArrayList(Value) = .empty;
    try cmds.chargeEntries(it, src.commands.count());
    var iter = src.commands.iterator();
    while (iter.next()) |e| {
        if (aliasIn(e.value_ptr.*)) |al| {
            try out.append(it.alloc(), .{ .str = try it.alloc().dupe(u8, al.token) });
        }
    }
    var hid = src.hidden.iterator();
    while (hid.next()) |e| {
        if (aliasIn(e.value_ptr.*)) |al| {
            try out.append(it.alloc(), .{ .str = try it.alloc().dupe(u8, al.token) });
        }
    }
    return value.wrapList(it.alloc(), out.items);
}

pub fn hideCmd(it: *Interp, target: *Interp, name: []const u8, as: []const u8) Error!Value {
    const kv = target.commands.fetchRemove(name) orelse return it.fail("unknown command \"{s}\"", .{name});
    try target.hidden.put(target.alloc(), try target.alloc().dupe(u8, as), kv.value);
    if (aliasIn(kv.value) != null) target.alias_moved = true;
    @import("builtinens.zig").noteHidden(target, kv.value, true);
    target.epoch += 1;
    return Value.empty;
}

pub fn exposeCmd(it: *Interp, target: *Interp, name: []const u8, as: []const u8) Error!Value {
    const kv = interp.fetchGone(&target.hidden, name) orelse return it.fail("unknown hidden command \"{s}\"", .{name});
    if (aliasIn(kv.value) != null) target.alias_moved = true;
    try target.putCommand(target.alloc(), try target.alloc().dupe(u8, as), kv.value);
    // An exposed command of a capability gives the child that
    // capability, a subset of the capabilities of its parent.
    target.capabilities |= kv.value.needs;
    @import("builtinens.zig").noteHidden(target, kv.value, false);
    // The command has the new name for its traces, as in Tcl. An import
    // keeps the name of its origin.
    if (!eql(kv.value.name, as) and target.commands.get(kv.value.name) != kv.value) {
        kv.value.name = target.commands.getKey(as).?;
        if (comptime @import("features.zig").on("oo")) @import("oo.zig").commandRenamed(kv.value, kv.value.name);
    }
    target.epoch += 1;
    return Value.empty;
}

fn hiddenNames(it: *Interp, target: *Interp) Error!Value {
    var out: std.ArrayList(Value) = .empty;
    var iter = target.hidden.keyIterator();
    while (iter.next()) |k| try out.append(it.alloc(), .{ .str = try it.alloc().dupe(u8, k.*) });
    return value.wrapList(it.alloc(), out.items);
}

fn invokeHidden(it: *Interp, target: *Interp, all: []const Value, who: ?[]const u8) Error!Value {
    var global = false;
    var space: ?[]const u8 = null;
    var i: usize = 0;
    while (i < all.len) : (i += 1) {
        const o = try it.str(all[i]);
        if (o.len == 0 or o[0] != '-') break;
        if (eql(o, "--")) {
            i += 1;
            break;
        }
        // The later of -global and -namespace wins, as in Tcl.
        if (eql(o, "-global")) {
            global = true;
            space = null;
        } else if (eql(o, "-namespace")) {
            if (i + 1 >= all.len) return usage(it, who, "invokehidden", "?-namespace ns? ?-global? ?--? cmd ?arg ..?");
            i += 1;
            space = try it.str(all[i]);
            global = false;
        } else return it.failCode(try std.fmt.allocPrint(it.alloc(), "TCL LOOKUP INDEX option {s}", .{o}), "bad option \"{s}\": must be -global, -namespace, or --", .{o});
    }
    const words = all[i..];
    if (words.len == 0) return usage(it, who, "invokehidden", "?-namespace ns? ?-global? ?--? cmd ?arg ..?");
    const name = try it.str(words[0]);
    const c = target.hidden.get(name) orelse return it.failCode(try std.fmt.allocPrint(it.alloc(), "TCL LOOKUP HIDDENTOKEN {s}", .{name}), "invalid hidden command name \"{s}\"", .{name});
    const argv = try target.alloc().alloc(Value, words.len);
    for (words, argv) |v, *o| o.* = try carry(it, target, v);
    // The command has the capabilities that it needs while it runs.
    const caps = target.capabilities;
    target.capabilities |= c.needs;
    if (target == it) {
        defer target.capabilities = caps;
        return callHidden(target, c, argv, global, space);
    }
    const s = enter(it, target);
    const r = callHidden(target, c, argv, global, space);
    // `leave` frees the child when the command deleted it, so the
    // capabilities go back before it.
    target.capabilities = caps;
    const out = if (r) |v| carry(target, it, v) else |e| blk: {
        if (e == error.TclError) {
            // The hidden command is a command of the child, as Tcl gives
            // it in the trace (interp-20.50.1).
            if (value.newList(target.alloc(), argv)) |l| {
                if (target.str(l)) |text| target.addErrorText(text) catch {} else |_| {}
            } else |_| {}
            target.finishError() catch {};
        }
        break :blk passErrorAfter(it, target, e);
    };
    leave(it, target, s);
    return unlessCanceled(it, out);
}

/// Runs a hidden command of `t`: in the frame of the caller, or in a
/// frame of a namespace on top of the global frame, as `namespace eval`
/// does, with `-namespace`. A new namespace is made. `-global` is the
/// global namespace, so `info level` gives 1 there, as in Tcl.
fn callHidden(t: *Interp, c: *interp.Command, argv: []const Value, global: bool, space_in: ?[]const u8) Error!Value {
    const space = if (global) "::" else space_in;
    const saved_hidden = t.hidden_call;
    t.hidden_call = .{ .cmd = c, .argv = argv.ptr };
    defer t.hidden_call = saved_hidden;
    const saved = t.frame;
    const saved_ns = t.ns;
    defer {
        t.frame = saved;
        t.setNs(saved_ns);
    }
    if (space) |text| {
        const name = std.mem.trimStart(u8, text, ":");
        t.setNs(try t.internNs(if (std.mem.startsWith(u8, text, "::") or saved_ns.len == 0) name else try std.fmt.allocPrint(t.alloc(), "{s}::{s}", .{ saved_ns, name })));
        t.frame = &t.global;
        const f = try t.pushFrame(argv);
        defer t.popFrame();
        f.ns = t.ns;
        f.space = t.ns;
        return t.call(c, argv, null);
    }
    return t.call(c, argv, null);
}

/// The error of `interp alias` with a wrong count of words, in the
/// words of the Tcl version of the interpreter.
fn aliasUsage(it: *Interp) Error {
    if (it.tcl == .v8_6) return it.wrongArgs("interp alias slavePath slaveCmd ?masterPath masterCmd? ?arg ...?");
    return it.wrongArgs("interp alias childPath childCmd ?targetPath targetCmd? ?arg ...?");
}

/// The error of a wrong count of words, in the form of the command
/// `interp` (`interp SUB path ...`) or of the command of a child
/// (`NAME SUB ...`).
fn usage(it: *Interp, who: ?[]const u8, sub: []const u8, rest: []const u8) Error {
    const sep: []const u8 = if (rest.len > 0) " " else "";
    if (who) |w| return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s} {s}{s}{s}\"", .{ w, sub, sep, rest });
    return it.failCode("TCL WRONGARGS", "wrong # args: should be \"interp {s} path{s}{s}\"", .{ sub, sep, rest });
}

/// The subcommands that a path and the command of a child have.
fn common(it: *Interp, target: *Interp, sub: []const u8, args: []const Value, who: ?[]const u8, argv: []const Value, site: ?*Cmd) Error!?Value {
    if (eql(sub, "eval")) {
        if (args.len < 1) return usage(it, who, sub, "arg ?arg ...?");
        return try evalIn(it, target, args, argv, site);
    }
    // What a safe interpreter may not do, as in Tcl. A safe child of
    // ztcl has no `interp`, but an embedder can give one `interp`.
    if (it.is_safe) {
        if (eql(sub, "hide")) return it.failCode("TCL OPERATION INTERP UNSAFE", "permission denied: safe interpreter cannot hide commands", .{});
        if (eql(sub, "expose")) return it.failCode("TCL OPERATION INTERP UNSAFE", "permission denied: safe interpreter cannot expose commands", .{});
        if (eql(sub, "invokehidden")) return it.failCode("TCL OPERATION INTERP UNSAFE", "not allowed to invoke hidden commands from safe interpreter", .{});
        if (eql(sub, "marktrusted") and args.len == 0) return it.failCode("TCL OPERATION INTERP UNSAFE", "permission denied: safe interpreter cannot mark trusted", .{});
        if (eql(sub, "recursionlimit") and args.len == 1) return it.failCode("TCL OPERATION INTERP UNSAFE", "permission denied: safe interpreters cannot change recursion limit", .{});
    }
    // These take no word after the path; `interp` checks its own form.
    if (args.len != 0 and (eql(sub, "issafe") or eql(sub, "aliases") or eql(sub, "hidden") or eql(sub, "marktrusted"))) return usage(it, who, sub, "");
    if (eql(sub, "issafe")) return .{ .int = @intFromBool(target.is_safe) };
    if (eql(sub, "aliases")) return try aliasNames(it, target);
    if (eql(sub, "hidden")) return try hiddenNames(it, target);
    if (eql(sub, "hide")) {
        if (args.len < 1 or args.len > 2) return usage(it, who, sub, "cmdName ?hiddenCmdName?");
        const n = try it.str(args[0]);
        const as = if (args.len == 2) try it.str(args[1]) else n;
        // The checks of Tcl: a token has no namespace, and only a
        // command of the global namespace hides.
        if (std.mem.indexOf(u8, as, "::") != null) return it.failCode("TCL VALUE HIDDENTOKEN", "cannot use namespace qualifiers in hidden command token (rename)", .{});
        // The name counts from the global namespace, also when the
        // child runs in another one (interp-28.1).
        const global_name = try std.mem.concat(it.alloc(), u8, &.{ "::", std.mem.trimStart(u8, n, ":") });
        const key = target.commandKey(global_name) orelse return it.failCode(try std.fmt.allocPrint(it.alloc(), "TCL LOOKUP COMMAND {s}", .{n}), "unknown command \"{s}\"", .{n});
        if (std.mem.indexOf(u8, key, "::") != null) return it.failCode("TCL HIDE NON_GLOBAL", "can only hide global namespace commands (use rename then hide)", .{});
        return try hideCmd(it, target, key, as);
    }
    if (eql(sub, "expose")) {
        if (args.len < 1 or args.len > 2) return usage(it, who, sub, "hiddenCmdName ?cmdName?");
        const n = try it.str(args[0]);
        const as = if (args.len == 2) try it.str(args[1]) else n;
        if (std.mem.indexOf(u8, as, "::") != null) return it.failCode("TCL EXPOSE NON_GLOBAL", "cannot expose to a namespace (use expose to toplevel, then rename)", .{});
        if (!target.hidden.contains(n)) return it.failCode(try std.fmt.allocPrint(it.alloc(), "TCL LOOKUP HIDDENTOKEN {s}", .{n}), "unknown hidden command \"{s}\"", .{n});
        return try exposeCmd(it, target, n, as);
    }
    if (eql(sub, "invokehidden")) return try invokeHidden(it, target, args, who);
    // Tcl 9.1 `interp set`: reads or writes a variable in the current frame
    // of the target (Tcl_InterpObjCmd and ChildObjCmd in generic/tclInterp.c).
    if (it.tcl9() and eql(sub, "set")) {
        if (args.len < 1 or args.len > 2) return usage(it, who, sub, "varName ?value?");
        const a = target.alloc();
        var words: [3]Value = .{ .{ .str = "set" }, .{ .str = try a.dupe(u8, try it.str(args[0])) }, undefined };
        if (args.len == 2) words[2] = .{ .str = try a.dupe(u8, try it.str(args[1])) };
        if (target == it) return try it.callWords(words[0 .. args.len + 1]);
        const s = enter(it, target);
        const r = target.callWords(words[0 .. args.len + 1]);
        // `set` runs no script, so the child has no errorInfo to carry.
        const out = if (r) |v| carry(target, it, v) else |e| blk: {
            if (e != error.TclError) break :blk passErrorAfter(it, target, e);
            it.result = carry(target, it, target.result) catch return error.OutOfMemory;
            it.err.code = carry(target, it, target.err.code) catch return error.OutOfMemory;
            it.err.active = true;
            it.err.info = .empty;
            it.err.info.appendSlice(it.alloc(), it.result.str) catch return error.OutOfMemory;
            break :blk e;
        };
        leave(it, target, s);
        return @as(?Value, try out);
    }
    if (eql(sub, "recursionlimit")) {
        if (args.len > 1) return usage(it, who, sub, "?newlimit?");
        if (args.len == 1) {
            const n = if (it.tcl9()) args[0].asIntStrict() orelse blk: {
                // Tcl 9.1 reads a size here: a big integer overflows.
                if (args[0] != .double and @import("bigint.zig").isIntegerText(try it.str(args[0])))
                    return it.failCode("ARITH IOVERFLOW {integer value too large to represent}", "integer value too large to represent", .{});
                break :blk try it.int86(args[0]);
            } else try it.int86(args[0]);
            if (n <= 0) return it.failCode("TCL OPERATION INTERP BADLIMIT", "recursion limit must be > 0", .{});
            // The limit of the native stack stays: a deeper script fails
            // with the same error before it can crash the host. Tcl has
            // one limit for the levels of procs and of nested scripts,
            // so the limit of the nesting grows with the recursion limit:
            // a command substitution adds a level of nesting in ztcl and
            // none in the bytecode of Tcl (stack-3.1).
            target.max_depth = @intCast(n);
            target.max_nest = @intCast(@max(interp.default_max_nest, @min(@as(u64, @intCast(n)) * 2, std.math.maxInt(u32))));
            // A limit below the level of this command fails it, as in
            // Tcl; the new limit stays.
            if (target == it and it.level() > target.max_depth) return it.fail("falling back due to new recursion limit", .{});
        }
        return .{ .int = @intCast(target.max_depth) };
    }
    if (eql(sub, "bgerror")) {
        if (args.len > 1) return usage(it, who, sub, "?cmdPrefix?");
        if (args.len == 1) {
            const l = it.list(args[0]) catch |e| {
                if (e != error.TclError) return e;
                return it.failCode("TCL OPERATION INTERP BGERRORFORMAT", "cmdPrefix must be list of length >= 1", .{});
            };
            if (l.len == 0) return it.failCode("TCL OPERATION INTERP BGERRORFORMAT", "cmdPrefix must be list of length >= 1", .{});
            const text = try it.str(args[0]);
            target.bg_handler = if (eql(text, "::tcl::Bgerror")) null else try target.alloc().dupe(u8, text);
        }
        return .{ .str = try it.alloc().dupe(u8, target.bg_handler orelse "::tcl::Bgerror") };
    }
    if (eql(sub, "debug")) {
        if (args.len > 2) return usage(it, who, sub, "?-frame ?bool??");
        if (args.len == 0) return try value.newList(it.alloc(), &.{ .{ .str = "-frame" }, .{ .int = @intFromBool(target.debug_frame) } });
        const o = try it.str(args[0]);
        if (o.len < 2 or !std.mem.startsWith(u8, "-frame", o)) return it.failCode(try std.fmt.allocPrint(it.alloc(), "TCL LOOKUP INDEX {{debug option}} {s}", .{o}), "bad debug option \"{s}\": must be -frame", .{o});
        if (args.len == 2 and try @import("expr.zig").truthy(it, args[1])) target.debug_frame = true;
        return .{ .int = @intFromBool(target.debug_frame) };
    }
    if (eql(sub, "limit")) {
        if (args.len == 0) return usage(it, who, sub, "limitType ?-option value ...?");
        return try limit.cmd(it, target, args, "interp limit path limitType ?-option value ...?");
    }
    if (eql(sub, "marktrusted")) {
        if (it.is_safe) return it.failCode("TCL OPERATION INTERP UNSAFE", "permission denied: safe interpreter cannot mark trusted", .{});
        target.is_safe = false;
        return Value.empty;
    }
    return null;
}

pub fn childCmd(it: *Interp, argv: []const Value, site: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s} cmd ?arg ...?\"", .{try it.str(argv[0])});
    const self = try it.selfCommand(argv) orelse return it.fail("invalid command name", .{});
    const c: *Child = @ptrCast(@alignCast(self.ctx.?));
    if (c.gone) {
        const name = try it.str(argv[0]);
        return it.failWord("TCL LOOKUP COMMAND", name, "invalid command name \"{s}\"", .{name});
    }
    const sub = try it.str(argv[1]);
    const target = c.it;
    hold(target);
    defer unhold(target);
    if (eql(sub, "alias")) {
        if (argv.len < 3) return usage(it, try it.str(argv[0]), sub, "aliasName ?targetName? ?arg ...?");
        const name = try it.str(argv[2]);
        if (argv.len == 3) return aliasInfo(it, target, name);
        if (argv.len == 4 and (try it.str(argv[3])).len == 0) {
            return deleteAlias(it, target, name);
        }
        return makeAlias(it, target, name, it, argv[3..]);
    }
    if (try common(it, target, sub, argv[2..], try it.str(argv[0]), argv, site)) |v| return v;
    if (it.tcl9()) return it.failWord("TCL LOOKUP INDEX option", sub, "{s} option \"{s}\": must be alias, aliases, bgerror, debug, eval, expose, hide, hidden, issafe, invokehidden, limit, marktrusted, recursionlimit, or set", .{ if (sub.len == 0) "ambiguous" else "bad", sub });
    return it.failWord("TCL LOOKUP INDEX option", sub, "{s} option \"{s}\": must be alias, aliases, bgerror, debug, eval, expose, hide, hidden, issafe, invokehidden, limit, marktrusted, or recursionlimit", .{ if (sub.len == 0) "ambiguous" else "bad", sub });
}

pub fn cmdInterp(it: *Interp, argv: []const Value, site: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("interp cmd ?arg ...?");
    const a = it.alloc();
    const word = try it.str(argv[1]);
    const names = [_][]const u8{ "alias", "aliases", "bgerror", "cancel", "children", "create", "debug", "delete", "eval", "exists", "expose", "hide", "hidden", "invokehidden", "issafe", "limit", "marktrusted", "recursionlimit", "set", "share", "slaves", "target", "transfer" };
    var sub: []const u8 = word;
    var hits: usize = 0;
    for (names) |n| {
        if (!it.tcl9() and eql(n, "set")) continue;
        if (eql(n, word)) {
            sub = n;
            hits = 1;
            break;
        }
        if (word.len > 0 and std.mem.startsWith(u8, n, word)) {
            sub = n;
            hits += 1;
        }
    }
    if (hits != 1) {
        // An empty word is a prefix of each subcommand, so Tcl calls it
        // ambiguous, not bad. The word is the last element of the error
        // code, as a list element.
        const kind = if (hits > 1 or word.len == 0) "ambiguous" else "bad";
        var ec: std.ArrayList(u8) = .empty;
        try ec.appendSlice(a, "TCL LOOKUP INDEX option ");
        try value.appendElement(a, &ec, word, false);
        if (it.tcl9()) return it.failCode(ec.items, "{s} option \"{s}\": must be alias, aliases, bgerror, cancel, children, create, debug, delete, eval, exists, expose, hide, hidden, issafe, invokehidden, limit, marktrusted, recursionlimit, set, share, target, or transfer", .{ kind, word });
        return it.failCode(ec.items, "{s} option \"{s}\": must be alias, aliases, bgerror, cancel, children, create, debug, delete, eval, exists, expose, hide, hidden, issafe, invokehidden, limit, marktrusted, recursionlimit, slaves, share, target, or transfer", .{ kind, word });
    }
    const args = argv[2..];
    if (eql(sub, "cancel")) return cancelCmd(it, args);
    if (eql(sub, "share") or eql(sub, "transfer")) {
        if (args.len != 3) {
            if (eql(sub, "share")) return it.wrongArgs("interp share srcPath channelId destPath");
            return it.wrongArgs("interp transfer srcPath channelId destPath");
        }
        const src = try resolve(it, args[0]);
        hold(src);
        defer unhold(src);
        // The channel comes before the second path, as in tclsh.
        if (comptime @hasField(@TypeOf(it.chans), "std_closed")) try @import("chan.zig").needChan(it, src, try it.str(args[1]));
        const dst = try resolve(it, args[2]);
        hold(dst);
        defer unhold(dst);
        return passChanCmd(it, src, dst, try it.str(args[1]), eql(sub, "transfer"));
    }
    if (eql(sub, "create")) {
        var safe = false;
        var strict = false;
        var ver = it.tcl;
        var meter_name: ?[]const u8 = null;
        var caps: ?Value = null;
        var path: ?Value = null;
        var k: usize = 0;
        var end_opts = false;
        while (k < args.len) : (k += 1) {
            const o = try it.str(args[k]);
            if (!end_opts and o.len > 0 and o[0] == '-') {
                if (eql(o, "-safe")) {
                    safe = true;
                    continue;
                }
                // `-strict` is an option of ztcl: a safe child gets each
                // command of the capabilities of its parent hidden, not
                // the commands of the safe interpreter of Tcl. The error
                // message stays the message of Tcl.
                if (eql(o, "-strict")) {
                    strict = true;
                    continue;
                }
                if (eql(o, "--")) {
                    end_opts = true;
                    continue;
                }
                // `-tcl 8.6|9.0|9.1` is an option of ztcl: the release that
                // the child follows. The default is the release of the
                // parent. The error message stays the message of Tcl.
                if (eql(o, "-tcl") and k + 1 < args.len) {
                    k += 1;
                    const t = try it.str(args[k]);
                    ver = interp.TclVersion.parse(t) orelse return it.failCode("TCL VALUE TCLVERSION", "bad Tcl version \"{s}\": must be 8.6, 9.0, or 9.1", .{t});
                    continue;
                }
                // `-capabilities LIST` is an option of ztcl#2532: the
                // child gets only these capabilities of its parent.
                if (eql(o, "-capabilities") and k + 1 < args.len) {
                    k += 1;
                    caps = args[k];
                    continue;
                }
                // `-meter NAME` is an option of ztcl#243, with the
                // capability `meter`: the child counts in that meter.
                if (eql(o, "-meter") and k + 1 < args.len and it.capabilities & @backingInt(interp.Capability.meter) != 0) {
                    k += 1;
                    meter_name = try it.str(args[k]);
                    continue;
                }
                return it.failCode("TCL LOOKUP INDEX option", "bad option \"{s}\": must be -safe or --", .{o});
            }
            if (path != null) return it.wrongArgs("interp create ?-safe? ?--? ?path?");
            path = args[k];
        }
        return createPath(it, path, safe, strict, ver, meter_name, caps);
    }
    if (eql(sub, "delete")) {
        for (args) |v| {
            const parts = try it.list(v);
            if (parts.len == 0) return it.fail("cannot delete the current interpreter", .{});
            var parent = it;
            for (parts[0 .. parts.len - 1]) |w| {
                const c = parent.children.get(try it.str(w)) orelse return it.failWord("TCL LOOKUP INTERP", try it.str(v), "could not find interpreter \"{s}\"", .{try it.str(v)});
                parent = c.it;
            }
            const name = try it.str(parts[parts.len - 1]);
            if (!parent.children.contains(name)) return it.failWord("TCL LOOKUP INTERP", try it.str(v), "could not find interpreter \"{s}\"", .{try it.str(v)});
            // The delete scans the command table of each interpreter of
            // the tree for aliases.
            var root = it;
            while (root.parent) |p| root = p;
            try cmds.chargeEntries(it, treeCommands(root));
            destroy(parent, name);
        }
        return Value.empty;
    }
    if (eql(sub, "exists")) {
        if (args.len > 1) return it.wrongArgs("interp exists ?path?");
        if (args.len == 0) return .{ .int = 1 };
        var cur = it;
        for (try it.list(args[0])) |w| {
            const c = cur.children.get(try it.str(w)) orelse return .{ .int = 0 };
            cur = c.it;
        }
        return .{ .int = 1 };
    }
    if (eql(sub, "children") or eql(sub, "slaves")) {
        if (args.len > 1) {
            if (eql(sub, "slaves")) return it.wrongArgs("interp slaves ?path?");
            return it.wrongArgs("interp children ?path?");
        }
        const t = if (args.len == 1) try resolve(it, args[0]) else it;
        var out: std.ArrayList(Value) = .empty;
        var iter = t.children.keyIterator();
        while (iter.next()) |k| try out.append(a, .{ .str = try a.dupe(u8, k.*) });
        return value.wrapList(a, out.items);
    }
    if (eql(sub, "alias")) {
        if (args.len < 2) return aliasUsage(it);
        const src = try resolve(it, args[0]);
        hold(src);
        defer unhold(src);
        const name = try it.str(args[1]);
        if (args.len == 2) return aliasInfo(it, src, name);
        if (args.len == 3) {
            if ((try it.str(args[2])).len != 0) return aliasUsage(it);
            return deleteAlias(it, src, name);
        }
        const target = try resolve(it, args[2]);
        hold(target);
        defer unhold(target);
        return makeAlias(it, src, name, target, args[3..]);
    }
    if (eql(sub, "target")) {
        if (args.len != 2) return it.wrongArgs("interp target path alias");
        const src = try resolve(it, args[0]);
        const name = try it.str(args[1]);
        const found = findAlias(src, name, null) orelse return it.failCode(try std.fmt.allocPrint(it.alloc(), "TCL LOOKUP ALIAS {s}", .{name}), "alias \"{s}\" in path \"{s}\" not found", .{ name, try it.str(args[0]) });
        // The path of the target from the current interpreter, as in
        // Tcl: the hops from the target up to the current one.
        var hops: std.ArrayList(Value) = .empty;
        var cur: *Interp = found.al.target;
        while (cur != it) {
            const up = cur.parent orelse return it.failCode("TCL OPERATION INTERP TARGETSHROUDED", "target interpreter for alias \"{s}\" in path \"{s}\" is not my descendant", .{ name, try it.str(args[0]) });
            var kids = up.children.valueIterator();
            const own = while (kids.next()) |k| {
                if (k.*.it == cur) break k.*.name;
            } else return it.fail("interpreter not found", .{});
            try hops.append(it.alloc(), .{ .str = own });
            cur = up;
        }
        std.mem.reverse(Value, hops.items);
        return value.wrapList(it.alloc(), hops.items);
    }
    const path = if (args.len > 0) args[0] else Value.empty;
    const rest = if (args.len > 0) args[1..] else args;
    if (eql(sub, "marktrusted") and args.len != 1) return it.wrongArgs("interp marktrusted path");
    if (eql(sub, "recursionlimit") and args.len > 2) return it.wrongArgs("interp recursionlimit path ?newlimit?");
    // These need a path, as in Tcl.
    if (args.len == 0) {
        if (eql(sub, "bgerror")) return it.wrongArgs("interp bgerror path ?cmdPrefix?");
        if (eql(sub, "recursionlimit")) return it.wrongArgs("interp recursionlimit path ?newlimit?");
        if (eql(sub, "limit")) return it.wrongArgs("interp limit path limitType ?-option value ...?");
        if (eql(sub, "debug")) return it.wrongArgs("interp debug path ?-frame ?bool??");
        if (eql(sub, "hide")) return it.wrongArgs("interp hide path cmdName ?hiddenCmdName?");
        if (eql(sub, "expose")) return it.wrongArgs("interp expose path hiddenCmdName ?cmdName?");
        if (eql(sub, "invokehidden")) return it.wrongArgs("interp invokehidden path ?-namespace ns? ?-global? ?--? cmd ?arg ..?");
    }
    if ((eql(sub, "aliases") or eql(sub, "issafe") or eql(sub, "hidden")) and args.len > 1) {
        return it.failCode("TCL WRONGARGS", "wrong # args: should be \"interp {s} ?path?\"", .{sub});
    }
    // Tcl counts the words before it looks up the path, so a missing or
    // an extra argument names the subcommand, not the path.
    if (eql(sub, "eval") and args.len < 2) return it.wrongArgs("interp eval path arg ?arg ...?");
    if (eql(sub, "bgerror") and args.len > 2) return it.wrongArgs("interp bgerror path ?cmdPrefix?");
    if (eql(sub, "debug") and args.len > 3) return it.wrongArgs("interp debug path ?-frame ?bool??");
    if (eql(sub, "expose") and (args.len == 1 or args.len > 3)) return it.wrongArgs("interp expose path hiddenCmdName ?cmdName?");
    if (eql(sub, "hide") and (args.len == 1 or args.len > 3)) return it.wrongArgs("interp hide path cmdName ?hiddenCmdName?");
    if (eql(sub, "limit") and args.len < 2) return it.wrongArgs("interp limit path limitType ?-option value ...?");
    if (eql(sub, "invokehidden") and args.len < 2) return it.wrongArgs("interp invokehidden path ?-namespace ns? ?-global? ?--? cmd ?arg ..?");
    const t = try resolve(it, path);
    hold(t);
    defer unhold(t);
    if (try common(it, t, sub, rest, null, argv, site)) |v| return v;
    return it.fail("interp {s} is not available", .{sub});
}

fn stdClosed(child: *Interp) void {
    if (comptime @hasField(@TypeOf(child.chans), "std_closed")) child.chans.std_closed = 7;
}

fn passChanCmd(it: *Interp, src: *Interp, dst: *Interp, name: []const u8, move: bool) Error!Value {
    if (comptime @hasField(@TypeOf(it.chans), "std_closed")) {
        try @import("chan.zig").passChan(it, src, dst, name, move);
        return Value.empty;
    }
    return it.failCode("TCL LOOKUP CHANNEL", "can not find channel named \"{s}\"", .{name});
}

/// `interp create` after its options: makes the child at the path of
/// list `path` from `it`, or a new name `interpN` with no path, and
/// gives the path. The C slot `Tcl_CreateSlave` calls it too.
pub fn createPath(it: *Interp, path: ?Value, safe: bool, strict: bool, ver: interp.TclVersion, meter_name: ?[]const u8, caps: ?Value) Error!Value {
    const a = it.alloc();
    const i: usize = 0;
    var one: [1]Value = undefined;
    if (path) |p| one[0] = p;
    const path_args: []const Value = if (path != null) one[0..1] else one[0..0];
    var parent = it;
    var name: []const u8 = undefined;
    if (i < path_args.len) {
        const parts = try it.list(path_args[i]);
        if (parts.len == 0) return it.fail("cannot create an interpreter with an empty path", .{});
        for (parts[0 .. parts.len - 1]) |w| {
            const c = parent.children.get(try it.str(w)) orelse {
                // Tcl names the path of the parent, with no last word.
                const up = try it.str(try value.newList(a, parts[0 .. parts.len - 1]));
                return it.failWord("TCL LOOKUP INTERP", up, "could not find interpreter \"{s}\"", .{up});
            };
            parent = c.it;
        }
        name = try it.str(parts[parts.len - 1]);
        if (parent.children.contains(name)) return it.fail("interpreter named \"{s}\" already exists, cannot create", .{name});
    } else {
        var n: u32 = 0;
        while (true) : (n += 1) {
            name = try std.fmt.allocPrint(a, "interp{d}", .{n});
            // The name is free when no command of the current
            // namespace or of the global one has it, as in Tcl.
            if (!parent.children.contains(name) and parent.findCommand(name) == null) break;
        }
    }
    var keep: ?u64 = null;
    if (caps) |v| {
        var bits: u64 = 0;
        for (try it.list(v)) |w| {
            const n = try it.str(w);
            const c = std.meta.stringToEnum(interp.Capability, n) orelse
                return it.failCode("TCL VALUE CAPABILITY", "unknown capability \"{s}\"", .{n});
            if ((parent.capabilities | parent.hidden_caps) & @backingInt(c) == 0)
                return it.failCode("TCL VALUE CAPABILITY", "the parent has no capability \"{s}\"", .{n});
            bits |= @backingInt(c);
        }
        keep = bits;
    }
    hold(parent);
    defer unhold(parent);
    const child = create(parent, safe, strict, ver, keep) catch |e| {
        // The setup of the child runs under the memory limits above it.
        // The error goes to `it`, which can be another interpreter than
        // the parent over the limit.
        if (@import("interplimit.zig").memOver(parent)) return it.failCode("TCL LIMIT MEMORY", "memory limit exceeded", .{});
        if (comptime @hasField(@TypeOf(it.chans), "limit")) if (parent != it) try @import("chanlimit.zig").roomForChild(it, parent);
        return e;
    };
    const own = parent == it;
    const made = if (own) try claim(parent, name, child, keep, true) else try @import("event.zig").within(it, parent, claim, .{ parent, name, child, keep, false }) orelse .gone;
    switch (made) {
        .ok => {},
        .gone => return it.fail("could not find interpreter \"{s}\"", .{name}),
        .exists => return it.fail("interpreter named \"{s}\" already exists, cannot create", .{name}),
    }
    if (meter_name) |mn| {
        const mt = @import("meter.zig");
        const m = try (try mt.registry(it)).obtain(mn);
        defer m.release();
        mt.attach(child, m, 0);
    }
    return if (i < path_args.len) path_args[i] else .{ .str = name };
}
