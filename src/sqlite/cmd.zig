//! The `sqlite3` command (ztcl#1218, task 40): the Tcl API of the binding
//! of SQLite, as its manual page describes it, written again in Zig.
//!
//! `sqlite3 db FILE ?options?` opens a connection and makes the command
//! `db`. Each method of `db` enters the allocator of the interpreter
//! (`alloc.enter`), so the memory of SQLite counts in the memory limit.
//!
//! The algorithm of `db eval`: the SQL text can hold many statements. For
//! each one, the cache of the connection gives a prepared statement whose
//! SQL is the start of the rest of the text, or SQLite prepares a new one
//! and gives the tail. A `$name`, `:name`, or `@name` parameter binds the
//! Tcl variable `name` (`@name` as a BLOB), never text put into SQL. Each
//! row gives its columns to the result list, to the variables of the
//! columns, or to an array, and then the body runs, with `break` and
//! `continue` as in a loop. A statement in use by an outer `eval` is busy,
//! so a nested `eval` of the same SQL prepares its own.
//!
//! The compute limit: a progress handler of SQLite runs each 1000 steps
//! of its virtual machine and pays one compute unit. At the limit, the
//! handler stops the query, and the script gets the compute limit error.
//! A `db progress N script` of the script runs on the same handler.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const sqlite = @import("sqlite.zig");
const c = sqlite.c;
const interp = @import("../interp/interp.zig");
const Interp = interp.Interp;
const Value = interp.Value;
const Error = interp.Error;
const Cmd = interp.Cmd;
const value_mod = @import("../value.zig");
const expr = @import("../expr.zig");

/// The steps of the virtual machine of SQLite for one compute unit.
const steps_per_unit = 1000;

/// The connections of an interpreter, for `closeAll`.
const State = struct {
    dbs: std.ArrayList(*Db) = .empty,
};

const Cached = struct {
    sql: []u8,
    stmt: *c.sqlite3_stmt,
    busy: bool = false,
};

const Db = struct {
    it: *Interp,
    name: []u8,
    db: *c.sqlite3,
    cache: std.ArrayList(Cached) = .empty,
    cache_max: usize = 10,
    null_text: []u8 = &.{},
    progress_script: ?[]u8 = null,
    progress_steps: c_int = steps_per_unit,
    /// True when the progress handler stopped a query at the compute limit.
    limit_hit: bool = false,
    /// True when the progress script stopped a query.
    progress_stop: bool = false,

    fn gpa(d: *Db) std.mem.Allocator {
        return d.it.heap.backing;
    }
};

pub fn register(it: *Interp) std.mem.Allocator.Error!void {
    try it.register("sqlite3", cmdSqlite3);
    _ = it.eval("if {[llength [info commands package]]} {package provide sqlite3 [sqlite3 -version]}") catch {};
}

/// Closes each connection of `it`: the end of the interpreter.
pub fn closeAll(it: *Interp) void {
    const s: *State = @ptrCast(@alignCast(it.sqlite_state orelse return));
    const gpa = it.heap.backing;
    const was = sqlite.alloc.enter(it);
    defer sqlite.alloc.leave(was);
    for (s.dbs.items) |d| freeDb(d);
    s.dbs.deinit(gpa);
    gpa.destroy(s);
    it.sqlite_state = null;
}

fn state(it: *Interp) std.mem.Allocator.Error!*State {
    if (it.sqlite_state) |p| return @ptrCast(@alignCast(p));
    const s = try it.heap.backing.create(State);
    s.* = .{};
    it.sqlite_state = s;
    return s;
}

fn freeDb(d: *Db) void {
    const gpa = d.gpa();
    for (d.cache.items) |e| {
        _ = c.sqlite3_finalize(e.stmt);
        gpa.free(e.sql);
    }
    d.cache.deinit(gpa);
    _ = c.sqlite3_close_v2(d.db);
    gpa.free(d.name);
    gpa.free(d.null_text);
    if (d.progress_script) |p| gpa.free(p);
    gpa.destroy(d);
}

