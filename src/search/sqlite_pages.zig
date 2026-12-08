//! A direct reader of the table B-tree of an SQLite database file, for
//! the full scan of a reindex. It maps the file and walks the B-tree of
//! one table from its root page, depth first, so the rows come in rowid
//! order. It reads no lock, no journal, and no WAL file: the caller gives
//! it a file that no writer changes during the scan (a copy, or a database
//! with no writer).
//!
//! The format is the one of https://www.sqlite.org/fileformat2.html:
//!
//! - The header of the file has the page size (offset 16) and the
//!   reserved bytes of each page (offset 20). Page 1 has the B-tree of
//!   sqlite_schema after the 100 bytes of the header.
//! - A page of a table B-tree is interior (type 5: cells of a left child
//!   and a rowid, and a right child) or a leaf (type 13: cells of a
//!   payload size, a rowid, and the payload).
//! - A payload larger than U - 35 bytes (U = page size - reserved) keeps
//!   its first part in the leaf and the rest in a chain of overflow pages
//!   of U - 4 bytes of data each.
//! - A payload is a record: a header of serial types, then the values.
//!
//! The column of a row comes to the sink with no copy when its payload is
//! in the leaf. A payload with overflow pages is first copied to a buffer.
//!
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

pub const Db = struct {
    file: []const u8,
    page_size: usize,
    usable: usize,

    pub fn open(file: []const u8) !Db {
        if (file.len < 100 or !std.mem.eql(u8, file[0..16], "SQLite format 3\x00")) return error.NotSqlite;
        const ps_raw = std.mem.readInt(u16, file[16..18], .big);
        const ps: usize = if (ps_raw == 1) 65536 else ps_raw;
        return .{ .file = file, .page_size = ps, .usable = ps - file[20] };
    }

    pub fn page(db: *const Db, n: u32) []const u8 {
        return db.file[(@as(usize, n) - 1) * db.page_size ..][0..db.page_size];
    }

    /// The root page of a table, from sqlite_schema.
    pub fn rootOf(db: *const Db, name: []const u8) !u32 {
        var found: u32 = 0;
        var buf: [65536]u8 = undefined;
        const Find = struct {
            name: []const u8,
            found: *u32,
            pub fn row(f: @This(), rowid: i64, rec: []const u8) void {
                _ = rowid;
                var r = Record.init(rec);
                const ty = r.column(0);
                const nm = r.column(1);
                const root = r.int(3);
                if (std.mem.eql(u8, ty, "table") and std.mem.eql(u8, nm, f.name)) f.found.* = @intCast(root);
            }
        };
        try db.scan(1, &buf, Find{ .name = name, .found = &found });
        if (found == 0) return error.NoTable;
        return found;
    }

    /// Calls sink.row(rowid, record) for each row of the table with the
    /// root page root. buf must hold the largest record with overflow.
    pub fn scan(db: *const Db, root: u32, buf: []u8, sink: anytype) !void {
        var stack: [64]struct { page: u32, cell: u32 } = undefined;
        var sp: usize = 1;
        stack[0] = .{ .page = root, .cell = 0 };
        while (sp > 0) {
            const top = &stack[sp - 1];
            const p = db.page(top.page);
            const h: usize = if (top.page == 1) 100 else 0;
            const kind = p[h];
            const ncells = std.mem.readInt(u16, p[h + 3 ..][0..2], .big);
            if (kind == 13) {
                const ptrs = p[h + 8 ..];
                for (0..ncells) |i| {
                    var o: usize = std.mem.readInt(u16, ptrs[i * 2 ..][0..2], .big);
                    const size = varint(p, &o);
                    const rowid: i64 = @bitCast(varint(p, &o));
                    sink.row(rowid, db.payload(p, o, size, buf));
                }
                sp -= 1;
            } else if (kind == 5) {
                if (top.cell > ncells) {
                    sp -= 1;
                    continue;
                }
                const child: u32 = if (top.cell == ncells)
                    std.mem.readInt(u32, p[h + 8 ..][0..4], .big)
                else blk: {
                    const o: usize = std.mem.readInt(u16, p[h + 12 + top.cell * 2 ..][0..2], .big);
                    break :blk std.mem.readInt(u32, p[o..][0..4], .big);
                };
                top.cell += 1;
                if (sp == stack.len) return error.TooDeep;
                stack[sp] = .{ .page = child, .cell = 0 };
                sp += 1;
            } else return error.BadPage;
        }
    }

    fn payload(db: *const Db, p: []const u8, o: usize, size: u64, buf: []u8) []const u8 {
        const u = db.usable;
        const x = u - 35;
        if (size <= x) return p[o..][0..size];
        const m = ((u - 12) * 32 / 255) - 23;
        const k = m + ((size - m) % (u - 4));
        const local: usize = if (k <= x) k else m;
        @memcpy(buf[0..local], p[o..][0..local]);
        var have: usize = local;
        var next = std.mem.readInt(u32, p[o + local ..][0..4], .big);
        while (have < size) {
            const op = db.page(next);
            const n = @min(size - have, u - 4);
            @memcpy(buf[have..][0..n], op[4..][0..n]);
            have += n;
            next = std.mem.readInt(u32, op[0..4], .big);
        }
        return buf[0..size];
    }
};

/// A varint of SQLite: big endian, 7 bits in each byte with the high bit
/// set for more, and all 8 bits in a 9th byte.
pub inline fn varint(p: []const u8, o: *usize) u64 {
    var v: u64 = 0;
    for (0..8) |_| {
        const c = p[o.*];
        o.* += 1;
        v = (v << 7) | (c & 0x7F);
        if (c < 0x80) return v;
    }
    const c = p[o.*];
    o.* += 1;
    return (v << 8) | c;
}

pub const Record = struct {
    rec: []const u8,
    hdr_end: usize,

    pub fn init(rec: []const u8) Record {
        var o: usize = 0;
        const hs = varint(rec, &o);
        return .{ .rec = rec, .hdr_end = hs };
    }

    fn size(t: u64) usize {
        return switch (t) {
            0, 8, 9 => 0,
            1 => 1,
            2 => 2,
            3 => 3,
            4 => 4,
            5 => 6,
            6, 7 => 8,
            else => @intCast((t - 12) / 2),
        };
    }

    /// The bytes of column i (text, blob, or the bytes of a number).
    pub fn column(r: *Record, i: usize) []const u8 {
        var o: usize = 0;
        _ = varint(r.rec, &o);
        var body: usize = r.hdr_end;
        var k: usize = 0;
        while (o < r.hdr_end) : (k += 1) {
            const t = varint(r.rec, &o);
            const n = size(t);
            if (k == i) return r.rec[body..][0..n];
            body += n;
        }
        return "";
    }

    pub fn int(r: *Record, i: usize) i64 {
        const b = r.column(i);
        if (b.len == 0) return 0;
        var v: i64 = @as(i8, @bitCast(b[0]));
        for (b[1..]) |c| v = (v << 8) | c;
        return v;
    }
};
