//! A PDF document read from bytes (ISO 32000-2, 7.5 and 7.7): the
//! cross-reference sections (tables, streams, and hybrid files), the
//! object streams, the trailer, the repair of a broken file, the page
//! tree with its inherited attributes, and the decoded data of streams.
//!
//! Each object, each decoded stream, and each cache entry is in the
//! arena of the document, which only `deinit` frees: no part of the
//! reader frees an object while the document is open, so a pointer that
//! the reader gives stays good until `deinit` (docs/dev/pdf.md,
//! "Security and robustness").
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const obj = @import("obj.zig");
const lex = @import("lex.zig");
const parse = @import("parse.zig");
const filter = @import("filter.zig");
const crypt = @import("crypt.zig");

const Object = obj.Object;
const Dict = obj.Dict;
const Ref = obj.Ref;

pub const Error = error{ OutOfMemory, TooLarge, NotPdf, Encrypted, Damaged, Password };

/// The largest object number of PDF.
pub const max_object = 8_388_607;
/// The most cross-reference sections that a `/Prev` chain reads.
const max_sections = 4096;
/// The depth of the page tree.
const max_tree_depth = 64;
/// The most `/Length` references that wait for each other. A valid file
/// has 2: the length of an object stream that holds a length.
const max_lengths = 8;
/// The most page tree nodes that are direct dictionaries. A node of a
/// reference is read once, and a direct one again at each use.
const max_direct_nodes = 1 << 16;
/// The most pages.
pub const max_pages = 1 << 20;

pub const Options = struct {
    /// The largest decoded stream.
    max_stream: usize = 1 << 30,
    /// The user or the owner password of an encrypted file.
    password: []const u8 = "",
};

const Entry = union(enum) {
    /// A free entry: it hides the older entries of its number.
    free,
    offset: struct { at: usize, gen: u16 },
    compressed: struct { stm: u32, index: u32 },
};

const ObjStm = struct {
    data: []const u8,
    nums: []const u32,
    offsets: []const usize,
};

pub const Page = struct {
    ref: ?Ref,
    dict: Dict,
    resources: ?Object,
    media_box: [4]f64,
    crop_box: ?[4]f64,
    rotate: i64,
};

