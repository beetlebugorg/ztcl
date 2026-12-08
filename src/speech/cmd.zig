//! The commands of `ztcl::speech`: a speech model from its files, and
//! the text of a WAV file or of samples (docs/modules/speech.md).
//!
//! - `load PATH` reads `config.json` and `tokenizer.json` of the folder
//!   PATH (or of the folder of the file PATH), and maps the weights
//!   `model.safetensors` read-only. Each file opens through the folder
//!   jail (`fsroot`), so `load` needs the capability `file`. Where a map
//!   is not possible (the files in memory, Windows), the weights go into
//!   memory of the interpreter.
//! - A model is a command (`speech1`, `speech2`, ...) with the methods
//!   `transcribe`, `info`, and `close`. `rename M {}` closes it too.
//! - The buffers of the model and of each transcript come from the
//!   counting allocator of the interpreter, so the memory limit counts
//!   them. A map of the weights is outside that count. Each stage
//!   charges the compute limit by its count of multiply-adds before it
//!   runs (`speech.Options.charge`).
//! - `transcribe -samples` takes a tensor of f32 or f64 of rank 1 or a
//!   list of numbers, so it needs no capability.
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const builtin = @import("builtin");
const interp = @import("../interp.zig");
const mods = @import("../modules.zig");
const cmds = @import("../cmds.zig");
const value = @import("../value.zig");
const fsroot = @import("../fsroot.zig");
const sys = @import("../sys.zig");
const tcmd = @import("../tensor/cmd.zig");
const tv = value.tensor;
const sound = @import("../audio/sound.zig");
const speech = @import("speech.zig");
const Interp = interp.Interp;
const Error = interp.Error;
const Cmd = interp.Cmd;
const Value = value.Value;

const can_map = builtin.os.tag == .linux or builtin.os.tag == .macos;

/// The largest config or tokenizer file: 64 MB.
const max_text = 64 << 20;

const Handle = struct {
    model: *speech.Model,
    weights: []const u8,
    mapped: bool,
    path: []const u8,
};

const subs = [_]struct { name: []const u8, f: interp.NativeFn }{
    .{ .name = "load", .f = cmdLoad },
    .{ .name = "families", .f = cmdFamilies },
};

const modules_list = [_]mods.Module{.{
    .name = "ztcl::speech",
    .version = "0.1",
    .install = install,
    .script =
    \\namespace eval ::ztcl::speech {
    \\    namespace export *
    \\    namespace ensemble create
    \\}
    ,
}};

pub const modules: []const mods.Module = &modules_list;

fn install(it: *Interp) Error!void {
    inline for (subs) |s| try it.register("ztcl::speech::" ++ s.name, s.f);
}

fn fail(it: *Interp, comptime fmt: []const u8, args: anytype) Error {
    return it.failCode("ZTCL SPEECH", fmt, args);
}

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn cmdFamilies(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 1) return it.wrongArgs("ztcl::speech families");
    var items: [speech.families.len]Value = undefined;
    for (&items, speech.families) |*o, n| o.* = .{ .str = n };
    return value.newList(it.alloc(), &items);
}

fn needFile(it: *Interp, what: []const u8) Error!void {
    if (it.capabilities & @backingInt(interp.Capability.file) == 0) {
        return fail(it, "ztcl::speech {s}: a file needs the capability \"file\"", .{what});
    }
}

/// Opens PATH through the folder jail.
fn open(it: *Interp, path: []const u8) Error!sys.Fd {
    const rel = try fsroot.need(it, path);
    return switch (try fsroot.openRel(it, rel, .{}, 0)) {
        .fd => |fd| fd,
        .err => |e| fsroot.posixError(it, e, try std.fmt.allocPrint(it.alloc(), "couldn't open \"{s}\": ", .{path})),
    };
}

/// The bytes of the file, in memory of `a`, at most `most` bytes.
fn readAll(it: *Interp, a: std.mem.Allocator, fd: sys.Fd, path: []const u8, most: usize) Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    var buf: [1 << 16]u8 = undefined;
    while (true) {
        const n = switch (sys.readFile(fd, &buf)) {
            .n => |x| x,
            .err => |e| return fsroot.posixError(it, e, try std.fmt.allocPrint(it.alloc(), "error reading \"{s}\": ", .{path})),
        };
        if (n == 0) break;
        if (out.items.len + n > most) return fail(it, "ztcl::speech: the file \"{s}\" is larger than {d} bytes", .{ path, most });
        try out.appendSlice(a, buf[0..n]);
    }
    return out.toOwnedSlice(a);
}

