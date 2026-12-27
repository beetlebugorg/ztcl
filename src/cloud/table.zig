//! The reader of a table `ztcl-cloud-table 1`.
//!
//! `load` reads the text one line at a time into temporary records. A
//! value is a positional word or the text after `=`. A value of `-` is
//! the empty string, except for the `in` and `out` of an operation,
//! where it is null. Each value decodes `%XX`. The reader copies the
//! values into the arena, so the table does not point into the text.
//! After the last line it resolves the shape names to indexes, checks
//! that the input and output of each operation are structures, checks the
//! names that one record has of another, and builds the table. The operations, shapes, pages, and waiters must
//! come sorted by name, so the lookups are binary searches.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Kind = enum { structure, list, map, string, integer, long, boolean, double, float, timestamp, blob };

pub const Loc = enum { body, header, headers, querystring, uri, statusCode };

pub const Member = struct {
    name: []const u8,
    shape: u32,
    in: []const u8,
    out: []const u8,
    loc: Loc,
    req: bool,
    flat: bool,
    attr: bool,
};

pub const Shape = struct {
    name: []const u8,
    kind: Kind,
    members: []const Member = &.{}, // structure
    payload: []const u8 = "", // structure: the member of the payload, or ""
    item: u32 = 0, // list
    item_name: []const u8 = "",
    key: u32 = 0, // map
    value: u32 = 0,
    key_name: []const u8 = "",
    value_name: []const u8 = "",
    flat: bool = false,
    ts: []const u8 = "",
};

pub const Op = struct {
    name: []const u8,
    method: []const u8,
    uri: []const u8,
    in: ?u32,
    out: ?u32,
    wrap: []const u8,
    root: []const u8,
    /// The request has no signature: `auth=none`.
    unsigned: bool = false,
};

pub const Page = struct {
    op: []const u8,
    in: []const u8,
    out: []const u8,
    limit: []const u8,
    /// The members with the lists: one or more.
    results: []const []const u8,
};

pub const Acceptor = struct {
    state: []const u8,
    matcher: []const u8,
    argument: []const u8,
    expected: []const u8,
};

pub const Waiter = struct {
    name: []const u8,
    op: []const u8,
    delay: u32,
    max: u32,
    acceptors: []const Acceptor,
};

pub const Service = struct {
    provider: []const u8,
    name: []const u8,
    protocol: []const u8,
    version: []const u8,
    prefix: []const u8,
    sign: []const u8,
    signname: []const u8,
    target: []const u8,
    json: []const u8,
    xmlns: []const u8,
};

pub const Table = struct {
    service: Service,
    ops: []const Op,
    shapes: []const Shape,
    pages: []const Page,
    waiters: []const Waiter,

    pub fn op(t: *const Table, name: []const u8) ?*const Op {
        const i = search(Op, "name", t.ops, name) orelse return null;
        return &t.ops[i];
    }

    pub fn shape(t: *const Table, i: u32) *const Shape {
        return &t.shapes[i];
    }

    pub fn shapeNamed(t: *const Table, name: []const u8) ?u32 {
        return findShape(t.shapes, name);
    }

    pub fn page(t: *const Table, op_name: []const u8) ?*const Page {
        const i = search(Page, "op", t.pages, op_name) orelse return null;
        return &t.pages[i];
    }

    pub fn waiter(t: *const Table, name: []const u8) ?*const Waiter {
        const i = search(Waiter, "name", t.waiters, name) orelse return null;
        return &t.waiters[i];
    }
};

pub const Diag = struct {
    line: u32 = 0,
    what: []const u8 = "",
};

const Error = error{ OutOfMemory, BadTable };

const max_shapes = 100_000;
const max_ops = 10_000;
const max_text = 64 << 20;

const Tokens = std.mem.SplitIterator(u8, .scalar);

const OpTmp = struct {
    name: []const u8,
    method: []const u8,
    uri: []const u8,
    in_name: ?[]const u8,
    out_name: ?[]const u8,
    wrap: []const u8,
    root: []const u8,
    unsigned: bool,
    line: u32,
};

const ShapeTmp = struct {
    name: []const u8,
    kind: Kind,
    payload: []const u8 = "",
    item_ref: []const u8 = "",
    item_name: []const u8 = "",
    key_ref: []const u8 = "",
    value_ref: []const u8 = "",
    key_name: []const u8 = "",
    value_name: []const u8 = "",
    flat: bool = false,
    ts: []const u8 = "",
    member_start: u32 = 0,
    member_count: u32 = 0,
    line: u32,
};

const MemberTmp = struct {
    name: []const u8,
    shape_ref: []const u8,
    in: []const u8,
    out: []const u8,
    loc: Loc,
    req: bool,
    flat: bool,
    attr: bool,
    line: u32,
};

const WaiterTmp = struct {
    name: []const u8,
    op: []const u8,
    delay: u32,
    max: u32,
    acceptor_start: u32 = 0,
    acceptor_count: u32 = 0,
    line: u32,
};

fn fail(diag: *Diag, line: u32, what: []const u8) Error {
    diag.line = line;
    diag.what = what;
    return error.BadTable;
}

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn isField(raw: []const u8) bool {
    return std.mem.indexOfScalar(u8, raw, '=') != null;
}

const Field = struct { key: []const u8, val: []const u8 };

fn splitField(raw: []const u8) ?Field {
    const at = std.mem.indexOfScalar(u8, raw, '=') orelse return null;
    return .{ .key = raw[0..at], .val = raw[at + 1 ..] };
}

fn hexDigit(c: u8) ?u8 {
    return switch (c) {
        '0'...'9' => c - '0',
        'a'...'f' => c - 'a' + 10,
        'A'...'F' => c - 'A' + 10,
        else => null,
    };
}

/// A copy of `raw` with each `%XX` decoded.
fn decode(a: Allocator, raw: []const u8, diag: *Diag, line: u32) Error![]const u8 {
    if (raw.len == 0) return "";
    const out = try a.alloc(u8, raw.len);
    var i: usize = 0;
    var n: usize = 0;
    while (i < raw.len) {
        if (raw[i] == '%') {
            if (i + 2 >= raw.len) return fail(diag, line, "bad escape");
            const hi = hexDigit(raw[i + 1]) orelse return fail(diag, line, "bad escape");
            const lo = hexDigit(raw[i + 2]) orelse return fail(diag, line, "bad escape");
            out[n] = (hi << 4) | lo;
            i += 3;
        } else {
            out[n] = raw[i];
            i += 1;
        }
        n += 1;
    }
    return out[0..n];
}

fn value(a: Allocator, raw: []const u8, diag: *Diag, line: u32) Error![]const u8 {
    if (eql(raw, "-")) return "";
    return decode(a, raw, diag, line);
}

/// A shape name of an operation: `-` is null.
fn shapeRef(a: Allocator, raw: []const u8, diag: *Diag, line: u32) Error!?[]const u8 {
    if (eql(raw, "-")) return null;
    return try decode(a, raw, diag, line);
}

fn parseLoc(text: []const u8) ?Loc {
    return std.meta.stringToEnum(Loc, text);
}

fn parseKind(text: []const u8) ?Kind {
    return std.meta.stringToEnum(Kind, text);
}

fn parseNumber(text: []const u8) ?u32 {
    if (text.len == 0) return null;
    var n: u64 = 0;
    for (text) |c| {
        if (c < '0' or c > '9') return null;
        n = n * 10 + (c - '0');
        if (n >= (@as(u64, 1) << 32)) return null;
    }
    return @intCast(n);
}

