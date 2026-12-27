//! The store of TclOS: named files in one large file of the card
//! (`TCLOS.DAT`), as a journal of records.
//!
//! The FAT of the card gets one write in the life of the store: the
//! make of `TCLOS.DAT` (`bootfile.createContiguous`). After it, the store
//! writes only inside its own sectors, so a reset or a power cut never
//! harms the boot partition.
//!
//! The layout: the sectors of the file are two halves. Each half starts
//! with a head sector ("TCLOSDAT", the epoch, a CRC), then records. A
//! record starts on a sector: a head (the magic "TREC", the epoch, the
//! sequence, the kind, the lengths, a CRC-32 of the head, the name, and
//! the data), the name, then the data. A record of the kind `del`
//! removes the name.
//!
//! - **Mount.** The half with the valid head and the larger epoch is the
//!   live half. The records of the live half are read in order until the
//!   first that is not valid (the end of the log, or a write that a reset
//!   cut). The RAM keeps only an index: for each name, the sector and the
//!   length of its last record. No data stays in RAM. The head of a record
//!   goes to the card after its body, so the mount reads only the heads,
//!   and the bodies of the last `checked` records: a card that lost its
//!   power can miss its last writes. `Store.read` checks the body of
//!   the file that it reads.
//! - **Write.** A new record goes after the last one: its data and name
//!   first, its head in the first sector last, so that a record is valid
//!   only when it is whole. Before it, a record of this epoch that starts
//!   right behind the new one gets blank: it is from before a damaged end
//!   of the log, and would come back at the next mount.
//! - **Compaction.** When a record does not fit, the live records go to
//!   the other half, then its head with the next epoch. A reset during
//!   the copy leaves the old half live. A file whose body is damaged
//!   stays behind, and is gone after the compaction.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const bootfile = @import("bootfile.zig");

const ss = 512;
pub const max_name = 200;
const head_magic = "TCLOSDAT";
const rec_magic = "TREC";
const Crc = std.hash.Crc32;

pub const Error = bootfile.Error || error{ OutOfMemory, NoSpace, NameTooLong, NotFound };

const Kind = enum(u8) { put = 1, del = 2 };

/// The head of a record, in the first bytes of its first sector.
const RecHead = extern struct {
    magic: [4]u8,
    epoch: u32,
    seq: u64,
    kind: u8,
    pad: [3]u8 = .{ 0, 0, 0 },
    name_len: u32,
    data_len: u32,
    /// The CRC-32 of the name and the data.
    body_crc: u32,
    /// The CRC-32 of the bytes of the head before this field.
    head_crc: u32,
};

const Entry = struct { lba: u32, len: u32 };

