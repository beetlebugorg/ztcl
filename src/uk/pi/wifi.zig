//! The Wi-Fi chip of the Pi Zero 2 W (a BCM43430B0 of the CYW43430
//! family) on the SDIO host of `sdio.zig`. The chip has its own ARM core
//! and runs a firmware of Broadcom; the host loads the firmware into the
//! RAM of the chip and then talks to it with messages on SDIO function 2.
//!
//! Step 1 (this file now): start the card, turn on function 1 (the
//! backplane: the registers and the RAM of the chip through a window of
//! 32 KB), ask for the ALP clock of the chip, and read the id of the
//! chip from the chipcommon core at 0x18000000. `status` tells how far
//! the start came, for the status of an app.
//!
//! The next steps: the firmware and the NVRAM into the RAM of the chip,
//! the start of its core, the HT clock and function 2, the control
//! messages (SDPCM and BCDC), the join, and a small IP stack. The
//! closed firmware is never in git: the build reads it from a folder.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const sdio = @import("sdio.zig");
pub const net = @import("net.zig");
const escan = @import("escan.zig");
const timer = @import("../a64/timer.zig");
const watchdog = @import("watchdog.zig");
const uart = @import("pl011.zig");

/// The state of the start, as text, in two cells: the driver runs on a
/// core of its own and writes the cell that the other cores do not read,
/// then flips the index (`statusText`).
var cells: [2][]const u8 = .{ "off", "off" };
var cur: u32 = 0;

fn setStatus(text: []const u8) void {
    const n = 1 - @atomicLoad(u32, &cur, .acquire);
    cells[n] = text;
    @atomicStore(u32, &cur, n, .release);
}

/// The state of the start, as text, from any core.
pub fn statusText() []const u8 {
    return cells[@atomicLoad(u32, &cur, .acquire)];
}
pub var chip_id: u32 = 0;
pub var chip_rev: u32 = 0;
var status_buf: [96]u8 = undefined;

// The registers of function 1 of the chip.
const sb_addr_low = 0x1000a;
const sb_addr_mid = 0x1000b;
const sb_addr_high = 0x1000c;
const chip_clock_csr = 0x1000e;
const alp_avail_req: u8 = 0x08;
const force_hw_clkreq_off: u8 = 0x20;
const force_alp: u8 = 0x01;
const alp_avail: u8 = 0x40;
/// The flag of a 4-byte access of the backplane through the window.
const access_32: u17 = 0x8000;

const chipcommon: u32 = 0x1800_0000;

/// Starts the chip, then, with a firmware, loads it and starts its core.
/// `fw` is the firmware, `nvram` the text of the board setup of the chip.
/// Without a firmware nothing here calls `watchdog.tick`, so a watchdog
/// that the image before handed over stops.
pub fn init(fw: []const u8, nvram: []const u8) void {
    if (fw.len == 0) watchdog.stop();
    probe();
    if (chip_id == 0) return;
    if (fw.len == 0) {
        setStatus(std.fmt.bufPrint(&status_buf, "chip {x} rev {d}; no firmware in this build", .{ chip_id, chip_rev }) catch "no firmware");
        return;
    }
    load(fw, nvram);
}

/// `init`, then a join of the network `ssid` with the WPA2 password
/// `pass` (step 3). The status tells the last step that worked.
pub fn initJoin(fw: []const u8, nvram: []const u8, clm: []const u8, ssid: []const u8, pass: []const u8) void {
    init(fw, nvram);
    if (!f2_ready) return;
    watchdog.start();
    // With no network, the board runs on with no watchdog.
    defer watchdog.stop();
    if (clm.len > 0 and !clmLoad(clm)) return;
    if (ssid.len == 0) return;
    // A scan can miss the network (status 3: no network): try again.
    var tries: u32 = 0;
    while (tries < 5) : (tries += 1) {
        joined = false;
        keyed = false;
        join_fail = 0;
        if (join(ssid, pass)) serve(ssid);
        delayUs(2_000_000);
    }
}

/// Loads the CLM blob, the rules of the radio for each country, with the
/// iovar "clmload" in chunks. Each chunk has a header: the flags (the
/// version of the handler, 0x1000, with 2 on the first chunk and 4 on the
/// last), the type 2 (CLM), the length, and a CRC of 0.
fn clmLoad(clm: []const u8) bool {
    setStatus("loading the CLM blob");
    // A frame stays at 512 bytes: 12 SDPCM + 16 BCDC + 8 name + 12 head.
    const chunk = 448;
    var buf: [12 + chunk]u8 = undefined;
    var off: usize = 0;
    while (off < clm.len) {
        const n = @min(chunk, clm.len - off);
        var flag: u16 = 0x1000;
        if (off == 0) flag |= 2;
        if (off + n == clm.len) flag |= 4;
        std.mem.writeInt(u16, buf[0..2], flag, .little);
        std.mem.writeInt(u16, buf[2..4], 2, .little);
        std.mem.writeInt(u32, buf[4..8], @intCast(n), .little);
        std.mem.writeInt(u32, buf[8..12], 0, .little);
        @memcpy(buf[12..][0..n], clm[off..][0..n]);
        if (!iovar("clmload", buf[0 .. 12 + n])) {
            fail("the chip did not take the CLM blob");
            return false;
        }
        off += n;
    }
    return true;
}