/// The delete of the command `db`: `db close` or `rename db {}`.
fn dbGone(it: *Interp, cmd: *interp.Command) void {
    const d: *Db = @ptrCast(@alignCast(cmd.ctx orelse return));
    const s: *State = @ptrCast(@alignCast(it.sqlite_state orelse return));
    for (s.dbs.items, 0..) |x, i| if (x == d) {
        _ = s.dbs.swapRemove(i);
        break;
    };
    const was = sqlite.alloc.enter(it);
    defer sqlite.alloc.leave(was);
    freeDb(d);
}

fn bool01(it: *Interp, v: Value) Error!bool {
    return expr.truthy(it, v);
}

/// `sqlite3 -version`, or `sqlite3 db FILE ?-readonly B? ?-create B?
/// ?-vfs NAME? ?-nomutex B? ?-fullmutex B? ?-uri B?`.
fn cmdSqlite3(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len == 2 and std.mem.eql(u8, try it.str(argv[1]), "-version")) {
        return .{ .str = std.mem.span(c.sqlite3_libversion()) };
    }
    if (argv.len < 2 or argv.len % 2 != 1 and argv.len < 3) return it.wrongArgs("sqlite3 HANDLE ?FILENAME? ?-readonly BOOLEAN? ?-create BOOLEAN? ?-vfs VFSNAME?");
    if (!sqlite.init()) return it.fail("sqlite3: SQLite did not start", .{});
    const name = try it.str(argv[1]);
    const file = if (argv.len >= 3) try it.str(argv[2]) else "";
    var flags: c_int = c.OPEN_READWRITE | c.OPEN_CREATE;
    var i: usize = 3;
    while (i < argv.len) : (i += 2) {
        if (i + 1 >= argv.len) return it.wrongArgs("sqlite3 HANDLE ?FILENAME? ?-readonly BOOLEAN? ?-create BOOLEAN? ?-vfs VFSNAME?");
        const opt = try it.str(argv[i]);
        const on = bool01(it, argv[i + 1]);
        if (std.mem.eql(u8, opt, "-readonly")) {
            if (try on) flags = (flags & ~@as(c_int, c.OPEN_READWRITE | c.OPEN_CREATE)) | c.OPEN_READONLY;
        } else if (std.mem.eql(u8, opt, "-create")) {
            if (!try on) flags &= ~@as(c_int, c.OPEN_CREATE);
        } else if (std.mem.eql(u8, opt, "-vfs") or std.mem.eql(u8, opt, "-nomutex") or std.mem.eql(u8, opt, "-fullmutex") or std.mem.eql(u8, opt, "-uri")) {
            // One VFS (vfs.zig), and one thread for each connection.
        } else return it.fail("unknown option: {s}", .{opt});
    }
    const was = sqlite.alloc.enter(it);
    defer sqlite.alloc.leave(was);
    const path = try it.alloc().dupeSentinel(u8, if (file.len == 0) "" else file, 0);
    var raw: ?*c.sqlite3 = null;
    const rc = c.sqlite3_open_v2(path.ptr, &raw, flags, null);
    if (rc != c.OK) {
        const msg = if (raw) |h| std.mem.span(c.sqlite3_errmsg(h)) else "out of memory";
        defer if (raw) |h| {
            _ = c.sqlite3_close_v2(h);
        };
        const text = try it.alloc().dupe(u8, msg);
        return it.fail("{s}", .{text});
    }
    const h = raw.?;
    const gpa = it.heap.backing;
    // The list of the interpreter owns the database from the end of this
    // block.
    const d = own: {
        errdefer _ = c.sqlite3_close_v2(h);
        const s = try state(it);
        const d = try gpa.create(Db);
        errdefer gpa.destroy(d);
        const own_name = try gpa.dupe(u8, name);
        errdefer gpa.free(own_name);
        d.* = .{ .it = it, .name = own_name, .db = h };
        try s.dbs.append(gpa, d);
        break :own d;
    };
    // The limits of the design: no SQL text over 1 MB, no more than 2000
    // columns, an expression depth of 1000, and no ATTACH without `file`.
    _ = c.sqlite3_limit(h, c.LIMIT_SQL_LENGTH, 1_000_000);
    _ = c.sqlite3_limit(h, c.LIMIT_COLUMN, 2000);
    _ = c.sqlite3_limit(h, c.LIMIT_EXPR_DEPTH, 1000);
    if (it.capabilities & @backingInt(interp.Capability.file) == 0) _ = c.sqlite3_limit(h, c.LIMIT_ATTACHED, 0);
    c.sqlite3_progress_handler(h, steps_per_unit, progress, d);
    // A second `sqlite3` of the same name closes the first, as in Tcl.
    if (it.findCommand(name) != null) _ = it.callWords(&.{ .{ .str = "rename" }, .{ .str = name }, .{ .str = "" } }) catch {};
    const full = try it.qualify(name);
    const a = it.alloc();
    const cmd = try a.create(interp.Command);
    cmd.* = .{ .name = full, .impl = .{ .native = dbCmd }, .ctx = d, .on_delete = dbGone };
    try it.commands.put(a, full, cmd);
    it.epoch += 1;
    return Value.empty;
}