pub const Store = struct {
    dev: bootfile.Dev,
    gpa: std.mem.Allocator,
    /// The first sector of the file, and its count of sectors.
    base: u32,
    sectors: u32,
    half: u1 = 0,
    epoch: u32 = 0,
    seq: u64 = 0,
    /// The next free sector in the live half.
    next: u32 = 0,
    index: std.StringHashMapUnmanaged(Entry) = .empty,

    fn halfStart(s: *const Store, h: u1) u32 {
        return s.base + @as(u32, h) * (s.sectors / 2);
    }

    fn halfEnd(s: *const Store, h: u1) u32 {
        return s.halfStart(h) + s.sectors / 2;
    }

    pub fn deinit(s: *Store) void {
        var it = s.index.keyIterator();
        while (it.next()) |k| s.gpa.free(k.*);
        s.index.deinit(s.gpa);
    }

    /// The names of the files, in no order.
    pub fn names(s: *const Store) std.StringHashMapUnmanaged(Entry).KeyIterator {
        return s.index.keyIterator();
    }

    /// The length of the file NAME, or null.
    pub fn size(s: *const Store, name: []const u8) ?u32 {
        return if (s.index.get(name)) |e| e.len else null;
    }

    /// Reads the file NAME into OUT. Gives the length.
    pub fn read(s: *const Store, name: []const u8, out: []u8) Error!usize {
        const e = s.index.get(name) orelse return error.NotFound;
        if (out.len < e.len) return error.BufferTooSmall;
        var sec: [ss]u8 = undefined;
        try s.dev.rd(e.lba, &sec);
        const h = std.mem.bytesToValue(RecHead, sec[0..@sizeOf(RecHead)]);
        if (!headOk(&h, s.epoch) or h.data_len != e.len) return error.IoError;
        // The name is in the first sector: a head and `max_name` bytes fit.
        const first = sec[@sizeOf(RecHead)..];
        const at: usize = h.name_len;
        const n = @min(e.len, first.len - at);
        @memcpy(out[0..n], first[at..][0..n]);
        try readRest(s.dev, e.lba, out[n..e.len]);
        var crc = Crc.init();
        crc.update(first[0..at]);
        crc.update(out[0..e.len]);
        if (crc.final() != h.body_crc) return error.IoError;
        return e.len;
    }

    /// Writes the file NAME with DATA, in place of an old one.
    pub fn put(s: *Store, name: []const u8, data: []const u8) Error!void {
        try s.append(.put, name, data);
    }

    /// Removes the file NAME.
    pub fn remove(s: *Store, name: []const u8) Error!void {
        if (!s.index.contains(name)) return error.NotFound;
        try s.append(.del, name, "");
    }

    fn append(s: *Store, kind: Kind, name: []const u8, data: []const u8) Error!void {
        if (name.len == 0 or name.len > max_name) return error.NameTooLong;
        const need = recordSectors(name.len, data.len);
        if (s.next + need > s.halfEnd(s.half)) {
            try s.compact(need);
            if (s.next + need > s.halfEnd(s.half)) return error.NoSpace;
        }
        const lba = s.next;
        try s.endAfter(lba + need);
        s.seq += 1;
        try writeRecord(s.dev, lba, s.epoch, s.seq, kind, name, data);
        s.next += need;
        try s.note(kind, name, lba, @intCast(data.len));
    }

    /// Makes the log end at LBA, where the next record will end. When a mount
    /// ended the log before a damaged record, older records of the same epoch
    /// can stand behind it, and one that starts at LBA would be the newest
    /// one for the next mount.
    fn endAfter(s: *Store, lba: u32) Error!void {
        if (lba >= s.halfEnd(s.half)) return;
        var buf: [ss]u8 = undefined;
        try s.dev.rd(lba, &buf);
        const h = std.mem.bytesToValue(RecHead, buf[0..@sizeOf(RecHead)]);
        if (!headOk(&h, s.epoch)) return;
        @memset(&buf, 0);
        try s.dev.wr(lba, &buf);
    }

    fn note(s: *Store, kind: Kind, name: []const u8, lba: u32, len: u32) Error!void {
        switch (kind) {
            .put => {
                if (s.index.getPtr(name)) |e| {
                    e.* = .{ .lba = lba, .len = len };
                } else {
                    const k = try s.gpa.dupe(u8, name);
                    errdefer s.gpa.free(k);
                    try s.index.put(s.gpa, k, .{ .lba = lba, .len = len });
                }
            },
            .del => if (s.index.fetchRemove(name)) |kv| s.gpa.free(kv.key),
        }
    }

    /// Copies the live files to the other half, with the next epoch. A file
    /// whose body is damaged does not go along, and leaves the index: its
    /// wrong CRC would end the log of the new half at the next mount, and
    /// take the files after it. The index changes only when the new half
    /// is live, so a compaction that fails leaves the store as it was.
    fn compact(s: *Store, need: u32) Error!void {
        const to: u1 = s.half ^ 1;
        const epoch = s.epoch + 1;
        var at = s.halfStart(to) + 1;
        var buf: [ss]u8 = undefined;
        const Move = struct { name: []const u8, lba: ?u32 };
        var moves: std.ArrayList(Move) = .empty;
        defer moves.deinit(s.gpa);
        try moves.ensureTotalCapacity(s.gpa, s.index.count());
        var it = s.index.iterator();
        while (it.next()) |kv| {
            const e = kv.value_ptr.*;
            try s.dev.rd(e.lba, &buf);
            const h = std.mem.bytesToValue(RecHead, buf[0..@sizeOf(RecHead)]);
            if (!headOk(&h, s.epoch) or h.data_len != e.len or !try bodyOk(s.dev, e.lba, &h)) {
                moves.appendAssumeCapacity(.{ .name = kv.key_ptr.*, .lba = null });
                continue;
            }
            const n = recordSectors(h.name_len, h.data_len);
            if (at + n + need > s.halfEnd(to)) return error.NoSpace;
            // The copy keeps the body and gets a new head.
            var k: u32 = n;
            while (k > 1) {
                k -= 1;
                try s.dev.rd(e.lba + k, &buf);
                try s.dev.wr(at + k, &buf);
            }
            try s.dev.rd(e.lba, &buf);
            var nh = h;
            nh.epoch = epoch;
            sealHead(&nh);
            @memcpy(buf[0..@sizeOf(RecHead)], std.mem.asBytes(&nh));
            try s.dev.wr(at, &buf);
            moves.appendAssumeCapacity(.{ .name = kv.key_ptr.*, .lba = at });
            at += n;
        }
        // An end mark: a sector that is no record, so that the mount stops
        // there and not at an old record of an earlier epoch.
        @memset(&buf, 0);
        if (at < s.halfEnd(to)) try s.dev.wr(at, &buf);
        try writeHalfHead(s.dev, s.halfStart(to), epoch);
        s.half = to;
        s.epoch = epoch;
        s.next = at;
        for (moves.items) |m| {
            if (m.lba) |lba| {
                s.index.getPtr(m.name).?.lba = lba;
            } else if (s.index.fetchRemove(m.name)) |kv| s.gpa.free(kv.key);
        }
    }
};

