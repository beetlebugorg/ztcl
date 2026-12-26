//! The loader of Tcl C packages: the capability `cext` and `load`.
//!
//! A C package built against the stubs of Tcl 8.6 gets a `Tcl_Interp`
//! pointer from ztcl. That pointer is a `Shadow`: its first fields have
//! the layout of the start of `struct Interp` of `tclInt.h` (`result`,
//! `freeProc`, `errorLine`, `stubTable`), and `Tcl_InitStubs` reads
//! `stubTable`. The fields after them belong to ztcl.
//!
//! `load` opens the file with the dynamic loader of the host, looks up
//! `Pkg_Init`, and calls it with the shadow of the interpreter. The code
//! of the package runs with the rights of the process. It is outside the
//! compute limit, the memory limit, and the root folder, so `cext` is
//! not sandboxed. A slot of the stubs tables with no function records
//! its call in the shadow (`missing`), and the call into C then ends
//! with a Tcl error that names the slot.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const interp_mod = @import("../interp/interp.zig");
const fsroot = @import("../fsroot.zig");
const stubs = @import("stubs.zig");
const obj = @import("obj.zig");
const dl = @import("dl.zig");
const native = @import("native.zig");
const host = @import("host.zig");
const zside = @import("zside.zig");
const vobj = @import("vobj.zig");
const Interp = interp_mod.Interp;
const value = @import("../value.zig");
const Value = value.Value;
const Error = interp_mod.Error;
const Cmd = interp_mod.Cmd;

/// The C functions of the host run here: Linux, macOS, and Windows
/// (LoadLibraryW, ztcl#1368) with the loader of `dl.zig`.
pub const supported = (@hasDecl(@import("build_options"), "cext") and @import("build_options").cext) and switch (builtin.os.tag) {
    .linux, .macos, .windows => builtin.link_libc,
    else => false,
};

/// C memory: the shadows and the strings that C code reads.
pub const gpa = std.heap.c_allocator;

pub const TCL_OK: c_int = 0;
pub const TCL_ERROR: c_int = 1;

pub const InitFn = *const fn (*Shadow) callconv(.c) c_int;

/// The call of a slot with no function.
pub const Missing = struct { kind: stubs.Kind, slot: usize };

/// The `Tcl_Interp` of a C package.
pub const Shadow = extern struct {
    /// The layout of the start of `struct Interp` of Tcl 8.6, and the
    /// result object of `obj.zig`.
    core: obj.Interp = .{ .stub_table = &stubs.public },
    // The fields of ztcl.
    it: *Interp,
    state: *State,
};

/// The state of ztcl for one shadow.
pub const State = struct {
    missing: ?Missing = null,
    /// The packages of `load` in this interpreter, by init name.
    loaded: std.StringHashMapUnmanaged(void) = .empty,
};

/// The shadow of the interpreter during a call into C code. A slot reads
/// it when the slot has no interp argument.
pub threadlocal var current: ?*Shadow = null;

/// The shadow of `it`. The first call makes it.
pub fn shadowOf(it: *Interp) Error!*Shadow {
    if (it.cext) |p| return @ptrCast(@alignCast(p));
    const st = try gpa.create(State);
    st.* = .{};
    const sh = try gpa.create(Shadow);
    sh.* = .{ .it = it, .state = st };
    sh.core.handle = try native.register(sh);
    it.cext = sh;
    return sh;
}

/// A function that `Interp.deinit` calls for each interp. The bridge of
/// C packages in WebAssembly (`src/wasm_cext.zig`) sets it, so a package
/// frees its interp of a child that goes.
pub var drop_hook: ?*const fn (*Interp) void = null;

/// The start of the delete of `it`: the interp counts as deleted, and the
/// delete procs of its commands run, before its children go, the order of
/// Tcl 9.1.0 (tests/libztcl/deleted.c). `Interp.deinit` calls it.
pub fn dropCommands(it: *Interp) void {
    const sh: *Shadow = @ptrCast(@alignCast(it.cext orelse return));
    it.doomed = true;
    @import("interps.zig").dropCommands(&sh.core);
}

/// The end of the process runs no delete proc of an interp that is alive,
/// as in Tcl: not those of its commands, of `Tcl_CallWhenDeleted`, or of
/// its assoc data.
pub fn atProcessEnd(alive: bool) void {
    host.no_delete = alive;
}

/// Frees the shadow of `it`. `Interp.deinit` calls it.
pub fn drop(it: *Interp) void {
    const sh: *Shadow = @ptrCast(@alignCast(it.cext orelse return));
    @import("interps.zig").dropInterp(&sh.core);
    @import("hash.zig").dropAssoc(&sh.core);
    @import("host.zig").dropPkgs(&sh.core);
    @import("chan.zig").forgetInterp(&sh.core);
    vobj.forget(it);
    native.unregister(sh.core.handle);
    freeKeys(&sh.state.loaded);
    gpa.destroy(sh.state);
    gpa.destroy(sh);
    it.cext = null;
}

fn freeKeys(m: anytype) void {
    var ki = m.keyIterator();
    while (ki.next()) |k| gpa.free(k.*);
    m.deinit(gpa);
}