fn readPath(it: *Interp, a: std.mem.Allocator, path: []const u8, most: usize) Error![]u8 {
    const fd = try open(it, path);
    defer sys.close(fd);
    return readAll(it, a, fd, path, most);
}

/// The weights: a read-only map of the file, or a copy in memory.
fn weightsOf(it: *Interp, path: []const u8, mapped: *bool) Error![]const u8 {
    const fd = try open(it, path);
    defer sys.close(fd);
    if (comptime can_map) map: {
        const size = switch (fsroot.statFd(fd)) {
            .ok => |info| info.size,
            .err => break :map,
        };
        if (size == 0 or size > std.math.maxInt(usize)) break :map;
        const m = std.posix.mmap(null, @intCast(size), .{ .READ = true }, .{ .TYPE = .PRIVATE }, fd, 0) catch break :map;
        mapped.* = true;
        return m;
    }
    mapped.* = false;
    return readAll(it, it.heap.backing, fd, path, std.math.maxInt(usize));
}

fn unmap(h: *const Handle, gpa: std.mem.Allocator) void {
    if (h.mapped) {
        if (comptime can_map) {
            const p: [*]align(std.heap.page_size_min) const u8 = @ptrCast(@alignCast(h.weights.ptr));
            std.posix.munmap(p[0..h.weights.len]);
        }
    } else gpa.free(h.weights);
}

/// `ztcl::speech load PATH`.
fn cmdLoad(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2) return it.wrongArgs("ztcl::speech load path");
    try needFile(it, "load");
    const path = try it.str(argv[1]);
    const gpa = it.heap.backing;
    // A folder, or a file in the folder.
    const dir = if (std.mem.endsWith(u8, path, ".safetensors")) std.fs.path.dirname(path) orelse "." else path;
    const weights_path = if (dir.ptr == path.ptr and dir.len == path.len) try std.fmt.allocPrint(it.alloc(), "{s}/model.safetensors", .{dir}) else path;
    const config = try readPath(it, gpa, try std.fmt.allocPrint(it.alloc(), "{s}/config.json", .{dir}), max_text);
    defer gpa.free(config);
    const tokenizer = try readPath(it, gpa, try std.fmt.allocPrint(it.alloc(), "{s}/tokenizer.json", .{dir}), max_text);
    defer gpa.free(tokenizer);
    var mapped = false;
    const weights = try weightsOf(it, weights_path, &mapped);
    var h: Handle = .{ .model = undefined, .weights = weights, .mapped = mapped, .path = undefined };
    h.model = speech.Model.load(gpa, config, tokenizer, weights) catch |e| {
        unmap(&h, gpa);
        return switch (e) {
            error.OutOfMemory => error.OutOfMemory,
            error.UnknownFamily => fail(it, "ztcl::speech load: the model of \"{s}\" is of no known family (ztcl::speech families)", .{path}),
            error.BadConfig => fail(it, "ztcl::speech load: the file config.json of \"{s}\" is not valid for its family", .{path}),
            error.BadTokenizer => fail(it, "ztcl::speech load: the file tokenizer.json of \"{s}\" is not valid", .{path}),
            else => fail(it, "ztcl::speech load: the weights \"{s}\" are not valid for the config", .{weights_path}),
        };
    };
    const hp = gpa.create(Handle) catch |e| {
        h.model.deinit();
        unmap(&h, gpa);
        return e;
    };
    h.path = gpa.dupe(u8, path) catch |e| {
        gpa.destroy(hp);
        h.model.deinit();
        unmap(&h, gpa);
        return e;
    };
    hp.* = h;
    var n: usize = 1;
    var name: []const u8 = undefined;
    while (true) : (n += 1) {
        name = try std.fmt.allocPrint(it.alloc(), "speech{d}", .{n});
        if (it.findCommand(name) == null) break;
    }
    const full = try it.qualify(name);
    const a = it.alloc();
    const c = try a.create(interp.Command);
    c.* = .{ .name = full, .impl = .{ .native = modelCmd }, .ctx = hp, .on_delete = gone };
    try it.commands.put(a, full, c);
    it.epoch += 1;
    return .{ .str = name };
}

fn gone(it: *Interp, c: *interp.Command) void {
    const h: *Handle = @ptrCast(@alignCast(c.ctx orelse return));
    const gpa = it.heap.backing;
    h.model.deinit();
    unmap(h, gpa);
    gpa.free(h.path);
    gpa.destroy(h);
    c.ctx = null;
}

const Charge = struct {
    it: *Interp,
    err: ?Error = null,

    fn f(ctx: ?*anyopaque, madds: usize) anyerror!void {
        const c: *Charge = @ptrCast(@alignCast(ctx.?));
        cmds.chargeWork(c.it, madds *| tv.work.madd) catch |e| {
            c.err = e;
            return e;
        };
    }
};