/// The index of the item with the field `field` equal to `name`. The
/// items come sorted by that field.
fn search(comptime T: type, comptime field: []const u8, items: []const T, name: []const u8) ?usize {
    var lo: usize = 0;
    var hi: usize = items.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        switch (std.mem.order(u8, @field(items[mid], field), name)) {
            .eq => return mid,
            .lt => lo = mid + 1,
            .gt => hi = mid,
        }
    }
    return null;
}

fn findShape(shapes: []const Shape, name: []const u8) ?u32 {
    return @intCast(search(Shape, "name", shapes, name) orelse return null);
}

fn parseOp(a: Allocator, it: *Tokens, line: u32, diag: *Diag) Error!OpTmp {
    const name_raw = it.next() orelse return fail(diag, line, "unknown record");
    if (name_raw.len == 0 or isField(name_raw)) return fail(diag, line, "unknown record");
    const method_raw = it.next() orelse return fail(diag, line, "unknown record");
    if (method_raw.len == 0 or isField(method_raw)) return fail(diag, line, "unknown record");
    const uri_raw = it.next() orelse return fail(diag, line, "unknown record");
    if (uri_raw.len == 0 or isField(uri_raw)) return fail(diag, line, "unknown record");
    var in_raw: ?[]const u8 = null;
    var out_raw: ?[]const u8 = null;
    var wrap_raw: ?[]const u8 = null;
    var root_raw: ?[]const u8 = null;
    var unsigned = false;
    while (it.next()) |tok| {
        const f = splitField(tok) orelse return fail(diag, line, "unknown field");
        if (f.key.len == 0) return fail(diag, line, "unknown field");
        if (eql(f.key, "in")) {
            if (in_raw != null) return fail(diag, line, "unknown field");
            in_raw = f.val;
        } else if (eql(f.key, "out")) {
            if (out_raw != null) return fail(diag, line, "unknown field");
            out_raw = f.val;
        } else if (eql(f.key, "wrap")) {
            if (wrap_raw != null) return fail(diag, line, "unknown field");
            wrap_raw = f.val;
        } else if (eql(f.key, "root")) {
            if (root_raw != null) return fail(diag, line, "unknown field");
            root_raw = f.val;
        } else if (eql(f.key, "auth")) {
            if (unsigned or !eql(f.val, "none")) return fail(diag, line, "unknown field");
            unsigned = true;
        } else return fail(diag, line, "unknown field");
    }
    if (in_raw == null or out_raw == null or wrap_raw == null) return fail(diag, line, "unknown record");
    return .{
        .name = try value(a, name_raw, diag, line),
        .method = try value(a, method_raw, diag, line),
        .uri = try value(a, uri_raw, diag, line),
        .in_name = try shapeRef(a, in_raw.?, diag, line),
        .out_name = try shapeRef(a, out_raw.?, diag, line),
        .wrap = try value(a, wrap_raw.?, diag, line),
        .root = if (root_raw) |raw| try value(a, raw, diag, line) else "",
        .unsigned = unsigned,
        .line = line,
    };
}

fn parseShape(a: Allocator, it: *Tokens, line: u32, diag: *Diag) Error!ShapeTmp {
    const name_raw = it.next() orelse return fail(diag, line, "unknown record");
    if (name_raw.len == 0 or isField(name_raw)) return fail(diag, line, "unknown record");
    const kind_raw = it.next() orelse return fail(diag, line, "unknown record");
    if (kind_raw.len == 0 or isField(kind_raw)) return fail(diag, line, "unknown record");
    const name = try value(a, name_raw, diag, line);
    if (eql(kind_raw, "structure")) {
        var payload: []const u8 = "";
        var have_payload = false;
        while (it.next()) |tok| {
            const f = splitField(tok) orelse return fail(diag, line, "unknown field");
            if (f.key.len != 0 and eql(f.key, "payload") and !have_payload) {
                payload = try value(a, f.val, diag, line);
                have_payload = true;
            } else return fail(diag, line, "unknown field");
        }
        return .{ .name = name, .kind = .structure, .payload = payload, .line = line };
    }
    if (eql(kind_raw, "list")) {
        const item_raw = it.next() orelse return fail(diag, line, "unknown record");
        if (item_raw.len == 0 or isField(item_raw)) return fail(diag, line, "unknown record");
        var item_name: []const u8 = "";
        var have_m = false;
        var flat = false;
        while (it.next()) |tok| {
            if (splitField(tok)) |f| {
                if (f.key.len != 0 and eql(f.key, "m") and !have_m) {
                    item_name = try value(a, f.val, diag, line);
                    have_m = true;
                } else return fail(diag, line, "unknown field");
            } else {
                if (eql(tok, "flat") and !flat) flat = true else return fail(diag, line, "unknown field");
            }
        }
        return .{
            .name = name,
            .kind = .list,
            .item_ref = try value(a, item_raw, diag, line),
            .item_name = item_name,
            .flat = flat,
            .line = line,
        };
    }
    if (eql(kind_raw, "map")) {
        const key_raw = it.next() orelse return fail(diag, line, "unknown record");
        if (key_raw.len == 0 or isField(key_raw)) return fail(diag, line, "unknown record");
        const value_raw = it.next() orelse return fail(diag, line, "unknown record");
        if (value_raw.len == 0 or isField(value_raw)) return fail(diag, line, "unknown record");
        var key_name: []const u8 = "";
        var value_name: []const u8 = "";
        var have_k = false;
        var have_v = false;
        var flat = false;
        while (it.next()) |tok| {
            if (splitField(tok)) |f| {
                if (f.key.len != 0 and eql(f.key, "k") and !have_k) {
                    key_name = try value(a, f.val, diag, line);
                    have_k = true;
                } else if (f.key.len != 0 and eql(f.key, "v") and !have_v) {
                    value_name = try value(a, f.val, diag, line);
                    have_v = true;
                } else return fail(diag, line, "unknown field");
            } else {
                if (eql(tok, "flat") and !flat) flat = true else return fail(diag, line, "unknown field");
            }
        }
        return .{
            .name = name,
            .kind = .map,
            .key_ref = try value(a, key_raw, diag, line),
            .value_ref = try value(a, value_raw, diag, line),
            .key_name = key_name,
            .value_name = value_name,
            .flat = flat,
            .line = line,
        };
    }
    const kind = parseKind(kind_raw) orelse return fail(diag, line, "unknown record");
    var ts: []const u8 = "";
    var have_ts = false;
    while (it.next()) |tok| {
        const f = splitField(tok) orelse return fail(diag, line, "unknown field");
        if (f.key.len != 0 and eql(f.key, "ts") and !have_ts) {
            ts = try value(a, f.val, diag, line);
            have_ts = true;
            for ([_][]const u8{ "iso8601", "rfc822", "unixTimestamp" }) |form| {
                if (eql(ts, form)) break;
            } else return fail(diag, line, "unknown time form");
        } else return fail(diag, line, "unknown field");
    }
    return .{ .name = name, .kind = kind, .ts = ts, .line = line };
}