/// Records a call of slot `i` of table `k`, which has no function. The
/// first call of a slot also writes a line to the standard error, as the
/// value 0 that the slot returns can stop the package before its call
/// returns to ztcl.
pub fn missing(k: stubs.Kind, i: usize) void {
    const nm = stubs.name(k, i) orelse "a reserved slot";
    const S = struct {
        var told = std.StaticBitSet(1024).empty;
        var lock: std.atomic.Mutex = .unlocked;
    };
    const bit = @as(usize, @backingInt(k)) * 256 + i;
    while (!S.lock.tryLock()) {}
    const first = bit < 1024 and !S.told.isSet(bit);
    if (bit < 1024) S.told.set(bit);
    S.lock.unlock();
    // The test of a missing slot writes no line. The Zig test runner
    // shows any text on the standard error under "failed command", with
    // no test name, also when each test passes.
    if (first and !builtin.is_test) std.debug.print("ztcl: a C package called {s} (slot {d} of the {s} stubs table), which ztcl does not have\n", .{ nm, i, k.label() });
    if (current) |sh| {
        if (sh.state.missing == null) sh.state.missing = .{ .kind = k, .slot = i };
    }
}

/// Runs `f` with `sh` as the current shadow. After the call, a call of
/// a slot with no function is an error.
pub fn callC(sh: *Shadow, comptime R: type, f: anytype, args: anytype) Error!R {
    const prev = current;
    current = sh;
    defer current = prev;
    @import("chan.zig").last = &sh.core;
    sh.state.missing = null;
    sh.it.result = Value.empty;
    obj.Tcl_ResetResult(&sh.core);
    const r = @call(.auto, f, args);
    if (sh.state.missing) |m| {
        sh.state.missing = null;
        return sh.it.failCode("TCL CEXT MISSING", "the C package called {s} (slot {d} of the {s} stubs table), which ztcl does not have", .{ stubs.name(m.kind, m.slot) orelse "a reserved slot", m.slot, m.kind.label() });
    }
    return r;
}

/// A string for C code that stays valid until the process ends. The
/// set keeps one copy of each text.
pub fn keep(text: []const u8) Error![*:0]const u8 {
    const S = struct {
        var set: std.StringHashMapUnmanaged(void) = .empty;
        var lock: std.atomic.Mutex = .unlocked;
    };
    while (!S.lock.tryLock()) {}
    defer S.lock.unlock();
    if (S.set.getKey(text)) |k| return @ptrCast(k.ptr);
    const z = try gpa.dupeSentinel(u8, text, 0);
    try S.set.put(gpa, z, {});
    return z.ptr;
}

// ---- load ----

/// A package of `load` or `Tcl_StaticPackage` in this process. The file
/// stays open until the process ends. A static package has no file.
pub const Pkg = struct {
    path: []const u8,
    /// The prefix of the init function, such as "Sqlite".
    prefix: []const u8,
    handle: ?*anyopaque,
    init: ?InitFn,
};
pub var pkgs: std.ArrayList(Pkg) = .empty;
pub var pkgs_lock: std.atomic.Mutex = .unlocked;

pub fn lockPkgs() void {
    while (!pkgs_lock.tryLock()) {}
}

pub fn register(it: *Interp) std.mem.Allocator.Error!void {
    if (comptime !supported) return;
    try it.register("load", cmdLoad);
}

const usage = "load ?-global? ?-lazy? ?--? fileName ?packageName? ?interp?";

pub fn cmdLoad(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    var i: usize = 1;
    var global = false;
    // Options come only before the last word, as in Tcl_LoadObjCmd.
    while (i + 1 < argv.len) {
        const a = try it.str(argv[i]);
        if (a.len == 0 or a[0] != '-') break;
        i += 1;
        if (std.mem.eql(u8, a, "--")) break;
        if (std.mem.eql(u8, a, "-global")) {
            global = true;
        } else if (!std.mem.eql(u8, a, "-lazy")) {
            return it.failCode("TCL LOOKUP INDEX option", "bad option \"{s}\": must be -global, -lazy, or --", .{a});
        }
    }
    const rest = argv[i..];
    if (rest.len < 1 or rest.len > 3) return it.wrongArgs(usage);
    const file = try it.str(rest[0]);
    const name: []const u8 = if (rest.len >= 2) try it.str(rest[1]) else "";
    if (rest.len == 3 and (try it.str(rest[2])).len != 0) {
        return it.fail("load: the interp argument is not supported yet", .{});
    }
    if (file.len == 0 and name.len == 0) return it.fail("must specify either file name or package name", .{});
    if (try @import("../pkg.zig").loadStatic(it, file, name)) return Value.empty;
    const path: [:0]const u8 = if (file.len == 0) "" else try hostPath(it, file);
    const pkg = try findPkg(it, file, path, name, global);
    const sh = try shadowOf(it);
    if (sh.state.loaded.contains(pkg.prefix)) return Value.empty;
    const init = pkg.init orelse return it.failCode("TCL OPERATION LOAD", "package \"{s}\" has no init function", .{pkg.prefix});
    const rc = try callC(sh, c_int, init, .{sh});
    const res = try takeResult(sh);
    if (rc != TCL_OK) {
        it.result = res;
        return error.TclError;
    }
    try sh.state.loaded.put(gpa, try gpa.dupe(u8, pkg.prefix), {});
    return res;
}

