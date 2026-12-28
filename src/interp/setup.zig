//! The start and the end of an interpreter: `init`, `reset`, `deinit`, the release of Tcl, the capabilities, the environment, the JIT, and the registration of commands.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const I = @import("interp.zig");
const Interp = I.Interp;
const std = @import("std");
const proc_mod = if (@import("builtin").os.tag == .windows) @import("../proc_windows.zig") else @import("../proc.zig");
const pty_mod = if (@import("builtin").os.tag == .windows) @import("../pty_windows.zig") else @import("../pty.zig");
const Allocator = std.mem.Allocator;
const value = @import("../value.zig");
const cmds = @import("../cmds.zig");
const builtin = @import("builtin");
const builtinens = @import("../builtinens.zig");
const vm = @import("../vm.zig");
const jit_mod = @import("../jit.zig");
const thread_mod = @import("../thread.zig");
const trace = @import("../trace.zig");
const features = @import("../features.zig");
const Heap = @import("../heap.zig").Heap;
const gc = @import("../gc.zig");
const ArrayMap = I.ArrayMap;
const NativeFn = I.NativeFn;
const Command = I.Command;
const Commands = I.Commands;
const Counting = I.Counting;
const TclVersion = I.TclVersion;
const Capability = I.Capability;
const on_free = @import("builtin").os.tag == .freestanding;
const chan_supported = @import("../sys.zig").channels;
const crypto_on = @hasDecl(@import("build_options"), "mod_crypto") and @import("build_options").mod_crypto and !@import("builtin").cpu.arch.isWasm();
const speech_on = @import("build_options").mod_speech and @import("build_options").mod_tensor and !@import("builtin").cpu.arch.isWasm() and @import("builtin").os.tag != .freestanding;
const sqlite_on = @hasDecl(@import("build_options"), "mod_sqlite") and @import("build_options").mod_sqlite and !@import("builtin").cpu.arch.isWasm();
const fs_supported = @import("../fsroot.zig").files;
const exec_supported = proc_mod.supported;
const cext_mod = I.cext_mod;
const ProcHost = I.ProcHost;
const host_margin: usize = 128;
const release = Interp.release;
const list = Interp.list;
const eval = Interp.eval;
const siteNs = Interp.siteNs;
const commandKey = Interp.commandKey;
const call = Interp.call;
const lookup = Interp.lookup;

/// Makes an interpreter with the core commands. Call `deinit` to
/// free all its memory. The interpreter must not move after `init`.
pub fn init(it: *Interp, gpa: Allocator) Allocator.Error!void {
    try initBare(it, gpa);
    errdefer it.deinit();
    // `clock` is on by default (ztcl#2556). `deny` turns it off.
    // The host gives the time; the library has the clock of the system
    // when the embedder sets none.
    if (comptime features.on("clock") and builtin.os.tag != .uefi) {
        if (it.hosts.clock == null) it.hosts.clock = @import("../hostclock.zig").default;
        try it.allow(@backingInt(Capability.clock));
    }
}

/// `init` with no capability, also no `clock`: the interpreter of a
/// thread, which gets the exact set of its `-caps`.
pub fn initBare(it: *Interp, gpa: Allocator) Allocator.Error!void {
    it.* = .{ .counter = .{ .child = gpa }, .heap = undefined };
    const h = try gpa.create(Heap);
    errdefer gpa.destroy(h);
    h.* = Heap.init(it.counter.allocator());
    h.usePool(.{ .ctx = &it.counter, .func = Counting.chargeSpan }, gpa);
    errdefer {
        h.deinit();
        it.counter.releaseSpare();
    }
    it.own_heap = h;
    it.heap = h;
    h.over_fn = Counting.ownerOver;
    h.grow_fn = Interp.scrubMark;
    h.over_ctx = &it.counter;
    it.setRoots();
    try it.start();
    // The JIT is on by default where the build and the system have it.
    // `disableJit` turns it off.
    _ = jit_mod.enable(it, .{});
    @import("../observehook.zig").added(it);
}

/// Makes a child interpreter that uses the heap of `parent`.
pub fn initChild(it: *Interp, parent: *Interp) Allocator.Error!void {
    const backing = parent.heap.backing;
    it.* = .{ .counter = .{ .child = backing }, .heap = parent.heap };
    // The family list makes the child a root of the collector. The
    // child joins it before its first allocation.
    // The collector finds the root through this field, also while
    // the child runs its startup script.
    it.parent = parent;
    const root = parent.heapRoot();
    const h = parent.heap;
    const own = try h.newOwner(parent.mem_own);
    errdefer h.dropOwner(own);
    try root.kids.append(backing, it);
    root.counter.follow(&it.counter);
    it.mem_own = own;
    errdefer {
        _ = root.kids.pop();
        root.counter.unfollow(&it.counter);
        if (h.own == own) h.setOwner(parent.mem_own);
        // A collection in the set-up left `it` as the start of the heap.
        if (h.roots_ctx == @as(*anyopaque, @ptrCast(it))) h.roots_ctx = parent;
        it.mem_own = null;
    }
    const prev = h.own;
    h.setOwner(own);
    defer h.setOwner(prev);
    try it.start();
    @import("../observehook.zig").added(it);
}