fn parseMember(a: Allocator, it: *Tokens, line: u32, diag: *Diag) Error!MemberTmp {
    const name_raw = it.next() orelse return fail(diag, line, "unknown record");
    if (name_raw.len == 0 or isField(name_raw)) return fail(diag, line, "unknown record");
    const shape_raw = it.next() orelse return fail(diag, line, "unknown record");
    if (shape_raw.len == 0 or isField(shape_raw)) return fail(diag, line, "unknown record");
    var in_raw: ?[]const u8 = null;
    var out_raw: ?[]const u8 = null;
    var loc: Loc = .body;
    var have_loc = false;
    var req = false;
    var flat = false;
    var attr = false;
    while (it.next()) |tok| {
        if (splitField(tok)) |f| {
            if (f.key.len == 0) return fail(diag, line, "unknown field");
            if (eql(f.key, "in")) {
                if (in_raw != null) return fail(diag, line, "unknown field");
                in_raw = f.val;
            } else if (eql(f.key, "out")) {
                if (out_raw != null) return fail(diag, line, "unknown field");
                out_raw = f.val;
            } else if (eql(f.key, "loc")) {
                if (have_loc) return fail(diag, line, "unknown field");
                const text = try value(a, f.val, diag, line);
                loc = parseLoc(text) orelse return fail(diag, line, "unknown field");
                have_loc = true;
            } else return fail(diag, line, "unknown field");
        } else {
            if (eql(tok, "req")) {
                if (req) return fail(diag, line, "unknown field");
                req = true;
            } else if (eql(tok, "flat")) {
                if (flat) return fail(diag, line, "unknown field");
                flat = true;
            } else if (eql(tok, "attr")) {
                if (attr) return fail(diag, line, "unknown field");
                attr = true;
            } else return fail(diag, line, "unknown field");
        }
    }
    const name = try value(a, name_raw, diag, line);
    return .{
        .name = name,
        .shape_ref = try value(a, shape_raw, diag, line),
        .in = if (in_raw) |raw| try value(a, raw, diag, line) else name,
        .out = if (out_raw) |raw| try value(a, raw, diag, line) else name,
        .loc = loc,
        .req = req,
        .flat = flat,
        .attr = attr,
        .line = line,
    };
}

fn parsePage(a: Allocator, it: *Tokens, line: u32, diag: *Diag) Error!Page {
    const name_raw = it.next() orelse return fail(diag, line, "unknown record");
    if (name_raw.len == 0 or isField(name_raw)) return fail(diag, line, "unknown record");
    var in_raw: ?[]const u8 = null;
    var out_raw: ?[]const u8 = null;
    var limit_raw: ?[]const u8 = null;
    var result_raw: ?[]const u8 = null;
    while (it.next()) |tok| {
        const f = splitField(tok) orelse return fail(diag, line, "unknown field");
        if (f.key.len == 0) return fail(diag, line, "unknown field");
        if (eql(f.key, "in")) {
            if (in_raw != null) return fail(diag, line, "unknown field");
            in_raw = f.val;
        } else if (eql(f.key, "out")) {
            if (out_raw != null) return fail(diag, line, "unknown field");
            out_raw = f.val;
        } else if (eql(f.key, "limit")) {
            if (limit_raw != null) return fail(diag, line, "unknown field");
            limit_raw = f.val;
        } else if (eql(f.key, "result")) {
            if (result_raw != null) return fail(diag, line, "unknown field");
            result_raw = f.val;
        } else return fail(diag, line, "unknown field");
    }
    if (in_raw == null or out_raw == null or limit_raw == null or result_raw == null)
        return fail(diag, line, "unknown record");
    // A comma is between two results, and no member name has one.
    var results: std.ArrayList([]const u8) = .empty;
    var items = std.mem.splitScalar(u8, result_raw.?, ',');
    while (items.next()) |item| try results.append(a, try value(a, item, diag, line));
    return .{
        .op = try value(a, name_raw, diag, line),
        .in = try value(a, in_raw.?, diag, line),
        .out = try value(a, out_raw.?, diag, line),
        .limit = try value(a, limit_raw.?, diag, line),
        .results = results.items,
    };
}

fn parseWait(a: Allocator, it: *Tokens, line: u32, diag: *Diag) Error!WaiterTmp {
    const name_raw = it.next() orelse return fail(diag, line, "unknown record");
    if (name_raw.len == 0 or isField(name_raw)) return fail(diag, line, "unknown record");
    var op_raw: ?[]const u8 = null;
    var delay_raw: ?[]const u8 = null;
    var max_raw: ?[]const u8 = null;
    while (it.next()) |tok| {
        const f = splitField(tok) orelse return fail(diag, line, "unknown field");
        if (f.key.len == 0) return fail(diag, line, "unknown field");
        if (eql(f.key, "op")) {
            if (op_raw != null) return fail(diag, line, "unknown field");
            op_raw = f.val;
        } else if (eql(f.key, "delay")) {
            if (delay_raw != null) return fail(diag, line, "unknown field");
            delay_raw = f.val;
        } else if (eql(f.key, "max")) {
            if (max_raw != null) return fail(diag, line, "unknown field");
            max_raw = f.val;
        } else return fail(diag, line, "unknown field");
    }
    if (op_raw == null or delay_raw == null or max_raw == null) return fail(diag, line, "unknown record");
    const delay_text = try value(a, delay_raw.?, diag, line);
    const max_value = try value(a, max_raw.?, diag, line);
    const delay = parseNumber(delay_text) orelse return fail(diag, line, "bad number");
    const max = parseNumber(max_value) orelse return fail(diag, line, "bad number");
    // A waiter with no pause or no try cannot wait.
    if (delay == 0 or max == 0) return fail(diag, line, "bad number");
    return .{
        .name = try value(a, name_raw, diag, line),
        .op = try value(a, op_raw.?, diag, line),
        .delay = delay,
        .max = max,
        .line = line,
    };
}

/// The characters of a header name: RFC 9110, section 5.6.2.
pub fn isTokenChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or std.mem.indexOfScalar(u8, "!#$%&'*+-.^_`|~", c) != null;
}

/// A method such as `GET`. It goes on the request line as it is.
fn validMethod(method: []const u8) bool {
    for (method) |c| if (c < 'A' or c > 'Z') return false;
    return method.len > 0;
}

/// True for the characters of a host name, such as `runtime.lex`.
fn validPrefix(prefix: []const u8) bool {
    var labels = std.mem.splitScalar(u8, prefix, '.');
    while (labels.next()) |x| {
        if (x.len == 0 or x[0] == '-' or x[x.len - 1] == '-') return false;
        for (x) |c| if (!std.ascii.isLower(c) and !std.ascii.isDigit(c) and c != '-') return false;
    }
    return true;
}

/// True for text that goes in a header or in the scope of a signature.
fn validWord(word: []const u8) bool {
    for (word) |c| if (!std.ascii.isAlphanumeric(c) and std.mem.indexOfScalar(u8, "._-", c) == null) return false;
    return true;
}

/// True for the name of an element or an attribute.
fn validXmlName(name: []const u8) bool {
    for (name, 0..) |c, i| {
        const start = std.ascii.isAlphabetic(c) or c == '_';
        if (!start and (i == 0 or (!std.ascii.isDigit(c) and std.mem.indexOfScalar(u8, ".:-", c) == null))) return false;
    }
    return true;
}

fn isScalar(kind: Kind) bool {
    return kind != .structure and kind != .list and kind != .map;
}

/// True when a member can be at its place: a scalar in the path, or a map in
/// a group of headers.
fn validPlace(shapes: []const Shape, m: *const Member) bool {
    const s = &shapes[m.shape];
    const item = switch (s.kind) {
        .list => shapes[s.item].kind,
        .map => shapes[s.value].kind,
        else => s.kind,
    };
    return switch (m.loc) {
        .body => true,
        .uri => isScalar(s.kind),
        .statusCode => s.kind == .integer or s.kind == .long,
        .header => s.kind != .map and isScalar(item),
        .headers => s.kind == .map and isScalar(item),
        .querystring => isScalar(item) or
            (s.kind == .map and item == .list and isScalar(shapes[shapes[s.value].item].kind)),
    };
}

fn hasMember(shapes: []const Shape, index: ?u32, name: []const u8) bool {
    const i = index orelse return false;
    for (shapes[i].members) |m| if (eql(m.name, name)) return true;
    return false;
}

