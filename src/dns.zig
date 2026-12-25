//! The DNS client of `socket` (ztcl#1279): the A and AAAA records of a
//! name, from the name servers of the system, over UDP. Linux uses it.
//! Windows (`sys_windows.systemLookup`), macOS, iOS, and Android
//! (`sys_darwin_dns.zig`) use the resolver of the system, and this
//! client only for the servers of the embedder (`Interp.hosts.dns_servers`).
//!
//! The form of a message is RFC 1035 (section 4) and the AAAA record is
//! RFC 3596. A query has one question, with recursion desired. An answer counts
//! only when it comes from the server of the query (a connected UDP
//! socket), has the id of the query, and has the same question. A
//! CNAME chain inside the answer is followed for at most 8 steps. A
//! compression pointer must point back, so a loop is an error. The
//! client keeps at most 32 addresses.
//!
//! The servers come from the `nameserver` lines of `/etc/resolv.conf`
//! on Linux and macOS (the first 3), and from the adapters that are up
//! on Windows (`GetAdaptersAddresses`). An embedder can give its own
//! list (`Interp.hosts.dns_servers`), as the tests do.
//!
//! The caller checks the network policy before a query and after it
//! (`sock.zig`): a query sends the name off the machine.
//!
//! An answer with the TC bit gets the query again over TCP (RFC 7766).
//! SERVFAIL, REFUSED, and the other result codes go to the next server
//! at once. A name with a byte other than an ASCII letter, a digit, a
//! hyphen, an underscore, or a dot is never sent (`validName`).
//!
//! resolv.conf also gives the options of glibc that change a lookup
//! (resolv.conf(5)): the search list (`search`, or `domain` for one
//! name; the last of the two counts), at most 6 names in 256 bytes;
//! `ndots` (default 1, at most 15); `timeout` in seconds (at most 30);
//! `attempts` (default 2, at most 5); `rotate`; and `edns0`, an OPT
//! record in each UDP query, dropped for a server that answers FORMERR
//! to it. `search` follows
//! `res_search` of glibc: a name with a dot at its end is only itself;
//! a name with at least `ndots` dots is first itself, then the name
//! with each search name; a name with fewer dots gets the search names
//! first and is itself last. The next candidate follows a missing name,
//! a name with no address, or failed servers; a time out ends the
//! search. All candidates share the time of the lookup. Not read: the
//! variables LOCALDOMAIN and RES_OPTIONS, and the domain of the host
//! name when resolv.conf has no search list.
//!
//! A name below `local` goes to mDNS (RFC 6762) and not to the servers:
//! `mdnsQuery` sends a one-shot query to the group 224.0.0.251:5353 and
//! takes each answer of the link to the port of the query.
//!
//! `socket -async` runs a lookup on a helper thread (`dnsjob.zig`).
//! `Cache` keeps the answers of a root interpreter for their TTL.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");

/// True where the lookups of `socket` go to `getaddrinfo` of libc, in
/// `sys_darwin_dns.zig`: macOS, iOS, and Android with libc. It lives here
/// so that a check of it on another system leaves that file (and its
/// tests) out of the build.
pub const libc_resolver = builtin.os.tag.isDarwin() or (builtin.abi.isAndroid() and builtin.link_libc);
const sys = @import("sys.zig");

pub const type_a: u16 = 1;
pub const type_cname: u16 = 5;
pub const type_aaaa: u16 = 28;
const class_in: u16 = 1;

/// The most addresses of one lookup.
pub const max_addrs = 32;
/// The most steps of a CNAME chain.
const max_cnames = 8;
/// The most bytes of a UDP answer (RFC 1035, 4.2.1, with room for more).
const max_udp = 1232;
/// The most servers of the system list.
pub const max_servers = 3;
/// The most names of the search list, and their most bytes in all.
pub const max_search = 6;
const max_search_bytes = 256;
/// The wait for one answer, when resolv.conf has no `timeout`.
const default_wait_ms = 2000;

pub const Error = error{ OutOfMemory, BadName };

/// A name of at most 255 bytes, read from a message.
pub const NameBuf = struct {
    buf: [256]u8 = undefined,
    len: usize = 0,

    pub fn slice(n: *const NameBuf) []const u8 {
        return n.buf[0..n.len];
    }

    fn append(n: *NameBuf, c: u8) error{Full}!void {
        if (n.len >= 255) return error.Full;
        n.buf[n.len] = c;
        n.len += 1;
    }
};

/// The name servers of a lookup.
pub const Servers = struct {
    items: [max_servers]sys.Addr = undefined,
    len: usize = 0,

    pub fn slice(s: *const Servers) []const sys.Addr {
        return s.items[0..s.len];
    }

    fn append(s: *Servers, addr: sys.Addr) error{Full}!void {
        if (s.len >= max_servers) return error.Full;
        s.items[s.len] = addr;
        s.len += 1;
    }
};

/// The options of a lookup: the servers and the options of resolv.conf.
pub const Config = struct {
    servers: Servers = .{},
    /// The search names, one after another in `search_buf`.
    search_buf: [max_search_bytes]u8 = undefined,
    search_len: [max_search]u8 = undefined,
    search_count: usize = 0,
    ndots: u8 = 1,
    /// The wait for one answer of one server.
    wait_ms: u32 = default_wait_ms,
    attempts: u8 = 2,
    rotate: bool = false,
    /// `options edns0`: each query over UDP has an OPT record
    /// (RFC 6891) with a size of `max_udp` bytes.
    edns: bool = false,
    /// The address of the queries of a name below `local` (mDNS): the
    /// group of RFC 6762, or a test server of the embedder.
    mdns: sys.Addr = mdns_group,
    /// `type_a` or `type_aaaa`: the lookup asks for these records alone
    /// (`ztcl::dns resolve -type`). Null asks for both.
    only: ?u16 = null,

    /// Search name `i`.
    pub fn searchName(c: *const Config, i: usize) []const u8 {
        var at: usize = 0;
        for (c.search_len[0..i]) |n| at += n;
        return c.search_buf[at..][0..c.search_len[i]];
    }

    /// Replaces the search list with the words of `words`. A name with
    /// a dot at its end loses it; a name that a query cannot carry, and
    /// the names past the limits, are left out.
    fn setSearch(c: *Config, words: *std.mem.TokenIterator(u8, .any)) void {
        c.search_count = 0;
        var used: usize = 0;
        while (words.next()) |w_in| {
            if (c.search_count >= max_search) break;
            const w = std.mem.trimEnd(u8, w_in, ".");
            if (!validName(w) or used + w.len > max_search_bytes) continue;
            @memcpy(c.search_buf[used..][0..w.len], w);
            c.search_len[c.search_count] = @intCast(w.len);
            c.search_count += 1;
            used += w.len;
        }
    }
};