fn probe() void {
    if (!sdio.init()) return fail(sdio.err);
    setStatus("sdio card up");
    // Function 1 on (CCCR 0x02), then wait for it (CCCR 0x03).
    if (!sdio.cmd52(true, 0, 0x02, 0x02, null)) return fail("function 1 did not turn on");
    if (!waitByte(0, 0x03, 0x02)) return fail("function 1 did not get ready");
    // Blocks of 64 bytes for function 1 (FBR 0x110).
    _ = sdio.cmd52(true, 0, 0x110, 64, null);
    _ = sdio.cmd52(true, 0, 0x111, 0, null);
    if (!sdio.cmd52(true, 1, chip_clock_csr, force_hw_clkreq_off | alp_avail_req, null)) return fail("no write to the clock register of the chip");
    if (!waitByte(1, chip_clock_csr, alp_avail)) return fail("the chip gave no ALP clock");
    _ = sdio.cmd52(true, 1, chip_clock_csr, force_hw_clkreq_off | force_alp, null);
    const id = read32(chipcommon) orelse return fail("no read of the chip id");
    chip_id = id & 0xffff;
    chip_rev = (id >> 16) & 0xf;
    setStatus(std.fmt.bufPrint(&status_buf, "chip {x} rev {d}, ALP clock", .{ chip_id, chip_rev }) catch "chip found");
}

/// Sets the status to WHY, with the command and the status of the last
/// answer of the firmware after the start of the messages.
fn fail(why: []const u8) void {
    if (last_cmd == 0) return setStatus(why);
    setStatus(std.fmt.bufPrint(&status_buf, "{s} (cmd {d}, status {d})", .{ why, last_cmd, last_status }) catch why);
}

fn waitByte(func: u3, addr: u17, bits: u8) bool {
    const t0 = timer.monoNow(null);
    while (timer.monoNow(null) - t0 < 500_000) {
        var b: u8 = 0;
        if (sdio.cmd52(false, func, addr, 0, &b) and b & bits == bits) return true;
    }
    return false;
}

/// Points the window of function 1 at the 32 KB of the backplane that
/// holds `addr`.
fn window(addr: u32) bool {
    return sdio.cmd52(true, 1, sb_addr_low, @truncate((addr >> 8) & 0x80), null) and
        sdio.cmd52(true, 1, sb_addr_mid, @truncate(addr >> 16), null) and
        sdio.cmd52(true, 1, sb_addr_high, @truncate(addr >> 24), null);
}

/// Reads a 32-bit register of the backplane.
pub fn read32(addr: u32) ?u32 {
    if (!window(addr)) return null;
    var b: [4]u8 align(4) = undefined;
    if (!sdio.cmd53(false, 1, @as(u17, @truncate(addr & 0x7fff)) | access_32, &b)) return null;
    return std.mem.readInt(u32, &b, .little);
}

/// Writes a 32-bit register of the backplane.
pub fn write32(addr: u32, v: u32) bool {
    if (!window(addr)) return false;
    var b: [4]u8 align(4) = undefined;
    std.mem.writeInt(u32, &b, v, .little);
    return sdio.cmd53(true, 1, @as(u17, @truncate(addr & 0x7fff)) | access_32, &b);
}

// The cores of the chip and the registers of their wrappers.
const arm_core: u32 = 0x1800_3000;
const socsram: u32 = 0x1800_4000;
const wrapper: u32 = 0x10_0000;
const ioctrl: u32 = 0x408;
const resetctrl: u32 = 0x800;
const sicf_fgc: u32 = 0x2;
const sicf_clock_en: u32 = 0x1;
const ram_size: u32 = 0x8_0000;
const ht_avail_req: u8 = 0x10;
const ht_avail: u8 = 0x80;

fn coreDisable(core: u32) bool {
    const rc = read32(core + wrapper + resetctrl) orelse return false;
    if (rc & 1 != 0) return true;
    if (!write32(core + wrapper + ioctrl, 0)) return false;
    _ = read32(core + wrapper + ioctrl);
    if (!write32(core + wrapper + resetctrl, 1)) return false;
    delayUs(10);
    return true;
}

fn coreReset(core: u32) bool {
    if (!coreDisable(core)) return false;
    if (!write32(core + wrapper + ioctrl, sicf_fgc | sicf_clock_en)) return false;
    _ = read32(core + wrapper + ioctrl);
    if (!write32(core + wrapper + resetctrl, 0)) return false;
    delayUs(10);
    if (!write32(core + wrapper + ioctrl, sicf_clock_en)) return false;
    _ = read32(core + wrapper + ioctrl);
    return true;
}

