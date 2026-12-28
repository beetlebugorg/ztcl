//! UDP channels: `ztcl::socket udp` and the options of a datagram
//! channel (docs/dev/sockets.md).
//!
//! A UDP channel is a channel of `chan.zig` of the kind `.udp`. One fill
//! of its buffer is one `recvfrom`: the datagram goes in the buffer, and
//! its sender goes in `State.peer` (`fconfigure -peer`). One flush of the
//! output buffer is one `sendto`, to the address of `-remote`, or to the
//! connected address of a channel that `ztcl::socket udp HOST PORT`
//! opened.
//!
//! The network policy of `socket` holds for each datagram. The command
//! checks the local address, the address of the connect, and each
//! address of `-remote` before the system sees it. A read drops each
//! datagram whose sender the policy refuses and counts it in
//! `-dropped`. A join of a multicast group needs a group that the policy
//! allows by address, so the default policy (`loopback`) allows none.
//!
//! The limits are fixed: 64 UDP channels in an interpreter, 20 groups
//! for a channel, and 65,507 bytes in a datagram that a script sends.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("interp/interp.zig");
const Interp = interp.Interp;
const Error = interp.Error;
const Cmd = interp.Cmd;
const value = @import("value.zig");
const Value = value.Value;
const chan = @import("chan.zig");
const chanwait = @import("chanwait.zig");
const sys = @import("sys.zig");
const event = @import("event.zig");
const sock = @import("sock.zig");
const mods = @import("modules.zig");

/// The largest datagram that a script sends: 65,535 less the headers of
/// IPv4 and UDP.
pub const max_send = 65507;
/// The room of one read: the largest UDP datagram.
pub const max_recv = 65535;
pub const max_channels = 64;
pub const max_groups = 20;

const Group = struct { addr: sys.Addr, iface: ?sys.Addr = null, index: u32 = 0 };

/// The state of a UDP channel, in `Channel.udp`.
pub const State = struct {
    v6: bool,
    /// The address of the next send, from `-remote`.
    remote: ?sys.Addr = null,
    /// The host word and port of `-remote`, as the script gave them.
    remote_host: []const u8 = "",
    remote_port: u16 = 0,
    /// True for a channel of `ztcl::socket udp HOST PORT`.
    connected: bool = false,
    /// The sender of the last datagram.
    peer: ?sys.Addr = null,
    /// The datagrams that the policy refused.
    dropped: u64 = 0,
    groups: [max_groups]Group = undefined,
    n_groups: usize = 0,
};

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn stateOf(c: *chan.Channel) *State {
    return @ptrCast(@alignCast(c.udp.?));
}

/// A copy of the state of `c` in the memory `a` of another heap.
pub fn copyState(a: std.mem.Allocator, c: *chan.Channel) std.mem.Allocator.Error!*anyopaque {
    const n = try a.create(State);
    n.* = stateOf(c).*;
    n.remote_host = a.dupe(u8, n.remote_host) catch |e| {
        a.destroy(n);
        return e;
    };
    return n;
}

/// Frees a state that `copyState` made in `a`.
pub fn freeState(a: std.mem.Allocator, c: *chan.Channel) void {
    const st = stateOf(c);
    a.free(st.remote_host);
    a.destroy(st);
}

