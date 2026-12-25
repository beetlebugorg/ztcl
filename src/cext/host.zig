//! The slots that call ztcl: commands, scripts, variables, the
//! non-recursive engine, and the package slots. The native path
//! (`stubs.zig`) and the WebAssembly path (`wasm_stubs.zig`) use this one
//! file, so each slot here has one implementation for the two paths.
//!
//! A call to ztcl goes through `host`, a set of functions with the
//! handle of the interp of ztcl. In the WebAssembly path, they are the
//! imports of the module `ztcl`. In the native path, `native.zig` sets
//! them to functions that call the interpreter. A value crosses as an
//! `Arg`: its kind, and an int, a double, or the address and the length
//! of its text. Text from ztcl is in the exchange buffer
//! (`ztcl_cext_buf`). ztcl calls a command of a package through
//! `ztcl_cext_dispatch` with the arguments in `ztcl_cext_args`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const abi = @import("abi.zig");
const builtin = @import("builtin");
const value = @import("../value.zig");
const obj = @import("obj.zig");
const chanops = @import("chanops.zig");

const gpa = std.heap.c_allocator;

/// The two sides share memory: an object crosses as kind 4.
const native = blk: {
    const o = @import("build_options");
    break :blk @hasDecl(o, "cext") and o.cext and !@import("builtin").cpu.arch.isWasm();
};
const vobj = if (native) @import("vobj.zig") else struct {};

/// The slots of this file for the table builder of `table.zig`.
pub const slots = @This();

// The names of obj.zig that this file uses.
const DString = obj.DString;
const ERROR = obj.ERROR;
const Interp = obj.Interp;
const OK = obj.OK;
const Obj = obj.Obj;
const Tcl_DStringInit = obj.Tcl_DStringInit;
const Tcl_GetIndexFromObjStruct = obj.Tcl_GetIndexFromObjStruct;
const Tcl_GetString = obj.Tcl_GetString;
const Tcl_NewDoubleObj = obj.Tcl_NewDoubleObj;
const Tcl_NewStringObj = obj.Tcl_NewStringObj;
const Tcl_GetBooleanFromObj = obj.Tcl_GetBooleanFromObj;
const Tcl_GetDoubleFromObj = obj.Tcl_GetDoubleFromObj;
const Tcl_GetLongFromObj = obj.Tcl_GetLongFromObj;
const setText = obj.setText;
const freeIntRep = obj.freeIntRep;
const Tcl_NewWideIntObj = obj.Tcl_NewWideIntObj;
const Tcl_ResetResult = obj.Tcl_ResetResult;
const Tcl_SetObjResult = obj.Tcl_SetObjResult;
const decr = obj.decr;
const dsAppend = obj.dsAppend;
const incr = obj.incr;
const panicText = obj.panicText;
const result = obj.result;
const setResultText = obj.setResultText;
const text = obj.text;

pub fn Tcl_TranslateFileName(_: ?*Interp, name: [*:0]const u8, ds: *DString) callconv(.c) [*:0]u8 {
    Tcl_DStringInit(ds);
    dsAppend(ds, std.mem.span(name));
    return @ptrCast(ds.string);
}

// ---- Commands, scripts, and variables ----
//
// These slots call ztcl through the imports of the module `ztcl`. A
// value crosses as an `Arg`: its kind, and an int, a double, or the
// address and the length of its text. The text of a reply from ztcl is
// in the exchange buffer of the package (`ztcl_cext_buf`).

/// A value that crosses the boundary. `kind` is 0 for text, 1 for an
/// int, 2 for a double, and 3 for a list. For text, `bits` is the
/// address in the memory of the side that sends it. For a list, `len` is
/// the count of elements and `bits` the address of an array of `Arg`s
/// in that memory. Text is in the modified UTF-8 of Tcl, where U+0000 is
/// the two bytes C0 80. Kind 4 is only in the native path, where the two
/// sides share memory: `bits` is the address of a `Tcl_Obj` of the type
/// "ztcl" or of a type of a package (`vobj.zig`), which crosses with no
/// copy.
pub const Arg = extern struct {
    kind: u32,
    len: u32,
    bits: u64,
};

/// The operations of the typed call `Host.call` (`zside.call`). Each
/// one is a function of `zside.ops` with the same name, and its
/// arguments are an array of `Arg`s.
pub const Op = enum(u32) {
    /// {path}: the handle of the child at `path`, or 0.
    child = 1,
    /// The handle of the parent, or 0.
    parent = 2,
    /// {handle}: the path of that interp from this one, or an error.
    path = 3,
    is_safe = 4,
    make_safe = 5,
    /// {name targetHandle word ...}: makes alias `name` in this interp.
    alias = 6,
    /// {name}: the list {targetHandle word ...} of alias `name`.
    get_alias = 7,
    /// {name hiddenName}
    hide = 8,
    /// {hiddenName name}
    expose = 9,
    /// {depth}: sets the recursion limit and gives the old one.
    recursion = 10,
    /// 1 while a script of the interp runs, else 0.
    active = 11,
    /// {add name level strict} or {remove name}: an execution hook of
    /// the interp that runs command `name` (`trace.addExecHook`).
    exec_hook = 12,
    /// {name}: the value of a variable of the current frame.
    var_get = 13,
    /// {name value}
    var_set = 14,
    /// {name complain}: unsets a variable, as `unset` does.
    var_unset = 15,
    /// {level other local}: links `local` to `other` of frame `level`,
    /// as `upvar` does.
    var_upvar = 16,
    /// {pattern flags}: the count of the subexpressions of `pattern`,
    /// with the `TCL_REG_*` bits of `flags`.
    re_about = 17,
    /// {pattern flags text start}: the index pairs of the first match
    /// from character `start`, as `regexp -inline -indices -start`
    /// gives them, or an empty list.
    re_exec = 18,
    /// {?pattern?}: the names of the math functions, as `info functions`.
    math_funcs = 19,
    /// The count of `info cmdcount`.
    cmd_count = 20,
    /// {path safe}: makes a child interp, as `interp create`.
    child_create = 21,
    /// {add name ops id} or {remove name ops id}: a trace of the
    /// variable `name` for the `trace.op_*` bits `ops`, whose target is
    /// the C command `id` of the package (`anonCommand`), with no name
    /// in a namespace (`trace.addTarget`).
    var_trace = 22,
    /// {add name ops id} or {remove name ops id}: a rename (1) or delete
    /// (2) trace of the command `name` whose target is the C command
    /// `id` (`trace.addCommandTarget`).
    cmd_trace = 23,
    /// {add id level strict} or {remove id}: an execution hook whose
    /// target is the C command `id` (`trace.addExecTarget`).
    exec_target = 24,
    /// {name ctx}: the full name of the namespace `name`, read from the
    /// namespace `ctx` (a full name, or empty for the current one), or
    /// empty when it does not exist (`ns.findSpace`).
    ns_find = 25,
    /// The full name of the current namespace.
    ns_current = 26,
    /// {name}: makes the namespace `name` and gives its full name.
    ns_create = 27,
    /// {name}: deletes the namespace of the full name `name`.
    ns_delete = 28,
    /// {space ?-clear? ?pattern ...?}: `namespace export` in the
    /// namespace of the full name `space`.
    ns_export = 29,
    /// {space ?-force? ?pattern ...?}: `namespace import` in `space`.
    ns_import = 30,
    /// {space ?pattern ...?}: `namespace forget` in `space`.
    ns_forget = 31,
    /// {space ?handler?}: `namespace unknown` of `space`.
    ns_unknown = 32,
    /// {name}: 1 when the command `name` is an ensemble, else 0.
    ens_exists = 33,
    /// {space name prefixes}: makes the ensemble command `name` of
    /// `space`, and gives its full name.
    ens_create = 34,
    /// {name option}: the value of an option of the ensemble `name`.
    ens_get = 35,
    /// {name option value}: sets an option of the ensemble `name`.
    ens_set = 36,
    /// {name ?n?}: `read` of the channel `name` of ztcl
    /// (`chan.slotRead`), all the data with no `n`.
    chan_read = 37,
    /// {name text}: `puts -nonewline`.
    chan_write = 38,
    /// {name}
    chan_close = 39,
    /// {name}: the list {count line} of `gets`.
    chan_gets = 40,
    /// {name}: `flush`, or nothing when the interp has no `flush`.
    chan_flush = 41,
    /// {name offset whence}
    chan_seek = 42,
    /// {name}
    chan_tell = 43,
    /// {name}
    chan_eof = 44,
    /// {name}: `fblocked`.
    chan_blocked = 45,
    /// {input|output name}: `chan pending`.
    chan_pending = 46,
    /// {name ?option? ?value ...?}: `fconfigure`.
    chan_configure = 47,
    /// {name}: the list {failed input output} (`chan.slotState`).
    chan_state = 48,
    /// {?pattern?}: `chan names`.
    chan_names = 49,
    /// `chan pipe`.
    chan_pipe = 50,
    /// {path mode ?perms?}: `open`, which gives the name of a channel.
    chan_open = 51,
    /// {word ...}: `socket` with these words.
    chan_socket = 52,
    /// {name text atEnd}: puts the bytes of `text` (one character each)
    /// back into the input of the channel (`chan.slotUngets`).
    chan_ungets = 53,
    /// {value endMs cmdGran timeGran fn ctx}: the limits of the interp on
    /// itself (`interplimit.setSelf`); an empty value or end is no
    /// limit, and fn and ctx are the addresses of the C handler.
    limit_self = 54,
    /// The `TCL_LIMIT_*` bits of the exceeded limits of the interp.
    limit_out = 55,
    /// The channels of a package in the WebAssembly library (#2445):
    /// each layer has a channel of ztcl whose driver calls its procs
    /// (`wdrv.zig`). A LAYER is the address of the layer in the package.
    /// {name layer mask}: makes the channel; gives its name.
    link_create = 56,
    /// {old new}: 1 when the name changed.
    link_rename = 57,
    /// {name}: the channel goes from the interp with no close.
    link_drop = 58,
    /// {name layer mask}: the layer goes on top of channel `name`;
    /// gives the hidden name of the channel below.
    link_stack = 59,
    /// {name hidden}
    link_unstack = 60,
    /// {name mask}: `Tcl_NotifyChannel`.
    link_notify = 61,
    _,
};

