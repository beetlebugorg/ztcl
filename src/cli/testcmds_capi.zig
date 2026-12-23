//! The test commands of the suite for the `test*` commands of Tcl that
//! call the C API: they call the functions of libztcl (`src/cext/`) in a
//! build with `-Dcext=true`, as the test binary of Tcl calls the
//! functions of libtcl. `ztcl --test-commands` registers them in such a
//! build (testcmds.zig). The tests of Tcl 9.1 need the C API level 9.1,
//! the default of `-Dtcl-api`.
//!
//! A command takes the text of its words in the modified UTF-8 of the C
//! API, where U+0000 is C0 80 (`cext.toObj`). `testbytestring` gives the
//! bytes of its word as the text of a value, so a test can give the C
//! functions text that is not valid UTF-8. Its bytes C0 80 and its NUL
//! byte are both the NUL of ztcl, which the C side sees as C0 80.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl");

const lt = tcl.libtcl;
const Interp = tcl.Interp;
const Value = tcl.Value;
const Cmd = tcl.interp.Cmd;
const Error = tcl.Error;
const Obj = lt.obj.Obj;

pub fn register(it: *Interp) !void {
    try it.register("testbytestring", cmdByteString);
    try it.register("testutfnext", cmdUtfNext);
    try it.register("testutfprev", cmdUtfPrev);
    try it.register("testnumutfchars", cmdNumUtfChars);
    try it.register("testfindfirst", findCmd(true));
    try it.register("testfindlast", findCmd(false));
    try it.register("testgetunichar", cmdGetUniChar);
    try it.register("testindexobj", cmdIndexObj);
    try it.register("testwrongnumargs", cmdWrongNumArgs);
    try it.register("testgetindexfromobjstruct", cmdIndexFromObjStruct);
    try it.register("testparseargs", cmdParseArgs);
    try it.register("testdstring", cmdDString);
    try it.register("testencoding", cmdEncoding);
    try it.register("testsetassocdata", cmdSetAssoc);
    try it.register("testgetassocdata", cmdGetAssoc);
    try it.register("testdelassocdata", cmdDelAssoc);
    try it.register("testcmdinfo", cmdCmdInfo);
    try it.register("testcmdtoken", cmdCmdToken);
    try it.register("testset2", cmdSet2);
    try it.register("testisempty", cmdIsEmpty);
    try it.register("testlink", cmdLink);
    try it.register("testlinkarray", cmdLinkArray);
    try it.register("testasync", cmdAsync);
    try it.register("testfindexecutable", cmdFindExe);
    try it.register("testmutex", cmdMutex);
    try it.register("testgetintforindex", cmdIntForIndex);
    try it.register("testevent", cmdEvent);
    try it.register("testhashsystemhash", cmdHashSystem);
    try it.register("testdcall", cmdDcall);
    try it.register("testsetmainloop", cmdSetMainLoop);
    try it.register("testexitmainloop", cmdExitMainLoop);
    try it.register("testinterpdelete", cmdInterpDelete);
    try it.register("testexithandler", cmdExitHandler);
}

/// The text of `v` in C, with a NUL after it. The caller frees it.
fn cText(it: *Interp, v: Value) Error![:0]u8 {
    const o = try lt.cext.toObj(it, v);
    lt.obj.incr(o);
    defer lt.obj.decr(o);
    return lt.cext.gpa.dupeSentinel(u8, lt.obj.text(o), 0);
}

/// `testbytestring bytes`: a value with the bytes of the word as its
/// text. Each character of the word is one byte.
fn cmdByteString(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2) return it.wrongArgs("testbytestring bytes");
    const sh = try lt.cext.shadowOf(it);
    const word = try lt.cext.toObj(it, argv[1]);
    lt.obj.incr(word);
    defer lt.obj.decr(word);
    // Tcl_GetBytesFromObj fails for a character above U+00FF.
    var n: lt.abi.Size = 0;
    const p = lt.obj.Tcl_GetBytesFromObj(&sh.core, word, &n) orelse return finish(it, sh, 1);
    // C0 80 is U+0000 in C, as `cext.fromObj` reads it.
    const o = lt.obj.Tcl_NewStringObj(p, n);
    lt.obj.incr(o);
    defer lt.obj.decr(o);
    return lt.cext.fromObj(it, o);
}

/// `testutfnext text`: the count of bytes that Tcl_UtfNext moves over.
fn cmdUtfNext(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2) return it.wrongArgs("testutfnext string");
    const s = try cText(it, argv[1]);
    defer lt.cext.gpa.free(s);
    const p = lt.strings.Tcl_UtfNext(s.ptr);
    return .{ .int = @intCast(@intFromPtr(p) - @intFromPtr(s.ptr)) };
}

/// `testutfprev text ?offset?`: the offset that Tcl_UtfPrev gives from
/// the byte `offset`, by default the end of the text.
fn cmdUtfPrev(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2 and argv.len != 3) return it.wrongArgs("testutfprev string ?offset?");
    const s = try cText(it, argv[1]);
    defer lt.cext.gpa.free(s);
    var at: usize = s.len;
    if (argv.len == 3) {
        const n = try it.int(argv[2]);
        if (n < 0 or n > s.len) return it.fail("testutfprev: offset outside the text", .{});
        at = @intCast(n);
    }
    const p = lt.strings.Tcl_UtfPrev(s.ptr + at, s.ptr);
    return .{ .int = @intCast(@intFromPtr(p) - @intFromPtr(s.ptr)) };
}

/// `testnumutfchars text ?length?`: Tcl_NumUtfChars of the text, with the
/// length in bytes, an index where `end` is the byte count, or -1 with no
/// length.
fn cmdNumUtfChars(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2 and argv.len != 3) return it.wrongArgs("testnumutfchars string ?length?");
    const s = try cText(it, argv[1]);
    defer lt.cext.gpa.free(s);
    var n: isize = -1;
    if (argv.len == 3) n = @intCast(try lt.listcmd.index(it, argv[2], s.len + 1));
    return .{ .int = @intCast(lt.strings.Tcl_NumUtfChars(s.ptr, n)) };
}

/// `testfindfirst text char` and `testfindlast text char`: the text from
/// the character that Tcl_UtfFindFirst or Tcl_UtfFindLast finds.
fn findCmd(comptime first: bool) tcl.interp.NativeFn {
    return struct {
        fn f(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
            if (argv.len != 3) return it.wrongArgs(if (first) "testfindfirst string char" else "testfindlast string char");
            const s = try cText(it, argv[1]);
            defer lt.cext.gpa.free(s);
            const ch: c_int = @intCast(try it.int(argv[2]));
            const p = (if (first) lt.strings.Tcl_UtfFindFirst(s.ptr, ch) else lt.strings.Tcl_UtfFindLast(s.ptr, ch)) orelse return Value.empty;
            const o = lt.obj.Tcl_NewStringObj(p, -1);
            lt.obj.incr(o);
            defer lt.obj.decr(o);
            return lt.cext.fromObj(it, o);
        }
    }.f;
}

/// `testgetunichar text index`: the code of the character at `index`, by
/// Tcl_GetUniChar.
fn cmdGetUniChar(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 3) return it.wrongArgs("testgetunichar string index");
    const o = try lt.cext.toObj(it, argv[1]);
    lt.obj.incr(o);
    defer lt.obj.decr(o);
    return .{ .int = lt.strings.Tcl_GetUniChar(o, @intCast(try it.int(argv[2]))) };
}

/// The objects of `argv`, with a reference each. `freeObjs` drops them.
fn objsOf(it: *Interp, argv: []const Value) Error![]*Obj {
    const objs = try lt.cext.gpa.alloc(*Obj, argv.len);
    for (argv, objs) |v, *o| {
        o.* = try lt.cext.toObj(it, v);
        lt.obj.incr(o.*);
    }
    return objs;
}

fn freeObjs(objs: []*Obj) void {
    for (objs) |o| lt.obj.decr(o);
    lt.cext.gpa.free(objs);
}

/// The result of a C function of the shadow of `it`: its result as an
/// error when `rc` is not TCL_OK, else as the value.
fn finish(it: *Interp, sh: *lt.cext.Shadow, rc: c_int) Error!Value {
    const r = try lt.cext.takeResult(sh);
    if (rc != 0) {
        it.result = r;
        return it.fail("{s}", .{try it.str(r)});
    }
    return r;
}

/// `testindexobj setError allowAbbrev key table ...`: the index of `key`
/// in the table by Tcl_GetIndexFromObj, with the message word "token".
/// With setError 0 the call has no interp, so an error has no message.
fn cmdIndexObj(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len > 1 and std.mem.eql(u8, try it.str(argv[1]), "check")) return it.fail("testindexobj check: ztcl has no cached index in a value", .{});
    if (argv.len < 4) return it.wrongArgs("testindexobj setError allowAbbrev key ?arg ...?");
    const set_error = try it.int(argv[1]) != 0;
    const exact: c_int = if (try it.int(argv[2]) != 0) 0 else 1;
    const sh = try lt.cext.shadowOf(it);
    const names = try lt.cext.gpa.alloc(?[*:0]const u8, argv.len - 4 + 1);
    defer lt.cext.gpa.free(names);
    var texts: std.ArrayList([:0]u8) = .empty;
    defer {
        for (texts.items) |t| lt.cext.gpa.free(t);
        texts.deinit(lt.cext.gpa);
    }
    for (argv[4..], 0..) |v, i| {
        const t = try cText(it, v);
        try texts.append(lt.cext.gpa, t);
        names[i] = t.ptr;
    }
    names[names.len - 1] = null;
    const key = try lt.cext.toObj(it, argv[3]);
    lt.obj.incr(key);
    defer lt.obj.decr(key);
    var idx: c_int = -1;
    const rc = lt.obj.Tcl_GetIndexFromObj(if (set_error) &sh.core else null, key, @ptrCast(names.ptr), "token", exact, &idx);
    if (rc != 0) return finish(it, sh, rc);
    _ = try lt.cext.takeResult(sh);
    return .{ .int = idx };
}

