//! The optional `socket` command (capability `socket`).
//!
//! A socket is a channel of `chan.zig` on a TCP connection. The
//! embedder gives a network policy in `Interp.net`:
//!
//! - `loopback` allows 127.0.0.0/8 and ::1. It is the default.
//! - `allow` is a list of rules. A rule has a host name or an address
//!   range, and a port range.
//! - `any` allows each address.
//!
//! `sys.resolve` is the only name lookup. The command checks each
//! address that a name gives before it connects, and it checks the
//! address of the connection again after the connect. A server checks
//! its listening address and each peer, and it closes a peer that the
//! policy does not allow. A child interpreter has the policy of its
//! parent. The event loop of `event.zig` runs the accept command and
//! the `fileevent` scripts.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const interp = @import("interp/interp.zig");
const value = @import("value.zig");
const chan = @import("chan.zig");
const chanwait = @import("chanwait.zig");
const chanlimit = @import("chanlimit.zig");
const event = @import("event.zig");
const sys = @import("sys.zig");
const dns = @import("dns.zig");
const dnsjob = @import("dnsjob.zig");
const Value = value.Value;
const Interp = interp.Interp;
const Cmd = interp.Cmd;
const Error = interp.Error;

/// One rule of an allowlist. An address matches when it is in the
/// range, or when the script gave the host name of the rule. The port
/// is the remote port of a client and the local port of a server.
pub const Rule = struct {
    host: ?[]const u8 = null,
    net: ?sys.Addr = null,
    /// The count of leading bits of `net` that must match.
    bits: u8 = 0,
    port_lo: u16 = 0,
    port_hi: u16 = 65535,
    /// A rule of `in:`: it takes connections to a server of the script,
    /// and allows no connection out and no DNS answer (ztcl#2542).
    in_only: bool = false,
    /// A rule of `dns:`: a name, `*.SUFFIX`, or `*` that
    /// `ztcl::dns resolve` can look up (ztcl#2598). `host` and `net` are
    /// null, so the rule matches no connection, no server, no datagram,
    /// and no lookup of `socket`.
    lookup: ?[]const u8 = null,
};

pub const Policy = union(enum) {
    loopback,
    allow: []const Rule,
    any,
};

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

/// True for 127.0.0.0/8, ::1, and an IPv4 loopback address in the
/// IPv6 form.
pub fn isLoop(n: sys.Addr) bool {
    if (!n.v6) return n.bytes[0] == 127;
    const one = @as([15]u8, @splat(0)) ++ [_]u8{1};
    if (std.mem.eql(u8, &n.bytes, &one)) return true;
    const mapped = @as([10]u8, @splat(0)) ++ [_]u8{ 0xff, 0xff, 127 };
    return std.mem.eql(u8, n.bytes[0..13], &mapped);
}

fn inRange(addr: sys.Addr, net: sys.Addr, bits: u8) bool {
    if (addr.v6 != net.v6) return false;
    const total: u8 = if (addr.v6) 128 else 32;
    const n = @min(bits, total);
    const whole = n / 8;
    if (!std.mem.eql(u8, addr.bytes[0..whole], net.bytes[0..whole])) return false;
    const rest: u3 = @intCast(n % 8);
    if (rest == 0) return true;
    const mask: u8 = @as(u8, 0xff) << @intCast(8 - @as(u4, rest));
    return addr.bytes[whole] & mask == net.bytes[whole] & mask;
}

/// A host of a rule matches a name: the same name, or a pattern
/// `*.SUFFIX` and a name below SUFFIX, as in the NAT of `ztcl::vm`.
/// Case does not matter.
fn hostMatch(pattern: []const u8, name: []const u8) bool {
    if (std.mem.startsWith(u8, pattern, "*.")) {
        const suf = pattern[1..];
        return name.len > suf.len and std.ascii.endsWithIgnoreCase(name, suf);
    }
    return std.ascii.eqlIgnoreCase(pattern, name);
}

/// True when a host rule of the policy matches `name` and `port`. Under
/// `allow`, only such a name gets a DNS query (ztcl#1279), so a script
/// cannot send data off the machine in the names of its queries.
pub fn hostRule(policy: Policy, name: []const u8, port: u16) bool {
    const rules = switch (policy) {
        .allow => |r| r,
        else => return false,
    };
    for (rules) |r| {
        if (r.in_only or port < r.port_lo or port > r.port_hi) continue;
        if (r.host) |h| if (hostMatch(h, name)) return true;
    }
    return false;
}

/// True when the policy lets `ztcl::dns resolve` ask for `name`: under
/// `allow`, a rule of `dns:` or a host rule, whatever its port, matches
/// it. A dot at the end of a name does not count.
pub fn lookupRule(policy: Policy, name_in: []const u8) bool {
    const rules = switch (policy) {
        .loopback => return false,
        .any => return true,
        .allow => |r| r,
    };
    const name = undot(name_in);
    for (rules) |r| {
        if (r.lookup) |p| if (eql(p, "*") or hostMatch(p, name)) return true;
        if (r.host) |h| if (hostMatch(undot(h), name)) return true;
    }
    return false;
}

/// A name with no dot at its end.
pub fn undot(name: []const u8) []const u8 {
    return if (std.mem.endsWith(u8, name, ".")) name[0 .. name.len - 1] else name;
}

/// True when an address rule of the policy covers `addr` and `port`.
fn addressRule(policy: Policy, addr: sys.Addr, port: u16) bool {
    const rules = switch (policy) {
        .allow => |r| r,
        else => return false,
    };
    for (rules) |r| {
        if (r.in_only or port < r.port_lo or port > r.port_hi) continue;
        if (r.net) |net| if (inRange(addr, net, r.bits)) return true;
    }
    return false;
}