/// Makes a child interpreter with a heap of its own (ztcl#2569): the
/// collector of the parent never marks its pages, so its count depends
/// only on its own scripts. Values cross between the two heaps as
/// copies (`child.carry`).
pub fn initChildOwn(it: *Interp, parent: *Interp) Allocator.Error!void {
    // The allocator under the counter of the heap root: the counter of
    // the child counts its own bytes once, and `Counting.up` gives them
    // to the parent.
    const gpa = parent.heapRoot().counter.child;
    it.* = .{ .counter = .{ .child = gpa }, .heap = undefined };
    it.parent = parent;
    // The record of the heap counts in the parent, as the record of the
    // interpreter does.
    const h = try parent.heap.backing.create(Heap);
    errdefer parent.heap.backing.destroy(h);
    h.* = Heap.init(it.counter.allocator());
    h.usePool(.{ .ctx = &it.counter, .func = Counting.chargeSpan }, gpa);
    // The free pages of a sweep go back at once: the count of the child
    // is its live pages, as the count of a heap owner is.
    h.keep_min = 0;
    it.own_heap = h;
    it.heap = h;
    h.over_fn = Counting.ownerOver;
    h.grow_fn = Interp.scrubMark;
    h.over_ctx = &it.counter;
    it.counter.up = &parent.heapRoot().counter;
    errdefer it.counter.detach();
    errdefer h.deinit();
    const own = try h.newOwner(parent.mem_own);
    h.top = own;
    h.setOwner(own);
    it.mem_own = own;
    it.setRoots();
    try it.start();
    @import("../observehook.zig").added(it);
}

/// Makes the interpreter new again: all commands, variables, and
/// values of scripts go away, and the arena frees its memory. The
/// limits, the output, and the data of the embedder stay.
pub fn reset(it: *Interp) Allocator.Error!void {
    @import("../probe.zig").dropAll(it);
    @import("../meter.zig").sync(it);
    if (comptime thread_mod.supported) thread_mod.endGroup(it);
    @import("../child.zig").destroyAll(it);
    @import("../event.zig").forget(it);
    if (comptime chan_supported) @import("../chan.zig").closeAll(it);
    @import("../watch.zig").closeAll(it);
    if (comptime speech_on) @import("../speech/cmd.zig").closeAll(it);
    @import("../device.zig").closeAll(it);
    @import("../dde.zig").drop(it);
    if (comptime @import("build_options").mod_vt) @import("../vt.zig").closeAll(it);
    if (comptime @import("build_options").mod_keys) @import("../keys/cmd.zig").closeAll(it);
    if (comptime features.on("tui")) @import("../tui/cmd.zig").closeAll(it);
    if (comptime sqlite_on) @import("../sqlite/cmd.zig").closeAll(it);
    if (comptime @import("build_options").mod_typeset and !@import("builtin").cpu.arch.isWasm()) @import("../typeset/cmd.zig").closeAll(it);
    if (comptime @import("build_options").mod_wasmrt and @import("../fsroot.zig").supported and !@import("builtin").cpu.arch.isWasm()) @import("../wasmrt/cmd.zig").closeAll(it);
    // The programs in a guest end before the guests go away.
    if (comptime exec_supported) proc_mod.abandonAll(it);
    @import("../microvm.zig").closeAll(it);
    if (comptime cext_mod.supported) cext_mod.drop(it);
    if (cext_mod.drop_hook) |f| f(it);
    // The arena frees the memory of the mounts.
    @import("../vfs.zig").drop(it);
    it.vfs = .{};
    // These tables are outside the heap, as in `deinit`.
    @import("../interplimit.zig").free(it);
    it.hosts.dns_cache.deinit(it.heap.backing);
    it.hosts.dns_cache = .{};
    if (it.template) |t| t.deinit(it.heap.backing);
    it.template = null;
    if (comptime @import("build_options").mod_tensor) {
        if (it.isRoot()) @import("../tensor/gpu.zig").deinit(it);
    }
    // The heap has the paths of the root and of the current folder, so
    // the state of the files goes through an arena of its own. After an
    // error, the state has no paths and no read-only folders.
    var fs_arena: std.heap.ArenaAllocator = .init(it.heap.backing);
    defer fs_arena.deinit();
    const fs_copy = try fsCopy(fs_arena.allocator(), it.fs);
    var fs_keep = it.fs;
    fs_keep.cwd = "";
    fs_keep.start = null;
    fs_keep.path = "";
    fs_keep.final = &.{};
    fs_keep.ro = &.{};
    defer it.fs = fs_keep;
    const caps = it.capabilities;
    defer it.capabilities = caps;
    if (it.points) |s| s.programs = .empty;
    it.freeCaches();
    it.tail_words = null;
    if (it.isRoot()) it.own_heap.?.reset();
    it.counter.releaseSpare();
    const counter = it.counter;
    const own = it.own_heap;
    const heap = it.heap;
    const keep = it.*;
    // No code of the old heap stays, so the machine code goes too.
    jit_mod.flush(it);
    if (keep.caches.fixed) |f| f.* = .{};
    it.proc_templates.deinit(heap.backing);
    if (keep.caches.list) |c| c.* = .{};
    it.* = .{ .caches = .{ .fixed = keep.caches.fixed, .list = keep.caches.list }, .counter = counter, .own_heap = own, .heap = heap, .mem_own = keep.mem_own, .kids = keep.kids, .gc = .{ .on = keep.gc.on, .roots = keep.gc.roots, .pins = keep.gc.pins }, .held = keep.held, .jit = keep.jit };
    it.held.clear();
    it.gc.pins.clearRetainingCapacity();
    it.counter.refused = false;
    it.heap.capped = null;
    it.counter.over_start = false;
    if (it.isRoot()) it.counter.rearm(if (it.heap.stress != 0) 0 else @import("../heap.zig").min_threshold);
    it.mem_limit = keep.mem_limit;
    it.compute_limit = keep.compute_limit;
    it.max_depth = keep.max_depth;
    it.max_nest = keep.max_nest;
    it.max_native = keep.max_native;
    it.wait_limit = keep.wait_limit;
    it.tensor_threads = keep.tensor_threads;
    it.gpu_memory_limit = keep.gpu_memory_limit;
    it.child_own_heap = keep.child_own_heap;
    it.output = keep.output;
    it.user = keep.user;
    it.noise_seed = keep.noise_seed;
    it.hosts.clock = keep.hosts.clock;
    it.hosts.event = keep.hosts.event;
    it.hosts.launch = keep.hosts.launch;
    it.hosts.random = keep.hosts.random;
    it.hosts.registry_allow = keep.hosts.registry_allow;
    it.hosts.credential_allow = keep.hosts.credential_allow;
    it.hosts.keychain_allow = keep.hosts.keychain_allow;
    it.hosts.dde_allow = keep.hosts.dde_allow;
    it.dde_strict = keep.dde_strict;
    it.hosts.defaults_allow = keep.hosts.defaults_allow;
    it.hosts.services_allow = keep.hosts.services_allow;
    it.hosts.notify = keep.hosts.notify;
    it.hosts.vm = keep.hosts.vm;
    it.hosts.exec = keep.hosts.exec;
    it.hosts.env = keep.hosts.env;
    it.exec_env_array = keep.exec_env_array;
    it.env_family = keep.env_family;
    it.hosts.net = keep.hosts.net;
    it.hosts.net_ask = keep.hosts.net_ask;
    it.hosts.net_ask_ctx = keep.hosts.net_ask_ctx;
    it.hosts.dns_servers = keep.hosts.dns_servers;
    it.hosts.dns_timeout_ms = keep.hosts.dns_timeout_ms;
    it.hosts.mdns_target = keep.hosts.mdns_target;
    it.thread_limits = keep.thread_limits;
    // A meter of the embedder counts on across the reset.
    it.meter = keep.meter;
    it.meter_mark = it.compute_limit;
    it.meter_resv = keep.meter_resv;
    it.meter_ns = keep.meter_ns;
    it.meter_cpu = keep.meter_cpu;
    it.meters = keep.meters;
    it.meter_key = keep.meter_key;
    it.parent = keep.parent;
    it.is_safe = keep.is_safe;
    try it.start();
    try it.allow(caps);
    fs_keep = try fsCopy(it.alloc(), fs_copy);
}