/// The package of a file and a name, as Tcl matches them: the same file
/// with the same name or no name, or no file and the name of a package
/// of another file or of `Tcl_StaticPackage`. A new file opens and gets
/// its init function.
fn findPkg(it: *Interp, file: []const u8, path: [:0]const u8, name: []const u8, global: bool) Error!Pkg {
    lockPkgs();
    defer pkgs_lock.unlock();
    var default: ?Pkg = null;
    for (pkgs.items) |p| {
        const names = name.len != 0 and std.ascii.eqlIgnoreCase(p.prefix, name);
        const files = std.mem.eql(u8, p.path, path);
        if (files and (names or name.len == 0)) return p;
        if (names and path.len == 0) default = p;
        if (files and !names and path.len != 0) {
            return it.failCode("TCL OPERATION LOAD SPLITPERSONALITY", "file \"{s}\" is already loaded for package \"{s}\"", .{ path, p.prefix });
        }
    }
    if (path.len == 0) {
        return default orelse it.failCode("TCL OPERATION LOAD NOTSTATIC", "package \"{s}\" isn't loaded statically", .{name});
    }
    const prefix = try capital(if (name.len != 0) name else prefixOf(file));
    const sym = try std.fmt.allocPrintSentinel(it.alloc(), "{s}_Init", .{prefix}, 0);
    const h = dl.open(path.ptr, global) orelse {
        // The loader of Tcl on macOS (dyld) gives the text of dlerror
        // alone, and the loader of the other Unix hosts names the file.
        if (comptime builtin.os.tag.isDarwin()) return it.fail("{s}", .{dl.err()});
        return it.fail("couldn't load file \"{s}\": {s}", .{ file, dl.err() });
    };
    const f = dl.sym(h, sym.ptr) orelse dl.sym(h, (try std.fmt.allocPrintSentinel(it.alloc(), "_{s}", .{sym}, 0)).ptr) orelse {
        const msg = dl.err();
        dl.close(h);
        return it.failCode(try std.fmt.allocPrint(it.alloc(), "TCL LOOKUP LOAD_SYMBOL {s}", .{sym}), "cannot find symbol \"{s}\": {s}", .{ sym, msg });
    };
    const p: Pkg = .{ .path = try gpa.dupe(u8, path), .prefix = prefix, .handle = h, .init = @ptrCast(@alignCast(f)) };
    try pkgs.append(gpa, p);
    return p;
}

/// The result of a call into C: the string of the `result` field when
/// the package wrote one there, else the text of the result object of
/// `obj.zig` when it is not empty, else the result of the interpreter. The interpreter and
/// the shadow then have the empty result again.
pub fn takeResult(sh: *Shadow) Error!Value {
    const legacy = std.mem.span(sh.core.result_dont_use);
    const r: Value = if (legacy.len != 0)
        .{ .str = try sh.it.alloc().dupe(u8, legacy) }
    else if (sh.core.result != null and obj.text(sh.core.result.?).len != 0)
        try fromObj(sh.it, sh.core.result.?)
    else
        sh.it.result;
    sh.core.result_dont_use = "";
    obj.Tcl_ResetResult(&sh.core);
    sh.it.result = Value.empty;
    return r;
}

// ---- The bridge of values ----
//
// A value crosses as an `Arg` of `host.zig`. An int and a double cross
// as their numbers, and text as its bytes, in the modified UTF-8 of Tcl
// in C memory, where U+0000 is the two bytes C0 80. A list, a byte
// array, and a tensor cross with no copy, as an object of the type
// "ztcl" that pins the value (`vobj.zig`). An object of a type of a
// package becomes text that holds the object.

/// A new `Tcl_Obj` with no reference for `v`.
pub fn toObj(it: *Interp, v: Value) Error!*obj.Obj {
    return host.objOf(try zside.argOf(it, v));
}

/// The value of `o` for `it`.
pub fn fromObj(it: *Interp, o: *obj.Obj) Error!Value {
    return zside.valueOf(it, host.argOf(o));
}

test "cext: the bridge keeps the kind of a value" {
    if (comptime !supported) return error.SkipZigTest;
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const l = try value.newList(it.alloc(), &.{ .{ .int = 7 }, .{ .double = 0.5 }, .{ .str = "a\x00b" } });
    const o = try toObj(&it, l);
    obj.incr(o);
    defer obj.decr(o);
    try std.testing.expectEqualStrings("7 0.5 a\xc0\x80b", obj.text(o));
    const back = try fromObj(&it, o);
    try std.testing.expect(back == .list);
    const items = back.list.items();
    try std.testing.expectEqual(@as(i64, 7), items[0].int);
    try std.testing.expectEqual(@as(f64, 0.5), items[1].double);
    try std.testing.expectEqualStrings("a\x00b", items[2].str);
}

