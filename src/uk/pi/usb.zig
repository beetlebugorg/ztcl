//! A bare-metal USB host driver for the Pi Zero 2 W (ztcl#2530): it reads
//! one HID boot keyboard on the OTG port, with no hub, by polling.
//!
//! The core is the Synopsys DWC OTG with internal DMA, at 0x3F980000.
//! Every fact is in `docs/dev/research/usb-dwc2.md` (the note). A tag
//! like "note 4" names a section of it. A comment that says "guess"
//! marks a value that the note lists as open: the first board test
//! settles it.
//!
//! The start: power on the block through the firmware (note 3), reset the
//! core, force host mode, set the FIFOs and DMA (notes 4, 5, 7.5), power
//! the port, wait for a device, reset the port, and read the speed
//! (note 6). The enumeration (note 9) uses channel 0 for control
//! transfers: GET_DESCRIPTOR, SET_ADDRESS, SET_CONFIGURATION,
//! SET_PROTOCOL(boot), and SET_IDLE.
//!
//! The waits of the start are 195 ms in all, and 2 s with no device. So
//! `begin` does only the part before the first long wait, and each `step`
//! does the next part when its wait ended. `poll` and `pollReports` call
//! `step`, so an app draws its first screen first. `init` does all steps
//! and returns at the end.
//!
//! A channel runs one transfer in DMA
//! mode and ends with the CHH bit of HCINT (note 7.3). Channel 1 polls
//! the interrupt IN endpoint for the 8-byte boot report (note 7.4).
//!
//! The pure part has no register access: the parser of the
//! configuration descriptor, the difference of two boot reports, and the
//! map from a HID usage to ASCII for a US keyboard. The tests cover it.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const board = @import("board.zig");
const bus = @import("../bus.zig");
const mailbox = @import("mailbox.zig");

// ---------------------------------------------------------------- pure part

/// One key event. `usage` is the HID usage (0xE0 to 0xE7 for a modifier
/// key). `mods` is the modifier byte of the report after the change.
/// `ascii` is 0 when the key has no ASCII code.
pub const KeyEvent = struct { down: bool, usage: u8, mods: u8, ascii: u8 };

/// The boot keyboard that a configuration descriptor holds.
pub const Keyboard = struct {
    config_value: u8,
    iface: u8,
    ep_addr: u8,
    ep_mps: u16,
    interval: u8,
    /// A boot keyboard (class 3/1/1). False: another HID device, such as
    /// a touch panel, whose reports `rawReport` gives.
    boot: bool = true,
};

/// Finds the first interface of class 3, subclass 1, protocol 1 (note 9)
/// and its interrupt IN endpoint in a configuration descriptor.
pub fn parseConfig(cfg: []const u8) ?Keyboard {
    if (cfg.len < 9 or cfg[1] != 2) return null;
    const total = @min(cfg.len, @as(usize, cfg[2]) | @as(usize, cfg[3]) << 8);
    var found: ?Keyboard = null;
    var other: ?Keyboard = null;
    var i: usize = cfg[0];
    var in_kbd = false;
    var in_hid = false;
    var cur_iface: u8 = 0;
    while (i + 2 <= total) {
        const len = cfg[i];
        if (len < 2 or i + len > total) return null;
        const typ = cfg[i + 1];
        if (typ == 4 and len >= 9) { // INTERFACE
            cur_iface = cfg[i + 2];
            in_kbd = cfg[i + 5] == 3 and cfg[i + 6] == 1 and cfg[i + 7] == 1;
            in_hid = cfg[i + 5] == 3 and !in_kbd;
            if (in_kbd) found = .{ .config_value = cfg[5], .iface = cfg[i + 2], .ep_addr = 0, .ep_mps = 0, .interval = 0 };
        } else if (typ == 5 and len >= 7 and in_hid and other == null) { // the first other HID device
            const addr = cfg[i + 2];
            if (addr & 0x80 != 0 and cfg[i + 3] & 3 == 3) {
                other = .{ .config_value = cfg[5], .iface = cur_iface, .ep_addr = addr, .ep_mps = @as(u16, cfg[i + 4]) | @as(u16, cfg[i + 5]) << 8, .interval = cfg[i + 6], .boot = false };
            }
        } else if (typ == 5 and len >= 7 and in_kbd) { // ENDPOINT
            const addr = cfg[i + 2];
            if (addr & 0x80 != 0 and cfg[i + 3] & 3 == 3) {
                var k = found.?;
                k.ep_addr = addr;
                k.ep_mps = @as(u16, cfg[i + 4]) | @as(u16, cfg[i + 5]) << 8;
                k.interval = cfg[i + 6];
                return k;
            }
        }
        i += len;
    }
    return other;
}

/// The two shift bits of the modifier byte (left 0x02, right 0x20).
const shift_mask: u8 = 0x22;
/// The two control bits (left 0x01, right 0x10).
const ctrl_mask: u8 = 0x11;

/// The ASCII code of a HID usage on a US keyboard, or 0.
pub fn usageToAscii(usage: u8, mods: u8) u8 {
    const shift = mods & shift_mask != 0;
    if (usage >= 0x04 and usage <= 0x1d) {
        const c: u8 = 'a' + (usage - 0x04);
        if (mods & ctrl_mask != 0) return c & 0x1f;
        return if (shift) c - 32 else c;
    }
    if (usage >= 0x1e and usage <= 0x27) {
        const i = usage - 0x1e;
        return if (shift) ")!@#$%^&*("[(i + 1) % 10] else "1234567890"[i];
    }
    const plain = switch (usage) {
        0x28 => "\n",
        0x29 => "\x1b",
        0x2a => "\x08",
        0x2b => "\t",
        0x2c => " ",
        0x2d => "-_",
        0x2e => "=+",
        0x2f => "[{",
        0x30 => "]}",
        0x31 => "\\|",
        0x33 => ";:",
        0x34 => "'\"",
        0x35 => "`~",
        0x36 => ",<",
        0x37 => ".>",
        0x38 => "/?",
        else => return 0,
    };
    return if (plain.len == 2 and shift) plain[1] else plain[0];
}