/// The progress handler: one compute unit for each `progress_steps`
/// steps, and the progress script of `db progress`.
fn progress(ctx: ?*anyopaque) callconv(.c) c_int {
    const d: *Db = @ptrCast(@alignCast(ctx.?));
    const it = d.it;
    const units: u64 = @max(1, @as(u64, @intCast(d.progress_steps)) / steps_per_unit);
    if (it.compute_limit < units) {
        it.compute_limit = 0;
        d.limit_hit = true;
        return 1;
    }
    it.compute_limit -= units;
    if (d.progress_script) |script| {
        const r = it.eval(script) catch {
            d.progress_stop = true;
            return 1;
        };
        const stop = expr.truthy(it, r) catch false;
        if (stop) d.progress_stop = true;
        return @intFromBool(stop);
    }
    return 0;
}

const methods = "authorizer, backup, busy, cache, changes, close, collate, collation_needed, commit_hook, complete, config, copy, deserialize, enable_load_extension, errorcode, erroroffset, eval, exists, function, incrblob, interrupt, last_insert_rowid, nullvalue, onecolumn, preupdate, profile, progress, restore, rollback_hook, serialize, status, timeout, total_changes, trace, trace_v2, transaction, unlock_notify, update_hook, version, or wal_hook";

fn dbCmd(it: *Interp, argv: []const Value, site: ?*Cmd) Error!Value {
    const self = it.findCommand(try it.str(argv[0])) orelse return it.fail("invalid command name", .{});
    const d: *Db = @ptrCast(@alignCast(self.ctx.?));
    if (argv.len < 2) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s} SUBCOMMAND ...\"", .{try it.str(argv[0])});
    const sub = try it.str(argv[1]);
    const was = sqlite.alloc.enter(it);
    defer sqlite.alloc.leave(was);
    const eq = std.mem.eql;
    if (eq(u8, sub, "eval")) {
        if (argv.len < 3 or argv.len > 5) return usage(it, argv, "eval SQL ?ARRAY-NAME? ?SCRIPT?");
        if (argv.len == 3) return runSql(d, try it.str(argv[2]), .list, null, null, argv, site);
        const arr: ?[]const u8 = if (argv.len == 5) try it.str(argv[3]) else null;
        return runSql(d, try it.str(argv[2]), .body, arr, argv.len - 1, argv, site);
    }
    if (eq(u8, sub, "onecolumn")) {
        if (argv.len != 3) return usage(it, argv, "onecolumn SQL");
        return runSql(d, try it.str(argv[2]), .one, null, null, argv, site);
    }
    if (eq(u8, sub, "exists")) {
        if (argv.len != 3) return usage(it, argv, "exists SQL");
        return runSql(d, try it.str(argv[2]), .exists, null, null, argv, site);
    }
    if (eq(u8, sub, "transaction")) return transaction(d, argv, site);
    inline for (.{ "changes", "total_changes", "last_insert_rowid", "errorcode", "version", "interrupt", "close" }) |m| {
        if (eq(u8, sub, m) and argv.len != 2) return usage(it, argv, m);
    }
    if (eq(u8, sub, "changes")) return .{ .int = c.sqlite3_changes64(d.db) };
    if (eq(u8, sub, "total_changes")) return .{ .int = c.sqlite3_total_changes64(d.db) };
    if (eq(u8, sub, "last_insert_rowid")) return .{ .int = c.sqlite3_last_insert_rowid(d.db) };
    if (eq(u8, sub, "errorcode")) return .{ .int = c.sqlite3_errcode(d.db) };
    if (eq(u8, sub, "version")) return .{ .str = std.mem.span(c.sqlite3_libversion()) };
    if (eq(u8, sub, "interrupt")) {
        c.sqlite3_interrupt(d.db);
        return Value.empty;
    }
    if (eq(u8, sub, "close")) {
        _ = try it.callWords(&.{ .{ .str = "rename" }, argv[0], .{ .str = "" } });
        return Value.empty;
    }
    if (eq(u8, sub, "nullvalue")) {
        if (argv.len == 3) {
            const t = try d.gpa().dupe(u8, try it.str(argv[2]));
            d.gpa().free(d.null_text);
            d.null_text = t;
        } else if (argv.len != 2) return usage(it, argv, "nullvalue ?NULLVALUE?");
        return .{ .str = try it.alloc().dupe(u8, d.null_text) };
    }
    if (eq(u8, sub, "timeout")) {
        if (argv.len != 3) return usage(it, argv, "timeout MILLISECONDS");
        _ = c.sqlite3_busy_timeout(d.db, @intCast(std.math.clamp(try it.int(argv[2]), 0, std.math.maxInt(c_int))));
        return Value.empty;
    }
    if (eq(u8, sub, "cache")) {
        if (argv.len < 3) return usage(it, argv, "cache option ?arg?");
        const op = try it.str(argv[2]);
        if (eq(u8, op, "flush") and argv.len == 3) {
            flushCache(d);
        } else if (eq(u8, op, "size") and argv.len == 4) {
            d.cache_max = @intCast(std.math.clamp(try it.int(argv[3]), 0, 100));
            while (d.cache.items.len > d.cache_max) dropCached(d, d.cache.items.len - 1);
        } else return it.fail("bad option \"{s}\": must be flush or size", .{op});
        return Value.empty;
    }
    if (eq(u8, sub, "progress")) {
        if (argv.len == 2) return .{ .str = if (d.progress_script) |p| try it.alloc().dupe(u8, p) else "" };
        if (argv.len != 4) return usage(it, argv, "progress N CALLBACK");
        const n = try it.int(argv[2]);
        const script = try it.str(argv[3]);
        if (d.progress_script) |p| d.gpa().free(p);
        d.progress_script = null;
        d.progress_steps = steps_per_unit;
        if (n > 0 and script.len > 0) {
            d.progress_script = try d.gpa().dupe(u8, script);
            d.progress_steps = @intCast(std.math.clamp(n, 1, std.math.maxInt(c_int)));
        }
        c.sqlite3_progress_handler(d.db, d.progress_steps, progress, d);
        return Value.empty;
    }
    if (eq(u8, sub, "function")) return function(d, argv);
    if (std.mem.indexOf(u8, methods, sub) != null) return it.fail("{s} {s}: not in ztcl yet (ztcl#1218)", .{ try it.str(argv[0]), sub });
    return it.fail("bad option \"{s}\": must be {s}", .{ sub, methods });
}