/// True for a name that a query can carry: 1 to 253 bytes, labels of 1
/// to 63 bytes with a dot between them (and perhaps one at the end), and
/// in each label only ASCII letters, digits, hyphens, and underscores. A
/// NUL, a space, or a byte above 127 is never sent.
pub fn validName(name: []const u8) bool {
    if (name.len == 0 or name.len > 253) return false;
    const trimmed = if (name[name.len - 1] == '.') name[0 .. name.len - 1] else name;
    if (trimmed.len == 0) return false;
    var labels = std.mem.splitScalar(u8, trimmed, '.');
    while (labels.next()) |l| {
        if (l.len == 0 or l.len > 63) return false;
        for (l) |c| if (!std.ascii.isAlphanumeric(c) and c != '-' and c != '_') return false;
    }
    return true;
}

/// Writes the query of `name` and `qtype` with the id `id` into `buf`.
pub fn buildQuery(buf: []u8, id: u16, name: []const u8, qtype: u16) Error![]u8 {
    if (!validName(name)) return error.BadName;
    var w: usize = 12;
    if (buf.len < 12 + name.len + 2 + 4) return error.BadName;
    std.mem.writeInt(u16, buf[0..2], id, .big);
    std.mem.writeInt(u16, buf[2..4], 0x0100, .big); // RD
    std.mem.writeInt(u16, buf[4..6], 1, .big); // QDCOUNT
    @memset(buf[6..12], 0);
    const trimmed = if (name[name.len - 1] == '.') name[0 .. name.len - 1] else name;
    var labels = std.mem.splitScalar(u8, trimmed, '.');
    while (labels.next()) |l| {
        if (l.len == 0 or l.len > 63) return error.BadName;
        buf[w] = @intCast(l.len);
        @memcpy(buf[w + 1 ..][0..l.len], l);
        w += 1 + l.len;
    }
    buf[w] = 0;
    w += 1;
    std.mem.writeInt(u16, buf[w..][0..2], qtype, .big);
    std.mem.writeInt(u16, buf[w + 2 ..][0..2], class_in, .big);
    return buf[0 .. w + 4];
}

/// Adds an OPT record (RFC 6891, 6.1.2) to the query `q` at the start of
/// `buf`: the root name, type 41, the UDP size `max_udp` in the class,
/// no extended code or flags, and no data. ARCOUNT becomes 1.
pub fn addOpt(buf: []u8, q_len: usize) ?[]u8 {
    if (q_len + 11 > buf.len) return null;
    const opt = [11]u8{ 0, 0, 41, max_udp >> 8, max_udp & 0xff, 0, 0, 0, 0, 0, 0 };
    @memcpy(buf[q_len..][0..11], &opt);
    std.mem.writeInt(u16, buf[10..12], 1, .big);
    return buf[0 .. q_len + 11];
}

/// Reads the name at `pos` of `msg` into `out` (lower case, with dots).
/// Gives the position after the name in the message, or null for a bad
/// name: a label past the end, a name over 255 bytes, or a pointer that
/// does not point back.
pub fn readName(msg: []const u8, pos: usize, out: *NameBuf) ?usize {
    out.len = 0;
    var p = pos;
    var after: ?usize = null;
    // Each pointer must go below the lowest place so far, so the walk ends.
    var floor = pos;
    while (true) {
        if (p >= msg.len) return null;
        const n = msg[p];
        if (n == 0) return after orelse p + 1;
        switch (n & 0xc0) {
            0xc0 => {
                if (p + 1 >= msg.len) return null;
                const to = (@as(usize, n & 0x3f) << 8) | msg[p + 1];
                if (to >= floor) return null;
                if (after == null) after = p + 2;
                floor = to;
                p = to;
            },
            0 => {
                if (p + 1 + n > msg.len) return null;
                if (out.len != 0) out.append('.') catch return null;
                for (msg[p + 1 ..][0..n]) |c| out.append(std.ascii.toLower(c)) catch return null;
                p += 1 + n;
            },
            else => return null,
        }
    }
}

pub const Answer = enum {
    /// The answer gave these addresses (perhaps none).
    addrs,
    /// The name does not exist (RCODE 3).
    no_name,
    /// The server failed or refused (another RCODE): the next server at
    /// once.
    server_fail,
    /// The answer has the TC bit: the query again over TCP (RFC 7766).
    truncated,
    /// Another message: a wrong id or question, or a bad form.
    bad,
};

fn sameName(a: []const u8, b: []const u8) bool {
    const x = if (a.len > 0 and a[a.len - 1] == '.') a[0 .. a.len - 1] else a;
    const y = if (b.len > 0 and b[b.len - 1] == '.') b[0 .. b.len - 1] else b;
    return std.ascii.eqlIgnoreCase(x, y);
}

/// Reads the answer `msg` of the query with `id`, `name`, and `qtype`,
/// and adds each address of the name (after its CNAME chain) to `out`.
pub fn parseAnswer(a: std.mem.Allocator, msg: []const u8, id: u16, name: []const u8, qtype: u16, out: *std.ArrayList(sys.Addr)) std.mem.Allocator.Error!Answer {
    var ttl: u32 = 0;
    return parseAnswerTtl(a, msg, id, name, qtype, out, &ttl);
}