/// A copy of the state of the files with its paths in `a`. The
/// descriptors are the same. The current folder is the folder before the
/// first `cd` of a script, so no `cd` reaches past a reset (ztcl#1392).
fn fsCopy(a: Allocator, fs: @import("../fsroot.zig").State) Allocator.Error!@import("../fsroot.zig").State {
    var out = fs;
    out.cwd = try a.dupe(u8, fs.start orelse fs.cwd);
    out.start = null;
    out.path = try a.dupe(u8, fs.path);
    out.final = try a.dupe(u16, fs.final);
    const ro = try a.dupe(@import("../fsroot.zig").Mount, fs.ro);
    for (ro) |*m| {
        m.name = try a.dupe(u8, m.name);
        m.path = try a.dupe(u8, m.path);
    }
    out.ro = ro;
    return out;
}

pub fn start(it: *Interp) Allocator.Error!void {
    // The caches are in no heap of the interpreter, so the caller, which
    // drops the heap after an error, does not free them.
    // The pin list of a precise build is outside the heap too: the first
    // script pins its code, and a later allocation can fail (ztcl#2597).
    errdefer {
        it.freeCaches();
        it.dropFixedCaches();
        it.gc.pins.clearAndFree(it.heap.backing);
    }
    it.frame = &it.global;
    try cmds.register(it);
    if (comptime features.on("oo")) try @import("../oo.zig").register(it);
    try it.startVars();
}

/// Sets the variables that each interpreter has. They have fixed
/// values on all platforms, so a script gives the same result
/// everywhere, except `wordSize` and `pointerSize`, which follow the
/// target: a wasm32 build has 4-byte pointers (#2539).
const ptr_size = std.fmt.comptimePrint("{d}", .{@sizeOf(usize)});