/// `testwrongnumargs n message word ...`: the message of
/// Tcl_WrongNumArgs with the first `n` words.
fn cmdWrongNumArgs(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 3) return it.wrongArgs("testwrongnumargs n message ?word ...?");
    const n = try it.int(argv[1]);
    if (n < 0 or n > argv.len - 3) return it.fail("testwrongnumargs: bad count", .{});
    const sh = try lt.cext.shadowOf(it);
    const msg = try cText(it, argv[2]);
    defer lt.cext.gpa.free(msg);
    const objs = try objsOf(it, argv[3..]);
    defer freeObjs(objs);
    lt.obj.Tcl_WrongNumArgs(&sh.core, @intCast(n), objs.ptr, msg.ptr);
    return finish(it, sh, 0);
}

/// An entry of the table of `testgetindexfromobjstruct`: a name and a
/// value, as a struct of C.
const Entry = extern struct { name: ?[*:0]const u8, value: c_int };
const dummy_table = [_]Entry{ .{ .name = "a", .value = 0 }, .{ .name = "c", .value = 1 }, .{ .name = "ee", .value = 2 }, .{ .name = null, .value = 0 } };

/// `testgetindexfromobjstruct key expected ?flags?`: looks up `key` in
/// the table {a c ee} by Tcl_GetIndexFromObjStruct. When the index is
/// `expected`, the result is the message of Tcl_WrongNumArgs with all
/// the words.
fn cmdIndexFromObjStruct(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 3 and argv.len != 4) return it.wrongArgs("testgetindexfromobjstruct key expected ?flags?");
    const want = try it.int(argv[2]);
    const flags: c_int = if (argv.len == 4) @intCast(try it.int(argv[3])) else 0;
    const sh = try lt.cext.shadowOf(it);
    const objs = try objsOf(it, argv);
    defer freeObjs(objs);
    var idx: c_int = -2;
    const rc = lt.obj.Tcl_GetIndexFromObjStruct(&sh.core, objs[1], @ptrCast(&dummy_table), @sizeOf(Entry), "dummy", flags, &idx);
    if (rc != 0) return finish(it, sh, rc);
    _ = try lt.cext.takeResult(sh);
    if (idx != want) return it.fail("index value comparison failed: got {d}, expected {d}", .{ idx, want });
    lt.obj.Tcl_WrongNumArgs(&sh.core, @intCast(objs.len), objs.ptr, null);
    return finish(it, sh, 0);
}

const P = lt.parse;
const media_table = [_]Entry{ .{ .name = "A4", .value = 0 }, .{ .name = "Legal", .value = 1 }, .{ .name = "Letter", .value = 2 }, .{ .name = null, .value = 0 } };
const media_text = [_][*:0]const u8{ "Paper size is ISO A4", "Paper size is US Legal", "Paper size is US Letter" };

/// The function of `-media`: the next word names a size of paper. It
/// uses that word.
fn parseMedia(_: ?*anyopaque, ip: *lt.obj.Interp, objc: c_int, objv: [*]const *Obj, dst: ?*anyopaque) callconv(.c) c_int {
    if (objc < 1) return -1;
    var idx: c_int = 0;
    if (lt.obj.Tcl_GetIndexFromObjStruct(ip, objv[0], @ptrCast(&media_table), @sizeOf(Entry), "media", 0, &idx) != 0) return -1;
    const out: *?[*:0]const u8 = @ptrCast(@alignCast(dst.?));
    out.* = media_text[@intCast(idx)];
    // A GENFUNC handler gives the count of the words that are left.
    return objc - 1;
}

/// `testparseargs ?arg ...?`: Tcl_ParseArgsObjv with the options -bool,
/// -colormode, -media, --, and -help. The result is the value of -bool,
/// the count and the list of the words left, and the values of
/// -colormode and -media, or NULL.
fn cmdParseArgs(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    const sh = try lt.cext.shadowOf(it);
    var flag: c_int = 0;
    var color: ?[*:0]const u8 = null;
    var media: ?[*:0]const u8 = null;
    const table = [_]P.ArgvInfo{
        .{ .type = 15, .keyStr = "-bool", .srcPtr = @ptrFromInt(1), .dstPtr = @ptrCast(&flag), .helpStr = "booltest", .clientData = null },
        .{ .type = 17, .keyStr = "-colormode", .srcPtr = null, .dstPtr = @ptrCast(&color), .helpStr = "color mode", .clientData = null },
        .{ .type = 21, .keyStr = "-media", .srcPtr = @ptrCast(@constCast(&parseMedia)), .dstPtr = @ptrCast(&media), .helpStr = "media page size", .clientData = null },
        .{ .type = 18, .keyStr = "--", .srcPtr = null, .dstPtr = null, .helpStr = "Marks the end of the options", .clientData = null },
        .{ .type = 22, .keyStr = "-help", .srcPtr = null, .dstPtr = null, .helpStr = "Print summary of command-line options and abort", .clientData = null },
        .{ .type = 23, .keyStr = null, .srcPtr = null, .dstPtr = null, .helpStr = null, .clientData = null },
    };
    const objs = try objsOf(it, argv);
    defer freeObjs(objs);
    var objc: lt.abi.Size = @intCast(objs.len);
    var rem: [*]*Obj = undefined;
    const rc = P.Tcl_ParseArgsObjv(&sh.core, &table, &objc, objs.ptr, &rem);
    if (rc != 0) return finish(it, sh, rc);
    _ = try lt.cext.takeResult(sh);
    defer std.c.free(@ptrCast(rem));
    const left = try it.alloc().alloc(Value, @intCast(objc));
    for (left, 0..) |*v, i| v.* = try lt.cext.fromObj(it, rem[i]);
    const nul: Value = .{ .str = "NULL" };
    const items = try it.alloc().dupe(Value, &.{
        .{ .int = flag },
        .{ .int = @intCast(objc) },
        try tcl.value.newList(it.alloc(), left),
        if (color) |c| .{ .str = try it.alloc().dupe(u8, std.mem.span(c)) } else nul,
        if (media) |m| .{ .str = try it.alloc().dupe(u8, std.mem.span(m)) } else nul,
    });
    return tcl.value.newList(it.alloc(), items);
}

/// The one Tcl_DString of `testdstring`, as in the test binary of Tcl.
var dstring: lt.obj.DString = undefined;
var dstring_ready = false;

const static_large = "first0 first1 first2 first3 first4 first5 first6 first7 first8 first9\n" ++
    "second0 second1 second2 second3 second4 second5 second6 second7 second8 second9\n" ++
    "third0 third1 third2 third3 third4 third5 third6 third7 third8 third9\n" ++
    "fourth0 fourth1 fourth2 fourth3 fourth4 fourth5 fourth6 fourth7 fourth8 fourth9\n" ++
    "fifth0 fifth1 fifth2 fifth3 fifth4 fifth5 fifth6 fifth7 fifth8 fifth9\n" ++
    "sixth0 sixth1 sixth2 sixth3 sixth4 sixth5 sixth6 sixth7 sixth8 sixth9\n" ++
    "seventh0 seventh1 seventh2 seventh3 seventh4 seventh5 seventh6 seventh7 seventh8 seventh9\n";

/// The free proc of the result of `testdstring gresult special`.
fn specialFree(p: [*:0]u8) callconv(.c) void {
    std.c.free(p);
}

