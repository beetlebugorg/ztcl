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
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const builtin = @import("builtin");
const interp = @import("../interp/interp.zig");
const mods = @import("../modules.zig");
const cmds = @import("../cmds.zig");
const value = @import("../value.zig");
const fsroot = @import("../fsroot.zig");
const sys = @import("../sys.zig");
const tcmd = @import("../tensor/cmd.zig");
const tv = value.tensor;
const speech = @import("speech.zig");
const stream_mod = @import("stream.zig");
const device = @import("../device.zig");
const fold = @import("fold.zig");
const model = @import("../model.zig");
const tclCommand = @import("../tclcommand.zig").tclCommand;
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
    /// The model command and each open stream hold the handle.
    refs: u32 = 1,
};

/// The entries of the commands that the adapter `tclCommand` makes.
pub const entries = struct {
    pub const families = model.Fn(familyNames, .{ .doc = "The names of the model families that load reads.", .tcl = "ztcl::speech families" });
    pub const digest = model.Fn(fileDigest, .{ .doc = "The SHA-256 of a file in hex.", .tcl = "ztcl::speech::_digest", .args = &.{"path"} });
};

const subs = [_]struct { name: []const u8, f: interp.NativeFn }{
    .{ .name = "_load", .f = cmdLoad },
    .{ .name = "families", .f = tclCommand(entries.families) },
    .{ .name = "_digest", .f = tclCommand(entries.digest) },
};

