//! The C ABI of the speech core (`speech.zig`), for the C, Go, and Rust
//! bindings (bindings/c/ztcl/speech.h). It has no Tcl text: each call
//! goes to the same Zig functions as the Tcl command `ztcl::speech`.
//!
//! - A model is an opaque pointer. `ztcl_speech_load` takes the bytes
//!   of the three files, and the weights must stay alive until
//!   `ztcl_speech_close`. `ztcl_speech_load_dir` reads the config and the
//!   tokenizer of a folder and maps `model.safetensors` read-only (POSIX
//!   only). The C ABI has no folder jail: the caller picks the paths.
//! - Each call gives a status code (`ZTCL_SPEECH_OK` is 0), and
//!   `ztcl_speech_status_text` gives its text.
//! - A text or a segment list comes from the allocator of the library.
//!   The caller frees it with the matching free call.
//!
//! The model of the API (`src/api/speech.zig`) has one entry for each
//! export. The adapter `cApi` makes the export `ztcl_speech_NAME` from
//! the typed function `core.NAME`: it reads the Zig types of the
//! function and gives the C function. A null handle, a null out pointer,
//! or a null list with a count gives `bad_argument`. A Zig error becomes
//! its status code. The adapter checks the C types against the entry, so
//! the model and the library cannot drift apart.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const builtin = @import("builtin");
const speech = @import("speech.zig");
const fold = @import("fold.zig");
const stream = @import("stream.zig");
const model = @import("../api/speech.zig");

const gpa = std.heap.smp_allocator;
const can_map = builtin.os.tag == .linux or builtin.os.tag == .macos;

pub const Status = enum(c_int) {
    ok = 0,
    bad_argument = 1,
    out_of_memory = 2,
    unknown_family = 3,
    bad_config = 4,
    bad_tokenizer = 5,
    bad_weights = 6,
    bad_audio = 7,
    unknown_language = 8,
    too_long = 9,
    io = 10,
    unsupported = 11,
};

fn statusOf(e: anyerror) c_int {
    const s: Status = switch (e) {
        error.OutOfMemory => .out_of_memory,
        error.UnknownFamily => .unknown_family,
        error.BadConfig => .bad_config,
        error.BadTokenizer => .bad_tokenizer,
        error.BadWeights => .bad_weights,
        error.BadWav => .bad_audio,
        error.UnknownLanguage => .unknown_language,
        error.TooLong => .too_long,
        error.BadArgument => .bad_argument,
        error.Unsupported => .unsupported,
        else => .io,
    };
    return @backingInt(s);
}

fn closeFd(fd: std.posix.fd_t) void {
    _ = std.posix.system.close(fd);
}

pub const Model = struct {
    m: *speech.Model,
    map: ?[]align(std.heap.page_size_min) const u8,
};

pub const Options = extern struct {
    /// A language code such as "en", or null to detect the language.
    language: ?[*:0]const u8 = null,
    /// "verbatim" (null) or "clean".
    mode: ?[*:0]const u8 = null,
    /// 0 for one thread.
    threads: u32 = 0,
};

pub const Segment = extern struct {
    start: f64,
    end: f64,
    text: [*]u8,
    len: usize,
};

fn optsOf(o: ?*const Options) speech.Options {
    var r: speech.Options = .{};
    if (o) |x| {
        if (x.language) |l| r.language = std.mem.span(l);
        if (x.mode) |m| r.mode = std.mem.span(m);
        r.threads = @max(1, x.threads);
    }
    return r;
}

// ---- Live text (stream.zig) ----

pub const StreamConfig = extern struct {
    /// The rate of the samples of feed; 0 means 16000.
    rate: u32 = 0,
    /// The time between two passes, and the silence of an endpoint, in
    /// milliseconds; 0 means the default (600 and 300).
    step_ms: u32 = 0,
    silence_ms: u32 = 0,
};