/// A wait that does not feed the watchdog. The loop of `serve` waits with it:
/// with `delayUs` there, a chip that said nothing for `chip_mute_limit`
/// seconds left the board up with no Wi-Fi, and no restart came.
fn idleUs(us: i64) void {
    const t0 = timer.monoNow(null);
    while (timer.monoNow(null) - t0 < us) {}
}

fn delayUs(us: i64) void {
    const t0 = timer.monoNow(null);
    while (timer.monoNow(null) - t0 < us) {}
    watchdog.tick();
}

/// Writes `data` into the RAM of the chip at `addr`, in pieces of 64
/// bytes that do not cross a window.
fn writeMem(addr0: u32, data: []const u8) bool {
    var addr = addr0;
    var off: usize = 0;
    var buf: [64]u8 align(4) = undefined;
    while (off < data.len) {
        const room = 0x8000 - (addr & 0x7fff);
        const n: usize = @min(@min(64, data.len - off), room);
        @memset(&buf, 0);
        @memcpy(buf[0..n], data[off..][0..n]);
        const len = (n + 3) & ~@as(usize, 3);
        if (!window(addr)) return false;
        if (!sdio.cmd53(true, 1, @as(u17, @truncate(addr & 0x7fff)) | access_32, buf[0..len])) return false;
        addr += @intCast(n);
        off += n;
    }
    return true;
}

/// The NVRAM text as the firmware reads it: each line key=value with a
/// zero after it, no comments, and a zero at the end, padded to 4 bytes.
fn nvramBytes(text: []const u8, out: []u8) usize {
    var n: usize = 0;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        if (n + line.len + 2 > out.len) break;
        @memcpy(out[n..][0..line.len], line);
        n += line.len;
        out[n] = 0;
        n += 1;
    }
    out[n] = 0;
    n += 1;
    while (n % 4 != 0) : (n += 1) out[n] = 0;
    return n;
}

var nv_buf: [4096]u8 = undefined;

/// Step 2: the firmware and the NVRAM into the RAM of the chip, the
/// start of its core, the HT clock, and function 2.
fn load(fw: []const u8, nvram: []const u8) void {
    if (!coreDisable(arm_core)) return fail("the core of the chip did not stop");
    if (!coreReset(socsram)) return fail("the RAM of the chip did not reset");
    // The 4343x chips: bank 3 of the RAM on, with no power down.
    _ = write32(socsram + 0x10, 3);
    _ = write32(socsram + 0x44, 0);
    setStatus("loading the firmware");
    if (!writeMem(0, fw)) return fail("the firmware did not load");
    const n = nvramBytes(nvram, &nv_buf);
    if (!writeMem(ram_size - 4 - @as(u32, @intCast(n)), nv_buf[0..n])) return fail("the NVRAM did not load");
    const words: u32 = @intCast(n / 4);
    if (!write32(ram_size - 4, (~words << 16) | (words & 0xffff))) return fail("the NVRAM size did not load");
    if (!coreReset(arm_core)) return fail("the core of the chip did not start");
    // The firmware runs: wait for its HT clock.
    _ = sdio.cmd52(true, 1, chip_clock_csr, ht_avail_req, null);
    if (!waitByte(1, chip_clock_csr, ht_avail)) return fail("the firmware gave no HT clock");
    // Function 2 on, with blocks of 512 bytes.
    _ = sdio.cmd52(true, 0, 0x210, 0x00, null);
    _ = sdio.cmd52(true, 0, 0x211, 0x02, null);
    if (!sdio.cmd52(true, 0, 0x02, 0x06, null)) return fail("function 2 did not turn on");
    if (!waitByte(0, 0x03, 0x04)) return fail("function 2 did not get ready");
    setStatus(std.fmt.bufPrint(&status_buf, "chip {x} rev {d}: firmware runs, F2 ready", .{ chip_id, chip_rev }) catch "firmware runs");
    f2_ready = true;
}

var f2_ready = false;

// ---- Step 3: the messages of the firmware ----
//
// Each message on function 2 starts with an SDPCM header of 12 bytes:
// the length and its complement (2 + 2 bytes), a sequence number, the
// channel (0 control, 1 event, 2 data), the length of the next frame,
// the length of the header, flow control, and the credit of the bus
// (the highest sequence number that the chip takes now). A control
// message then has a BCDC header of 16 bytes: the command, the length,
// the flags (the request id in the high 16 bits, bit 1 for a set), and
// the status. An iovar is a command (262 get, 263 set) whose data is a
// name with a zero after it, then the value.

const sdio_core: u32 = 0x1800_2000;
const int_status: u32 = 0x20;
const frame_ind: u32 = 0x40;
/// The firmware has data in the mailbox to the host (I_HMB_HOST_INT).
const host_int: u32 = 0x80;
const to_sb_mailbox: u32 = 0x40;
const to_host_mailbox_data: u32 = 0x4c;
const smb_int_ack: u32 = 1 << 1;
/// The count of the mails of the firmware, and the data of the last one.
pub var mails: u32 = 0;
pub var last_mail: u32 = 0;