/// True for an address of this machine or of its local network: a
/// loopback, private, link-local (with the metadata address of the
/// clouds, 169.254.169.254), unspecified, or multicast address, in
/// IPv4, IPv6, or IPv4 in the IPv6 form. A DNS answer for a name of a
/// host rule cannot point there (DNS rebinding); an address rule must
/// name it.
pub fn isLocal(addr: sys.Addr) bool {
    var b = addr.bytes;
    var v6 = addr.v6;
    const mapped = @as([10]u8, @splat(0)) ++ [_]u8{ 0xff, 0xff };
    if (v6 and std.mem.eql(u8, b[0..12], &mapped)) {
        b = b[12..16].* ++ @as([12]u8, @splat(0));
        v6 = false;
    }
    if (!v6) {
        return b[0] == 0 or b[0] == 127 or b[0] == 10 or
            (b[0] == 172 and b[1] & 0xf0 == 16) or
            (b[0] == 192 and b[1] == 168) or
            (b[0] == 169 and b[1] == 254) or
            (b[0] == 100 and b[1] & 0xc0 == 64) or
            b[0] >= 224;
    }
    if (std.mem.allEqual(u8, b[0..15], 0) and b[15] <= 1) return true; // :: and ::1
    return b[0] & 0xfe == 0xfc or // fc00::/7
        (b[0] == 0xfe and b[1] & 0xc0 == 0x80) or // fe80::/10
        b[0] == 0xff; // multicast
}

/// True when the policy allows a connection with this address and
/// port. `host` is the name that the script gave, or null for a peer.
/// A rule of `in:` does not count: see `permitsIn`.
pub fn permits(policy: Policy, addr: sys.Addr, port: u16, host: ?[]const u8) bool {
    return check(policy, addr, port, host, false);
}

/// `permits` for a server of the script: the address that it listens on,
/// and each peer that it accepts. A rule of `in:` counts here, and only
/// here.
pub fn permitsIn(policy: Policy, addr: sys.Addr, port: u16, host: ?[]const u8) bool {
    return check(policy, addr, port, host, true);
}

fn check(policy: Policy, addr: sys.Addr, port: u16, host: ?[]const u8, in: bool) bool {
    switch (policy) {
        .any => return true,
        .loopback => return isLoop(addr),
        .allow => |rules| {
            for (rules) |r| {
                if (r.in_only and !in) continue;
                if (port < r.port_lo or port > r.port_hi) continue;
                if (r.net) |net| {
                    if (inRange(addr, net, r.bits)) return true;
                }
                if (r.host) |name| {
                    if (host) |h| if (hostMatch(name, h)) return true;
                }
            }
            return false;
        },
    }
}