/// A boot report: modifiers, a reserved byte, and 6 key codes (note 9).
pub const Report = [8]u8;

/// Turns two successive reports into events, at most 20. A report whose
/// key codes are ErrorRollOver (1) is ignored: no event, and the caller
/// keeps the old report (note 9).
pub fn diffReports(prev: Report, cur: Report, out: *[20]KeyEvent) usize {
    if (cur[2] == 1) return 0;
    var n: usize = 0;
    const changed = prev[0] ^ cur[0];
    var b: u3 = 0;
    while (true) : (b += 1) {
        if (changed >> b & 1 != 0) {
            out[n] = .{ .down = cur[0] >> b & 1 != 0, .usage = 0xe0 + @as(u8, b), .mods = cur[0], .ascii = 0 };
            n += 1;
        }
        if (b == 7) break;
    }
    for (prev[2..8]) |k| {
        if (k > 3 and std.mem.indexOfScalar(u8, cur[2..8], k) == null) {
            out[n] = .{ .down = false, .usage = k, .mods = cur[0], .ascii = usageToAscii(k, cur[0]) };
            n += 1;
        }
    }
    for (cur[2..8]) |k| {
        if (k > 3 and std.mem.indexOfScalar(u8, prev[2..8], k) == null) {
            out[n] = .{ .down = true, .usage = k, .mods = cur[0], .ascii = usageToAscii(k, cur[0]) };
            n += 1;
        }
    }
    return n;
}

/// The FIFO layout in words for a RAM of `depth` words (note 5): the
/// Rx FIFO from 0, then the periodic Tx FIFO, then the non-periodic Tx
/// FIFO at the top. One word per channel stays free at the top.
pub const Fifos = struct { top: u32, rx: u32, np: u32, p: u32 };

pub fn fifoLayout(depth: u32, channels: u32) Fifos {
    const top = depth - channels;
    const np: u32 = 2 * (512 / 4);
    const rx: u32 = 2 * (256 + 2) + channels;
    return .{ .top = top, .rx = rx, .np = np, .p = top - np - rx };
}

// ------------------------------------------------------------- the hardware

const regs: bus.Bus = .{ .base = board.peri_base + 0x98_0000 };

// Offsets of the core (note 2).
const GOTGINT = 0x004;
const GAHBCFG = 0x008;
const GUSBCFG = 0x00c;
const GRSTCTL = 0x010;
const GINTSTS = 0x014;
const GINTMSK = 0x018;
const GRXFSIZ = 0x024;
const GNPTXFSIZ = 0x028;
const GSNPSID = 0x040;
const GHWCFG3 = 0x04c;
const GDFIFOCFG = 0x05c;
const HPTXFSIZ = 0x100;
const HCFG = 0x400;
const HFIR = 0x404;
const HFNUM = 0x408;
const HPRT = 0x440;
const PCGCCTL = 0xe00;

fn hcReg(ch: u32, off: usize) usize {
    return 0x500 + 0x20 * ch + off;
}
const HCCHAR = 0x00;
const HCINT = 0x08;
const HCINTMSK = 0x0c;
const HCTSIZ = 0x10;
const HCDMA = 0x14;

// HPRT bits (note 2.1).
const PCSTS: u32 = 1 << 0;
const PCDET: u32 = 1 << 1;
const PENA: u32 = 1 << 2;
const PENCHNG: u32 = 1 << 3;
const POCCHNG: u32 = 1 << 5;
const PRST: u32 = 1 << 8;
const PPWR: u32 = 1 << 12;
const hprt_w1c = PCDET | PENA | PENCHNG | POCCHNG;

// HCINT bits (note 2.2).
const XFRC: u32 = 1 << 0;
const CHH: u32 = 1 << 1;
const STALL: u32 = 1 << 3;
const NAK: u32 = 1 << 4;

const dma_size = 512;
/// The offset that turns an ARM address into the address that the USB
/// core puts on the bus for DMA. OPEN ITEM T1 (note 10, 11 item 1): the
/// note does not say whether the core needs the 0xC0000000 alias or the
/// plain address. The alias is a guess (it is what the firmware mailbox
/// uses). It is a `var` so that the board test can set it to 0.
pub var dma_alias: usize = 0xC000_0000;
/// The cache line is 64 bytes: a guess (note 10, T2: read CTR_EL0).
const line = 64;

/// The DMA region: its own cache lines, so a CPU write never shares a
/// line with a buffer of the core.
var dma: [dma_size]u8 align(line) = @splat(0);
const setup_off = 0; // 8 bytes of a SETUP packet
const data_off = 64; // 256 bytes for a control data stage
const intr_off = 320; // 64 bytes for the boot report
const data_max = 256;

pub const Error = error{ NoCore, PowerFailed, Timeout, NoDevice, Stall, Nak, Xact, BadDescriptor, NoKeyboard };

const State = enum(u8) { off, starting, no_device, enumerating, ready, failed };
var state: State = .off;

/// The state, for a core that did not do the start: with `ready`, it also
/// sees what the start wrote before (`setState`).
fn getState() State {
    return @atomicLoad(State, &state, .acquire);
}

fn setState(s: State) void {
    @atomicStore(State, &state, s, .release);
}
var last_err: []const u8 = "";
var speed: u2 = 1; // PSPD: 0 high, 1 full, 2 low
var dev_addr: u8 = 0;
var kb: Keyboard = undefined;