/// A path that starts with `/`, with an optional query. Each `{NAME}` or
/// `{NAME+}` of the path is a member of `input` with `loc=uri`, and each such
/// member is in the path. A client can change a path with an empty segment,
/// a dot segment, or a `%`, so the path has none.
fn validUri(uri: []const u8, input: ?*const Shape) bool {
    if (!std.mem.startsWith(u8, uri, "/")) return false;
    for (uri) |c| if (c <= ' ' or c >= 0x7f or c == '#') return false;
    const query = std.mem.indexOfScalar(u8, uri, '?') orelse uri.len;
    if (std.mem.indexOfAny(u8, uri[query..], "{}") != null) return false;
    var rest = uri[0..query];
    while (std.mem.indexOfAny(u8, rest, "{}")) |open| {
        if (rest[open] == '}') return false;
        const close = std.mem.indexOfAnyPos(u8, rest, open + 1, "{}") orelse return false;
        if (rest[close] != '}') return false;
        const text = rest[open + 1 .. close];
        const name = if (std.mem.endsWith(u8, text, "+")) text[0 .. text.len - 1] else text;
        const s = input orelse return false;
        for (s.members) |m| {
            if (m.loc == .uri and eql(m.in, name)) break;
        } else return false;
        rest = rest[close + 1 ..];
    }
    const path = uri[0..query];
    if (std.mem.indexOfScalar(u8, path, '%') != null or std.mem.indexOf(u8, path, "//") != null) return false;
    var segments = std.mem.splitScalar(u8, path, '/');
    while (segments.next()) |x| if (eql(x, ".") or eql(x, "..")) return false;
    if (input) |s| for (s.members) |m| if (m.loc == .uri) {
        var labels = std.mem.splitScalar(u8, path, '{');
        _ = labels.next();
        while (labels.next()) |x| {
            const text = x[0..std.mem.indexOfScalar(u8, x, '}').?];
            if (eql(std.mem.trimEnd(u8, text, "+"), m.in)) break;
        } else return false;
    };
    return true;
}

fn parseAcceptor(a: Allocator, it: *Tokens, line: u32, diag: *Diag) Error!Acceptor {
    const state_raw = it.next() orelse return fail(diag, line, "unknown record");
    if (state_raw.len == 0 or isField(state_raw)) return fail(diag, line, "unknown record");
    const matcher_raw = it.next() orelse return fail(diag, line, "unknown record");
    if (matcher_raw.len == 0 or isField(matcher_raw)) return fail(diag, line, "unknown record");
    const argument_raw = it.next() orelse return fail(diag, line, "unknown record");
    if (argument_raw.len == 0 or isField(argument_raw)) return fail(diag, line, "unknown record");
    const expected_raw = it.next() orelse return fail(diag, line, "unknown record");
    if (expected_raw.len == 0 or isField(expected_raw)) return fail(diag, line, "unknown record");
    if (it.next() != null) return fail(diag, line, "unknown record");
    return .{
        .state = try value(a, state_raw, diag, line),
        .matcher = try value(a, matcher_raw, diag, line),
        .argument = try value(a, argument_raw, diag, line),
        .expected = try value(a, expected_raw, diag, line),
    };
}

