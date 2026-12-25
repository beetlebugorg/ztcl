//! The tests of the SQLite build (`zig build sqlite-smoke`): SQL in
//! memory, a file below the root folder, a path above it, the capability
//! `file`, and the memory limit.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const sqlite = @import("sqlite.zig");
const c = sqlite.c;
const interp = @import("../interp/interp.zig");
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

/// Runs `script` in an interp with `sqlite` and gives the result.
fn tcl(it: *Interp, script: []const u8) ![]const u8 {
    const r = it.eval(script) catch |e| {
        std.debug.print("tcl error: {s}\n", .{it.str(it.result) catch "?"});
        return e;
    };
    return it.str(r);
}

fn sqlInterp(it: *Interp) !void {
    try it.init(t.allocator);
    try it.allow(@backingInt(interp.Capability.sqlite));
}

test "sqlite: sqlite3 eval in its three forms, with bound variables" {
    var it: Interp = undefined;
    try sqlInterp(&it);
    defer it.deinit();
    _ = try tcl(&it,
        \\sqlite3 db :memory:
        \\db eval {CREATE TABLE t(a INTEGER, b TEXT, c REAL, d BLOB)}
        \\foreach {a b} {1 one 2 two 3 {three 3}} { db eval {INSERT INTO t(a, b, c) VALUES ($a, :b, $a * 1.5)} }
    );
    try t.expectEqualStrings("1 one 2 two 3 {three 3}", try tcl(&it, "db eval {SELECT a, b FROM t ORDER BY a}"));
    try t.expectEqualStrings("one|two|three 3|", try tcl(&it, "set s {}; db eval {SELECT b FROM t ORDER BY a} { append s $b | }; set s"));
    try t.expectEqualStrings("a b|1 one 2 two 3 three 3 ", try tcl(&it, "set s {}; db eval {SELECT a, b FROM t ORDER BY a} r { append s \"$r(a) $r(b) \" }; return \"$r(*)|$s\""));
    try t.expectEqualStrings("4.5", try tcl(&it, "db onecolumn {SELECT c FROM t WHERE a = 3}"));
    try t.expectEqualStrings("1 0", try tcl(&it, "list [db exists {SELECT 1}] [db exists {SELECT 1 WHERE 0}]"));
    try t.expectEqualStrings("1 0", try tcl(&it, "set x 2; list [db exists {SELECT 1 FROM t WHERE a = $x}] [db exists {SELECT 1 FROM t WHERE a = 99}]"));
    // A value with a quote binds as data, never as SQL.
    try t.expectEqualStrings("1", try tcl(&it, "set evil {x'); DROP TABLE t; --}; db eval {INSERT INTO t(a, b) VALUES (4, $evil)}; db onecolumn {SELECT count(*) FROM t WHERE b = $evil}"));
    try t.expectEqualStrings("1 2", try tcl(&it, "set s {}; db eval {SELECT a FROM t ORDER BY a} { if {$a == 3} break; lappend s $a }; set s"));
    try t.expectEqualStrings("5 1 5", try tcl(&it, "db eval {INSERT INTO t(a) VALUES (5)}; list [db last_insert_rowid] [db changes] [db total_changes]"));
    try t.expectEqualStrings("NULL", try tcl(&it, "db nullvalue NULL; db onecolumn {SELECT b FROM t WHERE a = 5}"));
    try t.expectEqualStrings("3", try tcl(&it, "set blob [binary format c3 {1 2 3}]; db eval {UPDATE t SET d = @blob WHERE a = 1}; string length [db onecolumn {SELECT d FROM t WHERE a = 1}]"));
    // The bytes of a blob stay after its row, and after the database.
    try t.expectEqualStrings("{ABAB ABAB} ABABAB ABAB", try tcl(&it,
        \\sqlite3 b :memory:
        \\b eval {CREATE TABLE p(k BLOB)}
        \\set k [binary format H* 41424142]
        \\b eval {INSERT INTO p VALUES($k); INSERT INTO p VALUES($k)}
        \\set got [list [b eval {SELECT k FROM p}]]
        \\proc keep {v} { append ::kept $v; return $v$v }
        \\b function keep keep
        \\b eval {SELECT keep(k) AS twice FROM p LIMIT 1} r { set twice $r(twice) }
        \\b eval {SELECT randomblob(4) FROM p}
        \\b close
        \\lappend got [string range $twice 0 5] $kept
    ));
    try t.expectEqualStrings("1", try tcl(&it, "db close; expr {[info commands db] eq {}}"));
}