pub const Document = struct {
    arena_state: std.heap.ArenaAllocator,
    bytes: []const u8,
    /// The offset of `%PDF-`: a file with bytes before it has offsets
    /// from there in some producers.
    base: usize = 0,
    version: [3]u8 = "1.0".*,
    entries: std.AutoHashMapUnmanaged(u32, Entry) = .empty,
    cache: std.AutoHashMapUnmanaged(u32, Object) = .empty,
    loading: std.AutoHashMapUnmanaged(u32, void) = .empty,
    /// The bytes that the parser read since the start of the open or of
    /// the repair, and the decoded bytes of the object streams, for
    /// `spent`.
    parsed: u64 = 0,
    decoded: u64 = 0,
    /// The limit of `spent` left out an object.
    cut: bool = false,
    /// How many `/Length` references `lengthOf` follows now.
    lengths: u8 = 0,
    objstms: std.AutoHashMapUnmanaged(u32, ObjStm) = .empty,
    trailer: Dict = .{},
    repaired: bool = false,
    scanned: bool = false,
    encrypted: bool = false,
    /// The keys of an encrypted file of the standard security handler.
    /// An encrypted file of another handler has none, and its streams
    /// give `error.Encrypted`.
    security: ?crypt.Security = null,
    /// The `/Filter` of the encryption dictionary, such as `Standard`.
    handler: []const u8 = "",
    /// `/V` and `/Length` of the encryption dictionary.
    crypt_v: i64 = 0,
    crypt_bits: i64 = 0,
    /// The number of the encryption dictionary, which has no encryption.
    encrypt_num: ?u32 = null,
    /// The encryption dictionary as `open` read it. A later scan of a
    /// damaged file can lose its object, and a write needs it.
    encrypt_dict: ?Dict = null,
    warnings: std.ArrayList([]const u8) = .empty,
    pages: ?[]const Page = null,
    opts: Options,
    /// The offset of the last cross-reference section, from
    /// `startxref`, when the file needed no repair: the `/Prev` of an
    /// incremental update. And whether that section is a stream.
    startxref: ?usize = null,
    xref_is_stream: bool = false,
    /// The objects that an edit changed or added (`setObject`,
    /// `newObject`). `load` gives them before the objects of the file.
    changed: std.AutoHashMapUnmanaged(u32, Object) = .empty,
    /// The next number of a new object, from 1 more than the largest
    /// number of the file.
    next_num: u32 = 0,

    pub fn arena(d: *Document) std.mem.Allocator {
        return d.arena_state.allocator();
    }

    /// Opens a document from `bytes`, which it copies.
    pub fn open(gpa: std.mem.Allocator, bytes: []const u8, opts: Options) Error!*Document {
        const d = try gpa.create(Document);
        d.* = .{ .arena_state = std.heap.ArenaAllocator.init(gpa), .bytes = &.{}, .opts = opts };
        errdefer d.deinit();
        d.bytes = try d.arena().dupe(u8, bytes);
        const head = std.mem.indexOf(u8, d.bytes[0..@min(d.bytes.len, 1024)], "%PDF-") orelse return error.NotPdf;
        d.base = head;
        if (head + 8 <= d.bytes.len) @memcpy(&d.version, d.bytes[head + 5 .. head + 8]);
        if (!d.readXref()) try d.repair();
        // Before the catalog, which can be in an encrypted object stream.
        try d.setupSecurity();
        if (d.catalog() == null) {
            if (!d.scanned) try d.repair();
            if (d.catalog() == null) try d.findCatalog();
        }
        if (d.catalog() == null) return error.Damaged;
        if (d.catalog().?.get("Version")) |v| if (v == .name and v.name.len == 3 and v.name[1] == '.') {
            // The catalog version wins when it is later.
            if (std.mem.order(u8, v.name, &d.version) == .gt) @memcpy(&d.version, v.name[0..3]);
        };
        return d;
    }

    // ---- Edits ----

    /// The largest object number of the file and of the edits.
    pub fn highestNumber(d: *Document) u32 {
        var top: u32 = 0;
        var it = d.entries.keyIterator();
        while (it.next()) |k| top = @max(top, k.*);
        var ci = d.changed.keyIterator();
        while (ci.next()) |k| top = @max(top, k.*);
        if (d.trailer.get("Size")) |s| if (s.integer()) |n| if (n > 0 and n <= max_object + 1) {
            top = @max(top, @as(u32, @intCast(n - 1)));
        };
        return top;
    }

    /// A document with no file, for a writer that makes each object with
    /// `setObject`.
    pub fn empty(gpa: std.mem.Allocator) error{OutOfMemory}!*Document {
        const d = try gpa.create(Document);
        d.* = .{ .arena_state = std.heap.ArenaAllocator.init(gpa), .bytes = &.{}, .opts = .{}, .version = "1.7".*, .scanned = true };
        return d;
    }

    /// Puts `o`, in the arena of the document, in place of the object
    /// `num`. The pages are read again after it.
    pub fn setObject(d: *Document, num: u32, o: Object) error{ OutOfMemory, TooLarge }!void {
        if (num == 0 or num > max_object) return error.TooLarge;
        try d.changed.put(d.arena(), num, o);
        d.pages = null;
    }

    /// Adds `o` as a new object, and gives its reference.
    pub fn newObject(d: *Document, o: Object) error{ OutOfMemory, TooLarge }!Ref {
        if (d.next_num == 0) d.next_num = d.highestNumber() + 1;
        const num = d.next_num;
        if (num > max_object) return error.TooLarge;
        d.next_num += 1;
        try d.setObject(num, o);
        return .{ .num = num, .gen = 0 };
    }

    /// Puts a key of the trailer, such as `/Info`.
    pub fn setTrailer(d: *Document, key: []const u8, v: Object) error{OutOfMemory}!void {
        d.trailer = try dictWith(d.arena(), d.trailer, key, v);
    }

    pub fn deinit(d: *Document) void {
        const gpa = d.arena_state.child_allocator;
        d.arena_state.deinit();
        gpa.destroy(d);
    }

    // ---- Encryption ----

    /// Reads the encryption dictionary and opens it with the password.
    fn setupSecurity(d: *Document) Error!void {
        const ev = d.trailer.get("Encrypt") orelse return;
        d.encrypted = true;
        if (ev == .ref) d.encrypt_num = ev.ref.num;
        const e = d.resolve(ev);
        if (e != .dict) {
            d.warn("the encryption dictionary is missing", .{});
            return;
        }
        const ed = e.dict;
        d.encrypt_dict = ed;
        const f = d.resolve(ed.get("Filter") orelse Object.null);
        d.handler = if (f == .name) f.name else "";
        const int = struct {
            fn of(dd: *Document, x: Dict, k: []const u8, def: i64) i64 {
                return dd.resolve(x.get(k) orelse return def).integer() orelse def;
            }
        }.of;
        const str = struct {
            fn of(dd: *Document, x: Dict, k: []const u8) []const u8 {
                const v = dd.resolve(x.get(k) orelse return "");
                return if (v == .string) v.string else "";
            }
        }.of;
        d.crypt_v = int(d, ed, "V", 0);
        d.crypt_bits = int(d, ed, "Length", 40);
        if (!std.mem.eql(u8, d.handler, "Standard")) {
            d.warn("the security handler {s} is not supported", .{d.handler});
            return;
        }
        var p: crypt.Params = .{
            .v = d.crypt_v,
            .r = int(d, ed, "R", 0),
            .length = d.crypt_bits,
            .o = str(d, ed, "O"),
            .u = str(d, ed, "U"),
            .oe = str(d, ed, "OE"),
            .ue = str(d, ed, "UE"),
            .perms = str(d, ed, "Perms"),
            .p = int(d, ed, "P", -1),
        };
        if (ed.get("EncryptMetadata")) |m| p.encrypt_metadata = !(m == .boolean and !m.boolean);
        if (p.v >= 4) {
            const cfo = d.resolve(ed.get("CF") orelse Object.null);
            const cf: ?Dict = if (cfo == .dict) cfo.dict else null;
            p.stm = cryptMethod(d, cf, ed.get("StmF"));
            p.str = cryptMethod(d, cf, ed.get("StrF"));
            if (ed.get("EFF")) |eff| p.eff = cryptMethod(d, cf, eff);
            if (p.v == 5 and d.crypt_bits == 40) d.crypt_bits = 256;
        }
        if (d.trailer.get("ID")) |idv| {
            const id = d.resolve(idv);
            if (id == .array and id.array.len > 0) {
                const first = d.resolve(id.array[0]);
                if (first == .string) p.id0 = first.string;
            }
        }
        d.security = crypt.open(p, d.opts.password) catch |err| switch (err) {
            // A file that encrypts only its embedded files opens, and
            // they stay encrypted.
            error.Password => if (p.v >= 4 and p.stm == .none and p.str == .none) blk: {
                d.warn("the password does not open the embedded files", .{});
                break :blk crypt.Security{ .r = @intCast(std.math.clamp(p.r, 0, 255)), .key_len = 0, .stm = .none, .str = .none, .p = @truncate(p.p), .encrypt_metadata = p.encrypt_metadata, .locked = true };
            } else return error.Password,
            error.Unsupported => {
                d.warn("revision {d} of the standard security handler is not supported", .{p.r});
                return;
            },
            error.OutOfMemory => return error.OutOfMemory,
        };
        if (d.security.?.perms_bad) d.warn("the permissions of the encryption dictionary do not match its key", .{});
        // The objects read before the keys stay out of the cache.
        d.cache.clearRetainingCapacity();
        d.objstms.clearRetainingCapacity();
    }

    /// The object `num gen` of the file with its strings and stream data
    /// decrypted.
    fn decryptObject(d: *Document, o: Object, num: u32, gen: u16) Object {
        const s = &(d.security orelse return o);
        if (d.encrypt_num == num) return o;
        return d.decryptIn(s, o, num, gen);
    }

    fn decryptIn(d: *Document, s: *const crypt.Security, o: Object, num: u32, gen: u16) Object {
        const a = d.arena();
        switch (o) {
            .string => |str| return .{ .string = s.decrypt(a, s.str, num, gen, str) catch str },
            .array => |arr| {
                const out = a.alloc(Object, arr.len) catch return o;
                for (arr, out) |x, *y| y.* = d.decryptIn(s, x, num, gen);
                return .{ .array = out };
            },
            .dict => |dd| return .{ .dict = d.decryptDict(s, dd, num, gen) },
            .stream => |st| {
                const dd = d.decryptDict(s, st.dict, num, gen);
                const m = streamMethod(d, s, st.dict);
                const raw = if (m == .none) st.raw else s.decrypt(a, m, num, gen, st.raw) catch st.raw;
                return .{ .stream = .{ .dict = dd, .raw = raw } };
            },
            else => return o,
        }
    }

    fn decryptDict(d: *Document, s: *const crypt.Security, dd: Dict, num: u32, gen: u16) Dict {
        const a = d.arena();
        // The /Contents of a signature has no encryption (7.6.2).
        const sig = dd.get("ByteRange") != null;
        const vals = a.alloc(Object, dd.vals.len) catch return dd;
        for (dd.keys, dd.vals, vals) |k, v, *w| {
            w.* = if (sig and std.mem.eql(u8, k, "Contents")) v else d.decryptIn(s, v, num, gen);
        }
        return .{ .keys = dd.keys, .vals = vals };
    }

    fn warn(d: *Document, comptime fmt: []const u8, args: anytype) void {
        if (d.warnings.items.len >= 100) return;
        const msg = std.fmt.allocPrint(d.arena(), fmt, args) catch return;
        d.warnings.append(d.arena(), msg) catch {};
    }

    // ---- Objects ----

    /// The object of a reference, or null for a free, missing, or
    /// broken one (PDF reads a missing object as null).
    pub fn load(d: *Document, ref: Ref) ?Object {
        // Object 0 is the head of the list of free objects, never an object.
        if (ref.num == 0) return null;
        if (d.changed.get(ref.num)) |o| return o;
        if (d.cache.get(ref.num)) |o| return o;
        if (d.encrypt_num == ref.num) if (d.encrypt_dict) |e| return .{ .dict = e };
        if (d.loading.contains(ref.num)) return null;
        d.loading.put(d.arena(), ref.num, {}) catch return null;
        defer _ = d.loading.remove(ref.num);
        const o = d.loadEntry(ref) orelse blk: {
            // A bad offset: scan the file once, then try again.
            if (d.scanned) break :blk null;
            d.repair() catch break :blk null;
            break :blk d.loadEntry(ref) orelse null;
        };
        const v = o orelse return null;
        d.cache.put(d.arena(), ref.num, v) catch {};
        return v;
    }

    fn loadEntry(d: *Document, ref: Ref) ??Object {
        // A number with no entry: the table may be incomplete, so the
        // caller scans the file.
        const e = d.entries.get(ref.num) orelse return null;
        switch (e) {
            .free => return @as(?Object, null),
            .offset => |o| {
                const v = d.parseAt(o.at, ref.num) orelse
                    (if (d.base > 0) d.parseAt(o.at +| d.base, ref.num) else null) orelse return null;
                return d.decryptObject(v, ref.num, o.gen);
            },
            .compressed => |c| {
                const stm = d.objStm(c.stm) orelse return @as(?Object, null);
                if (c.index < stm.nums.len and stm.nums[c.index] == ref.num) return d.parseIn(stm, c.index);
                // An index that does not match: look for the number.
                for (stm.nums, 0..) |n, i| if (n == ref.num) return d.parseIn(stm, @intCast(i));
                return @as(?Object, null);
            },
        }
    }

    /// Whether the parser read more than a file of this size needs: a
    /// valid file reads each byte a few times. A string or an array with
    /// no end goes to the end of the file, so many of them would cost
    /// quadratic time.
    fn spent(d: *Document) bool {
        if (d.parsed <= 16 * (d.bytes.len + d.decoded) + (4 << 20)) return false;
        if (!d.cut) d.warn("the objects of the file take too long to read: some are left out", .{});
        d.cut = true;
        return true;
    }

    fn parser(d: *Document, buf: []const u8) parse.Parser {
        var p = parse.Parser.init(d.arena(), buf);
        p.length_fn = lengthOf;
        p.length_ctx = d;
        return p;
    }

    fn lengthOf(ctx: ?*anyopaque, ref: Ref) ?i64 {
        const d: *Document = @ptrCast(@alignCast(ctx.?));
        if (d.lengths >= max_lengths) return null;
        d.lengths += 1;
        defer d.lengths -= 1;
        const o = d.load(ref) orelse return null;
        return o.integer();
    }

    /// The indirect object `num` at `at`, or null when another object or
    /// no object is there.
    fn parseAt(d: *Document, at: usize, num: u32) ?Object {
        if (at >= d.bytes.len or d.spent()) return null;
        var p = d.parser(d.bytes);
        p.lx.pos = at;
        defer d.parsed += p.lx.pos - at;
        const r = p.indirect() catch return null;
        if (r.ref.num != num) return null;
        return r.object;
    }

    fn parseIn(d: *Document, stm: ObjStm, index: u32) ?Object {
        const at = stm.offsets[index];
        if (at >= stm.data.len or d.spent()) return null;
        var p = d.parser(stm.data);
        p.lx.pos = at;
        defer d.parsed += p.lx.pos - at;
        // An object in an object stream is never a stream itself.
        return p.object() catch null;
    }

    /// The object stream `num`: its decoded data and the table of the
    /// numbers and offsets of its objects.
    fn objStm(d: *Document, num: u32) ?ObjStm {
        if (d.objstms.get(num)) |s| return s;
        const e = d.entries.get(num) orelse return null;
        if (e != .offset) return null;
        const o = d.load(.{ .num = num, .gen = 0 }) orelse return null;
        if (o != .stream) return null;
        const s = o.stream;
        const n = (s.dict.get("N") orelse return null).integer() orelse return null;
        const first = (s.dict.get("First") orelse return null).integer() orelse return null;
        if (n < 0 or n > 1 << 20 or first < 0) return null;
        const data = d.streamData(s) catch return null;
        if (@as(u64, @intCast(first)) > data.len) return null;
        var lx = lex.Lexer.init(d.arena(), data[0..@intCast(first)]);
        const count: usize = @intCast(n);
        const nums = d.arena().alloc(u32, count) catch return null;
        const offs = d.arena().alloc(usize, count) catch return null;
        var k: usize = 0;
        while (k < count) : (k += 1) {
            const a = lx.next() catch break;
            const b = lx.next() catch break;
            if (a != .int or b != .int or a.int < 0 or a.int > max_object or b.int < 0) break;
            nums[k] = @intCast(a.int);
            offs[k] = @as(usize, @intCast(first)) +| @as(usize, @intCast(b.int));
        }
        const stm: ObjStm = .{ .data = data, .nums = nums[0..k], .offsets = offs[0..k] };
        d.objstms.put(d.arena(), num, stm) catch return null;
        d.decoded += data.len;
        return stm;
    }

    /// Follows a reference, and a reference to a reference.
    pub fn resolve(d: *Document, o: Object) Object {
        var cur = o;
        var n: usize = 0;
        while (cur == .ref and n < 32) : (n += 1) cur = d.load(cur.ref) orelse return .null;
        if (cur == .ref) return .null;
        return cur;
    }

    /// The value of `key` in `dict`, with references followed.
    pub fn get(d: *Document, dict: Dict, key: []const u8) ?Object {
        const v = dict.get(key) orelse return null;
        const r = d.resolve(v);
        if (r == .null) return null;
        return r;
    }

    pub fn catalog(d: *Document) ?Dict {
        const root = d.get(d.trailer, "Root") orelse return null;
        return if (root == .dict) root.dict else null;
    }

    /// The count of objects in the cross-reference sections.
    pub fn objectCount(d: *const Document) usize {
        return d.entries.count();
    }

    // ---- Streams ----

    /// The decoded data of a stream, in the arena. Data in a filter that
    /// this reader does not decode is `error.Damaged`; `streamRaw` gives
    /// the bytes.
    pub fn streamData(d: *Document, s: obj.Stream) Error![]const u8 {
        return d.streamDataIn(d.arena(), s);
    }

    /// `streamData` with the data in `a`: for the work of one call
    /// that frees it when it ends, such as the text of a page.
    pub fn streamDataIn(d: *Document, a: std.mem.Allocator, s: obj.Stream) Error![]const u8 {
        const r = try d.streamDecodeIn(a, s);
        if (r.stopped != null) return error.Damaged;
        return r.data;
    }

    pub fn streamDecode(d: *Document, s: obj.Stream) Error!filter.Result {
        return d.streamDecodeIn(d.arena(), s);
    }

    pub fn streamDecodeIn(d: *Document, a: std.mem.Allocator, s: obj.Stream) Error!filter.Result {
        if (d.encrypted and d.security == null and !isXrefStream(s.dict)) return error.Encrypted;
        var fs: std.ArrayList(filter.Filter) = .empty;
        const fv = d.resolve(s.dict.get("Filter") orelse s.dict.get("F") orelse Object.null);
        const pv = d.resolve(s.dict.get("DecodeParms") orelse s.dict.get("DP") orelse Object.null);
        switch (fv) {
            .name => |n| try fs.append(a, .{ .name = n, .parms = d.parmsAt(pv, 0, true) }),
            .array => |arr| {
                if (arr.len > 16) return error.Damaged;
                for (arr, 0..) |f, i| {
                    const n = d.resolve(f);
                    if (n != .name) return error.Damaged;
                    try fs.append(a, .{ .name = n.name, .parms = d.parmsAt(pv, i, false) });
                }
            },
            else => {},
        }
        const r = filter.decode(a, s.raw, fs.items, d.opts.max_stream) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.TooLarge => return error.TooLarge,
        };
        if (r.damaged) d.warn("a stream has damaged data", .{});
        return r;
    }

    fn parmsAt(d: *Document, pv: Object, i: usize, single: bool) ?Dict {
        return switch (pv) {
            .dict => |x| if (single or i == 0) x else null,
            .array => |a| if (i < a.len) blk: {
                const e = d.resolve(a[i]);
                break :blk if (e == .dict) e.dict else null;
            } else null,
            else => null,
        };
    }

    // ---- Cross references ----

    /// Reads the sections from `startxref`. False when the file needs a
    /// repair.
    fn readXref(d: *Document) bool {
        const tail_start = d.bytes.len -| 2048;
        const at = std.mem.lastIndexOf(u8, d.bytes[tail_start..], "startxref") orelse return false;
        var lx = lex.Lexer.init(d.arena(), d.bytes);
        lx.pos = tail_start + at + "startxref".len;
        const tok = lx.next() catch return false;
        if (tok != .int or tok.int < 0) return false;
        var off: usize = @intCast(tok.int);
        var seen: std.AutoHashMapUnmanaged(usize, void) = .empty;
        var first = true;
        var n: usize = 0;
        while (n < max_sections) : (n += 1) {
            if (seen.contains(off)) break;
            if (d.spent()) return false;
            seen.put(d.arena(), off, {}) catch return false;
            const t = d.readSection(off) orelse {
                if (d.base > 0) if (d.readSection(off +| d.base)) |t2| {
                    if (!d.mergeTrailer(t2, first)) return false;
                    first = false;
                    off = prevOf(t2) orelse break;
                    continue;
                };
                return false;
            };
            if (first) {
                d.startxref = off;
                d.xref_is_stream = !std.mem.startsWith(u8, std.mem.trimStart(u8, d.bytes[off..@min(d.bytes.len, off + 64)], " \t\r\n\x0c\x00"), "xref");
            }
            if (!d.mergeTrailer(t, first)) return false;
            first = false;
            // A hybrid file: the stream of its new objects first.
            if (t.get("XRefStm")) |xs| if (xs.integer()) |xo| if (xo >= 0) {
                _ = d.readSection(@intCast(xo));
            };
            off = prevOf(t) orelse break;
        }
        return d.entries.count() > 0;
    }

    fn prevOf(t: Dict) ?usize {
        const p = (t.get("Prev") orelse return null).integer() orelse return null;
        return if (p >= 0) @intCast(p) else null;
    }

    /// The trailer of a later section wins: keys of an earlier one go in
    /// only when they are missing.
    fn mergeTrailer(d: *Document, t: Dict, first: bool) bool {
        if (first) {
            d.trailer = t;
            return true;
        }
        var keys: std.ArrayList([]const u8) = .empty;
        var vals: std.ArrayList(Object) = .empty;
        keys.appendSlice(d.arena(), d.trailer.keys) catch return false;
        vals.appendSlice(d.arena(), d.trailer.vals) catch return false;
        for (t.keys, t.vals) |k, v| {
            if (d.trailer.get(k) != null) continue;
            if (std.mem.eql(u8, k, "Prev") or std.mem.eql(u8, k, "XRefStm")) continue;
            keys.append(d.arena(), k) catch return false;
            vals.append(d.arena(), v) catch return false;
        }
        d.trailer = .{ .keys = keys.items, .vals = vals.items };
        return true;
    }

    /// One section at `off`: a table and its trailer, or a stream. Its
    /// entries go in when the number has none yet. Gives the trailer.
    fn readSection(d: *Document, off: usize) ?Dict {
        if (off >= d.bytes.len) return null;
        var lx = lex.Lexer.init(d.arena(), d.bytes);
        lx.pos = off;
        lx.skipWhite();
        if (std.mem.startsWith(u8, d.bytes[lx.pos..], "xref")) {
            lx.pos += 4;
            defer d.parsed += lx.pos - off;
            return d.readTable(&lx);
        }
        var p = d.parser(d.bytes);
        p.lx.pos = off;
        defer d.parsed += p.lx.pos - off;
        const r = p.indirect() catch return null;
        if (r.object != .stream) return null;
        const s = r.object.stream;
        if (!isXrefStream(s.dict)) return null;
        d.readXrefStream(s) catch return null;
        return s.dict;
    }

    fn readTable(d: *Document, lx: *lex.Lexer) ?Dict {
        while (true) {
            const t0 = lx.next() catch return null;
            if (t0 == .keyword and std.mem.eql(u8, t0.keyword, "trailer")) break;
            const t1 = lx.next() catch return null;
            if (t0 != .int or t1 != .int or t0.int < 0 or t1.int < 0) return null;
            if (t0.int > max_object or t1.int > max_object + 1 or t0.int + t1.int > max_object + 1) return null;
            const start: u32 = @intCast(t0.int);
            const count: u32 = @intCast(t1.int);
            var k: u32 = 0;
            while (k < count) : (k += 1) {
                const a = lx.next() catch return null;
                const b = lx.next() catch return null;
                const c = lx.next() catch return null;
                if (a != .int or b != .int or c != .keyword) return null;
                // A table that starts at 1 where it means 0 is common:
                // the free head entry tells it.
                var num = start + k;
                if (k == 0 and start == 1 and c.keyword[0] == 'f' and b.int == 65535) num = 0;
                if (c.keyword.len != 1 or (c.keyword[0] != 'n' and c.keyword[0] != 'f')) return null;
                if (c.keyword[0] == 'n' and a.int > 0 and b.int >= 0 and b.int <= 65535 and !d.entries.contains(num)) {
                    d.entries.put(d.arena(), num, .{ .offset = .{ .at = @intCast(a.int), .gen = @intCast(b.int) } }) catch return null;
                } else if (c.keyword[0] == 'f' and !d.entries.contains(num) and num != 0) {
                    d.entries.put(d.arena(), num, .free) catch return null;
                }
            }
        }
        var p = d.parser(d.bytes);
        p.lx.pos = lx.pos;
        defer d.parsed += p.lx.pos - lx.pos;
        const t = p.object() catch return null;
        return if (t == .dict) t.dict else null;
    }

    fn readXrefStream(d: *Document, s: obj.Stream) Error!void {
        const w = (s.dict.get("W") orelse return error.Damaged);
        if (w != .array or w.array.len < 3) return error.Damaged;
        var ws: [3]usize = undefined;
        for (0..3) |i| {
            const v = w.array[i].integer() orelse return error.Damaged;
            if (v < 0 or v > 8) return error.Damaged;
            ws[i] = @intCast(v);
        }
        const width = ws[0] + ws[1] + ws[2];
        if (width == 0) return error.Damaged;
        const size = (s.dict.get("Size") orelse return error.Damaged).integer() orelse return error.Damaged;
        if (size < 0 or size > max_object + 1) return error.Damaged;
        const data = (try d.streamDecode(s)).data;
        var ranges: std.ArrayList([2]u32) = .empty;
        if (s.dict.get("Index")) |iv| {
            if (iv != .array) return error.Damaged;
            var i: usize = 0;
            while (i + 1 < iv.array.len) : (i += 2) {
                const a = iv.array[i].integer() orelse return error.Damaged;
                const b = iv.array[i + 1].integer() orelse return error.Damaged;
                if (a < 0 or b < 0 or a > max_object or b > max_object + 1 or a + b > max_object + 1) return error.Damaged;
                try ranges.append(d.arena(), .{ @intCast(a), @intCast(b) });
            }
        } else try ranges.append(d.arena(), .{ 0, @intCast(size) });
        var pos: usize = 0;
        for (ranges.items) |r| {
            var k: u32 = 0;
            while (k < r[1]) : (k += 1) {
                if (data.len - pos < width) return;
                const f0 = if (ws[0] == 0) 1 else field(data[pos..][0..ws[0]]);
                const f1 = field(data[pos + ws[0] ..][0..ws[1]]);
                const f2 = field(data[pos + ws[0] + ws[1] ..][0..ws[2]]);
                pos += width;
                const num = r[0] + k;
                if (d.entries.contains(num)) continue;
                switch (f0) {
                    0 => if (num != 0) try d.entries.put(d.arena(), num, .free),
                    1 => if (f1 < d.bytes.len) try d.entries.put(d.arena(), num, .{ .offset = .{ .at = @intCast(f1), .gen = @intCast(@min(f2, 65535)) } }),
                    2 => if (f1 <= max_object and f2 <= max_object) try d.entries.put(d.arena(), num, .{ .compressed = .{ .stm = @intCast(f1), .index = @intCast(f2) } }),
                    // An unknown type is a null object.
                    else => {},
                }
            }
        }
    }

    fn field(b: []const u8) u64 {
        var v: u64 = 0;
        for (b) |c| v = (v << 8) | c;
        return v;
    }

    // ---- Repair ----

    /// Scans the whole file for `N G obj` and for trailers. The last
    /// object of each number wins, as an update appends it later.
    fn repair(d: *Document) Error!void {
        if (d.scanned) return;
        d.scanned = true;
        d.repaired = true;
        d.parsed = 0;
        d.decoded = 0;
        d.warn("the cross-reference table is damaged: the file was scanned", .{});
        const b = d.bytes;
        var found: std.AutoHashMapUnmanaged(u32, Entry) = .empty;
        var pos: usize = 0;
        while (std.mem.indexOfPos(u8, b, pos, "obj")) |at| {
            pos = at + 3;
            // The keyword alone, not `endobj` and not a prefix of a word.
            if (at > 0 and !lex.isWhite(b[at - 1])) continue;
            if (at + 3 < b.len and !lex.isWhite(b[at + 3]) and !lex.isDelim(b[at + 3])) continue;
            var i = at;
            while (i > 0 and lex.isWhite(b[i - 1])) i -= 1;
            const gen_end = i;
            while (i > 0 and std.ascii.isDigit(b[i - 1])) i -= 1;
            if (i == gen_end or gen_end - i > 5) continue;
            const gen_start = i;
            while (i > 0 and lex.isWhite(b[i - 1])) i -= 1;
            if (i == gen_start) continue;
            const num_end = i;
            while (i > 0 and std.ascii.isDigit(b[i - 1])) i -= 1;
            if (i == num_end or num_end - i > 7) continue;
            if (i > 0 and !lex.isWhite(b[i - 1]) and !lex.isDelim(b[i - 1])) continue;
            const num = std.fmt.parseInt(u32, b[i..num_end], 10) catch continue;
            const gen = std.fmt.parseInt(u16, b[gen_start..gen_end], 10) catch continue;
            if (num == 0 or num > max_object) continue;
            try found.put(d.arena(), num, .{ .offset = .{ .at = i, .gen = gen } });
        }
        // The objects found replace the table, and the trailers merge,
        // the last one first. The last one is read first too, so a limit
        // of `spent` drops the oldest ones.
        d.entries = found;
        d.cache = .empty;
        d.objstms = .empty;
        var trailers: std.ArrayList(Dict) = .empty;
        pos = b.len;
        while (std.mem.lastIndexOf(u8, b[0..pos], "trailer")) |at| {
            pos = at;
            if (d.spent()) break;
            var p = d.parser(b);
            p.lx.pos = at + "trailer".len;
            defer d.parsed += p.lx.pos - at;
            const t = p.object() catch continue;
            if (t == .dict) try trailers.append(d.arena(), t.dict);
        }
        std.mem.reverse(Dict, trailers.items);
        // The objects have their own limit.
        d.parsed = 0;
        // The dictionaries of cross-reference streams are trailers too.
        // The loop reads a copy of the objects found, as it adds the
        // objects of object streams to `entries`.
        const Found = struct { num: u32, at: usize };
        var list: std.ArrayList(Found) = .empty;
        var it = d.entries.iterator();
        while (it.next()) |e| try list.append(d.arena(), .{ .num = e.key_ptr.*, .at = e.value_ptr.offset.at });
        for (list.items) |f| {
            const o = d.parseAt(f.at, f.num) orelse continue;
            if (o != .stream) continue;
            if (isXrefStream(o.stream.dict)) try trailers.append(d.arena(), o.stream.dict);
            // The objects of an object stream, for the numbers with no
            // object of their own.
            const ty = o.stream.dict.get("Type") orelse continue;
            if (!ty.isName("ObjStm")) continue;
            try d.cache.put(d.arena(), f.num, o);
            const stm = d.objStm(f.num) orelse continue;
            for (stm.nums, 0..) |n, k| {
                if (!d.entries.contains(n)) try d.entries.put(d.arena(), n, .{ .compressed = .{ .stm = f.num, .index = @intCast(k) } });
            }
        }
        d.trailer = .{};
        var k = trailers.items.len;
        var firstT = true;
        while (k > 0) {
            k -= 1;
            if (!d.mergeTrailer(trailers.items[k], firstT)) return error.OutOfMemory;
            firstT = false;
        }
        // The scan is over: the reads of the document start at zero.
        d.parsed = 0;
    }

    /// Finds the catalog when no trailer names it: the object of type
    /// `/Catalog` with the highest number.
    fn findCatalog(d: *Document) Error!void {
        var best: ?u32 = null;
        var it = d.entries.iterator();
        while (it.next()) |e| {
            const o = d.load(.{ .num = e.key_ptr.*, .gen = 0 }) orelse continue;
            if (o != .dict) continue;
            const ty = o.dict.get("Type") orelse continue;
            if (ty.isName("Catalog") and (best == null or e.key_ptr.* > best.?)) best = e.key_ptr.*;
        }
        const n = best orelse return;
        const keys = try d.arena().dupe([]const u8, &.{"Root"});
        const vals = try d.arena().dupe(Object, &.{.{ .ref = .{ .num = n, .gen = 0 } }});
        try d.trailerAdd(keys, vals);
    }

    fn trailerAdd(d: *Document, keys: []const []const u8, vals: []const Object) Error!void {
        var ks: std.ArrayList([]const u8) = .empty;
        var vs: std.ArrayList(Object) = .empty;
        try ks.appendSlice(d.arena(), d.trailer.keys);
        try vs.appendSlice(d.arena(), d.trailer.vals);
        try ks.appendSlice(d.arena(), keys);
        try vs.appendSlice(d.arena(), vals);
        d.trailer = .{ .keys = ks.items, .vals = vs.items };
    }

    // ---- Pages ----

    /// The pages in order, with the attributes that they inherit.
    pub fn pageList(d: *Document) Error![]const Page {
        if (d.pages) |p| return p;
        var out: std.ArrayList(Page) = .empty;
        var seen: std.AutoHashMapUnmanaged(u32, void) = .empty;
        const cat = d.catalog() orelse return error.Damaged;
        const root = cat.get("Pages") orelse Object.null;
        const base: Inherit = .{ .resources = null, .media = .{ 0, 0, 612, 792 }, .crop = null, .rotate = 0 };
        var direct: u32 = max_direct_nodes;
        try d.walk(root, base, 0, &seen, &direct, &out);
        if (out.items.len == 0) d.warn("the page tree has no pages", .{});
        d.pages = out.items;
        return out.items;
    }

    const Inherit = struct { resources: ?Object, media: [4]f64, crop: ?[4]f64, rotate: i64 };

    fn walk(d: *Document, node: Object, inh: Inherit, depth: usize, seen: *std.AutoHashMapUnmanaged(u32, void), direct: *u32, out: *std.ArrayList(Page)) Error!void {
        if (depth > max_tree_depth or out.items.len >= max_pages) return;
        var ref: ?Ref = null;
        if (node == .ref) {
            if (seen.contains(node.ref.num)) {
                d.warn("the page tree has a loop at object {d}", .{node.ref.num});
                return;
            }
            try seen.put(d.arena(), node.ref.num, {});
            ref = node.ref;
        } else {
            if (direct.* == 0) return;
            direct.* -= 1;
        }
        const o = d.resolve(node);
        if (o != .dict) return;
        const n = o.dict;
        var here = inh;
        if (n.get("Resources")) |r| here.resources = r;
        if (box(d, n, "MediaBox")) |b| here.media = b;
        if (box(d, n, "CropBox")) |b| here.crop = b;
        if (d.get(n, "Rotate")) |r| if (r.integer()) |v| {
            here.rotate = @mod(v, 360);
        };
        const ty = d.get(n, "Type");
        const kids = d.get(n, "Kids");
        const is_pages = if (ty) |t| t.isName("Pages") else kids != null;
        if (is_pages) {
            const k = kids orelse return;
            if (k != .array) return;
            for (k.array) |kid| try d.walk(kid, here, depth + 1, seen, direct, out);
            return;
        }
        try out.append(d.arena(), .{
            .ref = ref,
            .dict = n,
            .resources = here.resources,
            .media_box = here.media,
            .crop_box = here.crop,
            // A rotation not of a multiple of 90 is 0.
            .rotate = if (@mod(here.rotate, 90) == 0) here.rotate else 0,
        });
    }

    /// A rectangle of a page, with its corners in order.
    pub fn box(d: *Document, n: Dict, key: []const u8) ?[4]f64 {
        const v = d.get(n, key) orelse return null;
        if (v != .array or v.array.len != 4) return null;
        var r: [4]f64 = undefined;
        for (0..4) |i| {
            const x = d.resolve(v.array[i]).number() orelse return null;
            if (!std.math.isFinite(x)) return null;
            r[i] = x;
        }
        return .{ @min(r[0], r[2]), @min(r[1], r[3]), @max(r[0], r[2]), @max(r[1], r[3]) };
    }
};

