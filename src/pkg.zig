//! The `package` command.
//!
//! It keeps the provided versions and the `ifneeded` scripts in memory.
//! It reads no files. A script loads a package with `ifneeded`, or a
//! built-in module of `modules.zig` by its name.
//!
//! The full command needs the capability `package`. A build with
//! modules also has a small `package` by default: `names`, `present`,
//! `provide`, `require`, `versions`, `vcompare`, and `vsatisfies`. It sees
//! the built-in modules and the names that a script provides, and it runs
//! no `ifneeded` script. `vcompare` and `vsatisfies` only compute a result
//! from their arguments.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("interp/interp.zig");
const value = @import("value.zig");
const Value = value.Value;
const Interp = interp.Interp;
const Cmd = interp.Cmd;
const Error = interp.Error;
const modules = @import("modules.zig");
const features = @import("features.zig");
const tcllib = @import("tcllib.zig");

pub const Pkg = struct {
    version: ?[]const u8 = null,
    /// Pairs of a version and a script, in the order of definition.
    needed: std.ArrayList([2]Value) = .empty,
    /// The version whose `ifneeded` script runs now, if one does.
    loading: ?[]const u8 = null,
    /// The file of the last `ifneeded` script, from `info script`.
    from: ?[]const u8 = null,
    /// The files of the last load, for `package files` of Tcl 9: the
    /// file of the `ifneeded` script, then each file that the load
    /// sourced, by the name that `source` got.
    files: std.ArrayList(Value) = .empty,
};

pub const State = struct {
    /// True after the first `package` call provides `Tcl`.
    tcl_provided: bool = false,
    table: std.StringArrayHashMapUnmanaged(*Pkg) = .empty,
    unknown: ?Value = null,
    prefer_latest: bool = false,
    /// One bit for each module of `modules.table` that is installed.
    installed: u64 = 0,
    /// One bit for each name of `modules.find` that `package forget` hid.
    forgotten: u64 = 0,
    /// The packages whose `ifneeded` scripts run now, the innermost last.
    loads: std.ArrayList(*Pkg) = .empty,
};

/// Adds a file that `source` reads to the files of the package that
/// loads now, if one does.
pub fn noteSource(it: *Interp, path: []const u8) Error!void {
    const loads = it.pkg.loads.items;
    if (loads.len == 0) return;
    const p = loads[loads.len - 1];
    try p.files.append(it.alloc(), .{ .str = try it.alloc().dupe(u8, path) });
}

/// `package forget NAME`.
pub fn forget(it: *Interp, name: []const u8) void {
    _ = it.pkg.table.orderedRemove(name);
    if (modules.find(name)) |f| it.pkg.forgotten |= @as(u64, 1) << @intCast(f.ordinal);
}

/// The built-in module of a name, unless `package forget` hid the name.
fn builtin(it: *Interp, name: []const u8) ?modules.Found {
    const f = modules.find(name) orelse return null;
    if (it.pkg.forgotten & (@as(u64, 1) << @intCast(f.ordinal)) != 0) return null;
    return f;
}

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

/// A version as numbers. `a` is -2 and `b` is -1 between two numbers.
fn parseVersion(a: std.mem.Allocator, s: []const u8) !?[]const i64 {
    if (s.len == 0) return null;
    var out: std.ArrayList(i64) = .empty;
    var i: usize = 0;
    var after_ab = false;
    while (true) {
        if (i >= s.len or !std.ascii.isDigit(s[i])) return null;
        var n: i64 = 0;
        while (i < s.len and std.ascii.isDigit(s[i])) : (i += 1) n = n *| 10 +| (s[i] - '0');
        try out.append(a, n);
        if (i >= s.len) return out.items;
        const c = s[i];
        if (c == '.') {
            try out.append(a, 0);
        } else if ((c == 'a' or c == 'b') and !after_ab) {
            after_ab = true;
            try out.append(a, if (c == 'a') -2 else -1);
        } else return null;
        i += 1;
    }
}

fn compare(x: []const i64, y: []const i64) i64 {
    var i: usize = 0;
    while (i < x.len or i < y.len) : (i += 1) {
        const p: i64 = if (i < x.len) x[i] else 0;
        const q: i64 = if (i < y.len) y[i] else 0;
        if (p != q) return if (p < q) -1 else 1;
    }
    return 0;
}