/// Reads one datagram into `room` for `chan.fillMore`. A datagram whose
/// sender the policy refuses is dropped, and the read goes on to the
/// next one. A datagram of no bytes is not the end of the data, so a
/// read waits for the next one.
pub fn read(it: *Interp, c: *chan.Channel, room: []u8) Error!sys.IoResult {
    const st = stateOf(c);
    // One time for the whole read, with the datagrams that it drops.
    var left = event.waitLimit(it);
    while (true) {
        // Each datagram has its wait: the next one after a dropped datagram
        // can stay out past a time limit of `it`.
        try chanwait.waitRead(it, c);
        if (c.blocking) try event.waitLeft(it, c.fd, false, &left);
        switch (sys.recvDgram(c.fd, room)) {
            .got => |g| {
                if (!sock.permits(it.hosts.net, g.from, g.from.port, null)) {
                    st.dropped += 1;
                    continue;
                }
                st.peer = g.from;
                if (g.n == 0) {
                    if (c.blocking) continue;
                    return .again;
                }
                return .{ .n = g.n };
            },
            .again => return .again,
            .err => |f| {
                // An ICMP error of an earlier send to a closed port is
                // no datagram (Linux gives it to the next read of a
                // connected socket).
                if (eql(f.name, "ECONNREFUSED")) {
                    if (c.blocking) continue;
                    return .again;
                }
                return .{ .err = f };
            },
        }
    }
}

/// Sends the output buffer as one datagram, for `chan.flushOut`.
pub fn send(it: *Interp, c: *chan.Channel, data: []const u8) Error!void {
    const st = stateOf(c);
    const what = try std.fmt.allocPrint(it.alloc(), "error writing \"{s}\": ", .{c.name});
    if (data.len > max_send) return sock.sysError(it, .{ .name = "EMSGSIZE", .text = "message too long" }, what);
    const to: ?sys.Addr = if (st.connected) null else st.remote orelse
        return sock.sysError(it, .{ .name = "EDESTADDRREQ", .text = "destination address required" }, what);
    if (sys.sendDgram(c.fd, data, to)) |f| return sock.sysError(it, f, what);
    @import("meter.zig").countIo(it, .socket, false, data.len, c.peer_host);
}

/// The family word of a channel.
fn familyWord(st: *const State) []const u8 {
    return if (st.v6) "inet6" else "inet";
}

fn pair(it: *Interp, host: []const u8, port: u16) Error!Value {
    return value.newList(it.alloc(), &.{ .{ .str = host }, .{ .int = port } });
}

fn addrPair(it: *Interp, n: sys.Addr) Error!Value {
    return pair(it, try sock.addrText(it, n), n.port);
}

fn groupList(it: *Interp, st: *const State) Error!Value {
    const a = it.alloc();
    var out: std.ArrayList(Value) = .empty;
    for (st.groups[0..st.n_groups]) |g| {
        const t = try sock.addrText(it, g.addr);
        if (g.iface) |i| {
            try out.append(a, try value.newList(a, &.{ .{ .str = t }, .{ .str = try sock.addrText(it, i) } }));
        } else if (g.index != 0) {
            try out.append(a, try value.newList(a, &.{ .{ .str = t }, .{ .int = g.index } }));
        } else try out.append(a, .{ .str = t });
    }
    return value.newList(a, out.items);
}

/// The names of the options of a UDP channel, in the order of
/// `fconfigure` with no option. `-mcastadd`, `-mcastdrop`, and `-mcastif`
/// only set.
const listed = [_][]const u8{ "-broadcast", "-dropped", "-family", "-mcastgroups", "-mcastloop", "-myport", "-peer", "-remote", "-ttl" };

/// One option of `fconfigure` on a UDP channel, or null.
pub fn option(it: *Interp, c: *chan.Channel, o: []const u8) Error!?Value {
    const st = stateOf(c);
    if (eql(o, "-peer")) return if (st.peer) |p| try addrPair(it, p) else Value.empty;
    if (eql(o, "-remote")) {
        if (st.remote_host.len == 0) return Value.empty;
        return try pair(it, st.remote_host, st.remote_port);
    }
    if (eql(o, "-myport")) return .{ .int = if (sys.sockName(c.fd)) |n| n.port else 0 };
    if (eql(o, "-family")) return .{ .str = familyWord(st) };
    if (eql(o, "-dropped")) return .{ .int = @intCast(@min(st.dropped, std.math.maxInt(i64))) };
    if (eql(o, "-mcastgroups")) return try groupList(it, st);
    if (eql(o, "-broadcast")) return .{ .int = @intFromBool((sys.udpGet(c.fd, st.v6, .broadcast) orelse 0) != 0) };
    if (eql(o, "-mcastloop")) return .{ .int = @intFromBool((sys.udpGet(c.fd, st.v6, .mcast_loop) orelse 0) != 0) };
    if (eql(o, "-ttl")) return .{ .int = sys.udpGet(c.fd, st.v6, .ttl) orelse 0 };
    return null;
}