/// Reads a policy: `loopback`, `any`, or `allow=` and a list of rules
/// with commas between them. A rule is `host`, `*.SUFFIX` (each host
/// below SUFFIX), `address`, or `address/bits`, with an optional
/// `:port` or `:port-port`. An IPv6
/// address is in brackets. A rule of an address that starts with `in:`
/// takes connections to a server only. A rule `dns:NAME`,
/// `dns:*.SUFFIX`, or `dns:*` allows a lookup of the name and no
/// connection; it has no port. `dns:53` stays the host `dns` with a
/// port. Gives null for a bad text.
pub fn parsePolicy(a: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error!?Policy {
    if (eql(text, "loopback")) return .loopback;
    if (eql(text, "any")) return .any;
    if (!std.mem.startsWith(u8, text, "allow=")) return null;
    var rules: std.ArrayList(Rule) = .empty;
    var items = std.mem.tokenizeScalar(u8, text[6..], ',');
    while (items.next()) |item| {
        var r: Rule = .{};
        var head = item;
        if (std.mem.startsWith(u8, item, "dns:") and std.mem.indexOfNone(u8, item[4..], "0123456789-") != null) {
            const name = undot(item[4..]);
            const base = if (std.mem.startsWith(u8, name, "*.")) name[2..] else name;
            if (!eql(item[4..], "*") and (!dns.validName(base) or std.mem.endsWith(u8, base, ".") or sys.parseAddr(base) != null)) return null;
            r.lookup = try a.dupe(u8, name);
            try rules.append(a, r);
            continue;
        }
        if (std.mem.startsWith(u8, item, "in:")) {
            r.in_only = true;
            head = item[3..];
        }
        const whole = head;
        // The port part follows the last colon outside brackets.
        const close = std.mem.lastIndexOfScalar(u8, whole, ']');
        if (std.mem.lastIndexOfScalar(u8, whole, ':')) |k| {
            if (close == null or k > close.?) {
                if (close != null or std.mem.count(u8, whole, ":") == 1) {
                    const ports = whole[k + 1 ..];
                    head = whole[0..k];
                    const dash = std.mem.indexOfScalar(u8, ports, '-');
                    r.port_lo = std.fmt.parseInt(u16, ports[0 .. dash orelse ports.len], 10) catch return null;
                    r.port_hi = if (dash) |d| std.fmt.parseInt(u16, ports[d + 1 ..], 10) catch return null else r.port_lo;
                }
            }
        }
        var bits: ?u8 = null;
        if (std.mem.lastIndexOfScalar(u8, head, '/')) |k| {
            bits = std.fmt.parseInt(u8, head[k + 1 ..], 10) catch return null;
            head = head[0..k];
        }
        if (head.len >= 2 and head[0] == '[' and head[head.len - 1] == ']') head = head[1 .. head.len - 1];
        if (head.len == 0) return null;
        if (sys.parseAddr(head)) |addr| {
            r.net = addr;
            r.bits = bits orelse if (addr.v6) 128 else 32;
            if (r.bits > (if (addr.v6) @as(u8, 128) else 32)) return null;
        } else {
            // A rule of `in:` names addresses: a name has no peer to match.
            if (bits != null or r.in_only) return null;
            r.host = try a.dupe(u8, head);
        }
        try rules.append(a, r);
    }
    return .{ .allow = rules.items };
}

pub fn addrText(it: *Interp, n: sys.Addr) Error![]const u8 {
    const a = it.alloc();
    if (!n.v6) return std.fmt.allocPrint(a, "{d}.{d}.{d}.{d}", .{ n.bytes[0], n.bytes[1], n.bytes[2], n.bytes[3] });
    var groups: [8]u16 = undefined;
    for (0..8) |i| groups[i] = (@as(u16, n.bytes[i * 2]) << 8) | n.bytes[i * 2 + 1];
    // The longest run of zero groups becomes `::`.
    var best: usize = 0;
    var best_len: usize = 0;
    var i: usize = 0;
    while (i < 8) {
        var j = i;
        while (j < 8 and groups[j] == 0) j += 1;
        if (j - i > best_len) {
            best = i;
            best_len = j - i;
        }
        i = if (j == i) i + 1 else j;
    }
    var out: std.ArrayList(u8) = .empty;
    i = 0;
    while (i < 8) {
        if (best_len >= 2 and i == best) {
            try out.appendSlice(a, "::");
            i += best_len;
            continue;
        }
        if (out.items.len > 0 and out.items[out.items.len - 1] != ':') try out.append(a, ':');
        try out.print(a, "{x}", .{groups[i]});
        i += 1;
    }
    return out.items;
}

pub fn sysError(it: *Interp, f: sys.Fail, what: []const u8) Error {
    const code = try std.fmt.allocPrint(it.alloc(), "POSIX {s} {{{s}}}", .{ f.name, f.text });
    return it.failCode(code, "{s}{s}", .{ what, f.text });
}

fn nameList(it: *Interp, n: sys.Addr) Error!Value {
    const text = try addrText(it, n);
    return value.newList(it.alloc(), &.{ .{ .str = text }, .{ .str = if (isLoop(n)) "localhost" else text }, .{ .int = n.port } });
}

/// One option of `fconfigure` on a socket, or null.
pub fn option(it: *Interp, c: *chan.Channel, o: []const u8) Error!?Value {
    // A socket that still connects has no names yet, as in Tcl
    // (socket.test 14.16 and 14.17).
    if (c.connecting and (eql(o, "-sockname") or eql(o, "-peername"))) return Value.empty;
    if (eql(o, "-sockname")) return try sockNames(it, c);
    if (it.tcl9()) if (flagOf(o)) |f| return .{ .int = @intFromBool(sys.sockFlag(c.fd, f) orelse false) };
    if (eql(o, "-peername")) {
        // A server has no peer: Tcl gives the error of getpeername.
        const n = (if (c.kind == .server) null else sys.peerName(c.fd)) orelse {
            const f = chan.notConn(it);
            return it.failCode(try std.fmt.allocPrint(it.alloc(), "POSIX {s} {{{s}}}", .{ f.name, f.text }), "can't get peername: {s}", .{f.text});
        };
        return try nameList(it, n);
    }
    if (c.kind == .server) return null;
    if (eql(o, "-error")) {
        if (c.connecting) chanwait.progress(it, c);
        if (c.fail == null and !c.connecting) c.fail = sys.connectError(c.fd);
        const f = c.fail orelse return Value.empty;
        c.fail = null;
        return .{ .str = f.text };
    }
    if (eql(o, "-connecting")) return .{ .int = @intFromBool(c.connecting) };
    return null;
}

/// The flag of `-nodelay` or `-keepalive` (Tcl 9, TIP 344), or null.
pub fn flagOf(o: []const u8) ?sys.SockFlag {
    if (eql(o, "-nodelay")) return .nodelay;
    if (eql(o, "-keepalive")) return .keepalive;
    return null;
}

/// Sets `-nodelay` or `-keepalive` of a socket, as Tcl 9 does: a value
/// is a boolean, and a refusal of the system is an error of POSIX.
pub fn setFlag(it: *Interp, c: *chan.Channel, f: sys.SockFlag, v: Value) Error!void {
    const on = try @import("expr.zig").truthy(it, v);
    if (!sys.setSockFlag(c.fd, f, on)) return it.fail("couldn't set socket option: {s}", .{"invalid argument"});
}

/// Adds the socket options to the list of `fconfigure`.
pub fn options(it: *Interp, c: *chan.Channel, out: *std.ArrayList(Value)) Error!void {
    const a = it.alloc();
    if (c.kind == .socket) {
        if (sys.peerName(c.fd)) |n| {
            try out.append(a, .{ .str = "-peername" });
            try out.append(a, try nameList(it, n));
        }
    }
    if (sys.sockName(c.fd) != null) {
        try out.append(a, .{ .str = "-sockname" });
        try out.append(a, try sockNames(it, c));
    }
    if (it.tcl9()) for ([_][]const u8{ "-keepalive", "-nodelay" }) |o| {
        try out.append(a, .{ .str = o });
        try out.append(a, .{ .int = @intFromBool(sys.sockFlag(c.fd, flagOf(o).?) orelse false) });
    };
}

/// The address, the name, and the port of a socket. A server gives them
/// for each of its sockets, one for each address that it listens on, as
/// Tcl does.
fn sockNames(it: *Interp, c: *chan.Channel) Error!Value {
    const first = sys.sockName(c.fd) orelse return Value.empty;
    if (c.kind != .server or chan.siblings(c) == null) return nameList(it, first);
    const a = it.alloc();
    var out: std.ArrayList(Value) = .empty;
    var cur: ?*chan.Channel = c;
    while (cur) |s| : (cur = s.sibling) {
        const n = sys.sockName(s.fd) orelse continue;
        try out.appendSlice(a, try it.list(try nameList(it, n)));
    }
    return value.newList(a, out.items);
}

pub fn portOf(it: *Interp, v: Value) Error!u16 {
    const n = v.asInt() orelse return it.fail("expected integer but got {s}", .{try it.gotText(v)});
    if (n < 0 or n > 65535) return it.fail("couldn't open socket: port number too high", .{});
    return @intCast(n);
}

const usage9 = "socket ?-async? ?-myaddr addr? ?-myport myport? host port\" or \"socket -server command ?-backlog count? ?-myaddr addr? ?-reuseaddr boolean? ?-reuseport boolean? port";
const usage = "socket ?-myaddr addr? ?-myport myport? ?-async? host port\" or \"socket -server command ?-myaddr addr? port";

pub fn denied(it: *Interp, what: []const u8, word: []const u8) Error {
    return it.failCode("ZTCL NET DENIED", "couldn't open socket: the network policy does not allow the {s} \"{s}\"", .{ what, word });
}

/// True when the embedder changed the policy after a refusal of `host`
/// and `p` (`Interp.hosts.net_ask`). Only the root interpreter asks.
fn ask(it: *Interp, host: []const u8, p: u16) bool {
    if (it.parent != null) return false;
    const f = it.hosts.net_ask orelse return false;
    return f(it.hosts.net_ask_ctx, it, host, p);
}

/// The addresses of a host word that the policy allows.
pub fn allowed(it: *Interp, host: []const u8, p: u16, what: []const u8) Error![]sys.Addr {
    const a = it.alloc();
    var found: std.ArrayList(sys.Addr) = .empty;
    try sys.resolve(a, host, &found);
    // A name that is not literal, `localhost`, or in the hosts file goes
    // to the resolver, when the policy allows a query of it.
    var from_dns = false;
    // The name of the addresses: the host word, or the name with a
    // search name that the DNS answer is for.
    var name = host;
    if (found.items.len == 0 and needsDns(host)) {
        const pend = try prepare(it, host, p, what);
        var root = it;
        while (root.parent) |pa| root = pa;
        const r = if (cached(root, host, &pend, &found)) |hit| hit else try runLookup(it, root, a, host, &pend, root.hosts.dns_timeout_ms, &found);
        if (r.result == .timeout) return it.failCode("POSIX ETIMEDOUT {connection timed out}", "couldn't open socket: the DNS lookup of \"{s}\" timed out", .{host});
        if (r.name) |n| name = try a.dupe(u8, n.slice());
        from_dns = true;
    }
    if (found.items.len == 0) return it.failCode("POSIX ENOENT {host is unknown}", "couldn't open socket: host is unreachable (Name or service not known)", .{});
    var out = try policyAddrs(it, found.items, p, name, from_dns);
    if (out.len == 0 and ask(it, host, p)) out = try policyAddrs(it, found.items, p, name, from_dns);
    if (out.len == 0) return denied(it, what, host);
    return out;
}

/// True for a host word that only a resolver can give addresses for.
fn needsDns(host: []const u8) bool {
    return sys.parseAddr(host) == null and host.len > 0 and host.len <= 253;
}

/// The addresses of `found` that the policy allows for `name` and `p`.
/// An address of a DNS answer for a name of a host rule cannot be a
/// local address, unless an address rule names it (no rebinding).
fn policyAddrs(it: *Interp, found: []const sys.Addr, p: u16, name: []const u8, from_dns: bool) Error![]sys.Addr {
    var out: std.ArrayList(sys.Addr) = .empty;
    for (found) |addr| {
        if (!permits(it.hosts.net, addr, p, name)) continue;
        if (from_dns and it.hosts.net == .allow and isLocal(addr) and !addressRule(it.hosts.net, addr, p)) continue;
        try out.append(it.alloc(), addr);
    }
    return out.items;
}

/// A host rule of the policy for a name of a query.
const PolicyPort = struct {
    policy: Policy,
    port: u16,

    fn ok(ctx: *const anyopaque, name: []const u8) bool {
        const pp: *const PolicyPort = @ptrCast(@alignCast(ctx));
        return hostRule(pp.policy, name, pp.port);
    }
};

/// The checks of a lookup before its query, and what the query runs:
/// the resolver of the system, or the DNS client with its candidates.
/// A name with a bad byte, the policy `loopback`, and a name that no
/// host rule of `allow` covers (with no search name either) are errors
/// here, and no query goes out.
fn prepare(it: *Interp, host: []const u8, p: u16, what: []const u8) Error!dnsjob.Source {
    // A name with other bytes goes to no resolver (ztcl#1279).
    if (!dns.validName(host)) return it.failCode("POSIX EINVAL {invalid argument}", "couldn't open socket: bad host name \"{s}\": a name has letters, digits, hyphens, underscores, and dots", .{host});
    // A refusal asks the embedder once, then checks the new policy.
    if (source(it, host, p)) |src| return src;
    if (ask(it, host, p)) if (source(it, host, p)) |src| return src;
    return refusal(it, what, host);
}

/// The error of a lookup that the policy refuses.
fn refusal(it: *Interp, what: []const u8, host: []const u8) Error {
    if (it.hosts.net == .loopback) return it.failCode("ZTCL NET DENIED", "couldn't open socket: the network policy loopback allows no DNS lookup of \"{s}\"", .{host});
    return denied(it, what, host);
}

/// The part of `prepare` that reads the policy: null when it refuses
/// the lookup.
fn source(it: *Interp, host: []const u8, p: u16) ?dnsjob.Source {
    if (it.hosts.net == .loopback) return null;
    // Under `allow`, a query carries only a name of a host rule: the
    // name, or the name with a search name of resolv.conf.
    const ctx: PolicyPort = .{ .policy = it.hosts.net, .port = p };
    return sourceOf(it, host, if (it.hosts.net == .allow) .{ .ctx = &ctx, .ok = PolicyPort.ok } else null, null);
}

/// The lookup of `host` with the candidates that `filter` allows, or null
/// for none. `only` is one record type (`dns.Config.only`).
pub fn sourceOf(it: *Interp, host: []const u8, filter: ?dns.Filter, only: ?u16) ?dnsjob.Source {
    var root = it;
    while (root.parent) |pa| root = pa;
    // Windows, macOS, iOS, and Android: the resolver of the system,
    // unless the embedder gives the servers (as the tests do).
    if ((comptime builtin.os.tag == .windows or dns.libc_resolver) and root.hosts.dns_servers == null) {
        if (filter) |f| if (!f.ok(f.ctx, host)) return null;
        return .{ .system = only };
    }
    // The servers of the embedder come with no search list.
    var conf: dns.Config = .{ .only = only };
    if (root.hosts.dns_servers) |list| {
        const n = @min(list.len, dns.max_servers);
        @memcpy(conf.servers.items[0..n], list[0..n]);
        conf.servers.len = n;
    } else dns.systemConfig(&conf);
    if (root.hosts.mdns_target) |m| conf.mdns = m;
    const pl = dns.plan(&conf, host, filter);
    if (pl.n == 0) return null;
    return .{ .client = .{ .conf = conf, .plan = pl } };
}

/// The result of `runLookup`.
const Looked = struct { result: dns.Lookup, name: ?dns.NameBuf = null };

/// The answer of the cache of `root` for a lookup of the DNS client,
/// with its addresses added to `found`, or null.
fn cached(root: *Interp, host: []const u8, src: *const dnsjob.Source, found: *std.ArrayList(sys.Addr)) ?Looked {
    const cl = switch (src.*) {
        .client => |*x| x,
        .system => return null,
    };
    const e = root.hosts.dns_cache.get(dns.Cache.key(host, &cl.plan)) orelse return null;
    found.appendSlice(root.alloc(), e.found()) catch return null;
    return .{ .result = e.result, .name = if (e.count > 0) e.name else null };
}

/// Keeps the answer of the DNS client in the cache of `root`.
fn keep(root: *Interp, host: []const u8, plan: *const dns.Plan, r: dns.Searched, found: []const sys.Addr) void {
    root.hosts.dns_cache.put(root.heap.backing, dns.Cache.key(host, plan), r, found) catch {};
}

/// The query of a prepared lookup, and the cache of `root` for an
/// answer of the DNS client.
fn runLookup(it: *Interp, root: *Interp, a: std.mem.Allocator, host: []const u8, src: *const dnsjob.Source, timeout_ms: u32, found: *std.ArrayList(sys.Addr)) Error!Looked {
    const r = try look(it, a, src, host, timeout_ms, found);
    const cl = switch (src.*) {
        .client => |*x| x,
        .system => return .{ .result = r.result },
    };
    keep(root, host, &cl.plan, r, found.items);
    return .{ .result = r.result, .name = if (r.result == .found and found.items.len > 0) r.name else null };
}

/// `dnsjob.look` for a lookup in the call. Under `Interp.wait_limit` a
/// helper thread sends the queries, and the wait for its pipe ends at the
/// limit or a cancel. The thread ends soon after it.
pub fn look(it: *Interp, a: std.mem.Allocator, src: *const dnsjob.Source, host: []const u8, timeout_ms: u32, found: *std.ArrayList(sys.Addr)) Error!dns.Searched {
    const limit = event.waitLimit(it);
    if (limit == 0) return dnsjob.look(lookupOwner(it), a, src, host, timeout_ms, found);
    const most: u32 = @intCast(@min(timeout_ms, @divFloor(limit, 1000) + 100));
    try chanlimit.room(it, 2, "couldn't look up \"{s}\"", .{host});
    const started = dnsjob.start(lookupOwner(it), host, src.*, most, 0, null, false) catch
        return it.failCode("POSIX EMFILE {too many open files}", "couldn't look up \"{s}\": too many open files", .{host});
    const s = started orelse return dnsjob.look(lookupOwner(it), a, src, host, most, found);
    defer sys.close(s.fd);
    event.waitFd(it, s.fd, false) catch |e| {
        s.job.abandon();
        return e;
    };
    defer s.job.release();
    try found.appendSlice(a, s.job.found());
    return .{ .result = s.job.result, .name = s.job.name, .ttl = s.job.ttl };
}

/// The owner of a lookup of `it` (`dnsjob.Queue`): the root interpreter, or
/// the child of the root that `it` is or is in.
pub fn lookupOwner(it: *Interp) usize {
    var o = it;
    while (o.parent) |p| {
        if (p.parent == null) break;
        o = p;
    }
    return @intFromPtr(o);
}

/// `socket -async` for a name that needs a resolver: the checks of the
/// policy now, then the lookup on a helper thread (`dnsjob.zig`), and a
/// channel that waits for it. Null when the name needs no resolver or
/// no thread can run the lookup: the caller then goes on as for a
/// socket with no `-async` lookup.
fn startAsync(it: *Interp, host: []const u8, p: u16, local: ?sys.Addr, my_addr: bool) Error!?Value {
    if (comptime !dnsjob.supported) return null;
    var found: std.ArrayList(sys.Addr) = .empty;
    try sys.resolve(it.alloc(), host, &found);
    if (found.items.len > 0 or !needsDns(host)) return null;
    const src = try prepare(it, host, p, "host");
    var root = it;
    while (root.parent) |pa| root = pa;
    // An answer in the cache needs no thread: the caller connects.
    var hit: std.ArrayList(sys.Addr) = .empty;
    if (cached(root, host, &src, &hit) != null) return null;
    const job = dnsjob.start(lookupOwner(it), host, src, root.hosts.dns_timeout_ms, p, local, my_addr) catch
        return sysError(it, .{ .name = "EMFILE", .text = "too many open files" }, "couldn't open socket: ");
    const started = job orelse return null;
    const c = chan.adopt(it, "sock", started.fd, true, true) catch |e| {
        sys.close(started.fd);
        started.job.abandon();
        return e;
    };
    c.kind = .socket;
    // A new socket writes crlf, as in Tcl (io-17).
    c.output = .crlf;
    c.connecting = true;
    c.dns_job = started.job;
    c.peer_host = try it.alloc().dupe(u8, host);
    try event.watch(it, c.name);
    if (@import("meter.zig").of(it)) |m| m.addConnection(host);
    return .{ .str = c.name };
}

/// The end of the lookup of `socket -async` (see `dnsjob.zig`): the
/// policy check of the addresses, then the connect in the background. A
/// failure is the error of the channel (`fconfigure -error`), and the
/// channel becomes writable.
pub fn finishLookup(it: *Interp, c: *chan.Channel) void {
    const j: *dnsjob.Job = @ptrCast(@alignCast(c.dns_job.?));
    c.dns_job = null;
    defer j.release();
    finishWith(it, c, j) catch {
        c.fail = .{ .name = "ENOMEM", .text = "not enough memory" };
        c.connecting = false;
    };
}

fn finishWith(it: *Interp, c: *chan.Channel, j: *const dnsjob.Job) Error!void {
    const fail = struct {
        fn set(ch: *chan.Channel, name: []const u8, text: []const u8) void {
            ch.fail = .{ .name = name, .text = text };
            ch.connecting = false;
        }
    }.set;
    switch (j.source) {
        .client => |*cl| {
            var root = it;
            while (root.parent) |pa| root = pa;
            keep(root, j.host.slice(), &cl.plan, .{ .result = j.result, .name = j.name, .ttl = j.ttl }, j.found());
        },
        .system => {},
    }
    if (j.result == .timeout) return fail(c, "ETIMEDOUT", "connection timed out");
    if (j.count == 0) return fail(c, "EHOSTUNREACH", "host is unreachable");
    const name = if (j.name.len > 0) j.name.slice() else j.host.slice();
    const targets = try policyAddrs(it, j.found(), j.port, name, true);
    if (targets.len == 0) return fail(c, "EACCES", "permission denied");
    var failure: ?sys.Fail = null;
    for (targets, 0..) |t_in, k| {
        var t = t_in;
        t.port = j.port;
        var local = j.local;
        if (local) |*l| {
            if (j.my_addr and l.v6 != t.v6) continue;
            l.v6 = t.v6;
        }
        switch (sys.connectTo(t, local, false)) {
            .fd => |fd| {
                // The pipe of the lookup closes, and the connect goes on
                // in the background with the same channel.
                sys.close(c.fd);
                c.fd = fd;
                try keepLater(it, c, targets[k + 1 ..], j.port, j.local, j.my_addr);
                return;
            },
            .err => |f| failure = failure orelse f,
        }
    }
    const f = failure orelse sys.Fail{ .name = "EADDRNOTAVAIL", .text = "can't assign requested address" };
    fail(c, f.name, f.text);
}

/// Keeps the addresses after the one of a background connect, with the
/// port, for `retry`.
fn keepLater(it: *Interp, c: *chan.Channel, rest: []const sys.Addr, port: u16, local: ?sys.Addr, my_addr: bool) Error!void {
    const list = try it.alloc().dupe(sys.Addr, rest);
    for (list) |*t| t.port = port;
    c.later = list;
    c.later_local = local;
    c.later_my = my_addr;
}

/// Starts the connect of a channel to the next address of its host,
/// after a failed one. Gives false when no address is left or each
/// connect failed at once; the channel keeps its error then.
pub fn retry(c: *chan.Channel) bool {
    while (c.later.len > 0) {
        const t = c.later[0];
        c.later = c.later[1..];
        var local = c.later_local;
        if (local) |*l| {
            if (c.later_my and l.v6 != t.v6) continue;
            l.v6 = t.v6;
        }
        switch (sys.connectTo(t, local, false)) {
            .fd => |fd| {
                sys.close(c.fd);
                c.fd = fd;
                c.fail = null;
                c.connecting = true;
                return true;
            },
            .err => {},
        }
    }
    return false;
}

/// Checks that the network policy allows a connection to `host` and
/// `port`, for a download that a host hook makes.
pub fn checkHost(it: *Interp, host: []const u8, port: u16) Error!void {
    _ = try allowed(it, host, port, "host");
}

/// The next connection of a server socket for one event of the loop, or
/// null. One connection is one event, as in Tcl: the next one waits for
/// the next pass, so a `vwait` in or after the script can take it
/// (ztcl#2635), and a port where one always waits does not stop the
/// timers and the other channels (ztcl#2645). A refused connection runs
/// no script, so up to 64 of them go in one event.
pub fn nextConn(it: *Interp, server: *chan.Channel) Error!?sys.Accepted {
    for (0..64) |_| {
        const conn = try @import("tape.zig").accept(it, server.fd) orelse return null;
        if (server.accept.len > 0 and acceptable(it, server, conn)) return conn;
        sys.close(conn.fd);
    }
    return null;
}

/// Adds a connection that a server accepted. Gives null and closes it
/// when the policy does not allow the peer.
pub fn acceptable(it: *Interp, server: *chan.Channel, conn: sys.Accepted) bool {
    const local = sys.sockName(server.fd) orelse return false;
    return permitsIn(it.hosts.net, conn.peer, local.port, null);
}

/// `ztcl::socket::entropy N`: N random bytes of the system. The package
/// `ztcl::websocket` uses it for the handshake key and the frame masks,
/// which RFC 6455 requires to be unpredictable. It needs the `socket`
/// capability, not `random`, so that a client with no `random` does not
/// get a key from a generator with a fixed seed.
pub fn cmdEntropy(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2) return it.wrongArgs("ztcl::socket::entropy count");
    const n = try it.int(argv[1]);
    if (n < 0 or n > 4096) return it.failCode("ZTCL SOCKET ENTROPY", "bad count \"{d}\": must be from 0 to 4096", .{n});
    const buf = try it.alloc().alloc(u8, @intCast(n));
    @import("isoproto.zig").entropy(buf);
    return @import("more.zig").bytesValue(it, buf);
}