fn version(it: *Interp, v: Value) Error![]const i64 {
    const s = try it.str(v);
    return (try parseVersion(it.alloc(), s)) orelse it.failCode("TCL VALUE VERSION", "expected version number but got \"{s}\"", .{s});
}

fn isStable(v: []const i64) bool {
    for (v) |x| if (x < 0) return false;
    return true;
}

/// A stable bound of a requirement with "a0" added, as in Tcl: "5.0"
/// takes 5.0a0 and the betas, and a range ends before the alphas of its
/// end.
fn pad(a: std.mem.Allocator, v: []const i64) Error![]const i64 {
    if (!isStable(v)) return v;
    const out = try a.alloc(i64, v.len + 2);
    @memcpy(out[0..v.len], v);
    out[v.len] = -2;
    out[v.len + 1] = 0;
    return out;
}

/// True when the version meets one requirement: `a`, `a-`, or `a-b`.
fn meets(it: *Interp, ver: []const i64, req: []const u8) Error!bool {
    const a = it.alloc();
    if (std.mem.indexOfScalar(u8, req, '-')) |d| {
        // A bad part of a range names the part, as in Tcl.
        if (std.mem.indexOfScalarPos(u8, req, d + 1, '-') != null) return badReq(it, req);
        const lo = (try parseVersion(a, req[0..d])) orelse return badReq(it, req[0..d]);
        if (d + 1 == req.len) return compare(ver, try pad(a, lo)) >= 0;
        const hi = (try parseVersion(a, req[d + 1 ..])) orelse return badReq(it, req[d + 1 ..]);
        if (compare(lo, hi) == 0) return compare(ver, lo) == 0;
        return compare(ver, try pad(a, lo)) >= 0 and compare(ver, try pad(a, hi)) < 0;
    }
    const lo = (try parseVersion(a, req)) orelse return badReq(it, req);
    // "a" is the range from a to the next major version, both with a0.
    const hi = try pad(a, &.{lo[0] + 1});
    return compare(ver, try pad(a, lo)) >= 0 and compare(ver, hi) < 0;
}

fn badReq(it: *Interp, req: []const u8) Error {
    if (std.mem.indexOfScalar(u8, req, '-') != null) {
        return it.failCode("TCL VALUE VERSIONRANGE", "expected versionMin-versionMax but got \"{s}\"", .{req});
    }
    return it.failCode("TCL VALUE VERSION", "expected version number but got \"{s}\"", .{req});
}

fn meetsAny(it: *Interp, ver: []const i64, reqs: []const Value) Error!bool {
    if (reqs.len == 0) return true;
    for (reqs) |r| if (try meets(it, ver, try it.str(r))) return true;
    return false;
}

fn entry(it: *Interp, name: []const u8) Error!*Pkg {
    const st = &it.pkg;
    if (st.table.get(name)) |p| return p;
    const p = try it.alloc().create(Pkg);
    p.* = .{};
    try st.table.put(it.alloc(), try it.alloc().dupe(u8, name), p);
    return p;
}

fn checkReqs(it: *Interp, reqs: []const Value) Error!void {
    for (reqs) |r| {
        const s = try it.str(r);
        if (std.mem.indexOfScalar(u8, s, '-') != null) {
            _ = try meets(it, &.{0}, s);
        } else _ = try version(it, r);
    }
}