/// Adds the options of a UDP channel to the list of `fconfigure`.
pub fn options(it: *Interp, c: *chan.Channel, out: *std.ArrayList(Value)) Error!void {
    for (listed) |o| {
        try out.append(it.alloc(), .{ .str = o });
        try out.append(it.alloc(), (try option(it, c, o)).?);
    }
}

/// The error of an unknown option of a UDP channel.
pub fn badOption(it: *Interp, o: []const u8) Error {
    const base = if (it.tcl9()) "-blocking, -buffering, -buffersize, -encoding, -eofchar, -profile, -translation" else "-blocking, -buffering, -buffersize, -encoding, -eofchar, -translation";
    return it.failCode("TCL LOOKUP INDEX option", "bad option \"{s}\": should be one of {s}, -broadcast, -dropped, -family, -mcastadd, -mcastdrop, -mcastgroups, -mcastif, -mcastloop, -myport, -peer, -remote, or -ttl", .{ o, base });
}

fn optError(it: *Interp, o: []const u8, f: sys.Fail) Error {
    const code = try std.fmt.allocPrint(it.alloc(), "POSIX {s} {{{s}}}", .{ f.name, f.text });
    return it.failCode(code, "couldn't set {s}: {s}", .{ o, f.text });
}

/// A group word: an address literal of the family of the channel.
fn groupAddr(it: *Interp, st: *const State, o: []const u8, text: []const u8) Error!sys.Addr {
    const g = sys.parseAddr(text) orelse return it.failCode("ZTCL SOCKET GROUP", "couldn't set {s}: \"{s}\" is not an address", .{ o, text });
    if (g.v6 != st.v6) return it.failCode("ZTCL SOCKET FAMILY", "couldn't set {s}: \"{s}\" is not an address of the family {s}", .{ o, text, familyWord(st) });
    const multi = if (g.v6) g.bytes[0] == 0xff else g.bytes[0] >= 224 and g.bytes[0] <= 239;
    if (!multi) return it.failCode("ZTCL SOCKET GROUP", "couldn't set {s}: \"{s}\" is not a multicast address", .{ o, text });
    return g;
}

/// The interface of a group or of `-mcastif`: an IPv4 address, or for
/// IPv6 the index of the interface.
fn ifaceOf(it: *Interp, st: *const State, o: []const u8, v: Value, g: *Group) Error!void {
    if (st.v6) {
        const n = v.asInt() orelse return it.failCode("ZTCL SOCKET INTERFACE", "couldn't set {s}: the interface of IPv6 is an index, not \"{s}\"", .{ o, try it.gotText(v) });
        if (n < 0 or n > std.math.maxInt(u32)) return it.failCode("ZTCL SOCKET INTERFACE", "couldn't set {s}: bad interface index {d}", .{ o, n });
        g.index = @intCast(n);
        return;
    }
    const t = try it.str(v);
    const i = sys.parseAddr(t) orelse return it.failCode("ZTCL SOCKET INTERFACE", "couldn't set {s}: \"{s}\" is not an address", .{ o, t });
    if (i.v6) return it.failCode("ZTCL SOCKET FAMILY", "couldn't set {s}: \"{s}\" is not an address of the family inet", .{ o, t });
    g.iface = i;
}

fn sameGroup(a: Group, b: Group) bool {
    const ia: [4]u8 = if (a.iface) |i| i.bytes[0..4].* else @splat(0);
    const ib: [4]u8 = if (b.iface) |i| i.bytes[0..4].* else @splat(0);
    return a.addr.v6 == b.addr.v6 and std.mem.eql(u8, &a.addr.bytes, &b.addr.bytes) and a.index == b.index and std.mem.eql(u8, &ia, &ib);
}