pub const StreamResult = extern struct {
    /// 1 for a final text, 0 for a partial text.
    final: c_int,
    start: f64,
    end: f64,
    text: [*]u8,
    len: usize,
};

/// A stream, its results that wait for `next`, and the copies of the
/// texts of the options, which the worker reads.
pub const Stream = struct {
    s: *stream.Stream,
    queue: std.ArrayList(stream.Result) = .empty,
    head: usize = 0,
    language: ?[]u8 = null,
    mode: ?[]u8 = null,
};

fn freeStream(x: *Stream) void {
    for (x.queue.items[x.head..]) |r| gpa.free(r.text);
    x.queue.deinit(gpa);
    if (x.language) |l| gpa.free(l);
    if (x.mode) |md| gpa.free(md);
    gpa.destroy(x);
}

fn readAll(dir: std.posix.fd_t, name: [*:0]const u8) ![]u8 {
    const fd = try std.posix.openatZ(dir, name, .{ .CLOEXEC = true }, 0);
    defer closeFd(fd);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var buf: [1 << 16]u8 = undefined;
    while (true) {
        const n = try std.posix.read(fd, &buf);
        if (n == 0) break;
        if (out.items.len + n > 64 << 20) return error.TooLong;
        try out.appendSlice(gpa, buf[0..n]);
    }
    return out.toOwnedSlice(gpa);
}

/// Mono samples at `rate` (0 means 16000) to segments.
fn run(h: *Model, x: []const f32, rate: u32, o: speech.Options) ![]speech.Segment {
    const r = if (rate == 0) speech.rate else rate;
    if (r == speech.rate) return h.m.transcribe(gpa, x, o);
    const y = try speech.resample(gpa, x, r);
    defer gpa.free(y);
    return h.m.transcribe(gpa, y, o);
}

fn joined(segs: []speech.Segment) ![]u8 {
    defer speech.freeSegments(gpa, segs);
    return speech.join(gpa, segs);
}

/// The segments as a list of the C ABI. The texts move to the list.
fn segList(segs: []speech.Segment) ![]Segment {
    defer gpa.free(segs);
    defer for (segs) |sg| {
        for (sg.words) |w| gpa.free(w.text);
        gpa.free(sg.words);
    };
    errdefer for (segs) |sg| gpa.free(sg.text);
    const list = try gpa.alloc(Segment, segs.len);
    for (list, segs) |*d, s| d.* = .{ .start = s.start, .end = s.end, .text = s.text.ptr, .len = s.text.len };
    return list;
}