pub fn startVars(it: *Interp) Allocator.Error!void {
    trace.installPrecision(it) catch return error.OutOfMemory;
    _ = it.eval("array set tcl_platform {platform unix os ztcl osVersion 0 machine generic user {} byteOrder littleEndian wordSize " ++ ptr_size ++ " pointerSize " ++ ptr_size ++ " engine ztcl pathSeparator :}") catch {
        // A new child is below its parent: an `interp limit memory` of an
        // ancestor stops its first script with an error.
        // `child.createPath` gives the message of the limit.
        return error.OutOfMemory;
    };
    try it.setVersionVars();
}

/// Makes the interpreter follow Tcl release `v`. It sets
/// `tcl_version`, `tcl_patchLevel`, and the version of the package
/// `Tcl`. Call it before a script runs. A child interpreter and a
/// thread start with the release of their parent.
pub fn setTclVersion(it: *Interp, v: TclVersion) Allocator.Error!void {
    it.tcl = v;
    // The objects made before and after have other paths (`siteNs`).
    if (it.oo != null) {
        it.obj_ns_odd = true;
        it.epoch += 1;
    }
    try it.setVersionVars();
    // Tcl 9 has no `tcl_precision`: a double has the shortest form.
    const prec = it.lookup(&it.global, "tcl_precision");
    if (v != .v8_6) {
        if (prec) |c| if (c.v == .traced and c.v.traced.precision) {
            c.v = .undef;
        };
        it.precision = 0;
    } else if (prec == null or prec.?.v == .undef) {
        trace.installPrecision(it) catch return error.OutOfMemory;
    }
    try @import("../tcl9.zig").apply(it);
    try @import("../clock.zig").msgcatSync(it);
    if (it.capabilities & @backingInt(Capability.package) != 0) it.provideOO(true);
    @import("../pkg.zig").retagTcl(it) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {},
    };
}

/// TclOO 1.1.0 of Tcl 8.6.16, or TclOO and tcl::oo 1.3.1 of Tcl 9.1,
/// and the version variables of ::oo. As tclOO.c, `package ifneeded`
/// knows each too, so `package versions` lists it. A change of the
/// version of Tcl provides them again.
pub fn provideOO(it: *Interp, again: bool) void {
    // As the setup of a capability, this uses no compute units.
    const left = it.compute_limit;
    const mark = it.meter_mark;
    it.compute_limit = std.math.maxInt(u64);
    it.meter_mark = it.compute_limit;
    defer {
        it.compute_limit = left;
        it.meter_mark = mark;
    }
    // A change of version forgets the packages of the old one, with
    // no script: the package command of a safe interpreter has no
    // forget, and an error sets errorInfo.
    if (again) for ([_][]const u8{ "TclOO", "tcl::oo" }) |n| {
        _ = it.pkg.table.orderedRemove(n);
    };
    _ = it.eval(if (it.tcl9())
        "package provide TclOO 1.3.1; package ifneeded TclOO 1.3.1 {# Already present, OK?}; package provide tcl::oo 1.3.1; package ifneeded tcl::oo 1.3.1 {# Already present, OK?}; namespace eval ::oo {variable patchlevel 1.3.1 version 1.3}"
    else
        "package provide TclOO 1.1.0; package ifneeded TclOO 1.1.0 {# Already present, OK?}; namespace eval ::oo {variable patchlevel 1.1.0 version 1.1.0}") catch {};
}

/// True when the interpreter follows Tcl 9.0 or 9.1.
pub fn tcl9(it: *const Interp) bool {
    return it.tcl != .v8_6;
}

pub fn setVersionVars(it: *Interp) Allocator.Error!void {
    const v = it.tcl;
    it.setVar("::tcl_version", .{ .str = v.version() }) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {},
    };
    it.setVar("::tcl_patchLevel", .{ .str = v.patchLevel() }) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {},
    };
}

/// Turns on capabilities: the bits of `Capability`. A capability
/// adds its commands. The default interpreter has none. The setup of
/// a capability, such as the script of `msgcat`, uses no compute
/// units of the interpreter, so the units of a script do not depend
/// on its capabilities. The setup runs with no compute limit. After
/// it, the count and the mark of the meter are the same as before.
pub fn allow(it: *Interp, bits: u64) Allocator.Error!void {
    const left = it.compute_limit;
    const mark = it.meter_mark;
    it.compute_limit = std.math.maxInt(u64);
    it.meter_mark = it.compute_limit;
    defer {
        it.compute_limit = left;
        it.meter_mark = mark;
    }
    try it.allowCommands(bits);
}

/// Turns off capabilities: the bits of `Capability`. `deny` removes the
/// commands of `clock`, which is on by default (`init`), and of
/// `event`, which the programs turn on. Turn off
/// a capability before the first script, as the `ztcl` program does
/// with `--deny`: a proc that a script made from a command of the
/// capability stays.
pub fn deny(it: *Interp, bits: u64) Allocator.Error!void {
    const clock_bit = @backingInt(Capability.clock);
    if ((comptime features.on("clock")) and bits & it.capabilities & clock_bit != 0) try @import("../clock.zig").unregister(it);
    // The `ztcl` and `ztk` programs turn on the event loop by default.
    const event_bit = @backingInt(Capability.event);
    if ((comptime features.on("event")) and bits & it.capabilities & event_bit != 0) {
        _ = it.eval("foreach c {::after ::vwait ::update ::timer ::tcl::Bgerror ::fileevent} {if {[llength [info commands $c]]} {rename $c {}}}") catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {},
        };
    }
    it.capabilities &= ~bits;
}