/// `parseAnswer`, and the least TTL of the records that it uses (the
/// CNAME chain and the addresses) in `ttl`, which it only lowers.
pub fn parseAnswerTtl(a: std.mem.Allocator, msg: []const u8, id: u16, name: []const u8, qtype: u16, out: *std.ArrayList(sys.Addr), ttl: *u32) std.mem.Allocator.Error!Answer {
    if (msg.len < 12) return .bad;
    if (std.mem.readInt(u16, msg[0..2], .big) != id) return .bad;
    const flags = std.mem.readInt(u16, msg[2..4], .big);
    if (flags & 0x8000 == 0) return .bad; // not a reply
    // The question comes before the result: an answer of another
    // question is a bad answer, whatever its result code.
    if (std.mem.readInt(u16, msg[4..6], .big) != 1) return .bad;
    const ancount = std.mem.readInt(u16, msg[6..8], .big);
    var owner: NameBuf = .{};
    var p = readName(msg, 12, &owner) orelse return .bad;
    if (p + 4 > msg.len) return .bad;
    if (!sameName(owner.slice(), name)) return .bad;
    if (std.mem.readInt(u16, msg[p..][0..2], .big) != qtype) return .bad;
    // mDNS sets the top bit of a class: the unicast-response bit of a
    // question and the cache-flush bit of a record (RFC 6762 sections
    // 5.4 and 10.2). Unicast DNS has no class with that bit.
    if (std.mem.readInt(u16, msg[p + 2 ..][0..2], .big) & 0x7fff != class_in) return .bad;
    p += 4;
    const rcode = flags & 0xf;
    if (rcode == 3) return .no_name;
    if (rcode != 0) return .server_fail;
    if (flags & 0x0200 != 0) return .truncated;

    // The records of the answer section: the owner, the type, and the
    // data (an address, or the target of a CNAME).
    const Rec = struct { owner: []u8, kind: u16, ttl: u32, data: []const u8, target: []u8 };
    var recs: std.ArrayList(Rec) = .empty;
    defer {
        for (recs.items) |r| {
            a.free(r.owner);
            a.free(r.target);
        }
        recs.deinit(a);
    }
    var i: usize = 0;
    while (i < ancount) : (i += 1) {
        p = readName(msg, p, &owner) orelse return .bad;
        if (p + 10 > msg.len) return .bad;
        const kind = std.mem.readInt(u16, msg[p..][0..2], .big);
        const class = std.mem.readInt(u16, msg[p + 2 ..][0..2], .big) & 0x7fff;
        const rec_ttl = std.mem.readInt(u32, msg[p + 4 ..][0..4], .big);
        const len = std.mem.readInt(u16, msg[p + 8 ..][0..2], .big);
        p += 10;
        if (p + len > msg.len) return .bad;
        const data = msg[p .. p + len];
        var target: []u8 = &.{};
        if (class == class_in and kind == type_cname) {
            var t: NameBuf = .{};
            _ = readName(msg, p, &t) orelse return .bad;
            target = try a.dupe(u8, t.slice());
        }
        p += len;
        if (class != class_in) continue;
        const own = a.dupe(u8, owner.slice()) catch |e| {
            a.free(target);
            return e;
        };
        recs.append(a, .{ .owner = own, .kind = kind, .ttl = rec_ttl, .data = data, .target = target }) catch |e| {
            a.free(own);
            a.free(target);
            return e;
        };
    }

    var cur: []const u8 = name;
    var steps: usize = 0;
    chase: while (true) {
        for (recs.items) |r| {
            if (r.kind == type_cname and sameName(r.owner, cur)) {
                steps += 1;
                if (steps > max_cnames) return .bad;
                ttl.* = @min(ttl.*, r.ttl);
                cur = r.target;
                continue :chase;
            }
        }
        break;
    }
    for (recs.items) |r| {
        if (!sameName(r.owner, cur) or r.kind != qtype) continue;
        if (out.items.len >= max_addrs) break;
        if (r.data.len == 4 or r.data.len == 16) ttl.* = @min(ttl.*, r.ttl);
        if (r.kind == type_a and r.data.len == 4) {
            var addr: sys.Addr = .{};
            @memcpy(addr.bytes[0..4], r.data);
            try out.append(a, addr);
        } else if (r.kind == type_aaaa and r.data.len == 16) {
            try out.append(a, .{ .v6 = true, .bytes = r.data[0..16].* });
        }
    }
    return .addrs;
}

/// The servers and the options of a resolv.conf text.
pub fn parseResolvConf(text: []const u8, out: *Config) void {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line_in| {
        const line = line_in[0 .. std.mem.indexOfAny(u8, line_in, "#;") orelse line_in.len];
        var words = std.mem.tokenizeAny(u8, line, " \t\r");
        const key = words.next() orelse continue;
        if (std.mem.eql(u8, key, "search")) {
            out.setSearch(&words);
            continue;
        }
        if (std.mem.eql(u8, key, "domain")) {
            // One name: the first word.
            const first = words.next() orelse continue;
            var one = std.mem.tokenizeAny(u8, first, " ");
            out.setSearch(&one);
            continue;
        }
        if (std.mem.eql(u8, key, "options")) {
            while (words.next()) |w| parseOption(w, out);
            continue;
        }
        if (!std.mem.eql(u8, key, "nameserver")) continue;
        const word = words.next() orelse continue;
        // A link-local IPv6 server has a zone (`fe80::1%eth0`): the
        // client has no zone, so it skips that server.
        if (std.mem.indexOfScalar(u8, word, '%') != null) continue;
        var addr = sys.parseAddr(word) orelse continue;
        addr.port = 53;
        out.servers.append(addr) catch {};
    }
}

/// One word of an `options` line. A value past its limit is the limit,
/// as in glibc; a bad value leaves the option as it was.
fn parseOption(w: []const u8, out: *Config) void {
    if (std.mem.eql(u8, w, "rotate")) {
        out.rotate = true;
        return;
    }
    if (std.mem.eql(u8, w, "edns0")) {
        out.edns = true;
        return;
    }
    const colon = std.mem.indexOfScalar(u8, w, ':') orelse return;
    const n = std.fmt.parseInt(u32, w[colon + 1 ..], 10) catch return;
    const name = w[0..colon];
    if (std.mem.eql(u8, name, "ndots")) {
        out.ndots = @intCast(@min(n, 15));
    } else if (std.mem.eql(u8, name, "timeout")) {
        out.wait_ms = @as(u32, @max(@min(n, 30), 1)) * 1000;
    } else if (std.mem.eql(u8, name, "attempts")) {
        out.attempts = @intCast(@max(@min(n, 5), 1));
    }
}

/// The names to query for `name`, in order, by the search list and
/// `ndots` of `c` (see the top of the file). A name that is too long
/// with a search name is left out.
pub fn candidates(c: *const Config, name: []const u8, out: *[max_search + 1]NameBuf) usize {
    var n: usize = 0;
    // A name of the link gets no search name (RFC 6762 section 3).
    if (isLocal(name)) {
        out[0] = .{};
        put(&out[0], std.mem.trimEnd(u8, name, "."));
        return 1;
    }
    if (name.len > 0 and name[name.len - 1] == '.') {
        out[0] = .{};
        put(&out[0], name[0 .. name.len - 1]);
        return 1;
    }
    const dots = std.mem.count(u8, name, ".");
    const first = dots >= c.ndots;
    if (first) {
        out[n] = .{};
        put(&out[n], name);
        n += 1;
    }
    for (0..c.search_count) |i| {
        const s = c.searchName(i);
        if (name.len + 1 + s.len > 253) continue;
        out[n] = .{};
        put(&out[n], name);
        put(&out[n], ".");
        put(&out[n], s);
        n += 1;
    }
    if (!first) {
        out[n] = .{};
        put(&out[n], name);
        n += 1;
    }
    return n;
}

