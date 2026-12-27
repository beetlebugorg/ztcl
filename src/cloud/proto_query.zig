//! The protocols `ec2` and `query`: a form body for the request, and an XML
//! answer.
//!
//! `encode` walks the input value and the shapes of the table side by side.
//! A prefix such as `Filter.1.Value` grows on the way down and shrinks on
//! the way up, and each scalar writes one `NAME=VALUE` pair. `decode` parses
//! the XML and walks the shapes of the output over the elements. The two
//! protocols differ only in the names of the items of a list and in the
//! element that holds the members of an answer.
//!
//! `Ctx` has the checks and the scalar forms that each protocol uses, and
//! `members` reads the XML of `rest-xml` too.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Allocator = std.mem.Allocator;
const sigv4 = @import("sigv4.zig");
const table = @import("table.zig");
const val = @import("val.zig");
const xml = @import("xml.zig");
const daysFromCivil = @import("../tls/x509.zig").daysFromCivil;

/// The fault of a parameter. `path` is such as `Filters.1.Name`.
pub const Diag = struct { what: []const u8 = "", path: []const u8 = "" };
pub const ParamError = error{ OutOfMemory, Param };
pub const ApiError = struct { code: []const u8, message: []const u8, request_id: []const u8 };

/// The deepest value of a request. The answers have the same limit.
pub const max_depth = 64;

const empty_shape: table.Shape = .{ .name = "", .kind = .structure };

/// The structure `i` of an operation, or a structure with no members.
pub fn structOf(t: *const table.Table, i: ?u32) *const table.Shape {
    return if (i) |n| t.shape(n) else &empty_shape;
}

/// The text form of a timestamp: `YYYY-MM-DDTHH:MM:SSZ`, the date of a HTTP
/// header, or Unix seconds.
pub const TimeForm = enum { iso, http, unix };

/// The checks of the parameters of one request. Each result is in `a`,
/// which must be an arena.
pub const Ctx = struct {
    a: Allocator,
    t: *const table.Table,
    diag: *Diag,
    path: std.ArrayList(u8) = .empty,
    depth: u32 = 0,
    /// A string can have bytes that are not UTF-8. Only the path of a URI
    /// does this, because it encodes each byte.
    any_bytes: bool = false,

    pub fn fail(c: *Ctx, what: []const u8) ParamError {
        const path = c.a.dupe(u8, c.path.items) catch return error.OutOfMemory;
        c.diag.* = .{ .what = what, .path = path };
        return error.Param;
    }

    /// Goes down to the member, the key, or the item `name`. The result is
    /// for `leave`.
    pub fn enter(c: *Ctx, name: []const u8) ParamError!usize {
        const mark = c.path.items.len;
        if (mark > 0) try c.path.append(c.a, '.');
        try c.path.appendSlice(c.a, name);
        c.depth += 1;
        if (c.depth > max_depth) return c.fail("too deep");
        return mark;
    }

    pub fn enterItem(c: *Ctx, n: usize) ParamError!usize {
        var buf: [20]u8 = undefined;
        return c.enter(std.fmt.bufPrint(&buf, "{d}", .{n}) catch unreachable);
    }

    pub fn leave(c: *Ctx, mark: usize) void {
        c.path.items.len = mark;
        c.depth -= 1;
    }

    pub fn failAt(c: *Ctx, name: []const u8, what: []const u8) ParamError {
        _ = try c.enter(name);
        return c.fail(what);
    }

    /// The pairs of a map or a structure.
    pub fn pairs(c: *Ctx, v: val.Val) ParamError![]const val.Pair {
        if (v != .map) return c.fail("wrong kind");
        if (try repeatedKey(c.a, v.map)) |key| return c.failAt(key, "repeated key");
        return v.map;
    }

    pub fn items(c: *Ctx, v: val.Val) ParamError![]const val.Val {
        return if (v == .list) v.list else c.fail("wrong kind");
    }

    /// Checks that `v` has only members of `s`, and each required one.
    pub fn check(c: *Ctx, s: *const table.Shape, v: val.Val) ParamError!void {
        for (try c.pairs(v)) |p| {
            for (s.members) |m| {
                if (std.mem.eql(u8, m.name, p.key)) break;
            } else return c.failAt(p.key, "unknown member");
        }
        for (s.members) |m| {
            if (m.req and val.get(v, m.name) == null) return c.failAt(m.name, "missing member");
        }
    }

    /// The text of a scalar. `form` is the form of a timestamp whose shape
    /// has no `ts`.
    pub fn scalar(c: *Ctx, s: *const table.Shape, v: val.Val, form: TimeForm) ParamError![]const u8 {
        switch (s.kind) {
            .structure, .list, .map => return c.fail("wrong kind"),
            else => {},
        }
        const text = if (v == .str) v.str else return c.fail("wrong kind");
        switch (s.kind) {
            .structure, .list, .map => unreachable,
            .string => return if (c.any_bytes or std.unicode.utf8ValidateSlice(text)) text else c.fail("not UTF-8"),
            .integer, .long => {
                const n = integer(text) orelse return c.fail("not an integer");
                return std.fmt.allocPrint(c.a, "{d}", .{n});
            },
            .boolean => return if (boolean(text) orelse return c.fail("not a boolean")) "true" else "false",
            .double, .float => {
                const n = std.fmt.parseFloat(f64, text) catch return c.fail("not a number");
                return if (std.math.isFinite(n)) text else c.fail("not a number");
            },
            .timestamp => {
                const time = Time.parse(text) orelse return c.fail("not a timestamp");
                return time.write(c.a, timeForm(s, form));
            },
            .blob => return base64(c.a, text),
        }
    }
};

/// The form of the times of `s`. `form` is for a shape with no `ts`.
pub fn timeForm(s: *const table.Shape, form: TimeForm) TimeForm {
    if (std.mem.eql(u8, s.ts, "iso8601")) return .iso;
    if (std.mem.eql(u8, s.ts, "rfc822")) return .http;
    if (std.mem.eql(u8, s.ts, "unixTimestamp")) return .unix;
    return form;
}

pub fn base64(a: Allocator, bytes: []const u8) error{OutOfMemory}![]const u8 {
    const enc = std.base64.standard.Encoder;
    return enc.encode(try a.alloc(u8, enc.calcSize(bytes.len)), bytes);
}

pub fn unbase64(a: Allocator, text: []const u8) error{ OutOfMemory, Response }![]const u8 {
    const dec = std.base64.standard.Decoder;
    const out = try a.alloc(u8, dec.calcSizeForSlice(text) catch return error.Response);
    dec.decode(out, text) catch return error.Response;
    return out;
}

/// The first key that `pairs` has two times, or null.
pub fn repeatedKey(a: Allocator, pairs: []const val.Pair) error{OutOfMemory}!?[]const u8 {
    if (pairs.len < 2) return null;
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    try seen.ensureTotalCapacity(a, @intCast(pairs.len));
    for (pairs) |p| if (seen.getOrPutAssumeCapacity(p.key).found_existing) return p.key;
    return null;
}

fn allDigits(s: []const u8) bool {
    for (s) |c| if (!std.ascii.isDigit(c)) return false;
    return s.len > 0;
}