fn usage(it: *Interp, argv: []const Value, comptime rest: []const u8) Error {
    return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s} " ++ rest ++ "\"", .{try it.str(argv[0])});
}

fn dbError(d: *Db) Error {
    const it = d.it;
    if (d.limit_hit) {
        d.limit_hit = false;
        try it.limitOut();
    }
    if (d.progress_stop) {
        d.progress_stop = false;
        return it.fail("interrupted", .{});
    }
    return it.fail("{s}", .{try it.alloc().dupe(u8, std.mem.span(c.sqlite3_errmsg(d.db)))});
}

fn flushCache(d: *Db) void {
    var i = d.cache.items.len;
    while (i > 0) {
        i -= 1;
        if (!d.cache.items[i].busy) dropCached(d, i);
    }
}

fn dropCached(d: *Db, i: usize) void {
    const e = d.cache.orderedRemove(i);
    _ = c.sqlite3_finalize(e.stmt);
    d.gpa().free(e.sql);
}

/// A prepared statement for the start of `rest`, and the length of its
/// SQL. `cached` is the index in the cache, or null for a statement
/// that the caller finalizes.
const Prep = struct { stmt: ?*c.sqlite3_stmt, len: usize, cached: ?usize };

fn prepare(d: *Db, rest: []const u8) Error!Prep {
    for (d.cache.items, 0..) |e, i| {
        if (!e.busy and std.mem.startsWith(u8, rest, e.sql) and boundary(e.sql, rest[e.sql.len..])) {
            // Move it to the front: the cache drops the oldest first.
            const hit = d.cache.orderedRemove(i);
            d.cache.insertAssumeCapacity(0, hit);
            d.cache.items[0].busy = true;
            return .{ .stmt = hit.stmt, .len = hit.sql.len, .cached = 0 };
        }
    }
    var stmt: ?*c.sqlite3_stmt = null;
    var tail: ?[*]const u8 = null;
    const n: c_int = @intCast(@min(rest.len, std.math.maxInt(c_int)));
    if (c.sqlite3_prepare_v2(d.db, rest.ptr, n, &stmt, &tail) != c.OK) return dbError(d);
    const len = if (tail) |t| @intFromPtr(t) - @intFromPtr(rest.ptr) else rest.len;
    const s = stmt orelse return .{ .stmt = null, .len = len, .cached = null };
    if (d.cache_max == 0) return .{ .stmt = s, .len = len, .cached = null };
    const gpa = d.gpa();
    while (d.cache.items.len >= d.cache_max) {
        // Drop the oldest statement that no outer eval uses.
        var j = d.cache.items.len;
        var dropped = false;
        while (j > 0) {
            j -= 1;
            if (!d.cache.items[j].busy) {
                dropCached(d, j);
                dropped = true;
                break;
            }
        }
        if (!dropped) return .{ .stmt = s, .len = len, .cached = null };
    }
    const sql = gpa.dupe(u8, rest[0..len]) catch {
        _ = c.sqlite3_finalize(s);
        return error.OutOfMemory;
    };
    d.cache.insert(gpa, 0, .{ .sql = sql, .stmt = s, .busy = true }) catch {
        gpa.free(sql);
        _ = c.sqlite3_finalize(s);
        return error.OutOfMemory;
    };
    return .{ .stmt = s, .len = len, .cached = 0 };
}