/// `testdstring option ?arg ...?`: the functions of Tcl_DString on one
/// string: append, element, end, free, get, gresult, length, result,
/// start, toobj, and trunc.
fn cmdDString(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    const O = lt.obj;
    if (!dstring_ready) {
        O.Tcl_DStringInit(&dstring);
        dstring_ready = true;
    }
    if (argv.len < 2) return it.wrongArgs("testdstring option ?arg ...?");
    const op = try it.str(argv[1]);
    const ds = &dstring;
    const sh = try lt.cext.shadowOf(it);
    const eql = std.mem.eql;
    if (eql(u8, op, "append")) {
        if (argv.len != 4) return it.wrongArgs("testdstring append string length");
        const t = try cText(it, argv[2]);
        defer lt.cext.gpa.free(t);
        _ = O.Tcl_DStringAppend(ds, t.ptr, @intCast(try it.int(argv[3])));
    } else if (eql(u8, op, "element")) {
        if (argv.len != 3) return it.wrongArgs("testdstring element string");
        const t = try cText(it, argv[2]);
        defer lt.cext.gpa.free(t);
        _ = O.Tcl_DStringAppendElement(ds, t.ptr);
    } else if (eql(u8, op, "end")) {
        O.Tcl_DStringEndSublist(ds);
    } else if (eql(u8, op, "free")) {
        O.Tcl_DStringFree(ds);
    } else if (eql(u8, op, "get")) {
        const o = O.Tcl_NewStringObj(ds.string, ds.length);
        O.incr(o);
        defer O.decr(o);
        return lt.cext.fromObj(it, o);
    } else if (eql(u8, op, "gresult")) {
        if (argv.len != 3) return it.wrongArgs("testdstring gresult staticsmall|staticlarge|free|special");
        const kind = try it.str(argv[2]);
        if (eql(u8, kind, "staticsmall")) {
            O.Tcl_SetResult(&sh.core, @constCast("short"), 0);
        } else if (eql(u8, kind, "staticlarge")) {
            O.Tcl_SetResult(&sh.core, @constCast(static_large), 0);
        } else if (eql(u8, kind, "free") or eql(u8, kind, "special")) {
            const text = if (eql(u8, kind, "free")) "This is a malloc-ed string" else "This is a specially-allocated string";
            const p: [*]u8 = @ptrCast(std.c.malloc(text.len + 1) orelse return error.OutOfMemory);
            @memcpy(p[0..text.len], text);
            p[text.len] = 0;
            O.Tcl_SetResult(&sh.core, @ptrCast(p), if (eql(u8, kind, "free")) 3 else @intFromPtr(&specialFree));
        } else return it.fail("bad gresult option \"{s}\": must be staticsmall, staticlarge, free, or special", .{kind});
        O.Tcl_DStringGetResult(&sh.core, ds);
        return finish(it, sh, 0);
    } else if (eql(u8, op, "length")) {
        return .{ .int = @intCast(ds.length) };
    } else if (eql(u8, op, "result")) {
        O.Tcl_DStringResult(&sh.core, ds);
        return finish(it, sh, 0);
    } else if (eql(u8, op, "start")) {
        O.Tcl_DStringStartSublist(ds);
    } else if (eql(u8, op, "toobj")) {
        const o = O.Tcl_DStringToObj(ds);
        O.incr(o);
        defer O.decr(o);
        return lt.cext.fromObj(it, o);
    } else if (eql(u8, op, "trunc")) {
        if (argv.len != 3) return it.wrongArgs("testdstring trunc length");
        O.Tcl_DStringSetLength(ds, @intCast(try it.int(argv[2])));
    } else return it.fail("bad option \"{s}\": must be append, element, end, free, get, gresult, length, result, start, toobj, or trunc", .{op});
    return Value.empty;
}

/// The bytes of a byte string `v`. The caller frees them.
fn bytesOf(it: *Interp, v: Value) Error![]u8 {
    const sh = try lt.cext.shadowOf(it);
    const o = try lt.cext.toObj(it, v);
    lt.obj.incr(o);
    defer lt.obj.decr(o);
    var n: lt.abi.Size = 0;
    const p = lt.obj.Tcl_GetBytesFromObj(&sh.core, o, &n) orelse {
        _ = try finish(it, sh, 1);
        unreachable;
    };
    return lt.cext.gpa.dupe(u8, p[0..@intCast(n)]);
}

const enc_flags = [_]struct { []const u8, c_int }{
    .{ "start", 0x01 },        .{ "end", 0x02 },           .{ "stoponerror", 0x04 },
    .{ "noterminate", 0x08 },  .{ "charlimit", 0x10 },     .{ "tcl8", 0x01000000 },
    .{ "strict", 0x02000000 }, .{ "replace", 0x03000000 },
};

/// `testencoding CMD ENC SRC FLAGS STATE DSTLEN ?options?`: one call of
/// Tcl_ExternalToUtf or Tcl_UtfToExternal (or their Ex forms) with a
/// destination of DSTLEN bytes filled with FF. The options are
/// `-srcreadvar`, `-dstwrotevar`, `-dstcharsvar` (also the limit of
/// characters in), `-prefix` and `-prefixlen` (the source starts with
/// PREFIXLEN bytes of copies of PREFIX). The result is the status, the
/// state, and the destination buffer.
fn cmdEncoding(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    const usage = "testencoding Tcl_ExternalToUtf|Tcl_UtfToExternal|Tcl_ExternalToUtfEx|Tcl_UtfToExternalEx ENCODING SRC FLAGS STATE DSTLEN ?options?";
    const sh = try lt.cext.shadowOf(it);
    const op = if (argv.len > 1) try it.str(argv[1]) else return it.wrongArgs(usage);
    if (std.mem.eql(u8, op, "nullength")) {
        if (argv.len != 3) return it.wrongArgs("testencoding nullength encoding");
        const n = try cText(it, argv[2]);
        defer lt.cext.gpa.free(n);
        const e = lt.encoding.Tcl_GetEncoding(&sh.core, n.ptr) orelse return finish(it, sh, 1);
        defer lt.encoding.Tcl_FreeEncoding(e);
        return .{ .int = @intCast(lt.encoding.nullLength(e)) };
    }
    if (std.mem.eql(u8, op, "Tcl_GetEncodingNameFromEnvironment") or std.mem.eql(u8, op, "Tcl_GetEncodingNameForUser")) {
        var ds: lt.obj.DString = undefined;
        const p = if (op.len == "Tcl_GetEncodingNameForUser".len) lt.encoding.Tcl_GetEncodingNameForUser(&ds) else lt.encoding.Tcl_GetEncodingNameFromEnvironment(&ds);
        defer lt.obj.Tcl_DStringFree(&ds);
        return .{ .str = try it.alloc().dupe(u8, std.mem.span(p)) };
    }
    if (std.mem.eql(u8, op, "create") or std.mem.eql(u8, op, "delete"))
        return it.fail("testencoding {s}: the encoding command of ztcl does not use the encodings of the C API", .{op});
    if (argv.len < 7 or argv.len % 2 == 0) return it.wrongArgs(usage);
    const to = if (std.mem.eql(u8, op, "Tcl_ExternalToUtf") or std.mem.eql(u8, op, "Tcl_ExternalToUtfEx"))
        true
    else if (std.mem.eql(u8, op, "Tcl_UtfToExternal") or std.mem.eql(u8, op, "Tcl_UtfToExternalEx"))
        false
    else
        return it.fail("bad command \"{s}\"", .{op});
    const name = try cText(it, argv[2]);
    defer lt.cext.gpa.free(name);
    const h = lt.encoding.Tcl_GetEncoding(&sh.core, name.ptr) orelse return finish(it, sh, 1);
    defer lt.encoding.Tcl_FreeEncoding(h);
    var flags: c_int = 0;
    for (argv[4].asList(it.alloc()) catch return it.listError(argv[4])) |f| {
        const fs = try it.str(f);
        for (enc_flags) |e| {
            if (std.mem.eql(u8, e[0], fs)) {
                flags |= e[1];
                break;
            }
        } else return it.fail("bad flag \"{s}\"", .{fs});
    }
    const state_word = try it.str(argv[5]);
    var state: ?*anyopaque = null;
    const has_state = state_word.len > 0;
    if (has_state) state = @ptrFromInt(@as(usize, @intCast(try it.int(argv[5]))));
    const dst_len: usize = @intCast(@max(try it.int(argv[6]), 0));
    var read_var: ?[]const u8 = null;
    var wrote_var: ?[]const u8 = null;
    var chars_var: ?[]const u8 = null;
    var prefix: []const u8 = "";
    var prefix_len: usize = 0;
    var k: usize = 7;
    while (k < argv.len) : (k += 2) {
        const opt = try it.str(argv[k]);
        if (std.mem.eql(u8, opt, "-srcreadvar")) read_var = try it.str(argv[k + 1]) //
        else if (std.mem.eql(u8, opt, "-dstwrotevar")) wrote_var = try it.str(argv[k + 1]) //
        else if (std.mem.eql(u8, opt, "-dstcharsvar")) chars_var = try it.str(argv[k + 1]) //
        else if (std.mem.eql(u8, opt, "-prefix")) prefix = try it.str(argv[k + 1]) //
        else if (std.mem.eql(u8, opt, "-prefixlen")) prefix_len = @intCast(@max(try it.int(argv[k + 1]), 0)) //
        else return it.fail("bad option \"{s}\"", .{opt});
    }
    const in = try bytesOf(it, argv[3]);
    defer lt.cext.gpa.free(in);
    var src: std.ArrayList(u8) = .empty;
    defer src.deinit(lt.cext.gpa);
    if (prefix_len > 0) {
        const pv: Value = .{ .str = prefix };
        const pb = try bytesOf(it, pv);
        defer lt.cext.gpa.free(pb);
        if (pb.len > 0) {
            var n: usize = 0;
            while (n + pb.len <= prefix_len) : (n += pb.len) try src.appendSlice(lt.cext.gpa, pb);
        }
    }
    try src.appendSlice(lt.cext.gpa, in);
    const dst = try lt.cext.gpa.alloc(u8, dst_len);
    defer lt.cext.gpa.free(dst);
    @memset(dst, 0xFF);
    var r: c_int = 0;
    var w: c_int = 0;
    var c: c_int = 0;
    if (chars_var) |v| {
        if (it.getVar(v)) |x| c = @intCast(try it.int(x)) else |_| {}
    }
    const conv = if (to) &lt.encoding.Tcl_ExternalToUtf else &lt.encoding.Tcl_UtfToExternal;
    const rc = conv(&sh.core, h, src.items.ptr, @intCast(src.items.len), flags, if (has_state) &state else null, dst.ptr, @intCast(dst_len), &r, &w, &c);
    if (read_var) |v| try it.setVar(v, .{ .int = r });
    if (wrote_var) |v| try it.setVar(v, .{ .int = w });
    if (chars_var) |v| try it.setVar(v, .{ .int = c });
    const status: []const u8 = switch (rc) {
        0 => "ok",
        -1 => "multibyte",
        -2 => "syntax",
        -3 => "unknown",
        -4 => "nospace",
        else => "?",
    };
    const bo = lt.obj.Tcl_NewByteArrayObj(dst.ptr, @intCast(dst_len));
    lt.obj.incr(bo);
    defer lt.obj.decr(bo);
    const items = [_]Value{
        .{ .str = status },
        if (has_state) .{ .int = @intCast(@intFromPtr(state)) } else .{ .str = "" },
        try lt.cext.fromObj(it, bo),
    };
    return tcl.value.newList(it.alloc(), &items);
}