/// Puts each variable of `host_env` in the array `env`, as tclsh
/// does. The array is a copy: a write to it changes no environment
/// of the host. With `exec`, the next program gets it (`programEnv`).
/// The array `env`: shared with the parent when the parent has one,
/// as in Tcl (`envshare.zig`), else from the environment of the host.
pub fn fillEnvArray(it: *Interp) Allocator.Error!void {
    return @import("../envshare.zig").fill(it, it.hosts.env);
}

/// The environment of a program that `exec`, `open |`, or `ztcl::pty
/// spawn` starts. When it came from the host (`exec_env_array`), it
/// is the array `env` as it is now, as in tclsh (ztcl#1205): a write
/// or an unset of an element reaches the next program, and the
/// environment of the ztcl process stays the same. An embedder that
/// sets `exec_host.env` (`--exec-env`), before or after `exec` is
/// allowed, gives that environment. An element whose name
/// is empty or has `=` or a NUL, or whose value has a NUL, is left out.
pub fn programEnv(it: *Interp, a: Allocator) Allocator.Error![]const [:0]const u8 {
    if (!it.exec_env_array or it.hosts.exec.env.ptr != it.hosts.env.ptr) return it.hosts.exec.env;
    const cell = (try it.globalEntry("env")).target();
    const map: *ArrayMap = switch (cell.v) {
        .arr => |m| m,
        .traced => |t| switch (t.inner) {
            .arr => |m| m,
            else => return &.{},
        },
        else => return &.{},
    };
    const out = try a.alloc([:0]const u8, map.count());
    var n: usize = 0;
    var iter = map.iterator();
    while (iter.next()) |kv| {
        const name = kv.key_ptr.*;
        if (name.len == 0 or std.mem.indexOfAny(u8, name, "=\x00") != null) continue;
        const val = try it.str(kv.value_ptr.*);
        if (std.mem.indexOfScalar(u8, val, 0) != null) continue;
        out[n] = try std.fmt.allocPrintSentinel(a, "{s}={s}", .{ name, val }, 0);
        n += 1;
    }
    return out[0..n];
}

/// Points `exec_host.env` at `programEnv` until `restore`, so the
/// search of `PATH` and the environment of the program read the same
/// list.
pub fn useProgramEnv(it: *Interp, a: Allocator) Allocator.Error![]const [:0]const u8 {
    const saved = it.hosts.exec.env;
    it.hosts.exec.env = try it.programEnv(a);
    return saved;
}