const modules_list = [_]mods.Module{.{
    .name = "ztcl::speech",
    .version = "0.1",
    .install = install,
    .script = @embedFile("speech.tcl"),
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

/// `families`: the names of the model families.
fn familyNames() []const []const u8 {
    return &speech.families;
}

/// `_digest PATH`: the SHA-256 of the file PATH in hex, read in blocks
/// of 64 KB, for `fetch` and `import` of speech.tcl.
fn fileDigest(it: *Interp, path: []const u8) Error![]const u8 {
    try needFile(it, "digest");
    const fd = try open(it, path);
    defer sys.close(fd);
    var h = std.crypto.hash.sha2.Sha256.init(.{});
    var buf: [1 << 16]u8 = undefined;
    while (true) {
        const n = switch (sys.readFile(fd, &buf)) {
            .n => |x| x,
            .err => |e| return fsroot.posixError(it, e, try std.fmt.allocPrint(it.alloc(), "error reading \"{s}\": ", .{path})),
        };
        if (n == 0) break;
        // The cost of a hash of the bytes, as `ztcl::crypto hash`.
        try cmds.chargeWork(it, n);
        h.update(buf[0..n]);
    }
    var d: [32]u8 = undefined;
    h.final(&d);
    const hex = std.fmt.bytesToHex(d, .lower);
    return it.alloc().dupe(u8, &hex);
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

/// The bytes of PATH, or null when PATH does not exist.
fn readOptional(it: *Interp, a: std.mem.Allocator, path: []const u8) Error!?[]u8 {
    const rel = try fsroot.need(it, path);
    const fd = switch (try fsroot.openRel(it, rel, .{}, 0)) {
        .fd => |fd| fd,
        .err => |e| {
            if (e == .NOENT) return null;
            return fsroot.posixError(it, e, try std.fmt.allocPrint(it.alloc(), "couldn't open \"{s}\": ", .{path}));
        },
    };
    defer sys.close(fd);
    return try readAll(it, a, fd, path, max_text);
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

/// `ztcl::speech load PATH ?-weights file|int8?`.
fn cmdLoad(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    const load_usage = "ztcl::speech load path ?-weights file|int8?";
    if (argv.len != 2 and argv.len != 4) return it.wrongArgs(load_usage);
    var int8 = false;
    if (argv.len == 4) {
        if (!std.mem.eql(u8, try it.str(argv[2]), "-weights")) return fail(it, "bad option \"{s}\": must be -weights", .{try it.str(argv[2])});
        const wv = try it.str(argv[3]);
        if (std.mem.eql(u8, wv, "int8")) int8 = true else if (!std.mem.eql(u8, wv, "file")) return fail(it, "bad weights \"{s}\": must be file or int8", .{wv});
    }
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
    const align_path = try std.fmt.allocPrint(it.alloc(), "{s}/alignment_tokenizer/tokenizer.json", .{dir});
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
    if (int8) h.model.quantize(@max(1, it.tensor_threads)) catch |e| {
        h.model.deinit();
        unmap(&h, gpa);
        return e;
    };
    // The alignment tokenizer of the word times, when the folder has one.
    const al = readOptional(it, gpa, align_path) catch |e| {
        h.model.deinit();
        unmap(&h, gpa);
        return e;
    };
    if (al) |text| {
        defer gpa.free(text);
        h.model.setAligner(text) catch |e| {
            h.model.deinit();
            unmap(&h, gpa);
            return switch (e) {
                error.OutOfMemory => error.OutOfMemory,
                else => fail(it, "ztcl::speech load: the file alignment_tokenizer/tokenizer.json of \"{s}\" is not valid", .{path}),
            };
        };
    }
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
    errdefer release(hp, gpa);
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
    try it.putCommand(a, full, c);
    it.epoch += 1;
    return .{ .str = name };
}

/// Frees each model and stream that a command still holds.
/// `Interp.deinit` and `Interp.reset` call it, before `device.closeAll`:
/// they run no delete callback of a command. The streams go first, then
/// the models that they hold.
pub fn closeAll(it: *Interp) void {
    inline for (.{ streamGone, gone }) |f| {
        var ci = it.commands.iterator();
        while (ci.next()) |e| if (e.value_ptr.*.on_delete) |od| if (od == &f) f(it, e.value_ptr.*);
    }
}

fn gone(it: *Interp, c: *interp.Command) void {
    const h: *Handle = @ptrCast(@alignCast(c.ctx orelse return));
    release(h, it.heap.backing);
    c.ctx = null;
}

fn release(h: *Handle, gpa: std.mem.Allocator) void {
    h.refs -= 1;
    if (h.refs > 0) return;
    h.model.deinit();
    unmap(h, gpa);
    gpa.free(h.path);
    gpa.destroy(h);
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
    if (argv.len < 2) return it.wrongArgs("MODEL transcribe|stream|info|close ?arg ...?");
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
            .{ .str = "words" },      .{ .int = @intFromBool(m.canTimeWords()) },
            .{ .str = "weights" },    .{ .str = if (m.int8) "int8" else "file" },
        };
        return value.newList(it.alloc(), &items);
    }
    if (eql(sub, "transcribe")) return transcribe(it, h, argv[2..]);
    if (eql(sub, "stream")) return openStream(it, h, argv[2..]);
    return fail(it, "bad option \"{s}\": must be close, info, stream, or transcribe", .{sub});
}

/// Mono samples at 16 kHz from a tensor or a list at `rate`.
fn samplesOf(it: *Interp, v: Value, rate: u32) Error![]f32 {
    const gpa = it.heap.backing;
    const src = try floatsOf(it, v);
    if (rate == speech.rate) return src;
    defer gpa.free(src);
    try cmds.chargeWork(it, src.len *| 64);
    return speech.resample(gpa, src, rate) catch |e| audioError(it, e);
}

/// The numbers of a tensor of rank 1 or of a list, in memory of
/// `it.heap.backing`.
fn floatsOf(it: *Interp, v: Value) Error![]f32 {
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
    return src;
}

fn audioError(it: *Interp, e: anyerror) Error {
    return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.TooLong => fail(it, "ztcl::speech: the audio is longer than 20 minutes", .{}),
        else => fail(it, "ztcl::speech: the audio is not a WAV file of PCM or float", .{}),
    };
}

/// The WAV bytes as mono f32 at 16 kHz.
fn monoOf(it: *Interp, bytes: []const u8) Error![]f32 {
    try cmds.chargeWork(it, bytes.len *| 64);
    return speech.monoOfWav(it.heap.backing, bytes) catch |e| audioError(it, e);
}

fn wordValue(it: *Interp, w: speech.Word) Error!Value {
    const d = [_]Value{
        .{ .str = "word" },  .{ .str = try it.alloc().dupe(u8, w.text) },
        .{ .str = "start" }, .{ .double = w.start },
        .{ .str = "end" },   .{ .double = w.end },
    };
    return value.newList(it.alloc(), &d);
}

const usage = "MODEL transcribe FILE|-samples DATA ?-rate HZ? ?-language LANG? ?-mode verbatim|clean? ?-segments BOOLEAN? ?-words BOOLEAN? ?-threads N?";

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
        } else if (eql(opt, "-words")) {
            o.words = try @import("../expr.zig").truthy(it, v);
        } else if (eql(opt, "-segments")) {
            segments = try @import("../expr.zig").truthy(it, v);
        } else if (eql(opt, "-threads")) {
            const n = try it.int(v);
            if (n < 1 or n > 64) return fail(it, "ztcl::speech: -threads must be from 1 to 64", .{});
            o.threads = @intCast(n);
        } else return fail(it, "bad option \"{s}\": must be -language, -mode, -rate, -samples, -segments, -threads, or -words", .{opt});
    }
    if ((file == null) == (samples == null)) return it.wrongArgs(usage);
    if (o.words and !h.model.canTimeWords()) return fail(it, "ztcl::speech: the model has no word head or no alignment tokenizer, so -words is not available", .{});
    o.fold = fold.word;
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
    if (o.words and !segments) {
        var n: usize = 0;
        for (segs) |sg| n += sg.words.len;
        const out = try it.alloc().alloc(Value, n);
        var wi: usize = 0;
        for (segs) |sg| for (sg.words) |w| {
            out[wi] = try wordValue(it, w);
            wi += 1;
        };
        return value.newList(it.alloc(), out);
    }
    if (!segments) {
        const text = try speech.join(gpa, segs);
        defer gpa.free(text);
        return .{ .str = try it.alloc().dupe(u8, text) };
    }
    const out = try it.alloc().alloc(Value, segs.len);
    for (out, segs) |*v, s| {
        const d = [_]Value{
            .{ .str = "start" }, .{ .double = s.start },
            .{ .str = "end" },   .{ .double = s.end },
            .{ .str = "text" },  .{ .str = try it.alloc().dupe(u8, s.text) },
            .{ .str = "words" }, .empty,
        };
        if (!o.words) {
            v.* = try value.newList(it.alloc(), d[0..6]);
            continue;
        }
        var dw = d;
        const ws = try it.alloc().alloc(Value, s.words.len);
        for (ws, s.words) |*x, w| x.* = try wordValue(it, w);
        dw[7] = try value.newList(it.alloc(), ws);
        v.* = try value.newList(it.alloc(), &dw);
    }
    return value.newList(it.alloc(), out);
}