fn require(it: *Interp, name: []const u8, reqs: []const Value, exact: bool) Error!Value {
    const a = it.alloc();
    var words: []const Value = reqs;
    if (exact) {
        const r = try it.str(reqs[0]);
        words = try a.dupe(Value, &.{.{ .str = try std.fmt.allocPrint(a, "{s}-{s}", .{ r, r }) }});
    }
    var tried_unknown = false;
    var tried_lib = false;
    while (true) {
        const p = try entry(it, name);
        // A script that provides the package requires it again.
        if (p.version == null) if (p.loading) |ver| {
            var want: std.ArrayList(u8) = .empty;
            if (exact) {
                try want.print(a, " exactly {s}", .{try it.str(reqs[0])});
            } else for (reqs) |r| try want.print(a, " {s}", .{try it.str(r)});
            return it.failCode("TCL PACKAGE CIRCULARITY", "circular package dependency: attempt to provide {s} {s} requires {s}{s}", .{ name, ver, name, want.items });
        };
        if (p.version) |have| {
            if (try meetsAny(it, try version(it, .{ .str = have }), words)) return .{ .str = have };
            return it.failCode("TCL PACKAGE VERSIONCONFLICT", "version conflict for package \"{s}\": have {s}, need {s}{s}", .{ name, have, if (exact) "exactly " else "", try it.str(try value.newList(a, reqs)) });
        }
        // The best script: the highest stable version, then any.
        var best: ?[2]Value = null;
        var best_v: []const i64 = &.{};
        var best_stable = false;
        for (p.needed.items) |pair| {
            const v = try version(it, pair[0]);
            if (!try meetsAny(it, v, words)) continue;
            const stable = isStable(v) or it.pkg.prefer_latest;
            if (best == null or (stable and !best_stable) or (stable == best_stable and compare(v, best_v) > 0)) {
                best = pair;
                best_v = v;
                best_stable = stable;
            }
        }
        if (best) |b| {
            const script = try it.scriptOfValue(b[1], null);
            // The script runs at the global level and in the global
            // namespace, as in Tcl, so a `namespace eval` in it is global.
            const saved_frame = it.frame;
            const saved_ns = it.ns;
            it.frame = &it.global;
            it.setNs("");
            const saved_loading = p.loading;
            p.loading = try it.str(b[0]);
            p.files = .empty;
            if (p.from) |f| try p.files.append(a, .{ .str = f });
            try it.pkg.loads.append(a, p);
            defer {
                it.frame = saved_frame;
                it.setNs(saved_ns);
                p.loading = saved_loading;
                _ = it.pkg.loads.pop();
            }
            const had = p.version != null;
            _ = it.evalScript(script) catch |e| switch (e) {
                // `return` in the script is a bad code, and the error of
                // the script stays as it is, with the script in the trace
                // (tclPkg.c: SelectPackageFinal, 8.6 and 9.1).
                error.TclReturn => {
                    it.ret_code = .ok;
                    it.ret_level = 1;
                    it.ret_opts = &.{};
                    if (!had) p.version = null;
                    return it.failCode("TCL PACKAGE BADRESULT", "attempt to provide package {s} {s} failed: bad return code: 2", .{ name, try it.str(b[0]) });
                },
                error.TclError => {
                    // A version that the script provided before its
                    // error is not provided.
                    if (!had) p.version = null;
                    if (it.err.active) it.err.info.print(a, "\n    (\"package ifneeded {s} {s}\" script)", .{ name, try it.str(b[0]) }) catch {};
                    return e;
                },
                error.TclBreak, error.TclContinue, error.TclCustom => return it.failCode("TCL PACKAGE BADRESULT", "attempt to provide package {s} {s} failed: bad return code: {d}", .{ name, try it.str(b[0]), @as(u32, switch (e) {
                    error.TclBreak => 3,
                    error.TclContinue => 4,
                    else => it.err.custom_code,
                }) }),
                else => return e,
            };
            const now = (try entry(it, name)).version orelse
                if (it.tcl9())
                    return it.failCode("TCL PACKAGE UNPROVIDED", "attempt to provide package {s} {s} failed: no version of package {s} provided", .{ name, try it.str(b[0]), name })
                else
                    return it.failCode("TCL PACKAGE UNPROVIDED", "attempt to provide package {s} {s} failed: package {s} {s} not provided", .{ name, try it.str(b[0]), name, try it.str(b[0]) });
            if (compare(try version(it, .{ .str = now }), best_v) != 0) {
                return it.failCode("TCL PACKAGE WRONGVERSION", "attempt to provide package {s} {s} failed: package {s} {s} provided instead", .{ name, try it.str(b[0]), name, now });
            }
            return .{ .str = now };
        }
        // The library packages of `tcllib.zig` go in as `ifneeded`
        // scripts, once for each call.
        if (!tried_lib and it.capabilities & @backingInt(interp.Capability.package) != 0) {
            tried_lib = true;
            var added = false;
            for (tcllib.table) |lib| {
                if (!eql(lib.name, name)) continue;
                if (lib.mode == .tcl8 and it.tcl9()) continue;
                if (lib.mode == .tcl9 and !it.tcl9()) continue;
                const v = try version(it, .{ .str = lib.version });
                var have = false;
                for (p.needed.items) |pair| {
                    if (compare(try version(it, pair[0]), v) == 0) have = true;
                }
                if (have) continue;
                try p.needed.append(a, .{ .{ .str = lib.version }, .{ .str = lib.script } });
                added = true;
            }
            if (added) continue;
        }
        if (builtin(it, name)) |f| {
            const have = f.version();
            if (try meetsAny(it, try version(it, .{ .str = have }), words)) {
                try modules.load(it, f, &it.pkg.installed);
                (try entry(it, name)).version = have;
                return .{ .str = have };
            }
        }
        if (it.pkg.unknown != null and !tried_unknown) {
            tried_unknown = true;
            try runUnknown(it, name, if (words.len == 0) &.{.{ .str = "0-" }} else words);
            continue;
        }
        if (features.strippedPackage(name)) |f| return features.packageError(it, name, f);
        if (reqs.len == 0) return it.failCode("TCL PACKAGE UNFOUND", "can't find package {s}", .{name});
        return it.failCode("TCL PACKAGE UNFOUND", "can't find package {s} {s}{s}", .{ name, if (exact) "exactly " else "", try it.str(try value.newList(a, reqs)) });
    }
}