/// Frees the text of an assoc data.
fn freeAssoc(data: ?*anyopaque, _: *lt.obj.Interp) callconv(.c) void {
    const p: [*:0]u8 = @ptrCast(data orelse return);
    lt.cext.gpa.free(std.mem.span(p));
}

/// `testsetassocdata key text`: Tcl_SetAssocData with a copy of the
/// text, and a function that frees it. The old text of the key is freed.
fn cmdSetAssoc(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 3) return it.wrongArgs("testsetassocdata data_key data_item");
    const sh = try lt.cext.shadowOf(it);
    const key = try cText(it, argv[1]);
    defer lt.cext.gpa.free(key);
    const data = try cText(it, argv[2]);
    var proc: ?lt.hash.InterpDeleteProc = null;
    const old = lt.hash.Tcl_GetAssocData(&sh.core, key.ptr, &proc);
    if (old != null and proc != null) proc.?(old, &sh.core);
    lt.hash.Tcl_SetAssocData(&sh.core, key.ptr, &freeAssoc, data.ptr);
    return .{ .str = "" };
}

/// `testgetassocdata key`: the text of the key, or nothing.
fn cmdGetAssoc(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2) return it.wrongArgs("testgetassocdata data_key");
    const sh = try lt.cext.shadowOf(it);
    const key = try cText(it, argv[1]);
    defer lt.cext.gpa.free(key);
    const p: [*:0]const u8 = @ptrCast(lt.hash.Tcl_GetAssocData(&sh.core, key.ptr, null) orelse return .{ .str = "" });
    return .{ .str = try it.alloc().dupe(u8, std.mem.span(p)) };
}

/// `testdelassocdata key`: Tcl_DeleteAssocData.
fn cmdDelAssoc(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2) return it.wrongArgs("testdelassocdata data_key");
    const sh = try lt.cext.shadowOf(it);
    const key = try cText(it, argv[1]);
    defer lt.cext.gpa.free(key);
    lt.hash.Tcl_DeleteAssocData(&sh.core, key.ptr);
    return .{ .str = "" };
}

const CI = lt.cmds;

fn setText(ip: *lt.obj.Interp, parts: []const []const u8) void {
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(lt.cext.gpa);
    for (parts, 0..) |p, k| {
        if (k > 0) buf.append(lt.cext.gpa, ' ') catch return;
        buf.appendSlice(lt.cext.gpa, p) catch return;
    }
    lt.obj.setResultText(ip, buf.items);
}

fn cdText(cd: ?*anyopaque) []const u8 {
    const p: [*:0]const u8 = @ptrCast(cd orelse return "");
    return std.mem.span(p);
}

fn cmdProc1(cd: ?*anyopaque, ip: *lt.obj.Interp, _: c_int, _: [*]?[*:0]const u8) callconv(.c) c_int {
    setText(ip, &.{ "CmdProc1", cdText(cd) });
    return 0;
}

fn cmdProc2(cd: ?*anyopaque, ip: *lt.obj.Interp, _: c_int, _: [*]?[*:0]const u8) callconv(.c) c_int {
    setText(ip, &.{ "CmdProc2", cdText(cd) });
    return 0;
}

/// The interp of the deletion functions, which get only their data.
threadlocal var del_interp: ?*lt.obj.Interp = null;

fn cmdDelProc1(cd: ?*anyopaque) callconv(.c) void {
    if (del_interp) |ip| setText(ip, &.{ "CmdDelProc1", cdText(cd) });
}

fn cmdDelProc2(cd: ?*anyopaque) callconv(.c) void {
    if (del_interp) |ip| setText(ip, &.{ "CmdDelProc2", cdText(cd) });
}

/// `testcmdinfo create|delete|get|modify name`: a command of C with
/// Tcl_CreateCommand, and its info by Tcl_GetCommandInfo and
/// Tcl_SetCommandInfo.
fn cmdCmdInfo(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 3) return it.wrongArgs("testcmdinfo option cmdName");
    const sh = try lt.cext.shadowOf(it);
    const ip = &sh.core;
    const op = try it.str(argv[1]);
    const name = try cText(it, argv[2]);
    defer lt.cext.gpa.free(name);
    del_interp = ip;
    lt.obj.setResultText(ip, "");
    if (std.mem.eql(u8, op, "create")) {
        _ = CI.Tcl_CreateCommand(ip, name.ptr, &cmdProc1, @constCast("original"), &cmdDelProc1);
    } else if (std.mem.eql(u8, op, "delete")) {
        _ = lt.host.Tcl_DeleteCommand(ip, name.ptr);
    } else if (std.mem.eql(u8, op, "get")) {
        var info: CI.CmdInfo = undefined;
        if (CI.Tcl_GetCommandInfo(ip, name.ptr, &info) == 0) {
            lt.obj.setResultText(ip, "??");
        } else {
            const proc = if (info.proc == &cmdProc1) "CmdProc1" else if (info.proc == &cmdProc2) "CmdProc2" else "CmdProc?";
            const del = if (info.delete_proc == &cmdDelProc1) "CmdDelProc1" else if (info.delete_proc == &cmdDelProc2) "CmdDelProc2" else "CmdDelProc?";
            const ns: []const u8 = if (info.namespace) |n| std.mem.span(@as(*const lt.namespaces.Namespace, @ptrCast(@alignCast(n))).full_name) else "NULL";
            const kind = switch (info.is_native_object_proc) {
                0 => "stringProc",
                1 => "nativeObjectProc",
                else => "nativeObjectProc2",
            };
            setText(ip, &.{ proc, cdText(info.client_data), del, cdText(info.delete_data), ns, kind });
        }
    } else if (std.mem.eql(u8, op, "modify")) {
        var info: CI.CmdInfo = undefined;
        @memset(std.mem.asBytes(&info), 0);
        info.proc = &cmdProc2;
        info.client_data = @constCast("new_command_data");
        info.delete_proc = &cmdDelProc2;
        info.delete_data = @constCast("new_delete_data");
        lt.obj.setResultText(ip, if (CI.Tcl_SetCommandInfo(ip, name.ptr, &info) == 0) "0" else "1");
    } else return it.fail("bad option \"{s}\": must be create, delete, get, or modify", .{op});
    return finish(it, sh, 0);
}

/// `testcmdtoken create name` gives the token of a new command of C, and
/// `testcmdtoken name token` its name and full name.
fn cmdCmdToken(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 3) return it.wrongArgs("testcmdtoken option arg");
    const sh = try lt.cext.shadowOf(it);
    const ip = &sh.core;
    const op = try it.str(argv[1]);
    if (std.mem.eql(u8, op, "create")) {
        const name = try cText(it, argv[2]);
        defer lt.cext.gpa.free(name);
        const tok = CI.Tcl_CreateCommand(ip, name.ptr, &cmdProc1, @constCast("original"), null);
        return .{ .str = try std.fmt.allocPrint(it.alloc(), "{x}", .{@intFromPtr(tok)}) };
    }
    if (std.mem.eql(u8, op, "name")) {
        const addr = std.fmt.parseInt(usize, try it.str(argv[2]), 16) catch return it.fail("bad command token \"{s}\"", .{try it.str(argv[2])});
        const tok: *lt.host.Command = @ptrFromInt(addr);
        const full = lt.obj.Tcl_NewObj();
        lt.obj.incr(full);
        defer lt.obj.decr(full);
        lt.interps.Tcl_GetCommandFullName(ip, tok, full);
        const items = [_]Value{
            .{ .str = try it.alloc().dupe(u8, std.mem.span(lt.interps.Tcl_GetCommandName(ip, tok))) },
            .{ .str = try it.alloc().dupe(u8, lt.obj.text(full)) },
        };
        return tcl.value.newList(it.alloc(), &items);
    }
    return it.fail("bad option \"{s}\": must be create or name", .{op});
}

/// `testset2 name1 name2 ?value?`: Tcl_ObjSetVar2 or Tcl_ObjGetVar2 with
/// TCL_LEAVE_ERR_MSG.
fn cmdSet2(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 3 and argv.len != 4) return it.wrongArgs("testset2 varName elemName ?newValue?");
    const sh = try lt.cext.shadowOf(it);
    const n1 = try lt.cext.toObj(it, argv[1]);
    lt.obj.incr(n1);
    defer lt.obj.decr(n1);
    const n2 = try lt.cext.toObj(it, argv[2]);
    lt.obj.incr(n2);
    defer lt.obj.decr(n2);
    const leave_err_msg = 0x200;
    const r = if (argv.len == 4) blk: {
        const v = try lt.cext.toObj(it, argv[3]);
        break :blk lt.host.Tcl_ObjSetVar2(&sh.core, n1, n2, v, leave_err_msg);
    } else lt.host.Tcl_ObjGetVar2(&sh.core, n1, n2, leave_err_msg);
    const o = r orelse return finish(it, sh, 1);
    return lt.cext.fromObj(it, o);
}