pub fn cmdSocket(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    var server: ?[]const u8 = null;
    var my_addr: ?[]const u8 = null;
    var my_port: ?Value = null;
    var is_async = false;
    var reuse = true;
    var reuse_port: ?bool = null;
    var reuse_addr: ?bool = null;
    var backlog: ?i64 = null;
    var i: usize = 1;
    while (i < argv.len) : (i += 1) {
        const o = try it.str(argv[i]);
        if (o.len == 0 or o[0] != '-') break;
        if (eql(o, "-async")) {
            if (server != null) return it.fail("cannot set -async option for server sockets", .{});
            is_async = true;
        } else if (eql(o, "-myaddr")) {
            i += 1;
            if (i >= argv.len) return it.fail("no argument given for -myaddr option", .{});
            my_addr = try it.str(argv[i]);
        } else if (eql(o, "-myport")) {
            i += 1;
            if (i >= argv.len) return it.fail("no argument given for -myport option", .{});
            my_port = argv[i];
            if (argv[i].asInt() == null) return it.fail("expected integer but got {s}", .{try it.gotText(argv[i])});
        } else if (eql(o, "-server")) {
            if (is_async) return it.fail("cannot set -async option for server sockets", .{});
            i += 1;
            if (i >= argv.len) return it.fail("no argument given for -server option", .{});
            server = try it.str(argv[i]);
        } else if (it.tcl9() and (eql(o, "-reuseaddr") or eql(o, "-reuseport") or eql(o, "-backlog"))) {
            // Options of Tcl 9.1 (tclIOCmd.c, Tcl_SocketObjCmd).
            i += 1;
            if (i >= argv.len) return it.fail("no argument given for {s} option", .{o});
            if (eql(o, "-backlog")) {
                const n = try @import("expr.zig").intArg(it, argv[i]);
                backlog = if (n == .int) n.int else std.math.maxInt(i32);
            } else {
                const b = try @import("expr.zig").truthy(it, argv[i]);
                if (eql(o, "-reuseaddr")) reuse_addr = b else reuse_port = b;
            }
        } else if (it.tcl9()) {
            return it.failCode("TCL LOOKUP INDEX option", "bad option \"{s}\": must be -async, -backlog, -myaddr, -myport, -reuseaddr, -reuseport, or -server", .{o});
        } else return it.failCode("TCL LOOKUP INDEX option", "bad option \"{s}\": must be -async, -myaddr, -myport, or -server", .{o});
    }
    const rest = argv[i..];
    const a = it.alloc();
    if (server == null and (reuse_addr != null or reuse_port != null or backlog != null))
        return it.fail("options -backlog, -reuseaddr, and -reuseport are only valid for servers", .{});
    if (reuse_addr) |b| reuse = b;
    sys.listen_reuseport = reuse_port orelse false;
    sys.listen_backlog = if (backlog) |n| @intCast(std.math.clamp(n, 0, 65535)) else 128;
    if (server) |command| {
        if (my_port != null) return it.fail("option -myport is not valid for servers", .{});
        if (rest.len != 1) return (if (it.tcl9()) it.wrongArgs(usage9) else it.wrongArgs(usage));
        const p = try portOf(it, rest[0]);
        // The addresses to listen on: each address of -myaddr, as Tcl
        // binds each address of the name. With no address, a loopback
        // policy listens on both loopback addresses, and each other
        // policy listens on all addresses and checks each peer.
        var binds: std.ArrayList(sys.Addr) = .empty;
        if (my_addr) |m| {
            var found: std.ArrayList(sys.Addr) = .empty;
            try sys.resolve(a, m, &found);
            if (found.items.len == 0) return it.fail("couldn't open socket: host is unreachable (Name or service not known)", .{});
            for (found.items) |addr| {
                const wild = std.mem.allEqual(u8, &addr.bytes, 0);
                if (permitsIn(it.hosts.net, addr, p, m) or (wild and it.hosts.net != .loopback)) try binds.append(a, addr);
            }
            if (binds.items.len == 0) return denied(it, "address", m);
        } else if (it.hosts.net == .loopback) {
            try binds.append(a, .{ .bytes = .{ 127, 0, 0, 1 } ++ @as([12]u8, @splat(0)) });
            try binds.append(a, .{ .v6 = true, .bytes = @as([15]u8, @splat(0)) ++ [_]u8{1} });
        } else {
            try binds.append(a, .{});
            try binds.append(a, .{ .v6 = true });
        }
        try chanlimit.room(it, binds.items.len, "couldn't open socket", .{});
        var first: ?*chan.Channel = null;
        var failure: ?sys.Fail = null;
        var bound_port = p;
        for (binds.items) |addr_in| {
            var addr = addr_in;
            addr.port = bound_port;
            switch (sys.listenAt(addr, reuse)) {
                .fd => |fd| {
                    sys.setBlocking(fd, false);
                    const c = if (first == null) try chan.adopt(it, "sock", fd, false, false) else try chan.adoptHidden(it, fd);
                    c.kind = .server;
                    c.maker = it;
                    c.accept = if (first) |f| f.accept else try a.dupe(u8, command);
                    try event.watch(it, c.name);
                    if (first) |f| {
                        // One more address of the same server.
                        c.sibling = f.sibling;
                        f.sibling = c;
                    } else {
                        first = c;
                        if (sys.sockName(fd)) |b| bound_port = b.port;
                    }
                },
                .err => |f| {
                    if (failure == null) failure = f;
                },
            }
        }
        const c = first orelse return sysError(it, failure.?, "couldn't open socket: ");
        return .{ .str = c.name };
    }
    if (rest.len != 2) return (if (it.tcl9()) it.wrongArgs(usage9) else it.wrongArgs(usage));
    const host = try it.str(rest[0]);
    const p = try portOf(it, rest[1]);
    var mine: ?sys.Addr = null;
    if (my_port) |v| mine = .{ .port = try portOf(it, v) };
    if (my_addr) |m| {
        var found: std.ArrayList(sys.Addr) = .empty;
        try sys.resolve(a, m, &found);
        if (found.items.len == 0) return it.fail("couldn't open socket: host is unreachable (Name or service not known)", .{});
        // The local address has the same rule as a server address.
        var ok: ?sys.Addr = null;
        for (found.items) |addr| {
            if (permits(it.hosts.net, addr, p, m) or it.hosts.net == .any) ok = ok orelse addr;
        }
        var local = ok orelse return denied(it, "address", m);
        local.port = if (mine) |x| x.port else 0;
        mine = local;
    }
    if (!is_async and chanwait.timed(it)) return connectTimed(it, argv, host);
    // A lookup of -async has a pipe with two ends.
    try chanlimit.room(it, if (is_async) 2 else 1, "couldn't open socket", .{});
    if (is_async) if (try startAsync(it, host, p, mine, my_addr != null)) |v| return v;
    const targets = try allowed(it, host, p, "host");
    var failure: ?sys.Fail = null;
    // Under a limit of the wait, the connect runs in the background and
    // this call waits, with one time for all addresses.
    var left = if (is_async) 0 else event.waitLimit(it);
    const short = left > 0;
    for (targets, 0..) |t_in, k| {
        var t = t_in;
        t.port = p;
        var local = mine;
        if (local) |*l| {
            if (my_addr != null and l.v6 != t.v6) continue;
            l.v6 = t.v6;
        }
        const fd = switch (sys.connectTo(t, local, !is_async and !short)) {
            .fd => |x| x,
            .err => |f| {
                failure = failure orelse f;
                continue;
            },
        };
        if (short) {
            event.waitLeft(it, fd, true, &left) catch |e| {
                sys.close(fd);
                return e;
            };
            if (sys.connectError(fd)) |f| {
                sys.close(fd);
                failure = failure orelse f;
                continue;
            }
            sys.setBlocking(fd, true);
        }
        // The second check: the address of the connection itself.
        if (!is_async) {
            const peer = sys.peerName(fd);
            if (peer == null or !permits(it.hosts.net, peer.?, p, host)) {
                sys.close(fd);
                return denied(it, "host", host);
            }
        }
        const c = try chan.adopt(it, "sock", fd, true, true);
        c.kind = .socket;
        // A new socket writes crlf, as in Tcl (io-17).
        c.output = .crlf;
        c.connecting = is_async;
        if (is_async) {
            try keepLater(it, c, targets[k + 1 ..], p, mine, my_addr != null);
            // The event loop ends the connect with no handler of the
            // script, so a failed address goes on to the next one
            // (socket.test 14.0.1).
            try event.watch(it, c.name);
        }
        c.peer_host = try a.dupe(u8, host);
        if (@import("meter.zig").of(it)) |m| m.addConnection(host);
        return .{ .str = c.name };
    }
    return sysError(it, failure orelse .{ .name = "EADDRNOTAVAIL", .text = "can't assign requested address" }, "couldn't open socket: ");
}