fn integer(text: []const u8) ?i64 {
    const digits = if (std.mem.startsWith(u8, text, "-")) text[1..] else text;
    if (digits.len > 19 or !allDigits(digits)) return null;
    return std.fmt.parseInt(i64, text, 10) catch null;
}

fn boolean(text: []const u8) ?bool {
    const words = [_]struct { []const u8, bool }{
        .{ "1", true },  .{ "true", true },   .{ "yes", true }, .{ "on", true },
        .{ "0", false }, .{ "false", false }, .{ "no", false }, .{ "off", false },
    };
    for (words) |w| if (std.ascii.eqlIgnoreCase(w[0], text)) return w[1];
    return null;
}

/// The form of a number in JSON (RFC 8259, section 6). A number of Zig such
/// as `.5` or `0x10` does not have it.
pub fn isNumber(text: []const u8) bool {
    var i: usize = @intFromBool(text.len > 0 and text[0] == '-');
    const whole = skipDigits(text, &i);
    if (whole == 0 or (whole > 1 and text[i - whole] == '0')) return false;
    if (i < text.len and text[i] == '.') {
        i += 1;
        if (skipDigits(text, &i) == 0) return false;
    }
    if (i < text.len and (text[i] == 'e' or text[i] == 'E')) {
        i += 1;
        if (i < text.len and (text[i] == '+' or text[i] == '-')) i += 1;
        if (skipDigits(text, &i) == 0) return false;
    }
    return i == text.len;
}

fn skipDigits(text: []const u8, i: *usize) usize {
    const start = i.*;
    while (i.* < text.len and std.ascii.isDigit(text[i.*])) i.* += 1;
    return i.* - start;
}

fn isFinite(text: []const u8) bool {
    return isNumber(text) and std.math.isFinite(std.fmt.parseFloat(f64, text) catch return false);
}

/// The value of the text of a scalar in an answer, from XML, a header, or
/// JSON. A text that does not have the form of its shape is
/// `error.Response`, so a script can use a number as a number.
pub fn scalarOf(a: Allocator, s: *const table.Shape, text: []const u8) ReadError!val.Val {
    const ok = switch (s.kind) {
        .structure, .list, .map => false,
        .string => true,
        .blob => return .{ .str = try unbase64(a, text) },
        .integer, .long => integer(text) != null,
        .boolean => for ([_][]const u8{ "true", "false", "1", "0" }) |word| {
            if (std.mem.eql(u8, text, word)) break true;
        } else false,
        .double, .float => isFinite(text) or for ([_][]const u8{ "NaN", "Infinity", "-Infinity" }) |word| {
            if (std.mem.eql(u8, text, word)) break true;
        } else false,
        .timestamp => isFinite(text) or Time.parse(text) != null or Time.hasOffset(text) or try Time.isHttp(a, text),
    };
    return if (ok) .{ .str = text } else error.Response;
}

/// A time of the years 1 to 9999.
pub const Time = struct {
    /// Unix seconds, rounded down.
    secs: i64,
    nanos: u32 = 0,

    const first = daysFromCivil(1, 1, 1) * std.time.s_per_day;
    const last = daysFromCivil(10_000, 1, 1) * std.time.s_per_day - 1;

    /// `YYYY-MM-DDTHH:MM:SS`, an optional fraction, and `Z`, or a decimal
    /// count of Unix seconds with an optional sign and fraction.
    pub fn parse(text: []const u8) ?Time {
        var time = if (std.mem.endsWith(u8, text, "Z")) iso(text[0 .. text.len - 1]) else unix(text);
        if (time) |*t| if (t.secs < first or t.secs > last) return null;
        return time;
    }

    /// True for an ISO time with an offset such as `+01:00` in place of `Z`.
    fn hasOffset(text: []const u8) bool {
        if (text.len < 6) return false;
        const offset = text[text.len - 6 ..];
        if ((offset[0] != '+' and offset[0] != '-') or offset[3] != ':') return false;
        if (!allDigits(offset[1..3]) or !allDigits(offset[4..6])) return false;
        return number(offset[1..3]) < 24 and number(offset[4..6]) < 60 and iso(text[0 .. text.len - 6]) != null;
    }

    /// True for the date of a HTTP header. `write` makes the same text from
    /// the date, so a bad day or a wrong day of the week is no date.
    fn isHttp(a: Allocator, text: []const u8) error{OutOfMemory}!bool {
        if (text.len != 29) return false;
        const month = for (month_names, 1..) |name, n| {
            if (std.mem.eql(u8, text[8..11], name)) break n;
        } else return false;
        var buf: [20]u8 = undefined;
        const same = std.fmt.bufPrint(&buf, "{s}-{d:0>2}-{s}T{s}Z", .{ text[12..16], month, text[5..7], text[17..25] }) catch unreachable;
        const time = parse(same) orelse return false;
        return std.mem.eql(u8, text, try time.write(a, .http));
    }

    const month_names = [_][]const u8{ "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" };

    /// The nanoseconds of the text after the seconds: empty, or a point and
    /// 1 to 9 digits.
    fn fraction(text: []const u8) ?u32 {
        if (text.len == 0) return 0;
        if (text[0] != '.' or text.len > 10 or !allDigits(text[1..])) return null;
        var n: u32 = 0;
        for (1..10) |i| n = n * 10 + if (i < text.len) text[i] - '0' else 0;
        return n;
    }

    fn unix(text: []const u8) ?Time {
        const minus = std.mem.startsWith(u8, text, "-");
        const digits = if (minus) text[1..] else text;
        const point = std.mem.indexOfScalar(u8, digits, '.') orelse digits.len;
        const secs = integer(digits[0..point]) orelse return null;
        if (std.mem.startsWith(u8, digits, "-")) return null;
        const nanos = fraction(digits[point..]) orelse return null;
        if (!minus) return .{ .secs = secs, .nanos = nanos };
        if (nanos == 0) return .{ .secs = -secs };
        return .{ .secs = -secs - 1, .nanos = std.time.ns_per_s - nanos };
    }

    fn iso(text: []const u8) ?Time {
        const form = "dddd-dd-ddTdd:dd:dd";
        if (text.len < form.len) return null;
        for (form, text[0..form.len]) |f, c| {
            if (if (f == 'd') !std.ascii.isDigit(c) else c != f) return null;
        }
        const nanos = fraction(text[form.len..]) orelse return null;
        const year = number(text[0..4]);
        const month = number(text[5..7]);
        const day = number(text[8..10]);
        const hour = number(text[11..13]);
        const minute = number(text[14..16]);
        const second = number(text[17..19]);
        if (month < 1 or month > 12 or hour > 23 or minute > 59 or second > 59) return null;
        if (day < 1 or day > std.time.epoch.getDaysInMonth(year, @fromBackingInt(@as(u4, @intCast(month))))) return null;
        const clock: i64 = @as(i64, hour) * 3600 + @as(i64, minute) * 60 + second;
        return .{ .secs = daysFromCivil(year, month, day) * std.time.s_per_day + clock, .nanos = nanos };
    }

    fn number(digits: []const u8) u16 {
        return std.fmt.parseInt(u16, digits, 10) catch unreachable;
    }

    pub fn write(time: Time, a: Allocator, form: TimeForm) error{OutOfMemory}![]const u8 {
        if (form == .unix) return time.writeUnix(a);
        // The calendar has a cycle of 400 years, and std.time.epoch starts
        // at 1970.
        const shift = 5 * 400;
        const days = @divFloor(time.secs, std.time.s_per_day) + 5 * 146_097;
        const clock: u32 = @intCast(@mod(time.secs, std.time.s_per_day));
        const year = (std.time.epoch.EpochDay{ .day = @intCast(days) }).calculateYearDay();
        const date = year.calculateMonthDay();
        const y: u32 = year.year - shift;
        const d: u32 = @as(u32, date.day_index) + 1;
        const h = clock / 3600;
        const m = clock / 60 % 60;
        const s = clock % 60;
        if (form == .iso) return std.fmt.allocPrint(a, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}Z", .{
            y, @as(u32, date.month.numeric()), d, h, m, s,
        });
        const week = [_][]const u8{ "Thu", "Fri", "Sat", "Sun", "Mon", "Tue", "Wed" };
        return std.fmt.allocPrint(a, "{s}, {d:0>2} {s} {d:0>4} {d:0>2}:{d:0>2}:{d:0>2} GMT", .{
            week[@intCast(@mod(days, 7))], d, month_names[date.month.numeric() - 1], y, h, m, s,
        });
    }

    fn writeUnix(time: Time, a: Allocator) error{OutOfMemory}![]const u8 {
        const minus = time.secs < 0;
        const up = minus and time.nanos > 0;
        const secs = @abs(time.secs + @intFromBool(up));
        const nanos = if (up) std.time.ns_per_s - time.nanos else time.nanos;
        const sign = if (minus) "-" else "";
        if (nanos == 0) return std.fmt.allocPrint(a, "{s}{d}", .{ sign, secs });
        const text = try std.fmt.allocPrint(a, "{s}{d}.{d:0>9}", .{ sign, secs, nanos });
        return std.mem.trimEnd(u8, text, "0");
    }
};