fn recordSectors(name_len: usize, data_len: usize) u32 {
    return @intCast((@sizeOf(RecHead) + name_len + data_len + ss - 1) / ss);
}

fn sealHead(h: *RecHead) void {
    h.head_crc = Crc.hash(std.mem.asBytes(h)[0..@offsetOf(RecHead, "head_crc")]);
}

fn headOk(h: *const RecHead, epoch: u32) bool {
    if (!std.mem.eql(u8, &h.magic, rec_magic) or h.epoch != epoch) return false;
    if (h.kind != 1 and h.kind != 2) return false;
    if (h.name_len == 0 or h.name_len > max_name) return false;
    return h.head_crc == Crc.hash(std.mem.asBytes(h)[0..@offsetOf(RecHead, "head_crc")]);
}

/// Writes a record at LBA: the sectors after the first, then the first,
/// which holds the head.
fn writeRecord(dev: bootfile.Dev, lba: u32, epoch: u32, seq: u64, kind: Kind, name: []const u8, data: []const u8) bootfile.Error!void {
    var h: RecHead = .{
        .magic = rec_magic.*,
        .epoch = epoch,
        .seq = seq,
        .kind = @backingInt(kind),
        .name_len = @intCast(name.len),
        .data_len = @intCast(data.len),
        .body_crc = 0,
        .head_crc = 0,
    };
    var crc = Crc.init();
    crc.update(name);
    crc.update(data);
    h.body_crc = crc.final();
    sealHead(&h);
    const n = recordSectors(name.len, data.len);
    var buf: [ss]u8 = undefined;
    var k: u32 = n;
    while (k > 0) {
        k -= 1;
        // The bytes of this sector: the head, the name, the data, in a
        // stream that starts at sector 0.
        const lo = @as(usize, k) * ss;
        @memset(&buf, 0);
        for (0..ss) |i| {
            const p = lo + i;
            buf[i] = if (p < @sizeOf(RecHead))
                std.mem.asBytes(&h)[p]
            else if (p < @sizeOf(RecHead) + name.len)
                name[p - @sizeOf(RecHead)]
            else if (p < @sizeOf(RecHead) + name.len + data.len)
                data[p - @sizeOf(RecHead) - name.len]
            else
                0;
        }
        try dev.wr(lba + k, &buf);
    }
}

/// The most sectors of one read command for the body of a file: 1 MiB.
/// The host of the card counts the blocks of a command with 16 bits.
const rest_sectors = 2048;

/// Reads the bytes of the record at LBA from its second sector on into
/// OUT: the whole sectors with commands of `rest_sectors`, then the last
/// part.
fn readRest(dev: bootfile.Dev, lba: u32, out: []u8) bootfile.Error!void {
    const whole = out.len / ss * ss;
    var done: usize = 0;
    while (done < whole) {
        const n = @min(rest_sectors * ss, whole - done);
        try dev.rd(lba + 1 + @as(u32, @intCast(done / ss)), out[done..][0..n]);
        done += n;
    }
    if (whole == out.len) return;
    var buf: [ss]u8 = undefined;
    try dev.rd(lba + 1 + @as(u32, @intCast(whole / ss)), &buf);
    @memcpy(out[whole..], buf[0 .. out.len - whole]);
}

