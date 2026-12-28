//! The network of the Pi 5 for programs: the driver of the plug (`eth.zig`)
//! below the IP code of the Zero (`pi/net.zig`), and the sockets of ztcl.
//!
//! One core does all the work, so `poll` runs in each step of the app, and in
//! each wait of a socket. Nothing listens on the network: the door of the Zero
//! for scripts and kernels is shut.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const board = @import("board.zig");
const eth = @import("eth.zig");
const rng = @import("rng.zig");
const net = @import("../pi/net.zig");
const netfd = @import("../pi/netfd.zig");
const timer = @import("../a64/timer.zig");

pub var on = false;

/// Starts the cable, and gives sockets to ztcl. Call it after `usb.init` and
/// before the first interpreter.
pub fn init() (eth.Error || error{NoRandom})!void {
    try rng.init();
    try eth.start();
    net.remote = false;
    net.mac = eth.mac;
    net.send = eth.send;
    netfd.rest = rest;
    netfd.random = rng.fill;
    netfd.install();
    on = true;
}

pub fn poll() void {
    if (!on) return;
    _ = eth.poll(&net.rx, 64);
    if (eth.state == .up) net.tick(timer.monoNow(null));
}

fn rest(micros: i64) void {
    const end = timer.monoNow(null) + micros;
    while (true) {
        poll();
        if (timer.monoNow(null) >= end) return;
        asm volatile ("wfe");
    }
}

/// The state for a person, such as "192.168.1.20 at 1000 Mbit/s".
pub fn describe(buf: []u8) []const u8 {
    if (!on) return "off";
    if (eth.state != .up) return "no cable";
    if (!net.bound()) return "waits for an address";
    return std.fmt.bufPrint(buf, "{d}.{d}.{d}.{d} at {d} Mbit/s, {d} frames in, {d} out, {d} lost", .{ net.ip[0], net.ip[1], net.ip[2], net.ip[3], eth.speed, eth.got, net.sent, eth.lost }) catch "on";
}