/// Sets an option of a UDP channel. Gives false for a name that is not
/// an option of UDP.
pub fn set(it: *Interp, c: *chan.Channel, o: []const u8, v: Value) Error!bool {
    const st = stateOf(c);
    for ([_][]const u8{ "-peer", "-myport", "-family", "-dropped", "-mcastgroups" }) |ro| {
        if (eql(o, ro)) return it.failCode("ZTCL SOCKET READONLY", "option \"{s}\" is read only", .{o});
    }
    if (eql(o, "-remote")) {
        const l = try it.list(v);
        if (l.len != 2) return it.failCode("ZTCL SOCKET REMOTE", "couldn't set -remote: the value is a list of a host and a port", .{});
        const host = try it.str(l[0]);
        const port = try sock.portOf(it, l[1]);
        const found = try sock.allowed(it, host, port, "host");
        var pick: ?sys.Addr = null;
        for (found) |x| if (x.v6 == st.v6) {
            pick = x;
            break;
        };
        var to = pick orelse return it.failCode("ZTCL SOCKET FAMILY", "couldn't set -remote: \"{s}\" has no address of the family {s}", .{ host, familyWord(st) });
        to.port = port;
        if (st.connected) if (sys.udpSetPeer(c.fd, to)) |f| return optError(it, o, f);
        st.remote = to;
        st.remote_host = try it.alloc().dupe(u8, host);
        st.remote_port = port;
        c.peer_host = st.remote_host;
        return true;
    }
    if (eql(o, "-broadcast") or eql(o, "-mcastloop")) {
        const b = try @import("expr.zig").truthy(it, v);
        if (sys.udpSet(c.fd, st.v6, if (eql(o, "-broadcast")) .broadcast else .mcast_loop, @intFromBool(b))) |f| return optError(it, o, f);
        return true;
    }
    if (eql(o, "-ttl")) {
        const n = try it.int(v);
        if (n < 0 or n > 255) return it.failCode("ZTCL SOCKET TTL", "couldn't set -ttl: {d} is not from 0 to 255", .{n});
        if (sys.udpSet(c.fd, st.v6, .ttl, @intCast(n))) |f| return optError(it, o, f);
        if (sys.udpSet(c.fd, st.v6, .mcast_ttl, @intCast(n))) |f| return optError(it, o, f);
        return true;
    }
    if (eql(o, "-mcastif")) {
        var g: Group = .{ .addr = .{} };
        try ifaceOf(it, st, o, v, &g);
        if (sys.mcastIf(c.fd, st.v6, g.iface orelse .{}, g.index)) |f| return optError(it, o, f);
        return true;
    }
    if (eql(o, "-mcastadd") or eql(o, "-mcastdrop")) {
        const join = eql(o, "-mcastadd");
        const l = try it.list(v);
        if (l.len < 1 or l.len > 2) return it.failCode("ZTCL SOCKET GROUP", "couldn't set {s}: the value is a group, or a list of a group and an interface", .{o});
        var g: Group = .{ .addr = try groupAddr(it, st, o, try it.str(l[0])) };
        if (l.len == 2) try ifaceOf(it, st, o, l[1], &g);
        var at: ?usize = null;
        for (st.groups[0..st.n_groups], 0..) |h, k| {
            if (sameGroup(h, g)) at = k;
        }
        if (join) {
            if (at != null) return true;
            if (!sock.permits(it.hosts.net, g.addr, 0, null)) return it.failCode("ZTCL NET DENIED", "couldn't set -mcastadd: the network policy does not allow the group \"{s}\"", .{try it.str(l[0])});
            if (st.n_groups == max_groups) return it.failCode("ZTCL LIMIT GROUPS", "couldn't set -mcastadd: a socket joins at most {d} groups", .{max_groups});
            if (sys.mcastMember(c.fd, true, g.addr, g.iface, g.index)) |f| return optError(it, o, f);
            st.groups[st.n_groups] = g;
            st.n_groups += 1;
        } else {
            const k = at orelse return it.failCode("ZTCL SOCKET GROUP", "couldn't set -mcastdrop: the socket is not in the group \"{s}\"", .{try it.str(l[0])});
            if (sys.mcastMember(c.fd, false, g.addr, g.iface, g.index)) |f| return optError(it, o, f);
            st.groups[k] = st.groups[st.n_groups - 1];
            st.n_groups -= 1;
        }
        return true;
    }
    return false;
}