pub fn load(arena: Allocator, text: []const u8, diag: *Diag) error{ OutOfMemory, BadTable }!Table {
    diag.* = .{};
    if (text.len > max_text) {
        var line: u32 = 1;
        for (text[0..max_text]) |c| {
            if (c == '\n') line += 1;
        }
        return fail(diag, line, "too large");
    }

    var ops: std.ArrayListUnmanaged(OpTmp) = .empty;
    var shapes: std.ArrayListUnmanaged(ShapeTmp) = .empty;
    var members: std.ArrayListUnmanaged(MemberTmp) = .empty;
    var pages: std.ArrayListUnmanaged(Page) = .empty;
    var page_lines: std.ArrayListUnmanaged(u32) = .empty;
    var member_names: std.StringHashMapUnmanaged(void) = .empty;
    var waiters: std.ArrayListUnmanaged(WaiterTmp) = .empty;
    var acceptors: std.ArrayListUnmanaged(Acceptor) = .empty;
    var service: Service = undefined;
    var provider: []const u8 = "";
    var have_provider = false;
    var have_service = false;
    var last_shape: ?u32 = null;
    var last_wait: ?u32 = null;
    var prev_op: ?[]const u8 = null;
    var prev_shape: ?[]const u8 = null;
    var prev_page: ?[]const u8 = null;
    var prev_wait: ?[]const u8 = null;

    // One final newline ends the last record; it does not add an empty
    // line. Any other empty line is a record of its own.
    const body = if (text.len > 0 and text[text.len - 1] == '\n') text[0 .. text.len - 1] else text;
    var lines = std.mem.splitScalar(u8, body, '\n');
    var line_no: u32 = 0;
    while (lines.next()) |line| {
        line_no += 1;
        if (line_no == 1) {
            if (!eql(line, "ztcl-cloud-table 1")) return fail(diag, 1, "not a table of version 1");
            continue;
        }
        if (line_no == 2) {
            var it = std.mem.splitScalar(u8, line, ' ');
            const word = it.next().?;
            if (!eql(word, "provider")) return fail(diag, 2, "no provider");
            const name_raw = it.next() orelse return fail(diag, 2, "no provider");
            if (name_raw.len == 0 or isField(name_raw)) return fail(diag, 2, "no provider");
            if (it.next() != null) return fail(diag, 2, "no provider");
            provider = try value(arena, name_raw, diag, 2);
            have_provider = true;
            continue;
        }
        if (line_no == 3) {
            var it = std.mem.splitScalar(u8, line, ' ');
            const word = it.next().?;
            if (!eql(word, "service")) return fail(diag, 3, "no service");
            const name_raw = it.next() orelse return fail(diag, 3, "no service");
            if (name_raw.len == 0 or isField(name_raw)) return fail(diag, 3, "no service");
            var protocol: ?[]const u8 = null;
            var version: ?[]const u8 = null;
            var prefix: ?[]const u8 = null;
            var sign: ?[]const u8 = null;
            var signname: ?[]const u8 = null;
            var target: ?[]const u8 = null;
            var json: ?[]const u8 = null;
            var xmlns: ?[]const u8 = null;
            while (it.next()) |tok| {
                const f = splitField(tok) orelse return fail(diag, 3, "unknown field");
                if (f.key.len == 0) return fail(diag, 3, "unknown field");
                if (eql(f.key, "protocol")) {
                    if (protocol != null) return fail(diag, 3, "unknown field");
                    protocol = try value(arena, f.val, diag, 3);
                } else if (eql(f.key, "version")) {
                    if (version != null) return fail(diag, 3, "unknown field");
                    version = try value(arena, f.val, diag, 3);
                } else if (eql(f.key, "prefix")) {
                    if (prefix != null) return fail(diag, 3, "unknown field");
                    prefix = try value(arena, f.val, diag, 3);
                } else if (eql(f.key, "sign")) {
                    if (sign != null) return fail(diag, 3, "unknown field");
                    sign = try value(arena, f.val, diag, 3);
                } else if (eql(f.key, "signname")) {
                    if (signname != null) return fail(diag, 3, "unknown field");
                    signname = try value(arena, f.val, diag, 3);
                } else if (eql(f.key, "target")) {
                    if (target != null) return fail(diag, 3, "unknown field");
                    target = try value(arena, f.val, diag, 3);
                } else if (eql(f.key, "json")) {
                    if (json != null) return fail(diag, 3, "unknown field");
                    json = try value(arena, f.val, diag, 3);
                } else if (eql(f.key, "xmlns")) {
                    if (xmlns != null) return fail(diag, 3, "unknown field");
                    xmlns = try value(arena, f.val, diag, 3);
                } else return fail(diag, 3, "unknown field");
            }
            if (protocol == null or version == null or prefix == null or sign == null or
                signname == null or target == null or json == null or xmlns == null)
                return fail(diag, 3, "no service");
            service = .{
                .provider = provider,
                .name = try value(arena, name_raw, diag, 3),
                .protocol = protocol.?,
                .version = version.?,
                .prefix = prefix.?,
                .sign = sign.?,
                .signname = signname.?,
                .target = target.?,
                .json = json.?,
                .xmlns = xmlns.?,
            };
            have_service = true;
            const s = &service;
            for ([_][]const u8{ "ec2", "query", "json", "rest-json", "rest-xml" }) |p| {
                if (eql(s.protocol, p)) break;
            } else return fail(diag, 3, "unknown protocol");
            if (!eql(s.sign, "v4")) return fail(diag, 3, "unknown signature");
            if (!validPrefix(s.prefix)) return fail(diag, 3, "bad prefix");
            for ([_][]const u8{ s.signname, s.target, s.json, s.version }) |text_word| {
                if (!validWord(text_word)) return fail(diag, 3, "bad word");
            }
            if (s.signname.len == 0) return fail(diag, 3, "bad word");
            continue;
        }

        var it = std.mem.splitScalar(u8, line, ' ');
        const word = it.next().?;
        if (word.len == 0) return fail(diag, line_no, "unknown record");
        if (eql(word, "op")) {
            const o = try parseOp(arena, &it, line_no, diag);
            if (prev_op) |prev| switch (std.mem.order(u8, prev, o.name)) {
                .gt => return fail(diag, line_no, "not sorted"),
                .eq => return fail(diag, line_no, "duplicate name"),
                .lt => {},
            };
            if (ops.items.len >= max_ops) return fail(diag, line_no, "too large");
            try ops.append(arena, o);
            prev_op = o.name;
        } else if (eql(word, "shape")) {
            var s = try parseShape(arena, &it, line_no, diag);
            if (prev_shape) |prev| switch (std.mem.order(u8, prev, s.name)) {
                .gt => return fail(diag, line_no, "not sorted"),
                .eq => return fail(diag, line_no, "duplicate name"),
                .lt => {},
            };
            if (shapes.items.len >= max_shapes) return fail(diag, line_no, "too large");
            s.member_start = @intCast(members.items.len);
            try shapes.append(arena, s);
            last_shape = @intCast(shapes.items.len - 1);
            prev_shape = s.name;
            member_names.clearRetainingCapacity();
        } else if (eql(word, "m")) {
            const si = last_shape orelse return fail(diag, line_no, "member outside a structure");
            if (shapes.items[si].kind != .structure) return fail(diag, line_no, "member outside a structure");
            const m = try parseMember(arena, &it, line_no, diag);
            if ((try member_names.getOrPut(arena, m.name)).found_existing) return fail(diag, line_no, "duplicate name");
            try members.append(arena, m);
            shapes.items[si].member_count += 1;
        } else if (eql(word, "page")) {
            const p = try parsePage(arena, &it, line_no, diag);
            if (prev_page) |prev| switch (std.mem.order(u8, prev, p.op)) {
                .gt => return fail(diag, line_no, "not sorted"),
                .eq => return fail(diag, line_no, "duplicate name"),
                .lt => {},
            };
            try pages.append(arena, p);
            try page_lines.append(arena, line_no);
            prev_page = p.op;
        } else if (eql(word, "wait")) {
            var w = try parseWait(arena, &it, line_no, diag);
            if (prev_wait) |prev| switch (std.mem.order(u8, prev, w.name)) {
                .gt => return fail(diag, line_no, "not sorted"),
                .eq => return fail(diag, line_no, "duplicate name"),
                .lt => {},
            };
            w.acceptor_start = @intCast(acceptors.items.len);
            try waiters.append(arena, w);
            last_wait = @intCast(waiters.items.len - 1);
            prev_wait = w.name;
        } else if (eql(word, "a")) {
            const wi = last_wait orelse return fail(diag, line_no, "unknown record");
            const ac = try parseAcceptor(arena, &it, line_no, diag);
            for ([_][]const u8{ "success", "failure", "retry" }) |state| {
                if (eql(ac.state, state)) break;
            } else return fail(diag, line_no, "unknown state");
            for ([_][]const u8{ "path", "pathAll", "pathAny", "status", "error" }) |matcher| {
                if (eql(ac.matcher, matcher)) break;
            } else return fail(diag, line_no, "unknown matcher");
            try acceptors.append(arena, ac);
            waiters.items[wi].acceptor_count += 1;
        } else return fail(diag, line_no, "unknown record");
    }
    if (!have_provider) return fail(diag, 2, "no provider");
    if (!have_service) return fail(diag, 3, "no service");

    const shape_out = try arena.alloc(Shape, shapes.items.len);
    for (shapes.items, 0..) |s, i| {
        shape_out[i] = .{
            .name = s.name,
            .kind = s.kind,
            .payload = s.payload,
            .item_name = s.item_name,
            .key_name = s.key_name,
            .value_name = s.value_name,
            .flat = s.flat,
            .ts = s.ts,
        };
    }
    for (shapes.items, 0..) |s, i| {
        switch (s.kind) {
            .list => shape_out[i].item = findShape(shape_out, s.item_ref) orelse
                return fail(diag, s.line, "unknown shape"),
            .map => {
                shape_out[i].key = findShape(shape_out, s.key_ref) orelse
                    return fail(diag, s.line, "unknown shape");
                shape_out[i].value = findShape(shape_out, s.value_ref) orelse
                    return fail(diag, s.line, "unknown shape");
                if (!isScalar(shape_out[shape_out[i].key].kind)) return fail(diag, s.line, "bad kind");
            },
            else => {},
        }
    }
    const member_out = try arena.alloc(Member, members.items.len);
    for (members.items, 0..) |m, i| {
        const si = findShape(shape_out, m.shape_ref) orelse return fail(diag, m.line, "unknown shape");
        member_out[i] = .{
            .name = m.name,
            .shape = si,
            .in = m.in,
            .out = m.out,
            .loc = m.loc,
            .req = m.req,
            .flat = m.flat,
            .attr = m.attr,
        };
    }
    // In a protocol with XML, a name is that of an element.
    const is_xml = !std.mem.endsWith(u8, service.protocol, "json");
    if (is_xml) for (shape_out, shapes.items) |*s, tmp| {
        for ([_][]const u8{ s.item_name, s.key_name, s.value_name }) |name|
            if (!validXmlName(name)) return fail(diag, tmp.line, "bad name");
    };
    var wire_names: std.StringHashMapUnmanaged(void) = .empty;
    for (shapes.items) |s| {
        // Two members with one name at one place overwrite each other.
        wire_names.clearRetainingCapacity();
        const end = s.member_start + s.member_count;
        for (member_out[s.member_start..end], members.items[s.member_start..end]) |*m, tmp| {
            if (!validPlace(shape_out, m)) return fail(diag, tmp.line, "bad kind");
            if (m.loc == .statusCode) continue;
            const is_header = m.loc == .header or m.loc == .headers;
            for ([_][]const u8{ m.in, m.out }, [_][]const u8{ "in", "out" }) |name, side| {
                // A group of headers can have an empty prefix.
                if (name.len == 0 and m.loc != .headers) return fail(diag, tmp.line, "bad name");
                if (is_header) for (name) |c| {
                    if (!isTokenChar(c)) return fail(diag, tmp.line, "bad name");
                };
                if (is_xml and m.loc == .body and !validXmlName(name)) return fail(diag, tmp.line, "bad name");
                const key = try std.fmt.allocPrint(arena, "{s} {t} {s}", .{ side, m.loc, name });
                // The name of a header has no case.
                if (is_header) for (key) |*c| {
                    c.* = std.ascii.toLower(c.*);
                };
                if ((try wire_names.getOrPut(arena, key)).found_existing) return fail(diag, tmp.line, "duplicate name");
            }
        }
    }
    for (shapes.items, 0..) |s, i| {
        if (s.kind == .structure)
            shape_out[i].members = member_out[s.member_start .. s.member_start + s.member_count];
        if (s.payload.len > 0) {
            for (shape_out[i].members) |m| {
                if (eql(m.name, s.payload)) break;
            } else return fail(diag, s.line, "unknown member");
        }
    }
    const op_out = try arena.alloc(Op, ops.items.len);
    for (ops.items, 0..) |o, i| {
        var in_index: ?u32 = null;
        var out_index: ?u32 = null;
        if (o.in_name) |name| {
            const si = findShape(shape_out, name) orelse return fail(diag, o.line, "unknown shape");
            if (shape_out[si].kind != .structure) return fail(diag, o.line, "not a structure");
            in_index = si;
        }
        if (o.out_name) |name| {
            const si = findShape(shape_out, name) orelse return fail(diag, o.line, "unknown shape");
            if (shape_out[si].kind != .structure) return fail(diag, o.line, "not a structure");
            out_index = si;
        }
        if (o.name.len == 0 or !validWord(o.name)) return fail(diag, o.line, "bad name");
        if (is_xml and (!validXmlName(o.root) or !validXmlName(o.wrap))) return fail(diag, o.line, "bad name");
        if (!validMethod(o.method)) return fail(diag, o.line, "bad method");
        if (!validUri(o.uri, if (in_index) |si| &shape_out[si] else null)) return fail(diag, o.line, "bad URI");
        op_out[i] = .{
            .name = o.name,
            .method = o.method,
            .uri = o.uri,
            .in = in_index,
            .out = out_index,
            .wrap = o.wrap,
            .root = o.root,
            .unsigned = o.unsigned,
        };
    }
    const waiter_out = try arena.alloc(Waiter, waiters.items.len);
    for (waiters.items, 0..) |w, i| {
        waiter_out[i] = .{
            .name = w.name,
            .op = w.op,
            .delay = w.delay,
            .max = w.max,
            .acceptors = acceptors.items[w.acceptor_start .. w.acceptor_start + w.acceptor_count],
        };
    }
    const t: Table = .{
        .service = service,
        .ops = op_out,
        .shapes = shape_out,
        .pages = pages.items,
        .waiters = waiter_out,
    };
    for (t.pages, page_lines.items) |p, line| {
        const o = t.op(p.op) orelse return fail(diag, line, "unknown operation");
        const known = hasMember(t.shapes, o.in, p.in) and hasMember(t.shapes, o.out, p.out) and
            (p.limit.len == 0 or hasMember(t.shapes, o.in, p.limit));
        if (!known) return fail(diag, line, "unknown member");
        for (p.results) |name| if (!hasMember(t.shapes, o.out, name)) return fail(diag, line, "unknown member");
    }
    for (waiters.items) |w| if (t.op(w.op) == null) return fail(diag, w.line, "unknown operation");
    return t;
}