fn dmaBus(off: usize) u32 {
    return @intCast(@intFromPtr(&dma) + off + dma_alias);
}

fn cacheOp(off: usize, len: usize) void {
    if (builtin.is_test or builtin.cpu.arch != .aarch64) return;
    var a = (@intFromPtr(&dma) + off) & ~@as(usize, line - 1);
    const end = @intFromPtr(&dma) + off + len;
    while (a < end) : (a += line) asm volatile ("dc civac, %[a]"
        :
        : [a] "r" (a),
        : .{ .memory = true });
    asm volatile ("dsb sy" ::: .{ .memory = true });
}

fn waitUntil(off: usize, mask: u32, want: u32, limit_us: i64) bool {
    const t0 = bus.nowUs();
    while (regs.read(off) & mask != want) {
        if (bus.nowUs() - t0 >= limit_us) return false;
    }
    return true;
}

/// A read-modify-write of HPRT that does not write 1 to a W1C bit (T6).
fn hprtSet(set: u32, clear: u32) void {
    const v = regs.read(HPRT) & ~hprt_w1c;
    regs.write(HPRT, (v & ~clear) | set);
}

fn powerOn() Error!void {
    // Note 3: "Set power state", tag 0x00028001, device 3, state 3 (on, wait).
    var buf: [8]u32 align(16) = .{ 8 * 4, 0, 0x0002_8001, 8, 0, 3, 3, 0 };
    if (!mailbox.call(&buf)) return error.PowerFailed;
    if (buf[6] & 1 == 0 or buf[6] & 2 != 0) return error.PowerFailed;
}

fn coreInit() Error!void {
    // Note 3: the upper half of GSNPSID reads 0x4F54 when the block runs.
    if (regs.read(GSNPSID) >> 16 != 0x4f54) return error.NoCore;
    regs.write(GAHBCFG, 0); // note 4 step 2: GINT off
    // Note 4 step 3: UTMI+ PHY with 8 bits: PHYSEL, ULPI_UTMI_SEL, PHYIF16 = 0.
    regs.write(GUSBCFG, regs.read(GUSBCFG) & ~@as(u32, (1 << 6) | (1 << 4) | (1 << 3)));
    // Note 4 step 4: core reset.
    if (!waitUntil(GRSTCTL, 1 << 31, 1 << 31, 100_000)) return error.Timeout; // AHBIDL
    _ = regs.read(GSNPSID);
    regs.write(GRSTCTL, 1); // CSRST
    if (!waitUntil(GRSTCTL, 1, 0, 100_000)) return error.Timeout; // core 2.80a: CSRST clears itself
    if (!waitUntil(GRSTCTL, 1 << 31, 1 << 31, 100_000)) return error.Timeout;
    bus.sleepUs(10); // note 4: 3 PHY clocks
    // Note 4 steps 5 and 6: TRDT = 9 (8-bit UTMI+), TOCAL = 7, after the reset.
    regs.setField(GUSBCFG, 10, 4, 9);
    regs.setField(GUSBCFG, 0, 3, 7);
    regs.write(PCGCCTL, 0); // note 4 step 7
    // Note 4 step 8: flush all Tx FIFOs, then the Rx FIFO.
    regs.write(GRSTCTL, (0x10 << 6) | (1 << 5));
    if (!waitUntil(GRSTCTL, 1 << 5, 0, 100_000)) return error.Timeout;
    regs.write(GRSTCTL, 1 << 4);
    if (!waitUntil(GRSTCTL, 1 << 4, 0, 100_000)) return error.Timeout;
    regs.write(GINTSTS, 0xffff_ffff); // note 4 step 9
    regs.write(GOTGINT, 0xffff_ffff);
    regs.write(GINTMSK, 0);
    // Note 4 step 10 and note 7.5: DMA on (bit 5). Bits 2:1 = 3: the value
    // that TinyUSB writes. OPEN ITEM T4: bit 4 (wait for AXI writes) may
    // be needed; it stays 0 here (guess).
    regs.write(GAHBCFG, (1 << 5) | (3 << 1));
    // Note 4 step 12: force host mode, wait 25 ms (T7), wait for CMOD.
    // `step` waits.
    regs.write(GUSBCFG, (regs.read(GUSBCFG) & ~@as(u32, 1 << 30)) | (1 << 29));
}

/// The part of the start of the core after the change to host mode.
fn hostInit() void {
    regs.write(HCFG, 0); // note 4 step 13: FSLSS = 0; note 6: FSLSPCS = 0 for UTMI+
    // Note 5: the FIFO sizes. The depth is GHWCFG3 bits 31:16 (guess: that is the
    // field of GHWCFG3 that the Pi 4 dump shows as 4080 words); 8 channels.
    const f = fifoLayout(regs.read(GHWCFG3) >> 16, 8);
    regs.write(GRXFSIZ, f.rx);
    regs.write(GNPTXFSIZ, (f.np << 16) | (f.top - f.np));
    regs.write(HPTXFSIZ, (f.p << 16) | (f.top - f.np - f.p));
    regs.write(GDFIFOCFG, (f.top << 16) | f.top);
    // OPEN ITEM T8: no write to USB_VBUS_DRV (0x088) or the GOTGCTL
    // overrides. The board test must show whether the port needs them.
    // Note 4 step 15 and note 6 step 3: clear the W1C bits, then VBUS on.
    regs.write(HPRT, regs.read(HPRT) & ~hprt_w1c | PPWR);
}