/// The method of a crypt filter by its name in `/CF` (7.6.6).
fn cryptMethod(d: *Document, cf: ?Dict, name: ?Object) crypt.Method {
    const n = name orelse return .none;
    if (n != .name or std.mem.eql(u8, n.name, "Identity")) return .none;
    const c = cf orelse return .none;
    const f = d.resolve(c.get(n.name) orelse return .none);
    if (f != .dict) return .none;
    const m = d.resolve(f.dict.get("CFM") orelse return .none);
    if (m.isName("V2")) return .rc4;
    if (m.isName("AESV2")) return .aesv2;
    if (m.isName("AESV3")) return .aesv3;
    return .none;
}

/// A copy of a dictionary, in `a`, with `key` set to `v`, or with no
/// `key` for a null `v`.
pub fn dictWith(a: std.mem.Allocator, dd: Dict, key: []const u8, v: ?Object) error{OutOfMemory}!Dict {
    var keys: std.ArrayList([]const u8) = .empty;
    var vals: std.ArrayList(Object) = .empty;
    var done = false;
    for (dd.keys, dd.vals) |k, x| {
        if (std.mem.eql(u8, k, key)) {
            done = true;
            if (v) |nv| if (nv != .null) {
                try keys.append(a, k);
                try vals.append(a, nv);
            };
            continue;
        }
        try keys.append(a, k);
        try vals.append(a, x);
    }
    if (!done) if (v) |nv| if (nv != .null) {
        try keys.append(a, try a.dupe(u8, key));
        try vals.append(a, nv);
    };
    return .{ .keys = keys.items, .vals = vals.items };
}