test "cext: the typed call runs the variable operations on the core" {
    if (comptime !supported) return error.SkipZigTest;
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const H = struct {
        pub fn handleOf(_: *Interp) Error!u32 {
            return 0;
        }
        pub fn interpOf(_: u32) ?*Interp {
            return null;
        }
        pub fn target(ip: *Interp, _: u32) Error!*interp_mod.Command {
            return ip.fail("no C commands in this test", .{});
        }
        pub fn isTarget(_: u32, _: *interp_mod.Command) bool {
            return false;
        }
    };
    const txt = struct {
        fn f(s: []const u8) host.Arg {
            return .{ .kind = 0, .len = @intCast(s.len), .bits = @intFromPtr(s.ptr) };
        }
    }.f;
    const Op = zside.Op;
    var out: host.Arg = undefined;
    const int7: host.Arg = .{ .kind = 1, .len = 0, .bits = 7 };
    try std.testing.expectEqual(0, zside.call(&it, @backingInt(Op.var_set), &.{ txt("v"), int7 }, &out, H));
    try std.testing.expectEqual(0, zside.call(&it, @backingInt(Op.var_get), &.{txt("v")}, &out, H));
    try std.testing.expectEqual(@as(u32, 1), out.kind);
    try std.testing.expectEqual(@as(u64, 7), out.bits);
    // upvar at level #0 from the global frame links a second name.
    try std.testing.expectEqual(0, zside.call(&it, @backingInt(Op.var_upvar), &.{ txt("#0"), txt("v"), txt("w") }, &out, H));
    try std.testing.expectEqualStrings("7", try it.str(try it.eval("set w")));
    try std.testing.expectEqual(0, zside.call(&it, @backingInt(Op.var_unset), &.{ txt("v"), txt("1") }, &out, H));
    try std.testing.expectEqual(1, zside.call(&it, @backingInt(Op.var_unset), &.{ txt("v"), txt("1") }, &out, H));
    try std.testing.expectEqual(0, zside.call(&it, @backingInt(Op.var_unset), &.{ txt("v"), txt("0") }, &out, H));
    try std.testing.expectEqual(1, zside.call(&it, @backingInt(Op.var_upvar), &.{ txt("9"), txt("v"), txt("w") }, &out, H));
    // Too few arguments and an unknown operation give an error.
    try std.testing.expectEqual(1, zside.call(&it, @backingInt(Op.var_set), &.{txt("v")}, &out, H));
    try std.testing.expectEqual(1, zside.call(&it, 999, &.{}, &out, H));
}

test "cext: the typed call runs the regexp engine and the interp tree" {
    if (comptime !supported) return error.SkipZigTest;
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const H = struct {
        pub fn handleOf(_: *Interp) Error!u32 {
            return 0;
        }
        pub fn interpOf(_: u32) ?*Interp {
            return null;
        }
        pub fn target(ip: *Interp, _: u32) Error!*interp_mod.Command {
            return ip.fail("no C commands in this test", .{});
        }
        pub fn isTarget(_: u32, _: *interp_mod.Command) bool {
            return false;
        }
    };
    const txt = struct {
        fn f(s: []const u8) host.Arg {
            return .{ .kind = 0, .len = @intCast(s.len), .bits = @intFromPtr(s.ptr) };
        }
    }.f;
    const int = struct {
        fn f(n: u64) host.Arg {
            return .{ .kind = 1, .len = 0, .bits = n };
        }
    }.f;
    const Op = zside.Op;
    var out: host.Arg = undefined;
    try std.testing.expectEqual(0, zside.call(&it, @backingInt(Op.re_about), &.{ txt("(a)(b)?"), int(0) }, &out, H));
    try std.testing.expectEqualStrings("2", try it.str(try zside.valueOf(&it, out)));
    try std.testing.expectEqual(1, zside.call(&it, @backingInt(Op.re_about), &.{ txt("(a"), int(0) }, &out, H));
    // NOCASE, from character 2: the indices count from the start of the text.
    try std.testing.expectEqual(0, zside.call(&it, @backingInt(Op.re_exec), &.{ txt("b(c)"), int(0o10), txt("\u{e9}bxBC"), int(2) }, &out, H));
    const v = try zside.valueOf(&it, out);
    try std.testing.expectEqualStrings("{3 4} {4 4}", try it.str(v));
    try std.testing.expectEqual(0, zside.call(&it, @backingInt(Op.re_exec), &.{ txt("z"), int(0), txt("abc"), int(0) }, &out, H));
    try std.testing.expectEqualStrings("", try it.str(try zside.valueOf(&it, out)));
    try std.testing.expectEqual(0, zside.call(&it, @backingInt(Op.math_funcs), &.{txt("s?n")}, &out, H));
    try std.testing.expectEqualStrings("sin", try it.str(try zside.valueOf(&it, out)));
    try std.testing.expectEqual(0, zside.call(&it, @backingInt(Op.cmd_count), &.{}, &out, H));
    try std.testing.expectEqual(@as(u32, 1), out.kind);
    // With no capability interp, no child.
    try std.testing.expectEqual(1, zside.call(&it, @backingInt(Op.child_create), &.{ txt("c"), int(0) }, &out, H));
    try std.testing.expectEqualStrings("invalid command name \"::interp\"", try it.str(try zside.valueOf(&it, out)));
}