pub fn allowCommands(it: *Interp, req: u64) Allocator.Error!void {
    // `exec` includes `env` (ztcl#1179): a program of `exec` reads the
    // environment already, so the array adds no power. A build with no
    // `exec`, such as WASI, keeps `env` off.
    const exec_bit = @backingInt(Capability.exec);
    const env_bit = @backingInt(Capability.env);
    const has_exec = comptime exec_supported and features.on("exec");
    const bits = if (has_exec and req & exec_bit != 0) req | env_bit else req;
    const new = bits & ~it.capabilities;
    it.capabilities |= bits;
    if (new & env_bit != 0) try it.fillEnvArray();
    // The programs of `exec` get the environment of the host, unless
    // the embedder gave them one (`--exec-env`).
    if (comptime @hasField(ProcHost, "env")) {
        if (new & exec_bit != 0 and it.hosts.exec.env.len == 0 and !it.hosts.exec.env_given) {
            it.hosts.exec.env = it.hosts.env;
            it.exec_env_array = true;
        }
    }
    if (new & @backingInt(Capability.package) != 0) {
        try it.register("package", @import("../pkg.zig").cmdPackage);
        try it.register("unload", @import("../pkg.zig").cmdUnload);
        try it.register("tcl::LibraryScript", @import("../pkg.zig").cmdLibraryScript);
        // `load` with no loader of C packages: the checks of Tcl and
        // its errors. The capability `cext` puts the loader in its
        // place.
        try it.register("load", @import("../pkg.zig").cmdLoad);
        it.provideOO(false);
        // auto_path, the pkgIndex.tcl search, auto_load, and history.
        _ = it.eval(@embedFile("../library.tcl")) catch {};
    }
    // An empty auto_path starts with the folders of TCLLIBPATH, as in
    // init.tcl of Tcl. The value comes from the host, so it needs `env`.
    const lib_bits = env_bit | @backingInt(Capability.package);
    if (new & lib_bits != 0 and it.capabilities & lib_bits == lib_bits) {
        _ = it.eval("if {$::auto_path eq {} && [info exists ::env(TCLLIBPATH)]} {set ::auto_path [list {*}$::env(TCLLIBPATH)]}") catch {};
    }
    if ((comptime features.on("interp")) and (new & @backingInt(Capability.interp) != 0)) try it.register("interp", @import("../child.zig").cmdInterp);
    if ((comptime features.on("clock")) and (new & @backingInt(Capability.clock) != 0)) try @import("../clock.zig").register(it);
    if ((comptime features.on("event")) and (new & @backingInt(Capability.event) != 0)) try @import("../event.zig").register(it);
    if ((comptime features.on("launch")) and (new & @backingInt(Capability.launch) != 0)) try @import("../launch.zig").register(it);
    if ((comptime features.on("registry")) and (new & @backingInt(Capability.registry) != 0)) try @import("../winreg.zig").register(it);
    if ((comptime features.on("credential")) and (new & @backingInt(Capability.credential) != 0)) try @import("../wincred.zig").register(it);
    if ((comptime features.on("folder")) and (new & @backingInt(Capability.env) != 0)) try @import("../winfolder.zig").register(it);
    if ((comptime features.on("keychain")) and (new & @backingInt(Capability.keychain) != 0)) try @import("../mac.zig").registerKeychain(it);
    if ((comptime features.on("defaults")) and (new & @backingInt(Capability.defaults) != 0)) try @import("../mac.zig").registerDefaults(it);
    if ((comptime features.on("linux")) and (new & @backingInt(Capability.linux) != 0)) try @import("../linux.zig").register(it);
    if ((comptime features.on("screen")) and (new & @backingInt(Capability.screen) != 0)) try @import("../screen/cmd.zig").register(it);
    if ((comptime features.on("service")) and (new & @backingInt(Capability.service) != 0)) try @import("../service.zig").register(it);
    if ((comptime features.on("notify")) and (new & @backingInt(Capability.notify) != 0)) try @import("../notify.zig").register(it);
    if ((comptime features.on("device")) and (new & @backingInt(Capability.device) != 0)) try @import("../device.zig").register(it);
    if ((comptime features.on("tui")) and (new & @backingInt(Capability.tui) != 0)) try @import("../tui/cmd.zig").register(it);
    if ((comptime sqlite_on) and (new & @backingInt(Capability.sqlite) != 0)) try @import("../sqlite/cmd.zig").register(it);
    if ((comptime features.on("sysinfo")) and (new & @backingInt(Capability.sysinfo) != 0)) try @import("../sysinfo.zig").register(it);
    if ((comptime features.on("signal")) and (new & @backingInt(Capability.signal) != 0)) try @import("../sysinfo_signal.zig").register(it);
    if ((comptime features.on("location")) and (new & @backingInt(Capability.location) != 0)) try @import("../location.zig").register(it);
    if ((comptime features.on("motion")) and (new & @backingInt(Capability.sensors) != 0)) try @import("../motion.zig").register(it);
    if ((comptime features.on("audio")) and (new & @backingInt(Capability.audio) != 0)) try @import("../audio.zig").register(it);
    if ((comptime features.on("mic")) and (new & @backingInt(Capability.mic) != 0)) try @import("../audio/mic.zig").register(it);
    if ((comptime features.on("vm")) and (new & @backingInt(Capability.vm) != 0)) try @import("../microvm.zig").register(it);
    if ((comptime @import("build_options").mod_tensor) and (new & @backingInt(Capability.gpu) != 0)) try @import("../tensor/gpu.zig").register(it);
    if ((comptime features.on("meter")) and (new & @backingInt(Capability.meter) != 0)) try it.register("ztcl::meter", @import("../metercmd.zig").cmdMeter);
    if ((comptime features.on("meter")) and (new & @backingInt(Capability.meter) != 0)) try it.register("ztcl::gc", @import("../gccmd.zig").cmdGc);
    if (comptime cext_mod.supported) {
        if (new & @backingInt(Capability.cext) != 0) try cext_mod.register(it);
    }
    if (comptime chan_supported) {
        // An embedded file opens with no other capability. The commands
        // check `vfs.gate`, so a path outside a mount needs `channels`.
        const own = @backingInt(Capability.channels) | @backingInt(Capability.embedded);
        if (new & own != 0) try @import("../chan.zig").register(it);
    } else if (comptime !features.on("channels")) {
        // `encoding` converts text, so it stays with no channels (ztcl#1388).
        const text_bits = @backingInt(Capability.channels) | @backingInt(Capability.embedded);
        if (new & text_bits != 0) try it.register("encoding", @import("../enc.zig").cmdEncoding);
    }
    if (comptime fs_supported) {
        if (new & @backingInt(Capability.file) != 0) {
            try @import("../filecmd.zig").register(it);
            if (comptime features.on("appdata")) try @import("../appdata.zig").register(it);
            if (comptime features.on("watch")) try @import("../watch.zig").register(it);
            if (comptime features.on("filesync")) try @import("../filesync.zig").register(it);
        }
        const vfs_bits = @backingInt(Capability.embedded) | @backingInt(Capability.file);
        if (new & vfs_bits != 0) try @import("../vfs.zig").register(it);
        if (comptime chan_supported) {
            // The commands check `vfs.gate`, so a path outside a
            // mount needs `channels` or `file`.
            if (new & @backingInt(Capability.embedded) != 0) try @import("../filecmd.zig").register(it);
        }
    }
    if (comptime exec_supported and features.on("exec")) {
        if (new & @backingInt(Capability.exec) != 0) {
            try proc_mod.register(it);
            try pty_mod.register(it);
        }
    }
    // WASI preview 1 has no sockets.
    if (comptime chan_supported and @import("builtin").os.tag != .wasi and (!on_free or @import("../sys.zig").network_service_build) and features.on("socket")) {
        if (new & @backingInt(Capability.socket) != 0) {
            try it.register("socket", @import("../sock.zig").cmdSocket);
            try it.register("ztcl::socket", @import("../udp.zig").cmdSocket);
            try it.register("ztcl::socket::entropy", @import("../sock.zig").cmdEntropy);
        }
    }
    // The crypto commands are for native builds (`modules.zig`).
    if (comptime crypto_on) {
        if (new & @backingInt(Capability.random) != 0) try it.register("ztcl::crypto::random", @import("../crypto/cmd.zig").cmdRandom);
    }
    if (comptime thread_mod.supported and features.on("thread")) {
        // The thread commands depend on the other bits, so each new
        // bit registers them again.
        if (new != 0 and it.capabilities & @backingInt(Capability.thread) != 0) try thread_mod.register(it);
    }
}