/// The encryption of a stream: none for the cross-reference streams,
/// the metadata of a file that leaves it clear, the streams with their
/// own crypt filter, and the streams of a locked file; the filter of
/// embedded files for them.
pub fn streamMethod(d: *Document, s: *const crypt.Security, dict: Dict) crypt.Method {
    var m = s.stm;
    if (dict.get("Type")) |ty| if (ty.isName("EmbeddedFile")) {
        m = s.eff;
    };
    if (isXrefStream(dict) or s.locked) m = .none;
    if (!s.encrypt_metadata) if (dict.get("Type")) |ty| if (ty.isName("Metadata")) {
        m = .none;
    };
    const fl = d.resolve(dict.get("Filter") orelse Object.null);
    const first = if (fl == .array and fl.array.len > 0) d.resolve(fl.array[0]) else fl;
    if (first.isName("Crypt")) m = .none;
    return m;
}

fn isXrefStream(dict: Dict) bool {
    const t = dict.get("Type") orelse return false;
    return t.isName("XRef");
}

const tst = std.testing;

/// A small file with a right table, made in the test.
fn sample(a: std.mem.Allocator, bad_table: bool) ![]u8 {
    var b: std.ArrayList(u8) = .empty;
    try b.appendSlice(a, "%PDF-1.7\n");
    var offs: [5]usize = undefined;
    offs[1] = b.items.len;
    try b.appendSlice(a, "1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj\n");
    offs[2] = b.items.len;
    try b.appendSlice(a, "2 0 obj << /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 /MediaBox [0 0 200 100] /Rotate 90 >> endobj\n");
    offs[3] = b.items.len;
    try b.appendSlice(a, "3 0 obj << /Type /Page /Parent 2 0 R >> endobj\n");
    offs[4] = b.items.len;
    try b.appendSlice(a, "4 0 obj << /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /Rotate 0 /Contents 5 0 R >> endobj\n");
    try b.appendSlice(a, "5 0 obj << /Length 6 0 R >> stream\nBT ET\nendstream endobj\n6 0 obj 5 endobj\n");
    const xref = b.items.len;
    try b.appendSlice(a, "xref\n0 5\n0000000000 65535 f \n");
    for (1..5) |i| try b.print(a, "{d:0>10} 00000 n \n", .{if (bad_table) offs[i] + 3 else offs[i]});
    try b.print(a, "trailer << /Size 7 /Root 1 0 R >>\nstartxref\n{d}\n%%EOF\n", .{xref});
    return b.items;
}