/// True when the cached SQL is one whole statement of the text: it ends
/// with `;`, or the rest of the text is only space. Else "SELECT 1" would
/// match the start of "SELECT 1 WHERE 0".
fn boundary(sql: []const u8, after: []const u8) bool {
    const t = std.mem.trimEnd(u8, sql, " \t\r\n");
    if (t.len > 0 and t[t.len - 1] == ';') return true;
    return std.mem.trim(u8, after, " \t\r\n;").len == 0;
}

fn release(d: *Db, p: Prep) void {
    const s = p.stmt orelse return;
    _ = c.sqlite3_reset(s);
    _ = c.sqlite3_clear_bindings(s);
    for (d.cache.items) |*e| if (e.stmt == s) {
        e.busy = false;
        return;
    };
    _ = c.sqlite3_finalize(s);
}

/// Binds each `$name`, `:name`, and `@name` to the Tcl variable `name`.
fn bind(d: *Db, s: *c.sqlite3_stmt) Error!void {
    const it = d.it;
    const n = c.sqlite3_bind_parameter_count(s);
    var i: c_int = 1;
    while (i <= n) : (i += 1) {
        const raw = c.sqlite3_bind_parameter_name(s, i) orelse continue;
        const pname = std.mem.span(raw);
        if (pname.len < 2) continue;
        const kind = pname[0];
        if (kind != '$' and kind != ':' and kind != '@') continue;
        const v = try it.getVarQuiet(pname[1..]) orelse {
            _ = c.sqlite3_bind_null(s, i);
            continue;
        };
        const rc = switch (v) {
            .int => |x| c.sqlite3_bind_int64(s, i, x),
            .double => |x| c.sqlite3_bind_double(s, i, x),
            .bytes => |b| c.sqlite3_bind_blob(s, i, b.data.ptr, @intCast(b.data.len), c.TRANSIENT),
            else => blk: {
                const t = try it.str(v);
                break :blk if (kind == '@')
                    c.sqlite3_bind_blob(s, i, t.ptr, @intCast(t.len), c.TRANSIENT)
                else
                    c.sqlite3_bind_text(s, i, t.ptr, @intCast(t.len), c.TRANSIENT);
            },
        };
        if (rc != c.OK) return dbError(d);
    }
}