/// What the start waits for.
const Phase = enum { host_mode, device, debounce, reset, enable, recovery, address };
var phase: Phase = .host_mode;
/// The time of the start of the phase.
var phase_us: i64 = 0;
/// The core that does a step: the app and the loop of the Wi-Fi core can
/// both poll.
var stepping = std.atomic.Value(bool).init(false);

fn enter(p: Phase) void {
    phase = p;
    phase_us = bus.nowUs();
}

/// Does the next part of the start when its wait ended. True while the
/// start goes on. Only a control transfer waits in here.
fn next() Error!bool {
    const t = bus.nowUs() - phase_us;
    switch (phase) {
        // S7 p.1400: the mode changes at least 25 ms after FHMOD.
        .host_mode => if (t >= 25_000) {
            if (regs.read(GINTSTS) & 1 != 0) {
                hostInit();
                enter(.device);
            } else if (t >= 125_000) return error.Timeout;
        },
        // Note 6 step 4: the limit for a device is 2 s.
        .device => if (regs.read(HPRT) & PCSTS != 0) enter(.debounce) else if (t >= 2_000_000) return error.NoDevice,
        // Note 6: TATTDB, 100 ms with the device on the port. A device that
        // goes away in this time starts it again (USB 2.0, 7.1.7.3).
        .debounce => if (regs.read(HPRT) & PCSTS == 0) enter(.device) else if (t >= 100_000) {
            hprtSet(PRST, 0);
            enter(.reset);
        },
        // Note 6 steps 5 to 8: the reset lasts at least 50 ms (TDRSTR).
        .reset => if (t >= 50_000) {
            hprtSet(0, PRST);
            enter(.enable);
        },
        .enable => if (regs.read(HPRT) & PENA != 0) enter(.recovery) else if (t >= 200_000) return error.Timeout,
        // Note 6: TRSTRCY, 10 ms.
        .recovery => if (t >= 10_000) {
            setSpeed();
            setState(.enumerating);
            try address();
            enter(.address);
        },
        // The device has 2 ms after SET_ADDRESS (USB 2.0, 9.2.6.3). The
        // 10 ms are older than this start: they delay no screen.
        .address => if (t >= 10_000) {
            try configure();
            return false;
        },
    }
    return true;
}

fn setSpeed() void {
    speed = @intCast(regs.read(HPRT) >> 17 & 3); // PSPD
    // Note 6 step 10: HFIR. With the UTMI+ PHY the PHY clock is 60 MHz.
    // GUESS (open item, note 6): 1000 * 60 - 1 for FS and LS, 125 * 60 - 1
    // for HS, and PHYLPCS (bit 15 of GUSBCFG) for a speed below high.
    if (speed == 0) {
        regs.write(HFIR, 125 * 60 - 1);
    } else {
        regs.write(HFIR, 1000 * 60 - 1);
        regs.write(GUSBCFG, regs.read(GUSBCFG) | (1 << 15));
    }
}

const Ep = struct { num: u4, mps: u11, in: bool, kind: u2 };

/// Runs one transfer on channel `ch` in DMA mode and waits for CHH
/// (note 7.1, 7.3). `pid` is 0 DATA0, 2 DATA1, 3 SETUP. Gives the
/// number of bytes that the core moved.
fn transfer(ch: u32, ep: Ep, pid: u32, off: usize, size: u32, limit_us: i64) Error!u32 {
    const pkts: u32 = if (size == 0) 1 else (size + ep.mps - 1) / ep.mps;
    const want: u32 = if (ep.in) pkts * ep.mps else size;
    regs.write(hcReg(ch, HCINT), 0xffff_ffff);
    regs.write(hcReg(ch, HCINTMSK), CHH); // note 7.3: only CHH
    regs.write(hcReg(ch, HCTSIZ), want | pkts << 19 | pid << 29);
    cacheOp(off, @max(want, 8));
    regs.write(hcReg(ch, HCDMA), dmaBus(off));
    const odd: u32 = if (ep.kind == 3) ((regs.read(HFNUM) & 1) ^ 1) else 0; // note 7.4
    const ls: u32 = if (speed == 2) 1 else 0;
    regs.write(hcReg(ch, HCCHAR), @as(u32, ep.mps) | @as(u32, ep.num) << 11 | @as(u32, @intFromBool(ep.in)) << 15 |
        ls << 17 | @as(u32, ep.kind) << 18 | 1 << 20 | @as(u32, dev_addr) << 22 | odd << 29 | 1 << 31);
    const t0 = bus.nowUs();
    while (regs.read(hcReg(ch, HCINT)) & CHH == 0) {
        if (bus.nowUs() - t0 >= limit_us) {
            regs.write(hcReg(ch, HCCHAR), regs.read(hcReg(ch, HCCHAR)) | (1 << 30) | (1 << 31)); // note 7.2
            return error.Timeout;
        }
    }
    return finish(ch, ep, want);
}

fn finish(ch: u32, ep: Ep, want: u32) Error!u32 {
    const st = regs.read(hcReg(ch, HCINT));
    regs.write(hcReg(ch, HCINT), 0xffff_ffff);
    if (st & STALL != 0) return error.Stall;
    if (st & XFRC == 0) return if (st & NAK != 0) error.Nak else error.Xact;
    if (ep.in) cacheOp(0, dma_size);
    return want - (regs.read(hcReg(ch, HCTSIZ)) & 0x7_ffff);
}

var ep0_mps: u11 = 8;

fn ctrlEp(in: bool) Ep {
    return .{ .num = 0, .mps = ep0_mps, .in = in, .kind = 0 };
}

