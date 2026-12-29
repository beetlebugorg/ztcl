//! The values of a component call: Tcl values to the memory of the
//! component and back, by the canonical ABI of the component model.
//!
//! A value goes in by two steps. The first step reads the Tcl value,
//! checks it against its type, and writes its bytes to blocks of the host:
//! one block for each text and each list, and one for a record that does
//! not fit in the parameters. No code of the component runs in this step,
//! so a wrong value leaves the instance as it was. The second step asks the
//! `realloc` function of the component for the place of each block, writes
//! each address into the block that points to it, and copies the blocks. A
//! byte array goes straight from its Tcl value to the memory.
//!
//! A value comes out by one walk through the memory. Each address, each
//! length, each number of a case, and each text is checked before its Tcl
//! value is made. Only copies pass the border: no Tcl value has an address
//! of the memory or a slice of it.
//!
//! Each block, text, and list counts its bytes against the limit of the
//! call before the host allocates memory for it. A component can put the
//! same address in many items, and then each item counts again.
//!
//! The decoder computed the place of each part (`component.Def`), and the
//! names of fields and cases are Tcl values since `ztcl::wasm component`,
//! so a call reads no type from the file and makes no name.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("../interp/interp.zig");
const Interp = interp.Interp;
const value = @import("../value.zig");
const Value = value.Value;
const dict = @import("../dict.zig");
const more = @import("../more.zig");
const scalar = @import("../scalar.zig");
const exec = @import("exec.zig");
const component = @import("component.zig");
const Def = component.Def;
const Prim = component.Prim;
const Ty = component.Ty;
const cmds = @import("component_cmd.zig");
const InstRec = cmds.InstRec;

const Error = exec.Error;

/// Bytes that go to the memory of the component.
const Block = struct {
    /// A range of `Pass.stage`, or bytes of a Tcl value.
    src: union(enum) { stage: usize, data: []const u8 },
    len: u32,
    alignment: u32,
    /// Where the address of the block goes.
    to: union(enum) {
        /// A flat value.
        slot: *u64,
        /// A place in `Pass.stage`.
        at: usize,
        /// The component gave this address for the block.
        fixed: u32,
    },
    addr: u32 = 0,
};

/// A source of bytes: a value in the memory of the component.
const FromMemory = struct {
    bytes: []const u8,

    fn prim(s: FromMemory, p: Prim) u64 {
        return switch (p) {
            .bool, .s8, .u8 => s.bytes[0],
            .s16, .u16 => std.mem.readInt(u16, s.bytes[0..2], .little),
            .s32, .u32, .f32, .char => std.mem.readInt(u32, s.bytes[0..4], .little),
            .s64, .u64, .f64 => std.mem.readInt(u64, s.bytes[0..8], .little),
            .string => unreachable,
        };
    }

    /// The address and the length of a text or a list.
    fn pair(s: FromMemory) [2]u32 {
        return .{ std.mem.readInt(u32, s.bytes[0..4], .little), std.mem.readInt(u32, s.bytes[4..8], .little) };
    }

    /// The number of a case, or the bits of flags, in `size` bytes.
    fn number(s: FromMemory, size: u32) u32 {
        return switch (size) {
            1 => s.bytes[0],
            2 => std.mem.readInt(u16, s.bytes[0..2], .little),
            else => std.mem.readInt(u32, s.bytes[0..4], .little),
        };
    }

    fn part(s: FromMemory, offset: u32, flat: *usize, def: *const Def) FromMemory {
        _ = flat;
        return .{ .bytes = s.bytes[offset..][0..def.size] };
    }
};

/// A source of flat values: the parameters of an import, or a result.
const FromFlat = struct {
    slots: []const u64,

    fn prim(s: FromFlat, p: Prim) u64 {
        _ = p;
        return s.slots[0];
    }

    fn pair(s: FromFlat) [2]u32 {
        return .{ @truncate(s.slots[0]), @truncate(s.slots[1]) };
    }

    fn number(s: FromFlat, size: u32) u32 {
        _ = size;
        return @truncate(s.slots[0]);
    }

    fn part(s: FromFlat, offset: u32, flat: *usize, def: *const Def) FromFlat {
        _ = offset;
        defer flat.* += def.flat.len;
        return .{ .slots = s.slots[flat.*..][0..def.flat.len] };
    }
};