fn put(b: *NameBuf, text: []const u8) void {
    for (text) |ch| b.append(ch) catch return;
}

/// The name servers and the options of the system.
pub fn systemConfig(out: *Config) void {
    if (comptime builtin.os.tag == .windows) return windowsServers(&out.servers);
    if (comptime builtin.os.tag != .linux and !builtin.os.tag.isDarwin()) return;
    const rc = sys.calls.open("/etc/resolv.conf", .{ .CLOEXEC = true }, 0);
    if (sys.os.errno(rc) != .SUCCESS) return;
    const fd: sys.Fd = @intCast(rc);
    defer sys.close(fd);
    var buf: [16 * 1024]u8 = undefined;
    var n: usize = 0;
    while (n < buf.len) {
        switch (sys.read(fd, buf[n..])) {
            .n => |k| if (k > 0) {
                n += k;
                continue;
            },
            else => {},
        }
        break;
    }
    parseResolvConf(buf[0..n], out);
}

// ---- Windows: the DNS servers of the adapters ----

const AdapterDns = extern struct {
    length: u32,
    reserved: u32,
    next: ?*AdapterDns,
    sockaddr: ?*const anyopaque,
    sockaddr_len: i32,
};

/// The first fields of IP_ADAPTER_ADDRESSES_LH, up to OperStatus.
const Adapter = extern struct {
    length: u32,
    if_index: u32,
    next: ?*Adapter,
    name: ?[*:0]const u8,
    unicast: ?*anyopaque,
    anycast: ?*anyopaque,
    multicast: ?*anyopaque,
    dns: ?*AdapterDns,
    dns_suffix: ?[*:0]const u16,
    description: ?[*:0]const u16,
    friendly_name: ?[*:0]const u16,
    physical: [8]u8,
    physical_len: u32,
    flags: u32,
    mtu: u32,
    if_type: u32,
    oper_status: u32,
};

const gaa_skip = 0x1 | 0x2 | 0x4 | 0x20; // unicast, anycast, multicast, friendly name
const if_oper_up = 1;

extern "kernel32" fn LoadLibraryExW(name: [*:0]const u16, file: ?*anyopaque, flags: u32) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GetProcAddress(module: *anyopaque, name: [*:0]const u8) callconv(.winapi) ?*const anyopaque;
const load_system32 = 0x800;
const GetAdaptersAddresses = *const fn (family: u32, flags: u32, reserved: ?*anyopaque, out: ?*Adapter, size: *u32) callconv(.winapi) u32;

fn windowsServers(out: *Servers) void {
    if (comptime builtin.os.tag != .windows) return;
    // IPHLPAPI.DLL loads here, from the folder of the system, so it is no
    // DLL of the start of the program (ci/windows-imports.txt).
    const lib = LoadLibraryExW(std.unicode.utf8ToUtf16LeStringLiteral("iphlpapi.dll"), null, load_system32) orelse return;
    const gaa: GetAdaptersAddresses = @ptrCast(@alignCast(GetProcAddress(lib, "GetAdaptersAddresses") orelse return));
    var buf: [32 * 1024]u8 align(8) = undefined;
    var size: u32 = buf.len;
    const first: *Adapter = @ptrCast(&buf);
    if (gaa(0, gaa_skip, null, first, &size) != 0) return;
    var ad: ?*Adapter = first;
    while (ad) |x| : (ad = x.next) {
        if (x.oper_status != if_oper_up) continue;
        var d = x.dns;
        while (d) |s| : (d = s.next) {
            const sa = s.sockaddr orelse continue;
            const family = @as(*const u16, @ptrCast(@alignCast(sa))).*;
            var addr: sys.Addr = .{ .port = 53 };
            if (family == 2 and s.sockaddr_len >= 8) {
                const b: [*]const u8 = @ptrCast(sa);
                @memcpy(addr.bytes[0..4], b[4..8]);
            } else if (family == 23 and s.sockaddr_len >= 24) {
                const b: [*]const u8 = @ptrCast(sa);
                addr.v6 = true;
                @memcpy(&addr.bytes, b[8..24]);
                // The site-local fec0::/10 servers that Windows lists on
                // an adapter with no IPv6 DNS do not answer, and a
                // link-local server needs a zone.
                if (addr.bytes[0] == 0xfe and addr.bytes[1] & 0x80 != 0) continue;
            } else continue;
            for (out.slice()) |have| {
                if (have.v6 == addr.v6 and std.mem.eql(u8, &have.bytes, &addr.bytes)) break;
            } else out.append(addr) catch return;
        }
    }
}

// ---- The query ----

pub const Lookup = union(enum) {
    /// The addresses (perhaps none: the name has no record of A or AAAA).
    found,
    /// The name does not exist.
    no_name,
    /// No server gave an answer in the time.
    timeout,
    /// No server in the list.
    no_server,
};

fn nowMs() i64 {
    return @intCast(@import("meter.zig").monoNs() / std.time.ns_per_ms);
}

/// The platforms of the client: the others give `.no_server`.
const supported = builtin.os.tag == .linux or builtin.os.tag.isDarwin() or builtin.os.tag == .windows;

/// Queries the servers for the A and AAAA records of `name`, and adds the
/// addresses to `out`: first the IPv4 ones. Each server gets 2 tries of
/// at most 2 s, in a total of `timeout_ms`.
pub fn lookup(a: std.mem.Allocator, servers: []const sys.Addr, name: []const u8, timeout_ms: u32, out: *std.ArrayList(sys.Addr)) Error!Lookup {
    var ttl: u32 = 0;
    return lookupAt(a, servers, .{}, 0, name, nowMs() + timeout_ms, out, &ttl);
}

/// The servers of `c` start at this count when `rotate` is on, as the
/// option of glibc: each lookup of the process starts one server later.
var rotation: std.atomic.Value(u32) = .init(0);

