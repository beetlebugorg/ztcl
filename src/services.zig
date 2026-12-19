//! `ztcl::device services`: browse and resolve the services of the local
//! network with DNS-SD (Bonjour), within `Interp.hosts.device` (#2183).
//!
//!   ztcl::device services browse TYPE ?-domain DOMAIN? -command SCRIPT
//!   ztcl::device services resolve NAME TYPE ?-domain DOMAIN? -command SCRIPT
//!
//! TYPE is a service type such as `_http._tcp`: an underscore, a name of
//! 1 to 15 letters, digits, and hyphens, then `._tcp` or `._udp`. DOMAIN
//! is `local.` by default. The embedder lists the types that a script may
//! use in `Interp.hosts.services_allow` (`--services-allow` of the `ztcl`
//! program). The list is empty by default, so with the capability
//! `device` alone a script finds no service. An iOS app must list the
//! same types in `NSBonjourServices` of its Info.plist.
//!
//! Each subcommand gives a handle of `ztcl::device`, which `ztcl::device
//! cancel` stops. The host posts each answer to the `Queue` of the
//! interpreter, from any thread, and the event loop runs the script with
//! one dict appended:
//!
//!   {found NAME type TYPE domain DOMAIN}     a browse saw a service
//!   {lost NAME type TYPE domain DOMAIN}      a service went away
//!   {resolved NAME host HOST port PORT txt DICT}   the end of a resolve
//!   {error MESSAGE}                          the end of a browse or a resolve
//!
//! The queue copies the strings of the host into one block for each
//! answer, from the page allocator, as the host thread cannot use the
//! allocator of the interpreter. It keeps at most `max_queued` answers;
//! past that the oldest goes. `txtDict` reads the TXT record of a
//! resolve: a list of strings with a length byte each, `KEY=VALUE` or a
//! KEY alone (RFC 6763, section 6).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");

/// Wasm and UEFI have no page allocator and no DNS-SD host: the queue gets an
/// allocator that always fails, so no event enters it.
const pa = if (@import("builtin").os.tag == .freestanding or @import("builtin").os.tag == .uefi) none else std.heap.page_allocator;
const none: std.mem.Allocator = .{ .ptr = undefined, .vtable = &.{
    .alloc = noAlloc,
    .resize = std.mem.Allocator.noResize,
    .remap = std.mem.Allocator.noRemap,
    .free = std.mem.Allocator.noFree,
} };
fn noAlloc(_: *anyopaque, _: usize, _: std.mem.Alignment, _: usize) ?[*]u8 {
    return null;
}
const interp = @import("interp/interp.zig");
const value = @import("value.zig");
const thread = @import("thread.zig");
const Interp = interp.Interp;
const Value = value.Value;
const Error = interp.Error;

pub const max_queued = 256;

pub const Kind = enum { found, lost, resolved, failed };

/// One answer of the host. The strings are parts of `block`.
pub const Event = struct {
    handle: u32,
    kind: Kind,
    block: []u8,
    name: []const u8 = "",
    kind_name: []const u8 = "",
    domain: []const u8 = "",
    host: []const u8 = "",
    port: u16 = 0,
    txt: []const u8 = "",

    fn free(e: Event) void {
        pa.free(e.block);
    }
};