/// Runs the `package unknown` script as Tcl does: the script, then
/// the name and the requirements as list words, as one script at the
/// global level. A code other than ok and error is an error.
fn runUnknown(it: *Interp, name: []const u8, words: []const Value) Error!void {
    const a = it.alloc();
    var text: std.ArrayList(u8) = .empty;
    try text.appendSlice(a, try it.str(it.pkg.unknown.?));
    var args: std.ArrayList(Value) = .empty;
    try args.append(a, .{ .str = name });
    try args.appendSlice(a, words);
    try text.print(a, " {s}", .{try it.str(try value.newList(a, args.items))});
    const script = try it.compile(text.items);
    const saved_frame = it.frame;
    const saved_ns = it.ns;
    it.frame = &it.global;
    it.setNs("");
    defer {
        it.frame = saved_frame;
        it.setNs(saved_ns);
    }
    _ = it.evalScript(script) catch |e| {
        const code: u32 = switch (e) {
            error.TclError => {
                if (it.err.active) it.err.info.appendSlice(a, "\n    (\"package unknown\" script)") catch {};
                return e;
            },
            error.TclReturn => 2,
            error.TclBreak => 3,
            error.TclContinue => 4,
            error.TclCustom => it.err.custom_code,
            else => return e,
        };
        it.ret_code = .ok;
        it.ret_level = 1;
        it.ret_opts = &.{};
        return it.failCode("TCL PACKAGE BADRESULT", "bad return code: {d}", .{code});
    };
}

/// Provides the package `Tcl` once, at the patch level of the interpreter.
/// A script can forget it after that, as in Tcl.
fn provideTcl(it: *Interp) Error!void {
    if (it.pkg.tcl_provided) return;
    it.pkg.tcl_provided = true;
    // An environment variable TCL_PKG_PREFER_LATEST, of any value, makes
    // `latest` the first preference, as in Tcl.
    if (it.getVarQuiet("::env(TCL_PKG_PREFER_LATEST)") catch null) |_| it.pkg.prefer_latest = true;
    const level = it.getVar("::tcl_patchLevel") catch Value{ .str = it.tcl.patchLevel() };
    (try entry(it, "Tcl")).version = try it.alloc().dupe(u8, try it.str(level));
    // The command `zlib` has the package `zlib`. It adds no host power.
    if (comptime @import("features.zig").on("zlib")) {
        (try entry(it, "zlib")).version = try it.alloc().dupe(u8, "2.0.1");
        // Tcl 9.1 names it `tcl::zlib`.
        if (it.tcl9()) (try entry(it, "tcl::zlib")).version = try it.alloc().dupe(u8, "2.0.1");
    }
    // The capability `package` provides TclOO at its start (`provideOO`).
    if (comptime @import("features.zig").on("oo")) if (it.capabilities & @backingInt(interp.Capability.package) == 0) {
        const ver = if (it.tcl9()) "1.3.1" else "1.1.0";
        (try entry(it, "TclOO")).version = ver;
        if (it.tcl9()) (try entry(it, "tcl::oo")).version = ver else _ = it.pkg.table.orderedRemove("tcl::oo");
    };
}