fn modelCmd(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    const self = it.findCommand(try it.str(argv[0])) orelse return it.fail("invalid command name", .{});
    const h: *Handle = @ptrCast(@alignCast(self.ctx orelse return it.fail("invalid command name", .{})));
    if (argv.len < 2) return it.wrongArgs("MODEL transcribe|info|close ?arg ...?");
    const sub = try it.str(argv[1]);
    if (eql(sub, "close")) {
        if (argv.len != 2) return it.wrongArgs("MODEL close");
        _ = try it.callWords(&.{ .{ .str = "rename" }, argv[0], .{ .str = "" } });
        return Value.empty;
    }
    if (eql(sub, "info")) {
        if (argv.len != 2) return it.wrongArgs("MODEL info");
        const m = h.model;
        var langs = try it.alloc().alloc(Value, m.languages.len);
        for (langs, m.languages) |*o, l| o.* = .{ .str = l };
        _ = &langs;
        const items = [_]Value{
            .{ .str = "family" },     .{ .str = @tagName(m.family) },
            .{ .str = "path" },       .{ .str = h.path },
            .{ .str = "parameters" }, .{ .int = @intCast(m.params) },
            .{ .str = "languages" },  try value.newList(it.alloc(), langs),
            .{ .str = "rate" },       .{ .int = speech.rate },
            .{ .str = "mapped" },     .{ .int = @intFromBool(h.mapped) },
        };
        return value.newList(it.alloc(), &items);
    }
    if (eql(sub, "transcribe")) return transcribe(it, h, argv[2..]);
    return fail(it, "bad option \"{s}\": must be close, info, or transcribe", .{sub});
}

/// Mono samples at 16 kHz from a tensor or a list at `rate`.
fn samplesOf(it: *Interp, v: Value, rate: u32) Error![]f32 {
    const gpa = it.heap.backing;
    var src: []f32 = undefined;
    if (v == .tensor or (v == .str and std.mem.startsWith(u8, v.str, "tensor "))) {
        const t = try tcmd.tensorOf(it, v);
        if (t.rank != 1) return fail(it, "ztcl::speech: -samples needs a tensor of rank 1", .{});
        try cmds.chargeWork(it, t.count *| tv.work.copy);
        src = try gpa.alloc(f32, t.count);
        switch (t.dtype) {
            .f32 => @memcpy(src, @as([*]const f32, @ptrCast(@alignCast(t.data)))[0..t.count]),
            .f64 => for (src, @as([*]const f64, @ptrCast(@alignCast(t.data)))[0..t.count]) |*o, x| {
                o.* = @floatCast(x);
            },
            else => {
                gpa.free(src);
                return fail(it, "ztcl::speech: -samples needs a tensor of f32 or f64", .{});
            },
        }
    } else {
        const items = v.asList(it.alloc()) catch return it.listError(v);
        try cmds.chargeEntries(it, items.len);
        src = try gpa.alloc(f32, items.len);
        errdefer gpa.free(src);
        for (src, items) |*o, x| o.* = @floatCast(try it.real(x));
    }
    if (rate == speech.rate) return src;
    defer gpa.free(src);
    // Resample with the code of the WAV reader: a mono WAV of f32.
    const bytes = try floatWav(gpa, rate, src);
    defer gpa.free(bytes);
    return monoOf(it, bytes);
}

fn floatWav(gpa: std.mem.Allocator, rate: u32, x: []const f32) ![]u8 {
    const data = x.len * 4;
    const b = try gpa.alloc(u8, 44 + data);
    @memcpy(b[0..4], "RIFF");
    std.mem.writeInt(u32, b[4..8], @intCast(36 + data), .little);
    @memcpy(b[8..16], "WAVEfmt ");
    std.mem.writeInt(u32, b[16..20], 16, .little);
    std.mem.writeInt(u16, b[20..22], 3, .little);
    std.mem.writeInt(u16, b[22..24], 1, .little);
    std.mem.writeInt(u32, b[24..28], rate, .little);
    std.mem.writeInt(u32, b[28..32], rate * 4, .little);
    std.mem.writeInt(u16, b[32..34], 4, .little);
    std.mem.writeInt(u16, b[34..36], 32, .little);
    @memcpy(b[36..40], "data");
    std.mem.writeInt(u32, b[40..44], @intCast(data), .little);
    @memcpy(b[44..], std.mem.sliceAsBytes(x));
    return b;
}