/// True when the file capabilities have a root folder or host mode.
pub fn fs_ok(it: *const Interp) bool {
    return it.fs.fd >= 0 or it.fs.host or it.fs.ro.len > 0;
}

pub fn deinit(it: *Interp) void {
    it.ending = true;
    if (it.on_deinit) |f| {
        it.on_deinit = null;
        f(it);
    }
    if (comptime cext_mod.supported) cext_mod.dropCommands(it);
    if (it.env_family) |f| @import("../envshare.zig").leave(it, f);
    @import("../observehook.zig").removed(it);
    @import("../observehook.zig").freeAside(it);
    if (comptime @import("build_options").mod_tensor) {
        if (it.isRoot()) @import("../tensor/gpu.zig").deinit(it);
    }
    @import("../probe.zig").dropAll(it);
    @import("../meter.zig").deinitInterp(it);
    if (comptime thread_mod.supported) thread_mod.endGroup(it);
    if (!it.isRoot()) {
        it.parent.?.heapRoot().counter.unfollow(&it.counter);
    }
    @import("../child.zig").destroyAll(it);
    if (comptime chan_supported) @import("../chanwait.zig").endWaits(it);
    @import("../interplimit.zig").free(it);
    if (comptime chan_supported) @import("../chan.zig").closeAll(it);
    @import("../vfs.zig").drop(it);
    it.hosts.dns_cache.deinit(it.heap.backing);
    if (it.template) |t| t.deinit(it.heap.backing);
    @import("../watch.zig").closeAll(it);
    if (comptime speech_on) @import("../speech/cmd.zig").closeAll(it);
    @import("../device.zig").closeAll(it);
    @import("../dde.zig").drop(it);
    if (comptime @import("build_options").mod_vt) @import("../vt.zig").closeAll(it);
    if (comptime @import("build_options").mod_keys) @import("../keys/cmd.zig").closeAll(it);
    if (comptime features.on("tui")) @import("../tui/cmd.zig").closeAll(it);
    if (comptime sqlite_on) @import("../sqlite/cmd.zig").closeAll(it);
    if (comptime @import("build_options").mod_typeset and !@import("builtin").cpu.arch.isWasm()) @import("../typeset/cmd.zig").closeAll(it);
    if (comptime @import("build_options").mod_wasmrt and @import("../fsroot.zig").supported and !@import("builtin").cpu.arch.isWasm()) @import("../wasmrt/cmd.zig").closeAll(it);
    // The programs in a guest end before the guests go away.
    if (comptime exec_supported) proc_mod.abandonAll(it);
    @import("../microvm.zig").closeAll(it);
    if (comptime cext_mod.supported) cext_mod.drop(it);
    if (cext_mod.drop_hook) |f| f(it);
    if (comptime fs_supported) {
        if (it.fs.fd >= 0) @import("../sys.zig").close(it.fs.fd);
        for (it.fs.ro) |m| @import("../sys.zig").close(m.fd);
    } else if (@import("../memfs.zig").isMem(it.fs.fd)) @import("../memfs.zig").close(it.fs.fd);
    // The last script of a deleted child, or a handler that runs in a
    // close above, can add an event after the delete. The loop is the
    // one of the root, so it must forget the child before its memory goes.
    if (it.parent != null) @import("../event.zig").forget(it);
    it.freeCaches();
    it.dropFixedCaches();
    it.proc_templates.deinit(it.heap.backing);
    it.gc.roots.deinit(it.heap.backing);
    it.held.deinit(it.heap.backing);
    it.gc.pins.deinit(it.heap.backing);
    if (it.isRoot()) {
        it.kids.deinit(it.heap.backing);
        const h = it.own_heap.?;
        h.deinit();
        it.own_heap = null;
        // A child with a heap of its own got the record from its parent.
        if (it.parent) |p| p.heap.backing.destroy(h) else it.counter.child.destroy(h);
    }
    it.counter.releaseSpare();
    jit_mod.destroy(it);
}

