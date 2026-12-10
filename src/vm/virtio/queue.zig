//! The guest memory and the split virtqueue of virtio 1.2 (section 2.7),
//! for the devices of `ztcl::vm` on each hypervisor that gives the guest
//! its devices on virtio-mmio (KVM, the Windows Hypervisor Platform).
//!
//! The guest is not trusted: each address and length that the guest
//! gives goes through `Mem.slice`, which checks it against the guest
//! memory. A ring index wraps at 2^16, and a slot is the index modulo
//! the queue size.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");

pub const Mem = struct {
    base: [*]u8,
    size: u64,

    /// The bytes at a guest address, or null if a byte is outside the
    /// memory.
    pub fn slice(m: Mem, gpa: u64, len: u64) ?[]u8 {
        if (gpa > m.size or len > m.size - gpa) return null;
        return m.base[@intCast(gpa)..@intCast(gpa + len)];
    }

    pub fn ptr(m: Mem, comptime T: type, gpa: u64) ?*align(1) T {
        const s = m.slice(gpa, @sizeOf(T)) orelse return null;
        return @ptrCast(s.ptr);
    }

    pub fn put(m: Mem, comptime T: type, gpa: u64, v: T) void {
        std.mem.writeInt(T, m.base[@intCast(gpa)..][0..@sizeOf(T)], v, .little);
    }
};

pub const desc_f_next = 1;
pub const desc_f_write = 2;
pub const max_queue = 256;