const Encoder = struct {
    c: Ctx,
    ec2: bool,
    out: std.ArrayList(u8) = .empty,
    /// The name of the current value on the wire.
    prefix: std.ArrayList(u8) = .empty,

    fn pair(e: *Encoder, name: []const u8, text: []const u8) ParamError!void {
        const a = e.c.a;
        if (e.out.items.len > 0) try e.out.append(a, '&');
        try sigv4.appendEncoded(&e.out, a, name, false);
        try e.out.append(a, '=');
        try sigv4.appendEncoded(&e.out, a, text, false);
    }

    fn down(e: *Encoder, comptime fmt: []const u8, args: anytype) ParamError!usize {
        const mark = e.prefix.items.len;
        if (mark > 0) try e.prefix.append(e.c.a, '.');
        try e.prefix.print(e.c.a, fmt, args);
        return mark;
    }

    fn structure(e: *Encoder, s: *const table.Shape, v: val.Val) ParamError!void {
        try e.c.check(s, v);
        for (s.members) |*m| {
            const child = val.get(v, m.name) orelse continue;
            const at = try e.c.enter(m.name);
            const mark = try e.down("{s}", .{m.in});
            try e.value(e.c.t.shape(m.shape), child, m);
            e.prefix.items.len = mark;
            e.c.leave(at);
        }
    }

    /// `m` is the member that has the value, or null for an item.
    fn value(e: *Encoder, s: *const table.Shape, v: val.Val, m: ?*const table.Member) ParamError!void {
        const flat = !e.ec2 and (s.flat or (m != null and m.?.flat));
        switch (s.kind) {
            .structure => try e.structure(s, v),
            .list => try e.list(s, try e.c.items(v), m, flat),
            .map => try e.map(s, try e.c.pairs(v), flat),
            else => try e.pair(e.prefix.items, try e.c.scalar(s, v, .iso)),
        }
    }

    fn list(e: *Encoder, s: *const table.Shape, items: []const val.Val, m: ?*const table.Member, flat: bool) ParamError!void {
        if (items.len == 0) {
            if (!e.ec2) try e.pair(e.prefix.items, "");
            return;
        }
        const before = try e.c.a.dupe(u8, e.prefix.items);
        if (flat) {
            const name = flatName(s, if (m) |x| x.name else "", if (m) |x| x.in else "");
            if (name.len > 0) {
                const point = std.mem.lastIndexOfScalar(u8, before, '.');
                e.prefix.items.len = if (point) |i| i else 0;
                _ = try e.down("{s}", .{name});
            }
        } else if (!e.ec2) {
            _ = try e.down("{s}", .{orElse(s.item_name, "member")});
        }
        for (items, 1..) |item, n| {
            const at = try e.c.enterItem(n);
            const mark = try e.down("{d}", .{n});
            try e.value(e.c.t.shape(s.item), item, null);
            e.prefix.items.len = mark;
            e.c.leave(at);
        }
        e.prefix.clearRetainingCapacity();
        try e.prefix.appendSlice(e.c.a, before);
    }

    fn map(e: *Encoder, s: *const table.Shape, pairs: []const val.Pair, flat: bool) ParamError!void {
        for (pairs, 1..) |p, n| {
            const at = try e.c.enter(p.key);
            const mark = if (flat) try e.down("{d}", .{n}) else try e.down("entry.{d}", .{n});
            const inner = try e.down("{s}", .{orElse(s.key_name, "key")});
            try e.value(e.c.t.shape(s.key), .{ .str = p.key }, null);
            e.prefix.items.len = inner;
            _ = try e.down("{s}", .{orElse(s.value_name, "value")});
            try e.value(e.c.t.shape(s.value), p.val, null);
            e.prefix.items.len = mark;
            e.c.leave(at);
        }
    }
};

pub fn orElse(name: []const u8, other: []const u8) []const u8 {
    return if (name.len > 0) name else other;
}

/// The name of the items of a flat list of `query`. A name that the member
/// has of its own is first, then the name of the items, then the member.
/// See `Hi.1` at
/// https://smithy.io/2.0/aws/protocols/aws-query-protocol.html
fn flatName(s: *const table.Shape, member: []const u8, wire: []const u8) []const u8 {
    if (!std.mem.eql(u8, member, wire)) return wire;
    return orElse(s.item_name, wire);
}

/// The form body of a request: `Action=OP&Version=V`, then the members in the
/// order of the table. `a` must be an arena.
pub fn encode(a: Allocator, t: *const table.Table, op: *const table.Op, input: val.Val, diag: *Diag) ParamError![]u8 {
    var e: Encoder = .{
        .c = .{ .a = a, .t = t, .diag = diag },
        .ec2 = std.mem.eql(u8, t.service.protocol, "ec2"),
    };
    try e.pair("Action", op.name);
    try e.pair("Version", t.service.version);
    try e.structure(structOf(t, op.in), input);
    return e.out.toOwnedSlice(a);
}

pub const ReadError = error{ OutOfMemory, Response };

/// The rules for the names of the elements of an XML answer.
pub const Names = enum { ec2, query, rest };