// ---- Live text: MODEL stream (stream.zig) ----

/// A stream command: the stream, the model it holds, and its scripts.
/// The texts of the options are copies, since the worker reads them.
const StreamH = struct {
    stream: ?*stream_mod.Stream,
    model: *Handle,
    it: *Interp,
    partial: []u8,
    final: []u8,
    /// The script of the end of each utterance, with `-end`.
    end: []u8,
    language: ?[]u8,
    mode: []u8,
    /// The calls of `deliver` that run now. A script of the stream can
    /// delete the command: `gone` is then true, and the last `deliver`
    /// frees the record.
    busy: u32 = 0,
    gone: bool = false,
};

const stream_usage = "MODEL stream ?-rate HZ? ?-language LANG? ?-mode verbatim|clean? ?-threads N? ?-step MS? ?-silence MS? ?-partial SCRIPT? ?-final SCRIPT? ?-end SCRIPT?";

fn openStream(it: *Interp, h: *Handle, args: []const Value) Error!Value {
    const gpa = it.heap.backing;
    var cfg: stream_mod.Config = .{ .opts = .{ .threads = @max(1, it.tensor_threads) } };
    var partial: []const u8 = "";
    var final: []const u8 = "";
    var end: []const u8 = "";
    var language: ?[]const u8 = null;
    var mode: []const u8 = "verbatim";
    if (args.len % 2 != 0) return it.wrongArgs(stream_usage);
    var i: usize = 0;
    while (i < args.len) : (i += 2) {
        const opt = try it.str(args[i]);
        const v = args[i + 1];
        if (eql(opt, "-rate")) {
            const r = try it.int(v);
            if (r < 1000 or r > 384000) return fail(it, "ztcl::speech: -rate must be from 1000 to 384000", .{});
            cfg.rate = @intCast(r);
        } else if (eql(opt, "-language")) {
            const l = try it.str(v);
            language = if (eql(l, "auto")) null else l;
        } else if (eql(opt, "-mode")) {
            mode = try it.str(v);
            if (!eql(mode, "verbatim") and !eql(mode, "clean")) return fail(it, "ztcl::speech: -mode must be verbatim or clean", .{});
        } else if (eql(opt, "-threads")) {
            const n = try it.int(v);
            if (n < 1 or n > 64) return fail(it, "ztcl::speech: -threads must be from 1 to 64", .{});
            cfg.opts.threads = @intCast(n);
        } else if (eql(opt, "-step")) {
            const n = try it.int(v);
            if (n < 100 or n > 10_000) return fail(it, "ztcl::speech: -step must be from 100 to 10000", .{});
            cfg.step_ms = @intCast(n);
        } else if (eql(opt, "-silence")) {
            const n = try it.int(v);
            if (n < 100 or n > 10_000) return fail(it, "ztcl::speech: -silence must be from 100 to 10000", .{});
            cfg.silence_ms = @intCast(n);
        } else if (eql(opt, "-partial")) {
            partial = try it.str(v);
        } else if (eql(opt, "-final")) {
            final = try it.str(v);
        } else if (eql(opt, "-end")) {
            // The text of an utterance goes out whole at its end.
            end = try it.str(v);
            cfg.whole = true;
        } else return fail(it, "bad option \"{s}\": must be -end, -final, -language, -mode, -partial, -rate, -silence, -step, or -threads", .{opt});
    }
    if (language) |l| {
        var known = false;
        for (h.model.languages) |x| known = known or eql(x, l);
        if (!known) return fail(it, "ztcl::speech: unknown language \"{s}\": must be auto or one of the list of \"MODEL info\"", .{l});
    }
    const sh = try gpa.create(StreamH);
    sh.* = .{ .stream = null, .model = h, .it = it, .partial = &.{}, .final = &.{}, .end = &.{}, .language = null, .mode = &.{} };
    // The one release for each error below. Each step accepts a record
    // that is made in part.
    errdefer {
        device.removePoller(it, sh);
        stopStream(sh, gpa);
        freeStreamH(sh, gpa);
    }
    sh.partial = try gpa.dupe(u8, partial);
    sh.final = try gpa.dupe(u8, final);
    sh.end = try gpa.dupe(u8, end);
    if (language) |l| sh.language = try gpa.dupe(u8, l);
    sh.mode = try gpa.dupe(u8, mode);
    cfg.opts.language = sh.language;
    cfg.opts.mode = sh.mode;
    cfg.opts.fold = fold.word;
    sh.stream = stream_mod.Stream.open(std.heap.smp_allocator, h.model, cfg) catch return error.OutOfMemory;
    h.refs += 1;
    try device.addPoller(it, .{ .ctx = sh, .poll = pollStream, .close = closeStream });
    var n: usize = 1;
    var name: []const u8 = undefined;
    while (true) : (n += 1) {
        name = try std.fmt.allocPrint(it.alloc(), "stream{d}", .{n});
        if (it.findCommand(name) == null) break;
    }
    const full = try it.qualify(name);
    const a = it.alloc();
    const c = try a.create(interp.Command);
    c.* = .{ .name = full, .impl = .{ .native = streamCmd }, .ctx = sh, .on_delete = streamGone };
    try it.putCommand(a, full, c);
    it.epoch += 1;
    return .{ .str = name };
}