fn countOpen(it: *Interp) usize {
    var n: usize = 0;
    var vals = it.chans.table.iterator();
    while (vals.next()) |e| {
        if (e.value_ptr.*.kind == .udp) n += 1;
    }
    return n;
}

const usage = "ztcl::socket udp ?-family inet|inet6? ?-myaddr addr? ?-myport port? ?-reuseaddr boolean? ?host port?";

/// `ztcl::socket TYPE ?options? ?host port?`: a channel of a socket type
/// other than TCP. This stage has UDP.
pub fn cmdSocket(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("ztcl::socket type ?-option value ...? ?host port?");
    const ty = try it.str(argv[1]);
    if (!eql(ty, "udp")) {
        const code = try it.str(try value.newList(it.alloc(), &.{ .{ .str = "TCL" }, .{ .str = "LOOKUP" }, .{ .str = "INDEX" }, .{ .str = "type" }, .{ .str = ty } }));
        return it.failCode(code, "bad type \"{s}\": must be udp", .{ty});
    }
    var family: ?bool = null;
    var my_addr: ?[]const u8 = null;
    var my_port: u16 = 0;
    var reuse = false;
    var i: usize = 2;
    while (i < argv.len) : (i += 1) {
        const o = try it.str(argv[i]);
        if (o.len == 0 or o[0] != '-') break;
        if (i + 1 >= argv.len) return it.fail("no argument given for {s} option", .{o});
        i += 1;
        if (eql(o, "-family")) {
            const f = try it.str(argv[i]);
            if (eql(f, "inet")) family = false else if (eql(f, "inet6")) family = true else return it.failCode("TCL LOOKUP INDEX family", "bad family \"{s}\": must be inet or inet6", .{f});
        } else if (eql(o, "-myaddr")) {
            my_addr = try it.str(argv[i]);
        } else if (eql(o, "-myport")) {
            my_port = try sock.portOf(it, argv[i]);
        } else if (eql(o, "-reuseaddr")) {
            reuse = try @import("expr.zig").truthy(it, argv[i]);
        } else return it.failCode("TCL LOOKUP INDEX option", "bad option \"{s}\": must be -family, -myaddr, -myport, or -reuseaddr", .{o});
    }
    const rest = argv[i..];
    if (rest.len != 0 and rest.len != 2) return it.wrongArgs(usage);
    const a = it.alloc();
    // The connected address, which also sets the family when nothing else
    // does.
    var target: ?sys.Addr = null;
    var host: []const u8 = "";
    if (rest.len == 2) {
        host = try it.str(rest[0]);
        const p = try sock.portOf(it, rest[1]);
        for (try sock.allowed(it, host, p, "host")) |x| {
            if (family) |f| if (x.v6 != f) continue;
            target = x;
            break;
        }
        var t = target orelse return it.failCode("ZTCL SOCKET FAMILY", "couldn't open socket: \"{s}\" has no address of the family {s}", .{ host, if (family.?) "inet6" else "inet" });
        t.port = p;
        target = t;
        family = family orelse t.v6;
    }
    var bind: sys.Addr = .{ .port = my_port };
    if (my_addr) |m| {
        var found: std.ArrayList(sys.Addr) = .empty;
        try sys.resolve(a, m, &found);
        if (found.items.len == 0) return it.fail("couldn't open socket: host is unreachable (Name or service not known)", .{});
        var ok: ?sys.Addr = null;
        for (found.items) |x| {
            if (family) |f| if (x.v6 != f) continue;
            const wild = std.mem.allEqual(u8, &x.bytes, 0);
            if (sock.permits(it.hosts.net, x, my_port, m) or (wild and it.hosts.net != .loopback)) {
                ok = x;
                break;
            }
        }
        bind = ok orelse return sock.denied(it, "address", m);
        bind.port = my_port;
    } else {
        const v6 = family orelse false;
        // A loopback policy binds the loopback address, as `socket
        // -server` does; each other policy binds all addresses and
        // checks each sender.
        if (it.hosts.net == .loopback) {
            bind = if (v6) .{ .v6 = true, .bytes = @as([15]u8, @splat(0)) ++ [_]u8{1} } else .{ .bytes = .{ 127, 0, 0, 1 } ++ @as([12]u8, @splat(0)) };
        } else bind = .{ .v6 = v6 };
        bind.port = my_port;
    }
    if (countOpen(it) >= max_channels) return it.failCode("ZTCL LIMIT SOCKETS", "couldn't open socket: an interpreter has at most {d} UDP sockets", .{max_channels});
    try @import("chanlimit.zig").room(it, 1, "couldn't open socket", .{});
    const fd = switch (sys.udpOpen(bind, reuse)) {
        .fd => |x| x,
        .err => |f| return sock.sysError(it, f, "couldn't open socket: "),
    };
    if (target) |t| if (sys.udpSetPeer(fd, t)) |f| {
        sys.close(fd);
        return sock.sysError(it, f, "couldn't open socket: ");
    };
    const st = try a.create(State);
    st.* = .{ .v6 = bind.v6, .connected = target != null };
    if (target) |t| {
        st.remote = t;
        st.remote_host = try a.dupe(u8, host);
        st.remote_port = t.port;
    }
    const c = try chan.adopt(it, "sock", fd, true, true);
    c.kind = .udp;
    c.udp = st;
    c.peer_host = st.remote_host;
    return .{ .str = c.name };
}