/// Reads the mail of the firmware and acknowledges it (SMB_INT_ACK), as
/// the cyw43 driver of Embassy does. The firmware waits for the
/// acknowledgement: with none, it sends no more frames to the host,
/// while the frames of the host still go out.
fn hostMail() void {
    const d = read32(sdio_core + to_host_mailbox_data) orelse return;
    mails +%= 1;
    last_mail = d;
    if (d != 0) _ = write32(sdio_core + to_sb_mailbox, smb_int_ack);
    _ = write32(sdio_core + int_status, host_int);
}

const wlc_up = 2;
const wlc_set_infra = 20;
const wlc_set_pm = 86;
const wlc_set_auth = 22;
const wlc_set_ssid = 26;
const wlc_set_wsec = 134;
const wlc_set_wpa_auth = 165;
const wlc_set_var = 263;
const wlc_set_wsec_pmk = 268;

const ev_set_ssid = 0;
const ev_link = 16;
const ev_psk_sup = 46;

var tx_seq: u8 = 0;
var credit: u8 = 1;
var req_id: u16 = 0;
var txbuf: [512]u8 align(4) = undefined;
var rxbuf: [16 * 1024]u8 align(4) = undefined;

/// The F2 address of a transfer: the window of the chipcommon core with
/// the 4-byte flag, as for function 1; the FIFO of F2 does not read it.
const f2_addr: u17 = access_32;

fn f2Send(channel: u8, payload: []const u8) bool {
    const t0 = timer.monoNow(null);
    defer {
        tx_us += timer.monoNow(null) - t0;
        tx_n +%= 1;
    }
    const total = 12 + payload.len;
    if (total > txbuf.len) return false;
    // Wait for credit: the chip takes the sequence numbers below
    // `credit`, a window that wraps at 256. The wait reads frames for a
    // new credit, but it does not handle data frames: a data frame can
    // send an answer, which would wait here again inside this wait. It
    // keeps them in `held`, and `pollChip` handles them after the send.
    // A frame that does not fit is dropped.
    var tries: u32 = 0;
    while (!hasCredit() and tries < 10_000) : (tries += 1) {
        credit_waits +%= 1;
        while (f2Recv()) |f| {
            if (f.channel == 1) event(f.data);
            if (f.channel == 2) hold(f.data);
        }
        idleUs(20);
    }
    @memset(&txbuf, 0);
    const n: u16 = @intCast(total);
    std.mem.writeInt(u16, txbuf[0..2], n, .little);
    std.mem.writeInt(u16, txbuf[2..4], ~n, .little);
    txbuf[4] = tx_seq;
    txbuf[5] = channel;
    txbuf[7] = 12;
    @memcpy(txbuf[12..][0..payload.len], payload);
    tx_seq +%= 1;
    const len = (total + 3) & ~@as(usize, 3);
    return sdio.cmd53(true, 2, f2_addr, txbuf[0..len]);
}

/// Reads one frame of F2 when the chip has one. Gives its channel and
/// its payload (after the SDPCM header), or null.
var rx_more = false;

const F2Frame = struct { channel: u8, data: []u8 };

/// The time in the reads and the sends of frames, and their counts, for
/// the status: the cost of one frame on the bus.
pub var rx_us: i64 = 0;
pub var rx_n: u32 = 0;
pub var tx_us: i64 = 0;
pub var tx_n: u32 = 0;
pub var loops: u32 = 0;
var rx_check: u32 = 0;

fn f2Recv() ?F2Frame {
    const t0 = timer.monoNow(null);
    const f = f2RecvBus() orelse return null;
    rx_us += timer.monoNow(null) - t0;
    rx_n +%= 1;
    return f;
}

fn f2RecvBus() ?F2Frame {
    // The flag tells that frames came; it does not rise again for the
    // frames that wait behind the first one. So after a frame, the next
    // call reads again, until a read gives an empty header.
    // The header is read on each call, also with no flag: a frame that
    // waits behind others raises no flag, and it waited in the chip until
    // the next frame came. Then the queue of the chip filled and dropped
    // frames. An empty FIFO gives a length of 0. The flag is cleared on
    // each 32nd call only, as the read of the register costs four
    // commands on the bus.
    if (!rx_more) {
        rx_check +%= 1;
        if (rx_check % 32 == 0) {
            const st = read32(sdio_core + int_status) orelse return null;
            if (st & host_int != 0) hostMail();
            // Clear each bit that was read: the register is write 1 to
            // clear, so a bit that comes after the read stays.
            if (st & ~host_int != 0) _ = write32(sdio_core + int_status, st & ~host_int);
        }
    }
    rx_more = false;
    if (!sdio.cmd53(false, 2, f2_addr, rxbuf[0..4])) return abortFrame();
    const len = std.mem.readInt(u16, rxbuf[0..2], .little);
    const chk = std.mem.readInt(u16, rxbuf[2..4], .little);
    if (len == 0 and chk == 0) return null;
    if (len ^ chk != 0xffff or len < 12 or len > rxbuf.len) return abortFrame();
    rx_more = true;
    var got: usize = 4;
    while (got < len) {
        const want = @min(512, ((len - got) + 3) & ~@as(usize, 3));
        if (!sdio.cmd53(false, 2, f2_addr, rxbuf[got..][0..want])) return abortFrame();
        got += want;
    }
    // The credit of the header. A window larger than 0x40 is not real
    // (a header of the chip with no credit): take two more, as WHD does.
    credit = rxbuf[9];
    if (credit -% tx_seq > 0x40) credit = tx_seq +% 2;
    const hl = rxbuf[7];
    if (hl < 12 or hl > len) return null;
    return .{ .channel = rxbuf[5] & 0x0f, .data = rxbuf[hl..len] };
}