pub fn parseXml(a: Allocator, body: []const u8) ReadError!xml.Node {
    return xml.parse(a, body, .{}) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.Response,
    };
}

/// Appends the members of `s` that the children of `node` have. The result
/// can point into the text of the answer.
pub fn members(a: Allocator, t: *const table.Table, s: *const table.Shape, node: xml.Node, names: Names, out: *std.ArrayList(val.Pair)) ReadError!void {
    for (s.members) |*m| {
        if (names == .rest and (m.loc != .body or m.attr)) continue;
        const shape = t.shape(m.shape);
        const flat = names != .ec2 and (m.flat or shape.flat);
        const got = if (flat and shape.kind == .list)
            try flatList(a, t, shape, node, if (names == .query) flatName(shape, m.name, m.out) else m.out, names)
        else if (flat and shape.kind == .map)
            try mapOf(a, t, shape, node, m.out, names)
        else if (xml.child(node, m.out)) |child|
            try valueOf(a, t, shape, child, names)
        else
            null;
        if (got) |v| try out.append(a, .{ .key = m.name, .val = v });
    }
}

fn flatList(a: Allocator, t: *const table.Table, s: *const table.Shape, parent: xml.Node, name: []const u8, names: Names) ReadError!?val.Val {
    var out: std.ArrayList(val.Val) = .empty;
    for (parent.children) |child| {
        if (std.mem.eql(u8, child.name, name)) try out.append(a, try valueOf(a, t, t.shape(s.item), child, names));
    }
    return if (out.items.len > 0) .{ .list = out.items } else null;
}

/// The map of the children of `parent` with the name `name`, or null when it
/// has none.
fn mapOf(a: Allocator, t: *const table.Table, s: *const table.Shape, parent: xml.Node, name: []const u8, names: Names) ReadError!?val.Val {
    var out: std.ArrayList(val.Pair) = .empty;
    for (parent.children) |entry| {
        if (!std.mem.eql(u8, entry.name, name)) continue;
        const key = xml.child(entry, orElse(s.key_name, "key")) orelse return error.Response;
        const value = xml.child(entry, orElse(s.value_name, "value")) orelse return error.Response;
        try out.append(a, .{ .key = key.text, .val = try valueOf(a, t, t.shape(s.value), value, names) });
    }
    if (try repeatedKey(a, out.items) != null) return error.Response;
    return if (out.items.len > 0) .{ .map = out.items } else null;
}

pub fn valueOf(a: Allocator, t: *const table.Table, s: *const table.Shape, node: xml.Node, names: Names) ReadError!val.Val {
    switch (s.kind) {
        .structure => {
            var out: std.ArrayList(val.Pair) = .empty;
            try members(a, t, s, node, names, &out);
            return .{ .map = out.items };
        },
        .list => {
            const out = try a.alloc(val.Val, node.children.len);
            for (out, node.children) |*item, child| item.* = try valueOf(a, t, t.shape(s.item), child, names);
            return .{ .list = out };
        },
        .map => return try mapOf(a, t, s, node, "entry", names) orelse .{ .map = &.{} },
        // A scalar has no elements.
        else => return if (node.children.len > 0) error.Response else scalarOf(a, s, node.text),
    }
}

/// The value of a 2xx answer. `a` must be an arena, and the result can point
/// into `body`.
pub fn decode(a: Allocator, t: *const table.Table, op: *const table.Op, body: []const u8) ReadError!val.Val {
    var node = try parseXml(a, body);
    const tail = "Response";
    if (!std.mem.startsWith(u8, node.name, op.name) or !std.mem.eql(u8, node.name[op.name.len..], tail)) return error.Response;
    const ec2 = std.mem.eql(u8, t.service.protocol, "ec2");
    if (!ec2 and op.wrap.len > 0) node = xml.child(node, op.wrap) orelse return .{ .map = &.{} };
    var out: std.ArrayList(val.Pair) = .empty;
    try members(a, t, structOf(t, op.out), node, if (ec2) .ec2 else .query, &out);
    return .{ .map = out.items };
}

/// The code of an answer that gives none, such as `Http503`.
pub fn httpCode(a: Allocator, status: u16) error{OutOfMemory}![]const u8 {
    return std.fmt.allocPrint(a, "Http{d}", .{status});
}

/// The error of an answer with a status of 300 and up. `a` must be an arena.
pub fn decodeError(a: Allocator, status: u16, body: []const u8) error{OutOfMemory}!ApiError {
    if (parseXml(a, body)) |root| {
        const ec2 = std.mem.eql(u8, root.name, "Response");
        const holder = if (ec2)
            xml.child(root, "Errors")
        else if (std.mem.eql(u8, root.name, "ErrorResponse")) root else null;
        const failure = if (holder) |h| xml.child(h, "Error") else null;
        if (failure) |f| if (xml.childText(f, "Code")) |code| return .{
            .code = code,
            .message = xml.childText(f, "Message") orelse "",
            .request_id = xml.childText(root, if (ec2) "RequestID" else "RequestId") orelse "",
        };
    } else |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Response => {},
    }
    return .{ .code = try httpCode(a, status), .message = "the answer has no error text", .request_id = "" };
}

const testing = std.testing;
const of = val.of;
const none: val.Val = .{ .list = &.{} };

/// An arena and a table for one test. The other protocols use it too.
pub const Fixture = struct {
    arena: std.heap.ArenaAllocator,
    t: table.Table,
    diag: Diag = .{},

    pub fn init(gpa: Allocator, text: []const u8) !Fixture {
        var f: Fixture = .{ .arena = .init(gpa), .t = undefined };
        errdefer f.arena.deinit();
        var diag: table.Diag = .{};
        f.t = try table.load(f.arena.allocator(), text, &diag);
        return f;
    }

    pub fn deinit(f: *Fixture) void {
        f.arena.deinit();
    }

    pub fn expectBad(f: *Fixture, got: anytype, what: []const u8, path: []const u8) !void {
        try testing.expectError(error.Param, got);
        try testing.expectEqualStrings(what, f.diag.what);
        try testing.expectEqualStrings(path, f.diag.path);
    }

    fn body(f: *Fixture, op: []const u8, input: val.Val) ParamError![]u8 {
        return encode(f.arena.allocator(), &f.t, f.t.op(op).?, input, &f.diag);
    }

    fn read(f: *Fixture, op: []const u8, answer: []const u8) ReadError!val.Val {
        return decode(f.arena.allocator(), &f.t, f.t.op(op).?, answer);
    }
};

const ec2_table = @embedFile("testdata/ec2-fixture.tbl");
const query_table = @embedFile("testdata/svc-query.tbl");

const query_head = "ztcl-cloud-table 1\nprovider aws\n" ++
    "service svc protocol=query version=1 prefix=svc sign=v4 signname=svc target=- json=- xmlns=-\n";