/// The typed functions of the exports: one for each entry of the model,
/// with the name of the entry.
pub const core = struct {
    pub fn load(config: []const u8, tokenizer: []const u8, weights: []const u8) !*Model {
        const m = try speech.Model.load(gpa, config, tokenizer, weights);
        errdefer m.deinit();
        const h = try gpa.create(Model);
        h.* = .{ .m = m, .map = null };
        return h;
    }

    pub fn load_dir(path: [*:0]const u8) !*Model {
        if (comptime !can_map) return error.Unsupported;
        const dir = std.posix.openatZ(std.posix.AT.FDCWD, path, .{ .DIRECTORY = true, .CLOEXEC = true }, 0) catch return error.Io;
        defer closeFd(dir);
        const config = try readAll(dir, "config.json");
        defer gpa.free(config);
        const tok = try readAll(dir, "tokenizer.json");
        defer gpa.free(tok);
        const wfd = std.posix.openatZ(dir, "model.safetensors", .{ .CLOEXEC = true }, 0) catch return error.Io;
        defer closeFd(wfd);
        const rc = std.posix.system.lseek(wfd, 0, std.posix.SEEK.END);
        if (std.posix.errno(rc) != .SUCCESS) return error.Io;
        const end: u64 = @intCast(rc);
        if (end == 0 or end > std.math.maxInt(usize)) return error.BadWeights;
        const map = std.posix.mmap(null, @intCast(end), .{ .READ = true }, .{ .TYPE = .PRIVATE }, wfd, 0) catch return error.Io;
        const m = speech.Model.load(gpa, config, tok, map) catch |e| {
            std.posix.munmap(map);
            return e;
        };
        const h = gpa.create(Model) catch {
            m.deinit();
            std.posix.munmap(map);
            return error.OutOfMemory;
        };
        h.* = .{ .m = m, .map = map };
        // The alignment tokenizer of the word times, when the folder has one.
        if (readAll(dir, "alignment_tokenizer/tokenizer.json")) |al| {
            defer gpa.free(al);
            m.setAligner(al) catch |e| {
                close(h);
                return e;
            };
        } else |_| {}
        return h;
    }

    pub fn set_aligner(h: *Model, text: []const u8) !void {
        try h.m.setAligner(text);
    }

    pub fn can_time_words(h: *Model) bool {
        return h.m.canTimeWords();
    }

    pub fn words(h: *Model, samples: []const f32, rate: u32, o: ?*const Options) ![]Segment {
        if (!h.m.canTimeWords()) return error.Unsupported;
        var opts = optsOf(o);
        opts.words = true;
        opts.fold = fold.word;
        const segs = try run(h, samples, rate, opts);
        defer speech.freeSegments(gpa, segs);
        var total: usize = 0;
        for (segs) |sg| total += sg.words.len;
        const list = try gpa.alloc(Segment, total);
        var i: usize = 0;
        for (segs) |*sg| {
            for (sg.words) |*w| {
                // The text moves to the list.
                list[i] = .{ .start = w.start, .end = w.end, .text = w.text.ptr, .len = w.text.len };
                w.text = &.{};
                i += 1;
            }
        }
        return list;
    }

    pub fn close(h: *Model) void {
        h.m.deinit();
        if (comptime can_map) if (h.map) |m| std.posix.munmap(m);
        gpa.destroy(h);
    }

    pub fn transcribe(h: *Model, samples: []const f32, rate: u32, o: ?*const Options) ![]u8 {
        return joined(try run(h, samples, rate, optsOf(o)));
    }

    pub fn transcribe_wav(h: *Model, wav: []const u8, o: ?*const Options) ![]u8 {
        const x = try speech.monoOfWav(gpa, wav);
        defer gpa.free(x);
        return joined(try h.m.transcribe(gpa, x, optsOf(o)));
    }

    pub fn segments(h: *Model, samples: []const f32, rate: u32, o: ?*const Options) ![]Segment {
        return segList(try run(h, samples, rate, optsOf(o)));
    }

    pub fn free_text(text: []u8) void {
        gpa.free(text);
    }

    pub fn free_segments(segs: []Segment) void {
        for (segs) |x| gpa.free(x.text[0..x.len]);
        gpa.free(segs);
    }

    pub fn stream_open(h: *Model, c: ?*const StreamConfig, o: ?*const Options) !*Stream {
        const x = try gpa.create(Stream);
        x.* = .{ .s = undefined };
        var cfg: stream.Config = .{ .opts = .{ .threads = 1 } };
        if (o) |op| {
            cfg.opts.threads = @max(1, op.threads);
            if (op.language) |l| x.language = gpa.dupe(u8, std.mem.span(l)) catch null;
            if (op.mode) |md| x.mode = gpa.dupe(u8, std.mem.span(md)) catch null;
        }
        cfg.opts.language = x.language;
        if (x.mode) |md| cfg.opts.mode = md;
        if (c) |cc| {
            if (cc.rate != 0) cfg.rate = cc.rate;
            if (cc.step_ms != 0) cfg.step_ms = cc.step_ms;
            if (cc.silence_ms != 0) cfg.silence_ms = cc.silence_ms;
        }
        if (cfg.rate < 1000 or cfg.rate > 384000) {
            freeStream(x);
            return error.BadArgument;
        }
        cfg.opts.fold = fold.word;
        x.s = stream.Stream.open(gpa, h.m, cfg) catch {
            freeStream(x);
            return error.OutOfMemory;
        };
        return x;
    }

    pub fn stream_feed(x: *Stream, samples: []const f32) !void {
        try x.s.feed(samples);
    }

    pub fn stream_flush(x: *Stream) !void {
        try x.s.flush();
    }

    pub fn stream_next(x: *Stream, timeout_ms: u32) !?StreamResult {
        if (x.head == x.queue.items.len) {
            x.queue.clearRetainingCapacity();
            x.head = 0;
            if (!x.s.ready() and timeout_ms > 0) x.s.wait(@as(u64, timeout_ms) * std.time.ns_per_ms);
            x.s.take(&x.queue) catch return error.OutOfMemory;
            if (x.queue.items.len == 0) return null;
        }
        const item = x.queue.items[x.head];
        x.head += 1;
        return .{ .final = @intFromBool(item.kind != .partial), .start = item.start, .end = item.end, .text = item.text.ptr, .len = item.text.len };
    }

    pub fn stream_close(x: *Stream) void {
        x.s.close();
        freeStream(x);
    }

    pub fn family(h: *Model) [:0]const u8 {
        return switch (h.m.family) {
            inline else => |f| @tagName(f),
        };
    }

    pub fn parameters(h: *Model) u64 {
        return h.m.params;
    }

    pub fn status_text(code: c_int) [:0]const u8 {
        inline for (model.statuses) |st| if (code == st.code) return st.text ++ "";
        return "unknown status";
    }
};