/// One control transfer on channel 0 (note 7.3): SETUP, an optional data
/// stage that starts with DATA1, and the status stage with DATA1.
fn control(req: [8]u8, len: u16) Error!u32 {
    const in = req[0] & 0x80 != 0;
    @memcpy(dma[setup_off..][0..8], &req);
    var tries: u32 = 0;
    while (true) : (tries += 1) {
        _ = transfer(0, ctrlEp(false), 3, setup_off, 8, 500_000) catch |e| {
            if (e == error.Xact and tries < 3) continue;
            return e;
        };
        break;
    }
    var got: u32 = 0;
    if (len > 0) got = try retryNak(ctrlEp(in), 2, data_off, len);
    _ = try retryNak(ctrlEp(!in or len == 0), 2, data_off, 0);
    return got;
}

/// A transfer that tries again on NAK for 500 ms.
fn retryNak(ep: Ep, pid: u32, off: usize, size: u32) Error!u32 {
    const t0 = bus.nowUs();
    while (true) {
        return transfer(0, ep, pid, off, size, 500_000) catch |e| {
            if (e == error.Nak and bus.nowUs() - t0 < 500_000) continue;
            return e;
        };
    }
}

fn request(rt: u8, r: u8, value: u16, index: u16, len: u16) [8]u8 {
    return .{ rt, r, @truncate(value), @truncate(value >> 8), @truncate(index), @truncate(index >> 8), @truncate(len), @truncate(len >> 8) };
}

fn getDescriptor(typ: u8, len: u16) Error!u32 {
    return control(request(0x80, 6, @as(u16, typ) << 8, 0, len), len);
}

/// The descriptors of the last device that enumerated, for `descText`.
var last_device: [18]u8 = @splat(0);
var last_config: [96]u8 = @splat(0);
var last_config_len: usize = 0;

/// The device descriptor and the start of the configuration of the last
/// device, in hex: what a device that is no boot keyboard is.
pub fn descText(buf: []u8) []const u8 {
    var w: std.Io.Writer = .fixed(buf);
    w.print("dev {x} cfg {x}", .{ last_device, last_config[0..last_config_len] }) catch {};
    return w.buffered();
}

/// The first part of the enumeration: the address of the device.
fn address() Error!void {
    ep0_mps = 8;
    dev_addr = 0;
    // Note 9 step 2: the first 8 bytes of the device descriptor give bMaxPacketSize0.
    if (try getDescriptor(1, 8) < 8) return error.BadDescriptor;
    ep0_mps = dma[data_off + 7];
    if (ep0_mps < 8) return error.BadDescriptor;
    _ = try control(request(0x00, 5, 1, 0, 0), 0); // SET_ADDRESS(1)
    dev_addr = 1;
}

/// The second part: the descriptors and the configuration.
fn configure() Error!void {
    if (try getDescriptor(1, 18) < 18) return error.BadDescriptor;
    @memcpy(&last_device, dma[data_off..][0..18]);
    if (try getDescriptor(2, 9) < 9) return error.BadDescriptor;
    const total: u16 = @min(data_max, @as(u16, dma[data_off + 2]) | @as(u16, dma[data_off + 3]) << 8);
    const n = try getDescriptor(2, total);
    last_config_len = @min(n, last_config.len);
    @memcpy(last_config[0..last_config_len], dma[data_off..][0..last_config_len]);
    kb = parseConfig(dma[data_off..][0..n]) orelse return error.NoKeyboard;
    _ = try control(request(0x00, 9, kb.config_value, 0, 0), 0); // SET_CONFIGURATION
    if (kb.boot) _ = try control(request(0x21, 0x0b, 0, kb.iface, 0), 0); // SET_PROTOCOL(boot), note 9
    // The report descriptor of the interface (HID 1.11 7.1.1: GET_DESCRIPTOR
    // to the interface, type 0x22), to read the reports of another device.
    report_desc_len = control(request(0x81, 6, 0x22 << 8, kb.iface, data_max), data_max) catch 0;
    report_desc_len = @min(report_desc_len, report_desc.len);
    @memcpy(report_desc[0..report_desc_len], dma[data_off..][0..report_desc_len]);
    _ = control(request(0x21, 0x0a, 0, kb.iface, 0), 0) catch {}; // SET_IDLE(0): a keyboard may STALL it
}

// ----------------------------------------------------------------- the poll

var queue: [32]KeyEvent = undefined;
var q_head: usize = 0;
var q_len: usize = 0;
var prev_report: Report = @splat(0);
var in_flight = false;
var toggle: u32 = 0; // 0 DATA0, 2 DATA1
var next_start: i64 = 0;

fn push(ev: KeyEvent) void {
    if (q_len == queue.len) return;
    queue[(q_head + q_len) % queue.len] = ev;
    q_len += 1;
}

fn intrEp() Ep {
    return .{ .num = @intCast(kb.ep_addr & 0xf), .mps = 8, .in = true, .kind = 3 };
}

/// The bytes of one interrupt IN transfer: 8 for a boot keyboard, else
/// the packet size of the endpoint, at most the 64 bytes of the buffer.
fn intrSize() u32 {
    return if (kb.boot) 8 else @min(kb.ep_mps, 64);
}

/// The report descriptor of the device, and the last report of a device
/// that is no boot keyboard, with a count of the reports.
var report_desc: [256]u8 = @splat(0);
var report_desc_len: u32 = 0;
var raw: [64]u8 = @splat(0);
var raw_len: u32 = 0;
pub var raw_count: u32 = 0;
/// The counts of the interrupt transfers: ended, NAK, other ends, and the
/// HCINT of the last other end.
var intr_done: u32 = 0;
var intr_nak: u32 = 0;
var intr_err: u32 = 0;
var intr_last_err: u32 = 0;