test "ec2: the body of DescribeInstances" {
    var f = try Fixture.init(testing.allocator, ec2_table);
    defer f.deinit();
    try testing.expectEqualStrings(
        "Action=DescribeInstances&Version=2016-11-15&Filter.1.Name=tag%3Aztcl%3Amanaged&Filter.1.Value.1=1" ++
            "&InstanceId.1=i-1&InstanceId.2=i-2&MaxResults=5",
        try f.body("DescribeInstances", of(.{
            .Filters = .{.{ .Name = "tag:ztcl:managed", .Values = .{"1"} }},
            .InstanceIds = .{ "i-1", "i-2" },
            .MaxResults = "5",
        })),
    );
    try testing.expectEqualStrings(
        "Action=DescribeInstances&Version=2016-11-15",
        try f.body("DescribeInstances", of(.{ .InstanceIds = none })),
    );
}

// The sample requests 1 and 3 of
// https://docs.aws.amazon.com/AWSEC2/latest/APIReference/API_DescribeInstances.html
test "ec2: the filters and the token of the documents" {
    var f = try Fixture.init(testing.allocator, ec2_table);
    defer f.deinit();
    try testing.expectEqualStrings(
        "Action=DescribeInstances&Version=2016-11-15" ++
            "&Filter.1.Name=instance-type&Filter.1.Value.1=m1.small&Filter.1.Value.2=m1.large" ++
            "&Filter.2.Name=block-device-mapping.status&Filter.2.Value.1=attached" ++
            "&Filter.3.Name=block-device-mapping.delete-on-termination&Filter.3.Value.1=true",
        try f.body("DescribeInstances", of(.{ .Filters = .{
            .{ .Name = "instance-type", .Values = .{ "m1.small", "m1.large" } },
            .{ .Name = "block-device-mapping.status", .Values = .{"attached"} },
            .{ .Name = "block-device-mapping.delete-on-termination", .Values = .{"true"} },
        } })),
    );
    try testing.expectEqualStrings(
        "Action=DescribeInstances&Version=2016-11-15&MaxResults=10" ++
            "&NextToken=eyJOZXh0VG9rZW4iOiBudWxsLCAiYm90b190cnVuY2F0ZV9hbW91bnQiEXAMPLE%3D",
        try f.body("DescribeInstances", of(.{
            .MaxResults = "10",
            .NextToken = "eyJOZXh0VG9rZW4iOiBudWxsLCAiYm90b190cnVuY2F0ZV9hbW91bnQiEXAMPLE=",
        })),
    );
}

test "ec2: the bytes that a value must escape" {
    var f = try Fixture.init(testing.allocator, ec2_table);
    defer f.deinit();
    try testing.expectEqualStrings(
        "Action=DescribeInstances&Version=2016-11-15&Filter.1.Name=tag%3Aa%20b%26c%3Dd%25e" ++
            "&Filter.1.Value.1=%22q%22%20%27s%27&Filter.1.Value.2=caf%C3%A9%20%E2%98%83" ++
            "&Filter.1.Value.3=a%2Bb%2Fc%3Fd%23e%0A&Filter.1.Value.4=-_.~&Filter.1.Value.5=",
        try f.body("DescribeInstances", of(.{ .Filters = .{.{
            .Name = "tag:a b&c=d%e",
            .Values = .{ "\"q\" 's'", "caf\u{e9} \u{2603}", "a+b/c?d#e\n", "-_.~", "" },
        }} })),
    );
}

test "ec2: TerminateInstances and the faults of its parameters" {
    var f = try Fixture.init(testing.allocator, ec2_table);
    defer f.deinit();
    const op = "TerminateInstances";
    try testing.expectEqualStrings(
        "Action=TerminateInstances&Version=2016-11-15&InstanceId.1=i-1&DryRun=true",
        try f.body(op, of(.{ .InstanceIds = .{"i-1"}, .DryRun = "yes" })),
    );
    try f.expectBad(f.body(op, of(.{})), "missing member", "InstanceIds");
    try f.expectBad(f.body(op, of(.{ .Nope = "1" })), "unknown member", "Nope");
    try f.expectBad(f.body(op, of(.{ .InstanceIds = .{"i-1"}, .DryRun = "maybe" })), "not a boolean", "DryRun");
    try f.expectBad(f.body(op, of(.{ .InstanceIds = "i-1" })), "wrong kind", "InstanceIds");
    try f.expectBad(f.body(op, of(.{ .InstanceIds = .{ "i-1", .{"x"} } })), "wrong kind", "InstanceIds.2");
    try f.expectBad(f.body(op, of("x")), "wrong kind", "");
    const describe = "DescribeInstances";
    try f.expectBad(f.body(describe, of(.{ .Filters = .{ .{ .Name = "a" }, .{ .Nam = "a" } } })), "unknown member", "Filters.2.Nam");
    for ([_][]const u8{ "", "-", "+1", "1.0", " 1", "0x1", "1_0", "9223372036854775808", "00000000000000000001" }) |bad| {
        const input: val.Val = .{ .map = &.{.{ .key = "MaxResults", .val = .{ .str = bad } }} };
        try f.expectBad(f.body(describe, input), "not an integer", "MaxResults");
    }
    _ = try f.body(describe, of(.{ .MaxResults = "-9223372036854775808" }));
}

const ec2_answer =
    \\<?xml version="1.0" encoding="UTF-8"?>
    \\<DescribeInstancesResponse xmlns="http://ec2.amazonaws.com/doc/2016-11-15/">
    \\  <requestId>8f7724cf-496f-496e-8fe3-example</requestId>
    \\  <reservationSet><item><reservationId>r-1234567890abcdef0</reservationId>
    \\    <instancesSet><item><instanceId>i-1234567890abcdef0</instanceId>
    \\      <instanceState><code>16</code><name>running</name></instanceState>
    \\    </item></instancesSet></item></reservationSet>
    \\</DescribeInstancesResponse>
;

test "ec2: the answer of DescribeInstances" {
    var f = try Fixture.init(testing.allocator, ec2_table);
    defer f.deinit();
    try testing.expect(val.eql(of(.{ .Reservations = .{.{ .Instances = .{.{
        .InstanceId = "i-1234567890abcdef0",
        .State = .{ .Code = "16", .Name = "running" },
    }} }} }), try f.read("DescribeInstances", ec2_answer)));
    try testing.expectError(error.Response, f.read("TerminateInstances", ec2_answer));
    // A part of the sample response 2 of
    // https://docs.aws.amazon.com/AWSEC2/latest/APIReference/API_DescribeInstances.html
    // with a second tag that has entities and an empty value.
    const tags =
        \\<DescribeInstancesResponse xmlns="http://ec2.amazonaws.com/doc/2016-11-15/">
        \\    <reservationSet>
        \\        <item>
        \\            <groupSet/>
        \\            <instancesSet>
        \\                <item>
        \\                    <instanceId>i-1234567890abcdef0</instanceId>
        \\                    <reason/>
        \\                    <launchTime>2018-05-08T16:46:19.000Z</launchTime>
        \\                    <tagSet>
        \\                        <item>
        \\                            <key>Name</key>
        \\                            <value>Server_1</value>
        \\                        </item>
        \\                        <item><key>a &amp; b &lt;&#x2603;&gt;</key><value/></item>
        \\                    </tagSet>
        \\                </item>
        \\            </instancesSet>
        \\        </item>
        \\    </reservationSet>
        \\</DescribeInstancesResponse>
    ;
    try testing.expect(val.eql(of(.{ .Reservations = .{.{ .Instances = .{.{
        .InstanceId = "i-1234567890abcdef0",
        .LaunchTime = "2018-05-08T16:46:19.000Z",
        .Tags = .{ .{ .Key = "Name", .Value = "Server_1" }, .{ .Key = "a & b <\u{2603}>", .Value = "" } },
    }} }} }), try f.read("DescribeInstances", tags)));
}