test "a file with a table: the pages and their inherited attributes" {
    var arena = std.heap.ArenaAllocator.init(tst.allocator);
    defer arena.deinit();
    const bytes = try sample(arena.allocator(), false);
    const d = try Document.open(tst.allocator, bytes, .{});
    defer d.deinit();
    try tst.expect(!d.repaired);
    try tst.expectEqualStrings("1.7", &d.version);
    const pages = try d.pageList();
    try tst.expectEqual(@as(usize, 2), pages.len);
    try tst.expectEqual(@as(f64, 200), pages[0].media_box[2]);
    try tst.expectEqual(@as(i64, 90), pages[0].rotate);
    try tst.expectEqual(@as(f64, 400), pages[1].media_box[3]);
    try tst.expectEqual(@as(i64, 0), pages[1].rotate);
    // An indirect length; object 6 is not in the table, so it is found
    // by the scan.
    const c = d.resolve(pages[1].dict.get("Contents").?);
    try tst.expectEqualStrings("BT ET", c.stream.raw);
}

test "a file with bad offsets opens by the scan" {
    var arena = std.heap.ArenaAllocator.init(tst.allocator);
    defer arena.deinit();
    const bytes = try sample(arena.allocator(), true);
    const d = try Document.open(tst.allocator, bytes, .{});
    defer d.deinit();
    try tst.expect(d.repaired);
    try tst.expectEqual(@as(usize, 2), (try d.pageList()).len);
}