pub const Queue = struct {
    num: u32 = 0,
    ready: bool = false,
    desc: u64 = 0,
    avail: u64 = 0,
    used: u64 = 0,
    last_avail: u16 = 0,
    /// VIRTIO_F_RING_EVENT_IDX (section 2.7.10): the driver asks for an
    /// interrupt with `used_event` at the end of the available ring, and
    /// the device asks for a notify with `avail_event` at the end of the
    /// used ring.
    event_idx: bool = false,
    /// The used entries that `addUsed` wrote and `publish` did not.
    pending: u16 = 0,
    /// The used index at the last interrupt of `needIrq`.
    signaled: u16 = 0,

    const Desc = extern struct { addr: u64, len: u32, flags: u16, next: u16 };

    /// The index of the next chain that the driver made available, or
    /// null when there is none.
    pub fn next(q: *Queue, m: Mem) ?u16 {
        if (!q.ready or q.num == 0) return null;
        const idx_p = m.ptr(u16, q.avail + 2) orelse return null;
        const idx = @atomicLoad(u16, @as(*u16, @ptrCast(@alignCast(idx_p))), .acquire);
        if (idx == q.last_avail) return null;
        // The driver has at most `num` chains available (section 2.7.6):
        // a larger count is an index of a broken or hostile driver, and
        // the device takes no chain, so one notify cannot make it walk
        // 65,535 chains.
        if (idx -% q.last_avail > q.num) return null;
        const slot = q.avail + 4 + 2 * @as(u64, q.last_avail % q.num);
        const head = (m.ptr(u16, slot) orelse return null).*;
        q.last_avail +%= 1;
        return head;
    }

    pub fn descAt(q: *Queue, m: Mem, i: u16) ?Desc {
        if (i >= q.num) return null;
        const d = m.ptr(Desc, q.desc + 16 * @as(u64, i)) orelse return null;
        return d.*;
    }

    /// Puts a chain in the used ring with `len` bytes written.
    pub fn putUsed(q: *Queue, m: Mem, head: u16, len: u32) void {
        if (!q.ready) return;
        const idx_p = m.ptr(u16, q.used + 2) orelse return;
        const idx: *u16 = @ptrCast(@alignCast(idx_p));
        const cur = idx.*;
        const elem = q.used + 4 + 8 * @as(u64, cur % q.num);
        if (m.slice(elem, 8) == null) return;
        m.put(u32, elem, head);
        m.put(u32, elem + 4, len);
        @atomicStore(u16, idx, cur +% 1, .release);
    }

    /// The used index, for a ready queue only: `valid` checked the
    /// alignment of its rings.
    fn usedIdx(q: *Queue, m: Mem) ?*u16 {
        if (!q.ready) return null;
        const p = m.ptr(u16, q.used + 2) orelse return null;
        return @ptrCast(@alignCast(p));
    }

    /// Writes a used entry after the ones that `addUsed` wrote, with no
    /// change to the used index. The driver sees the entries at
    /// `publish`, so a frame in several buffers appears all at once.
    pub fn addUsed(q: *Queue, m: Mem, head: u16, len: u32) void {
        const idx = q.usedIdx(m) orelse return;
        const elem = q.used + 4 + 8 * @as(u64, (idx.* +% q.pending) % q.num);
        if (m.slice(elem, 8) == null) return;
        m.put(u32, elem, head);
        m.put(u32, elem + 4, len);
        q.pending +%= 1;
    }

    /// Makes the entries of `addUsed` visible to the driver.
    pub fn publish(q: *Queue, m: Mem) void {
        if (q.pending == 0) return;
        const idx = q.usedIdx(m) orelse return;
        @atomicStore(u16, idx, idx.* +% q.pending, .release);
        q.pending = 0;
    }

    /// Whether the driver wants an interrupt for the used entries since
    /// the last call: with event index, when the used index went past
    /// `used_event`; with no event index, when the driver did not set
    /// VIRTQ_AVAIL_F_NO_INTERRUPT.
    pub fn needIrq(q: *Queue, m: Mem) bool {
        const idx = q.usedIdx(m) orelse return false;
        // The driver writes used_event before it reads the used index,
        // so the device reads it after it wrote the used index.
        _ = @atomicRmw(u16, idx, .Add, 0, .seq_cst);
        const new = idx.*;
        const old = q.signaled;
        q.signaled = new;
        if (new == old) return false;
        if (!q.event_idx) {
            const flags = (m.ptr(u16, q.avail) orelse return true).*;
            return flags & 1 == 0;
        }
        const ev = (m.ptr(u16, q.avail + 4 + 2 * @as(u64, q.num)) orelse return true).*;
        return new -% ev -% 1 < new -% old;
    }

    /// With event index, asks the driver for a notify at the next chain
    /// after the ones that the device read, and gives true when the
    /// driver made a chain available in the meantime. The device then
    /// reads the ring again, so no notify is lost.
    pub fn arm(q: *Queue, m: Mem) bool {
        if (!q.ready) return false;
        if (q.event_idx) {
            const at = q.used + 4 + 8 * @as(u64, q.num);
            const p = m.ptr(u16, at) orelse return false;
            @atomicStore(u16, @as(*u16, @ptrCast(@alignCast(p))), q.last_avail, .seq_cst);
        }
        const ip = m.ptr(u16, q.avail + 2) orelse return false;
        const idx = @atomicLoad(u16, @as(*u16, @ptrCast(@alignCast(ip))), .seq_cst);
        // A count past `num` gives no chain in `next`, so it is no new
        // chain here: a loop of `next` and `arm` ends.
        return idx != q.last_avail and idx -% q.last_avail <= q.num;
    }

    /// As `arm`, for a device that needs more than `have` chains (it
    /// read `have` chains, found them too few, and gave them back): the
    /// driver notifies when it makes chain `have` + 1 available, and the
    /// call gives true when it is available now.
    pub fn armAt(q: *Queue, m: Mem, have: u16) bool {
        // Only `valid` checks the alignment of the rings, and it runs when
        // the driver sets the queue ready. A queue that is not ready can
        // have an avail ring at an odd address.
        if (!q.ready) return false;
        if (q.event_idx) {
            const at = q.used + 4 + 8 * @as(u64, q.num);
            const p = m.ptr(u16, at) orelse return false;
            @atomicStore(u16, @as(*u16, @ptrCast(@alignCast(p))), q.last_avail +% have, .seq_cst);
        }
        const ip = m.ptr(u16, q.avail + 2) orelse return false;
        return @atomicLoad(u16, @as(*u16, @ptrCast(@alignCast(ip))), .seq_cst) -% q.last_avail > have;
    }

    /// Gives back the last `k` chains of `next`, for a device that read
    /// chains and then found them too few.
    pub fn unget(q: *Queue, k: u16) void {
        q.last_avail -%= k;
    }

    /// Checks that the rings fit in the guest memory and have the
    /// alignment of section 2.7 (16, 2, and 4 bytes), and that the size
    /// is a power of 2, when the driver sets the queue ready. The atomic
    /// access to the ring indexes needs the alignment.
    pub fn valid(q: *const Queue, m: Mem) bool {
        if (q.num == 0 or q.num > max_queue or !std.math.isPowerOfTwo(q.num)) return false;
        if (q.desc % 16 != 0 or q.avail % 2 != 0 or q.used % 4 != 0) return false;
        return m.slice(q.desc, 16 * @as(u64, q.num)) != null and
            m.slice(q.avail, 6 + 2 * @as(u64, q.num)) != null and
            m.slice(q.used, 6 + 8 * @as(u64, q.num)) != null;
    }
};