comptime {
    for (model.statuses) |st| {
        if (@backingInt(@field(Status, st.name)) != st.code) @compileError("speech: the status " ++ st.name ++ " has another code in the model");
    }
    for (model.fns) |f| @export(&Export(f).call, .{ .name = model.name ++ "_" ++ f.name });
}

/// The C types of a parameter of a core function.
fn cTypes(comptime T: type) []const type {
    return switch (T) {
        *Model => &.{?*Model},
        *Stream => &.{?*Stream},
        []const u8 => &.{ ?*const anyopaque, usize },
        []const f32 => &.{ ?[*]const f32, usize },
        [*:0]const u8 => &.{?[*:0]const u8},
        []u8 => &.{ ?[*]u8, usize },
        []Segment => &.{ ?[*]Segment, usize },
        u32, c_int, ?*const Options, ?*const StreamConfig => &.{T},
        else => @compileError("speech cApi: no C form of " ++ @typeName(T)),
    };
}

fn Payload(comptime R: type) type {
    return switch (@typeInfo(R)) {
        .error_union => |e| e.payload,
        else => R,
    };
}

/// The C out parameters of a result: a handle, a text or a list with its
/// length, or a stream result with its flag.
fn outTypes(comptime P: type) []const type {
    return switch (P) {
        void => &.{},
        *Model => &.{?*?*Model},
        *Stream => &.{?*?*Stream},
        []u8 => &.{ ?*[*]u8, ?*usize },
        []Segment => &.{ ?*[*]Segment, ?*usize },
        ?StreamResult => &.{ ?*StreamResult, ?*c_int },
        else => @compileError("speech cApi: no C form of the result " ++ @typeName(P)),
    };
}

/// The C result: a status for a function that can fail, else the C form
/// of the result.
fn CResult(comptime R: type) type {
    if (@typeInfo(R) == .error_union) return c_int;
    return switch (R) {
        void, u64 => R,
        bool => c_int,
        [:0]const u8 => [*:0]const u8,
        else => @compileError("speech cApi: no C form of the result " ++ @typeName(R)),
    };
}

fn Ret(comptime f: model.Fn) type {
    return @typeInfo(@TypeOf(@field(core, f.name))).@"fn".return_type.?;
}