test "a page tree with a loop ends" {
    const bytes =
        \\%PDF-1.4
        \\1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj
        \\2 0 obj << /Type /Pages /Kids [2 0 R 3 0 R] >> endobj
        \\3 0 obj << /Type /Page >> endobj
        \\trailer << /Root 1 0 R >>
    ;
    const d = try Document.open(tst.allocator, bytes, .{});
    defer d.deinit();
    try tst.expectEqual(@as(usize, 1), (try d.pageList()).len);
}

test "object 0 is no object, not even to the scan" {
    const bytes =
        \\%PDF-1.4
        \\0 0 obj << /Type /Catalog /Pages 2 0 R >> endobj
        \\2 0 obj << /Type /Pages /Kids [3 0 R] /Count 1 >> endobj
        \\3 0 obj << /Type /Page /Parent 2 0 R >> endobj
        \\trailer << /Root 0 0 R >>
    ;
    try tst.expectError(error.Damaged, Document.open(tst.allocator, bytes, .{}));
}

test "not a PDF" {
    try tst.expectError(error.NotPdf, Document.open(tst.allocator, "hello", .{}));
    try tst.expectError(error.Damaged, Document.open(tst.allocator, "%PDF-1.4\nno objects", .{}));
}

test "a chain of streams with the length in the next stream opens" {
    var b: std.ArrayList(u8) = .empty;
    defer b.deinit(tst.allocator);
    try b.appendSlice(tst.allocator,
        \\%PDF-1.4
        \\1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj
        \\2 0 obj << /Type /Pages /Kids [3 0 R] >> endobj
        \\3 0 obj << /Type /Page /Contents 10 0 R >> endobj
        \\
    );
    for (10..60_000) |i| try b.print(tst.allocator, "{d} 0 obj << /Length {d} 0 R >> stream\nq\nendstream endobj\n", .{ i, i + 1 });
    try b.appendSlice(tst.allocator, "trailer << /Root 1 0 R >>\n");
    const d = try Document.open(tst.allocator, b.items, .{});
    defer d.deinit();
    const pages = try d.pageList();
    try tst.expectEqual(@as(usize, 1), pages.len);
    try tst.expectEqualStrings("q", d.resolve(pages[0].dict.get("Contents").?).stream.raw);
}