fn freeStreamH(sh: *StreamH, gpa: std.mem.Allocator) void {
    gpa.free(sh.partial);
    gpa.free(sh.final);
    gpa.free(sh.end);
    if (sh.language) |l| gpa.free(l);
    gpa.free(sh.mode);
    gpa.destroy(sh);
}

/// Stops the worker, and gives back the model.
fn stopStream(sh: *StreamH, gpa: std.mem.Allocator) void {
    const s = sh.stream orelse return;
    s.close();
    sh.stream = null;
    release(sh.model, gpa);
}

/// The interpreter ends: `device.closeAll`. The command stays, with no
/// stream.
fn closeStream(it: *Interp, ctx: *anyopaque) void {
    stopStream(@ptrCast(@alignCast(ctx)), it.heap.backing);
}

fn streamGone(it: *Interp, c: *interp.Command) void {
    const sh: *StreamH = @ptrCast(@alignCast(c.ctx orelse return));
    device.removePoller(it, sh);
    stopStream(sh, it.heap.backing);
    if (sh.busy > 0) sh.gone = true else freeStreamH(sh, it.heap.backing);
    c.ctx = null;
}

fn streamError(it: *Interp, e: anyerror) Error {
    return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.TooLong => fail(it, "ztcl::speech: the stream has more than 10 minutes of audio that waits", .{}),
        else => fail(it, "ztcl::speech: the stream stopped: {s}", .{@errorName(e)}),
    };
}