fn cParams(comptime f: model.Fn) []const type {
    var out: []const type = &.{};
    for (@typeInfo(@TypeOf(@field(core, f.name))).@"fn".param_types) |p| out = out ++ cTypes(p.?);
    const R = Ret(f);
    if (@typeInfo(R) == .error_union) out = out ++ outTypes(Payload(R));
    return out;
}

/// The export of the entry `f` of the model: the C function over the core
/// function of the same name.
pub fn cApi(comptime f: model.Fn) @TypeOf(Export(f).call) {
    return Export(f).call;
}

fn Export(comptime f: model.Fn) type {
    const P = cParams(f);
    const R = CResult(Ret(f));
    checkModel(f, P, R);
    return switch (P.len) {
        1 => struct {
            fn call(a: P[0]) callconv(.c) R {
                return run1(f, .{a});
            }
        },
        2 => struct {
            fn call(a: P[0], b: P[1]) callconv(.c) R {
                return run1(f, .{ a, b });
            }
        },
        3 => struct {
            fn call(a: P[0], b: P[1], c: P[2]) callconv(.c) R {
                return run1(f, .{ a, b, c });
            }
        },
        4 => struct {
            fn call(a: P[0], b: P[1], c: P[2], d: P[3]) callconv(.c) R {
                return run1(f, .{ a, b, c, d });
            }
        },
        6 => struct {
            fn call(a: P[0], b: P[1], c: P[2], d: P[3], e: P[4], g: P[5]) callconv(.c) R {
                return run1(f, .{ a, b, c, d, e, g });
            }
        },
        7 => struct {
            fn call(a: P[0], b: P[1], c: P[2], d: P[3], e: P[4], g: P[5], h: P[6]) callconv(.c) R {
                return run1(f, .{ a, b, c, d, e, g, h });
            }
        },
        else => @compileError("speech cApi: add the form for the count of parameters of " ++ f.name),
    };
}

/// The result of a call with a bad argument: `bad_argument`, or the zero
/// of a result with no status.
fn bad(comptime R: type) CResult(R) {
    if (@typeInfo(R) == .error_union) return @backingInt(Status.bad_argument);
    return switch (R) {
        void => {},
        u64 => 0,
        bool => 0,
        [:0]const u8 => "",
        else => unreachable,
    };
}

/// Converts the C arguments `c` to the arguments of the core function,
/// calls it, and converts its result to the C result and the out
/// parameters.
fn run1(comptime f: model.Fn, c: anytype) CResult(Ret(f)) {
    const impl = @field(core, f.name);
    const info = @typeInfo(@TypeOf(impl)).@"fn";
    const R = Ret(f);
    // The out parameters first: a null out pointer is a bad argument,
    // and a new handle is null until the call gives one.
    const nin = comptime blk: {
        var n = 0;
        for (info.param_types) |p| n += cTypes(p.?).len;
        break :blk n;
    };
    if (@typeInfo(R) == .error_union) {
        inline for (nin..c.len) |i| if (c[i] == null) return bad(R);
        switch (Payload(R)) {
            *Model, *Stream => c[nin].?.* = null,
            ?StreamResult => c[nin + 1].?.* = 0,
            else => {},
        }
    }
    var args: std.meta.ArgsTuple(@TypeOf(impl)) = undefined;
    comptime var k = 0;
    inline for (info.param_types, 0..) |p, i| {
        const T = p.?;
        switch (T) {
            *Model, *Stream, [*:0]const u8 => args[i] = c[k] orelse return bad(R),
            []const u8 => args[i] = if (c[k]) |q| @as([*]const u8, @ptrCast(q))[0..c[k + 1]] else &.{},
            []const f32 => args[i] = if (c[k]) |q| q[0..c[k + 1]] else if (c[k + 1] == 0) &.{} else return bad(R),
            []u8, []Segment => args[i] = if (c[k]) |q| q[0..c[k + 1]] else return bad(R),
            else => args[i] = c[k],
        }
        k += comptime cTypes(T).len;
    }
    const out = @call(.auto, impl, args);
    if (@typeInfo(R) == .error_union) {
        const v = out catch |e| return statusOf(e);
        switch (Payload(R)) {
            void => {},
            *Model, *Stream => c[nin].?.* = v,
            []u8, []Segment => {
                c[nin].?.* = v.ptr;
                c[nin + 1].?.* = v.len;
            },
            ?StreamResult => if (v) |r| {
                c[nin].?.* = r;
                c[nin + 1].?.* = 1;
            },
            else => unreachable,
        }
        return 0;
    }
    return switch (R) {
        bool => @intFromBool(out),
        [:0]const u8 => out.ptr,
        else => out,
    };
}