/// Ends a frame that was read in part: a failed read, a bad header, or a
/// frame larger than `rxbuf`. Else the next read starts in the middle of
/// the frame, each header after it is bad, and no frame comes again.
/// The bit RF_TERM of the frame control register of function 1 tells the
/// chip to drop the rest of the frame.
fn abortFrame() ?F2Frame {
    // Abort the transfer of function 2 (CCCR 0x06), then end the frame.
    _ = sdio.cmd52(true, 0, 0x06, 2, null);
    _ = sdio.cmd52(true, 1, frame_ctrl, rf_term, null);
    rx_aborts +%= 1;
    rx_more = true;
    return null;
}

const frame_ctrl = 0x1000d;
const rf_term: u8 = 0x01;
/// The count of the waits of 20 us for the credit of a send.
pub var credit_waits: u32 = 0;
/// The data frames that a wait for credit dropped.
pub var rx_dropped: u32 = 0;

/// True when the chip takes the sequence number `tx_seq`.
fn hasCredit() bool {
    const d = credit -% tx_seq;
    return d != 0 and d & 0x80 == 0;
}
/// The count of the frames that `abortFrame` ended.
pub var rx_aborts: u32 = 0;

/// The state of the join, from the events of the chip.
var joined = false;
var keyed = false;
var join_fail: u32 = 0;

/// Reads the frames that the chip has, and handles the events.
/// The data frames that a wait for credit read: a ring of slots, which
/// `pollChip` empties, oldest first.
const held_slots = 16;
var held: [held_slots][1600]u8 = undefined;
var held_len: [held_slots]u16 = @splat(0);
var held_first: usize = 0;
var held_n: usize = 0;

fn hold(d: []const u8) void {
    if (held_n == held_slots or d.len > held[0].len) {
        rx_dropped +%= 1;
        return;
    }
    const k = (held_first + held_n) % held_slots;
    @memcpy(held[k][0..d.len], d);
    held_len[k] = @intCast(d.len);
    held_n += 1;
}

/// Handles the held frames. A frame can send an answer, and the wait of
/// that send can hold more frames: the loop takes them too.
fn drainHeld() bool {
    var any = false;
    while (held_n > 0) {
        const k = held_first;
        held_first = (held_first + 1) % held_slots;
        held_n -= 1;
        // A copy: the wait of an answer can reuse the slot.
        var buf: [1600]u8 = undefined;
        const n = held_len[k];
        @memcpy(buf[0..n], held[k][0..n]);
        dataFrame(buf[0..n]);
        any = true;
    }
    return any;
}

fn pollChip() bool {
    var any = drainHeld();
    while (f2Recv()) |f| {
        any = true;
        if (f.channel == 1) event(f.data);
        if (f.channel == 2) dataFrame(f.data);
        if (drainHeld()) any = true;
    }
    return any;
}

/// An event: a BDC header (4 bytes, with the offset of the data in
/// words), an Ethernet header, a Broadcom header of 10 bytes, then the
/// event message, big-endian: version, flags, type, status, reason.
fn event(d: []u8) void {
    if (d.len < 4) return;
    const off = 4 + @as(usize, d[3]) * 4;
    if (d.len < off + 24 + 16) return;
    const m = d[off + 24 ..];
    const flags = std.mem.readInt(u16, m[2..4], .big);
    const kind = std.mem.readInt(u32, m[4..8], .big);
    const st = std.mem.readInt(u32, m[8..12], .big);
    switch (kind) {
        ev_set_ssid => {
            if (st == 0) joined = true else join_fail = st + 1;
        },
        ev_link => joined = flags & 1 != 0,
        ev_psk_sup => {
            if (st == 6) keyed = true;
        },
        escan.ev_escan_result => {
            const hdr = off + 24 + escan.event_header;
            if (d.len > hdr) escan.onEvent(st, d[hdr..]);
        },
        else => {},
    }
}