/// The imports to ztcl. The tests set fakes.
pub const Host = struct {
    /// Gives 0, 2 when the interp is deleted, and 1 for another error.
    cmd_create: *const fn (handle: u32, id: u32, name: [*]const u8, len: usize) callconv(.c) i32,
    cmd_delete: *const fn (handle: u32, name: [*]const u8, len: usize) callconv(.c) i32,
    /// Runs a script. Gives the code of Tcl, and the result in the reply.
    eval: *const fn (handle: u32, script: [*]const u8, len: usize, flags: c_int) callconv(.c) i32,
    /// Runs `script`, the text of the words of one command, as `eval`
    /// does, and each word of `words` (an `Arg` of kind 3) that is not
    /// text keeps its value (ztcl#1974). Null when the path has none:
    /// the text runs.
    eval_words: ?*const fn (handle: u32, script: [*]const u8, len: usize, words: *const Arg, flags: c_int) callconv(.c) i32 = null,
    pkg_provide: *const fn (handle: u32, name: [*]const u8, len: usize, version: [*]const u8, vlen: usize) callconv(.c) i32,
    /// Cancels the script of the interp, from any thread. Text of length
    /// 0 gives the default message. Null when the path has no cancel.
    cancel: ?*const fn (handle: u32, unwind: c_int, text: [*]const u8, len: usize) callconv(.c) i32 = null,
    /// Gives 1 when a cancel of the interp is pending, and 2 for an
    /// unwind, with the message in the reply. It takes the pending
    /// cancel. With `unwind_only`, a cancel with no unwind gives 0.
    canceled: ?*const fn (handle: u32, unwind_only: c_int) callconv(.c) i32 = null,
    /// Puts the error state of ztcl after an error in the reply: the list
    /// {errorCode errorInfo errorLine}. Null when the path has none.
    err_get: ?*const fn (handle: u32) callconv(.c) i32 = null,
    /// Gives ztcl the error state of a command that ends with an error or
    /// a return: the list {errorCode errorInfo hasInfo errorLine
    /// returnCode returnLevel}. An empty errorCode keeps the code of ztcl.
    err_set: ?*const fn (handle: u32, a: *const Arg) callconv(.c) i32 = null,
    /// Runs operation `op` (`Op`) with the `n` arguments at `args`. Gives
    /// the code of Tcl, and the value or the message in the reply.
    call: *const fn (handle: u32, op: u32, args: [*]const Arg, n: u32) callconv(.c) i32,
    /// The interp of the package for `handle` in the native path, where
    /// it is part of the shadow of ztcl. Null in the WebAssembly path.
    interp_ptr: ?*const fn (handle: u32) callconv(.c) ?*Interp = null,
};

const wasm_host = struct {
    extern "ztcl" fn cmd_create(handle: u32, id: u32, name: [*]const u8, len: usize) i32;
    extern "ztcl" fn cmd_delete(handle: u32, name: [*]const u8, len: usize) i32;
    extern "ztcl" fn eval(handle: u32, script: [*]const u8, len: usize, flags: c_int) i32;
    extern "ztcl" fn pkg_provide(handle: u32, name: [*]const u8, len: usize, version: [*]const u8, vlen: usize) i32;
    extern "ztcl" fn err_get(handle: u32) i32;
    extern "ztcl" fn err_set(handle: u32, a: *const Arg) i32;
    extern "ztcl" fn call(handle: u32, op: u32, args: [*]const Arg, n: u32) i32;
};

pub fn noHost() noreturn {
    panicText("the package has no host");
}

pub var host: Host = if (builtin.target.cpu.arch == .wasm32) .{
    .cmd_create = &wasm_host.cmd_create,
    .cmd_delete = &wasm_host.cmd_delete,
    .eval = &wasm_host.eval,
    .pkg_provide = &wasm_host.pkg_provide,
    .err_get = &wasm_host.err_get,
    .err_set = &wasm_host.err_set,
    .call = &wasm_host.call,
} else .{
    .cmd_create = struct {
        fn f(_: u32, _: u32, _: [*]const u8, _: usize) callconv(.c) i32 {
            noHost();
        }
    }.f,
    .cmd_delete = struct {
        fn f(_: u32, _: [*]const u8, _: usize) callconv(.c) i32 {
            noHost();
        }
    }.f,
    .eval = struct {
        fn f(_: u32, _: [*]const u8, _: usize, _: c_int) callconv(.c) i32 {
            noHost();
        }
    }.f,
    .call = struct {
        fn f(_: u32, _: u32, _: [*]const Arg, _: u32) callconv(.c) i32 {
            noHost();
        }
    }.f,
    .pkg_provide = struct {
        fn f(_: u32, _: [*]const u8, _: usize, _: [*]const u8, _: usize) callconv(.c) i32 {
            noHost();
        }
    }.f,
};

/// The reply of the last call to ztcl, and the reply of a dispatch. Each
/// thread has its own, as it has its own interps and exchange buffers: a
/// command of an interp on one thread must not give the result of a
/// command on another thread (ztk#2383).
pub threadlocal var reply: Arg = .{ .kind = 0, .len = 0, .bits = 0 };

/// The exchange buffer for text from the other side, and the area of
/// the arguments of a dispatch.
pub threadlocal var xbuf: std.ArrayList(u8) = .empty;
pub threadlocal var args_area: std.ArrayList(Arg) = .empty;

pub fn ztcl_cext_buf(len: usize) callconv(.c) [*]u8 {
    xbuf.ensureTotalCapacity(gpa, @max(len, 1)) catch panicText("out of memory");
    return xbuf.items.ptr;
}

pub fn ztcl_cext_args(argc: usize) callconv(.c) [*]Arg {
    args_area.ensureTotalCapacity(gpa, @max(argc, 1)) catch panicText("out of memory");
    return args_area.items.ptr;
}

pub fn ztcl_cext_reply() callconv(.c) *Arg {
    return &reply;
}

/// The object of a reply or an argument from ztcl.
pub fn objOf(a: Arg) *Obj {
    return switch (a.kind) {
        4 => @ptrFromInt(@as(usize, @intCast(a.bits))),
        1 => Tcl_NewWideIntObj(@bitCast(a.bits)),
        2 => Tcl_NewDoubleObj(@bitCast(a.bits)),
        3 => blk: {
            const o = obj.Tcl_NewListObj(0, null);
            if (a.len == 0) break :blk o;
            const p: [*]const Arg = @ptrFromInt(@as(usize, @intCast(a.bits)));
            const l = obj.listRep(o);
            l.items.ensureTotalCapacity(gpa, a.len) catch panicText("out of memory");
            for (p[0..a.len]) |e| {
                const eo = objOf(e);
                incr(eo);
                l.items.appendAssumeCapacity(eo);
            }
            break :blk o;
        },
        else => blk: {
            const p: [*]const u8 = @ptrFromInt(@as(usize, @intCast(a.bits)));
            // An integer outside 64 bits is text in ztcl, and a bignum
            // in C (ztcl#1974).
            if (obj.isBignumText(p[0..a.len])) {
                const o = obj.Tcl_NewObj();
                obj.setBignumText(o, p[0..a.len]);
                break :blk o;
            }
            break :blk Tcl_NewStringObj(p, @intCast(a.len));
        },
    };
}

/// The `Arg` arrays of the lists of the last `argOf`.
threadlocal var list_area: std.ArrayList(Arg) = .empty;