/// The CRC of the body of a record, read `body_sectors` at a time.
fn bodyOk(dev: bootfile.Dev, lba: u32, h: *const RecHead) bootfile.Error!bool {
    var buf: [body_sectors * ss]u8 = undefined;
    var crc = Crc.init();
    const end = @sizeOf(RecHead) + @as(usize, h.name_len) + h.data_len;
    var at: usize = 0;
    while (at < end) {
        const n = @min(buf.len, end - at);
        try dev.rd(lba + @as(u32, @intCast(at / ss)), buf[0 .. (n + ss - 1) / ss * ss]);
        crc.update(buf[if (at == 0) @sizeOf(RecHead) else 0..n]);
        at += n;
    }
    return crc.final() == h.body_crc;
}

const body_sectors = 32;

/// A record whose head is valid, and whose body has no check yet.
const Pending = struct {
    at: u32,
    head: RecHead,
    name: [max_name]u8,

    fn note(r: *const Pending, s: *Store) Error!void {
        try s.note(@fromBackingInt(@intCast(r.head.kind)), r.name[0..r.head.name_len], r.at, r.head.data_len);
        s.seq = @max(s.seq, r.head.seq);
    }
};

/// The records at the end of the log whose bodies the mount checks.
const checked = 4;

fn writeHalfHead(dev: bootfile.Dev, lba: u32, epoch: u32) bootfile.Error!void {
    var buf: [ss]u8 = @splat(0);
    @memcpy(buf[0..8], head_magic);
    std.mem.writeInt(u32, buf[8..12], epoch, .little);
    std.mem.writeInt(u32, buf[12..16], Crc.hash(buf[0..12]), .little);
    try dev.wr(lba, &buf);
}

fn readHalfHead(dev: bootfile.Dev, lba: u32) bootfile.Error!?u32 {
    var buf: [ss]u8 = undefined;
    try dev.rd(lba, &buf);
    if (!std.mem.eql(u8, buf[0..8], head_magic)) return null;
    if (std.mem.readInt(u32, buf[12..16], .little) != Crc.hash(buf[0..12])) return null;
    return std.mem.readInt(u32, buf[8..12], .little);
}

/// Opens the store in the SECTORS sectors from BASE. A file with no valid
/// half becomes an empty store.
pub fn open(gpa: std.mem.Allocator, dev: bootfile.Dev, base: u32, sectors: u32) Error!Store {
    var s: Store = .{ .dev = dev, .gpa = gpa, .base = base, .sectors = sectors & ~@as(u32, 1) };
    errdefer s.deinit();
    const e0 = try readHalfHead(dev, s.halfStart(0));
    const e1 = try readHalfHead(dev, s.halfStart(1));
    if (e0 == null and e1 == null) {
        try writeHalfHead(dev, s.halfStart(0), 1);
        var z: [ss]u8 = @splat(0);
        try dev.wr(s.halfStart(0) + 1, &z);
        s.half = 0;
        s.epoch = 1;
        s.next = s.halfStart(0) + 1;
        return s;
    }
    s.half = if (e1 != null and (e0 == null or e1.? > e0.?)) 1 else 0;
    s.epoch = (if (s.half == 1) e1 else e0).?;
    var at = s.halfStart(s.half) + 1;
    var buf: [ss]u8 = undefined;
    // The last records, a ring: `count` is the number of the records so far.
    var last: [checked]Pending = undefined;
    var count: usize = 0;
    while (at < s.halfEnd(s.half)) {
        try dev.rd(at, &buf);
        const h = std.mem.bytesToValue(RecHead, buf[0..@sizeOf(RecHead)]);
        if (!headOk(&h, s.epoch)) break;
        const n = recordSectors(h.name_len, h.data_len);
        if (at + n > s.halfEnd(s.half)) break;
        const r = &last[count % checked];
        if (count >= checked) try r.note(&s);
        r.at = at;
        r.head = h;
        @memcpy(r.name[0..h.name_len], buf[@sizeOf(RecHead)..][0..h.name_len]);
        count += 1;
        at += n;
    }
    for (count -| checked..count) |i| {
        const r = &last[i % checked];
        if (!try bodyOk(dev, r.at, &r.head)) {
            // The log ends before the first record that is not whole.
            at = r.at;
            break;
        }
        try r.note(&s);
    }
    s.next = at;
    return s;
}