/// The last report of a HID device that is not a boot keyboard, such as
/// a touch panel, when it is new since the last call: its bytes go to
/// OUT, and the result is their count. 0 when no new report came.
pub fn takeReport(out: []u8) usize {
    // The newest report, from the two cells that `pollIntr` writes on
    // its core: a sequence number around the copy finds a write that ran
    // at the same time, and the read then tries again.
    while (true) {
        const s0 = @atomicLoad(u32, &pub_seq, .acquire);
        if (s0 & 1 != 0) continue;
        if (s0 == taken_seq) return 0;
        const n = @min(out.len, pub_len);
        for (out[0..n], pub_buf[0..n]) |*d, *src| d.* = @atomicLoad(u8, src, .monotonic);
        if (@atomicLoad(u32, &pub_seq, .acquire) != s0) continue;
        taken_seq = s0;
        return n;
    }
}

var pub_buf: [64]u8 = @splat(0);
var pub_len: u32 = 0;
var pub_seq: u32 = 0;
var taken_seq: u32 = 0;
/// The time of the newest report on the board clock, in microseconds:
/// the reader measures the delay from the device to the app with it.
pub var pub_us: i64 = 0;

fn publish(r: []const u8) void {
    _ = @atomicRmw(u32, &pub_seq, .Add, 1, .acq_rel);
    for (pub_buf[0..r.len], r) |*d, b| @atomicStore(u8, d, b, .monotonic);
    pub_len = @intCast(r.len);
    @atomicStore(i64, &pub_us, bus.nowUs(), .monotonic);
    _ = @atomicRmw(u32, &pub_seq, .Add, 1, .acq_rel);
}

/// The poll of the USB port from another core than the one that reads
/// the reports: a loop that runs all the time, such as the loop of the
/// Wi-Fi core, calls it, so the queue of the device stays empty and the
/// newest report waits for the reader (`takeReport`).
pub fn pollReports() void {
    report_calls +%= 1;
    if (starting()) return step();
    if (getState() != .ready or kb.boot) return;
    if (regs.read(HPRT) & PCSTS == 0) return;
    pollIntr();
}

/// True when the device is ready and is not a boot keyboard.
pub fn isReportDevice() bool {
    return getState() == .ready and !kb.boot;
}

/// The last raw report in hex, its count, and the report descriptor.
pub fn rawText(buf: []u8) []const u8 {
    var w: std.Io.Writer = .fixed(buf);
    w.print("n {d} last {x} xfers {d} nak {d} err {d} hcint {x} rdesc {x}", .{ raw_count, raw[0..raw_len], intr_done, intr_nak, intr_err, intr_last_err, report_desc[0..report_desc_len] }) catch {};
    // The live state of the interrupt channel, to see a transfer that
    // does not end: HCCHAR, HCTSIZ, HCINT of channel 1, and HFNUM.
    if (state == .ready) w.print(" calls {d} starts {d} stalls {d} flight {d} hcchar {x} hctsiz {x} now {x} hfnum {x}", .{ report_calls, intr_starts, intr_stalls, @intFromBool(in_flight), regs.read(hcReg(1, HCCHAR)), regs.read(hcReg(1, HCTSIZ)), regs.read(hcReg(1, HCINT)), regs.read(HFNUM) }) catch {};
    return w.buffered();
}

var report_calls: u32 = 0;
var intr_starts: u32 = 0;
var intr_started_us: i64 = 0;
var intr_stalls: u32 = 0;

fn startIntr() void {
    intr_starts +%= 1;
    intr_started_us = bus.nowUs();
    const ep = intrEp();
    regs.write(hcReg(1, HCINT), 0xffff_ffff);
    regs.write(hcReg(1, HCINTMSK), CHH);
    const size: u32 = intrSize();
    regs.write(hcReg(1, HCTSIZ), size | 1 << 19 | toggle << 29);
    cacheOp(intr_off, size);
    regs.write(hcReg(1, HCDMA), dmaBus(intr_off));
    const odd = (regs.read(HFNUM) & 1) ^ 1;
    const ls: u32 = if (speed == 2) 1 else 0;
    regs.write(hcReg(1, HCCHAR), @as(u32, @min(kb.ep_mps, 64)) | @as(u32, ep.num) << 11 | 1 << 15 | ls << 17 | 3 << 18 | 1 << 20 |
        @as(u32, dev_addr) << 22 | odd << 29 | 1 << 31);
    in_flight = true;
}

fn pollIntr() void {
    if (!in_flight) {
        if (bus.nowUs() >= next_start) startIntr();
        return;
    }
    if (regs.read(hcReg(1, HCINT)) & CHH == 0) {
        // A transfer has 1 ms of frames: a channel that runs for 20 ms
        // missed its frame. Disable it and start again.
        if (bus.nowUs() - intr_started_us > 20_000) {
            intr_stalls +%= 1;
            regs.write(hcReg(1, HCCHAR), regs.read(hcReg(1, HCCHAR)) | 1 << 30 | 1 << 31);
            intr_started_us = bus.nowUs();
        }
        return;
    }
    in_flight = false;
    // A low-speed bInterval is in frames of 1 ms: a guess for FS and LS.
    next_start = bus.nowUs() + @as(i64, @max(kb.interval, 1)) * 1000;
    const st = regs.read(hcReg(1, HCINT));
    regs.write(hcReg(1, HCINT), 0xffff_ffff);
    intr_done +%= 1;
    if (st & XFRC == 0) { // NAK is the normal answer when idle (note 9)
        if (st & (1 << 4) != 0) intr_nak +%= 1 else {
            intr_err +%= 1;
            intr_last_err = st;
        }
        return;
    }
    const got = intrSize() - (regs.read(hcReg(1, HCTSIZ)) & 0x7ffff);
    cacheOp(intr_off, intrSize());
    toggle ^= 2;
    if (!kb.boot) {
        raw_len = @min(got, raw.len);
        @memcpy(raw[0..raw_len], dma[intr_off..][0..raw_len]);
        raw_count +%= 1;
        publish(raw[0..raw_len]);
        return;
    }
    var cur: Report = undefined;
    @memcpy(&cur, dma[intr_off..][0..8]);
    var evs: [20]KeyEvent = undefined;
    const n = diffReports(prev_report, cur, &evs);
    if (cur[2] != 1) prev_report = cur;
    for (evs[0..n]) |e| push(e);
}