/// `lookup` with the wait and the tries of `c`, from server `start`,
/// until the time `end`.
fn lookupAt(a: std.mem.Allocator, servers: []const sys.Addr, c: Config, start: usize, name: []const u8, end: i64, out: *std.ArrayList(sys.Addr), ttl: *u32) Error!Lookup {
    if (comptime !supported) return .no_server;
    if (servers.len == 0) return .no_server;
    // A server that answers FORMERR to the OPT record gets the queries
    // again with none, as glibc does, and so do the next servers.
    var edns = c.edns;
    var tries: usize = 0;
    while (tries < c.attempts) : (tries += 1) {
        for (0..servers.len) |k| {
            const server = servers[(start + k) % servers.len];
            var again = true;
            while (again) {
                again = false;
                const left = end - nowMs();
                if (left <= 0) return .timeout;
                const wait: u32 = @intCast(@min(left, c.wait_ms));
                const was = edns;
                switch (try query(a, server, name, wait, c.only, out, ttl, &edns)) {
                    .found => return .found,
                    .no_name => return .no_name,
                    .timeout => {},
                    .no_server => again = was and !edns,
                }
            }
        }
    }
    return .timeout;
}

/// The answers of the DNS client, for one root interpreter (ztcl#1279):
/// at most `max_cached` entries. The key is the host word and the
/// candidates of its plan, so a policy that allows other candidates has
/// other entries. An entry holds the addresses and the name of the
/// answer until the least TTL of its records (at most 1 hour); a
/// missing name or a name with no address holds 10 s. A full cache
/// drops the entry that ends first. The caller checks the policy on
/// each use, as for a fresh answer. A time out and failed servers are
/// not kept.
pub const Cache = struct {
    entries: std.ArrayList(Entry) = .empty,

    pub const max_cached = 64;
    const max_ttl_s = 3600;
    const negative_ttl_s = 10;

    pub const Key = [2]u64;

    pub const Entry = struct {
        key: Key,
        /// The monotonic time in ms at which it ends.
        ends: i64,
        result: Lookup,
        name: NameBuf,
        addrs: [max_addrs]sys.Addr,
        count: usize,

        pub fn found(e: *const Entry) []const sys.Addr {
            return e.addrs[0..e.count];
        }
    };

    pub fn deinit(c: *Cache, a: std.mem.Allocator) void {
        c.entries.deinit(a);
    }

    /// The key of `host` with plan `p`: two hashes of 64 bits of the
    /// names, each with a NUL after it.
    pub fn key(host: []const u8, p: *const Plan) Key {
        var h0 = std.hash.Wyhash.init(0x1279);
        var h1 = std.hash.Wyhash.init(0x6274_7331);
        const nul = [1]u8{0};
        h0.update(host);
        h0.update(&nul);
        h1.update(host);
        h1.update(&nul);
        for (p.names[0..p.n]) |*nm| {
            h0.update(nm.slice());
            h0.update(&nul);
            h1.update(nm.slice());
            h1.update(&nul);
        }
        return .{ h0.final(), h1.final() };
    }

    /// The live entry of `k`, or null. An entry past its end goes away.
    pub fn get(c: *Cache, k: Key) ?*const Entry {
        const now = nowMs();
        var i: usize = 0;
        while (i < c.entries.items.len) {
            const e = &c.entries.items[i];
            if (e.ends <= now) {
                _ = c.entries.swapRemove(i);
                continue;
            }
            if (e.key[0] == k[0] and e.key[1] == k[1]) return e;
            i += 1;
        }
        return null;
    }

    /// Keeps the result of a lookup of key `k`.
    pub fn put(c: *Cache, a: std.mem.Allocator, k: Key, r: Searched, found: []const sys.Addr) std.mem.Allocator.Error!void {
        const ttl_s: u32 = switch (r.result) {
            .found => if (found.len > 0) @min(r.ttl, max_ttl_s) else negative_ttl_s,
            .no_name => negative_ttl_s,
            .timeout, .no_server => return,
        };
        if (ttl_s == 0) return;
        var e: *Entry = for (c.entries.items) |*x| {
            if (x.key[0] == k[0] and x.key[1] == k[1]) break x;
        } else if (c.entries.items.len < max_cached) try c.entries.addOne(a) else blk: {
            var first = &c.entries.items[0];
            for (c.entries.items) |*x| if (x.ends < first.ends) {
                first = x;
            };
            break :blk first;
        };
        e.key = k;
        e.ends = nowMs() + @as(i64, ttl_s) * 1000;
        e.result = r.result;
        e.name = r.name;
        e.count = @min(found.len, max_addrs);
        @memcpy(e.addrs[0..e.count], found[0..e.count]);
    }
};

/// Says if a lookup may send a name in a query: the network policy.
pub const Filter = struct {
    ctx: *const anyopaque,
    ok: *const fn (ctx: *const anyopaque, name: []const u8) bool,
};

/// The result of `search`.
pub const Searched = struct {
    result: Lookup,
    /// The candidate that gave the addresses.
    name: NameBuf = .{},
    /// True when the filter refused each candidate: no query went out.
    refused: bool = false,
    /// The least TTL of the records of the answer, in seconds.
    ttl: u32 = 0,
};

/// The lookup of `name` with the search list of `c` (see the top of the
/// file): the addresses of the first candidate that has some. `filter`
/// says which candidates may go out in a query.
pub fn search(a: std.mem.Allocator, c: *const Config, name: []const u8, timeout_ms: u32, filter: ?Filter, out: *std.ArrayList(sys.Addr)) Error!Searched {
    const p = plan(c, name, filter);
    if (p.n == 0) return .{ .result = .no_server, .refused = true };
    return run(a, c, &p, timeout_ms, out);
}

/// The candidates of a lookup that the filter lets go out, in order.
pub const Plan = struct {
    names: [max_search + 1]NameBuf = undefined,
    n: usize = 0,
};

/// The candidates of `name` (`candidates`) that a query can carry and
/// that `filter` allows.
pub fn plan(c: *const Config, name: []const u8, filter: ?Filter) Plan {
    var p: Plan = .{};
    const all = candidates(c, name, &p.names);
    for (0..all) |i| {
        const cand = p.names[i];
        if (!validName(cand.slice())) continue;
        if (filter) |f| if (!f.ok(f.ctx, cand.slice())) continue;
        p.names[p.n] = cand;
        p.n += 1;
    }
    return p;
}