/// A target in `Pass.stage`, which has zero bytes there.
const ToStage = struct {
    p: *Pass,
    at: usize,

    fn put(s: ToStage, size: u32, x: u64) void {
        const b = s.p.stage.items[s.at..];
        switch (size) {
            1 => b[0] = @truncate(x),
            2 => std.mem.writeInt(u16, b[0..2], @truncate(x), .little),
            4 => std.mem.writeInt(u32, b[0..4], @truncate(x), .little),
            else => std.mem.writeInt(u64, b[0..8], x, .little),
        }
    }

    /// The block `b` with its length, and its address in the second step.
    fn point(s: ToStage, b: Block, count: u32) Error!void {
        std.mem.writeInt(u32, s.p.stage.items[s.at + 4 ..][0..4], count, .little);
        var x = b;
        x.to = .{ .at = s.at };
        try s.p.blocks.append(s.p.it.alloc(), x);
    }

    fn part(s: ToStage, offset: u32, flat: *usize, def: *const Def) ToStage {
        _ = flat;
        _ = def;
        return .{ .p = s.p, .at = s.at + offset };
    }
};

/// A target of flat values, which are zero.
const ToFlat = struct {
    p: *Pass,
    slots: []u64,

    fn put(s: ToFlat, size: u32, x: u64) void {
        _ = size;
        s.slots[0] = x;
    }

    fn point(s: ToFlat, b: Block, count: u32) Error!void {
        s.slots[1] = count;
        var x = b;
        x.to = .{ .slot = &s.slots[0] };
        try s.p.blocks.append(s.p.it.alloc(), x);
    }

    fn part(s: ToFlat, offset: u32, flat: *usize, def: *const Def) ToFlat {
        _ = offset;
        defer flat.* += def.flat.len;
        return .{ .p = s.p, .slots = s.slots[flat.*..][0..def.flat.len] };
    }
};