/// The WAV bytes as mono f32 at 16 kHz.
fn monoOf(it: *Interp, bytes: []const u8) Error![]f32 {
    const gpa = it.heap.backing;
    try cmds.chargeWork(it, bytes.len *| 64);
    const stereo = sound.fromWav(gpa, bytes, speech.rate) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.BadWav => return fail(it, "ztcl::speech: the audio is not a WAV file of PCM or float", .{}),
        error.TooLong => return fail(it, "ztcl::speech: the audio is longer than 20 minutes", .{}),
    };
    defer gpa.free(stereo);
    const mono = try gpa.alloc(f32, stereo.len / 2);
    for (mono, 0..) |*s, i| s.* = (stereo[2 * i] + stereo[2 * i + 1]) / 2;
    return mono;
}

const usage = "MODEL transcribe FILE|-samples DATA ?-rate HZ? ?-language LANG? ?-mode verbatim|clean? ?-segments BOOLEAN? ?-threads N?";

fn transcribe(it: *Interp, h: *Handle, args: []const Value) Error!Value {
    if (args.len == 0) return it.wrongArgs(usage);
    const gpa = it.heap.backing;
    var o: speech.Options = .{ .threads = @max(1, it.tensor_threads) };
    var file: ?[]const u8 = null;
    var samples: ?Value = null;
    var rate: u32 = speech.rate;
    var segments = false;
    var i: usize = 0;
    if (!std.mem.startsWith(u8, try it.str(args[0]), "-")) {
        file = try it.str(args[0]);
        i = 1;
    }
    while (i < args.len) : (i += 2) {
        if (i + 1 >= args.len) return it.wrongArgs(usage);
        const opt = try it.str(args[i]);
        const v = args[i + 1];
        if (eql(opt, "-samples")) {
            samples = v;
        } else if (eql(opt, "-rate")) {
            const r = try it.int(v);
            if (r < 1000 or r > 384000) return fail(it, "ztcl::speech: -rate must be from 1000 to 384000", .{});
            rate = @intCast(r);
        } else if (eql(opt, "-language")) {
            const l = try it.str(v);
            o.language = if (eql(l, "auto")) null else l;
        } else if (eql(opt, "-mode")) {
            o.mode = try it.str(v);
            if (!eql(o.mode, "verbatim") and !eql(o.mode, "clean")) return fail(it, "ztcl::speech: -mode must be verbatim or clean", .{});
        } else if (eql(opt, "-segments")) {
            segments = try @import("../expr.zig").truthy(it, v);
        } else if (eql(opt, "-threads")) {
            const n = try it.int(v);
            if (n < 1 or n > 64) return fail(it, "ztcl::speech: -threads must be from 1 to 64", .{});
            o.threads = @intCast(n);
        } else return fail(it, "bad option \"{s}\": must be -language, -mode, -rate, -samples, -segments, or -threads", .{opt});
    }
    if ((file == null) == (samples == null)) return it.wrongArgs(usage);
    const mono = if (samples) |v| try samplesOf(it, v, rate) else blk: {
        try needFile(it, "transcribe");
        const bytes = try readPath(it, gpa, file.?, 1 << 30);
        defer gpa.free(bytes);
        break :blk try monoOf(it, bytes);
    };
    defer gpa.free(mono);
    var ch: Charge = .{ .it = it };
    o.charge = Charge.f;
    o.charge_ctx = &ch;
    const segs = h.model.transcribe(gpa, mono, o) catch |e| {
        if (ch.err) |x| return x;
        return switch (e) {
            error.OutOfMemory => error.OutOfMemory,
            error.UnknownLanguage => fail(it, "ztcl::speech: unknown language \"{s}\": must be auto or one of the list of \"MODEL info\"", .{o.language.?}),
            error.TooLong => fail(it, "ztcl::speech: the audio is longer than 10 minutes", .{}),
            else => fail(it, "ztcl::speech: {s}", .{@errorName(e)}),
        };
    };
    defer speech.freeSegments(gpa, segs);
    if (!segments) {
        var text: std.ArrayList(u8) = .empty;
        for (segs, 0..) |s, j| {
            if (j > 0 and s.text.len > 0 and text.items.len > 0) try text.append(it.alloc(), ' ');
            try text.appendSlice(it.alloc(), s.text);
        }
        return .{ .str = text.items };
    }
    const out = try it.alloc().alloc(Value, segs.len);
    for (out, segs) |*v, s| {
        const d = [_]Value{
            .{ .str = "start" }, .{ .double = s.start },
            .{ .str = "end" },   .{ .double = s.end },
            .{ .str = "text" },  .{ .str = try it.alloc().dupe(u8, s.text) },
        };
        v.* = try value.newList(it.alloc(), &d);
    }
    return value.newList(it.alloc(), out);
}