fn column(d: *Db, s: *c.sqlite3_stmt, i: c_int) Error!Value {
    const it = d.it;
    return switch (c.sqlite3_column_type(s, i)) {
        c.INTEGER => .{ .int = c.sqlite3_column_int64(s, i) },
        c.FLOAT => .{ .double = c.sqlite3_column_double(s, i) },
        c.NULL => .{ .str = try it.alloc().dupe(u8, d.null_text) },
        c.BLOB => blk: {
            const n: usize = @intCast(c.sqlite3_column_bytes(s, i));
            const p: [*]const u8 = @ptrCast(c.sqlite3_column_blob(s, i) orelse break :blk try value_mod.newBytes(it.alloc(), ""));
            // SQLite uses its memory again at the next step.
            break :blk try value_mod.newBytes(it.alloc(), try it.alloc().dupe(u8, p[0..n]));
        },
        else => blk: {
            const p = c.sqlite3_column_text(s, i) orelse break :blk Value.empty;
            const n: usize = @intCast(c.sqlite3_column_bytes(s, i));
            break :blk .{ .str = try it.alloc().dupe(u8, p[0..n]) };
        },
    };
}

const Mode = enum { list, body, one, exists };

/// Runs each statement of `sql`. `.body` runs the script of
/// `argv[body_at]` for each row, with the columns in the array `arr`, or
/// in variables of their names.
fn runSql(d: *Db, sql: []const u8, mode: Mode, arr: ?[]const u8, body_at: ?usize, argv: []const Value, site: ?*Cmd) Error!Value {
    const it = d.it;
    var out: std.ArrayList(Value) = .empty;
    const a = it.alloc();
    var body: ?*interp.Script = null;
    var mark: ?usize = null;
    if (body_at) |k| {
        body = try it.scriptOf(argv, k, site);
        mark = try it.beginBodies(argv, &.{@intFromPtr(body.?)});
    }
    defer if (body != null) it.endBodies(mark);
    var rest = sql;
    outer: while (true) {
        rest = std.mem.trimStart(u8, rest, " \t\r\n;");
        if (rest.len == 0) break;
        const p = try prepare(d, rest);
        rest = rest[p.len..];
        const s = p.stmt orelse continue;
        defer release(d, p);
        try bind(d, s);
        // The count and the names of the columns are read after the first
        // step. A statement that is kept from an earlier call is prepared
        // anew in that step when the schema changed, such as after ALTER
        // TABLE, and before it they are those of the old schema (#2657).
        var ncol: c_int = 0;
        var names: []Value = &.{};
        var first = true;
        while (true) {
            const rc = c.sqlite3_step(s);
            if (rc != c.DONE and rc != c.ROW) return dbError(d);
            if (first) {
                first = false;
                ncol = c.sqlite3_column_count(s);
                if (mode == .body) {
                    names = try a.alloc(Value, @intCast(ncol));
                    for (names, 0..) |*nm, k| nm.* = .{ .str = try a.dupe(u8, std.mem.span(c.sqlite3_column_name(s, @intCast(k)) orelse "")) };
                    if (arr) |an| if (an.len > 0) {
                        const key = try std.fmt.allocPrint(a, "{s}(*)", .{an});
                        try it.setVar(key, try value_mod.newList(a, names));
                    };
                }
            }
            if (rc == c.DONE) break;
            switch (mode) {
                .exists => return .{ .int = 1 },
                .one => return if (ncol > 0) column(d, s, 0) else Value.empty,
                .list => {
                    var k: c_int = 0;
                    while (k < ncol) : (k += 1) try out.append(a, try column(d, s, k));
                },
                .body => {
                    for (names, 0..) |nm, k| {
                        const v = try column(d, s, @intCast(k));
                        if (arr) |an| if (an.len > 0) {
                            try it.setVar(try std.fmt.allocPrint(a, "{s}({s})", .{ an, nm.str }), v);
                            continue;
                        };
                        try it.setVar(nm.str, v);
                    }
                    _ = it.runBody(mark, body.?, true) catch |e| switch (e) {
                        error.TclBreak => break :outer,
                        error.TclContinue => {},
                        else => return e,
                    };
                },
            }
        }
    }
    return switch (mode) {
        .exists => .{ .int = 0 },
        .one, .body => Value.empty,
        .list => value_mod.wrapList(a, out.items),
    };
}

