//! The full scan of a table through the C API of SQLite, for the compare
//! with the page reader of sqlite_pages.zig. It links the SQLite library
//! of the host, so it is not part of build.zig:
//!
//!   zig build-exe -OReleaseFast -lc -lsqlite3 src/search/sqlite_api_bench.zig
//!   ./sqlite_api_bench DB "SELECT body FROM data"
//!
//! It steps the statement and reads column 0 of each row with
//! sqlite3_column_blob and sqlite3_column_bytes, and touches the last
//! byte. The best of 3 runs, CPU time of the thread.
//!
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const buf = @import("buf.zig");

extern fn sqlite3_open_v2(name: [*:0]const u8, db: *?*anyopaque, flags: c_int, vfs: ?[*:0]const u8) c_int;
extern fn sqlite3_prepare_v2(db: ?*anyopaque, sql: [*:0]const u8, n: c_int, stmt: *?*anyopaque, tail: ?*?[*]const u8) c_int;
extern fn sqlite3_step(stmt: ?*anyopaque) c_int;
extern fn sqlite3_reset(stmt: ?*anyopaque) c_int;
extern fn sqlite3_column_blob(stmt: ?*anyopaque, i: c_int) ?[*]const u8;
extern fn sqlite3_column_bytes(stmt: ?*anyopaque, i: c_int) c_int;
extern fn sqlite3_exec(db: ?*anyopaque, sql: [*:0]const u8, cb: ?*anyopaque, arg: ?*anyopaque, err: ?*anyopaque) c_int;

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var db: ?*anyopaque = null;
    if (sqlite3_open_v2(args[1], &db, 1, null) != 0) return error.Open;
    _ = sqlite3_exec(db, "PRAGMA mmap_size=4000000000; PRAGMA cache_size=-1000000;", null, null, null);
    var st: ?*anyopaque = null;
    if (sqlite3_prepare_v2(db, args[2], -1, &st, null) != 0) return error.Prepare;
    var best: u64 = std.math.maxInt(u64);
    var rows: u64 = 0;
    var bytes: u64 = 0;
    for (0..3) |_| {
        rows = 0;
        bytes = 0;
        var x: u64 = 0;
        const t0 = buf.now();
        while (sqlite3_step(st) == 100) {
            const n: usize = @intCast(sqlite3_column_bytes(st, 0));
            const p = sqlite3_column_blob(st, 0);
            if (n > 0) x +%= p.?[n - 1];
            rows += 1;
            bytes += n;
        }
        _ = sqlite3_reset(st);
        std.mem.doNotOptimizeAway(x);
        best = @min(best, buf.now() - t0);
    }
    const s = @as(f64, @floatFromInt(best)) / 1e9;
    std.debug.print("sqlapi\trows={d}\tvalue_bytes={d}\tms={d:.0}\tGB/s(values)={d:.3}\tMrows/s={d:.2}\n", .{ rows, bytes, s * 1e3, @as(f64, @floatFromInt(bytes)) / s / 1e9, @as(f64, @floatFromInt(rows)) / s / 1e6 });
}