test "cext: a list crosses with no copy, and a package object comes back" {
    if (comptime !supported) return error.SkipZigTest;
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // A list of ztcl goes to C as an object of the type "ztcl", and comes
    // back as the same list. C gets the elements on demand.
    const l = try value.newList(it.alloc(), &.{ .{ .int = 1 }, .{ .str = "x" } });
    const o = try toObj(&it, l);
    obj.incr(o);
    try std.testing.expect(o.typePtr == &obj.list_type and o.bytes == null);
    try std.testing.expect((try fromObj(&it, o)).list.items().ptr == l.list.items().ptr);
    try std.testing.expectEqualStrings("1 x", obj.text(o));
    const rep = obj.listRep(o);
    try std.testing.expectEqual(@as(usize, 2), rep.items.items.len);
    try std.testing.expect(obj.isInt(rep.items.items[0]));
    obj.decr(o);
    // An object of a type of a package: ztcl keeps it while its text is
    // live, and gives it back to C with its type.
    const T = struct {
        var freed = false;
        fn free(_: *obj.Obj) callconv(.c) void {
            freed = true;
        }
        const t: obj.ObjType = .{ .name = "pkg", .free = &free, .dup = null, .update = null, .set_from_any = null };
    };
    const p = obj.Tcl_NewStringObj("pkg", 3);
    p.typePtr = &T.t;
    obj.incr(p);
    const v = try fromObj(&it, p);
    try std.testing.expectEqual(@as(@import("abi.zig").Size, 2), p.refCount);
    try std.testing.expect(try toObj(&it, v) == p);
    obj.decr(p);
    it.collect();
    // The next crossing lets the object go.
    _ = try toObj(&it, .{ .str = "y" });
    try std.testing.expect(T.freed);
}

/// The host path of the file of a script. The root folder mode has no
/// host path, and C code reaches the host anyway, so `load` needs the
/// host mode or no file capability.
fn hostPath(it: *Interp, file: []const u8) Error![:0]const u8 {
    if (it.fs.host) {
        if (try fsroot.normal(it, file)) |p| return it.alloc().dupeSentinel(u8, p, 0);
    } else if (it.fs.fd >= 0 or it.fs.ro.len > 0) {
        return it.fail("couldn't load file \"{s}\": load needs the host mode of the file capability", .{file});
    }
    return it.alloc().dupeSentinel(u8, file, 0);
}

/// The prefix of the init function from a file name, as Tcl 8.6 makes
/// it: the tail, with no "lib" at the start, up to the first character
/// that is not a letter or "_".
fn prefixOf(file: []const u8) []const u8 {
    var tail = std.fs.path.basename(file);
    if (std.mem.startsWith(u8, tail, "lib")) tail = tail[3..];
    var n: usize = 0;
    while (n < tail.len and (std.ascii.isAlphabetic(tail[n]) or tail[n] == '_' or tail[n] >= 0x80)) n += 1;
    return tail[0..n];
}

/// The prefix with the first letter in upper case and the others in
/// lower case, in C memory.
fn capital(prefix: []const u8) Error![]const u8 {
    const out = try gpa.dupe(u8, prefix);
    for (out, 0..) |*c, j| c.* = if (j == 0) std.ascii.toUpper(c.*) else std.ascii.toLower(c.*);
    return out;
}

test "cext: a package of the wasm engine gets a list as a copy, not as an object of the host (#2377)" {
    if (comptime !supported) return error.SkipZigTest;
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const l = try value.newList(it.alloc(), &.{ .{ .int = 1 }, .{ .str = "x" } });
    try std.testing.expectEqual(@as(u32, 4), (try zside.argOf(&it, l)).kind);
    zside.copy_only = true;
    defer zside.copy_only = false;
    const a = try zside.argOf(&it, l);
    try std.testing.expectEqual(@as(u32, 3), a.kind);
    try std.testing.expectEqualStrings("1 x", try it.str(try zside.valueOf(&it, a)));
}

test "cext: prefixOf follows the rule of Tcl 8.6" {
    try std.testing.expectEqualStrings("sqlite", prefixOf("/a/libsqlite3.54.1.so"));
    try std.testing.expectEqualStrings("tdom", prefixOf("tdom0.9.so"));
    try std.testing.expectEqualStrings("z", prefixOf("/usr/lib/libz.so.1"));
}

test "cext: load needs the capability cext" {
    if (comptime !supported) return error.SkipZigTest;
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try std.testing.expect(!it.commands.contains("load"));
    try it.allow(@backingInt(interp_mod.Capability.cext));
    try std.testing.expect(it.commands.contains("load"));
    try std.testing.expectError(error.TclError, it.eval("load /nonexistent/libnone.so"));
}

test "cext: a slot with no function makes the call an error" {
    if (comptime !supported) return error.SkipZigTest;
    // The first public slot with no function, if one is left.
    const slot = comptime blk: {
        @setEvalBranchQuota(100_000);
        for (0..stubs.len(.public)) |i| {
            if (stubs.name(.public, i) != null and !stubs.done(.public, i)) break :blk @as(?usize, i);
        }
        break :blk null;
    };
    if (slot == null) return error.SkipZigTest;
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const sh = try shadowOf(&it);
    const f: *const fn () callconv(.c) usize = @ptrCast(@alignCast(stubs.public.slots[slot.?].?));
    try std.testing.expectError(error.TclError, callC(sh, usize, f, .{}));
    const want = try std.fmt.allocPrint(std.testing.allocator, "the C package called {s} (slot {d} of the public stubs table), which ztcl does not have", .{ stubs.name(.public, slot.?).?, slot.? });
    defer std.testing.allocator.free(want);
    try std.testing.expectEqualStrings(want, try it.str(it.result));
}

test "cext: the tables have the layout of their Tcl release" {
    // 691 public slots at 8.6 and 9.0, and 703 at 9.1.
    const n: usize = switch (@import("abi.zig").version) {
        .@"8.6", .@"9.0" => 691,
        .@"9.1" => 703,
    };
    try std.testing.expectEqual(@as(usize, 16 + 8 * n), @sizeOf(@TypeOf(stubs.public)));
    try std.testing.expectEqual(stubs.magic, stubs.public.magic);
    try std.testing.expectEqual(@as(usize, 16), @offsetOf(obj.Interp, "stub_table") - 8);
}