/// The C types of a type of the model, for the check.
fn modelTypes(comptime t: model.Type) []const type {
    return switch (t) {
        .model => &.{?*Model},
        .stream => &.{?*Stream},
        .bytes => &.{ ?*const anyopaque, usize },
        .samples => &.{ ?[*]const f32, usize },
        .path => &.{?[*:0]const u8},
        .u32 => &.{u32},
        .int => &.{c_int},
        .options => &.{?*const Options},
        .stream_config => &.{?*const StreamConfig},
        .text => &.{ ?[*]u8, usize },
        .segments => &.{ ?[*]Segment, usize },
        else => @compileError("speech: no C form of the parameter type " ++ @tagName(t)),
    };
}

/// Checks the C types of an export against its entry in the model.
fn checkModel(comptime f: model.Fn, comptime got: []const type, comptime got_ret: type) void {
    const name = model.name ++ "_" ++ f.name;
    var want: []const type = &.{};
    for (f.params) |p| want = want ++ modelTypes(p.type);
    want = want ++ switch (f.out) {
        .none => &[_]type{},
        .model => &[_]type{?*?*Model},
        .stream => &[_]type{?*?*Stream},
        .text => &[_]type{ ?*[*]u8, ?*usize },
        .segments => &[_]type{ ?*[*]Segment, ?*usize },
        .stream_result => &[_]type{ ?*StreamResult, ?*c_int },
    };
    const ret = switch (f.ret) {
        .void => void,
        .status, .bool => c_int,
        .u64 => u64,
        .cstr => [*:0]const u8,
        else => @compileError(name ++ ": no C form of the result"),
    };
    if (got.len != want.len) @compileError(name ++ ": the core function and the model have another count of parameters");
    for (got, want) |p, t| if (p != t) @compileError(name ++ ": a parameter of the core function is not " ++ @typeName(t));
    if (got_ret != ret) @compileError(name ++ ": the result of the core function is not " ++ @typeName(ret));
}

/// The C name of a type of an export, for `dump`.
fn cName(comptime T: type) []const u8 {
    return switch (T) {
        ?*Model => "ztcl_speech *",
        ?*Stream => "ztcl_speech_stream *",
        ?*?*Model => "ztcl_speech **",
        ?*?*Stream => "ztcl_speech_stream **",
        ?*const anyopaque => "const void *",
        ?[*]const f32 => "const float *",
        ?[*:0]const u8, [*:0]const u8 => "const char *",
        ?[*]u8 => "char *",
        ?*[*]u8 => "char **",
        ?[*]Segment => "ztcl_speech_segment *",
        ?*[*]Segment => "ztcl_speech_segment **",
        ?*const Options => "const ztcl_speech_options *",
        ?*const StreamConfig => "const ztcl_speech_stream_config *",
        ?*StreamResult => "ztcl_speech_stream_result *",
        ?*usize => "size_t *",
        ?*c_int => "int *",
        usize => "size_t",
        u32 => "uint32_t",
        u64 => "uint64_t",
        c_int => "int",
        void => "void",
        else => @compileError("speech cApi: no C name of " ++ @typeName(T)),
    };
}