test "the error of an answer" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ec2 = try decodeError(a, 400, "<Response><Errors><Error><Code>InsufficientInstanceCapacity</Code>" ++
        "<Message>We currently do not have sufficient t4g.micro capacity &amp; more.</Message></Error></Errors>" ++
        "<RequestID>ea966190-example</RequestID></Response>");
    try testing.expectEqualStrings("InsufficientInstanceCapacity", ec2.code);
    try testing.expectEqualStrings("We currently do not have sufficient t4g.micro capacity & more.", ec2.message);
    try testing.expectEqualStrings("ea966190-example", ec2.request_id);
    // The error of
    // https://smithy.io/2.0/aws/protocols/aws-query-protocol.html
    const query = try decodeError(a, 400, "<ErrorResponse>\n <Error>\n  <Type>Sender</Type>\n  <Code>InvalidGreeting</Code>\n" ++
        "  <Message>Hi</Message>\n  <AnotherSetting>setting</AnotherSetting>\n </Error>\n" ++
        " <RequestId>c6104cbe-af31-11e0-8154-cbc7ccf896c7</RequestId>\n</ErrorResponse>");
    try testing.expectEqualStrings("InvalidGreeting", query.code);
    try testing.expectEqualStrings("Hi", query.message);
    try testing.expectEqualStrings("c6104cbe-af31-11e0-8154-cbc7ccf896c7", query.request_id);
    const sender = try decodeError(a, 400, "<ErrorResponse><Error><Type>Sender</Type><Code>Throttling</Code>" ++
        "<Message>Rate exceeded</Message></Error><RequestId>r2</RequestId></ErrorResponse>");
    try testing.expectEqualStrings("Throttling", sender.code);
    try testing.expectEqualStrings("Rate exceeded", sender.message);
    try testing.expectEqualStrings("r2", sender.request_id);
    for ([_][]const u8{ "", "<html/>", "<Response/>", "<ErrorResponse><Error/></ErrorResponse>", "busy" }) |body| {
        const none_given = try decodeError(a, 503, body);
        try testing.expectEqualStrings("Http503", none_given.code);
        try testing.expectEqualStrings("the answer has no error text", none_given.message);
        try testing.expectEqualStrings("", none_given.request_id);
    }
}

test "query: the body of ListThings" {
    var f = try Fixture.init(testing.allocator, query_table);
    defer f.deinit();
    const op = "ListThings";
    const head = "Action=ListThings&Version=2010-05-08";
    try testing.expectEqualStrings(
        head ++ "&Names.member.1=a&Names.member.2=b&Tags.entry.1.key=k1&Tags.entry.1.value=v1" ++
            "&Item.1=x&When=2026-12-03T12%3A00%3A00Z&Data=aGk%3D",
        try f.body(op, of(.{ .Names = .{ "a", "b" }, .Tags = .{ .k1 = "v1" }, .Flat = .{"x"}, .When = "1796299200", .Data = "hi" })),
    );
    try testing.expectEqualStrings(head ++ "&Names=", try f.body(op, of(.{ .Names = none })));
    try testing.expectEqualStrings(
        head ++ "&When=2026-12-03T12%3A00%3A00Z",
        try f.body(op, of(.{ .When = "2026-12-03T12:00:00.5Z" })),
    );
    try f.expectBad(f.body(op, of(.{ .When = "yesterday" })), "not a timestamp", "When");
    try testing.expectEqualStrings(
        head ++ "&Tags.entry.1.key=a%20%26b&Tags.entry.1.value=50%25&Tags.entry.2.key=%C3%A9&Tags.entry.2.value=%22&Data=AP8%3D",
        try f.body(op, of(.{ .Tags = .{ .@"a &b" = "50%", .@"\u{e9}" = "\"" }, .Data = "\x00\xff" })),
    );
    try f.expectBad(f.body(op, of(.{ .Tags = .{ .k = .{"x"} } })), "wrong kind", "Tags.k");
}

// The requests QueryLists and QueryMaps of
// https://smithy.io/2.0/aws/protocols/aws-query-protocol.html
test "query: the lists and the maps of the documents" {
    var f = try Fixture.init(testing.allocator, query_head ++
        \\op QueryLists POST / in=Lists out=- wrap=-
        \\op QueryMaps POST / in=Maps out=- wrap=-
        \\shape Greeting structure
        \\m hi String
        \\shape GreetingList list Greeting
        \\shape GreetingMap map String Greeting
        \\shape Lists structure
        \\m ListArg StringList
        \\m ComplexListArg GreetingList
        \\m FlattenedListArg StringList flat
        \\m ListArgWithXmlNameMember NamedList
        \\m FlattenedListArgWithXmlName NamedList in=Hi out=Hi flat
        \\shape Maps structure
        \\m MapArg StringMap
        \\m RenamedMapArg StringMap in=reNamed out=reNamed
        \\m ComplexMapArg GreetingMap
        \\m MapWithXmlMemberName NamedMap
        \\m FlatMap NamedMap flat
        \\shape NamedList list String m=item
        \\shape NamedMap map String String k=K v=V
        \\shape String string
        \\shape StringList list String
        \\shape StringMap map String String
        \\
    );
    defer f.deinit();
    try testing.expectEqualStrings(
        "Action=QueryLists&Version=1&ListArg.member.1=foo&ListArg.member.2=bar&ListArg.member.3=baz" ++
            "&ComplexListArg.member.1.hi=hello&ComplexListArg.member.2.hi=hola&FlattenedListArg.1=A&FlattenedListArg.2=B" ++
            "&ListArgWithXmlNameMember.item.1=A&ListArgWithXmlNameMember.item.2=B&Hi.1=A&Hi.2=B",
        try f.body("QueryLists", of(.{
            .ListArg = .{ "foo", "bar", "baz" },
            .ComplexListArg = .{ .{ .hi = "hello" }, .{ .hi = "hola" } },
            .FlattenedListArg = .{ "A", "B" },
            .ListArgWithXmlNameMember = .{ "A", "B" },
            .FlattenedListArgWithXmlName = .{ "A", "B" },
        })),
    );
    try testing.expectEqualStrings(
        "Action=QueryMaps&Version=1&MapArg.entry.1.key=bar&MapArg.entry.1.value=Bar&MapArg.entry.2.key=foo&MapArg.entry.2.value=Foo" ++
            "&reNamed.entry.1.key=foo&reNamed.entry.1.value=Foo" ++
            "&ComplexMapArg.entry.1.key=bar&ComplexMapArg.entry.1.value.hi=Bar&ComplexMapArg.entry.2.key=foo&ComplexMapArg.entry.2.value.hi=Foo" ++
            "&MapWithXmlMemberName.entry.1.K=bar&MapWithXmlMemberName.entry.1.V=Bar&FlatMap.1.K=a&FlatMap.1.V=b",
        try f.body("QueryMaps", of(.{
            .MapArg = .{ .bar = "Bar", .foo = "Foo" },
            .RenamedMapArg = .{ .foo = "Foo" },
            .ComplexMapArg = .{ .bar = .{ .hi = "Bar" }, .foo = .{ .hi = "Foo" } },
            .MapWithXmlMemberName = .{ .bar = "Bar" },
            .FlatMap = .{ .a = "b" },
        })),
    );
}