/// `testisempty value`: Tcl_IsEmpty, then whether the value still has
/// no text, and the name of its type.
fn cmdIsEmpty(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2) return it.wrongArgs("testisempty value");
    const o = try lt.cext.toObj(it, argv[1]);
    lt.obj.incr(o);
    defer lt.obj.decr(o);
    const empty = lt.obj.Tcl_IsEmpty(o);
    const pure = o.bytes == null;
    const tname: []const u8 = if (o.typePtr) |t| std.mem.span(t.name) else "string";
    const items = [_]Value{ .{ .int = empty }, .{ .str = if (pure) "pure" else "string" }, .{ .str = try it.alloc().dupe(u8, tname) } };
    return tcl.value.newList(it.alloc(), &items);
}

/// The C variables of `testlink`, as the Tcl test binary has them.
const LinkVars = struct {
    int: c_int = 0,
    real: f64 = 0,
    bool: c_int = 0,
    string: ?[*:0]u8 = null,
    wide: i64 = 0,
    char: i8 = 0,
    uchar: u8 = 0,
    short: i16 = 0,
    ushort: u16 = 0,
    uint: c_uint = 0,
    long: c_long = 0,
    ulong: c_ulong = 0,
    float: f32 = 0,
    uwide: u64 = 0,
};
threadlocal var link_vars: LinkVars = .{};
threadlocal var linked = false;

const link_names = [_][:0]const u8{ "int", "real", "bool", "string", "wide", "char", "uchar", "short", "ushort", "uint", "long", "ulong", "float", "uwide" };
const link_types = [_]c_int{ 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14 };

fn linkAddr(k: usize) *anyopaque {
    const v = &link_vars;
    return switch (k) {
        0 => &v.int,
        1 => &v.real,
        2 => &v.bool,
        3 => @ptrCast(&v.string),
        4 => &v.wide,
        5 => &v.char,
        6 => &v.uchar,
        7 => &v.short,
        8 => &v.ushort,
        9 => &v.uint,
        10 => &v.long,
        11 => &v.ulong,
        12 => &v.float,
        else => &v.uwide,
    };
}

fn unlinkAll(ip: *lt.obj.Interp) void {
    if (!linked) return;
    for (link_names) |n| lt.vars.Tcl_UnlinkVar(ip, n.ptr);
    linked = false;
}

/// Stores the word `w` in C variable `k`, as `testlink set` does: an
/// empty word leaves the variable, and `-` makes the string NULL.
fn setLinkC(it: *Interp, k: usize, w: Value) Error!bool {
    const s = try it.str(w);
    if (s.len == 0) return false;
    const v = &link_vars;
    switch (k) {
        1 => v.real = std.fmt.parseFloat(f64, s) catch return it.fail("expected floating-point number but got \"{s}\"", .{s}),
        12 => v.float = @floatCast(std.fmt.parseFloat(f64, s) catch return it.fail("expected floating-point number but got \"{s}\"", .{s})),
        2 => v.bool = @intFromBool(try truthy(it, w)),
        3 => {
            if (v.string) |p| std.c.free(p);
            v.string = null;
            if (!std.mem.eql(u8, s, "-")) {
                const p: [*]u8 = @ptrCast(std.c.malloc(s.len + 1) orelse return error.OutOfMemory);
                @memcpy(p[0..s.len], s);
                p[s.len] = 0;
                v.string = @ptrCast(p);
            }
        },
        else => {
            const big = if (k == 13) std.fmt.parseInt(u64, s, 0) catch null else null;
            const n = tcl.value.parseInt(s) orelse if (big) |b| @as(i64, @bitCast(b)) else return it.fail("expected integer but got \"{s}\"", .{s});
            const u: u64 = @bitCast(n);
            switch (k) {
                0 => v.int = @truncate(n),
                4 => v.wide = n,
                5 => v.char = @truncate(n),
                6 => v.uchar = @truncate(u),
                7 => v.short = @truncate(n),
                8 => v.ushort = @truncate(u),
                9 => v.uint = @truncate(u),
                10 => v.long = @truncate(n),
                11 => v.ulong = @truncate(u),
                else => v.uwide = u,
            }
        },
    }
    return true;
}

/// `testlink create W...`, `delete`, `get`, `set V...`, and `update
/// V...`: the 14 C variables of the Tcl test binary, linked to the
/// global variables of the same names by Tcl_LinkVar. A word of create
/// is 1 for a writable variable. `update` sets each C variable and calls
/// Tcl_UpdateLinkedVar.
fn cmdLink(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("testlink option ?arg arg arg arg arg ...?");
    const sh = try lt.cext.shadowOf(it);
    const ip = &sh.core;
    const op = try it.str(argv[1]);
    if (std.mem.eql(u8, op, "create")) {
        if (argv.len != 16) return it.wrongArgs("testlink create intRO realRO boolRO stringRO wideRO charRO ucharRO shortRO ushortRO uintRO longRO ulongRO floatRO uwideRO");
        unlinkAll(ip);
        linked = true;
        for (link_names, 0..) |n, k| {
            const ro: c_int = if (try truthy(it, argv[2 + k])) 0 else 0x80;
            if (lt.vars.Tcl_LinkVar(ip, n.ptr, linkAddr(k), link_types[k] | ro) != 0) return finish(it, sh, 1);
        }
        return .{ .str = "" };
    }
    if (std.mem.eql(u8, op, "delete")) {
        unlinkAll(ip);
        return .{ .str = "" };
    }
    if (std.mem.eql(u8, op, "get")) {
        const v = &link_vars;
        var items: [14]Value = undefined;
        const a = it.alloc();
        items[0] = .{ .int = v.int };
        items[1] = .{ .str = try printDouble(a, v.real) };
        items[2] = .{ .int = v.bool };
        items[3] = .{ .str = if (v.string) |p| try a.dupe(u8, std.mem.span(p)) else "-" };
        items[4] = .{ .int = v.wide };
        items[5] = .{ .int = v.char };
        items[6] = .{ .int = v.uchar };
        items[7] = .{ .int = v.short };
        items[8] = .{ .int = v.ushort };
        // The test binary prints the uint as an int.
        items[9] = .{ .int = @as(c_int, @bitCast(v.uint)) };
        items[10] = .{ .int = v.long };
        items[11] = .{ .str = try std.fmt.allocPrint(a, "{d}", .{v.ulong}) };
        items[12] = .{ .str = try printDouble(a, v.float) };
        items[13] = .{ .str = try std.fmt.allocPrint(a, "{d}", .{v.uwide}) };
        return tcl.value.newList(a, &items);
    }
    const update = std.mem.eql(u8, op, "update");
    if (update or std.mem.eql(u8, op, "set")) {
        if (argv.len != 16) return it.wrongArgs("testlink set|update intValue realValue boolValue stringValue wideValue charValue ucharValue shortValue ushortValue uintValue longValue ulongValue floatValue uwideValue");
        for (0..14) |k| {
            if (try setLinkC(it, k, argv[2 + k]) and update) lt.vars.Tcl_UpdateLinkedVar(ip, link_names[k].ptr);
        }
        return .{ .str = "" };
    }
    return it.fail("bad option \"{s}\": should be create, delete, get, set, or update", .{op});
}

fn printDouble(a: std.mem.Allocator, d: f64) Error![]const u8 {
    var buf: [32]u8 = undefined;
    lt.strings.Tcl_PrintDouble(null, d, &buf);
    return a.dupe(u8, std.mem.span(@as([*:0]const u8, @ptrCast(&buf))));
}

const array_types = [_]struct { []const u8, c_int }{
    .{ "char", 6 },   .{ "uchar", 7 },  .{ "short", 8 },   .{ "ushort", 9 },
    .{ "int", 1 },    .{ "uint", 10 },  .{ "long", 11 },   .{ "ulong", 12 },
    .{ "wide", 5 },   .{ "uwide", 14 }, .{ "float", 13 },  .{ "double", 2 },
    .{ "string", 4 }, .{ "char*", 15 }, .{ "binary", 16 },
};

/// `testlinkarray create ?-readonly? type size name ?address?`,
/// `remove name...`, and `update name...`: Tcl_LinkArray with the
/// memory that the link allocates, Tcl_UnlinkVar, and
/// Tcl_UpdateLinkedVar.
fn cmdLinkArray(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("testlinkarray option args");
    const sh = try lt.cext.shadowOf(it);
    const ip = &sh.core;
    const op = try it.str(argv[1]);
    if (std.mem.eql(u8, op, "update") or std.mem.eql(u8, op, "remove")) {
        for (argv[2..]) |w| {
            const n = try cText(it, w);
            defer lt.cext.gpa.free(n);
            if (op[0] == 'u') lt.vars.Tcl_UpdateLinkedVar(ip, n.ptr) else lt.vars.Tcl_UnlinkVar(ip, n.ptr);
        }
        return .{ .str = "" };
    }
    if (!std.mem.eql(u8, op, "create")) return it.fail("bad option \"{s}\": must be update, remove, or create", .{op});
    const usage = "testlinkarray create ?-readonly? type size name ?address?";
    var k: usize = 2;
    var flags: c_int = 0;
    if (k < argv.len) {
        const w = try it.str(argv[k]);
        if (w.len > 1 and w[0] == '-' and std.mem.startsWith(u8, "-readonly", w)) {
            flags |= 0x80;
            k += 1;
        }
    }
    if (argv.len - k != 3 and argv.len - k != 4) return it.wrongArgs(usage);
    const tname = try it.str(argv[k]);
    const t = for (array_types) |e| {
        if (std.mem.eql(u8, e[0], tname)) break e[1];
    } else return it.fail("bad type \"{s}\": must be char, uchar, short, ushort, int, uint, long, ulong, wide, uwide, float, double, string, char*, or binary", .{tname});
    const size = try it.int(argv[k + 1]);
    const name = try cText(it, argv[k + 2]);
    defer lt.cext.gpa.free(name);
    // The link allocates the memory (TCL_LINK_ALLOC).
    const rc = lt.vars.Tcl_LinkArray(ip, name.ptr, null, t | flags | 0x100, @intCast(size));
    return finish(it, sh, rc);
}