// ---------------------------------------------------------------- public API

/// Starts the core, finds the keyboard on the root port, and sets it up.
/// It returns at the end of the start: 195 ms with a device, and 2 s with
/// none. On an error, `status` gives the state and the reason.
pub fn init() Error!void {
    try begin();
    while (starting()) step();
    if (start_err) |e| return e;
}

/// The error that ended the last start.
var start_err: ?Error = null;

fn failed(e: Error) void {
    start_err = e;
    last_err = @errorName(e);
    setState(if (e == error.NoDevice) .no_device else .failed);
}

/// Starts the core and returns before the first long wait. The calls of
/// `poll` or `pollReports` do the rest of the start.
pub fn begin() Error!void {
    // A step of another core ends first, when this is a second start.
    while (stepping.swap(true, .acquire)) std.atomic.spinLoopHint();
    defer stepping.store(false, .release);
    setState(.off);
    start_err = null;
    beginSteps() catch |e| {
        failed(e);
        return e;
    };
    enter(.host_mode);
    setState(.starting);
}

fn beginSteps() Error!void {
    try powerOn();
    try coreInit();
}

/// True while the start goes on.
pub fn starting() bool {
    const s = getState();
    return s == .starting or s == .enumerating;
}

/// Does the next part of the start, when its time came. An error ends the
/// start, and `status` gives it.
pub fn step() void {
    if (!starting() or stepping.swap(true, .acquire)) return;
    defer stepping.store(false, .release);
    if (!starting()) return;
    const more = next() catch |e| return failed(e);
    if (more) return;
    q_head = 0;
    q_len = 0;
    prev_report = @splat(0);
    in_flight = false;
    toggle = 0;
    next_start = 0;
    last_err = "";
    setState(.ready);
}

/// The next key event, or null. It never blocks: call it in a loop.
pub fn poll() ?KeyEvent {
    if (starting()) step();
    if (getState() != .ready) return null;
    if (regs.read(HPRT) & PCSTS == 0) { // the device went away
        setState(.no_device);
        return null;
    }
    pollIntr();
    if (q_len == 0) return null;
    const e = queue[q_head];
    q_head = (q_head + 1) % queue.len;
    q_len -= 1;
    return e;
}

/// A one-line text of the state, in `buf`.
pub fn status(buf: []u8) []const u8 {
    const sp = switch (speed) {
        0 => "high",
        1 => "full",
        else => "low",
    };
    return switch (state) {
        .ready => std.fmt.bufPrint(buf, "usb: keyboard ready, {s} speed, address {d}", .{ sp, dev_addr }),
        else => std.fmt.bufPrint(buf, "usb: {s}{s}{s}", .{ @tagName(state), if (last_err.len > 0) ": " else "", last_err }),
    } catch buf[0..0];
}

// -------------------------------------------------------------------- tests

const testing = std.testing;

test "parseConfig finds the boot keyboard" {
    const cfg = [_]u8{
        9, 2, 34, 0, 1, 1, 0, 0xa0, 50, // configuration, 2 interfaces
        9, 4, 0, 0, 1, 3, 1, 1, 0, // interface 0: HID boot keyboard
        9, 0x21, 0x11, 1, 0, 1, 0x22, 63, 0, // HID descriptor
        7, 5, 0x81, 3, 8, 0, 10, // endpoint 1 IN interrupt
    };
    const k = parseConfig(&cfg).?;
    try testing.expectEqual(@as(u8, 1), k.config_value);
    try testing.expectEqual(@as(u8, 0), k.iface);
    try testing.expectEqual(@as(u8, 0x81), k.ep_addr);
    try testing.expectEqual(@as(u16, 8), k.ep_mps);
    try testing.expectEqual(@as(u8, 10), k.interval);
}

test "parseConfig takes another HID device, such as a mouse, as not boot, and rejects bad data" {
    const mouse = [_]u8{
        9, 2, 25,   0, 1, 1, 0,  0xa0, 50,
        9, 4, 0,    0, 1, 3, 1,  2,    0,
        7, 5, 0x81, 3, 4, 0, 10,
    };
    const m = parseConfig(&mouse).?;
    try testing.expect(!m.boot);
    try testing.expectEqual(@as(u8, 0x81), m.ep_addr);
    try testing.expectEqual(@as(u16, 4), m.ep_mps);
    // The touch panel of the board (measured: `tclos::usb desc`), a HID
    // device with protocol 0, a 64-byte IN endpoint, and an OUT endpoint.
    const touch = [_]u8{
        0x09, 0x02, 0x29, 0x00, 0x01, 0x01, 0x00, 0xe0, 0x32,
        0x09, 0x04, 0x00, 0x00, 0x02, 0x03, 0x00, 0x00, 0x00,
        0x09, 0x21, 0x11, 0x01, 0x00, 0x01, 0x22, 0x4c, 0x00,
        0x07, 0x05, 0x81, 0x03, 0x40, 0x00, 0x01, 0x07, 0x05,
        0x01, 0x03, 0x40, 0x00, 0x01,
    };
    const t = parseConfig(&touch).?;
    try testing.expect(!t.boot);
    try testing.expectEqual(@as(u8, 0x81), t.ep_addr);
    try testing.expectEqual(@as(u16, 64), t.ep_mps);
    try testing.expectEqual(@as(u8, 0), t.iface);
    const bad = [_]u8{ 9, 2, 20, 0, 1, 1, 0, 0xa0, 50, 9, 4, 0, 0, 1, 3, 1, 1, 0, 0, 5 };
    try testing.expect(parseConfig(&bad) == null);
    try testing.expect(parseConfig(&[_]u8{ 9, 2 }) == null);
}