/// Charges the work of the worker, and runs the script of each result.
/// `cur` is null for `flush`, which runs the scripts at once.
fn deliver(cur: ?*Interp, it: *Interp, sh: *StreamH) Error!bool {
    const s = sh.stream orelse return false;
    sh.busy += 1;
    defer {
        sh.busy -= 1;
        if (sh.gone and sh.busy == 0) freeStreamH(sh, it.heap.backing);
    }
    try cmds.chargeWork(it, s.takeMadds() *| tv.work.madd);
    var list: std.ArrayList(stream_mod.Result) = .empty;
    const sa = std.heap.smp_allocator;
    defer {
        for (list.items) |r| sa.free(r.text);
        list.deinit(sa);
    }
    s.take(&list) catch return error.OutOfMemory;
    var ran = false;
    for (list.items) |r| {
        const script = switch (r.kind) {
            .partial => sh.partial,
            .final => sh.final,
            .end => sh.end,
        };
        if (script.len == 0) continue;
        const d = [_]Value{
            .{ .str = "text" },  .{ .str = try it.alloc().dupe(u8, r.text) },
            .{ .str = "start" }, .{ .double = r.start },
            .{ .str = "end" },   .{ .double = r.end },
        };
        var text: std.ArrayList(u8) = .empty;
        try text.appendSlice(it.alloc(), script);
        try text.append(it.alloc(), ' ');
        try value.appendElement(it.alloc(), &text, try it.str(try value.newList(it.alloc(), &d)), false);
        if (cur) |c| try @import("../event.zig").runEvent(c, it, text.items) else _ = try it.callWords(&.{ .{ .str = "uplevel" }, .{ .str = "#0" }, .{ .str = text.items } });
        ran = true;
        // A script can close the stream.
        if (sh.stream == null) break;
    }
    return ran;
}

fn pollStream(cur: *Interp, it: *Interp, ctx: *anyopaque) Error!bool {
    return deliver(cur, it, @ptrCast(@alignCast(ctx)));
}

fn streamCmd(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    const self = it.findCommand(try it.str(argv[0])) orelse return it.fail("invalid command name", .{});
    const sh: *StreamH = @ptrCast(@alignCast(self.ctx orelse return it.fail("invalid command name", .{})));
    if (argv.len < 2) return it.wrongArgs("STREAM feed|flush|info|close ?arg ...?");
    const sub = try it.str(argv[1]);
    if (eql(sub, "close")) {
        if (argv.len != 2) return it.wrongArgs("STREAM close");
        _ = try it.callWords(&.{ .{ .str = "rename" }, argv[0], .{ .str = "" } });
        return Value.empty;
    }
    const s = sh.stream orelse return fail(it, "ztcl::speech: the stream is closed", .{});
    if (eql(sub, "feed")) {
        if (argv.len != 3) return it.wrongArgs("STREAM feed SAMPLES");
        const x = try floatsOf(it, argv[2]);
        defer it.heap.backing.free(x);
        s.feed(x) catch |e| return streamError(it, e);
        return Value.empty;
    }
    if (eql(sub, "flush")) {
        if (argv.len != 2) return it.wrongArgs("STREAM flush");
        s.flush() catch |e| return streamError(it, e);
        _ = try deliver(null, it, sh);
        return Value.empty;
    }
    if (eql(sub, "info")) {
        if (argv.len != 2) return it.wrongArgs("STREAM info");
        const f = s.info();
        const items = [_]Value{
            .{ .str = "seconds" }, .{ .double = f.seconds },
            .{ .str = "passes" },  .{ .int = f.passes },
            .{ .str = "pass" },    .{ .double = @as(f64, @floatFromInt(f.pass_ns)) / 1e6 },
        };
        return value.newList(it.alloc(), &items);
    }
    return fail(it, "bad option \"{s}\": must be close, feed, flush, or info", .{sub});
}