/// A boolean word of the test commands: a number, or yes, true, or on.
fn truthy(it: *Interp, v: Value) Error!bool {
    const s = try it.str(v);
    if (tcl.value.parseInt(s)) |n| return n != 0;
    for ([_][]const u8{ "yes", "true", "on" }) |w| if (std.ascii.eqlIgnoreCase(s, w)) return true;
    for ([_][]const u8{ "no", "false", "off" }) |w| if (std.ascii.eqlIgnoreCase(s, w)) return false;
    return it.fail("expected boolean value but got \"{s}\"", .{s});
}

/// A handler of `testasync`: its id, its command, and its token.
const AsyncEntry = struct {
    id: i64,
    cmd: []u8,
    tok: *lt.threads.Async,
};
var asyncs: std.ArrayList(*AsyncEntry) = .empty;
var async_ids: i64 = 0;

/// The handler of `testasync create`: it runs `cmd result code` with
/// the result and the code of the interp, and gives the code of that.
fn asyncProc(cd: ?*anyopaque, ipo: ?*anyopaque, code: c_int) callconv(.c) c_int {
    const e: *AsyncEntry = @ptrCast(@alignCast(cd.?));
    const ip: *@FieldType(lt.cext.Shadow, "core") = @ptrCast(@alignCast(ipo orelse return code));
    const objv = [_]*Obj{
        lt.obj.Tcl_NewStringObj(e.cmd.ptr, @intCast(e.cmd.len)),
        lt.obj.Tcl_DuplicateObj(lt.obj.Tcl_GetObjResult(ip)),
        lt.obj.Tcl_NewIntObj(code),
    };
    for (objv) |o| lt.obj.incr(o);
    defer for (objv) |o| lt.obj.decr(o);
    return lt.host.Tcl_EvalObjv(ip, objv.len, &objv, 0);
}

fn asyncFind(it: *Interp, v: Value) Error!usize {
    const id = try it.int(v);
    for (asyncs.items, 0..) |e, i| if (e.id == id) return i;
    return it.fail("no async handler \"{s}\"", .{try it.str(v)});
}

/// `testasync create cmd`, `testasync delete ?id?`, and `testasync mark
/// id result code`: the async handlers of the C API. `mark` gives the
/// interp `result` and `code`, marks the handler, and runs the marked
/// handlers, as Tcl does after the command.
fn cmdAsync(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("testasync option ?arg ...?");
    const gpa = lt.cext.gpa;
    const op = try it.str(argv[1]);
    if (std.mem.eql(u8, op, "create")) {
        if (argv.len != 3) return it.wrongArgs("testasync create command");
        const e = try gpa.create(AsyncEntry);
        async_ids += 1;
        e.* = .{ .id = async_ids, .cmd = try gpa.dupe(u8, try it.str(argv[2])), .tok = lt.threads.Tcl_AsyncCreate(&asyncProc, e) orelse return error.OutOfMemory };
        try asyncs.append(gpa, e);
        return .{ .int = e.id };
    }
    if (std.mem.eql(u8, op, "delete")) {
        if (argv.len > 3) return it.wrongArgs("testasync delete ?id?");
        var i: usize = asyncs.items.len;
        const only: ?usize = if (argv.len == 3) try asyncFind(it, argv[2]) else null;
        while (i > 0) {
            i -= 1;
            if (only != null and only.? != i) continue;
            const e = asyncs.orderedRemove(i);
            lt.threads.Tcl_AsyncDelete(e.tok);
            gpa.free(e.cmd);
            gpa.destroy(e);
        }
        return Value.empty;
    }
    if (std.mem.eql(u8, op, "mark")) {
        if (argv.len != 5) return it.wrongArgs("testasync mark id result code");
        const e = asyncs.items[try asyncFind(it, argv[2])];
        const code: c_int = @intCast(try it.int(argv[4]));
        const sh = try lt.cext.shadowOf(it);
        lt.obj.Tcl_SetObjResult(&sh.core, try lt.cext.toObj(it, argv[3]));
        lt.threads.Tcl_AsyncMark(e.tok);
        const rc = lt.threads.Tcl_AsyncInvoke(&sh.core, code);
        return lt.zside.resultOf(it, rc, try lt.cext.takeResult(sh));
    }
    return it.fail("bad option \"{s}\": must be create, delete, or mark", .{op});
}

/// `testfindexecutable name`: the path that Tcl_FindExecutable finds
/// for `name`, with the `PATH` of `env` and the current folder of the
/// script. The process has them only during the call. In a root folder,
/// each folder of `PATH` and the current folder are in the root, and the
/// path found is given from the root.
fn cmdFindExe(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2) return it.wrongArgs("testfindexecutable argv0");
    if (comptime @import("builtin").os.tag == .windows) return it.fail("testfindexecutable: not on Windows", .{});
    const a = it.alloc();
    const gpa = lt.cext.gpa;
    const name = try cText(it, argv[1]);
    defer gpa.free(name);
    const root: []const u8 = if (it.fs.host) "" else it.fs.path;
    const script_path = try it.str(it.getVar("::env(PATH)") catch Value.empty);
    var path: std.ArrayList(u8) = .empty;
    var dirs = std.mem.splitScalar(u8, script_path, ':');
    var first = true;
    while (dirs.next()) |d| : (first = false) {
        if (!first) try path.append(a, ':');
        if (d.len > 0 and d[0] == '/') try path.appendSlice(a, root);
        try path.appendSlice(a, d);
    }
    try path.append(a, 0);
    const cwd = if (it.fs.host) try a.dupeSentinel(u8, it.fs.cwd, 0) else try std.fmt.allocPrintSentinel(a, "{s}/{s}", .{ root, it.fs.cwd }, 0);
    const c = std.c;
    const old_path = if (c.getenv("PATH")) |p| try gpa.dupeSentinel(u8, std.mem.span(p), 0) else null;
    defer if (old_path) |p| gpa.free(p);
    var old_cwd: [4096]u8 = undefined;
    const have_cwd = c.getcwd(&old_cwd, old_cwd.len) != null;
    _ = setenv(path_name, @ptrCast(path.items.ptr), 1);
    _ = c.chdir(cwd.ptr);
    const old = lt.pkgs.exe_name;
    lt.pkgs.slots.Tcl_FindExecutable(name.ptr);
    const found = lt.pkgs.exe_name;
    lt.pkgs.exe_name = old;
    if (have_cwd) _ = c.chdir(@ptrCast(&old_cwd));
    if (old_path) |p| _ = setenv(path_name, p.ptr, 1) else _ = unsetenv(path_name);
    var f: []const u8 = if (found) |x| std.mem.span(x) else "";
    if (root.len > 0 and std.mem.startsWith(u8, f, root)) f = f[root.len..];
    return .{ .str = try a.dupe(u8, f) };
}

const path_name = "PATH";
extern "c" fn setenv(name: [*:0]const u8, value: [*:0]const u8, overwrite: c_int) c_int;
extern "c" fn unsetenv(name: [*:0]const u8) c_int;

/// The shared state of `testmutex`: a counter, or a queue of `cap`
/// items, under one mutex of Tcl.
const MutexTest = struct {
    lock: ?*lt.threads.Mutex = null,
    not_full: ?*lt.threads.Cond = null,
    not_empty: ?*lt.threads.Cond = null,
    recursion: u32,
    iters: u32,
    yield: bool,
    counter: u64 = 0,
    queued: u32 = 0,
    timeouts: [2]u32 = .{ 0, 0 },
    const cap = 4;
    /// The longest wait on a condition, in seconds: a wait that lasts so
    /// long counts as a timeout.
    const wait_s = 10;

    fn lockAll(m: *MutexTest) void {
        for (0..m.recursion) |_| lt.threads.Tcl_MutexLock(&m.lock);
    }

    fn unlockAll(m: *MutexTest) void {
        for (0..m.recursion) |_| lt.threads.Tcl_MutexUnlock(&m.lock);
    }

    fn pause(m: *MutexTest) void {
        if (m.yield) std.Thread.yield() catch {};
    }
};