/// Sends a control command and waits for its answer. Gives false when
/// the chip gave an error or no answer.
/// The command and the status of the last answer of the firmware, for
/// the status text: a negative status is a BCME error code.
var last_cmd: u32 = 0;
var last_status: i32 = 0;

/// Where `ioctl` copies the data of the answer of a get, or null.
var reply: ?[]u8 = null;

fn ioctl(cmd: u32, set: bool, data: []const u8) bool {
    var msg: [500]u8 align(4) = undefined;
    last_cmd = cmd;
    last_status = 999;
    if (16 + data.len > msg.len) return false;
    req_id +%= 1;
    std.mem.writeInt(u32, msg[0..4], cmd, .little);
    std.mem.writeInt(u32, msg[4..8], @intCast(data.len), .little);
    std.mem.writeInt(u32, msg[8..12], (@as(u32, req_id) << 16) | (if (set) @as(u32, 2) else 0), .little);
    std.mem.writeInt(u32, msg[12..16], 0, .little);
    @memcpy(msg[16..][0..data.len], data);
    if (!f2Send(0, msg[0 .. 16 + data.len])) return false;
    const t0 = timer.monoNow(null);
    while (timer.monoNow(null) - t0 < 1_000_000) {
        if (f2Recv()) |f| {
            if (f.channel == 1) {
                event(f.data);
                continue;
            }
            if (f.channel == 2) {
                dataFrame(f.data);
                continue;
            }
            if (f.channel != 0 or f.data.len < 16) continue;
            const fl = std.mem.readInt(u32, f.data[8..12], .little);
            if (fl >> 16 != req_id) continue;
            last_status = std.mem.readInt(i32, f.data[12..16], .little);
            last_cmd = cmd;
            if (reply) |out| {
                const n = @min(out.len, f.data.len - 16);
                @memcpy(out[0..n], f.data[16..][0..n]);
            }
            return fl & 1 == 0;
        }
    }
    return false;
}

fn setU32(cmd: u32, v: u32) bool {
    var b: [4]u8 = undefined;
    std.mem.writeInt(u32, &b, v, .little);
    return ioctl(cmd, true, &b);
}

fn iovar(name: []const u8, value: []const u8) bool {
    var b: [480]u8 = undefined;
    if (name.len + 1 + value.len > b.len) return false;
    @memcpy(b[0..name.len], name);
    b[name.len] = 0;
    @memcpy(b[name.len + 1 ..][0..value.len], value);
    return ioctl(wlc_set_var, true, b[0 .. name.len + 1 + value.len]);
}

fn iovarU32(name: []const u8, v: u32) bool {
    var b: [4]u8 = undefined;
    std.mem.writeInt(u32, &b, v, .little);
    return iovar(name, &b);
}

/// A bsscfg iovar: the index of the configuration (0), then the value.
fn iovarBss(name: []const u8, v: u32) bool {
    var b: [8]u8 = undefined;
    std.mem.writeInt(u32, b[0..4], 0, .little);
    std.mem.writeInt(u32, b[4..8], v, .little);
    return iovar(name, &b);
}

/// Reads the iovar NAME into OUT (command 262, get).
/// Reads the 32-bit answer of the get command CMD.
fn getI32(cmd: u32) ?i32 {
    var out: [4]u8 = @splat(0);
    reply = &out;
    defer reply = null;
    if (!ioctl(cmd, false, &out)) return null;
    return std.mem.readInt(i32, &out, .little);
}

/// The signal strength in dBm and the rate of the link in units of
/// 500 kbit/s, read each second for the status.
pub var rssi: i32 = 0;
pub var rate: i32 = 0;
const wlc_get_rate = 12;
const wlc_get_rssi = 127;
const wlc_get_pm = 85;
/// The power save mode that the chip gives: 0 off, 1 and 2 on.
pub var pm: i32 = -1;

fn getVar(name: []const u8, out: []u8) bool {
    var b: [64]u8 = @splat(0);
    if (name.len + 1 > b.len or out.len > b.len) return false;
    @memcpy(b[0..name.len], name);
    reply = out;
    defer reply = null;
    return ioctl(262, false, b[0..@max(name.len + 1, out.len)]);
}

/// A data frame of channel 2: a BDC header of 4 bytes, the data offset
/// in words, then an Ethernet frame.
fn dataFrame(d: []u8) void {
    if (d.len < 4) return;
    const off = 4 + @as(usize, d[3]) * 4;
    if (off >= d.len) return;
    net.rx(d[off..]);
}

/// Class net: sends an Ethernet frame on channel 2, after a BDC header
/// (version 2).
pub fn send(f: []const u8) bool {
    var b: [1600]u8 = undefined;
    if (4 + f.len > b.len) return false;
    b[0] = 0x20;
    b[1] = 0;
    b[2] = 0;
    b[3] = 0;
    @memcpy(b[4..][0..f.len], f);
    return f2Send(2, b[0 .. 4 + f.len]);
}