/// The value of an object for ztcl. Text stays in the memory of the
/// package until the next call, and the elements of a list stay until
/// the next `argOf`.
pub fn argOf(o: *Obj) Arg {
    if (o.typePtr != &obj.list_type or crosses(o)) return leafOf(o);
    // The area does not move while it fills, so the size comes first.
    list_area.clearRetainingCapacity();
    list_area.ensureTotalCapacity(gpa, @max(elementCount(o), 1)) catch panicText("out of memory");
    return listOf(o);
}

fn leafOf(o: *Obj) Arg {
    if (crosses(o)) return .{ .kind = 4, .len = 0, .bits = @intFromPtr(o) };
    if (obj.isInt(o)) return .{ .kind = 1, .len = 0, .bits = @bitCast(o.rep.wide) };
    if (o.typePtr == &obj.double_type) return .{ .kind = 2, .len = 0, .bits = @bitCast(o.rep.double) };
    const s = text(o);
    return .{ .kind = 0, .len = @intCast(s.len), .bits = @intFromPtr(s.ptr) };
}

/// The count of the elements of list `o` and of its inner lists.
fn elementCount(o: *Obj) usize {
    var n: usize = 0;
    for (obj.listRep(o).items.items) |e| n += 1 + if (isList(e)) elementCount(e) else 0;
    return n;
}

/// True for an object that crosses as itself (`vobj.crosses`).
fn crosses(o: *const Obj) bool {
    return if (native) vobj.crosses(o) else false;
}

/// True for a list object whose elements cross one by one.
fn isList(o: *const Obj) bool {
    return o.typePtr == &obj.list_type and !crosses(o);
}

fn listOf(o: *Obj) Arg {
    const items = obj.listRep(o).items.items;
    const start = list_area.items.len;
    list_area.items.len += items.len;
    const out = list_area.items[start..][0..items.len];
    for (items, out) |e, *a| a.* = if (isList(e)) listOf(e) else leafOf(e);
    return .{ .kind = 3, .len = @intCast(items.len), .bits = @intFromPtr(out.ptr) };
}

pub const ObjCmdProc = *const fn (?*anyopaque, *Interp, c_int, [*]const *Obj) callconv(.c) c_int;
pub const DeleteProc = *const fn (?*anyopaque) callconv(.c) void;
pub const NRPostProc = *const fn ([*]?*anyopaque, *Interp, c_int) callconv(.c) c_int;

pub const Command = struct {
    proc: ?ObjCmdProc,
    nre: ?ObjCmdProc,
    cd: ?*anyopaque,
    delete: ?DeleteProc,
    /// The argument of `delete`. Tcl_SetCommandInfo can make it differ
    /// from `cd`.
    delete_data: ?*anyopaque = null,
    interp: *Interp,
    name: []u8,
    live: bool = true,
};

pub threadlocal var commands: std.ArrayList(*Command) = .empty;

/// Sets the name of a command to the name of its command of ztcl, which
/// `rename` changes. The ztcl side sets it (`native.zig`); a C side in
/// another module, as in wasm, keeps the name of the creation.
pub var follow_rename: ?*const fn (ip: *Interp, c: *Command) void = null;

pub fn createCommand(ip: *Interp, name: [*:0]const u8, proc: ?ObjCmdProc, nre: ?ObjCmdProc, cd: ?*anyopaque, delete: ?DeleteProc) ?*Command {
    const c = gpa.create(Command) catch panicText("out of memory");
    const n = std.mem.span(name);
    c.* = .{ .proc = proc, .nre = nre, .cd = cd, .delete = delete, .delete_data = cd, .interp = ip, .name = gpa.dupeSentinel(u8, n, 0) catch panicText("out of memory") };
    const id: u32 = @intCast(commands.items.len);
    commands.append(gpa, c) catch panicText("out of memory");
    switch (host.cmd_create(ip.handle, id, n.ptr, n.len)) {
        0 => return c,
        // A deleted interp takes no command, as in Tcl.
        2 => {
            _ = commands.pop();
            gpa.free(@as([:0]u8, @ptrCast(c.name)));
            gpa.destroy(c);
            return null;
        },
        else => panicText("Tcl_CreateObjCommand: ztcl gave an error"),
    }
}

/// A C command with no name in ztcl: the target of a trace, which ztcl
/// calls by its id (`Op.var_trace`). Gives the id.
pub fn anonCommand(ip: *Interp, proc: ObjCmdProc, cd: ?*anyopaque) u32 {
    const c = gpa.create(Command) catch panicText("out of memory");
    c.* = .{ .proc = proc, .nre = null, .cd = cd, .delete = null, .delete_data = cd, .interp = ip, .name = gpa.dupeSentinel(u8, "", 0) catch panicText("out of memory") };
    const id: u32 = @intCast(commands.items.len);
    commands.append(gpa, c) catch panicText("out of memory");
    return id;
}

pub fn Tcl_CreateObjCommand(ip: *Interp, name: [*:0]const u8, proc: ObjCmdProc, cd: ?*anyopaque, delete: ?DeleteProc) callconv(.c) ?*Command {
    return createCommand(ip, name, proc, null, cd, delete);
}

pub fn Tcl_NRCreateCommand(ip: *Interp, name: [*:0]const u8, proc: ?ObjCmdProc, nre: ObjCmdProc, cd: ?*anyopaque, delete: ?DeleteProc) callconv(.c) ?*Command {
    return createCommand(ip, name, proc, nre, cd, delete);
}

/// True at the end of the process: `forget` runs no delete proc.
pub threadlocal var no_delete = false;

/// Runs the delete proc of a command once. No script can call the command
/// from then on, as the delete proc can free the client data.
pub fn forget(c: *Command) void {
    if (!c.live) return;
    if (no_delete) return;
    c.live = false;
    if (c.delete) |d| d(c.delete_data);
}

pub fn Tcl_DeleteCommand(ip: *Interp, name: [*:0]const u8) callconv(.c) c_int {
    const n = std.mem.span(name);
    const plain = if (std.mem.startsWith(u8, n, "::")) n[2..] else n;
    for (commands.items) |c| {
        if (c.live and c.interp == ip and std.mem.eql(u8, c.name, plain)) {
            _ = host.cmd_delete(ip.handle, n.ptr, n.len);
            forget(c);
            return 0;
        }
    }
    return if (host.cmd_delete(ip.handle, n.ptr, n.len) == 0) 0 else -1;
}

pub fn Tcl_DeleteCommandFromToken(ip: *Interp, c: *Command) callconv(.c) c_int {
    if (!c.live) return -1;
    _ = host.cmd_delete(ip.handle, c.name.ptr, c.name.len);
    forget(c);
    return 0;
}

// The non-recursive engine. A frame has the script of `Tcl_NREvalObj`
// and the callbacks of `Tcl_NRAddCallback`. After the function of a
// command returns, the script runs, and then the callbacks, last in
// first, each with the code of the step before it.

pub const Callback = struct { proc: NRPostProc, data: [4]?*anyopaque };

pub const NRFrame = struct {
    eval: ?*Obj = null,
    eval_flags: c_int = 0,
    callbacks: std.ArrayList(Callback) = .empty,
    /// The objects of `Tcl_GetVar2Ex` and `Tcl_ObjSetVar2`. In Tcl the
    /// variable owns them. Here the frame owns them until the command
    /// returns.
    owned: std.ArrayList(*Obj) = .empty,
};

pub threadlocal var frames: std.ArrayList(NRFrame) = .empty;

pub fn top() ?*NRFrame {
    if (frames.items.len == 0) return null;
    return &frames.items[frames.items.len - 1];
}

/// Keeps `o` alive until the current command returns.
pub fn own(o: *Obj) *Obj {
    incr(o);
    if (top()) |f| f.owned.append(gpa, o) catch panicText("out of memory") else {
        // Outside a command, for example in the init function, the object
        // stays.
    }
    return o;
}

pub fn runNR(ip: *Interp, first: c_int) c_int {
    var code = first;
    while (true) {
        const f = top().?;
        if (f.eval) |o| {
            f.eval = null;
            code = Tcl_EvalObjEx(ip, o, f.eval_flags);
            decr(o);
            continue;
        }
        const cb = f.callbacks.pop() orelse break;
        var d = cb.data;
        code = cb.proc(&d, ip, code);
    }
    return code;
}

pub fn pushFrame() void {
    frames.append(gpa, .{}) catch panicText("out of memory");
}

pub fn popFrame() void {
    var f = frames.pop().?;
    for (f.owned.items) |o| decr(o);
    f.owned.deinit(gpa);
    f.callbacks.deinit(gpa);
}

pub fn Tcl_NREvalObj(_: *Interp, o: *Obj, flags: c_int) callconv(.c) c_int {
    const f = top() orelse panicText("Tcl_NREvalObj: no command runs");
    incr(o);
    if (f.eval) |old| decr(old);
    f.eval = o;
    f.eval_flags = flags;
    return OK;
}

pub fn Tcl_NRAddCallback(_: *Interp, proc: NRPostProc, d0: ?*anyopaque, d1: ?*anyopaque, d2: ?*anyopaque, d3: ?*anyopaque) callconv(.c) void {
    const f = top() orelse panicText("Tcl_NRAddCallback: no command runs");
    f.callbacks.append(gpa, .{ .proc = proc, .data = .{ d0, d1, d2, d3 } }) catch panicText("out of memory");
}

