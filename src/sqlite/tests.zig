//! The tests of the SQLite build (`zig build sqlite-smoke`): SQL in
//! memory, a file below the root folder, a path above it, the capability
//! `file`, and the memory limit.
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const sqlite = @import("sqlite.zig");
const c = sqlite.c;
const interp = @import("../interp.zig");
const Interp = interp.Interp;
const fsroot = @import("../fsroot.zig");
const t = std.testing;

/// The first column of the first row of a query, as an integer.
fn one(db: *c.sqlite3, sql: [:0]const u8) !i64 {
    var stmt: ?*c.sqlite3_stmt = null;
    try t.expectEqual(c.OK, c.sqlite3_prepare_v2(db, sql.ptr, @intCast(sql.len), &stmt, null));
    defer _ = c.sqlite3_finalize(stmt);
    try t.expectEqual(c.ROW, c.sqlite3_step(stmt.?));
    return c.sqlite3_column_int64(stmt.?, 0);
}

fn exec(db: *c.sqlite3, sql: [:0]const u8) !void {
    const rc = c.sqlite3_exec(db, sql.ptr, null, null, null);
    if (rc != c.OK) std.debug.print("sqlite: {s}\n", .{c.sqlite3_errmsg(db)});
    try t.expectEqual(c.OK, rc);
}

fn openDb(name: [:0]const u8, flags: c_int) struct { rc: c_int, db: ?*c.sqlite3 } {
    var db: ?*c.sqlite3 = null;
    const rc = c.sqlite3_open_v2(name.ptr, &db, flags, null);
    return .{ .rc = rc, .db = db };
}

const rwc = c.OPEN_READWRITE | c.OPEN_CREATE;

test "sqlite: a database in memory runs SQL with no capability" {
    try t.expect(sqlite.init());
    var it: Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    const was = sqlite.alloc.enter(&it);
    defer sqlite.alloc.leave(was);
    const before = it.memUsed();
    const o = openDb(":memory:", rwc);
    try t.expectEqual(c.OK, o.rc);
    const db = o.db.?;
    try exec(db, "CREATE TABLE t(a INTEGER, b TEXT); INSERT INTO t VALUES (1, 'x'), (2, 'y'), (3, 'z');");
    try t.expectEqual(@as(i64, 6), try one(db, "SELECT sum(a) FROM t"));
    try t.expectEqual(@as(i64, 2), try one(db, "SELECT json_array_length('[1,2]')"));
    // The memory of SQLite counts in the interpreter, and the close gives it back.
    try t.expect(it.memUsed() > before);
    try t.expectEqual(c.OK, c.sqlite3_close_v2(db));
    try t.expectEqual(before, it.memUsed());
}

test "sqlite: a file below the root folder keeps its rows, and a path above it gives SQLITE_CANTOPEN" {
    try t.expect(sqlite.init());
    if (!fsroot.supported) return error.SkipZigTest;
    var it: Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try fsroot.setRoot(&it, ".");
    const was = sqlite.alloc.enter(&it);
    defer sqlite.alloc.leave(was);
    var name_buf: [64]u8 = undefined;
    var rnd: [4]u8 = undefined;
    @import("../isoproto.zig").entropy(&rnd);
    const name = try std.fmt.bufPrintSentinel(&name_buf, ".zig-cache/sqlite-smoke-{x}.db", .{std.mem.readInt(u32, &rnd, .little)}, 0);

    // With no capability file, no file opens.
    const denied = openDb(name, rwc);
    // A failed open still gives a handle, for its message.
    _ = c.sqlite3_close_v2(denied.db);
    try t.expectEqual(c.CANTOPEN, denied.rc);
    try it.allow(@backingInt(interp.Capability.file));

    var o = openDb(name, rwc);
    try t.expectEqual(c.OK, o.rc);
    try exec(o.db.?, "CREATE TABLE t(a); BEGIN; INSERT INTO t VALUES (40); INSERT INTO t VALUES (2); COMMIT;");
    try t.expectEqual(c.OK, c.sqlite3_close_v2(o.db));
    o = openDb(name, c.OPEN_READONLY);
    try t.expectEqual(c.OK, o.rc);
    try t.expectEqual(@as(i64, 42), try one(o.db.?, "SELECT sum(a) FROM t"));
    try t.expectEqual(c.OK, c.sqlite3_close_v2(o.db));

    // A path above the root folder.
    const up = openDb("../sqlite-smoke-outside.db", rwc);
    try t.expectEqual(c.CANTOPEN, up.rc);
    _ = c.sqlite3_close_v2(up.db);
    // ATTACH follows the same rule.
    o = openDb(name, c.OPEN_READWRITE);
    try t.expectEqual(c.OK, o.rc);
    try t.expect(c.sqlite3_exec(o.db.?, "ATTACH '../sqlite-smoke-outside.db' AS up", null, null, null) != c.OK);
    try t.expectEqual(c.OK, c.sqlite3_close_v2(o.db));

    try t.expectEqual(c.OK, sqlite.vfs.vfs.delete(&sqlite.vfs.vfs, name.ptr, 0));
    var there: c_int = 1;
    _ = sqlite.vfs.vfs.access(&sqlite.vfs.vfs, name.ptr, c.ACCESS_EXISTS, &there);
    try t.expectEqual(@as(c_int, 0), there);
}

test "sqlite: the memory limit stops a query that builds a large result" {
    try t.expect(sqlite.init());
    var it: Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    const was = sqlite.alloc.enter(&it);
    defer sqlite.alloc.leave(was);
    it.mem_limit = it.memUsed() + (4 << 20);
    const o = openDb(":memory:", rwc);
    try t.expectEqual(c.OK, o.rc);
    const db = o.db.?;
    const rc = c.sqlite3_exec(db,
        \\CREATE TABLE big AS WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n LIMIT 1000000)
        \\SELECT i, randomblob(200) AS b FROM n
    , null, null, null);
    try t.expectEqual(c.NOMEM, rc);
    // The counter refused the block above the hard cap of the limit.
    try t.expect(it.counter.refused);
    it.counter.clearRefused();
    try t.expectEqual(c.OK, c.sqlite3_close_v2(db));
}