/// A thread of `testmutex`: its state and the count of its work.
const MutexWorker = struct {
    t: *MutexTest,
    kind: enum { count, enqueue, dequeue },
    done: u64 = 0,
    id: ?*anyopaque = null,

    fn run(cd: ?*anyopaque) callconv(.c) void {
        const w: *MutexWorker = @ptrCast(@alignCast(cd.?));
        const m = w.t;
        for (0..m.iters) |_| {
            m.lockAll();
            switch (w.kind) {
                .count => m.counter += 1,
                .enqueue => {
                    while (m.queued == MutexTest.cap) if (wait(m, &m.not_full)) {
                        m.timeouts[0] += 1;
                    };
                    m.queued += 1;
                    lt.threads.Tcl_ConditionNotify(&m.not_empty);
                },
                .dequeue => {
                    while (m.queued == 0) if (wait(m, &m.not_empty)) {
                        m.timeouts[1] += 1;
                    };
                    m.queued -= 1;
                    lt.threads.Tcl_ConditionNotify(&m.not_full);
                },
            }
            w.done += 1;
            m.unlockAll();
            m.pause();
        }
    }

    /// Waits on `k` with each level of the lock held. True when the wait
    /// lasted the longest wait.
    fn wait(m: *MutexTest, k: *?*lt.threads.Cond) bool {
        var t0: lt.threads.Time = undefined;
        lt.threads.Tcl_GetTime(&t0);
        var limit: lt.threads.Time = .{ .sec = MutexTest.wait_s, .usec = 0 };
        lt.threads.Tcl_ConditionWait(k, &m.lock, &limit);
        var t1: lt.threads.Time = undefined;
        lt.threads.Tcl_GetTime(&t1);
        return t1.sec - t0.sec >= MutexTest.wait_s;
    }
};

/// `testmutex lock nthreads recursion iters yield`: `nthreads` threads
/// each add 1 to a counter `iters` times, with the mutex locked
/// `recursion` times; gives the counter. `testmutex condition ...`:
/// `nthreads` threads put `iters` items each in a small queue and
/// `nthreads` threads take them, with a wait on a condition when the
/// queue is full or empty; gives {enqTotal enqPerThread enqTimeouts
/// deqTotal deqPerThread deqTimeouts}.
fn cmdMutex(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 6) return it.wrongArgs("testmutex lock|condition nthreads recursion iters yield");
    const op = try it.str(argv[1]);
    const cond = std.mem.eql(u8, op, "condition");
    if (!cond and !std.mem.eql(u8, op, "lock")) return it.fail("bad option \"{s}\": must be lock or condition", .{op});
    const n: usize = @intCast(std.math.clamp(try it.int(argv[2]), 1, 64));
    var t: MutexTest = .{
        .recursion = @intCast(std.math.clamp(try it.int(argv[3]), 1, 1000)),
        .iters = @intCast(std.math.clamp(try it.int(argv[4]), 0, 100_000_000)),
        .yield = try it.int(argv[5]) != 0,
    };
    const a = it.alloc();
    const ws = try a.alloc(MutexWorker, if (cond) 2 * n else n);
    for (ws, 0..) |*w, i| w.* = .{ .t = &t, .kind = if (!cond) .count else if (i < n) .enqueue else .dequeue };
    for (ws) |*w| if (lt.threads.Tcl_CreateThread(&w.id, &MutexWorker.run, w, 0, 1) != 0) return it.fail("can't create a thread", .{});
    for (ws) |*w| _ = lt.threads.Tcl_JoinThread(w.id, null);
    lt.threads.Tcl_MutexFinalize(&t.lock);
    lt.threads.Tcl_ConditionFinalize(&t.not_full);
    lt.threads.Tcl_ConditionFinalize(&t.not_empty);
    if (!cond) return .{ .int = @intCast(t.counter) };
    var out: [6]Value = undefined;
    for (0..2) |side| {
        const per = try a.alloc(Value, n);
        var total: u64 = 0;
        for (ws[side * n ..][0..n], per) |w, *p| {
            p.* = .{ .int = @intCast(w.done) };
            total += w.done;
        }
        out[side * 3] = .{ .int = @intCast(total) };
        out[side * 3 + 1] = try tcl.value.newList(a, per);
        out[side * 3 + 2] = .{ .int = t.timeouts[side] };
    }
    return tcl.value.newList(a, &out);
}

/// `testgetintforindex index endValue`: the index by Tcl_GetIntForIndex.
fn cmdIntForIndex(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 3) return it.wrongArgs("testgetintforindex index endValue");
    const end = try it.int(argv[2]);
    const sh = try lt.cext.shadowOf(it);
    const o = try lt.cext.toObj(it, argv[1]);
    lt.obj.incr(o);
    defer lt.obj.decr(o);
    var r: lt.abi.Size = 0;
    const rc = lt.obj.Tcl_GetIntForIndex(&sh.core, o, @intCast(end), &r);
    if (rc != 0) return finish(it, sh, rc);
    return .{ .int = @intCast(r) };
}

/// An event of `testevent`: the header of Tcl_Event, the interp, the
/// script, and the tag.
const TestEvent = extern struct {
    header: lt.notify.Event,
    ip: *@FieldType(lt.cext.Shadow, "core"),
    script: *Obj,
    tag: *Obj,
};

/// Runs the script of the event at the global level. A true result
/// takes the event out; false leaves it in the queue. An error goes to
/// the background error handler and takes the event out.
fn testEventProc(ev: *lt.notify.Event, _: c_int) callconv(.c) c_int {
    const e: *TestEvent = @ptrCast(ev);
    const TCL_EVAL_GLOBAL = 0x20000;
    const rc = lt.host.Tcl_EvalObjEx(e.ip, e.script, TCL_EVAL_GLOBAL);
    var done: c_int = 1;
    if (rc != 0) {
        lt.host.Tcl_BackgroundError(e.ip);
    } else if (lt.obj.Tcl_GetBooleanFromObj(null, lt.obj.Tcl_GetObjResult(e.ip), &done) != 0) {
        done = 1;
    }
    if (done != 0) {
        lt.obj.decr(e.script);
        lt.obj.decr(e.tag);
    }
    return done;
}

/// The test of Tcl_DeleteEvents: an event of `testevent` with the tag.
fn testEventDelete(ev: *lt.notify.Event, cd: ?*anyopaque) callconv(.c) c_int {
    if (ev.proc != &testEventProc) return 0;
    const e: *TestEvent = @ptrCast(ev);
    const tag: *Obj = @ptrCast(@alignCast(cd.?));
    if (!std.mem.eql(u8, lt.obj.text(e.tag), lt.obj.text(tag))) return 0;
    lt.obj.decr(e.script);
    lt.obj.decr(e.tag);
    return 1;
}

/// `testevent queue tag head|tail|mark script` puts an event in the
/// queue of the thread with Tcl_QueueEvent; `testevent delete tag` takes
/// the events with the tag out with Tcl_DeleteEvents.
fn cmdEvent(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("testevent subcommand ?arg ...?");
    const op = try it.str(argv[1]);
    const sh = try lt.cext.shadowOf(it);
    if (std.mem.eql(u8, op, "queue")) {
        if (argv.len != 5) return it.wrongArgs("testevent queue name position script");
        const pos_text = try it.str(argv[3]);
        const pos: c_int = if (std.mem.eql(u8, pos_text, "tail")) 0 else if (std.mem.eql(u8, pos_text, "head")) 1 else if (std.mem.eql(u8, pos_text, "mark")) 2 else return it.fail("bad position \"{s}\": must be head, mark, or tail", .{pos_text});
        const e: *TestEvent = @ptrCast(@alignCast(lt.mem.slots.Tcl_Alloc(@sizeOf(TestEvent))));
        e.* = .{ .header = .{ .proc = &testEventProc, .next = null }, .ip = &sh.core, .script = try lt.cext.toObj(it, argv[4]), .tag = try lt.cext.toObj(it, argv[2]) };
        lt.obj.incr(e.script);
        lt.obj.incr(e.tag);
        lt.notify.slots.Tcl_QueueEvent(&e.header, pos);
        return Value.empty;
    }
    if (std.mem.eql(u8, op, "delete")) {
        if (argv.len != 3) return it.wrongArgs("testevent delete name");
        const tag = try lt.cext.toObj(it, argv[2]);
        lt.obj.incr(tag);
        defer lt.obj.decr(tag);
        lt.notify.slots.Tcl_DeleteEvents(&testEventDelete, tag);
        return Value.empty;
    }
    return it.fail("bad subcommand \"{s}\": must be delete or queue", .{op});
}

const H = lt.hash;

fn wordHash(_: *H.Table, key: ?*anyopaque) callconv(.c) H.HashType {
    return @truncate(@intFromPtr(key));
}

fn wordCompare(key: ?*anyopaque, e: *H.Entry) callconv(.c) c_int {
    return @intFromBool(key == e.key.one_word);
}

/// A key type of one-word keys with the flag TCL_HASH_KEY_SYSTEM_HASH:
/// the table takes its memory from the system.
const system_hash_type: H.KeyType = .{ .version = 1, .flags = 0x2, .hash_key = wordHash, .compare_keys = wordCompare, .alloc_entry = null, .free_entry = null };