pub fn Tcl_NRCallObjProc(ip: *Interp, proc: ObjCmdProc, cd: ?*anyopaque, objc: abi.Size, objv: [*]const *Obj) callconv(.c) c_int {
    pushFrame();
    defer popFrame();
    return runNR(ip, proc(cd, ip, @intCast(objc), objv));
}

// The objects of short text arguments are kept in a table by their
// text. The table holds one reference, so a command sees a shared
// object, as in Tcl, where the object of a literal word lives in the
// compiled script. The next call with the same text gets the same object
// and its internal form, for example the index of
// `Tcl_GetIndexFromObjStruct`.

const arg_cache_bits = 8;
const arg_cache_max = 128;
pub threadlocal var arg_cache: [1 << arg_cache_bits]?*Obj = @splat(null);

pub fn argObj(a: Arg) *Obj {
    if (a.kind != 0 or a.len > arg_cache_max) return objOf(a);
    const p: [*]const u8 = @ptrFromInt(@as(usize, @intCast(a.bits)));
    const s = p[0..a.len];
    const h = std.hash.Wyhash.hash(0, s);
    const slot = &arg_cache[@intCast(h >> (64 - arg_cache_bits))];
    if (slot.*) |o| {
        // A command can change the text of the object only when it has
        // the sole reference, so the text is checked.
        if (o.bytes != null and o.length == a.len and std.mem.eql(u8, o.bytes.?[0..a.len], s)) return o;
        decr(o);
    }
    const o = objOf(a);
    incr(o);
    slot.* = o;
    return o;
}

/// Runs command `id` with the `argc` arguments of `ztcl_cext_args`.
/// Gives the code of Tcl, and the result in `reply`.
pub fn ztcl_cext_dispatch(id: u32, argc: usize) callconv(.c) i32 {
    // The procs of a channel of the package (`chanops.zig`).
    if (id >= chanops.base) return chanops.run(id - chanops.base, args_area.items.ptr[0..argc]);
    const c = commands.items[id];
    const ip = c.interp;
    var small: [16]*Obj = undefined;
    const objv = if (argc <= small.len) small[0..argc] else gpa.alloc(*Obj, argc) catch panicText("out of memory");
    defer if (argc > small.len) gpa.free(objv);
    // The text of each argument is in `xbuf`, so the objects copy it
    // before a nested call uses the buffer again.
    for (args_area.items.ptr[0..argc], objv) |a, *o| {
        o.* = argObj(a);
        incr(o.*);
    }
    defer for (objv) |o| decr(o);
    Tcl_ResetResult(ip);
    @import("chan.zig").last = ip;
    pushFrame();
    const code = if (c.nre) |nre| runNR(ip, nre(c.cd, ip, @intCast(argc), objv.ptr)) else c.proc.?(c.cd, ip, @intCast(argc), objv.ptr);
    popFrame();
    // Tcl runs the marked async handlers after a command; the handlers
    // can change the result and the code.
    const code2 = if (async_invoke) |f| f(ip, code) else code;
    if (code2 == 1 or code2 == 2) @import("errors.zig").giveError(ip, code2);
    reply = argOf(result(ip));
    return code2;
}

/// `Tcl_AsyncInvoke` of `threads.zig`, set by the first
/// `Tcl_AsyncCreate`, so a build with no async handler does not call it.
pub var async_invoke: ?*const fn (?*anyopaque, c_int) callconv(.c) c_int = null;

/// Sets the `tcl_precision` of the text of doubles. ztcl gives its value
/// before a command of the package when it changes.
pub fn ztcl_cext_precision(p: u32) callconv(.c) void {
    value.precision = @intCast(@min(p, 17));
}

/// Makes the interp of the package for interp `handle` of ztcl.
pub fn ztcl_cext_interp(handle: u32) callconv(.c) *Interp {
    for (interps.items) |ip| {
        if (ip.handle == handle) return ip;
    }
    // The channels of the package get channels of ztcl (#2445).
    @import("whooks.zig").install();
    const ip = gpa.create(Interp) catch panicText("out of memory");
    ip.* = .{ .handle = handle };
    interps.append(gpa, ip) catch panicText("out of memory");
    @import("chan.zig").last = ip;
    return ip;
}

/// The interps of `ztcl_cext_interp`, one for each handle.
pub threadlocal var interps: std.ArrayList(*Interp) = .empty;

/// The interp of the package for interp `handle` of ztcl, or null for 0.
pub fn interpFor(handle: u32) ?*Interp {
    if (handle == 0) return null;
    if (host.interp_ptr) |f| return f(handle);
    return ztcl_cext_interp(handle);
}

/// Frees the interp of the package for the interp `ip.handle` of ztcl.
/// It runs the delete procs of the assoc data. The interp of ztcl calls
/// it before it goes.
pub fn ztcl_cext_interp_free(ip: *Interp) callconv(.c) void {
    @import("interps.zig").dropInterp(ip);
    for (interps.items, 0..) |x, i| {
        if (x == ip) {
            _ = interps.swapRemove(i);
            break;
        }
    }
    @import("hash.zig").dropAssoc(ip);
    @import("chan.zig").dropInterp(ip);
    dropPkgs(ip);
    if (ip.result) |r| decr(r);
    if (ip.err_code) |o| decr(o);
    if (ip.err_info) |o| decr(o);
    gpa.destroy(ip);
}

/// Puts the result of `ip` in `reply`, after the init function.
pub fn ztcl_cext_result(ip: *Interp) callconv(.c) *Arg {
    // A package can write the string of the `result` field, as with
    // USE_INTERP_RESULT. That string comes first, as on the native path.
    const legacy = std.mem.span(ip.result_dont_use);
    if (legacy.len != 0) {
        reply = .{ .kind = 0, .len = @intCast(legacy.len), .bits = @intFromPtr(legacy.ptr) };
        ip.result_dont_use = "";
        return &reply;
    }
    reply = argOf(result(ip));
    return &reply;
}

/// The result object of a reply from ztcl.
pub fn takeReply(ip: *Interp) void {
    Tcl_SetObjResult(ip, objOf(reply));
}

/// Runs operation `o` of ztcl with the arguments `words` through
/// `host.call`. Gives the code, with the value or the message in `reply`.
pub fn call(ip: *Interp, o: Op, words: []const *Obj) c_int {
    const l = obj.Tcl_NewListObj(@intCast(words.len), words.ptr);
    incr(l);
    defer decr(l);
    // A new list of C crosses as kind 3: its elements are the arguments.
    const a = argOf(l);
    const args: [*]const Arg = @ptrFromInt(@as(usize, @intCast(a.bits)));
    return host.call(ip.handle, @backingInt(o), args, a.len);
}

/// `call` with text arguments.
pub fn callText(ip: *Interp, o: Op, words: []const []const u8) c_int {
    return callHandle(ip.handle, o, words);
}

/// `callText` for the interp of ztcl `handle`.
pub fn callHandle(handle: u32, o: Op, words: []const []const u8) c_int {
    var objs: [10]*Obj = undefined;
    for (words, objs[0..words.len]) |w, *x| x.* = Tcl_NewStringObj(w.ptr, @intCast(w.len));
    const l = obj.Tcl_NewListObj(@intCast(words.len), &objs);
    incr(l);
    defer decr(l);
    const a = argOf(l);
    const args: [*]const Arg = @ptrFromInt(@as(usize, @intCast(a.bits)));
    return host.call(handle, @backingInt(o), args, a.len);
}

/// The flags of an eval, with the flag of `Tcl_AllowExceptions`, which
/// the eval takes.
fn evalFlags(ip: *Interp, flags: c_int) c_int {
    if (!ip.allow_exceptions) return flags;
    ip.allow_exceptions = false;
    return flags | 0x4000_0000;
}

pub fn Tcl_EvalObjEx(ip: *Interp, o: *Obj, flags: c_int) callconv(.c) c_int {
    incr(o);
    defer decr(o);
    const s = text(o);
    const code = host.eval(ip.handle, s.ptr, s.len, evalFlags(ip, flags));
    takeReply(ip);
    if (code == 1) @import("errors.zig").takeError(ip);
    return asyncAfter(ip, code);
}

/// Runs the marked async handlers after an eval of C, as Tcl does after
/// each command. A handler can change the code and the result.
fn asyncAfter(ip: *Interp, code: c_int) c_int {
    const f = async_invoke orelse return code;
    return f(ip, code);
}

pub fn evalText(ip: *Interp, s: []const u8, flags: c_int) c_int {
    const code = host.eval(ip.handle, s.ptr, s.len, evalFlags(ip, flags));
    takeReply(ip);
    if (code == 1) @import("errors.zig").takeError(ip);
    return asyncAfter(ip, code);
}