/// Sets the version of the package `Tcl` again after a change of
/// `Interp.tcl`. Before the first `package` command, `provideTcl` reads
/// the new patch level itself.
pub fn retagTcl(it: *Interp) Error!void {
    if (!it.pkg.tcl_provided) return;
    it.pkg.tcl_provided = false;
    try provideTcl(it);
}

pub fn cmdPackage(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("package option ?arg ...?");
    try provideTcl(it);
    const a = it.alloc();
    const word = try it.str(argv[1]);
    // `files` is a subcommand of Tcl 9 (TIP 459).
    const names: []const []const u8 = if (it.tcl9()) &.{ "files", "forget", "ifneeded", "names", "prefer", "present", "provide", "require", "unknown", "vcompare", "versions", "vsatisfies" } else &.{ "forget", "ifneeded", "names", "prefer", "present", "provide", "require", "unknown", "vcompare", "versions", "vsatisfies" };
    var sub: []const u8 = word;
    var hits: usize = 0;
    for (names) |n| {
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
    if (hits != 1) return it.failCode("TCL LOOKUP INDEX option", "bad option \"{s}\": must be {s}forget, ifneeded, names, prefer, present, provide, require, unknown, vcompare, versions, or vsatisfies", .{ word, if (it.tcl9()) "files, " else "" });
    const args = argv[2..];
    const st = &it.pkg;
    if (eql(sub, "files")) {
        if (args.len != 1) return it.wrongArgs("package files package");
        const p = st.table.get(try it.str(args[0])) orelse return Value.empty;
        return value.newList(a, p.files.items);
    }
    if (eql(sub, "forget")) {
        for (args) |v| forget(it, try it.str(v));
        return Value.empty;
    }
    if (eql(sub, "ifneeded")) {
        if (args.len != 2 and args.len != 3) return it.wrongArgs("package ifneeded package version ?script?");
        _ = try version(it, args[1]);
        const name = try it.str(args[0]);
        const ver = try version(it, args[1]);
        if (args.len == 2) {
            const p = st.table.get(name) orelse return Value.empty;
            for (p.needed.items) |pair| {
                if (compare(try version(it, pair[0]), ver) == 0) return pair[1];
            }
            return Value.empty;
        }
        const p = try entry(it, name);
        if (it.script_name.len > 0) p.from = try a.dupe(u8, it.script_name);
        for (p.needed.items) |*pair| {
            if (compare(try version(it, pair[0]), ver) == 0) {
                pair[1] = args[2];
                return Value.empty;
            }
        }
        try p.needed.append(a, .{ args[1], args[2] });
        return Value.empty;
    }
    if (eql(sub, "names")) {
        if (args.len != 0) return it.wrongArgs("package names");
        var out: std.ArrayList(Value) = .empty;
        for (st.table.keys(), st.table.values()) |k, p| {
            if (p.version != null or p.needed.items.len > 0) try out.append(a, .{ .str = k });
        }
        try modules.eachName(NameList{ .it = it, .out = &out }, NameList.add);
        return value.wrapList(a, out.items);
    }
    if (eql(sub, "prefer")) {
        if (args.len > 1) return it.wrongArgs("package prefer ?latest|stable?");
        if (args.len == 1) {
            const m = try it.str(args[0]);
            if (eql(m, "latest")) {
                st.prefer_latest = true;
            } else if (eql(m, "stable")) {
                // The preference does not go back from latest, as in Tcl.
            } else return it.failCode("TCL LOOKUP INDEX preference", "bad preference \"{s}\": must be latest or stable", .{m});
        }
        return .{ .str = if (st.prefer_latest) "latest" else "stable" };
    }
    if (eql(sub, "provide")) {
        if (args.len != 1 and args.len != 2) return it.wrongArgs("package provide package ?version?");
        const name = try it.str(args[0]);
        if (args.len == 1) {
            const p = st.table.get(name) orelse return Value.empty;
            return .{ .str = p.version orelse "" };
        }
        const ver = try version(it, args[1]);
        const p = try entry(it, name);
        if (p.version) |have| {
            if (compare(try version(it, .{ .str = have }), ver) != 0) {
                return it.failCode("TCL PACKAGE VERSIONCONFLICT", "conflicting versions provided for package \"{s}\": {s}, then {s}", .{ name, have, try it.str(args[1]) });
            }
            return Value.empty;
        }
        p.version = try a.dupe(u8, try it.str(args[1]));
        return Value.empty;
    }
    if (eql(sub, "present") or eql(sub, "require")) {
        const usage = if (eql(sub, "present")) "package present ?-exact? package ?requirement ...?" else "package require ?-exact? package ?requirement ...?";
        var rest = args;
        var exact = false;
        if (rest.len > 0 and eql(try it.str(rest[0]), "-exact")) {
            exact = true;
            rest = rest[1..];
        }
        if (rest.len == 0 or (exact and rest.len != 2)) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s}\"", .{usage});
        const name = try it.str(rest[0]);
        const reqs = rest[1..];
        try checkReqs(it, reqs);
        if (eql(sub, "require")) return require(it, name, reqs, exact);
        const p = st.table.get(name);
        if (p == null or p.?.version == null) {
            if (reqs.len == 0) return it.failCode("TCL PACKAGE UNFOUND", "package {s} is not present", .{name});
            return it.failCode("TCL PACKAGE UNFOUND", "package {s} {s} is not present", .{ name, try it.str(try value.newList(a, reqs)) });
        }
        const have = p.?.version.?;
        var words = reqs;
        if (exact) {
            const r = try it.str(reqs[0]);
            words = try a.dupe(Value, &.{.{ .str = try std.fmt.allocPrint(a, "{s}-{s}", .{ r, r }) }});
        }
        if (!try meetsAny(it, try version(it, .{ .str = have }), words)) {
            return it.failCode("TCL PACKAGE VERSIONCONFLICT", "version conflict for package \"{s}\": have {s}, need {s}{s}", .{ name, have, if (exact) "exactly " else "", try it.str(try value.newList(a, reqs)) });
        }
        return .{ .str = have };
    }
    if (eql(sub, "unknown")) {
        if (args.len > 1) return it.wrongArgs("package unknown ?command?");
        if (args.len == 0) return st.unknown orelse Value.empty;
        st.unknown = if ((try it.str(args[0])).len == 0) null else args[0];
        return Value.empty;
    }
    if (eql(sub, "vcompare")) {
        if (args.len != 2) return it.wrongArgs("package vcompare version1 version2");
        return .{ .int = compare(try version(it, args[0]), try version(it, args[1])) };
    }
    if (eql(sub, "versions")) {
        if (args.len != 1) return it.wrongArgs("package versions package");
        var out: std.ArrayList(Value) = .empty;
        const name = try it.str(args[0]);
        if (st.table.get(name)) |p| for (p.needed.items) |pair| try out.append(a, pair[0]);
        if (builtin(it, name)) |f| {
            const have = try version(it, .{ .str = f.version() });
            for (out.items) |v| {
                if (compare(try version(it, v), have) == 0) break;
            } else try out.append(a, .{ .str = f.version() });
        }
        return value.wrapList(a, out.items);
    }
    // vsatisfies
    if (args.len < 2) return it.wrongArgs("package vsatisfies version ?requirement ...?");
    const ver = try version(it, args[0]);
    try checkReqs(it, args[1..]);
    return .{ .int = @intFromBool(try meetsAny(it, ver, args[1..])) };
}