const things_answer = "<ListThingsResponse xmlns=\"x\"><ListThingsResult><Names><member>a</member><member>b</member></Names>" ++
    "<Item>x</Item><Item>y</Item><Tags><entry><key>k1</key><value>v1</value></entry></Tags></ListThingsResult>" ++
    "<ResponseMetadata><RequestId>r1</RequestId></ResponseMetadata></ListThingsResponse>";

test "query: the answer of ListThings" {
    var f = try Fixture.init(testing.allocator, query_table);
    defer f.deinit();
    const op = "ListThings";
    try testing.expect(val.eql(
        of(.{ .Names = .{ "a", "b" }, .Tags = .{ .k1 = "v1" }, .Flat = .{ "x", "y" } }),
        try f.read(op, things_answer),
    ));
    try testing.expect(val.eql(of(.{}), try f.read(op, "<ListThingsResponse/>")));
    try testing.expect(val.eql(
        of(.{ .Names = none, .Tags = .{} }),
        try f.read(op, "<ListThingsResponse><ListThingsResult><Tags/><Names/></ListThingsResult></ListThingsResponse>"),
    ));
    try testing.expectError(error.Response, f.read(op, "<OtherResponse/>"));
    try testing.expectError(error.Response, f.read(op, "<ListThingsResponseX/>"));
    try testing.expectError(error.Response, f.read(op, "<ListThingsResponse>"));
    try testing.expectError(error.Response, f.read(op, ""));
}

// The sample request and a part of the sample response of
// https://docs.aws.amazon.com/IAM/latest/APIReference/API_ListUsers.html
test "query: ListUsers of the documents, and a blob" {
    var f = try Fixture.init(testing.allocator, query_head ++
        \\op ListUsers POST / in=Request out=Answer wrap=ListUsersResult
        \\shape Answer structure
        \\m Users UserList
        \\m IsTruncated Bool
        \\m Raw Blob
        \\shape Blob blob
        \\shape Bool boolean
        \\shape Date timestamp
        \\shape Request structure
        \\m PathPrefix String
        \\shape String string
        \\shape User structure
        \\m UserName String
        \\m CreateDate Date
        \\shape UserList list User
        \\
    );
    defer f.deinit();
    try testing.expectEqualStrings(
        "Action=ListUsers&Version=1&PathPrefix=%2Fdivision_abc%2Fsubdivision_xyz%2Fproduct_1234%2Fengineering%2F",
        try f.body("ListUsers", of(.{ .PathPrefix = "/division_abc/subdivision_xyz/product_1234/engineering/" })),
    );
    try testing.expect(val.eql(of(.{
        .Users = .{
            .{ .UserName = "Andrew", .CreateDate = "2012-09-05T19:38:48Z" },
            .{ .UserName = "Jackie", .CreateDate = "2014-04-09T15:43:45Z" },
        },
        .IsTruncated = "false",
    }), try f.read("ListUsers",
        \\<ListUsersResponse xmlns="https://iam.amazonaws.com/doc/2010-05-08/">
        \\ <ListUsersResult>
        \\    <Users>
        \\       <member>
        \\          <UserId>AID2MAB8DPLSRHEXAMPLE</UserId>
        \\          <UserName>Andrew</UserName>
        \\          <CreateDate>2012-09-05T19:38:48Z</CreateDate>
        \\       </member>
        \\       <member>
        \\          <UserId>AIDIODR4TAW7CSEXAMPLE</UserId>
        \\          <UserName>Jackie</UserName>
        \\          <CreateDate>2014-04-09T15:43:45Z</CreateDate>
        \\       </member>
        \\    </Users>
        \\    <IsTruncated>false</IsTruncated>
        \\ </ListUsersResult>
        \\ <ResponseMetadata>
        \\    <RequestId>7a62c49f-347e-4fc4-9331-6e8eEXAMPLE</RequestId>
        \\ </ResponseMetadata>
        \\</ListUsersResponse>
    )));
    const open = "<ListUsersResponse><ListUsersResult><Raw>";
    const close = "</Raw></ListUsersResult></ListUsersResponse>";
    try testing.expect(val.eql(of(.{ .Raw = "hi" }), try f.read("ListUsers", open ++ "aGk=" ++ close)));
    for ([_][]const u8{ open ++ "aGk" ++ close, open ++ "a?k=" ++ close }) |bad| {
        try testing.expectError(error.Response, f.read("ListUsers", bad));
    }
}

test "a string that is not UTF-8, and a repeated key" {
    var f = try Fixture.init(testing.allocator, query_table);
    defer f.deinit();
    const op = "ListThings";
    try f.expectBad(f.body(op, of(.{ .Names = .{ "a", "\xc0\xa2" } })), "not UTF-8", "Names.2");
    try f.expectBad(f.body(op, of(.{ .Tags = .{ .@"\xff" = "v" } })), "not UTF-8", "Tags.\xff");
    const pair: val.Pair = .{ .key = "k", .val = .{ .str = "v" } };
    const twice: val.Val = .{ .map = &.{.{ .key = "Tags", .val = .{ .map = &.{ pair, pair } } }} };
    try f.expectBad(f.body(op, twice), "repeated key", "Tags.k");
    try f.expectBad(f.body(op, .{ .map = &.{ twice.map[0], twice.map[0] } }), "repeated key", "Tags");
    const entry = "<entry><key>k</key><value>v</value></entry>";
    const open = "<ListThingsResponse><ListThingsResult><Tags>";
    const close = "</Tags></ListThingsResult></ListThingsResponse>";
    _ = try f.read(op, open ++ entry ++ close);
    try testing.expectError(error.Response, f.read(op, open ++ entry ++ entry ++ close));
}