fn exec(d: *Db, sql: [:0]const u8) Error!void {
    if (c.sqlite3_exec(d.db, sql.ptr, null, null, null) != c.OK) return dbError(d);
}

/// `db transaction ?deferred|immediate|exclusive? SCRIPT`: commits when
/// the script ends with no error, else rolls back. Inside a transaction,
/// a savepoint does the same.
fn transaction(d: *Db, argv: []const Value, site: ?*Cmd) Error!Value {
    const it = d.it;
    if (argv.len != 3 and argv.len != 4) return usage(it, argv, "transaction ?TRANSACTION-TYPE? SCRIPT");
    var begin: [:0]const u8 = "BEGIN";
    if (argv.len == 4) {
        const kind = try it.str(argv[2]);
        begin = if (std.mem.eql(u8, kind, "deferred")) "BEGIN DEFERRED" else if (std.mem.eql(u8, kind, "immediate")) "BEGIN IMMEDIATE" else if (std.mem.eql(u8, kind, "exclusive")) "BEGIN EXCLUSIVE" else return it.fail("bad transaction type \"{s}\": must be deferred, exclusive, or immediate", .{kind});
    }
    const nested = c.sqlite3_get_autocommit(d.db) == 0;
    try exec(d, if (nested) "SAVEPOINT _tcl_transaction" else begin);
    const script = try it.scriptOf(argv, argv.len - 1, site);
    const r = it.evalScript(script) catch |e| {
        if (nested) {
            _ = c.sqlite3_exec(d.db, "ROLLBACK TO _tcl_transaction; RELEASE _tcl_transaction", null, null, null);
        } else {
            _ = c.sqlite3_exec(d.db, "ROLLBACK", null, null, null);
        }
        return e;
    };
    try exec(d, if (nested) "RELEASE _tcl_transaction" else "COMMIT");
    return r;
}

/// A function of SQL that runs a Tcl command prefix.
const Fn = struct {
    d: *Db,
    script: []u8,
};