test "cext: each function of a slot has the integer types of its Tcl release" {
    const abi = @import("abi.zig");
    const bad = comptime abi.mismatches(stubs.groups, abi.version);
    for (bad) |n| std.debug.print("{s} slot of another type: {s}\n", .{ @tagName(abi.version), n });
    try std.testing.expectEqual(@as(usize, 0), bad.len);
}

test "cext: a function with int in place of Tcl_Size gives its slot and argument" {
    const Bad = struct {
        pub fn Tcl_AppendToObj(o: ?*anyopaque, b: [*c]const u8, n: c_int) callconv(.c) void {
            _ = .{ o, b, n };
        }
        pub fn Tcl_GetCharLength(o: ?*anyopaque) callconv(.c) c_int {
            _ = o;
            return 0;
        }
        pub fn Tcl_NewStringObj(b: [*c]const u8, n: isize) callconv(.c) ?*anyopaque {
            _ = .{ b, n };
            return null;
        }
    };
    const abi = @import("abi.zig");
    const pub90 = &abi.Version.@"9.0".slots().public;
    const bad = comptime abi.check(.{Bad}, pub90, isize);
    try std.testing.expectEqual(@as(usize, 2), bad.len);
    try std.testing.expectEqualStrings("Tcl_AppendToObj: argument 3", bad[0]);
    try std.testing.expectEqualStrings("Tcl_GetCharLength: the result", bad[1]);
    // The same functions have the types of 8.6 except Tcl_NewStringObj.
    const bad86 = comptime abi.check(.{Bad}, &abi.Version.@"8.6".slots().public, c_int);
    try std.testing.expectEqual(@as(usize, 1), bad86.len);
    try std.testing.expectEqualStrings("Tcl_NewStringObj: argument 2", bad86[0]);
}

test "cext: Tcl_DStringAppendElement puts a space and quotes # as Tcl does" {
    if (comptime !supported) return error.SkipZigTest;
    const cases = [_]struct { before: []const u8, elem: [:0]const u8, want: []const u8 }{
        .{ .before = "x \\{", .elem = "ab}", .want = "x \\{ ab\\}" },
        .{ .before = "a{", .elem = "abc", .want = "a{ abc" },
        .{ .before = " ", .elem = "#", .want = " {#}" },
        .{ .before = "x ", .elem = "#", .want = "x #" },
        .{ .before = "x { ", .elem = "#", .want = "x { {#}" },
    };
    for (cases) |c| {
        var ds: obj.DString = undefined;
        obj.Tcl_DStringInit(&ds);
        defer obj.Tcl_DStringFree(&ds);
        _ = obj.Tcl_DStringAppend(&ds, c.before.ptr, @intCast(c.before.len));
        _ = obj.Tcl_DStringAppendElement(&ds, c.elem.ptr);
        try std.testing.expectEqualStrings(c.want, ds.string[0..@intCast(ds.length)]);
    }
}

test "cext: Tcl_WrongNumArgs and an empty key of Tcl_GetIndexFromObj" {
    if (comptime !supported) return error.SkipZigTest;
    var ip: obj.Interp = .{};
    defer obj.Tcl_ResetResult(&ip);
    const words = [_]*obj.Obj{ obj.Tcl_NewStringObj("mycmd", -1), obj.Tcl_NewStringObj("foo", -1) };
    for (words) |w| obj.incr(w);
    defer for (words) |w| obj.decr(w);
    obj.Tcl_WrongNumArgs(&ip, 2, &words, "");
    try std.testing.expectEqualStrings("wrong # args: should be \"mycmd foo\"", obj.text(obj.result(&ip)));
    const table = [_:null]?[*:0]const u8{ "a", "b", "c" };
    const key = obj.Tcl_NewStringObj("", 0);
    obj.incr(key);
    defer obj.decr(key);
    var idx: c_int = 0;
    try std.testing.expectEqual(TCL_ERROR, obj.Tcl_GetIndexFromObj(&ip, key, @ptrCast(&table), "token", 0, &idx));
    try std.testing.expectEqualStrings("ambiguous token \"\": must be a, b, or c", obj.text(obj.result(&ip)));
}