/// The answers of the host for the event loop. Safe from any thread.
pub const Queue = struct {
    lock: thread.Lock = .{},
    items: std.ArrayListUnmanaged(Event) = .empty,

    /// A browse saw the service `name`.
    pub fn found(q: *Queue, handle: u32, name: []const u8, kind_name: []const u8, domain: []const u8) void {
        q.add(handle, .found, &.{ name, kind_name, domain, "", "" }, 0);
    }

    /// The service `name` of a browse went away.
    pub fn lost(q: *Queue, handle: u32, name: []const u8, kind_name: []const u8, domain: []const u8) void {
        q.add(handle, .lost, &.{ name, kind_name, domain, "", "" }, 0);
    }

    /// A resolve ended with the host name, the port, and the raw TXT
    /// record of the service.
    pub fn resolved(q: *Queue, handle: u32, name: []const u8, host: []const u8, port: u16, txt: []const u8) void {
        q.add(handle, .resolved, &.{ name, "", "", host, txt }, port);
    }

    /// A browse or a resolve ended with an error.
    pub fn failed(q: *Queue, handle: u32, message: []const u8) void {
        q.add(handle, .failed, &.{ message, "", "", "", "" }, 0);
    }

    fn add(q: *Queue, handle: u32, kind: Kind, parts: *const [5][]const u8, port: u16) void {
        var n: usize = 0;
        for (parts) |p| n += p.len;
        const block = pa.alloc(u8, n) catch return;
        var e: Event = .{ .handle = handle, .kind = kind, .block = block, .port = port };
        var at: usize = 0;
        const fields = [_]*[]const u8{ &e.name, &e.kind_name, &e.domain, &e.host, &e.txt };
        for (parts, fields) |p, f| {
            @memcpy(block[at..][0..p.len], p);
            f.* = block[at..][0..p.len];
            at += p.len;
        }
        q.lock.lock();
        defer q.lock.unlock();
        if (q.items.items.len >= max_queued) q.items.orderedRemove(0).free();
        q.items.append(pa, e) catch e.free();
    }

    /// Takes the oldest answer, which the caller frees with `done`.
    pub fn take(q: *Queue) ?Event {
        q.lock.lock();
        defer q.lock.unlock();
        if (q.items.items.len == 0) return null;
        return q.items.orderedRemove(0);
    }

    pub fn waiting(q: *Queue) bool {
        q.lock.lock();
        defer q.lock.unlock();
        return q.items.items.len > 0;
    }

    pub fn done(_: *Queue, e: Event) void {
        e.free();
    }

    pub fn deinit(q: *Queue) void {
        for (q.items.items) |e| e.free();
        q.items.deinit(pa);
        q.items = .empty;
    }
};

/// True for a service type `_NAME._tcp` or `_NAME._udp`, where NAME has
/// 1 to 15 letters, digits, and hyphens (RFC 6335, section 5.1).
pub fn validType(t: []const u8) bool {
    const proto = if (std.mem.endsWith(u8, t, "._tcp")) "._tcp" else if (std.mem.endsWith(u8, t, "._udp")) "._udp" else return false;
    const head = t[0 .. t.len - proto.len];
    if (head.len < 2 or head.len > 16 or head[0] != '_') return false;
    const name = head[1..];
    if (name[0] == '-' or name[name.len - 1] == '-') return false;
    for (name) |c| if (!(std.ascii.isAlphanumeric(c) or c == '-')) return false;
    return true;
}

/// True for a domain of labels of letters, digits, and hyphens, with a
/// dot after each label, such as `local.`, at most 255 bytes.
pub fn validDomain(d: []const u8) bool {
    if (d.len == 0 or d.len > 255 or d[d.len - 1] != '.') return false;
    var labels = std.mem.splitScalar(u8, d[0 .. d.len - 1], '.');
    while (labels.next()) |l| {
        if (l.len == 0 or l.len > 63) return false;
        for (l) |c| if (!(std.ascii.isAlphanumeric(c) or c == '-')) return false;
    }
    return true;
}

/// True when the embedder lists the type `t` in `allow`. Case does not
/// count, as in DNS.
pub fn allowed(allow: []const []const u8, t: []const u8) bool {
    for (allow) |a| if (std.ascii.eqlIgnoreCase(a, t)) return true;
    return false;
}

/// The pairs of a TXT record: each string `KEY=VALUE` gives KEY and
/// VALUE, and a KEY with no `=` gives KEY and an empty value. An empty
/// string, a string with no key, and a string past the end of the
/// record are left out. The first of two equal keys counts
/// (RFC 6763, section 6.4).
pub fn txtDict(a: std.mem.Allocator, txt: []const u8) std.mem.Allocator.Error![]Value {
    var out: std.ArrayList(Value) = .empty;
    var i: usize = 0;
    while (i < txt.len) {
        const n = txt[i];
        i += 1;
        if (n == 0) continue;
        if (i + n > txt.len) break;
        const s = txt[i .. i + n];
        i += n;
        const eq = std.mem.indexOfScalar(u8, s, '=');
        const key = if (eq) |e| s[0..e] else s;
        if (key.len == 0) continue;
        var seen = false;
        var k: usize = 0;
        while (k < out.items.len) : (k += 2) {
            if (std.ascii.eqlIgnoreCase(out.items[k].str, key)) seen = true;
        }
        if (seen) continue;
        try out.append(a, .{ .str = try a.dupe(u8, key) });
        try out.append(a, .{ .str = try a.dupe(u8, if (eq) |e| s[e + 1 ..] else "") });
    }
    return out.items;
}