pub const TCL_EVAL_GLOBAL: c_int = 0x20000;

pub fn Tcl_Eval(ip: *Interp, script: [*:0]const u8) callconv(.c) c_int {
    return evalText(ip, std.mem.span(script), 0);
}

pub fn Tcl_EvalEx(ip: *Interp, script: [*]const u8, len: abi.Size, flags: c_int) callconv(.c) c_int {
    return evalText(ip, if (len < 0) std.mem.span(@as([*:0]const u8, @ptrCast(script))) else script[0..@intCast(len)], flags);
}

pub fn Tcl_GlobalEval(ip: *Interp, script: [*:0]const u8) callconv(.c) c_int {
    return evalText(ip, std.mem.span(script), TCL_EVAL_GLOBAL);
}

pub const Tcl_VarEval = if (obj.va.own) obj.va.Stub(1, "ztcl_va_VarEval").f else varEval;

fn varEval(ip: *Interp, ...) callconv(.c) c_int {
    var ap = @cVaStart();
    defer @cVaEnd(&ap);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    while (true) {
        const p = @cVaArg(&ap, ?[*:0]const u8) orelse break;
        out.appendSlice(gpa, std.mem.span(p)) catch panicText("out of memory");
    }
    return evalText(ip, out.items, 0);
}

pub const TCL_LEAVE_ERR_MSG: c_int = 0x200;
pub const TCL_APPEND_VALUE: c_int = 4;
pub const TCL_LIST_ELEMENT: c_int = 8;

/// The name `name1(name2)`, or `name1`.
pub fn varName(buf: *std.ArrayList(u8), n1: []const u8, n2: ?[]const u8) []const u8 {
    const b = n2 orelse return n1;
    buf.appendSlice(gpa, n1) catch panicText("out of memory");
    buf.append(gpa, '(') catch panicText("out of memory");
    buf.appendSlice(gpa, b) catch panicText("out of memory");
    buf.append(gpa, ')') catch panicText("out of memory");
    return buf.items;
}

/// True, with the message of Tcl when `flags` asks for it, when `n1` names
/// an element and `n2` is given too: the element is no array.
fn elementWithIndex(ip: *Interp, n: []const u8, n1: []const u8, n2: ?[]const u8, op: []const u8, flags: c_int) bool {
    if (n2 == null or n1.len == 0 or n1[n1.len - 1] != ')' or std.mem.indexOfScalar(u8, n1, '(') == null) return false;
    if (flags & TCL_LEAVE_ERR_MSG != 0) {
        var msg: std.ArrayList(u8) = .empty;
        defer msg.deinit(gpa);
        msg.print(gpa, "can't {s} \"{s}\": variable isn't array", .{ op, n }) catch panicText("out of memory");
        obj.setResultText(ip, msg.items);
    }
    return true;
}

pub fn getVar(ip: *Interp, n1: []const u8, n2: ?[]const u8, flags: c_int) ?*Obj {
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(gpa);
    const n = varName(&buf, n1, n2);
    if (elementWithIndex(ip, n, n1, n2, "read", flags)) return null;
    if (callText(ip, .var_get, &.{n}) != 0) {
        if (flags & TCL_LEAVE_ERR_MSG != 0) {
            takeReply(ip);
            @import("errors.zig").takeError(ip);
        }
        return null;
    }
    return own(objOf(reply));
}

pub fn Tcl_GetVar2Ex(ip: *Interp, n1: [*:0]const u8, n2: ?[*:0]const u8, flags: c_int) callconv(.c) ?*Obj {
    return getVar(ip, std.mem.span(n1), if (n2) |p| std.mem.span(p) else null, flags);
}

pub fn Tcl_ObjGetVar2(ip: *Interp, n1: *Obj, n2: ?*Obj, flags: c_int) callconv(.c) ?*Obj {
    return getVar(ip, text(n1), if (n2) |p| text(p) else null, flags);
}

pub fn Tcl_GetVar2(ip: *Interp, n1: [*:0]const u8, n2: ?[*:0]const u8, flags: c_int) callconv(.c) ?[*:0]u8 {
    const o = Tcl_GetVar2Ex(ip, n1, n2, flags) orelse return null;
    return Tcl_GetString(o);
}

pub fn Tcl_GetVar(ip: *Interp, n: [*:0]const u8, flags: c_int) callconv(.c) ?[*:0]u8 {
    return Tcl_GetVar2(ip, n, null, flags);
}

pub fn setVar(ip: *Interp, n1: []const u8, n2: ?[]const u8, v_in: *Obj, flags: c_int) ?*Obj {
    _ = own(v_in);
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(gpa);
    const n = varName(&buf, n1, n2);
    if (elementWithIndex(ip, n, n1, n2, "set", flags)) return null;
    // TCL_APPEND_VALUE appends to the old value, and TCL_LIST_ELEMENT
    // adds the value as a list element, with a space after an old value.
    var v = v_in;
    if (flags & (TCL_APPEND_VALUE | TCL_LIST_ELEMENT) != 0) {
        const old: []const u8 = if (flags & TCL_APPEND_VALUE != 0) (if (getVar(ip, n1, n2, 0)) |o| text(o) else "") else "";
        v = own(Tcl_NewStringObj(old.ptr, @intCast(old.len)));
        const add = if (flags & TCL_LIST_ELEMENT != 0) blk: {
            if (old.len > 0) obj.Tcl_AppendToObj(v, " ", 1);
            break :blk text(own(obj.Tcl_NewListObj(1, &[_]*Obj{v_in})));
        } else text(v_in);
        obj.Tcl_AppendToObj(v, add.ptr, @intCast(add.len));
    }
    if (call(ip, .var_set, &.{ Tcl_NewStringObj(n.ptr, @intCast(n.len)), v }) != 0) {
        if (flags & TCL_LEAVE_ERR_MSG != 0) {
            takeReply(ip);
            @import("errors.zig").takeError(ip);
        }
        return null;
    }
    return v;
}

pub fn Tcl_ObjSetVar2(ip: *Interp, n1: *Obj, n2: ?*Obj, v: *Obj, flags: c_int) callconv(.c) ?*Obj {
    return setVar(ip, text(n1), if (n2) |p| text(p) else null, v, flags);
}

pub fn Tcl_SetVar2Ex(ip: *Interp, n1: [*:0]const u8, n2: ?[*:0]const u8, v: *Obj, flags: c_int) callconv(.c) ?*Obj {
    return setVar(ip, std.mem.span(n1), if (n2) |p| std.mem.span(p) else null, v, flags);
}

pub fn Tcl_SetVar2(ip: *Interp, n1: [*:0]const u8, n2: ?[*:0]const u8, s: [*:0]const u8, flags: c_int) callconv(.c) ?[*:0]u8 {
    const o = Tcl_SetVar2Ex(ip, n1, n2, Tcl_NewStringObj(s, -1), flags) orelse return null;
    return Tcl_GetString(o);
}

pub fn Tcl_SetVar(ip: *Interp, n: [*:0]const u8, s: [*:0]const u8, flags: c_int) callconv(.c) ?[*:0]u8 {
    return Tcl_SetVar2(ip, n, null, s, flags);
}

// ---- Packages ----
//
// The package `Tcl` is ztcl itself at version 8.6.16. Its client data is
// the public stubs table of the path (`Interp.stub_table`), so
// `Tcl_InitStubs` of a package gets the table from `Tcl_PkgRequireEx`.
// Each other package goes to the `package` command of the interp, when
// it has one. The client data of `Tcl_PkgProvideEx` is in the list
// `Interp.pkgs`.

const tcl_version: [:0]const u8 = @import("api.zig").patch_level;
const tcl_parts = blk: {
    var out: [3]u32 = undefined;
    var it = std.mem.splitScalar(u8, tcl_version, '.');
    for (&out) |*p| p.* = std.fmt.parseInt(u32, it.next().?, 10) catch unreachable;
    break :blk out;
};

/// The parts of a version such as "8.6.16". Null when the text is not a
/// version.
fn versionParts(t: []const u8, out: *[8]u32) ?[]u32 {
    var n: usize = 0;
    var it = std.mem.splitScalar(u8, t, '.');
    while (it.next()) |p| {
        if (n == out.len or p.len == 0) return null;
        out[n] = std.fmt.parseInt(u32, p, 10) catch return null;
        n += 1;
    }
    return out[0..n];
}

fn versionOrder(a: []const u32, b: []const u32) std.math.Order {
    for (0..@max(a.len, b.len)) |i| {
        const x = if (i < a.len) a[i] else 0;
        const y = if (i < b.len) b[i] else 0;
        if (x != y) return std.math.order(x, y);
    }
    return .eq;
}