/// `socket` with no `-async`, in an interpreter with a time limit: a connect
/// in the background, and a wait that ends with the limit.
fn connectTimed(it: *Interp, argv: []const Value, host: []const u8) Error!Value {
    const words = try it.alloc().alloc(Value, argv.len + 1);
    words[0] = argv[0];
    words[1] = .{ .str = "-async" };
    @memcpy(words[2..], argv[1..]);
    const c = chan.lookup(it, try it.str(try cmdSocket(it, words, null))).?;
    errdefer if (it.chans.table.get(c.name) == c) chan.closeChan(it, c) catch {};
    try chanwait.waitConnect(it, c);
    // The command of the limit can take the limit away.
    try chanwait.settle(it, c);
    if (c.fail) |f| return sysError(it, f, "couldn't open socket: ");
    // The second check, as below for a connect that blocks.
    if (!checkPeer(it, c)) return denied(it, "host", host);
    return .{ .str = c.name };
}

/// The check of a background connect at its end. Gives false when the
/// policy does not allow the address of the connection.
pub fn checkPeer(it: *Interp, c: *chan.Channel) bool {
    const peer = sys.peerName(c.fd) orelse return true;
    return permits(it.hosts.net, peer, peer.port, if (c.peer_host.len > 0) c.peer_host else null);
}