/// The package `udp`: the commands of tcludp on `ztcl::socket udp`, so
/// that a script for tclsh with tcludp runs. `udp_peek` is not offered.
pub const modules_list = [_]mods.Module{.{
    .name = "udp",
    .version = "1.0.12",
    .needs = @backingInt(interp.Capability.socket),
    .script =
    \\proc ::udp_open {args} {
    \\    set port 0
    \\    set opts {}
    \\    foreach a $args {
    \\        switch -- $a {
    \\            reuse {lappend opts -reuseaddr 1}
    \\            ipv6 {lappend opts -family inet6}
    \\            default {
    \\                if {![string is integer -strict $a]} {
    \\                    return -code error "wrong # args: should be \"udp_open ?localport? ?reuse? ?ipv6?\""
    \\                }
    \\                set port $a
    \\            }
    \\        }
    \\    }
    \\    ::ztcl::socket udp -myport $port {*}$opts
    \\}
    \\proc ::udp_conf {sock args} {
    \\    if {[llength $args] == 2 && [string index [lindex $args 0] 0] ne "-"} {
    \\        fconfigure $sock -remote $args
    \\        return
    \\    }
    \\    if {[llength $args] == 1} {
    \\        return [fconfigure $sock [lindex $args 0]]
    \\    }
    \\    if {[llength $args] == 0 || [llength $args] % 2} {
    \\        return -code error "wrong # args: should be \"udp_conf fileId ?-option value ...?\" or \"udp_conf fileId host port\""
    \\    }
    \\    fconfigure $sock {*}$args
    \\    if {[lindex $args end-1] in {-mcastadd -mcastdrop}} {
    \\        return [fconfigure $sock -mcastgroups]
    \\    }
    \\    return
    \\}
    ,
}};

pub const modules: []const mods.Module = &modules_list;