// ---- Tests: a card in memory ----

const Mem = struct {
    bytes: []u8,
    /// Writes fail after this count, as at a power cut.
    cut_after: ?u32 = null,
    writes: u32 = 0,
    reads: u32 = 0,
    /// The most sectors of one read, as the host of the card has a limit.
    most: usize = std.math.maxInt(usize),

    fn dev(m: *Mem) bootfile.Dev {
        return .{ .ctx = m, .readFn = rd, .writeFn = wr };
    }
    fn rd(ctx: ?*anyopaque, lba: u32, buf: []u8) bool {
        const m: *Mem = @ptrCast(@alignCast(ctx.?));
        m.reads += 1;
        if (buf.len / ss > m.most) return false;
        @memcpy(buf, m.bytes[@as(usize, lba) * ss ..][0..buf.len]);
        return true;
    }
    fn wr(ctx: ?*anyopaque, lba: u32, buf: []const u8) bool {
        const m: *Mem = @ptrCast(@alignCast(ctx.?));
        if (m.cut_after) |c| if (m.writes >= c) return false;
        m.writes += 1;
        @memcpy(m.bytes[@as(usize, lba) * ss ..][0..buf.len], buf);
        return true;
    }
};

const testing = std.testing;

test "files write, read back, change, and go away, also after a mount" {
    const gpa = testing.allocator;
    const bytes = try gpa.alloc(u8, 200 * ss);
    defer gpa.free(bytes);
    @memset(bytes, 0xaa);
    var m: Mem = .{ .bytes = bytes };
    {
        var s = try open(gpa, m.dev(), 10, 180);
        defer s.deinit();
        try s.put("settings.json", "{\"model\":\"x\"}");
        var big: [3000]u8 = undefined;
        for (&big, 0..) |*b, i| b.* = @truncate(i * 31);
        try s.put("programs/drums/main.tcl", &big);
        try s.put("settings.json", "{\"model\":\"y\"}");
        try s.remove("programs/drums/main.tcl");
        try s.put("note.txt", "hi");
    }
    var s = try open(gpa, m.dev(), 10, 180);
    defer s.deinit();
    var out: [64]u8 = undefined;
    const n = try s.read("settings.json", &out);
    try testing.expectEqualStrings("{\"model\":\"y\"}", out[0..n]);
    try testing.expectEqual(@as(?u32, null), s.size("programs/drums/main.tcl"));
    try testing.expectEqual(@as(?u32, 2), s.size("note.txt"));
    try testing.expectEqual(@as(u32, 2), s.index.count());
}

test "a power cut in a write keeps the files before it" {
    const gpa = testing.allocator;
    const bytes = try gpa.alloc(u8, 100 * ss);
    defer gpa.free(bytes);
    @memset(bytes, 0);
    var m: Mem = .{ .bytes = bytes };
    {
        var s = try open(gpa, m.dev(), 0, 100);
        defer s.deinit();
        try s.put("a", "one");
        // The next record has 3 sectors; the cut lets 2 go: the head,
        // which goes last, never lands.
        var big: [1200]u8 = @splat(7);
        m.cut_after = m.writes + 2;
        try testing.expectError(error.IoError, s.put("b", &big));
    }
    m.cut_after = null;
    var s = try open(gpa, m.dev(), 0, 100);
    defer s.deinit();
    try testing.expectEqual(@as(?u32, 3), s.size("a"));
    try testing.expectEqual(@as(?u32, null), s.size("b"));
    // The log goes on after "a".
    try s.put("c", "three");
    var s2 = try open(gpa, m.dev(), 0, 100);
    defer s2.deinit();
    try testing.expectEqual(@as(?u32, 5), s2.size("c"));
}