test "sqlite: a question that ran before ALTER TABLE has the new column after it" {
    var it: Interp = undefined;
    try sqlInterp(&it);
    defer it.deinit();
    // The same text of each question runs before and after the change, so the
    // statement of before is the one that is used again.
    _ = try tcl(&it,
        \\sqlite3 db :memory:
        \\db eval {CREATE TABLE t(a); INSERT INTO t VALUES(1)}
        \\proc names {} { db eval {SELECT * FROM t} r { return [lsort [array names r]] } }
        \\proc star {} { db eval {SELECT * FROM t} r { return $r(*) } }
        \\proc vars {} { set b none; db eval {SELECT * FROM t} { return "$a $b" } }
        \\proc all {} { db eval {SELECT * FROM t} }
        \\proc one {} { db onecolumn {SELECT * FROM t} }
        \\proc none {} { db eval {SELECT * FROM t WHERE 0} r {}; set r(*) }
    );
    try t.expectEqualStrings("{* a} a {1 none} 1 1 a", try tcl(&it, "list [names] [star] [vars] [all] [one] [none]"));
    _ = try tcl(&it, "db eval {ALTER TABLE t ADD COLUMN b DEFAULT 2}");
    try t.expectEqualStrings("{* a b} {a b} {1 2} {1 2} 1 {a b}", try tcl(&it, "list [names] [star] [vars] [all] [one] [none]"));
    // A column that went: the question of before has it no more.
    _ = try tcl(&it, "db eval {ALTER TABLE t DROP COLUMN a}");
    try t.expectEqualStrings("{* b} b 2 2 b", try tcl(&it, "list [names] [star] [all] [one] [none]"));
    // The type of a column comes with each row, so it is the new one too.
    _ = try tcl(&it, "db eval {CREATE TABLE u(x); INSERT INTO u VALUES(7)}; proc kind {} { db eval {SELECT * FROM u} }; kind; db eval {ALTER TABLE u ADD COLUMN y DEFAULT 'text'}");
    try t.expectEqualStrings("7 text", try tcl(&it, "kind"));
}

test "sqlite: transaction, function, errors, and the compute limit" {
    var it: Interp = undefined;
    try sqlInterp(&it);
    defer it.deinit();
    _ = try tcl(&it, "sqlite3 db {}; db eval {CREATE TABLE t(x)}");
    try t.expectEqualStrings("1", try tcl(&it, "db transaction { db eval {INSERT INTO t VALUES (1)} }; db onecolumn {SELECT count(*) FROM t}"));
    try t.expectEqualStrings("1 1", try tcl(&it, "set r [catch {db transaction { db eval {INSERT INTO t VALUES (2)}; error boom }}]; list $r [db onecolumn {SELECT count(*) FROM t}]"));
    try t.expectEqualStrings("2", try tcl(&it, "db transaction { db transaction { db eval {INSERT INTO t VALUES (3)} } }; db onecolumn {SELECT count(*) FROM t}"));
    try t.expectEqualStrings("HELLO 7", try tcl(&it, "db function up {string toupper}; db function plus -argcount 2 -deterministic {::tcl::mathop::+}; db eval {SELECT up('hello'), plus(3, 4)}"));
    try t.expectEqualStrings("1 {no such table: nope}", try tcl(&it, "list [catch {db eval {SELECT * FROM nope}} m] $m"));
    try t.expectEqualStrings("1", try tcl(&it, "string match {*syntax error*} [catch {db eval {SELEC 1}} m; set m]"));
    // An endless recursive CTE stops at the compute limit.
    it.compute_limit = 50;
    try t.expectError(error.TclError, it.eval("db eval {WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n) SELECT count(*) FROM n}"));
}

test "sqlite: no sqlite3 without the capability, and no file without file" {
    var it: Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try t.expect(it.findCommand("sqlite3") == null);
    try it.allow(@backingInt(interp.Capability.sqlite));
    try t.expectError(error.TclError, it.eval("sqlite3 db data.db"));
    _ = try tcl(&it, "sqlite3 db :memory:");
    try t.expectError(error.TclError, it.eval("db eval {ATTACH 'x.db' AS x}"));
}