/// The queries of a plan: the stops of `search`.
pub fn run(a: std.mem.Allocator, c: *const Config, p: *const Plan, timeout_ms: u32, out: *std.ArrayList(sys.Addr)) Error!Searched {
    const servers = c.servers.slice();
    const start: usize = if (c.rotate and servers.len > 0) rotation.fetchAdd(1, .monotonic) % servers.len else 0;
    const end = nowMs() + timeout_ms;
    var no_data = false;
    var no_name = false;
    for (p.names[0..p.n]) |cand| {
        const before = out.items.len;
        var ttl: u32 = std.math.maxInt(u32);
        const r = if (isLocal(cand.slice())) try mdnsQuery(a, c.mdns, cand.slice(), end, c.only, out, &ttl) else try lookupAt(a, servers, c.*, start, cand.slice(), end, out, &ttl);
        switch (r) {
            .found => {
                if (out.items.len > before) return .{ .result = .found, .name = cand, .ttl = ttl };
                no_data = true;
            },
            .no_name => no_name = true,
            .no_server => {},
            .timeout => return .{ .result = .timeout },
        }
    }
    return .{ .result = if (no_data) .found else if (no_name) .no_name else .no_server };
}

/// The group and the port of mDNS (RFC 6762 section 3).
pub const mdns_group: sys.Addr = .{ .bytes = .{ 224, 0, 0, 251 } ++ @as([12]u8, @splat(0)), .port = 5353 };

/// The wait of an mDNS query for its first answer, and the time from
/// the first answer to the end of the query.
const mdns_wait_ms = 2000;
const mdns_more_ms = 250;

/// True for a name of the link: `local` or a name below it, with or
/// without a dot at the end (RFC 6762 section 3).
pub fn isLocal(name: []const u8) bool {
    const n = std.mem.trimEnd(u8, name, ".");
    if (std.ascii.eqlIgnoreCase(n, "local")) return true;
    return n.len > 6 and std.ascii.eqlIgnoreCase(n[n.len - 6 ..], ".local");
}

/// A one-shot mDNS query of `name` (RFC 6762 section 5.1): an A and an
/// AAAA query from a port other than 5353 to `group`, so that each
/// responder answers to the port of the query with the id and the
/// question (section 6.7), and `parseAnswerTtl` has its checks. The
/// answers come from any address of the link: mDNS has no server to
/// trust, so the policy check of each address after the lookup is the
/// guard. The query goes again after 1 s. With no answer in 2 s the
/// name has no responder: `.no_name`. After the first answer the query
/// waits 250 ms for the answer of the other type.
fn mdnsQuery(a: std.mem.Allocator, group: sys.Addr, name: []const u8, end_in: i64, only: ?u16, out: *std.ArrayList(sys.Addr), ttl: *u32) Error!Lookup {
    if (comptime !supported) return .no_server;
    const fd = switch (sys.udpOpen(.{ .v6 = group.v6 }, false)) {
        .fd => |x| x,
        .err => return .no_server,
    };
    defer sys.close(fd);
    sys.setBlocking(fd, false);
    // The hop limit of RFC 6762 section 11; a set that fails (a test
    // server that is not a group) changes nothing.
    _ = sys.udpSet(fd, group.v6, .mcast_ttl, 255);
    var ids: [2]u16 = undefined;
    @import("isoproto.zig").entropy(std.mem.asBytes(&ids));
    if (ids[1] == ids[0]) ids[1] +%= 1;
    const kinds = [2]u16{ type_a, type_aaaa };
    var qs: [2][300]u8 = undefined;
    var qlen: [2]usize = undefined;
    for (ids, kinds, 0..) |id, k, j| {
        const q = try buildQuery(&qs[j], id, name, k);
        // A multicast query has no recursion desired (section 18.6).
        q[2] &= 0xfe;
        qlen[j] = q.len;
    }
    const start = nowMs();
    const end = @min(end_in, start + mdns_wait_ms);
    var sent: u8 = 0;
    var got: [2]std.ArrayList(sys.Addr) = .{ .empty, .empty };
    defer for (&got) |*g| g.deinit(a);
    // The type that nobody asked for is done from the start.
    const skip = [2]bool{ only == type_aaaa, only == type_a };
    var done = skip;
    var first: ?i64 = null;
    var buf: [9000]u8 = undefined;
    var early: u32 = 0;
    while (!(done[0] and done[1])) {
        const now = nowMs();
        if (sent == 0 or (sent == 1 and first == null and now - start >= 1000)) {
            for (0..2) |j| if (!skip[j]) if (sys.sendDgram(fd, qs[j][0..qlen[j]], group)) |_| return .no_server;
            sent += 1;
        }
        var stop = end;
        if (first) |f| stop = @min(stop, f + mdns_more_ms);
        if (sent == 1 and first == null) stop = @min(stop, start + 1000);
        const left = stop - now;
        if (left <= 0) {
            if (sent == 1 and first == null and now < end) continue;
            break;
        }
        var wants = [_]sys.Want{.{ .fd = fd, .read = true }};
        sys.poll(a, &wants, @intCast(left));
        if (!wants[0].can_read) {
            if (nowMs() < stop) {
                early += 1;
                if (early >= 3) return .no_server;
            }
            continue;
        }
        const n = switch (sys.recvDgram(fd, &buf)) {
            .got => |g| g.n,
            .again => continue,
            .err => return .no_server,
        };
        for (ids, kinds, 0..) |id, k, j| {
            if (done[j]) continue;
            const before = got[j].items.len;
            switch (try parseAnswerTtl(a, buf[0..n], id, name, k, &got[j], ttl)) {
                // A responder answers only with records: a reply with
                // none, or with an error, is not an answer.
                .addrs => if (got[j].items.len > before) {
                    done[j] = true;
                    first = first orelse nowMs();
                },
                else => {},
            }
        }
    }
    if (got[0].items.len == 0 and got[1].items.len == 0) return .no_name;
    for (got) |g| for (g.items) |addr| {
        if (out.items.len >= max_addrs) break;
        try out.append(a, addr);
    };
    return .found;
}