/// The dict of an answer for the script.
pub fn eventDict(it: *Interp, e: Event) Error!Value {
    const a = it.alloc();
    return switch (e.kind) {
        .found, .lost => value.newList(a, &.{
            .{ .str = @tagName(e.kind) }, .{ .str = try a.dupe(u8, e.name) },
            .{ .str = "type" },           .{ .str = try a.dupe(u8, e.kind_name) },
            .{ .str = "domain" },         .{ .str = try a.dupe(u8, e.domain) },
        }),
        .resolved => value.newList(a, &.{
            .{ .str = "resolved" }, .{ .str = try a.dupe(u8, e.name) },
            .{ .str = "host" },     .{ .str = try a.dupe(u8, e.host) },
            .{ .str = "port" },     .{ .int = e.port },
            .{ .str = "txt" },      try value.newList(a, try txtDict(a, e.txt)),
        }),
        .failed => value.newList(a, &.{ .{ .str = "error" }, .{ .str = try a.dupe(u8, e.name) } }),
    };
}

test "services: the check of a type and a domain" {
    const t = std.testing;
    try t.expect(validType("_http._tcp"));
    try t.expect(validType("_stemstudio._tcp"));
    try t.expect(validType("_a-b._udp"));
    try t.expect(!validType("http._tcp"));
    try t.expect(!validType("_._tcp"));
    try t.expect(!validType("_-x._tcp"));
    try t.expect(!validType("_x-._tcp"));
    try t.expect(!validType("_abcdefghijklmnop._tcp"));
    try t.expect(validType("_abcdefghijklmno._tcp"));
    try t.expect(!validType("_x._sctp"));
    try t.expect(!validType("_x y._tcp"));
    try t.expect(validDomain("local."));
    try t.expect(validDomain("example.org."));
    try t.expect(!validDomain("local"));
    try t.expect(!validDomain("."));
    try t.expect(!validDomain("a..b."));
    try t.expect(!validDomain("a b."));
    try t.expect(allowed(&.{ "_http._tcp", "_StemStudio._tcp" }, "_stemstudio._tcp"));
    try t.expect(!allowed(&.{"_http._tcp"}, "_ipp._tcp"));
    try t.expect(!allowed(&.{}, "_http._tcp"));
}

test "services: the pairs of a TXT record" {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const txt = "\x07path=/x" ++ "\x05ready" ++ "\x00" ++ "\x04=bad" ++ "\x06PATH=y" ++ "\x03v=1" ++ "\x09cut";
    const d = try txtDict(a, txt);
    try t.expectEqual(@as(usize, 6), d.len);
    const want = [_][]const u8{ "path", "/x", "ready", "", "v", "1" };
    for (d, want) |got, w| try t.expectEqualStrings(w, got.str);
    try t.expectEqual(@as(usize, 0), (try txtDict(a, "")).len);
}

test "services: the queue copies the strings and keeps the newest" {
    const t = std.testing;
    var q: Queue = .{};
    defer q.deinit();
    var name = [_]u8{ 'a', 'b' };
    q.found(3, &name, "_http._tcp", "local.");
    name[0] = 'x';
    q.resolved(4, "ab", "ab.local.", 8080, "\x03v=1");
    q.failed(5, "no network");
    const e1 = q.take().?;
    defer q.done(e1);
    try t.expectEqual(Kind.found, e1.kind);
    try t.expectEqualStrings("ab", e1.name);
    try t.expectEqualStrings("_http._tcp", e1.kind_name);
    try t.expectEqualStrings("local.", e1.domain);
    const e2 = q.take().?;
    defer q.done(e2);
    try t.expectEqual(@as(u16, 8080), e2.port);
    try t.expectEqualStrings("ab.local.", e2.host);
    try t.expectEqualStrings("\x03v=1", e2.txt);
    const e3 = q.take().?;
    defer q.done(e3);
    try t.expectEqualStrings("no network", e3.name);
    try t.expect(q.take() == null);
    var i: u32 = 0;
    while (i < max_queued + 10) : (i += 1) q.lost(i, "s", "_http._tcp", "local.");
    try t.expectEqual(@as(usize, max_queued), q.items.items.len);
    try t.expectEqual(@as(u32, 10), q.items.items[0].handle);
}