/// Writes the table of the exports for `zig build api-dump`: one line
/// for each export, with its name, its C signature, and its core
/// function, separated by tabs.
pub fn dump(w: *std.Io.Writer) !void {
    inline for (model.fns) |f| {
        const info = @typeInfo(@TypeOf(Export(f).call)).@"fn";
        const name = model.name ++ "_" ++ f.name;
        const r = comptime cName(info.return_type.?);
        try w.print("speech\t{s}\t{s}{s}{s}(", .{ name, r, if (r[r.len - 1] == '*') "" else " ", name });
        inline for (info.param_types, 0..) |p, i| {
            if (i != 0) try w.writeAll(", ");
            try w.writeAll(comptime cName(p.?));
        }
        try w.print(")\tspeech.capi.core.{s}: {s}\n", .{ f.name, comptime @import("../model.zig").signature(@TypeOf(@field(core, f.name))) });
    }
}

fn exp(comptime name: []const u8) @TypeOf(Export(entry(name)).call) {
    return Export(entry(name)).call;
}

fn entry(comptime name: []const u8) model.Fn {
    for (model.fns) |f| if (std.mem.eql(u8, f.name, name)) return f;
    @compileError("no entry " ++ name);
}

test "speech cApi: null arguments give bad_argument or the zero" {
    const bad_arg: c_int = @backingInt(Status.bad_argument);
    var m: ?*Model = undefined;
    try std.testing.expectEqual(bad_arg, exp("load_dir")(null, &m));
    try std.testing.expectEqual(@as(?*Model, null), m);
    try std.testing.expectEqual(bad_arg, exp("load_dir")("x", null));
    try std.testing.expectEqual(bad_arg, exp("set_aligner")(null, null, 0));
    try std.testing.expectEqual(@as(c_int, 0), exp("can_time_words")(null));
    try std.testing.expectEqual(@as(u64, 0), exp("parameters")(null));
    try std.testing.expectEqualStrings("", std.mem.span(exp("family")(null)));
    exp("close")(null);
    exp("stream_close")(null);
    exp("free_text")(null, 5);
    exp("free_segments")(null, 5);
    var text: [*]u8 = undefined;
    var len: usize = 0;
    try std.testing.expectEqual(bad_arg, exp("transcribe")(null, null, 0, 0, null, &text, &len));
    try std.testing.expectEqual(bad_arg, exp("stream_feed")(null, null, 0));
    var got: c_int = 7;
    var res: StreamResult = undefined;
    try std.testing.expectEqual(bad_arg, exp("stream_next")(null, 0, &res, &got));
    try std.testing.expectEqual(@as(c_int, 0), got);
}

test "speech cApi: an error of the core gives its status" {
    var m: ?*Model = undefined;
    const rc = exp("load")("{", 1, "{", 1, null, 0, &m);
    try std.testing.expect(rc != 0 and rc != @backingInt(Status.bad_argument));
    try std.testing.expectEqual(@as(?*Model, null), m);
    const want: Status = if (can_map) .io else .unsupported;
    try std.testing.expectEqual(@as(c_int, @backingInt(want)), exp("load_dir")("/no/such/folder/of/a/model", &m));
}

test "speech cApi: the status texts come from the model" {
    for (model.statuses) |st| try std.testing.expectEqualStrings(st.text, std.mem.span(exp("status_text")(st.code)));
    try std.testing.expectEqualStrings("unknown status", std.mem.span(exp("status_text")(99)));
}

test "speech cApi: the dump has one row for each export" {
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try dump(&out.writer);
    try std.testing.expectEqual(model.fns.len, std.mem.count(u8, out.written(), "\n"));
    try std.testing.expect(std.mem.indexOf(u8, out.written(), "int ztcl_speech_load_dir(const char *, ztcl_speech **)") != null);
}