test "cext: Tcl_ObjPrintf and Tcl_Format read each size and conversion (#2599)" {
    if (comptime !supported) return error.SkipZigTest;
    const strings = @import("strings.zig");
    const v86 = @import("abi.zig").version == .@"8.6";
    // Each wanted text is the answer of a C package on Tcl 8.6.14 and 9.1.0.
    const T = struct {
        fn printf(want: []const u8, o: *obj.Obj) !void {
            obj.incr(o);
            defer obj.decr(o);
            try std.testing.expectEqualStrings(want, obj.text(o));
        }
        fn format(want: []const u8, code: []const u8, fmt: [:0]const u8, args: []const []const u8) !void {
            var ip: obj.Interp = .{};
            defer obj.Tcl_ResetResult(&ip);
            var objv: [3]*obj.Obj = undefined;
            for (args, objv[0..args.len]) |a, *o| {
                o.* = obj.Tcl_NewStringObj(a.ptr, @intCast(a.len));
                obj.incr(o.*);
            }
            defer for (objv[0..args.len]) |o| obj.decr(o);
            const r = strings.Tcl_Format(&ip, fmt.ptr, @intCast(args.len), &objv);
            if (code.len == 0) return printf(want, r orelse return error.TestUnexpectedResult);
            try std.testing.expectEqual(null, r);
            try std.testing.expectEqualStrings(want, obj.text(obj.result(&ip)));
            try std.testing.expectEqualStrings(code, obj.text(ip.err_code.?));
        }
    };
    const i = struct {
        fn int(n: c_int) c_int {
            return n;
        }
    }.int;
    const big: c_longlong = 4611686018427387904;
    const p = strings.Tcl_ObjPrintf;
    try T.printf("-7|123456789012|9     |ab|xy|0003.142|0xff|A|%", p("%d|%5ld|%-6lld|%s|%.*s|%08.3f|%#x|%c|%%", i(-7), @as(c_long, 123456789012), @as(c_longlong, 9), "ab", i(2), "xyz", @as(f64, 3.14159), i(255), i(65)));
    try T.printf("Unable to format \"%hhd\" with supplied arguments: 1", p("%hhd", i(1)));
    try T.printf("ffffffffffffffff|ffff", p("%llx|%hx", @as(c_longlong, -1), i(-1)));
    try T.printf("A|B|ab", p("%lc|%llc|%s", @as(c_long, 65), @as(c_longlong, 66), "ab"));
    try T.printf("Unable to format \"%llc\" with supplied arguments: 5000000000", p("%llc", @as(c_longlong, 5000000000)));
    // A precision that cuts a character.
    try T.printf("|a|\u{20ac}|a|a|", p("%.1s|%.2s|%.5s|%.2s|%.2s|%.5s", "\u{e9}x", "a\u{e9}x", "\u{20ac}\u{20ac}", "a\xe9zz", "a\xa9zz", "\xc3"));
    if (v86) {
        try T.printf("ffffffffffffffff", p("%x", i(-1)));
        try T.printf("Unable to format \"%zd\" with supplied arguments: 5", p("%zd", @as(isize, 5)));
        try T.printf("Unable to format \"%p|%d\" with supplied arguments: 5", p("%p|%d", @as(isize, 5)));
    } else {
        try T.printf("ffffffff", p("%x", i(-1)));
        try T.printf("4611686018427387904|5|6|7|8|9|3", p("%zd|%td|%jd|%qd|%I64d|%I32d|%Id", @as(isize, big), @as(isize, 5), @as(c_longlong, 6), @as(c_longlong, 7), @as(c_longlong, 8), i(9), i(3)));
        try T.printf("0x1234abc|    0x0|18446744073709551615", p("%p|%7p|%llu", @as(usize, 0x1234abc), @as(usize, 0), @as(c_longlong, -1)));
        // A %s after each argument of another size shows a shift.
        const tm = @import("tommath.zig");
        var m: tm.MpInt = undefined;
        const mo = obj.Tcl_NewStringObj("-99999999999999999999", -1);
        obj.incr(mo);
        defer obj.decr(mo);
        try std.testing.expectEqual(@as(c_int, 0), tm.slots.Tcl_GetBignumFromObj(null, mo, &m));
        defer tm.slots.TclBN_mp_clear(&m);
        try T.printf("-99999999999999999999|ab", p("%Ld|%s", &m, "ab"));
        const va = @import("va.zig");
        if (va.VaList == std.builtin.VaListX86_64) {
            // The registers of the integers and the stack.
            try T.printf("1.500000|ab|2.500000|cd|e|f|3.5|g", p("%Lf|%s|%f|%s|%s|%s|%Lg|%s", @as(c_longdouble, 1.5), "ab", @as(f64, 2.5), "cd", "e", "f", @as(c_longdouble, 3.5), "g"));
        }
        try T.printf("0|ffffffff|ab", p("%Id|%Ix|%s", @as(isize, big), @as(isize, -1), "ab"));
        try T.printf("0x1.8p+0|0x1.999999999999Ap-4", p("%a|%A", @as(f64, 1.5), @as(f64, 0.1)));
    }
    try T.format("not enough arguments for all format specifiers", "TCL FORMAT FIELDVARMISMATCH", "%s%s", &.{"a"});
    try T.format("   ab|4611686018427387904", "", "%5s|%lld", &.{ "ab", "4611686018427387904" });
    try T.format("99999999999999999999|-56bc75e2d630fffff", "", "%lld|%llx", &.{ "99999999999999999999", "-99999999999999999999" });
    try T.format("7766279631452241919|1208925819614629174706176.000000", "", "%ld|%f", &.{ "99999999999999999999", "0xFFFFFFFFFFFFFFFFFFFF" });
    try T.format(if (v86) "5000000000" else "705032704", "", "%d", &.{"5000000000"});
    try T.format("integer value too large to represent", "ARITH IOVERFLOW {integer value too large to represent}", "%c", &.{"5000000000"});
    try T.format("floating point value is Not a Number", "TCL VALUE DOUBLE NAN", "%f", &.{"NaN"});
    try T.format("expected integer but got \"x\"", "TCL VALUE NUMBER", "%lld", &.{"x"});
    if (!v86) try T.format("5|0x5|0x1.8p+0", "", "%zd|%p|%a", &.{ "5", "5", "1.5" });
}

