// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause

//! The command `source`: the text of a script file, and its run.

const std = @import("std");
const interp = @import("interp/interp.zig");
const value = @import("value.zig");
const enc = @import("enc.zig");
const fsroot = @import("fsroot.zig");
const sys = @import("sys.zig");
const vfs = @import("vfs.zig");
const Value = value.Value;
const Interp = interp.Interp;
const Cmd = interp.Cmd;
const Error = interp.Error;

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

pub fn cmdSource(it: *Interp, argv: []const Value, cmd: ?*Cmd) Error!Value {
    if (argv.len != 2 and argv.len != 4) return it.wrongArgs("source ?-encoding name? fileName");
    it.next_site = cmd;
    const a = it.alloc();
    var e_name: []const u8 = "utf-8";
    if (argv.len == 4) {
        const o = try it.str(argv[1]);
        if (!eql(o, "-encoding")) return it.failWord("TCL LOOKUP INDEX option", o, "bad option \"{s}\": must be -encoding", .{o});
        e_name = try it.str(argv[2]);
        // An empty name is the binary encoding, as in tclsh.
        if (e_name.len == 0) e_name = "binary";
    }
    const path = try it.str(argv[argv.len - 1]);
    if (try vfs.gate(it, path, .channels, "couldn't read file")) |h| return sourceText(it, argv, path, try sourceDecode(it, e_name, try vfs.read(it, h, "couldn't read file", path)));
    try fsroot.noUser(it, path);
    const rel = (try fsroot.normal(it, path)) orelse return it.failCode("POSIX EACCES {permission denied}", "couldn't read file \"{s}\": permission denied", .{path});
    const fd = switch (try fsroot.openRel(it, rel, .{}, 0)) {
        .fd => |x| x,
        .err => |e| return fsroot.posixError(it, e, try std.fmt.allocPrint(a, "couldn't read file \"{s}\": ", .{path})),
    };
    defer sys.close(fd);
    var text: std.ArrayList(u8) = .empty;
    while (true) {
        try text.ensureUnusedCapacity(a, 16384);
        const room = text.unusedCapacitySlice();
        const got = switch (sys.readFile(fd, room)) {
            .n => |x| x,
            .err => |e| return fsroot.posixError(it, e, try std.fmt.allocPrint(a, "couldn't read file \"{s}\": ", .{path})),
        };
        if (got == 0) break;
        text.items.len += got;
        try it.checkMem();
    }
    return sourceText(it, argv, path, try sourceDecode(it, e_name, text.items));
}

/// `source` of a script of the payload, for the start of a program with no
/// channels in its build (ztcl#1388). The command goes before the script
/// runs, so `source` in the script gives the error of a dropped command.
pub fn startSource(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    const path = try it.str(argv[1]);
    const h = (try vfs.gate(it, path, .channels, "couldn't read file")) orelse return it.fail("couldn't read file \"{s}\"", .{path});
    const text = try sourceDecode(it, "utf-8", try vfs.read(it, h, "couldn't read file", path));
    _ = try it.eval("::rename ::source {}");
    return sourceText(it, argv, path, text);
}

/// The text of the bytes of a script file in the encoding `name`.
fn sourceDecode(it: *Interp, name: []const u8, raw: []const u8) Error![]const u8 {
    return Interp.scriptLines(it.alloc(), try sourceBytes(it, name, raw));
}

/// The text of the bytes before the change of the line ends.
fn sourceBytes(it: *Interp, name: []const u8, raw: []const u8) Error![]const u8 {
    if (eql(name, "utf-8") or eql(name, "identity")) return raw;
    const a = it.alloc();
    var out: std.ArrayList(u8) = .empty;
    if (eql(name, "binary") or eql(name, "iso8859-1")) {
        for (raw) |b| try value.appendCodepoint(a, &out, b);
        return out.items;
    }
    const e = (try enc.forChannel(it, name)) orelse return it.failWord("TCL LOOKUP ENCODING", name, "unknown encoding \"{s}\"", .{name});
    var st: enc.State = .{};
    _ = try enc.toUtf(it, e, &st, raw, true, std.math.maxInt(usize), &out);
    return out.items;
}

/// Runs the text of the file `path` as `source` does. In a direct call of
/// a precise build the script runs in the clean chain (`Interp.evalBody`):
/// the frame keeps the text, the compiled script, and the old script name
/// across the run, so each of them goes in the `keep` list.
fn sourceText(it: *Interp, argv: []const Value, path: []const u8, text: []const u8) Error!Value {
    const a = it.alloc();
    // The ^Z character ends a script, and a byte order mark at the start
    // is not part of it.
    var body = text;
    if (std.mem.startsWith(u8, body, "\xEF\xBB\xBF")) body = body[3..];
    if (std.mem.indexOfScalar(u8, body, 26)) |k| body = body[0..k];
    const saved = it.script_name;
    it.script_name = try a.dupe(u8, path);
    defer it.script_name = saved;
    try @import("pkg.zig").noteSource(it, path);
    // The `ztcl` program as tclsh names the main file in ::tcl::tclshSource.
    // The first `source` of it at level 0 is the main one and takes the
    // name away, so a nested `source` of the same path passes a break
    // as Tcl does.
    var main_file = false;
    if (it.frame.level == 0) if (it.getVarPlain("::tcl::tclshSource")) |v| {
        if (eql(try it.str(v), path)) {
            main_file = true;
            _ = try it.unsetVar("::tcl::tclshSource");
        }
    } else |_| {};
    const script = try it.compile(body);
    Interp.markFile(script);
    const keep = [_]usize{ @intFromPtr(script), @intFromPtr(text.ptr), @intFromPtr(saved.ptr) };
    return it.evalBody(script, argv, &keep) catch |e0| {
        var e = e0;
        // The loop of the `ztcl` program as tclsh sources the script at
        // level 0: a break, a continue, or a return code there is an
        // error with a trace, as in Tcl_EvalFile (generic/tclBasic.c). A
        // `source` of the same file in a proc passes the code on.
        if (main_file and (e == error.TclBreak or e == error.TclContinue or e == error.TclCustom or e == error.TclReturn)) {
            if (e != error.TclReturn or it.ret_level > 1 or (it.ret_code != .ok and it.ret_code != .@"error")) e = it.unexpectedCode(e);
        }
        // A return in the file ends it, and its -code and -level apply
        // as at the end of a proc body, as TclUpdateReturnInfo of Tcl.
        if (e == error.TclReturn) {
            if (it.ret_level > 1) {
                it.ret_level -= 1;
                return error.TclReturn;
            }
            const code = it.ret_code;
            it.ret_code = .ok;
            if (code == .ok) it.ok_opts = it.ret_opts else it.code_opts = it.ret_opts;
            if (code == .@"error") it.giveOpts(it.ret_opts);
            it.ret_opts = &.{};
            switch (code) {
                .ok => return it.result,
                .@"error" => {
                    // A given -errorinfo ends at the file: the call logs
                    // a line, as at the end of a proc.
                    if (it.err.active) {
                        it.err.skip_info = false;
                        it.endEvaluation();
                    }
                    return error.TclError;
                },
                .@"break" => return error.TclBreak,
                .@"continue" => return error.TclContinue,
                .@"return" => return error.TclReturn,
                else => {
                    it.err.custom_code = @backingInt(code);
                    return error.TclCustom;
                },
            }
        }
        if (e == error.TclError and it.err.active) {
            it.err.info.print(a, "\n    (file \"{s}\" line {d})", .{ path, it.err.proc_line }) catch {};
        }
        // A line of this file is not a line of the file around it.
        it.err.file_line = 0;
        return e;
    };
}