/// One try at one server: an A and an AAAA query on one socket, or the
/// one of `only`.
fn query(a: std.mem.Allocator, server: sys.Addr, name: []const u8, wait_ms: u32, only: ?u16, out: *std.ArrayList(sys.Addr), ttl: *u32, edns: *bool) Error!Lookup {
    const fd = switch (sys.udpConnect(server)) {
        .fd => |x| x,
        .err => return .no_server,
    };
    defer sys.close(fd);
    var ids: [2]u16 = undefined;
    @import("isoproto.zig").entropy(std.mem.asBytes(&ids));
    if (ids[1] == ids[0]) ids[1] +%= 1;
    const kinds = [2]u16{ type_a, type_aaaa };
    var qbuf: [300]u8 = undefined;
    const skip = [2]bool{ only == type_aaaa, only == type_a };
    for (ids, kinds, skip) |id, k, no| {
        if (no) continue;
        const q0 = try buildQuery(&qbuf, id, name, k);
        const q = if (edns.*) addOpt(&qbuf, q0.len) orelse q0 else q0;
        switch (sys.write(fd, q)) {
            .n => {},
            else => return .no_server,
        }
    }
    var got: [2]std.ArrayList(sys.Addr) = .{ .empty, .empty };
    defer for (&got) |*g| g.deinit(a);
    var done = skip;
    var truncated = [2]bool{ false, false };
    var no_name = false;
    const end = nowMs() + wait_ms;
    var buf: [max_udp]u8 = undefined;
    // A poll that ends early with no data is an error (or a
    // signal); a few of them end the try, so an error cannot spin.
    var early: u32 = 0;
    while (!(done[0] and done[1])) {
        const left = end - nowMs();
        if (left <= 0) break;
        var wants = [_]sys.Want{.{ .fd = fd, .read = true }};
        sys.poll(a, &wants, @intCast(left));
        if (!wants[0].can_read) {
            early += 1;
            if (early >= 3) return .no_server;
            continue;
        }
        const n = switch (sys.read(fd, &buf)) {
            .n => |k| k,
            .again => continue,
            // A closed port (ICMP) ends the try at this server.
            .err => break,
        };
        for (ids, kinds, 0..) |id, k, j| {
            if (done[j]) continue;
            switch (try parseAnswerTtl(a, buf[0..n], id, name, k, &got[j], ttl)) {
                .addrs => done[j] = true,
                .no_name => {
                    done[j] = true;
                    no_name = true;
                },
                // SERVFAIL, REFUSED: the next server at once. FORMERR to
                // a query with an OPT record: the same server with none.
                .server_fail => {
                    if (edns.* and buf[3] & 0xf == 1) edns.* = false;
                    return .no_server;
                },
                .truncated => {
                    done[j] = true;
                    truncated[j] = true;
                },
                // Another reply (a wrong id, a bad message): wait more.
                .bad => {},
            }
        }
    }
    if (done[0] == skip[0] and done[1] == skip[1]) return .timeout;
    // A truncated answer: the same question over TCP, in the same time.
    for (ids, kinds, 0..) |id, k, j| {
        if (!truncated[j]) continue;
        got[j].clearRetainingCapacity();
        switch (try queryTcp(a, server, id, name, k, end, &got[j], ttl)) {
            .addrs => {},
            .no_name => no_name = true,
            else => return .no_server,
        }
    }
    if (no_name and got[0].items.len == 0 and got[1].items.len == 0) return .no_name;
    for (got) |g| for (g.items) |addr| {
        if (out.items.len >= max_addrs) break;
        try out.append(a, addr);
    };
    return .found;
}

/// The query of `name` and `qtype` over TCP (RFC 7766): a length of 2
/// bytes before each message. The answer has the checks of UDP, and at
/// most 65,535 bytes. Gives `.bad` for a failed connection or a time out.
fn queryTcp(a: std.mem.Allocator, server: sys.Addr, id: u16, name: []const u8, qtype: u16, end: i64, out: *std.ArrayList(sys.Addr), ttl: *u32) Error!Answer {
    const fd = switch (sys.connectTo(server, null, false)) {
        .fd => |x| x,
        .err => return .bad,
    };
    defer sys.close(fd);
    if (!waitFd(a, fd, false, end)) return .bad;
    if (sys.connectError(fd) != null) return .bad;
    var qbuf: [302]u8 = undefined;
    const q = try buildQuery(qbuf[2..], id, name, qtype);
    std.mem.writeInt(u16, qbuf[0..2], @intCast(q.len), .big);
    var sent: usize = 0;
    while (sent < q.len + 2) {
        if (!waitFd(a, fd, false, end)) return .bad;
        switch (sys.write(fd, qbuf[sent .. q.len + 2])) {
            .n => |k| sent += k,
            .again => {},
            .err => return .bad,
        }
    }
    var len_buf: [2]u8 = undefined;
    if (!try readFull(a, fd, &len_buf, end)) return .bad;
    const len = std.mem.readInt(u16, &len_buf, .big);
    const msg = try a.alloc(u8, len);
    defer a.free(msg);
    if (!try readFull(a, fd, msg, end)) return .bad;
    const r = try parseAnswerTtl(a, msg, id, name, qtype, out, ttl);
    return if (r == .truncated) .bad else r;
}

/// Waits until `fd` can be read (`read`) or written, before `end`.
fn waitFd(a: std.mem.Allocator, fd: sys.Fd, read: bool, end: i64) bool {
    var early: u32 = 0;
    while (true) {
        const left = end - nowMs();
        if (left <= 0) return false;
        var wants = [_]sys.Want{.{ .fd = fd, .read = read, .write = !read }};
        sys.poll(a, &wants, @intCast(left));
        if (wants[0].can_read or wants[0].can_write) return true;
        early += 1;
        if (early >= 3) return false;
    }
}

/// Reads all of `buf` from `fd` before `end`. False at the end of the
/// data, an error, or the time.
fn readFull(a: std.mem.Allocator, fd: sys.Fd, buf: []u8, end: i64) Error!bool {
    var got: usize = 0;
    while (got < buf.len) {
        if (!waitFd(a, fd, true, end)) return false;
        switch (sys.read(fd, buf[got..])) {
            .n => |k| {
                if (k == 0) return false;
                got += k;
            },
            .again => {},
            .err => return false,
        }
    }
    return true;
}

// ---- Tests: a name server on loopback ----

test "dns: a query has the form of RFC 1035" {
    var buf: [300]u8 = undefined;
    const q = try buildQuery(&buf, 0x1234, "a.example.test", type_aaaa);
    try std.testing.expectEqualSlices(u8, &.{ 0x12, 0x34, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0, 1, 'a', 7, 'e', 'x', 'a', 'm', 'p', 'l', 'e', 4, 't', 'e', 's', 't', 0, 0, 28, 0, 1 }, q);
    try std.testing.expectError(error.BadName, buildQuery(&buf, 1, "a..b", type_a));
    try std.testing.expectError(error.BadName, buildQuery(&buf, 1, &(@as([64]u8, @splat('x')) ++ ".test".*), type_a));
    // No NUL, space, or byte above 127 goes into a query.
    for ([_][]const u8{ "a\x00b.test", "a b.test", "caf\xc3\xa9.test", ".", "", "a/b" }) |bad| {
        try std.testing.expect(!validName(bad));
        try std.testing.expectError(error.BadName, buildQuery(&buf, 1, bad, type_a));
    }
    try std.testing.expect(validName("_sip._tcp.example-1.test."));
}