/// A chain of descriptors as host slices: the readable part, then the
/// writable part.
pub const Chain = struct {
    /// A chain has at most one descriptor for each entry of its queue
    /// (virtio 1.2, 2.7.13), so a longer walk has a loop. With 64, a 9p
    /// request of msize 262,144 (64 pages and the headers) did not fit:
    /// the device answered with no bytes, and the request of the guest
    /// waited forever.
    pub const max = max_queue;
    /// The most bytes of one chain. The descriptors of a chain can name
    /// the same memory, so 256 of them with the size of the guest memory
    /// each gave one request far more bytes than the guest has. The
    /// largest request of a device here is a FUSE write of 1 MiB with
    /// its headers.
    pub const max_bytes = 16 << 20;
    bufs: [max][]u8 = undefined,
    writable: [max]bool = undefined,
    n: usize = 0,

    /// The chain at `head`, or null when it is malformed: a descriptor
    /// outside the guest memory or the queue, a loop, or more than
    /// `max_bytes` bytes.
    pub fn read(q: *Queue, m: Mem, head: u16) ?Chain {
        var c: Chain = .{};
        var i = head;
        var bytes: u64 = 0;
        while (c.n < max) {
            const d = q.descAt(m, i) orelse return null;
            bytes += d.len;
            if (bytes > max_bytes) return null;
            c.bufs[c.n] = m.slice(d.addr, d.len) orelse return null;
            c.writable[c.n] = d.flags & desc_f_write != 0;
            c.n += 1;
            if (d.flags & desc_f_next == 0) return c;
            i = d.next;
        }
        return null;
    }
};

test "virtio: a guest address outside the memory" {
    var buf: [4096]u8 = undefined;
    const mem: Mem = .{ .base = &buf, .size = buf.len };
    try std.testing.expect(mem.slice(4000, 96) != null);
    try std.testing.expect(mem.slice(4000, 97) == null);
    try std.testing.expect(mem.slice(std.math.maxInt(u64), 2) == null);
}

test "virtio: a queue that is not ready gives no chain and no arm, also with rings at odd addresses" {
    var buf: [65536]u8 align(4096) = @splat(0);
    const mem: Mem = .{ .base = &buf, .size = buf.len };
    // The driver wrote the addresses and did not set the queue ready, so
    // no check of the alignment ran. The avail index says 3 chains.
    var q: Queue = .{ .num = 8, .desc = 0x1000, .avail = 0x2001, .used = 0x3001, .event_idx = true };
    mem.put(u16, q.avail + 2, 3);
    try std.testing.expect(!q.ready);
    try std.testing.expect(q.next(mem) == null);
    try std.testing.expect(!q.arm(mem));
    try std.testing.expect(!q.armAt(mem, 0));
    try std.testing.expect(!q.armAt(mem, 2));
    q.putUsed(mem, 0, 4);
    // The used ring did not change: no event index and no element.
    for (buf[0x3000..0x3100]) |b| try std.testing.expectEqual(@as(u8, 0), b);
    // The same queue at even addresses and ready has the 3 chains.
    q = .{ .num = 8, .desc = 0x1000, .avail = 0x2000, .used = 0x3000, .event_idx = true, .ready = true };
    mem.put(u16, q.avail + 2, 3);
    try std.testing.expect(q.arm(mem));
    try std.testing.expect(q.armAt(mem, 2));
    try std.testing.expect(!q.armAt(mem, 3));
}

test "virtio: a queue with rings out of alignment or a bad size is not valid" {
    var buf: [65536]u8 = undefined;
    const mem: Mem = .{ .base = &buf, .size = buf.len };
    var q: Queue = .{ .num = 8, .desc = 0x1000, .avail = 0x2000, .used = 0x3000 };
    try std.testing.expect(q.valid(mem));
    q.avail = 0x2001;
    try std.testing.expect(!q.valid(mem));
    q.avail = 0x2000;
    q.used = 0x3002;
    try std.testing.expect(!q.valid(mem));
    q.used = 0x3000;
    q.desc = 0x1008;
    try std.testing.expect(!q.valid(mem));
    q.desc = 0x1000;
    q.num = 6;
    try std.testing.expect(!q.valid(mem));
    q.num = 0;
    try std.testing.expect(!q.valid(mem));
}

test "virtio: a chain of more than 16 MiB is malformed" {
    const buf = try std.testing.allocator.alignedAlloc(u8, .fromByteUnits(4096), 1 << 20);
    defer std.testing.allocator.free(buf);
    @memset(buf, 0);
    const mem: Mem = .{ .base = buf.ptr, .size = buf.len };
    var q: Queue = .{ .num = 256, .desc = 0x1000, .avail = 0x4000, .used = 0x8000, .ready = true };
    // 256 descriptors, and each one names the same 512 KiB.
    const link = struct {
        fn chain(m: Mem, count: u16) void {
            var i: u16 = 0;
            while (i < count) : (i += 1) {
                const at = 0x1000 + 16 * @as(u64, i);
                m.put(u64, at, 0x10000);
                m.put(u32, at + 8, 0x80000);
                m.put(u16, at + 12, if (i + 1 < count) desc_f_next | desc_f_write else desc_f_write);
                m.put(u16, at + 14, i + 1);
            }
        }
    };
    link.chain(mem, 256);
    try std.testing.expect(Chain.read(&q, mem, 0) == null);
    // 32 of them are 16 MiB: the limit.
    link.chain(mem, 32);
    try std.testing.expectEqual(@as(usize, 32), Chain.read(&q, mem, 0).?.n);
    link.chain(mem, 33);
    try std.testing.expect(Chain.read(&q, mem, 0) == null);
}