const ec2_fixture = @embedFile("testdata/ec2-fixture.tbl");

const head = "ztcl-cloud-table 1\n" ++
    "provider aws\n" ++
    "service ec2 protocol=ec2 version=2016-11-15 prefix=ec2 sign=v4 signname=ec2 target=- json=- xmlns=-\n";

fn expectBad(text: []const u8, line: u32, what: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: Diag = .{};
    try std.testing.expectError(error.BadTable, load(arena.allocator(), text, &diag));
    try std.testing.expectEqual(line, diag.line);
    try std.testing.expectEqualStrings(what, diag.what);
}

fn findMember(s: *const Shape, name: []const u8) ?*const Member {
    for (s.members) |*m| {
        if (eql(m.name, name)) return m;
    }
    return null;
}

fn loadFixture(a: Allocator) !Table {
    var diag: Diag = .{};
    return load(a, ec2_fixture, &diag);
}

test "the fixture loads" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const t = try loadFixture(arena.allocator());
    try std.testing.expectEqualStrings("aws", t.service.provider);
    try std.testing.expectEqualStrings("ec2", t.service.protocol);
    try std.testing.expectEqualStrings("", t.service.target);
    try std.testing.expectEqual(2, t.ops.len);
    try std.testing.expectEqual(23, t.shapes.len);
    try std.testing.expectEqual(1, t.pages.len);
    try std.testing.expectEqual(2, t.waiters.len);
}

test "the input of DescribeInstances" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const t = try loadFixture(arena.allocator());
    const o = t.op("DescribeInstances").?;
    const input = t.shape(o.in.?);
    try std.testing.expectEqualStrings("DescribeInstancesRequest", input.name);
    const filters = findMember(input, "Filters").?;
    try std.testing.expectEqualStrings("Filter", filters.in);
    try std.testing.expectEqualStrings("Filter", filters.out);
    const list = t.shape(filters.shape);
    try std.testing.expectEqual(Kind.list, list.kind);
    const item = t.shape(list.item);
    try std.testing.expectEqual(Kind.structure, item.kind);
    try std.testing.expectEqualStrings("Filter", item.name);
}

test "required and renamed members" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const t = try loadFixture(arena.allocator());
    const term = t.shape(t.shapeNamed("TerminateInstancesRequest").?);
    try std.testing.expect(findMember(term, "InstanceIds").?.req);
    const desc = t.shape(t.shapeNamed("DescribeInstancesRequest").?);
    const max_results = findMember(desc, "MaxResults").?;
    try std.testing.expectEqualStrings("MaxResults", max_results.in);
    try std.testing.expectEqualStrings("maxResults", max_results.out);
}

test "the page of DescribeInstances" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const t = try loadFixture(arena.allocator());
    const p = t.page("DescribeInstances").?;
    try std.testing.expectEqualStrings("NextToken", p.in);
    try std.testing.expectEqualStrings("MaxResults", p.limit);
    try std.testing.expectEqual(1, p.results.len);
    try std.testing.expectEqualStrings("Reservations", p.results[0]);
}

test "the waiter InstanceRunning" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const t = try loadFixture(arena.allocator());
    const w = t.waiter("InstanceRunning").?;
    try std.testing.expectEqual(3, w.acceptors.len);
    try std.testing.expectEqualStrings("error", w.acceptors[2].matcher);
    try std.testing.expectEqualStrings("", w.acceptors[2].argument);
    try std.testing.expectEqualStrings("InvalidInstanceID.NotFound", w.acceptors[2].expected);
}

test "unknown operation and shape" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const t = try loadFixture(arena.allocator());
    try std.testing.expect(t.op("Nope") == null);
    try std.testing.expect(t.shapeNamed("Nope") == null);
}

test "percent decoding" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: Diag = .{};
    const t = try load(arena.allocator(), head ++ "op X POST / in=- out=- wrap=- root=-\nshape S structure\nm A%20B%3d T in=a out=a\nshape T string\n", &diag);
    try std.testing.expectEqualStrings("A B=", t.shapes[0].members[0].name);
}

test "an escaped value has UTF-8 text, and = in a URI" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: Diag = .{};
    const t = try load(arena.allocator(), head ++ "op X GET /a?b%3D%26%22%25 in=S out=- wrap=-\nshape S structure payload=%C3%A9\nm %C3%A9 T in=e out=e\nshape T string\n", &diag);
    try std.testing.expectEqualStrings("/a?b=&\"%", t.ops[0].uri);
    try std.testing.expectEqualStrings("\u{e9}", t.shapes[0].payload);
    try expectBad(head ++ "op X GET /a?b=c in=- out=- wrap=-\n", 4, "unknown record");
}