/// True when the Tcl of the level (8.6.16, 9.0.4, or 9.1.0) satisfies `want`: the same major version and no
/// lower, or the same version with `exact`.
pub fn tclOk(want: []const u8, exact: bool) bool {
    var buf: [8]u32 = undefined;
    // A range of package.n: `min-` is min or higher, and `min-max` is
    // min or higher and below max.
    if (std.mem.indexOfScalar(u8, want, '-')) |dash| {
        const lo = versionParts(want[0..dash], &buf) orelse return false;
        if (versionOrder(&tcl_parts, lo) == .lt) return false;
        if (dash + 1 == want.len) return true;
        var hb: [8]u32 = undefined;
        const hi = versionParts(want[dash + 1 ..], &hb) orelse return false;
        return versionOrder(&tcl_parts, hi) == .lt;
    }
    const w = versionParts(want, &buf) orelse return false;
    if (exact) return versionOrder(&tcl_parts, w) == .eq;
    return w[0] == tcl_parts[0] and versionOrder(&tcl_parts, w) != .lt;
}

/// The client data of a package of `Tcl_PkgProvideEx`.
pub const PkgData = struct {
    next: ?*PkgData,
    name: []u8,
    data: ?*anyopaque,
};

fn pkgData(ip: *Interp, name: []const u8) ?*PkgData {
    var p: ?*PkgData = @ptrCast(@alignCast(ip.pkgs));
    while (p) |d| : (p = d.next) {
        if (std.mem.eql(u8, d.name, name)) return d;
    }
    return null;
}

/// Frees the list `Interp.pkgs`.
pub fn dropPkgs(ip: *Interp) void {
    while (ip.pkgs) |p| {
        const d: *PkgData = @ptrCast(@alignCast(p));
        ip.pkgs = d.next;
        gpa.free(d.name);
        gpa.destroy(d);
    }
}

fn spanOr(p: ?[*:0]const u8) []const u8 {
    return if (p) |q| std.mem.span(q) else "";
}

pub fn Tcl_PkgProvideEx(ip: *Interp, name: [*:0]const u8, version: [*:0]const u8, data: ?*anyopaque) callconv(.c) c_int {
    const n = std.mem.span(name);
    const v = std.mem.span(version);
    if (builtinPkg(n) != null) return if (std.mem.eql(u8, v, tcl_version)) OK else ERROR;
    if (host.pkg_provide(ip.handle, n.ptr, n.len, v.ptr, v.len) != 0) {
        takeReply(ip);
        return ERROR;
    }
    if (pkgData(ip, n)) |d| {
        d.data = data;
        return OK;
    }
    const d = gpa.create(PkgData) catch panicText("out of memory");
    d.* = .{ .next = @ptrCast(@alignCast(ip.pkgs)), .name = gpa.dupe(u8, n) catch panicText("out of memory"), .data = data };
    ip.pkgs = d;
    return OK;
}

pub fn Tcl_PkgProvide(ip: *Interp, name: [*:0]const u8, version: [*:0]const u8) callconv(.c) c_int {
    return Tcl_PkgProvideEx(ip, name, version, null);
}

/// The packages of the C API: `Tcl` with the stubs table, and at 9 also
/// `tcl` (the name that the stub library of Tcl 9 asks for) and
/// `tcl::tommath` with the table of the bignum functions (ztcl#1363).
fn builtinPkg(name: []const u8) ?enum { tcl, tommath } {
    if (std.mem.eql(u8, name, "Tcl")) return .tcl;
    if (@import("abi.zig").version == .@"8.6") return null;
    if (std.mem.eql(u8, name, "tcl")) return .tcl;
    if (std.mem.eql(u8, name, "tcl::tommath")) return .tommath;
    return null;
}

/// `package require` or `package present` of `name`. The text of the
/// version stays valid until the command of the package returns.
fn require(ip: *Interp, name: []const u8, version: []const u8, exact: bool, data: ?*?*anyopaque, present: bool) ?[*:0]const u8 {
    if (builtinPkg(name)) |which| {
        if (version.len != 0 and !tclOk(version, exact)) {
            var b: std.ArrayList(u8) = .empty;
            defer b.deinit(gpa);
            b.print(gpa, "version conflict for package \"{s}\": have {s}, need {s}{s}", .{ name, tcl_version, if (exact) "exactly " else "", version }) catch panicText("out of memory");
            setResultText(ip, b.items);
            return null;
        }
        if (data) |d| d.* = switch (which) {
            .tcl => @constCast(ip.stub_table),
            .tommath => @ptrCast(@constCast(&@import("tommath.zig").table)),
        };
        return tcl_version;
    }
    // The script gives the error of Tcl when the interp has no command
    // `package`.
    var s: std.ArrayList(u8) = .empty;
    defer s.deinit(gpa);
    s.appendSlice(gpa, "if {[llength [info commands ::package]]} {::package ") catch panicText("out of memory");
    s.appendSlice(gpa, if (present) "present" else "require") catch panicText("out of memory");
    if (exact) s.appendSlice(gpa, " -exact") catch panicText("out of memory");
    s.append(gpa, ' ') catch panicText("out of memory");
    value.appendElement(gpa, &s, name, false) catch panicText("out of memory");
    if (version.len != 0) {
        s.append(gpa, ' ') catch panicText("out of memory");
        value.appendElement(gpa, &s, version, false) catch panicText("out of memory");
    }
    s.appendSlice(gpa, "} else {::error ") catch panicText("out of memory");
    var msg: std.ArrayList(u8) = .empty;
    defer msg.deinit(gpa);
    msg.print(gpa, "can't find package {s}", .{name}) catch panicText("out of memory");
    value.appendElement(gpa, &s, msg.items, false) catch panicText("out of memory");
    s.appendSlice(gpa, " {} {TCL PACKAGE UNFOUND}}") catch panicText("out of memory");
    if (evalText(ip, s.items, TCL_EVAL_GLOBAL) != OK) return null;
    const o = own(result(ip));
    if (data) |d| d.* = if (pkgData(ip, name)) |p| p.data else null;
    return Tcl_GetString(o);
}

pub fn Tcl_PkgRequireEx(ip: *Interp, name: [*:0]const u8, version: ?[*:0]const u8, exact: c_int, data: ?*?*anyopaque) callconv(.c) ?[*:0]const u8 {
    return require(ip, std.mem.span(name), spanOr(version), exact != 0, data, false);
}

pub fn Tcl_PkgRequire(ip: *Interp, name: [*:0]const u8, version: ?[*:0]const u8, exact: c_int) callconv(.c) ?[*:0]const u8 {
    return require(ip, std.mem.span(name), spanOr(version), exact != 0, null, false);
}

pub fn Tcl_PkgPresentEx(ip: *Interp, name: [*:0]const u8, version: ?[*:0]const u8, exact: c_int, data: ?*?*anyopaque) callconv(.c) ?[*:0]const u8 {
    return require(ip, std.mem.span(name), spanOr(version), exact != 0, data, true);
}

pub fn Tcl_PkgPresent(ip: *Interp, name: [*:0]const u8, version: ?[*:0]const u8, exact: c_int) callconv(.c) ?[*:0]const u8 {
    return require(ip, std.mem.span(name), spanOr(version), exact != 0, null, true);
}

test "cext: the version rule of Tcl_PkgRequireEx" {
    switch (@import("api.zig").level) {
        .v8_6 => {
            try std.testing.expect(tclOk("8.6", false));
            try std.testing.expect(tclOk("8.4", false));
            try std.testing.expect(!tclOk("9.0", false));
            try std.testing.expect(!tclOk("8.6", true));
            try std.testing.expect(tclOk("8.6.16", true));
        },
        .v9_0 => {
            try std.testing.expect(tclOk("9.0", false));
            try std.testing.expect(!tclOk("8.6", false));
            try std.testing.expect(tclOk("8.6-", false));
            try std.testing.expect(!tclOk("9.1", false));
        },
        .v9_1 => {
            try std.testing.expect(tclOk("9.0", false));
            try std.testing.expect(tclOk("9.1", false));
            try std.testing.expect(!tclOk("8.6", false));
        },
    }
}

/// Runs `bgerror` with the result. An error of `bgerror` is dropped.
pub fn Tcl_BackgroundError(ip: *Interp) callconv(.c) void {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    out.appendSlice(gpa, "bgerror ") catch panicText("out of memory");
    value.appendElement(gpa, &out, text(result(ip)), false) catch panicText("out of memory");
    _ = host.eval(ip.handle, out.items.ptr, out.items.len, TCL_EVAL_GLOBAL);
    Tcl_ResetResult(ip);
}

// ---- More scripts ----

pub fn Tcl_EvalObj(ip: *Interp, o: *Obj) callconv(.c) c_int {
    return Tcl_EvalObjEx(ip, o, 0);
}

pub fn Tcl_GlobalEvalObj(ip: *Interp, o: *Obj) callconv(.c) c_int {
    return Tcl_EvalObjEx(ip, o, TCL_EVAL_GLOBAL);
}

/// The text of a command of the words `objv`, with the quoting of the
/// `list` command, so each word is one word with no substitution.
fn wordsText(out: *std.ArrayList(u8), objv: []const *Obj) void {
    for (objv, 0..) |o, i| {
        if (i > 0) out.append(gpa, ' ') catch panicText("out of memory");
        value.appendElement(gpa, out, text(o), i == 0) catch panicText("out of memory");
    }
}