test "a record behind a damaged one does not come back" {
    const gpa = testing.allocator;
    const bytes = try gpa.alloc(u8, 100 * ss);
    defer gpa.free(bytes);
    @memset(bytes, 0);
    var m: Mem = .{ .bytes = bytes };
    {
        var s = try open(gpa, m.dev(), 0, 100);
        defer s.deinit();
        const a = s.next;
        try s.put("a", "one");
        try s.put("a", "two");
        try s.put("b", "old");
        // The head of the second record is damaged, so the next mount ends
        // the log before it, and "b" stands behind that end.
        bytes[(@as(usize, a) + 1) * ss] ^= 1;
    }
    {
        var s = try open(gpa, m.dev(), 0, 100);
        defer s.deinit();
        try testing.expectEqual(@as(u32, 1), s.index.count());
        try s.put("a", "new");
    }
    var out: [8]u8 = undefined;
    {
        var s = try open(gpa, m.dev(), 0, 100);
        defer s.deinit();
        try testing.expectEqual(@as(?u32, null), s.size("b"));
        try testing.expectEqualStrings("new", out[0..try s.read("a", &out)]);
        try s.put("b", "now");
    }
    var s = try open(gpa, m.dev(), 0, 100);
    defer s.deinit();
    try testing.expectEqualStrings("now", out[0..try s.read("b", &out)]);
    try testing.expectEqual(@as(u32, 2), s.index.count());
}

test "a mount reads one sector of each record, and the bodies of the last ones" {
    const gpa = testing.allocator;
    const bytes = try gpa.alloc(u8, 2000 * ss);
    defer gpa.free(bytes);
    @memset(bytes, 0);
    var m: Mem = .{ .bytes = bytes };
    var data: [10_000]u8 = undefined;
    for (&data, 0..) |*b, i| b.* = @truncate(i * 7);
    var lba: [40]u32 = undefined;
    {
        var s = try open(gpa, m.dev(), 0, 2000);
        defer s.deinit();
        for (&lba, 0..) |*l, i| {
            var name: [8]u8 = undefined;
            l.* = s.next;
            try s.put(std.fmt.bufPrint(&name, "f{d}", .{i}) catch unreachable, &data);
        }
    }
    m.reads = 0;
    var out: [10_000]u8 = undefined;
    {
        var s = try open(gpa, m.dev(), 0, 2000);
        defer s.deinit();
        try testing.expectEqual(@as(u32, 40), s.index.count());
        // Two heads of the halves, 40 heads and the end, and 4 bodies of
        // 20 sectors.
        try testing.expectEqual(@as(u32, 2 + 41 + 4), m.reads);
        try testing.expectEqual(data.len, try s.read("f0", &out));
        try testing.expectEqualSlices(u8, &data, &out);
    }
    // A byte of an old file changed: the other files stay, and a read of
    // the file is an error.
    bytes[(@as(usize, lba[3]) + 5) * ss] ^= 1;
    // The body of the second to last file did not reach the card: the
    // log ends before it.
    @memset(bytes[(@as(usize, lba[38]) + 2) * ss ..][0..ss], 0);
    var s = try open(gpa, m.dev(), 0, 2000);
    defer s.deinit();
    try testing.expectEqual(@as(u32, 38), s.index.count());
    try testing.expectEqual(lba[38], s.next);
    try testing.expectError(error.IoError, s.read("f3", &out));
    try testing.expectEqual(data.len, try s.read("f37", &out));
}

test "a full half compacts into the other, and a mount takes the new one" {
    const gpa = testing.allocator;
    const bytes = try gpa.alloc(u8, 40 * ss);
    defer gpa.free(bytes);
    @memset(bytes, 0);
    var m: Mem = .{ .bytes = bytes };
    {
        var s = try open(gpa, m.dev(), 0, 40);
        defer s.deinit();
        // 20 sectors a half: 19 for records. 30 writes of one name need
        // many compactions.
        var i: u32 = 0;
        while (i < 30) : (i += 1) {
            var b: [8]u8 = undefined;
            try s.put("counter", std.fmt.bufPrint(&b, "{d}", .{i}) catch unreachable);
            try s.put("keep", "k");
        }
        try testing.expect(s.epoch > 1);
    }
    var s = try open(gpa, m.dev(), 0, 40);
    defer s.deinit();
    var out: [8]u8 = undefined;
    const n = try s.read("counter", &out);
    try testing.expectEqualStrings("29", out[0..n]);
    try testing.expectEqual(@as(?u32, 1), s.size("keep"));
}