test "every prefix of the fixture gives an error or a table" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var i: usize = 0;
    while (i <= ec2_fixture.len) : (i += 1) {
        var diag: Diag = .{};
        if (load(arena.allocator(), ec2_fixture[0..i], &diag)) |_| {
            // A prefix at a record boundary can be a valid table.
        } else |err| {
            try std.testing.expect(err == error.BadTable);
        }
    }
}

fn loadFixtureWithAllocator(a: Allocator) !void {
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    var diag: Diag = .{};
    const t = try load(arena.allocator(), ec2_fixture, &diag);
    if (t.ops.len != 2 or t.shapes.len != 23) return error.BadTable;
}

test "the fixture with every allocation failure" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, loadFixtureWithAllocator, .{});
}

test "the root of an operation" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: Diag = .{};
    const with = try load(arena.allocator(), head ++ "op X POST / in=- out=- wrap=- root=Root\n", &diag);
    try std.testing.expectEqualStrings("Root", with.ops[0].root);
    const without = try load(arena.allocator(), head ++ "op X POST / in=- out=- wrap=-\n", &diag);
    try std.testing.expectEqualStrings("", without.ops[0].root);
}

test "error not a table of version 1" {
    try expectBad("", 1, "not a table of version 1");
    try expectBad("ztcl-cloud-table 2\n", 1, "not a table of version 1");
    try expectBad("ztcl-cloud-table 1 \n", 1, "not a table of version 1");
}

test "error no provider" {
    try expectBad("ztcl-cloud-table 1\nservice ec2 protocol=ec2 version=1 prefix=e sign=v4 signname=s target=- json=- xmlns=-\n", 2, "no provider");
    try expectBad("ztcl-cloud-table 1\nprovider\n", 2, "no provider");
}

test "error no service" {
    try expectBad("ztcl-cloud-table 1\nprovider aws\n", 3, "no service");
    try expectBad("ztcl-cloud-table 1\nprovider aws\nop X POST / in=- out=- wrap=-\n", 3, "no service");
}

test "error unknown record" {
    try expectBad(head ++ "\n", 4, "unknown record");
    try expectBad(head ++ "bogus x\n", 4, "unknown record");
    try expectBad(head ++ "op in=X out=Y wrap=-\n", 4, "unknown record");
    try expectBad(head ++ "shape\n", 4, "unknown record");
}

test "error unknown field" {
    try expectBad(head ++ "shape A string foo=1\n", 4, "unknown field");
    try expectBad(head ++ "shape A structure\nm A String wat\n", 5, "unknown field");
    try expectBad(head ++ "shape A string req\n", 4, "unknown field");
    try expectBad(head ++ "shape A structure\nm A String loc=bogus\n", 5, "unknown field");
}

test "error bad escape" {
    try expectBad(head ++ "shape A string ts=%2\n", 4, "bad escape");
    try expectBad(head ++ "shape A string ts=%zz\n", 4, "bad escape");
    try expectBad(head ++ "shape A string ts=%\n", 4, "bad escape");
}

test "error unknown shape" {
    try expectBad(head ++ "op X POST / in=Missing out=- wrap=-\n", 4, "unknown shape");
    try expectBad(head ++ "shape A structure\nm X Missing\n", 5, "unknown shape");
    try expectBad(head ++ "shape A list Missing\n", 4, "unknown shape");
    try expectBad(head ++ "shape A map Missing String\nshape String string\n", 4, "unknown shape");
    try expectBad(head ++ "shape A map String Missing\nshape String string\n", 4, "unknown shape");
}

test "error duplicate name" {
    try expectBad(head ++ "shape A string\nshape A string\n", 5, "duplicate name");
    try expectBad(head ++ "op X POST / in=- out=- wrap=-\nop X POST / in=- out=- wrap=-\n", 5, "duplicate name");
    try expectBad(head ++ "page X in=a out=b limit=c result=d\npage X in=a out=b limit=c result=d\n", 5, "duplicate name");
    try expectBad(head ++ "wait X op=Y delay=1 max=1\nwait X op=Y delay=1 max=1\n", 5, "duplicate name");
}

test "error not sorted" {
    try expectBad(head ++ "shape B string\nshape A string\n", 5, "not sorted");
    try expectBad(head ++ "op X POST / in=- out=- wrap=-\nop A POST / in=- out=- wrap=-\n", 5, "not sorted");
    try expectBad(head ++ "page X in=a out=b limit=c result=d\npage A in=a out=b limit=c result=d\n", 5, "not sorted");
    try expectBad(head ++ "wait X op=Y delay=1 max=1\nwait A op=Y delay=1 max=1\n", 5, "not sorted");
}

test "error member outside a structure" {
    try expectBad(head ++ "m X String\n", 4, "member outside a structure");
    try expectBad(head ++ "shape A list A\nm X A\n", 5, "member outside a structure");
}

test "error bad number" {
    try expectBad(head ++ "wait W op=X delay=x max=1\n", 4, "bad number");
    try expectBad(head ++ "wait W op=X delay=4294967296 max=1\n", 4, "bad number");
    try expectBad(head ++ "wait W op=X delay=1 max=4294967296\n", 4, "bad number");
    try expectBad(head ++ "wait W op=X delay= max=1\n", 4, "bad number");
    try expectBad(head ++ "wait W op=X delay=0 max=1\n", 4, "bad number");
    try expectBad(head ++ "wait W op=X delay=1 max=0\n", 4, "bad number");
}

test "error not a structure" {
    try expectBad(head ++ "op X POST / in=A out=- wrap=-\nshape A list B\nshape B string\n", 4, "not a structure");
    try expectBad(head ++ "op X POST / in=- out=A wrap=-\nshape A list B\nshape B string\n", 4, "not a structure");
}

test "error unknown operation, unknown member, and unknown time form" {
    const op = "op X POST / in=- out=- wrap=-\n";
    try expectBad(head ++ op ++ "page Y in=a out=b limit=- result=c\n", 5, "unknown operation");
    try expectBad(head ++ op ++ "wait W op=Y delay=1 max=1\n", 5, "unknown operation");
    try expectBad(head ++ "shape S structure payload=Y\nm X T\nshape T string\n", 4, "unknown member");
    try expectBad(head ++ "shape S structure\nm X T\nm X T\nshape T string\n", 6, "duplicate name");
    try expectBad(head ++ "shape T timestamp ts=zzz\n", 4, "unknown time form");
    // Two structures can have a member of one name.
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: Diag = .{};
    _ = try load(arena.allocator(), head ++ "shape R structure\nm X T\nshape S structure\nm X T\nshape T timestamp ts=rfc822\n", &diag);
}

test "error bad method and bad URI" {
    const tail = " in=S out=- wrap=-\nshape S structure\nm A T in=a loc=uri\nm B T\nshape T string\n";
    for ([_][]const u8{ "GET%0D%0AX:1", "get", "G%20T", "-" }) |method| {
        var buf: [256]u8 = undefined;
        try expectBad(try std.fmt.bufPrint(&buf, head ++ "op X {s} /{{a}}" ++ tail, .{method}), 4, "bad method");
    }
    for ([_][]const u8{
        "//evil.example/x", "/../x",   "/x/.",      "/./x", "/%252e%252e/x", "/a//{a}", "/",       "/{a}/%25",
        "noslash",          "/{Nope}", "/{B}",      "/{a",  "/a}",           "/{a{a}}", "/%0D%0A", "/a%20b",
        "/%C3%A9",          "/a%23b",  "/?x%3D{a}", "-",
    }) |uri| {
        var buf: [256]u8 = undefined;
        try expectBad(try std.fmt.bufPrint(&buf, head ++ "op X GET {s}" ++ tail, .{uri}), 4, "bad URI");
    }
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: Diag = .{};
    _ = try load(arena.allocator(), head ++ "op X GET /b/{a}-{a+}?x%3Dy" ++ tail, &diag);
    // An operation with no input has no label.
    try expectBad(head ++ "op X GET /{a} in=- out=- wrap=-\n", 4, "bad URI");
}