test "the start waits for each phase, and a step before its time does nothing" {
    const f = &bus.fake;
    f.reset();
    defer f.reset();
    defer state = .off;
    const hprt = regs.base + HPRT;
    const Step = struct {
        fn after(us: i64) Phase {
            bus.fake.now = phase_us + us;
            step();
            return phase;
        }
    };
    f.set(regs.base + GINTSTS, 1);
    f.set(regs.base + GHWCFG3, 4080 << 16);
    state = .starting;
    enter(.host_mode);
    try testing.expectEqual(Phase.host_mode, Step.after(24_999));
    try testing.expectEqual(Phase.device, Step.after(25_000));
    try testing.expectEqual(PPWR, f.regs.get(hprt).? & PPWR);
    // No device for 1 s, then one that goes away in the debounce.
    f.set(hprt, PPWR);
    try testing.expectEqual(Phase.device, Step.after(1_000_000));
    f.set(hprt, PPWR | PCSTS);
    try testing.expectEqual(Phase.debounce, Step.after(1_100_000));
    f.set(hprt, PPWR);
    try testing.expectEqual(Phase.device, Step.after(50_000));
    f.set(hprt, PPWR | PCSTS);
    try testing.expectEqual(Phase.debounce, Step.after(1));
    try testing.expectEqual(Phase.debounce, Step.after(99_000));
    try testing.expectEqual(Phase.reset, Step.after(100_000));
    try testing.expect(f.regs.get(hprt).? & PRST != 0);
    try testing.expectEqual(Phase.reset, Step.after(49_000));
    try testing.expectEqual(Phase.enable, Step.after(50_000));
    try testing.expect(f.regs.get(hprt).? & PRST == 0);
    // The port does not come up in 200 ms.
    try testing.expectEqual(Phase.enable, Step.after(199_000));
    _ = Step.after(200_000);
    try testing.expectEqual(State.failed, state);
    try testing.expectEqual(@as(?Error, error.Timeout), start_err);
    // No device in 2 s.
    f.set(hprt, PPWR);
    state = .starting;
    enter(.device);
    _ = Step.after(2_000_000);
    try testing.expectEqual(State.no_device, state);
}

test "usageToAscii maps the US layout" {
    try testing.expectEqual(@as(u8, 'a'), usageToAscii(0x04, 0));
    try testing.expectEqual(@as(u8, 'A'), usageToAscii(0x04, 0x02));
    try testing.expectEqual(@as(u8, 'Z'), usageToAscii(0x1d, 0x20));
    try testing.expectEqual(@as(u8, '1'), usageToAscii(0x1e, 0));
    try testing.expectEqual(@as(u8, '!'), usageToAscii(0x1e, 0x02));
    try testing.expectEqual(@as(u8, '0'), usageToAscii(0x27, 0));
    try testing.expectEqual(@as(u8, ')'), usageToAscii(0x27, 0x02));
    try testing.expectEqual(@as(u8, '\n'), usageToAscii(0x28, 0));
    try testing.expectEqual(@as(u8, ' '), usageToAscii(0x2c, 0));
    try testing.expectEqual(@as(u8, '_'), usageToAscii(0x2d, 0x02));
    try testing.expectEqual(@as(u8, '"'), usageToAscii(0x34, 0x02));
    try testing.expectEqual(@as(u8, '?'), usageToAscii(0x38, 0x20));
    try testing.expectEqual(@as(u8, 3), usageToAscii(0x06, 0x01));
    try testing.expectEqual(@as(u8, 0), usageToAscii(0x3a, 0));
}

test "diffReports gives down and up events" {
    var out: [20]KeyEvent = undefined;
    const none: Report = @splat(0);
    const a: Report = .{ 0x02, 0, 0x04, 0, 0, 0, 0, 0 }; // shift + a
    var n = diffReports(none, a, &out);
    try testing.expectEqual(@as(usize, 2), n);
    try testing.expect(out[0].down and out[0].usage == 0xe1);
    try testing.expect(out[1].down and out[1].usage == 0x04 and out[1].ascii == 'A');
    const b: Report = .{ 0x02, 0, 0x04, 0x05, 0, 0, 0, 0 };
    n = diffReports(a, b, &out);
    try testing.expectEqual(@as(usize, 1), n);
    try testing.expect(out[0].down and out[0].ascii == 'B');
    n = diffReports(b, none, &out);
    try testing.expectEqual(@as(usize, 3), n);
    try testing.expect(!out[0].down and out[0].usage == 0xe1);
    try testing.expect(!out[1].down and !out[2].down);
}

test "diffReports ignores the rollover report" {
    var out: [20]KeyEvent = undefined;
    const a: Report = .{ 0, 0, 0x04, 0, 0, 0, 0, 0 };
    const roll: Report = .{ 0, 0, 1, 1, 1, 1, 1, 1 };
    try testing.expectEqual(@as(usize, 0), diffReports(a, roll, &out));
}

test "fifoLayout fits the RAM" {
    const f = fifoLayout(4080, 8);
    try testing.expectEqual(@as(u32, 4072), f.top);
    try testing.expectEqual(@as(u32, 524), f.rx);
    try testing.expectEqual(f.top, f.rx + f.p + f.np);
}