test "a damaged file does not take a good one with it at a compaction" {
    const gpa = testing.allocator;
    const files = 20;
    const bytes = try gpa.alloc(u8, 200 * ss);
    defer gpa.free(bytes);
    var data: [700]u8 = undefined;
    for (&data, 0..) |*b, i| b.* = @truncate(i * 13);
    var out: [700]u8 = undefined;
    // Each file in turn is the damaged one, but not the last `checked`:
    // the mount ends the log at one of those.
    for (0..files - checked) |bad| {
        @memset(bytes, 0);
        var m: Mem = .{ .bytes = bytes };
        var lba: [files]u32 = undefined;
        {
            var s = try open(gpa, m.dev(), 0, 200);
            defer s.deinit();
            for (&lba, 0..) |*l, i| {
                var name: [8]u8 = undefined;
                l.* = s.next;
                try s.put(std.fmt.bufPrint(&name, "f{d}", .{i}) catch unreachable, &data);
            }
        }
        bytes[(@as(usize, lba[bad]) + 1) * ss] ^= 1;
        {
            var s = try open(gpa, m.dev(), 0, 200);
            defer s.deinit();
            // 99 sectors of a half are for records, and the files have 40.
            // A file of 25 sectors fits two times, and the third write
            // compacts the half.
            var junk: [24 * ss]u8 = @splat(3);
            for (0..3) |_| try s.put("junk", &junk);
            try testing.expectEqual(@as(u32, 2), s.epoch);
            try testing.expectEqual(@as(u32, files), s.index.count());
        }
        var s = try open(gpa, m.dev(), 0, 200);
        defer s.deinit();
        try testing.expectEqual(@as(u32, files), s.index.count());
        for (0..files) |i| {
            var name: [8]u8 = undefined;
            const n = std.fmt.bufPrint(&name, "f{d}", .{i}) catch unreachable;
            if (i == bad) {
                try testing.expectEqual(@as(?u32, null), s.size(n));
            } else {
                try testing.expectEqual(data.len, try s.read(n, &out));
                try testing.expectEqualSlices(u8, &data, &out);
            }
        }
    }
}

test "a compaction that has no room leaves the store as it was" {
    const gpa = testing.allocator;
    const bytes = try gpa.alloc(u8, 40 * ss);
    defer gpa.free(bytes);
    @memset(bytes, 0);
    var m: Mem = .{ .bytes = bytes };
    var s = try open(gpa, m.dev(), 0, 40);
    defer s.deinit();
    var data: [4 * ss]u8 = @splat(5);
    try s.put("a", &data);
    try s.put("b", &data);
    try s.put("c", &data);
    // 19 sectors for records, 15 are full: 6 more do not fit, also not
    // after a compaction.
    var big: [5 * ss]u8 = @splat(6);
    try testing.expectError(error.NoSpace, s.put("big", &big));
    try testing.expectEqual(@as(u32, 1), s.epoch);
    var out: [4 * ss]u8 = undefined;
    for ([_][]const u8{ "a", "b", "c" }) |name| {
        try testing.expectEqual(data.len, try s.read(name, &out));
        try testing.expectEqualSlices(u8, &data, &out);
    }
}

test "a large file is read with commands of at most 1 MiB" {
    const gpa = testing.allocator;
    const sectors = 2 * (3 * rest_sectors + 8);
    const bytes = try gpa.alloc(u8, sectors * ss);
    defer gpa.free(bytes);
    @memset(bytes, 0);
    var m: Mem = .{ .bytes = bytes };
    var s = try open(gpa, m.dev(), 0, sectors);
    defer s.deinit();
    // Two commands of 1 MiB, one of 700 sectors, and a part of a sector.
    const data = try gpa.alloc(u8, (2 * rest_sectors + 700) * ss + 300);
    defer gpa.free(data);
    for (data, 0..) |*b, i| b.* = @truncate(i *% 2654435761 >> 13);
    try s.put("chart.pack", data);
    const out = try gpa.alloc(u8, data.len);
    defer gpa.free(out);
    m.most = rest_sectors;
    m.reads = 0;
    try testing.expectEqual(data.len, try s.read("chart.pack", out));
    try testing.expectEqualSlices(u8, data, out);
    // The head, three commands for the whole sectors, and the last part.
    try testing.expectEqual(@as(u32, 5), m.reads);
}