/// True when a word of `objv` is an int, a double, or a list, whose
/// value the text of the word loses.
fn hasKinds(objv: []const *Obj) bool {
    for (objv) |o| if (obj.isInt(o) or o.typePtr == &obj.double_type or o.typePtr == &obj.list_type or leafOf(o).kind == 4) return true;
    return false;
}

/// The words `objv` as an `Arg` of kind 3, with the elements of each
/// list, in the area of `argOf`.
fn wordsArg(objv: []const *Obj) Arg {
    var n: usize = objv.len;
    for (objv) |o| if (isList(o)) {
        n += elementCount(o);
    };
    list_area.clearRetainingCapacity();
    list_area.ensureTotalCapacity(gpa, @max(n, 1)) catch panicText("out of memory");
    list_area.items.len = objv.len;
    const out = list_area.items[0..objv.len];
    for (objv, out) |o, *a| a.* = if (isList(o)) listOf(o) else leafOf(o);
    return .{ .kind = 3, .len = @intCast(objv.len), .bits = @intFromPtr(out.ptr) };
}

/// Runs the words `objv` as one command. A word that is an int, a
/// double, or a list reaches the command with that value, as in Tcl
/// (ztcl#1974); `_tkinter` makes each call this way.
pub fn Tcl_EvalObjv(ip: *Interp, objc: abi.Size, objv: [*]const *Obj, flags: c_int) callconv(.c) c_int {
    const words = objv[0..@intCast(objc)];
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    wordsText(&out, words);
    const run = host.eval_words orelse return evalText(ip, out.items, flags);
    if (!hasKinds(words)) return evalText(ip, out.items, flags);
    const a = wordsArg(words);
    const code = run(ip.handle, out.items.ptr, out.items.len, &a, flags);
    takeReply(ip);
    if (code == 1) @import("errors.zig").takeError(ip);
    return code;
}

pub fn Tcl_NREvalObjv(ip: *Interp, objc: abi.Size, objv: [*]const *Obj, flags: c_int) callconv(.c) c_int {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    wordsText(&out, objv[0..@intCast(objc)]);
    return Tcl_NREvalObj(ip, Tcl_NewStringObj(out.items.ptr, @intCast(out.items.len)), flags);
}

pub fn Tcl_VarEvalVA(ip: *Interp, va: obj.VaArg) callconv(.c) c_int {
    var arg = va;
    const ap = obj.vaList(&arg);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    while (true) {
        const p = obj.va.arg(ap, ?[*:0]const u8) orelse break;
        out.appendSlice(gpa, std.mem.span(p)) catch panicText("out of memory");
    }
    return evalText(ip, out.items, 0);
}

/// Runs `cmd` and `word` as a command of two words.
fn evalWith(ip: *Interp, cmd: []const u8, word: []const u8, flags: c_int) c_int {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    out.appendSlice(gpa, cmd) catch panicText("out of memory");
    out.append(gpa, ' ') catch panicText("out of memory");
    value.appendElement(gpa, &out, word, false) catch panicText("out of memory");
    return evalText(ip, out.items, flags);
}

pub fn Tcl_EvalFile(ip: *Interp, name: [*:0]const u8) callconv(.c) c_int {
    return evalWith(ip, "source", std.mem.span(name), 0);
}

/// `TCL_NO_EVAL` of `tcl.h`. ztcl keeps no history, so the record part
/// of these two slots has no effect.
const TCL_NO_EVAL: c_int = 0x10000;

pub fn Tcl_RecordAndEval(ip: *Interp, cmd: [*:0]const u8, flags: c_int) callconv(.c) c_int {
    if (flags & TCL_NO_EVAL != 0) return OK;
    return evalText(ip, std.mem.span(cmd), TCL_EVAL_GLOBAL);
}

pub fn Tcl_RecordAndEvalObj(ip: *Interp, o: *Obj, flags: c_int) callconv(.c) c_int {
    if (flags & TCL_NO_EVAL != 0) return OK;
    return Tcl_EvalObjEx(ip, o, TCL_EVAL_GLOBAL);
}

// The expression slots run the `expr` command of ztcl.

fn expr(ip: *Interp, s: []const u8) c_int {
    return evalWith(ip, "expr", s, 0);
}

/// The object of the value of an expression, with one reference.
pub fn Tcl_ExprObj(ip: *Interp, o: *Obj, out: **Obj) callconv(.c) c_int {
    incr(o);
    defer decr(o);
    if (expr(ip, text(o)) != OK) return ERROR;
    const r = result(ip);
    incr(r);
    out.* = r;
    Tcl_ResetResult(ip);
    return OK;
}

fn exprTo(ip: *Interp, s: []const u8, comptime f: anytype, out: anytype) c_int {
    if (expr(ip, s) != OK) return ERROR;
    const r = result(ip);
    incr(r);
    defer decr(r);
    Tcl_ResetResult(ip);
    return f(ip, r, out);
}

/// The number of an expression for the long and double forms. A value
/// that is not a number gets the message of Tcl.
fn exprNumber(ip: *Interp, s: []const u8, comptime f: anytype, out: anytype) c_int {
    if (expr(ip, s) != OK) return ERROR;
    const r = result(ip);
    incr(r);
    defer decr(r);
    Tcl_ResetResult(ip);
    if (f(null, r, out) == OK) return OK;
    var w: std.ArrayList(u8) = .empty;
    defer w.deinit(gpa);
    w.print(gpa, "expected number but got \"{s}\"", .{text(r)}) catch panicText("out of memory");
    setResultText(ip, w.items);
    return ERROR;
}

pub fn Tcl_ExprLongObj(ip: *Interp, o: *Obj, out: *c_long) callconv(.c) c_int {
    return exprNumber(ip, text(o), Tcl_GetLongFromObj, out);
}

pub fn Tcl_ExprDoubleObj(ip: *Interp, o: *Obj, out: *f64) callconv(.c) c_int {
    return exprNumber(ip, text(o), Tcl_GetDoubleFromObj, out);
}

pub fn Tcl_ExprBooleanObj(ip: *Interp, o: *Obj, out: *c_int) callconv(.c) c_int {
    return exprTo(ip, text(o), Tcl_GetBooleanFromObj, out);
}

pub fn Tcl_ExprLong(ip: *Interp, s: [*:0]const u8, out: *c_long) callconv(.c) c_int {
    // An empty expression is 0, as in Tcl.
    if (s[0] == 0) {
        out.* = 0;
        Tcl_ResetResult(ip);
        return OK;
    }
    return exprNumber(ip, std.mem.span(s), Tcl_GetLongFromObj, out);
}

pub fn Tcl_ExprDouble(ip: *Interp, s: [*:0]const u8, out: *f64) callconv(.c) c_int {
    if (s[0] == 0) {
        out.* = 0;
        Tcl_ResetResult(ip);
        return OK;
    }
    return exprNumber(ip, std.mem.span(s), Tcl_GetDoubleFromObj, out);
}

pub fn Tcl_ExprBoolean(ip: *Interp, s: [*:0]const u8, out: *c_int) callconv(.c) c_int {
    return exprTo(ip, std.mem.span(s), Tcl_GetBooleanFromObj, out);
}

/// The value of the expression is the result.
pub fn Tcl_ExprString(ip: *Interp, s: [*:0]const u8) callconv(.c) c_int {
    if (s[0] == 0) {
        setResultText(ip, "0");
        return OK;
    }
    return expr(ip, std.mem.span(s));
}

/// The non-recursive form runs the expression at once. `out` gets the
/// value.
pub fn Tcl_NRExprObj(ip: *Interp, o: *Obj, out: *Obj) callconv(.c) c_int {
    incr(o);
    defer decr(o);
    if (expr(ip, text(o)) != OK) return ERROR;
    setText(out, text(result(ip)));
    freeIntRep(out);
    Tcl_ResetResult(ip);
    return OK;
}

/// The flags of `subst` in `tcl.h`.
const TCL_SUBST_COMMANDS: c_int = 1;
const TCL_SUBST_VARIABLES: c_int = 2;
const TCL_SUBST_BACKSLASHES: c_int = 4;

fn substCmd(flags: c_int) []const u8 {
    const i: usize = @intCast(flags & 7);
    return switch (i) {
        7 => "subst",
        6 => "subst -nocommands",
        5 => "subst -novariables",
        4 => "subst -nocommands -novariables",
        3 => "subst -nobackslashes",
        2 => "subst -nobackslashes -nocommands",
        1 => "subst -nobackslashes -novariables",
        else => "subst -nobackslashes -nocommands -novariables",
    };
}

/// A new object with no reference, or null with the error in the
/// result.
pub fn Tcl_SubstObj(ip: *Interp, o: *Obj, flags: c_int) callconv(.c) ?*Obj {
    incr(o);
    defer decr(o);
    if (evalWith(ip, substCmd(flags), text(o), 0) != OK) return null;
    const r = result(ip);
    incr(r);
    Tcl_ResetResult(ip);
    r.refCount -= 1;
    return r;
}