/// `db function NAME ?-deterministic? ?-argcount N? ?-returntype T? SCRIPT`.
fn function(d: *Db, argv: []const Value) Error!Value {
    const it = d.it;
    if (argv.len < 4) return usage(it, argv, "function NAME ?SWITCHES? SCRIPT");
    var flags: c_int = c.UTF8;
    var nargs: c_int = -1;
    var i: usize = 3;
    while (i + 1 < argv.len) : (i += 1) {
        const opt = try it.str(argv[i]);
        if (std.mem.eql(u8, opt, "-deterministic")) {
            flags |= c.DETERMINISTIC;
        } else if (std.mem.eql(u8, opt, "-argcount") and i + 2 < argv.len) {
            i += 1;
            nargs = @intCast(std.math.clamp(try it.int(argv[i]), -1, 127));
        } else if ((std.mem.eql(u8, opt, "-returntype") or std.mem.eql(u8, opt, "-directonly") or std.mem.eql(u8, opt, "-innocuous")) and i + 2 < argv.len) {
            if (std.mem.eql(u8, opt, "-returntype")) i += 1;
        } else return it.fail("bad option \"{s}\": must be -argcount, -deterministic, -directonly, -innocuous, or -returntype", .{opt});
    }
    const gpa = d.gpa();
    const name = try it.alloc().dupeSentinel(u8, try it.str(argv[2]), 0);
    const f = try gpa.create(Fn);
    f.* = .{ .d = d, .script = gpa.dupe(u8, try it.str(argv[argv.len - 1])) catch {
        gpa.destroy(f);
        return error.OutOfMemory;
    } };
    // With an error, sqlite calls `freeFn`.
    if (c.sqlite3_create_function_v2(d.db, name.ptr, nargs, flags, f, callFn, null, null, freeFn) != c.OK) return dbError(d);
    return Value.empty;
}

fn freeFn(ctx: ?*anyopaque) callconv(.c) void {
    const f: *Fn = @ptrCast(@alignCast(ctx.?));
    const gpa = f.d.gpa();
    gpa.free(f.script);
    gpa.destroy(f);
}

fn callFn(ctx: *c.sqlite3_context, n: c_int, args: [*]?*c.sqlite3_value) callconv(.c) void {
    const f: *Fn = @ptrCast(@alignCast(c.sqlite3_user_data(ctx).?));
    callFnTcl(f, ctx, args[0..@intCast(n)]) catch {
        const it = f.d.it;
        const msg = it.str(it.result) catch "error in a Tcl function";
        c.sqlite3_result_error(ctx, msg.ptr, @intCast(msg.len));
    };
}

fn callFnTcl(f: *Fn, ctx: *c.sqlite3_context, args: []?*c.sqlite3_value) Error!void {
    const it = f.d.it;
    const a = it.alloc();
    const prefix = try it.list(.{ .str = f.script });
    var words = try a.alloc(Value, prefix.len + args.len);
    @memcpy(words[0..prefix.len], prefix);
    for (args, 0..) |v, k| {
        words[prefix.len + k] = switch (c.sqlite3_value_type(v)) {
            c.INTEGER => .{ .int = c.sqlite3_value_int64(v) },
            c.FLOAT => .{ .double = c.sqlite3_value_double(v) },
            c.NULL => .{ .str = try a.dupe(u8, f.d.null_text) },
            c.BLOB => blk: {
                const len: usize = @intCast(c.sqlite3_value_bytes(v));
                const p: [*]const u8 = @ptrCast(c.sqlite3_value_blob(v) orelse break :blk try value_mod.newBytes(a, ""));
                break :blk try value_mod.newBytes(a, try a.dupe(u8, p[0..len]));
            },
            else => blk: {
                const p = c.sqlite3_value_text(v) orelse break :blk Value.empty;
                const len: usize = @intCast(c.sqlite3_value_bytes(v));
                break :blk .{ .str = try a.dupe(u8, p[0..len]) };
            },
        };
    }
    const r = try it.callWords(words);
    switch (r) {
        .int => |x| c.sqlite3_result_int64(ctx, x),
        .double => |x| c.sqlite3_result_double(ctx, x),
        .bytes => |b| c.sqlite3_result_blob(ctx, b.data.ptr, @intCast(b.data.len), c.TRANSIENT),
        else => {
            const t = try it.str(r);
            c.sqlite3_result_text(ctx, t.ptr, @intCast(t.len), c.TRANSIENT);
        },
    }
}