test "a repair reads a bounded number of bytes" {
    const a = tst.allocator;
    const head = "%PDF-1.4\n1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj\n2 0 obj << /Type /Pages /Kids [3 0 R] >> endobj\n3 0 obj << /Type /Page >> endobj\n";
    // Each trailer, and each object, has a string to the end of the file.
    for ([_][]const u8{ "trailer[(", " 9 0 obj [(" }) |word| {
        var b: std.ArrayList(u8) = .empty;
        defer b.deinit(a);
        try b.appendSlice(a, head);
        for (0..20_000) |i| {
            if (word[0] == ' ') try b.print(a, " {d}", .{i + 10});
            try b.appendSlice(a, if (word[0] == ' ') word[2..] else word);
        }
        try b.appendSlice(a, " trailer << /Root 1 0 R >>\n");
        const d = try Document.open(a, b.items, .{});
        defer d.deinit();
        try tst.expectEqual(@as(usize, 1), (try d.pageList()).len);
        try tst.expect(d.cut);
    }
}

test "a page tree of direct nodes that share their array ends" {
    const bytes =
        \\%PDF-1.4
        \\1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj
        \\2 0 obj << /Type /Pages /Kids [3 0 R << /Kids 4 0 R >>] >> endobj
        \\3 0 obj << /Type /Page >> endobj
        \\4 0 obj [<< /Kids 4 0 R >> << /Kids 4 0 R >> << /Kids 4 0 R >>] endobj
        \\trailer << /Root 1 0 R >>
    ;
    const d = try Document.open(tst.allocator, bytes, .{});
    defer d.deinit();
    try tst.expectEqual(@as(usize, 1), (try d.pageList()).len);
}