/// The non-recursive form runs `subst` at once, and the value is the
/// result.
pub fn Tcl_NRSubstObj(ip: *Interp, o: *Obj, flags: c_int) callconv(.c) c_int {
    incr(o);
    defer decr(o);
    return evalWith(ip, substCmd(flags), text(o), 0);
}

/// `TCL_CANCEL_UNWIND` of `tcl.h`.
const TCL_CANCEL_UNWIND: c_int = 0x100000;

/// Cancels the script of `ip`, from any thread. The text of `msg`
/// replaces the message "eval canceled".
pub fn Tcl_CancelEval(ip: ?*Interp, msg: ?*Obj, _: ?*anyopaque, flags: c_int) callconv(.c) c_int {
    const i = ip orelse return ERROR;
    const f = host.cancel orelse {
        setResultText(i, "Tcl_CancelEval: this path has no cancel");
        return ERROR;
    };
    const t: []const u8 = if (msg) |o| text(o) else "";
    return f(i.handle, @intFromBool(flags & TCL_CANCEL_UNWIND != 0), t.ptr, t.len);
}

/// ERROR when a cancel of `ip` is pending or an unwind runs, and the
/// pending cancel is taken. With TCL_CANCEL_UNWIND, only an unwind
/// counts. With TCL_LEAVE_ERR_MSG, the result is the message of the
/// cancel.
pub fn Tcl_Canceled(ip: *Interp, flags: c_int) callconv(.c) c_int {
    const f = host.canceled orelse return OK;
    const state = f(ip.handle, @intFromBool(flags & TCL_CANCEL_UNWIND != 0));
    if (state == 0) return OK;
    if (flags & TCL_LEAVE_ERR_MSG != 0) takeReply(ip);
    return ERROR;
}

/// Runs the command of token `c` with the words `objv`.
pub fn Tcl_NRCmdSwap(ip: *Interp, c: *Command, objc: abi.Size, objv: [*]const *Obj, _: c_int) callconv(.c) c_int {
    const proc = c.nre orelse c.proc orelse return ERROR;
    return Tcl_NRCallObjProc(ip, proc, c.cd, objc, objv);
}

/// The state of `Tcl_SaveInterpState`: the code, the result, and the
/// values of `::errorInfo` and `::errorCode`.
const InterpState = struct {
    code: c_int,
    result: *Obj,
    info: ?*Obj,
    code_var: ?*Obj,
};

fn readGlobal(ip: *Interp, name: []const u8) ?*Obj {
    if (callText(ip, .var_get, &.{name}) != 0) return null;
    const o = objOf(reply);
    incr(o);
    return o;
}

pub fn Tcl_SaveInterpState(ip: *Interp, code: c_int) callconv(.c) *InterpState {
    const st = gpa.create(InterpState) catch panicText("out of memory");
    const r = result(ip);
    incr(r);
    st.* = .{ .code = code, .result = r, .info = readGlobal(ip, "::errorInfo"), .code_var = readGlobal(ip, "::errorCode") };
    return st;
}

pub fn Tcl_DiscardInterpState(st: *InterpState) callconv(.c) void {
    decr(st.result);
    if (st.info) |o| decr(o);
    if (st.code_var) |o| decr(o);
    gpa.destroy(st);
}

pub fn Tcl_RestoreInterpState(ip: *Interp, st: *InterpState) callconv(.c) c_int {
    const code = st.code;
    inline for (.{ .{ "::errorInfo", "info" }, .{ "::errorCode", "code_var" } }) |p| {
        if (@field(st, p[1])) |o| {
            _ = call(ip, .var_set, &.{ Tcl_NewStringObj(p[0].ptr, @intCast(p[0].len)), o });
        }
    }
    Tcl_SetObjResult(ip, st.result);
    Tcl_DiscardInterpState(st);
    return code;
}

/// True when `s` has no open brace, quote, or bracket: the rule of
/// `info complete`.
pub fn Tcl_CommandComplete(s: [*:0]const u8) callconv(.c) c_int {
    return @intFromBool(complete(std.mem.span(s)));
}

pub fn complete(s: []const u8) bool {
    // A backslash and a newline at the end continue the command, as in
    // `info complete` (cmds.zig).
    if (s.len >= 2 and s[s.len - 1] == '\n') {
        var k = s.len - 1;
        var slashes: usize = 0;
        while (k > 0 and s[k - 1] == '\\') : (k -= 1) slashes += 1;
        if (slashes % 2 == 1) return false;
    }
    var i: usize = 0;
    return scanScript(s, &i, false) and i >= s.len;
}

/// Scans commands up to the end, or up to the "]" of a nested command.
/// False when the text ends in an open word.
fn scanScript(s: []const u8, i: *usize, nested: bool) bool {
    var start = true;
    while (i.* < s.len) {
        const c = s[i.*];
        switch (c) {
            ' ', '\t', '\r', '\x0b', '\x0c' => i.* += 1,
            '\n', ';' => {
                i.* += 1;
                start = true;
                continue;
            },
            ']' => {
                if (nested) return true;
                i.* += 1;
            },
            '#' => {
                if (!start) {
                    if (!scanWord(s, i)) return false;
                } else {
                    while (i.* < s.len and s[i.*] != '\n') {
                        if (s[i.*] == '\\') i.* += 1;
                        i.* += 1;
                    }
                }
            },
            '\\' => {
                if (i.* + 1 < s.len and s[i.* + 1] == '\n') {
                    i.* += 2;
                    continue;
                }
                if (!scanWord(s, i)) return false;
            },
            else => if (!scanWord(s, i)) return false,
        }
        start = false;
    }
    return !nested;
}

fn scanWord(s: []const u8, i: *usize) bool {
    if (s[i.*] == '{') {
        var depth: usize = 0;
        while (i.* < s.len) : (i.* += 1) {
            switch (s[i.*]) {
                '\\' => i.* += 1,
                '{' => depth += 1,
                '}' => {
                    depth -= 1;
                    if (depth == 0) {
                        i.* += 1;
                        return true;
                    }
                },
                else => {},
            }
        }
        return false;
    }
    const quoted = s[i.*] == '"';
    if (quoted) i.* += 1;
    while (i.* < s.len) {
        switch (s[i.*]) {
            '\\' => i.* += 2,
            '[' => {
                i.* += 1;
                if (!scanScript(s, i, true) or i.* >= s.len) return false;
                i.* += 1;
            },
            '"' => {
                i.* += 1;
                if (quoted) return true;
            },
            ' ', '\t', '\n', ';', '\r' => if (quoted) {
                i.* += 1;
            } else return true,
            ']' => if (quoted) {
                i.* += 1;
            } else return true,
            else => i.* += 1,
        }
    }
    return !quoted;
}

test "Tcl_CommandComplete follows info complete" {
    try std.testing.expect(complete("set a 1"));
    try std.testing.expect(complete(""));
    try std.testing.expect(!complete("set a {"));
    try std.testing.expect(!complete("set a \"b"));
    try std.testing.expect(!complete("set a [b"));
    try std.testing.expect(complete("set a [b {c]}]"));
    try std.testing.expect(complete("set a \\{"));
    try std.testing.expect(complete("# {\n"));
    try std.testing.expect(!complete("puts \"[x\""));
    // A backslash and a newline at the end: the next line goes on.
    try std.testing.expect(!complete("puts \\\n"));
    try std.testing.expect(!complete("# c \\\n"));
    try std.testing.expect(complete("puts \\\\\n"));
    try std.testing.expect(complete("puts \\"));
    try std.testing.expect(complete("set a \\\n  "));
}

comptime {
    if (obj.va.exports) {
        obj.va.exportBody(&Tcl_VarEvalVA, "ztcl_va_VarEval");
    }
}

test "cext: each thread has its own reply (ztk#2383)" {
    const Steps = struct {
        step: std.atomic.Value(u32) = .init(0),
        kept: bool = false,

        fn waitFor(t: *@This(), n: u32) void {
            while (t.step.load(.acquire) != n) std.Thread.yield() catch {};
        }

        // The first thread sets its reply, and reads it after the second
        // thread set its own.
        fn first(t: *@This()) void {
            reply = .{ .kind = 1, .len = 0, .bits = 1 };
            t.step.store(1, .release);
            t.waitFor(2);
            t.kept = reply.kind == 1 and reply.bits == 1;
        }

        fn second(t: *@This()) void {
            t.waitFor(1);
            reply = .{ .kind = 1, .len = 0, .bits = 2 };
            t.step.store(2, .release);
        }
    };
    var t: Steps = .{};
    const a = try std.Thread.spawn(.{}, Steps.first, .{&t});
    const b = try std.Thread.spawn(.{}, Steps.second, .{&t});
    a.join();
    b.join();
    try std.testing.expect(t.kept);
}