test "dns: the question counts before the result code and the TC bit" {
    var out: std.ArrayList(sys.Addr) = .empty;
    defer out.deinit(std.testing.allocator);
    var buf: [300]u8 = undefined;
    const q = try buildQuery(&buf, 7, "a.test", type_a);
    var msg: [300]u8 = undefined;
    @memcpy(msg[0..q.len], q);
    const m = msg[0..q.len];
    const cases = [_]struct { flags: u16, class: u16, want: Answer }{
        .{ .flags = 0x8183, .class = class_in, .want = .no_name },
        .{ .flags = 0x8183, .class = 3, .want = .bad },
        .{ .flags = 0x8182, .class = class_in, .want = .server_fail },
        .{ .flags = 0x8185, .class = class_in, .want = .server_fail },
        .{ .flags = 0x8380, .class = class_in, .want = .truncated },
        .{ .flags = 0x8380, .class = 4, .want = .bad },
        .{ .flags = 0x8180, .class = class_in, .want = .addrs },
    };
    for (cases) |c| {
        std.mem.writeInt(u16, m[2..4], c.flags, .big);
        std.mem.writeInt(u16, m[m.len - 2 ..][0..2], c.class, .big);
        try std.testing.expectEqual(c.want, try parseAnswer(std.testing.allocator, m, 7, "a.test", type_a, &out));
    }
    // RCODE 3 for another name is not "no name".
    std.mem.writeInt(u16, m[2..4], 0x8183, .big);
    std.mem.writeInt(u16, m[m.len - 2 ..][0..2], class_in, .big);
    try std.testing.expectEqual(Answer.bad, try parseAnswer(std.testing.allocator, m, 7, "b.test", type_a, &out));
}

test "dns: the OPT record of a query" {
    var buf: [300]u8 = undefined;
    const q = try buildQuery(&buf, 9, "a.test", type_a);
    const m = addOpt(&buf, q.len).?;
    try std.testing.expectEqual(q.len + 11, m.len);
    try std.testing.expectEqual(@as(u16, 1), std.mem.readInt(u16, m[10..12], .big));
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 41, 0x04, 0xd0, 0, 0, 0, 0, 0, 0 }, m[q.len..]);
    try std.testing.expect(addOpt(buf[0 .. q.len + 5], q.len) == null);
}

test "dns: resolv.conf gives at most 3 servers" {
    var c: Config = .{};
    parseResolvConf("# a comment\nnameserver 192.0.2.1\nsearch example.test\nnameserver ::1 # a note\nnameserver fe80::1%eth0\nnameserver bad\nnameserver 192.0.2.2\nnameserver 192.0.2.3\n", &c);
    const out = c.servers;
    try std.testing.expectEqual(@as(usize, 3), out.len);
    try std.testing.expectEqual(@as(u8, 1), out.items[0].bytes[3]);
    try std.testing.expect(out.items[1].v6);
    try std.testing.expectEqual(@as(u16, 53), out.items[2].port);
}

test "dns: resolv.conf gives the search list and the options" {
    var c: Config = .{};
    parseResolvConf("domain first.test\nsearch a.test b.test. bad_name! c.test d.test e.test f.test g.test\noptions ndots:3 timeout:99 attempts:0 rotate edns0 ndots:x\n", &c);
    try std.testing.expectEqual(@as(usize, 6), c.search_count);
    try std.testing.expectEqualStrings("a.test", c.searchName(0));
    try std.testing.expectEqualStrings("b.test", c.searchName(1));
    try std.testing.expectEqualStrings("c.test", c.searchName(2));
    try std.testing.expectEqualStrings("f.test", c.searchName(5));
    try std.testing.expectEqual(@as(u8, 3), c.ndots);
    try std.testing.expectEqual(@as(u32, 30_000), c.wait_ms);
    try std.testing.expectEqual(@as(u8, 1), c.attempts);
    try std.testing.expect(c.rotate);
    // The last of domain and search counts.
    parseResolvConf("search a.test b.test\ndomain one.test\n", &c);
    try std.testing.expectEqual(@as(usize, 1), c.search_count);
    try std.testing.expectEqualStrings("one.test", c.searchName(0));
}

test "dns: the candidates of a name follow ndots and the search list" {
    var c: Config = .{};
    parseResolvConf("search corp.test lab.test\n", &c);
    var names: [max_search + 1]NameBuf = undefined;
    const cases = [_]struct { ndots: u8, name: []const u8, want: []const u8 }{
        .{ .ndots = 1, .name = "host", .want = "host.corp.test host.lab.test host" },
        .{ .ndots = 1, .name = "a.example", .want = "a.example a.example.corp.test a.example.lab.test" },
        .{ .ndots = 2, .name = "a.example", .want = "a.example.corp.test a.example.lab.test a.example" },
        .{ .ndots = 0, .name = "host", .want = "host host.corp.test host.lab.test" },
        .{ .ndots = 1, .name = "host.", .want = "host" },
    };
    for (cases) |k| {
        c.ndots = k.ndots;
        const n = candidates(&c, k.name, &names);
        var buf: [200]u8 = undefined;
        var w: usize = 0;
        for (names[0..n], 0..) |*x, i| {
            if (i > 0) {
                buf[w] = ' ';
                w += 1;
            }
            @memcpy(buf[w..][0..x.len], x.slice());
            w += x.len;
        }
        try std.testing.expectEqualStrings(k.want, buf[0..w]);
    }
    // A name that is too long with a search name has only itself.
    const long = @as([63]u8, @splat('x')) ++ "." ++ @as([63]u8, @splat('y')) ++ "." ++ @as([63]u8, @splat('z')) ++ "." ++ @as([60]u8, @splat('w'));
    c.ndots = 1;
    try std.testing.expectEqual(@as(usize, 1), candidates(&c, long, &names));
}

test "dns: the servers of Windows come from IPHLPAPI.DLL at first use" {
    if (comptime builtin.os.tag != .windows) return error.SkipZigTest;
    var c: Config = .{};
    systemConfig(&c);
    for (c.servers.slice()) |a| try std.testing.expectEqual(@as(u16, 53), a.port);
}