test "the type of a scalar in an answer" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const Case = struct { table.Kind, []const []const u8, []const []const u8 };
    const cases = [_]Case{
        .{ .string, &.{ "", "[exec rm]" }, &.{} },
        .{ .integer, &.{ "0", "-5" }, &.{ "", "[exec rm]", "1.5e400", "1.0", " 1", "0x1", "9223372036854775808" } },
        .{ .long, &.{"9223372036854775807"}, &.{"[exit]"} },
        .{ .boolean, &.{ "true", "false", "1", "0" }, &.{ "", "yes", "TRUE", "[exit]" } },
        .{ .double, &.{ "1.5", "-1e3", "NaN", "Infinity", "-Infinity" }, &.{ "", "1.5e400", ".5", "0x1", "nan", "[exit]" } },
        .{ .timestamp, &.{
            "2018-05-08T16:46:19.000Z", "2018-05-08T16:46:19+01:00", "Thu, 03 Dec 2026 12:00:00 GMT", "1582657288.8", "1.582657288E9",
        }, &.{
            "",                              "[exit]",                        "now",                           "2018-05-08",                    "2018-05-08T16:46:19", "2018-05-08T16:46:19+24:00", "2018-02-30T16:46:19+01:00",
            "Fri, 03 Dec 2026 12:00:00 GMT", "Thu, 32 Dec 2026 12:00:00 GMT", "Thu, 03 Dec 2026 12:00:00 [a]", "[a], 03 Dec 2026 12:00:00 GMT",
        } },
        .{ .blob, &.{"aGk="}, &.{"[exit]"} },
    };
    for (cases) |c| {
        const s: table.Shape = .{ .name = "", .kind = c[0] };
        for (c[1]) |good| _ = try scalarOf(arena.allocator(), &s, good);
        for (c[2]) |bad| try testing.expectError(error.Response, scalarOf(arena.allocator(), &s, bad));
    }
    var f = try Fixture.init(testing.allocator, ec2_table);
    defer f.deinit();
    const open = "<DescribeInstancesResponse><reservationSet><item><instancesSet><item><instanceState>";
    const close = "</instanceState></item></instancesSet></item></reservationSet></DescribeInstancesResponse>";
    _ = try f.read("DescribeInstances", open ++ "<code>16</code><name>[exit]</name>" ++ close);
    for ([_][]const u8{ "<code>[exec rm]</code>", "<code/>", "<code><q/></code>", "<name><q/></name>" }) |x| {
        const body = try std.mem.concat(f.arena.allocator(), u8, &.{ open, x, close });
        try testing.expectError(error.Response, f.read("DescribeInstances", body));
    }
}

test "a value that is too deep" {
    var f = try Fixture.init(testing.allocator, query_head ++
        "op X POST / in=S out=- wrap=-\nshape S structure\nm S S\n");
    defer f.deinit();
    var pairs: [max_depth + 1][1]val.Pair = undefined;
    var v: val.Val = .{ .map = &.{} };
    for (&pairs, 0..) |*p, i| {
        if (i == max_depth) _ = try f.body("X", v);
        p[0] = .{ .key = "S", .val = v };
        v = .{ .map = p };
    }
    try testing.expectError(error.Param, f.body("X", v));
    try testing.expectEqualStrings("too deep", f.diag.what);
}

test "the forms of a timestamp" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const good = [_][4][]const u8{
        .{ "1796299200", "2026-12-03T12:00:00Z", "Thu, 03 Dec 2026 12:00:00 GMT", "1796299200" },
        .{ "2026-12-03T12:00:00.500Z", "2026-12-03T12:00:00Z", "Thu, 03 Dec 2026 12:00:00 GMT", "1796299200.5" },
        .{ "0", "1970-01-01T00:00:00Z", "Thu, 01 Jan 1970 00:00:00 GMT", "0" },
        .{ "-1.25", "1969-12-31T23:59:58Z", "Wed, 31 Dec 1969 23:59:58 GMT", "-1.25" },
        .{ "-0.5", "1969-12-31T23:59:59Z", "Wed, 31 Dec 1969 23:59:59 GMT", "-0.5" },
        .{ "2024-02-29T23:59:59.000000001Z", "2024-02-29T23:59:59Z", "Thu, 29 Feb 2024 23:59:59 GMT", "1709251199.000000001" },
        .{ "0001-01-01T00:00:00Z", "0001-01-01T00:00:00Z", "Mon, 01 Jan 0001 00:00:00 GMT", "-62135596800" },
        .{ "9999-12-31T23:59:59Z", "9999-12-31T23:59:59Z", "Fri, 31 Dec 9999 23:59:59 GMT", "253402300799" },
    };
    for (good) |g| {
        const time = Time.parse(g[0]).?;
        try testing.expectEqualStrings(g[1], try time.write(a, .iso));
        try testing.expectEqualStrings(g[2], try time.write(a, .http));
        try testing.expectEqualStrings(g[3], try time.write(a, .unix));
    }
    const bad = [_][]const u8{
        "",                     "Z",                               "-",                         "--1",
        "1.",                   ".5",                              "1.1234567890",              "1e9",
        "2026-02-29T00:00:00Z", "2026-13-01T00:00:00Z",            "2026-00-01T00:00:00Z",      "2026-01-00T00:00:00Z",
        "2026-01-01T24:00:00Z", "2026-01-01T00:60:00Z",            "2026-01-01T00:00:60Z",      "2026-01-01 00:00:00Z",
        "2026-01-01T00:00:00",  "2026-01-01T00:00:00.Z",           "2026-01-01T00:00:00+01:00", "0000-12-31T23:59:59Z",
        "253402300800",         "2026-01-01T00:00:00.1234567890Z", "9223372036854775807",       "-9223372036854775807",
    };
    for (bad) |b| try testing.expectEqual(null, Time.parse(b));
}

/// An allocator that refuses `resize` and `remap`, so the arena of a
/// `Fixture` never grows a buffer in place: each growth is one `alloc`.
/// Without it the number of allocations depends on the layout of the heap,
/// and `checkAllAllocationFailures` sees a count that changes from one run
/// to the next (`error.NondeterministicMemoryUsage`).
const NoResize = struct {
    child: std.mem.Allocator,

    fn allocator(m: *NoResize) std.mem.Allocator {
        return .{ .ptr = m, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = std.mem.Allocator.noRemap, .free = free } };
    }
    fn alloc(ctx: *anyopaque, len: usize, a: std.mem.Alignment, ra: usize) ?[*]u8 {
        const m: *NoResize = @ptrCast(@alignCast(ctx));
        return m.child.rawAlloc(len, a, ra);
    }
    fn resize(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) bool {
        return false;
    }
    fn free(ctx: *anyopaque, mem: []u8, a: std.mem.Alignment, ra: usize) void {
        const m: *NoResize = @ptrCast(@alignCast(ctx));
        m.child.rawFree(mem, a, ra);
    }
};

fn encodeAll(gpa: Allocator) !void {
    var nr: NoResize = .{ .child = gpa };
    const a = nr.allocator();
    var f = try Fixture.init(a, ec2_table);
    defer f.deinit();
    _ = try f.body("DescribeInstances", of(.{ .Filters = .{.{ .Name = "a b", .Values = .{"1"} }}, .MaxResults = "5" }));
    var q = try Fixture.init(a, query_table);
    defer q.deinit();
    _ = try q.body("ListThings", of(.{ .Names = .{"a"}, .Tags = .{ .k = "v" }, .Flat = .{"x"}, .When = "0", .Data = "hi" }));
}

fn decodeAll(gpa: Allocator) !void {
    var nr: NoResize = .{ .child = gpa };
    const a = nr.allocator();
    var f = try Fixture.init(a, query_table);
    defer f.deinit();
    _ = try f.read("ListThings", things_answer);
    _ = try decodeError(f.arena.allocator(), 400, "<x>");
}

test "every allocation failure" {
    try testing.checkAllAllocationFailures(testing.allocator, encodeAll, .{});
    try testing.checkAllAllocationFailures(testing.allocator, decodeAll, .{});
}