/// The seconds with no answer from the chip, after which the watchdog
/// resets the board.
const chip_mute_limit = 30;

// The state of the loop of `serve` and `poll`.
var serve_ssid: []const u8 = "";
var next_show: i64 = 0;
var show_bufs: [2][240]u8 = undefined;
var show_which: usize = 0;
/// The seconds in a row with no answer from the chip. The loop of a dead
/// chip runs on, so it stops the watchdog ticks: the board then resets
/// and joins again, and the host can reach it.
var mute: u32 = 0;

/// The loop of the Wi-Fi core after the join: `poll`, and a short wait
/// when it found no work. It does not return.
pub fn serve(ssid: []const u8) noreturn {
    var addr: [6]u8 = undefined;
    if (getVar("cur_etheraddr", &addr)) net.mac = addr;
    net.send = send;
    serve_ssid = ssid;
    // No power save, also after the join: the join can turn it on again.
    _ = iovarU32("mpc", 0);
    _ = setU32(wlc_set_pm, 0);
    // This core has time for the serial line.
    uart.queued();
    serving.store(true, .release);
    while (true) {
        // A wait only when no frame came: a wait after each frame lets
        // the queue of the chip fill, and it drops frames.
        if (!poll()) idleUs(200);
    }
}

/// The work of a window of the SD card, which the Wi-Fi core runs
/// between two polls: the card and the chip share the host.
const CardJob = struct {
    f: *const fn (ctx: ?*anyopaque) void,
    ctx: ?*anyopaque,
    done: std.atomic.Value(bool) = .init(false),
};
var card_job = std.atomic.Value(?*CardJob).init(null);
var serving = std.atomic.Value(bool).init(false);

/// Runs F with the SD card attached. Before the loop of the Wi-Fi core
/// runs, it runs here; then the Wi-Fi core runs it between two polls,
/// and this core waits. One caller at a time.
pub fn withCard(f: *const fn (ctx: ?*anyopaque) void, ctx: ?*anyopaque) void {
    const sdcard = @import("sdcard.zig");
    if (!serving.load(.acquire)) {
        if (sdcard.attach()) {
            f(ctx);
            sdcard.detach();
        }
        return;
    }
    var job: CardJob = .{ .f = f, .ctx = ctx };
    card_job.store(&job, .release);
    while (!job.done.load(.acquire)) @import("smp.zig").rest(200);
}

fn cardWindow() void {
    const job = card_job.load(.acquire) orelse return;
    const sdcard = @import("sdcard.zig");
    if (sdcard.attach()) job.f(job.ctx);
    sdcard.detach();
    // The chip must answer on the host again: a read of CCCR 0 (the SDIO
    // revision). With no answer the Wi-Fi is gone, and the loop would
    // feed the watchdog with no link (2026-12-19: a card read over the
    // remote eval left the board up with no Wi-Fi). Then the watchdog
    // stops, and the board starts again from the card in 15 s.
    var rev: u8 = 0;
    if (!sdio.resumeHost() or !sdio.cmd52(false, 0, 0x00, 0, &rev)) {
        mute = chip_mute_limit;
        card_lost +%= 1;
    }
    card_job.store(null, .release);
    job.done.store(true, .release);
}

/// The card windows after which the chip did not answer.
pub var card_lost: u32 = 0;

/// One turn of the loop of the Wi-Fi core (class net): the serial line,
/// the frames of the chip, the stack, the watchdog, and the status each
/// second. True when a frame came.
/// A poll that the embedder adds to each turn of the loop of the Wi-Fi
/// core, such as the USB port (`usb.pollReports`).
pub var extra_poll: ?*const fn () void = null;

pub fn poll() bool {
    uart.drain();
    cardWindow();
    const busy = pollChip();
    if (escan.takeRequest()) {
        var req: [escan.request_len]u8 = undefined;
        escan.buildRequest(&req);
        if (!iovar("escan", &req)) escan.failed();
    }
    if (extra_poll) |f| f();
    loops +%= 1;
    @import("chain.zig").parkPoint();
    if (loops % 64 == 0 and mute < chip_mute_limit) watchdog.tick();
    const now = timer.monoNow(null);
    net.tick(now);
    // The status each second, from two buffers: the other cores read the
    // one that this core does not write.
    if (net.bound() and now >= next_show) {
        next_show = now + 1_000_000;
        if (getI32(wlc_get_rssi)) |v| {
            rssi = v;
            mute = 0;
            // The chip lives. The two reads after this one can take a second
            // each, and then no 64 polls come before the watchdog ends.
            watchdog.tick();
        } else {
            rssi = 0;
            mute += 1;
        }
        const new_rate = getI32(wlc_get_rate);
        const new_pm = getI32(wlc_get_pm);
        // Only the signal strength is missing: the chip still lives. The
        // board starts again when that lasts for `chip_mute_limit`.
        if (mute > 0 and mute < chip_mute_limit and (new_rate != null or new_pm != null)) watchdog.tick();
        rate = new_rate orelse 0;
        pm = new_pm orelse -1;
        show_which = 1 - show_which;
        var tmp: [220]u8 = undefined;
        setStatus(std.fmt.bufPrint(&show_bufs[show_which], "{s} {s}", .{ serve_ssid, net.describe(&tmp) }) catch "bound");
    }
    return busy;
}