/// Adds each name of a built-in module that the table does not list.
const NameList = struct {
    it: *Interp,
    out: *std.ArrayList(Value),

    fn add(self: NameList, name: []const u8) Error!void {
        if (self.it.pkg.table.get(name)) |p| {
            if (p.version != null or p.needed.items.len > 0) return;
        }
        if (builtin(self.it, name) == null) return;
        try self.out.append(self.it.alloc(), .{ .str = name });
    }
};

/// Registers the small `package` when the build has modules.
pub fn registerBuiltin(it: *Interp) std.mem.Allocator.Error!void {
    if (comptime modules.table.len == 0) return;
    try it.register("package", cmdPackageSmall);
}

/// True for the small `package` of `registerBuiltin`.
pub fn isSmall(c: *const interp.Command) bool {
    return c.impl == .native and c.impl.native == &cmdPackageSmall;
}

/// `::tcl::LibraryScript`: the text of src/library.tcl, which the Safe
/// Base runs in a safe child as Tcl sources init.tcl there.
pub fn cmdLibraryScript(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 1) return it.wrongArgs("tcl::LibraryScript");
    return .{ .str = @embedFile("library.tcl") };
}

/// The small `package`: the subcommands of the full command that see
/// only the built-in modules and the provided names, and the two that
/// compare version numbers.
fn cmdPackageSmall(it: *Interp, argv: []const Value, cmd: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("package option ?arg ...?");
    const word = try it.str(argv[1]);
    const names = [_][]const u8{ "names", "present", "provide", "require", "vcompare", "versions", "vsatisfies" };
    var sub: ?[]const u8 = null;
    var hits: usize = 0;
    for (names) |n| {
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
    if (hits != 1) return it.failCode("TCL LOOKUP INDEX option", "bad option \"{s}\": must be names, present, provide, require, vcompare, versions, or vsatisfies", .{word});
    const words = try it.alloc().dupe(Value, argv);
    words[1] = .{ .str = sub.? };
    return cmdPackage(it, words, cmd);
}

/// The hint of the `ztcl` program for the error `msg` of a script that
/// needs the package Tk, or null. ztcl has no Tk. The `ztk` program has
/// it.
pub fn hintTk(msg: []const u8) ?[]const u8 {
    const lead = "can't find package Tk";
    if (!std.mem.startsWith(u8, msg, lead)) return null;
    if (msg.len > lead.len and msg[lead.len] != ' ') return null;
    return "ztcl has no Tk: run the script with ztk";
}

test "hintTk names ztk for a missing package Tk" {
    try std.testing.expectEqualStrings("ztcl has no Tk: run the script with ztk", hintTk("can't find package Tk").?);
    try std.testing.expect(hintTk("can't find package Tk 8.6") != null);
    try std.testing.expect(hintTk("can't find package Tktable") == null);
    try std.testing.expect(hintTk("can't find package http") == null);
}

/// `load ?-global? ?-lazy? ?--? fileName ?packageName? ?interp?` of an
/// interpreter with no loader of C packages (a build with no `-Dcext`,
/// or no capability `cext`). It checks its words as Tcl does: options
/// come only before the last word, as in Tcl_LoadObjCmd. No package is
/// static, so a load by name fails, and a load of a file fails with the
/// reason. The loader of `cext/cext.zig` takes the place of this command.
pub fn cmdLoad(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    // Tcl 9.1 calls the package name a prefix (Tcl_LoadObjCmd, generic/tclLoad.c).

    var i: usize = 1;
    while (i + 1 < argv.len) : (i += 1) {
        const s = try it.str(argv[i]);
        if (s.len == 0 or s[0] != '-') break;
        if (eql(s, "--")) {
            i += 1;
            break;
        }
        if (!eql(s, "-global") and !eql(s, "-lazy")) return it.failCode(try std.fmt.allocPrint(it.alloc(), "TCL LOOKUP INDEX option {s}", .{s}), "bad option \"{s}\": must be -global, -lazy, or --", .{s});
    }
    const rest = argv[i..];
    if (rest.len < 1 or rest.len > 3) {
        if (it.tcl9()) return it.wrongArgs("load ?-global? ?-lazy? ?--? fileName ?prefix? ?interp?");
        return it.wrongArgs("load ?-global? ?-lazy? ?--? fileName ?packageName? ?interp?");
    }
    const file = try it.str(rest[0]);
    const name = if (rest.len >= 2) try it.str(rest[1]) else "";
    if (rest.len == 3 and (try it.str(rest[2])).len != 0) {
        if (comptime @import("features.zig").on("interp")) {
            _ = try @import("child.zig").resolve(it, rest[2]);
        } else return it.failCode(try std.fmt.allocPrint(it.alloc(), "TCL LOOKUP INTERP {s}", .{try it.str(rest[2])}), "could not find interpreter \"{s}\"", .{try it.str(rest[2])});
    }
    if (try loadStatic(it, file, name)) return Value.empty;
    if (it.tcl9()) {
        if (file.len == 0 and name.len == 0) return it.failCode("TCL OPERATION LOAD NOLIBRARY", "must specify either file name or prefix", .{});
        if (file.len == 0) return it.failCode("TCL OPERATION LOAD NOTSTATIC", "no library with prefix \"{s}\" is loaded statically", .{name});
        if (name.len == 0 and guessName(file).len == 0) return it.failCode("TCL OPERATION LOAD WHATLIBRARY", "cannot figure out prefix for {s}", .{file});
        return it.fail("couldn't load file \"{s}\": this ztcl has no loader of C packages", .{file});
    }
    if (file.len == 0 and name.len == 0) return it.failCode("TCL OPERATION LOAD NOLIBRARY", "must specify either file name or package name", .{});
    if (file.len == 0) return it.failCode("TCL OPERATION LOAD NOTSTATIC", "package \"{s}\" isn't loaded statically", .{name});
    if (name.len == 0 and guessName(file).len == 0) return it.failCode("TCL OPERATION LOAD WHATPACKAGE", "couldn't figure out package name for {s}", .{file});
    return it.fail("couldn't load file \"{s}\": this ztcl has no loader of C packages", .{file});
}

/// `load {} Dde`: the static package `Dde` of `dde.zig`, on Windows with
/// the capability `dde` (a hidden one in a safe child). True when the
/// load made it.
pub fn loadStatic(it: *Interp, file: []const u8, name: []const u8) Error!bool {
    const dde = @import("dde.zig");
    if (comptime !dde.supported) return false;
    if (file.len != 0 or !std.ascii.eqlIgnoreCase(name, "dde")) return false;
    const bit = @backingInt(interp.Capability.dde);
    if ((it.capabilities | it.hidden_caps) & bit == 0) return false;
    if (!it.dde_loaded) try dde.install(it);
    return true;
}

/// The name of the package of a file, as Tcl guesses it: the tail of
/// the path less a "lib" at its start, up to the first character that
/// is not a letter or `_`.
fn guessName(file: []const u8) []const u8 {
    var tail = file[if (std.mem.lastIndexOfAny(u8, file, "/\\")) |k| k + 1 else 0..];
    if (std.mem.startsWith(u8, tail, "lib")) tail = tail[3..];
    var n: usize = 0;
    while (n < tail.len and (std.ascii.isAlphabetic(tail[n]) or tail[n] == '_')) n += 1;
    return tail[0..n];
}

/// `unload ?-switch ...? fileName ?packageName? ?interp?`. ztcl unloads
/// no library: a package of ztcl is a script or a built-in module, and
/// a C package of `load` stays in the process. So the command checks
/// its words as Tcl does and reports that no such library was loaded,
/// or nothing with `-nocomplain`.
pub fn cmdUnload(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    var complain = true;
    var i: usize = 1;
    while (i < argv.len) : (i += 1) {
        const s = try it.str(argv[i]);
        if (s.len == 0 or s[0] != '-') break;
        if (eql(s, "-nocomplain")) {
            complain = false;
        } else if (eql(s, "-keeplibrary")) {} else if (eql(s, "--")) {
            i += 1;
            break;
        } else return it.failCode(try std.fmt.allocPrint(it.alloc(), "TCL LOOKUP INDEX option {s}", .{s}), "bad option \"{s}\": must be -nocomplain, -keeplibrary, or --", .{s});
    }
    const rest = argv[i..];
    if (rest.len < 1 or rest.len > 3) {
        if (it.tcl9()) return it.wrongArgs("unload ?-switch ...? fileName ?prefix? ?interp?");
        return it.wrongArgs("unload ?-switch ...? fileName ?packageName? ?interp?");
    }
    const file = try it.str(rest[0]);
    const name = if (rest.len >= 2) try it.str(rest[1]) else "";
    if (rest.len == 3) {
        if (comptime @import("features.zig").on("interp")) {
            _ = try @import("child.zig").resolve(it, rest[2]);
        } else return it.failCode(try std.fmt.allocPrint(it.alloc(), "TCL LOOKUP INTERP {s}", .{try it.str(rest[2])}), "could not find interpreter \"{s}\"", .{try it.str(rest[2])});
    }
    if (file.len == 0 and name.len == 0) {
        if (it.tcl9()) return it.failCode("TCL OPERATION UNLOAD NOLIBRARY", "must specify either file name or prefix", .{});
        return it.failCode("TCL OPERATION UNLOAD NOLIBRARY", "must specify either file name or package name", .{});
    }
    if (!complain) return Value.empty;
    if (file.len == 0 and it.tcl9()) return it.failCode("TCL OPERATION UNLOAD STATIC", "library with prefix \"{s}\" is loaded statically and cannot be unloaded", .{name});
    if (file.len == 0) return it.failCode("TCL OPERATION UNLOAD STATIC", "package \"{s}\" is loaded statically and cannot be unloaded", .{name});
    return it.failCode("TCL OPERATION UNLOAD NEVERLOADED", "file \"{s}\" has never been loaded", .{file});
}