/// `testhashsystemhash count`: puts `count` keys in a table of a custom
/// key type with TCL_HASH_KEY_SYSTEM_HASH, finds each one, makes each one
/// again, and deletes each one. Gives OK, or the first difference.
fn cmdHashSystem(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2) return it.wrongArgs("testhashsystemhash count");
    const n = try it.int(argv[1]);
    if (n < 0) return it.fail("count must be >= 0", .{});
    const count: usize = @intCast(n);
    var t: H.Table = undefined;
    H.Tcl_InitCustomHashTable(&t, -1, &system_hash_type);
    defer H.Tcl_DeleteHashTable(&t);
    for (0..count) |i| {
        var new: c_int = 0;
        const e = H.Tcl_CreateHashEntry(&t, @ptrFromInt(i), &new) orelse return it.fail("no entry for key {d}", .{i});
        if (new == 0) return it.fail("key {d} is not new", .{i});
        e.client_data = @ptrFromInt(i + 1);
    }
    if (t.num_entries != count) return it.fail("{d} entries, not {d}", .{ t.num_entries, count });
    for (0..count) |i| {
        const e = H.Tcl_FindHashEntry(&t, @ptrFromInt(i)) orelse return it.fail("key {d} not found", .{i});
        if (@intFromPtr(e.client_data) != i + 1) return it.fail("wrong value of key {d}", .{i});
        var new: c_int = 1;
        if (H.Tcl_CreateHashEntry(&t, @ptrFromInt(i), &new) != e or new != 0) return it.fail("key {d} made again", .{i});
    }
    if (H.Tcl_FindHashEntry(&t, @ptrFromInt(count)) != null) return it.fail("key {d} found", .{count});
    for (0..count) |i| H.Tcl_DeleteHashEntry(H.Tcl_FindHashEntry(&t, @ptrFromInt(i)) orelse return it.fail("key {d} lost", .{i}));
    if (t.num_entries != 0) return it.fail("{d} entries after the deletes", .{t.num_entries});
    return .{ .str = "OK" };
}

/// The values that the deletion callbacks of `testdcall` gave.
threadlocal var dcall_out: std.ArrayList(i64) = .empty;

fn dcallProc(cd: ?*anyopaque, _: *lt.obj.Interp) callconv(.c) void {
    dcall_out.append(lt.cext.gpa, @intCast(@intFromPtr(cd))) catch {};
}

/// `testdcall ?n ...?`: makes an interp with Tcl_CreateInterp, and for
/// each n a deletion callback with Tcl_CallWhenDeleted; a negative n takes
/// out the callback of -n with Tcl_DontCallWhenDeleted. Deletes the
/// interp, and gives the n of each callback that ran.
fn cmdDcall(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    const sh = lt.app.slots.Tcl_CreateInterp() orelse return it.fail("can't create an interp", .{});
    const ip = &sh.core;
    for (argv[1..]) |v| {
        const n = try it.int(v);
        if (n < 0) lt.interps.Tcl_DontCallWhenDeleted(ip, &dcallProc, @ptrFromInt(@as(usize, @intCast(-n)))) else lt.interps.Tcl_CallWhenDeleted(ip, &dcallProc, @ptrFromInt(@as(usize, @intCast(n))));
    }
    dcall_out.clearRetainingCapacity();
    lt.app.slots.Tcl_DeleteInterp(sh);
    const items = try it.alloc().alloc(Value, dcall_out.items.len);
    for (dcall_out.items, items) |n, *x| x.* = .{ .int = n };
    return tcl.value.newList(it.alloc(), items);
}

/// Set by `testexitmainloop`: the main loop of `testsetmainloop` ends.
var exit_main_loop = false;

/// The main loop of `testsetmainloop`: events until `testexitmainloop`.
fn mainLoop() callconv(.c) void {
    while (!exit_main_loop) _ = lt.notify.slots.Tcl_DoOneEvent(0);
    exit_main_loop = false;
    stdoutText("Exit MainLoop\n");
}

/// Writes text to the channel `stdout` and flushes it, or to the
/// descriptor 1 when the process has no such channel.
fn stdoutText(text: []const u8) void {
    if (lt.chan.Tcl_GetStdChannel(1 << 2)) |c| {
        _ = lt.chan.Tcl_WriteChars(c, text.ptr, @intCast(text.len));
        _ = lt.chan.Tcl_Flush(c);
    } else _ = tcl.sys.write(1, text);
}

/// `testsetmainloop`: sets the main loop of Tcl_MainEx with
/// Tcl_SetMainLoop.
fn cmdSetMainLoop(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 1) return it.wrongArgs("testsetmainloop");
    lt.app.slots.Tcl_SetMainLoop(&mainLoop);
    return Value.empty;
}

/// `testexitmainloop`: ends the main loop of `testsetmainloop` after the
/// event that runs.
fn cmdExitMainLoop(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 1) return it.wrongArgs("testexitmainloop");
    exit_main_loop = true;
    return Value.empty;
}

/// `testinterpdelete path`: deletes the interp of the path, or this one
/// for an empty path, with Tcl_DeleteInterp.
fn cmdInterpDelete(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2) return it.wrongArgs("testinterpdelete path");
    const path = try it.str(argv[1]);
    if (path.len != 0) {
        _ = try it.eval(try std.fmt.allocPrint(it.alloc(), "interp delete {s}", .{try it.str(try tcl.value.newList(it.alloc(), &.{argv[1]}))}));
        return Value.empty;
    }
    lt.app.slots.Tcl_DeleteInterp(try lt.cext.shadowOf(it));
    return Value.empty;
}

/// The exit handler of `testexithandler`: shows "even N" or "odd N".
fn exitHandler(cd: ?*anyopaque) callconv(.c) void {
    const n: i64 = @intCast(@intFromPtr(cd));
    var buf: [48]u8 = undefined;
    stdoutText(std.fmt.bufPrint(&buf, "{s} {d}\n", .{ if (@mod(n, 2) == 0) "even" else "odd", n }) catch return);
}

/// `testexithandler create|delete value`: adds or takes out an exit
/// handler with Tcl_CreateExitHandler or Tcl_DeleteExitHandler.
fn cmdExitHandler(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 3) return it.wrongArgs("testexithandler create|delete value");
    const op = try it.str(argv[1]);
    const n = try it.int(argv[2]);
    if (n < 0) return it.fail("expected non-negative integer but got \"{s}\"", .{try it.str(argv[2])});
    const cd: ?*anyopaque = @ptrFromInt(@as(usize, @intCast(n)));
    if (std.mem.eql(u8, op, "create")) {
        lt.app.slots.Tcl_CreateExitHandler(&exitHandler, cd);
    } else if (std.mem.eql(u8, op, "delete")) {
        lt.app.slots.Tcl_DeleteExitHandler(&exitHandler, cd);
    } else return it.fail("bad option \"{s}\": must be create or delete", .{op});
    return Value.empty;
}

/// The init function of the `tcltest` program of the suite (`main` of
/// suite_cmds.zig): the root folder of the run, the test commands, the
/// package tcl::test, and the options of main.test. Each option
/// `-appinitproc*` of `argv` makes the init function fail, after:
/// `-appinitprocdeleteinterp` deletes the interp, `-appinitprocclosestderr`
/// closes stderr, and `-appinitprocsetrcfile FILE` sets tcl_rcFileName.
pub fn appInit(sh: *lt.cext.Shadow) callconv(.c) c_int {
    const it = sh.it;
    initRun(it) catch return 1;
    const words = it.list(it.getVarPlain("::argv") catch return 1) catch return 1;
    var i: usize = 0;
    while (i < words.len) : (i += 1) {
        const w = it.str(words[i]) catch return 1;
        if (std.mem.eql(u8, w, "-appinitprocerror")) return 1;
        if (std.mem.eql(u8, w, "-appinitprocdeleteinterp")) {
            it.result = .{ .str = "interpreter deleted during post-initialization callback" };
            lt.app.slots.Tcl_DeleteInterp(sh);
            return 1;
        }
        if (std.mem.eql(u8, w, "-appinitprocclosestderr")) {
            _ = it.eval("close stderr") catch {};
            return 1;
        }
        if (std.mem.eql(u8, w, "-appinitprocsetrcfile") and i + 1 < words.len) {
            it.setVar("::tcl_rcFileName", words[i + 1]) catch return 1;
            return 1;
        }
    }
    return 0;
}

/// The root folder and the name of the program, from the file of the
/// options of the `ztclsh` beside the program (tools/dev/suite.tcl), and
/// the commands of the suite runner.
fn initRun(it: *Interp) !void {
    const exe = try std.process.executablePathAlloc(std.Io.Threaded.global_single_threaded.io(), it.alloc());
    const dir = std.fs.path.dirname(exe) orelse ".";
    try tcl.fsroot.setRoot(it, dir);
    // The start folder is the folder of the process in the root, as the
    // suite runs its files in /tests (tools/dev/suite.tcl).
    if (comptime @import("builtin").os.tag == .windows) {
        // A root has its own current folder: no copy of the folder of
        // the process, which is a path of the host (`C:/C:/...`).
        it.fs.process = false;
        const here = try std.process.currentPathAlloc(std.Io.Threaded.global_single_threaded.io(), it.alloc());
        if (here.len > dir.len and std.ascii.startsWithIgnoreCase(here, dir) and (here[dir.len] == '\\' or here[dir.len] == '/')) {
            const rest = try it.alloc().dupe(u8, std.mem.trim(u8, here[dir.len..], "/\\"));
            std.mem.replaceScalar(u8, rest, '\\', '/');
            it.fs.cwd = rest;
        }
    } else {
        var buf: [4096]u8 = undefined;
        if (std.c.getcwd(&buf, buf.len)) |p| {
            const here = std.mem.sliceTo(p, 0);
            if (here.len > dir.len and std.mem.startsWith(u8, here, dir) and here[dir.len] == '/') {
                it.fs.cwd = try it.alloc().dupe(u8, std.mem.trim(u8, here[dir.len..], "/"));
            }
        }
    }
    it.exe_name = "/tcltest";
    try register(it);
    _ = try it.eval(
        \\package provide tcl::test [info patchlevel]
        \\set tcl_rcFileName [file join $env(HOME) .tclshrc]
    );
}