test "error in the service record" {
    const Case = struct { []const u8, []const u8 };
    for ([_]Case{
        .{ "protocol=PROTO version=1 prefix=s sign=v4 signname=s target=T json=-", "unknown protocol" },
        .{ "protocol=ec2 version=1 prefix=s sign=zz signname=s target=T json=-", "unknown signature" },
        .{ "protocol=ec2 version=1 prefix=@evil.example/ sign=v4 signname=s target=T json=-", "bad prefix" },
        .{ "protocol=ec2 version=1 prefix=- sign=v4 signname=s target=T json=-", "bad prefix" },
        .{ "protocol=ec2 version=1 prefix=a..b sign=v4 signname=s target=T json=-", "bad prefix" },
        .{ "protocol=ec2 version=1 prefix=s sign=v4 signname=a%0D%0Ab target=T json=-", "bad word" },
        .{ "protocol=ec2 version=1 prefix=s sign=v4 signname=- target=T json=-", "bad word" },
        .{ "protocol=json version=1 prefix=s sign=v4 signname=s target=T%0D%0AX:1 json=1.1", "bad word" },
        .{ "protocol=json version=1 prefix=s sign=v4 signname=s target=T json=1.1%0D%0AX:1", "bad word" },
    }) |c| {
        var buf: [256]u8 = undefined;
        try expectBad(try std.fmt.bufPrint(&buf, "ztcl-cloud-table 1\nprovider aws\nservice s {s} xmlns=-\n", .{c[0]}), 3, c[1]);
    }
}

test "error in a member, a name, and an acceptor" {
    const xml = "ztcl-cloud-table 1\nprovider aws\n" ++
        "service s protocol=rest-xml version=1 prefix=s sign=v4 signname=s target=- json=- xmlns=-\n";
    const op = "op X POST / in=S out=S wrap=-\n";
    const tail = "shape T string\n";
    const Case = struct { []const u8, u32, []const u8 };
    for ([_]Case{
        .{ op ++ "shape S structure\nm A T in=X:1%0D%0AY loc=header\n" ++ tail, 6, "bad name" },
        .{ op ++ "shape S structure\nm A T in=X- loc=headers\n" ++ tail, 6, "bad kind" },
        .{ op ++ "shape M map T S\nshape S structure\nm A M in=X- loc=headers\n" ++ tail, 7, "bad kind" },
        .{ op ++ "shape M map T T\nshape S structure\nm A M loc=header\n" ++ tail, 7, "bad kind" },
        .{ op ++ "shape S structure\nm A T loc=statusCode\n" ++ tail, 6, "bad kind" },
        .{ op ++ "shape S structure\nm A S loc=querystring\n", 6, "bad kind" },
        .{ op ++ "shape M map S T\nshape S structure\nm A M\n" ++ tail, 5, "bad kind" },
        .{ op ++ "shape S structure\nm A T in=x><y\n" ++ tail, 6, "bad name" },
        .{ op ++ "shape S structure\nm A T out=1x\n" ++ tail, 6, "bad name" },
        .{ op ++ "shape S structure\nm A T in=-\n" ++ tail, 6, "bad name" },
        .{ op ++ "shape L list T m=a><b\nshape S structure\n" ++ tail, 5, "bad name" },
        .{ op ++ "shape M map T T k=a%20b\nshape S structure\n" ++ tail, 5, "bad name" },
        .{ "op X POST / in=- out=- wrap=- root=a><b\n", 4, "bad name" },
        .{ "op X%0A POST / in=- out=- wrap=-\n", 4, "bad name" },
        .{ "op X GET /{a} in=S out=- wrap=-\nshape S structure\nm A S in=a loc=uri\n", 6, "bad kind" },
        .{ "op X GET / in=S out=- wrap=-\nshape S structure\nm A T loc=uri\n" ++ tail, 4, "bad URI" },
        .{ op ++ "shape S structure\nm A T in=z\nm B T in=z\n" ++ tail, 7, "duplicate name" },
        .{ op ++ "shape S structure\nm A T out=z\nm B T out=z\n" ++ tail, 7, "duplicate name" },
        .{ op ++ "shape S structure\nm A T in=x-a loc=header\nm B T in=X-A loc=header\n" ++ tail, 7, "duplicate name" },
        .{ op ++ "shape S structure\nm N T\npage X in=N out=b limit=- result=N\n" ++ tail, 7, "unknown member" },
        .{ op ++ "shape S structure\nm N T\npage X in=N out=N limit=c result=N\n" ++ tail, 7, "unknown member" },
        .{ op ++ "shape S structure\nm N T\npage X in=N out=N limit=- result=N,c\n" ++ tail, 7, "unknown member" },
        .{ op ++ "wait W op=X delay=1 max=1\na yyy status - 200\nshape S structure\n", 6, "unknown state" },
        .{ op ++ "wait W op=X delay=1 max=1\na retry zzz - 200\nshape S structure\n", 6, "unknown matcher" },
        .{ "op X POST / in=- out=- wrap=- auth=v4\n", 4, "unknown field" },
    }) |c| {
        const text = try std.mem.concat(std.testing.allocator, u8, &.{ xml, c[0] });
        defer std.testing.allocator.free(text);
        expectBad(text, c[1], c[2]) catch |err| {
            std.debug.print("table: {s}\n", .{c[0]});
            return err;
        };
    }
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: Diag = .{};
    // One name at two places, two results, and an operation with no signature.
    const t = try load(arena.allocator(), xml ++ "op X GET /{a} in=S out=S wrap=- auth=none\nshape S structure\n" ++
        "m A T in=a loc=uri\nm B T in=a out=b\nm C T in=a out=c loc=header\npage X in=A out=A limit=- result=B,C\n" ++ tail, &diag);
    try std.testing.expect(t.ops[0].unsigned);
    try std.testing.expectEqual(2, t.pages[0].results.len);
    // JSON can have each name.
    _ = try load(arena.allocator(), "ztcl-cloud-table 1\nprovider aws\n" ++
        "service s protocol=json version=1 prefix=s sign=v4 signname=s target=T json=1.1 xmlns=-\n" ++
        op ++ "shape S structure\nm A T in=$<x out=$<x\n" ++ tail, &diag);
}

test "error too large" {
    var ops_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer ops_buf.deinit(std.testing.allocator);
    try ops_buf.appendSlice(std.testing.allocator, head);
    var i: usize = 0;
    while (i <= max_ops) : (i += 1)
        try ops_buf.print(std.testing.allocator, "op Op{d:0>5} POST / in=- out=- wrap=-\n", .{i});
    try expectBad(ops_buf.items, 10_004, "too large");

    var shapes_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer shapes_buf.deinit(std.testing.allocator);
    try shapes_buf.appendSlice(std.testing.allocator, head);
    i = 0;
    while (i <= max_shapes) : (i += 1)
        try shapes_buf.print(std.testing.allocator, "shape S{d:0>6} string\n", .{i});
    try expectBad(shapes_buf.items, 100_004, "too large");
}