test "cext: the conversions of Tcl 9 stop, replace, and wait as Tcl does" {
    if (@import("abi.zig").version == .@"8.6") return error.SkipZigTest;
    const c9 = @import("convert9.zig");
    var dst: [16]u8 = undefined;
    var st: usize = 0;
    // A cut UTF-8 form waits for more bytes, and is not valid at the end.
    var g = c9.toUtf(.utf8, "A\xC3", c9.START, &st, &dst, 99);
    try std.testing.expectEqual(c9.MULTIBYTE, g.rc);
    try std.testing.expectEqual(@as(usize, 1), g.read);
    g = c9.toUtf(.utf8, "A\xC3", c9.START | c9.END, &st, &dst, 99);
    try std.testing.expectEqual(c9.SYNTAX, g.rc);
    g = c9.toUtf(.utf8, "A\xC3", c9.START | c9.END | c9.PROFILE_REPLACE, &st, &dst, 99);
    try std.testing.expectEqualStrings("A\xEF\xBF\xBD", dst[0..g.wrote]);
    // A NUL of UTF-8 is C0 80 inside, and a high half of CESU-8 waits
    // with no error.
    g = c9.toUtf(.utf8, "\x00", c9.START | c9.END, &st, &dst, 99);
    try std.testing.expectEqualStrings("\xC0\x80", dst[0..g.wrote]);
    g = c9.toUtf(.{ .form = .{ .unit = .cesu8, .le = true } }, "A\xED\xA0\xBD", c9.START, &st, &dst, 99);
    try std.testing.expectEqual(c9.OK, g.rc);
    try std.testing.expectEqual(@as(usize, 1), g.read);
    // A character of UTF-16 above U+FFFF has two halves, and too little
    // space stops.
    const le16: c9.Kind = .{ .form = .{ .unit = .utf16, .le = true } };
    g = c9.fromUtf(le16, "\xF0\x9F\x98\x80", c9.START | c9.END, &st, &dst);
    try std.testing.expectEqualStrings("\x3D\xD8\x00\xDE", dst[0..g.wrote]);
    g = c9.fromUtf(le16, "AB", c9.START | c9.END, &st, dst[0..3]);
    try std.testing.expectEqual(c9.NOSPACE, g.rc);
    try std.testing.expectEqual(@as(usize, 2), g.wrote);
    // A character that ASCII does not have is unknown when strict.
    g = c9.fromUtf(.ascii, "\xC3\xA9", c9.START | c9.END, &st, &dst);
    try std.testing.expectEqual(c9.UNKNOWN, g.rc);
}

test "cext: the conversions of Tcl 8.6 follow its rules over the encodings of ztcl" {
    if (@import("abi.zig").version != .@"8.6") return error.SkipZigTest;
    const c9 = @import("convert9.zig");
    var dst: [16]u8 = undefined;
    var st: usize = 0;
    // A bad byte is the character of the byte, and STOPONERROR stops.
    var g = c9.toUtf(.utf8, "A\x80", c9.START | c9.END, &st, &dst, 99);
    try std.testing.expectEqualStrings("A\xC2\x80", dst[0..g.wrote]);
    g = c9.toUtf(.utf8, "A\x80", c9.START | c9.END | c9.STOPONERROR, &st, &dst, 99);
    try std.testing.expectEqual(c9.SYNTAX, g.rc);
    // A character above U+FFFF is two characters: its surrogate halves.
    g = c9.toUtf(.utf8, "\xF0\x9F\x98\x80", c9.START | c9.END, &st, &dst, 99);
    try std.testing.expectEqualStrings("\xED\xA0\xBD\xED\xB8\x80", dst[0..g.wrote]);
    try std.testing.expectEqual(@as(usize, 2), g.chars);
    // A table of an .enc file converts both ways.
    const cp1252 = c9.kindOf("cp1252").?;
    g = c9.toUtf(cp1252, "A\x80", c9.START | c9.END, &st, &dst, 99);
    try std.testing.expectEqualStrings("A\xE2\x82\xAC", dst[0..g.wrote]);
    g = c9.fromUtf(cp1252, "A\xE2\x82\xAC\xE4\xB8\xAD", c9.START | c9.END, &st, &dst);
    try std.testing.expectEqualStrings("A\x80?", dst[0..g.wrote]);
    g = c9.fromUtf(cp1252, "A\xE4\xB8\xAD", c9.START | c9.END | c9.STOPONERROR, &st, &dst);
    try std.testing.expectEqual(c9.UNKNOWN, g.rc);
    // Text to UTF-8 needs more than TCL_UTF_MAX bytes of free space.
    g = c9.fromUtf(.utf8, "abc", c9.START | c9.END, &st, dst[0..4]);
    try std.testing.expectEqual(c9.NOSPACE, g.rc);
    try std.testing.expectEqual(@as(usize, 1), g.wrote);
}

test "cext: encoding names of ztcl gets the encodings of Tcl_CreateEncoding" {
    const encoding = @import("encoding.zig");
    const enc = @import("../enc.zig");
    const t: encoding.EncodingType = .{ .name = "cxtestenc", .to_utf = null, .from_utf = null, .free = null, .client_data = null, .null_size = 1 };
    const h = encoding.Tcl_CreateEncoding(&t);
    defer encoding.Tcl_FreeEncoding(h);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const names = try enc.package_names.?(arena.allocator());
    for (names) |n| {
        if (std.mem.eql(u8, n, "cxtestenc")) break;
    } else return error.TestUnexpectedResult;
}