/// Turns the JIT on. Returns false when the build or the system has
/// no JIT. Only the embedder calls it: a script cannot turn it on.
pub fn enableJit(it: *Interp, options: jit_mod.Options) bool {
    return jit_mod.enable(it, options);
}

/// Turns the JIT off and frees its code. Call it before a script runs,
/// or when no script of `it` runs. A child made after the call has no
/// JIT.
pub fn disableJit(it: *Interp) void {
    jit_mod.destroy(it);
}

/// The state of the JIT, and why it is off.
pub fn jitState(it: *const Interp) jit_mod.Availability {
    return jit_mod.availability(it);
}

pub fn alloc(it: *Interp) Allocator {
    return it.heap.allocator();
}

/// Registers the native command `name`. A name is from the global
/// namespace: `::ztk::photo` and `ztk::photo` are the same command.
/// The table keeps the name without the leading `::`, the key of
/// `commandKey`.
pub fn register(it: *Interp, qualified: []const u8, f: NativeFn) Allocator.Error!void {
    const name = std.mem.trimStart(u8, qualified, ":");
    // The native command of a built-in ensemble of Tcl.
    if (builtinens.baseIndex(name)) |i| it.ens_base[i] = f;
    const c = try it.alloc().create(Command);
    c.* = .{ .name = name, .impl = .{ .native = f } };
    if (builtinens.baseIndex(name)) |i| it.ens_cmd[i] = c;
    try it.putCommand(it.alloc(), name, c);
    it.epoch += 1;
}

/// Puts the command `c` at `key`, and tells the index of the namespace
/// members of it (`NsIndex.commandAdded`). A command in a namespace with
/// no record, such as an alias or an ensemble command in `::b::b` with
/// no namespace `::b::b`, then keeps the quick path of `namespace delete
/// ::b` away, and goes with the delete (ztcl#2383). Each command of an
/// interpreter goes in here: `Commands.putUnindexed` has no index.
pub fn putCommand(it: *Interp, a: Allocator, key: []const u8, c: *Command) Allocator.Error!void {
    try it.commands.putUnindexed(a, key, c);
    it.spaces.index.commandAdded(it, Commands.bare(key));
}

/// Puts the command `c` at `key`, and changes the epoch only when a
/// cached lookup can give another command now (ztcl#2469). A `new`
/// in a loop then keeps the caches of each site and of tier 2.
/// `fresh_ns` is true when the caller made the namespace of `key`
/// and no script ran since.
///
/// The proof. A lookup of a name N in the current namespace S tries
/// S::N, then P::N for each namespace P of the path of S, then the
/// global N (`commandKey`). A site caches only a found command,
/// never a miss, and each removal of a key changes the epoch. So a
/// new key K changes a cached result only when K comes before the
/// found key in the order of some lookup:
/// - A key that exists is a replacement: the epoch changes.
/// - A key with an inlined name changes the result of the guard of
///   the inline forms (`vm.recheck`): the epoch changes.
/// - A global K is the last place of a lookup with no path. A path
///   can name the global namespace before another namespace, as
///   `{:: ::a}` does (namespace-51.6): so while a namespace has a
///   path, a new global K changes the epoch.
/// - K = `oo::ObjD` (D digits): K is S::N or P::N only for S or P
///   `oo` and N = `ObjD`. Each later place of that lookup is a key
///   Y::ObjD or ObjD, with the text "Obj" outside the forms of
///   `Commands.oddObjText`, and `obj_text` is false.
/// - K = `oo::ObjD::NAME` in a fresh namespace Q = `oo::ObjD`, NAME
///   with no "Obj": S = Q is not possible, because no script ran in
///   Q, and a site of a namespace that was deleted saw the change of
///   the epoch of the delete. P = Q is not possible, because a path
///   names only namespaces that exist (`namespace delete` drops a
///   deleted namespace from each path). For S or P = `oo`, N =
///   `ObjD::NAME`, and each later place is a key Y::ObjD::NAME or
///   ObjD::NAME, again with the odd text "Obj". The global namespace
///   as S skips S::N, and as P it gives K as the last place.
/// The command values of `cmd_values` come before each key, so a new
/// key does not change them.
pub fn addCommand(it: *Interp, key: []const u8, c: *Command, fresh_ns: bool) Allocator.Error!void {
    const existed = it.commands.contains(key);
    try it.spaces.index.early(it);
    try it.putCommand(it.alloc(), key, c);
    if (existed or Commands.shadowOf(key, c) or it.commands.obj_text) {
        it.epoch += 1;
        return;
    }
    const name = Commands.bare(key);
    if (std.mem.indexOf(u8, name, "::") == null) {
        // A path can name the global namespace before another one.
        if (it.spaces.global_paths != 0) it.epoch += 1;
        return;
    }
    if (Commands.objPart(name)) |obj| {
        if (obj.len == name.len) return;
        if (fresh_ns) return;
    }
    it.epoch += 1;
}