pub const Bss = escan.Bss;

/// Asks for a network scan, from any core. False when a scan runs.
pub fn scanStart() bool {
    return escan.start();
}

/// A scan runs, from any core.
pub fn scanRunning() bool {
    return escan.isRunning();
}

/// The results of the last scan, strongest first, from any core.
pub fn scanResults(out: []Bss) usize {
    return escan.results(out);
}

/// Class net: the address of the chip.
pub fn mac() [6]u8 {
    return net.mac;
}

/// Class net: the link is up and the board has an address.
pub fn link() bool {
    return net.bound();
}

/// Class net: the state of the chip and the link, as text.
pub fn status() []const u8 {
    return statusText();
}

/// Step 3: a join of a WPA2 network, with the supplicant of the firmware.
fn join(ssid: []const u8, pass: []const u8) bool {
    setStatus("talking to the firmware");
    // All events on.
    const mask: [16]u8 = @splat(0xff);
    _ = iovar("event_msgs", &mask);
    // One frame for each read: no superframes (glom), which a burst of
    // frames can make.
    _ = iovarU32("bus:rxglom", 0);
    // The country: the world setting of the firmware.
    var cc: [12]u8 = @splat(0);
    @memcpy(cc[0..2], "XX");
    std.mem.writeInt(i32, cc[4..8], -1, .little);
    @memcpy(cc[8..10], "XX");
    _ = iovar("country", &cc);
    if (!ioctl(wlc_up, true, &.{})) {
        fail("the firmware did not answer the command UP");
        return false;
    }
    setStatus("firmware up; joining");
    // No power save: with it, the chip sleeps and the access point keeps
    // the frames for it, so a burst of frames loses many.
    _ = setU32(wlc_set_pm, 0);
    _ = setU32(wlc_set_wsec, 4); // AES
    _ = iovarBss("bsscfg:sup_wpa", 1);
    _ = iovarBss("bsscfg:sup_wpa2_eapver", 0xffff_ffff);
    _ = iovarBss("bsscfg:sup_wpa_tmo", 2500);
    delayUs(100_000);
    var pmk: [68]u8 = @splat(0);
    const pl: u16 = @intCast(@min(pass.len, 64));
    std.mem.writeInt(u16, pmk[0..2], pl, .little);
    std.mem.writeInt(u16, pmk[2..4], 1, .little); // a passphrase
    @memcpy(pmk[4..][0..pl], pass[0..pl]);
    if (!ioctl(wlc_set_wsec_pmk, true, &pmk)) {
        fail("the chip did not take the password");
        return false;
    }
    _ = setU32(wlc_set_infra, 1);
    _ = setU32(wlc_set_auth, 0);
    _ = setU32(wlc_set_wpa_auth, 0x80); // WPA2-PSK
    var ss: [36]u8 = @splat(0);
    const sl: u32 = @intCast(@min(ssid.len, 32));
    std.mem.writeInt(u32, ss[0..4], sl, .little);
    @memcpy(ss[4..][0..sl], ssid[0..sl]);
    if (!ioctl(wlc_set_ssid, true, &ss)) {
        fail("the chip did not take the SSID");
        return false;
    }
    const t0 = timer.monoNow(null);
    while (timer.monoNow(null) - t0 < 15_000_000) {
        _ = pollChip();
        if (join_fail != 0) {
            setStatus(std.fmt.bufPrint(&status_buf, "join failed, status {d}", .{join_fail - 1}) catch "join failed");
            return false;
        }
        if (joined and keyed) {
            setStatus(std.fmt.bufPrint(&status_buf, "joined {s}, WPA2 keys set", .{ssid[0..sl]}) catch "joined");
            return true;
        }
        delayUs(10_000);
    }
    setStatus(if (joined) "associated, but no WPA2 keys" else "no join after 15 s");
    return false;
}

test "a wait for credit keeps the data frames, and drops only past the ring" {
    held_first = 0;
    held_n = 0;
    const drop0 = rx_dropped;
    var f: [64]u8 = @splat(0);
    for (0..held_slots + 2) |_| hold(&f);
    try std.testing.expectEqual(@as(usize, held_slots), held_n);
    try std.testing.expectEqual(drop0 +% 2, rx_dropped);
    // A frame larger than a slot is dropped too.
    var big: [1601]u8 = @splat(0);
    hold(&big);
    try std.testing.expectEqual(drop0 +% 3, rx_dropped);
    try std.testing.expect(drainHeld());
    try std.testing.expectEqual(@as(usize, 0), held_n);
    try std.testing.expect(!drainHeld());
}