/// The values of one call in one direction.
pub const Pass = struct {
    r: *InstRec,
    it: *Interp,
    c: *const component.Component,
    opts: component.Options,
    /// The bytes that the host makes, and the blocks for the memory, in the
    /// order in which the component gives their places.
    stage: std.ArrayList(u8) = .empty,
    blocks: std.ArrayList(Block) = .empty,

    pub fn init(r: *InstRec, opts: component.Options) Pass {
        return .{ .r = r, .it = r.it, .c = r.comp.c, .opts = opts };
    }

    // ---- Errors ----

    /// The result of a Tcl function. Its error waits in `State.pending`
    /// until the call of the store ends.
    pub fn tcl(p: *const Pass, x: anytype) Error!@typeInfo(@TypeOf(x)).error_union.payload {
        return x catch |e| {
            if (e == error.OutOfMemory) return error.OutOfMemory;
            p.r.st.pending = e;
            return error.HostError;
        };
    }

    fn fail(p: *const Pass, code: []const u8, comptime fmt: []const u8, args: anytype) Error {
        const e: interp.Error = p.it.failCode(code, fmt, args);
        _ = try p.tcl(@as(interp.Error!void, e));
        unreachable;
    }

    /// The component broke a rule of the canonical ABI.
    pub fn trap(p: *const Pass, comptime text: []const u8) Error {
        return p.fail("ZTCL WASM TRAP {" ++ text ++ "}", "wasm trap: " ++ text, .{});
    }

    /// `v` is not a value of the type `what`.
    fn wrong(p: *const Pass, what: []const u8, v: Value) Error {
        const s = try p.tcl(p.it.str(v));
        if (s.len <= 80) return p.fail("ZTCL WASM VALUE", "expected {s} but got \"{s}\"", .{ what, s });
        var n: usize = 77;
        while (n > 0 and s[n] & 0xc0 == 0x80) n -= 1;
        return p.fail("ZTCL WASM VALUE", "expected {s} but got \"{s}...\"", .{ what, s[0..n] });
    }

    fn takeBytes(p: *const Pass, n: u64) Error!void {
        if (n > p.r.left) return p.fail("ZTCL WASM MOST", "the values of the call have more bytes than its limit (-most)", .{});
        p.r.left -= n;
        try p.r.st.store.bulk(n);
    }

    /// Counts the bytes of a list, and one compute unit for each item. The
    /// result is at most the limit of the call.
    fn takeItems(p: *const Pass, count: usize, size: u32) Error!u32 {
        const n = @as(u64, count) *| size;
        try p.takeBytes(n);
        try p.r.st.store.spend(count);
        return @intCast(n);
    }

    fn defOf(p: *const Pass, ty: Ty) *const Def {
        return &p.c.defs.items[ty];
    }

    fn namesOf(p: *const Pass, ty: Ty) []const Value {
        return p.r.comp.names[ty];
    }

    fn isBytes(p: *const Pass, ty: Ty) bool {
        const k = p.defOf(ty).kind;
        return k == .prim and k.prim == .u8;
    }

    // ---- Into the component ----

    /// Puts the arguments of a call in `slots`, the parameters of the core
    /// function. Marks the instance as broken before its code runs.
    pub fn lowerParams(p: *Pass, f: component.FuncDef, args: []const Value, slots: []u64) Error!void {
        if (f.flat.len <= component.max_flat_params) {
            const to: ToFlat = .{ .p = p, .slots = slots };
            var flat: usize = 0;
            for (f.params, args) |x, v| try p.lower(x.ty, v, to.part(0, &flat, p.defOf(x.ty)));
        } else {
            const at = try p.room(f.size);
            try p.blocks.append(p.it.alloc(), .{ .src = .{ .stage = at }, .len = f.size, .alignment = f.alignment, .to = .{ .slot = &slots[0] } });
            for (f.params, args, f.offsets) |x, v, o| try p.lower(x.ty, v, ToStage{ .p = p, .at = at + o });
        }
        if (p.blocks.items.len == 0) return;
        p.r.broken = true;
        try p.commit();
    }

    /// Puts the result `v` of a Tcl command in `results`, or at the address
    /// that the component gave in the last of `args`.
    pub fn lowerResult(p: *Pass, f: component.FuncDef, v: Value, args: []const u64, results: []u64) Error!void {
        const ty = f.result orelse return;
        const def = p.defOf(ty);
        if (def.flat.len <= component.max_flat_results) {
            try p.lower(ty, v, ToFlat{ .p = p, .slots = results });
        } else {
            const at = try p.room(def.size);
            try p.blocks.append(p.it.alloc(), .{ .src = .{ .stage = at }, .len = def.size, .alignment = def.alignment, .to = .{ .fixed = @truncate(args[args.len - 1]) } });
            try p.lower(ty, v, ToStage{ .p = p, .at = at });
        }
        try p.commit();
    }

    /// `n` zero bytes at the end of `stage`, which count for the limit.
    fn room(p: *Pass, n: u32) Error!usize {
        try p.takeBytes(n);
        return p.zeros(n);
    }

    fn zeros(p: *Pass, n: u32) Error!usize {
        const at = p.stage.items.len;
        try p.stage.appendNTimes(p.it.alloc(), 0, n);
        return at;
    }

    /// The second step: each block gets its place, and then its bytes. No
    /// code of the component runs after the first copy.
    fn commit(p: *Pass) Error!void {
        for (p.blocks.items) |*b| {
            b.addr = switch (b.to) {
                .fixed => |x| x,
                else => try p.realloc(b.alignment, b.len),
            };
            if (b.addr % b.alignment != 0) return p.trap("unaligned pointer");
            switch (b.to) {
                .slot => |x| x.* = b.addr,
                .at => |x| std.mem.writeInt(u32, p.stage.items[x..][0..4], b.addr, .little),
                .fixed => {},
            }
        }
        if (p.blocks.items.len == 0) return;
        const mem = p.memory();
        for (p.blocks.items) |b| {
            const to = try mem.at(b.addr, 0, b.len);
            @memcpy(to[0..b.len], switch (b.src) {
                .stage => |x| p.stage.items[x..][0..b.len],
                .data => |d| d,
            });
        }
    }

    /// Asks the component for `n` bytes of its memory. It cannot call an
    /// import there.
    fn realloc(p: *Pass, alignment: u32, n: u32) Error!u32 {
        const outer = p.r.closed;
        p.r.closed = true;
        defer p.r.closed = outer;
        var out: [1]u64 = undefined;
        try p.r.st.store.invoke(cmds.coreFunc(p.r, p.opts.realloc.?), &.{ 0, 0, alignment, n }, &out);
        return @truncate(out[0]);
    }

    fn memory(p: *const Pass) *exec.Memory {
        return cmds.externOf(p.r, p.opts.mem.?).mem;
    }

    /// Checks `v` against its type and writes it to `to`.
    fn lower(p: *Pass, ty: Ty, v: Value, to: anytype) Error!void {
        const def = p.defOf(ty);
        var flat: usize = 0;
        switch (def.kind) {
            .prim => |x| if (x == .string) {
                const s = try p.textOf(v);
                try p.takeBytes(s.len);
                try to.point(.{ .src = .{ .data = s }, .len = @intCast(s.len), .alignment = 1, .to = undefined }, @intCast(s.len));
            } else to.put(def.size, try p.lowerPrim(x, v)),
            .record => |fs| {
                const names = p.namesOf(ty);
                const items = try p.tcl(dict.flatPairs(p.it, v));
                const same = try p.sameNames(names, items);
                if (!same and try p.countOf(v) != fs.len) return p.wrongFields(names, v);
                for (fs, names, def.offsets, 0..) |f, name, o, i| {
                    const x = if (same) items[2 * i + 1] else try p.tcl(dict.getIfExists(p.it, v, name)) orelse return p.wrongFields(names, v);
                    try p.lower(f.ty, x, to.part(o, &flat, p.defOf(f.ty)));
                }
            },
            .tuple => |ts| {
                const items = try p.tcl(p.it.list(v));
                if (items.len != ts.len) return p.fail("ZTCL WASM VALUE", "expected a tuple of {d} values but got {d}", .{ ts.len, items.len });
                for (ts, items, def.offsets) |x, item, o| try p.lower(x, item, to.part(o, &flat, p.defOf(x)));
            },
            .variant => |cs| {
                const x = try p.caseOf(def, ty, v);
                try p.lowerCase(def, cs.len, x.index, cs[x.index].ty, v, x.payload, to);
            },
            .result => |t| {
                const x = try p.caseOf(def, ty, v);
                try p.lowerCase(def, 2, x.index, if (x.index == 0) t.ok else t.err, v, x.payload, to);
            },
            .option => |t| {
                const items = try p.tcl(p.it.list(v));
                if (items.len > 1) return p.wrong("an empty list or a list of one value", v);
                try p.lowerCase(def, 2, @intCast(items.len), if (items.len == 1) t else null, v, if (items.len == 1) items[0] else null, to);
            },
            .@"enum" => to.put(def.size, (try p.nameOf(def, ty, v)) orelse return p.wrongCase(ty, v)),
            .flags => {
                var bits: u32 = 0;
                for (try p.tcl(p.it.list(v))) |x| bits |= @as(u32, 1) << @intCast((try p.nameOf(def, ty, x)) orelse return p.wrongCase(ty, x));
                to.put(def.size, bits);
            },
            .list => |t| try p.lowerList(t, v, to),
        }
    }

    fn lowerList(p: *Pass, t: Ty, v: Value, to: anytype) Error!void {
        if (p.isBytes(t)) {
            const b = try p.tcl(more.bytesStrict(p.it, v));
            try p.takeBytes(b.len);
            return to.point(.{ .src = .{ .data = b }, .len = @intCast(b.len), .alignment = 1, .to = undefined }, @intCast(b.len));
        }
        const items = try p.tcl(p.it.list(v));
        const item = p.defOf(t);
        const n = try p.takeItems(items.len, item.size);
        const at = try p.zeros(n);
        try to.point(.{ .src = .{ .stage = at }, .len = n, .alignment = item.alignment, .to = undefined }, @intCast(items.len));
        for (items, 0..) |x, i| try p.lower(t, x, ToStage{ .p = p, .at = at + i * item.size });
    }

    /// Writes the number of a case, and its value when the case has one.
    fn lowerCase(p: *Pass, def: *const Def, cases: usize, index: u32, ty: ?Ty, v: Value, payload: ?Value, to: anytype) Error!void {
        to.put(component.discSize(cases), index);
        const t = ty orelse {
            if (payload != null) return p.wrong("a case with no value", v);
            return;
        };
        var flat: usize = 1;
        try p.lower(t, payload orelse return p.wrong("a case and its value", v), to.part(def.payload, &flat, p.defOf(t)));
    }

    /// The case that `v` names: `NAME`, or `NAME VALUE`.
    fn caseOf(p: *Pass, def: *const Def, ty: Ty, v: Value) Error!struct { index: u32, payload: ?Value } {
        const items = try p.tcl(p.it.list(v));
        if (items.len == 0) return p.wrongCase(ty, v);
        if (items.len > 2) return p.wrong("a case, or a list of a case and its value", v);
        const i = (try p.nameOf(def, ty, items[0])) orelse return p.wrongCase(ty, items[0]);
        return .{ .index = i, .payload = if (items.len == 2) items[1] else null };
    }

    fn nameOf(p: *Pass, def: *const Def, ty: Ty, v: Value) Error!?u32 {
        const s = try p.tcl(p.it.str(v));
        if (def.index.count() > 0) return def.index.get(s);
        for (p.namesOf(ty), 0..) |n, i| if (std.mem.eql(u8, n.str, s)) return @intCast(i);
        return null;
    }

    fn wrongCase(p: *Pass, ty: Ty, v: Value) Error {
        return p.wrong(try p.oneOf("one of", p.namesOf(ty)), v);
    }

    fn wrongFields(p: *Pass, names: []const Value, v: Value) Error {
        return p.wrong(try p.oneOf("a dict with the keys", names), v);
    }

    fn oneOf(p: *Pass, what: []const u8, names: []const Value) Error![]const u8 {
        const a = p.it.alloc();
        var out: std.ArrayList(u8) = .empty;
        try out.appendSlice(a, what);
        for (names, 0..) |n, i| {
            if (i == 20) {
                try out.appendSlice(a, ", ...");
                break;
            }
            try out.appendSlice(a, if (i == 0) " " else ", ");
            try out.appendSlice(a, n.str);
        }
        return out.items;
    }

    /// True when the dict has the names of the record in their order, as
    /// the dicts of `lift` have them.
    fn sameNames(p: *Pass, names: []const Value, items: []const Value) Error!bool {
        if (items.len != 2 * names.len) return false;
        for (names, 0..) |n, i| {
            const s = try p.tcl(p.it.str(items[2 * i]));
            if (s.ptr != n.str.ptr and !std.mem.eql(u8, s, n.str)) return false;
        }
        return true;
    }

    fn countOf(p: *Pass, v: Value) Error!usize {
        return @intCast((try p.tcl(dict.sizeOf(p.it, v))).int);
    }

    /// The bytes of a text in UTF-8.
    fn textOf(p: *Pass, v: Value) Error![]const u8 {
        const s = try p.tcl(p.it.str(v));
        if (std.unicode.utf8ValidateSlice(s)) return s;
        // Some commands give the character NUL as the two bytes C0 80.
        const n = std.mem.count(u8, s, "\xc0\x80");
        const out = try p.it.alloc().alloc(u8, s.len - n);
        _ = std.mem.replace(u8, s, "\xc0\x80", "\x00", out);
        if (!std.unicode.utf8ValidateSlice(out)) return p.fail("ZTCL WASM VALUE", "the text has a surrogate, which is no character of UTF-8", .{});
        return out;
    }

    /// The core value of `v`.
    fn lowerPrim(p: *Pass, t: Prim, v: Value) Error!u64 {
        switch (t) {
            .bool => {
                if (v == .int and v.int >> 1 == 0) return @intCast(v.int);
                return @intFromBool(scalar.booleanWord(try p.tcl(p.it.str(v))) orelse return p.wrong("bool", v));
            },
            .s8 => return p.signed(i8, t, v),
            .s16 => return p.signed(i16, t, v),
            .s32 => return p.signed(i32, t, v),
            .s64 => return p.signed(i64, t, v),
            .u8, .u16, .u32 => {
                const n = v.asIntStrict() orelse return p.wrong(@tagName(t), v);
                const max: i64 = switch (t) {
                    .u8 => 0xff,
                    .u16 => 0xffff,
                    else => 0xffff_ffff,
                };
                if (n < 0 or n > max) return p.wrong(@tagName(t), v);
                return @intCast(n);
            },
            .u64 => {
                if (v.asIntStrict()) |n| return if (n < 0) p.wrong("u64", v) else @intCast(n);
                return std.fmt.parseInt(u64, try p.tcl(p.it.str(v)), 10) catch p.wrong("u64", v);
            },
            .f32, .f64 => {
                const d: f64 = switch (v.asNumber() orelse return p.wrong(@tagName(t), v)) {
                    .int => |x| @floatFromInt(x),
                    .double => |x| x,
                    else => unreachable,
                };
                return if (t == .f32) @as(u32, @bitCast(@as(f32, @floatCast(d)))) else @bitCast(d);
            },
            .char => {
                const s = try p.tcl(p.it.str(v));
                if (std.mem.eql(u8, s, "\xc0\x80")) return 0;
                const n = std.unicode.utf8ByteSequenceLength(if (s.len > 0) s[0] else 0xff) catch return p.wrong("char", v);
                if (n != s.len) return p.wrong("char", v);
                return std.unicode.utf8Decode(s) catch p.wrong("char", v);
            },
            .string => unreachable,
        }
    }

    fn signed(p: *Pass, comptime T: type, t: Prim, v: Value) Error!u64 {
        const n = v.asIntStrict() orelse return p.wrong(@tagName(t), v);
        const x = std.math.cast(T, n) orelse return p.wrong(@tagName(t), v);
        if (T == i64) return @bitCast(n);
        return @as(u32, @bitCast(@as(i32, x)));
    }

    // ---- Out of the component ----

    /// The result of a call. `results` are the results of the core function.
    pub fn liftResult(p: *const Pass, f: component.FuncDef, results: []const u64) Error!Value {
        const ty = f.result orelse return Value.empty;
        const def = p.defOf(ty);
        if (def.flat.len <= component.max_flat_results) return p.lift(ty, FromFlat{ .slots = results });
        return p.lift(ty, FromMemory{ .bytes = try p.bytesAt(@truncate(results[0]), def.size, def.alignment) });
    }

    /// Fills `out` with the arguments that the component gives an import.
    pub fn liftParams(p: *const Pass, f: component.FuncDef, args: []const u64, out: []Value) Error!void {
        if (f.flat.len <= component.max_flat_params) {
            const from: FromFlat = .{ .slots = args };
            var flat: usize = 0;
            for (f.params, out) |x, *o| o.* = try p.lift(x.ty, from.part(0, &flat, p.defOf(x.ty)));
            return;
        }
        const from: FromMemory = .{ .bytes = try p.bytesAt(@truncate(args[0]), f.size, f.alignment) };
        for (f.params, f.offsets, out) |x, at, *o| o.* = try p.lift(x.ty, FromMemory{ .bytes = from.bytes[at..][0..p.defOf(x.ty).size] });
    }

    /// `n` bytes at an address of the component. The slice is good until
    /// code of the component runs.
    fn bytesAt(p: *const Pass, addr: u32, n: u32, alignment: u32) Error![]const u8 {
        if (addr % alignment != 0) return p.trap("unaligned pointer");
        return (try p.memory().at(addr, 0, n))[0..n];
    }

    /// The Tcl value of the value at `from`. No code of the component and
    /// no Tcl command runs here.
    fn lift(p: *const Pass, ty: Ty, from: anytype) Error!Value {
        const def = p.defOf(ty);
        const a = p.it.alloc();
        var flat: usize = 0;
        switch (def.kind) {
            .prim => |x| return if (x == .string) p.liftText(from.pair()) else p.liftPrim(x, from.prim(x)),
            .record => |fs| {
                const l = try value.allocList(a, 2 * fs.len);
                for (fs, p.namesOf(ty), def.offsets, 0..) |f, name, o, i| {
                    l.obj.buf[2 * i] = name;
                    l.obj.buf[2 * i + 1] = try p.lift(f.ty, from.part(o, &flat, p.defOf(f.ty)));
                }
                // The decoder checked that each name is there one time.
                l.obj.dict_len = l.len;
                return .{ .list = l };
            },
            .tuple => |ts| {
                const l = try value.allocList(a, ts.len);
                for (ts, def.offsets, 0..) |x, o, i| l.obj.buf[i] = try p.lift(x, from.part(o, &flat, p.defOf(x)));
                return .{ .list = l };
            },
            .variant => |cs| {
                const i = from.number(component.discSize(cs.len));
                if (i >= cs.len) return p.trap("unknown case");
                return p.liftCase(def, ty, i, cs[i].ty, from);
            },
            .result => |t| {
                const i = from.number(1);
                if (i > 1) return p.trap("unknown case");
                return p.liftCase(def, ty, i, if (i == 0) t.ok else t.err, from);
            },
            .option => |t| {
                const i = from.number(1);
                if (i > 1) return p.trap("unknown case");
                if (i == 0) return Value.empty;
                const l = try value.allocList(a, 1);
                flat = 1;
                l.obj.buf[0] = try p.lift(t, from.part(def.payload, &flat, p.defOf(t)));
                return .{ .list = l };
            },
            .@"enum" => |ns| {
                const i = from.number(def.size);
                if (i >= ns.len) return p.trap("unknown case");
                return p.namesOf(ty)[i];
            },
            .flags => |ns| {
                // The bits after the last flag have no name.
                const bits = from.number(def.size) & (@as(u32, 0xffff_ffff) >> @intCast(32 - ns.len));
                if (bits == 0) return Value.empty;
                const l = try value.allocList(a, @popCount(bits));
                var n: usize = 0;
                for (p.namesOf(ty), 0..) |name, i| if (bits >> @intCast(i) & 1 != 0) {
                    l.obj.buf[n] = name;
                    n += 1;
                };
                return .{ .list = l };
            },
            .list => |t| return p.liftList(t, from.pair()),
        }
    }

    fn liftCase(p: *const Pass, def: *const Def, ty: Ty, index: u32, payload: ?Ty, from: anytype) Error!Value {
        const name = p.namesOf(ty)[index];
        const t = payload orelse return name;
        const l = try value.allocList(p.it.alloc(), 2);
        l.obj.buf[0] = name;
        var flat: usize = 1;
        l.obj.buf[1] = try p.lift(t, from.part(def.payload, &flat, p.defOf(t)));
        return .{ .list = l };
    }

    fn liftList(p: *const Pass, t: Ty, at: [2]u32) Error!Value {
        const item = p.defOf(t);
        if (p.isBytes(t)) {
            const from = try p.bytesAt(at[0], at[1], 1);
            try p.takeBytes(from.len);
            return p.tcl(more.bytesValue(p.it, try p.it.alloc().dupe(u8, from)));
        }
        const n = try p.takeItems(at[1], item.size);
        const from = try p.bytesAt(at[0], n, item.alignment);
        if (n == 0) return Value.empty;
        const l = try value.allocList(p.it.alloc(), at[1]);
        for (0..at[1]) |i| l.obj.buf[i] = try p.lift(t, FromMemory{ .bytes = from[i * item.size ..][0..item.size] });
        return .{ .list = l };
    }

    fn liftText(p: *const Pass, at: [2]u32) Error!Value {
        const from = try p.bytesAt(at[0], at[1], 1);
        try p.takeBytes(from.len);
        if (from.len == 0) return Value.empty;
        if (!std.unicode.utf8ValidateSlice(from)) return p.trap("invalid UTF-8");
        return .{ .str = try p.it.alloc().dupe(u8, from) };
    }

    /// The Tcl value of a core value. The bits above a small type are cut
    /// off, as the canonical ABI says.
    fn liftPrim(p: *const Pass, t: Prim, x: u64) Error!Value {
        const w: u32 = @truncate(x);
        return switch (t) {
            .bool => .{ .int = @intFromBool(w != 0) },
            .s8 => .{ .int = @as(i8, @bitCast(@as(u8, @truncate(w)))) },
            .u8 => .{ .int = w & 0xff },
            .s16 => .{ .int = @as(i16, @bitCast(@as(u16, @truncate(w)))) },
            .u16 => .{ .int = w & 0xffff },
            .s32 => .{ .int = @as(i32, @bitCast(w)) },
            .u32 => .{ .int = w },
            .s64 => .{ .int = @bitCast(x) },
            .u64 => if (x <= std.math.maxInt(i64)) .{ .int = @intCast(x) } else .{ .str = try std.fmt.allocPrint(p.it.alloc(), "{d}", .{x}) },
            .f32 => .{ .double = @as(f32, @bitCast(w)) },
            .f64 => .{ .double = @bitCast(x) },
            .char => {
                const out = try p.it.alloc().alloc(u8, 4);
                const n = std.unicode.utf8Encode(std.math.cast(u21, w) orelse return p.trap("invalid character"), out) catch return p.trap("invalid character");
                return .{ .str = out[0..n] };
            },
            .string => unreachable,
        };
    }
};
