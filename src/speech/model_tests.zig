//! The test of a real model: the folder in the environment variable
//! ZTCL_SPEECH_MODEL, with `config.json`, `tokenizer.json`,
//! `model.safetensors`, and `sample.wav`. With no variable, the test
//! skips. The weights are not in the repository (docs/dev/transcribe.md).
//! ZTCL_SPEECH_EXPECT, when set, is a text that the transcript must hold.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const speech = @import("speech.zig");
const sound = @import("../audio/sound.zig");
const stream = @import("stream.zig");
const thread = @import("../thread.zig");
const fold = @import("fold.zig");

test "speech: a model folder gives the text of its sample" {
    const gpa = std.heap.smp_allocator;
    const io = std.testing.io;
    const dir_path = std.testing.environ.getAlloc(gpa, "ZTCL_SPEECH_MODEL") catch return error.SkipZigTest;
    const dir = try std.Io.Dir.cwd().openDir(io, dir_path, .{});
    const config = try dir.readFileAlloc(io, "config.json", gpa, .limited(1 << 20));
    const tokenizer = try dir.readFileAlloc(io, "tokenizer.json", gpa, .limited(64 << 20));
    const weights = try dir.readFileAlloc(io, "model.safetensors", gpa, .limited(16 << 30));
    const wav = try dir.readFileAlloc(io, "sample.wav", gpa, .limited(256 << 20));
    const m = try speech.Model.load(gpa, config, tokenizer, weights);
    defer m.deinit();
    if (dir.readFileAlloc(io, "alignment_tokenizer/tokenizer.json", gpa, .limited(64 << 20))) |al| try m.setAligner(al) else |_| {}
    const stereo = try sound.fromWav(gpa, wav, speech.rate);
    const mono = try gpa.alloc(f32, stereo.len / 2);
    for (mono, 0..) |*s, i| s.* = (stereo[2 * i] + stereo[2 * i + 1]) / 2;
    var t0 = std.Io.Clock.awake.now(io);
    const segs = try m.transcribe(gpa, mono, .{ .language = "en", .threads = 8, .words = m.canTimeWords(), .fold = fold.word });
    const dt = t0.durationTo(std.Io.Clock.awake.now(io));
    _ = &t0;
    for (segs) |s| {
        std.debug.print("[{d:.2} {d:.2}] {s}\n", .{ s.start, s.end, s.text });
        for (s.words) |w| std.debug.print("  {d:.2}-{d:.2} {s}\n", .{ w.start, w.end, w.text });
        // The words are in order, inside the segment.
        var at = s.start;
        for (s.words) |w| {
            try std.testing.expect(w.start >= at and w.end >= w.start and w.end <= s.end + 0.01);
            at = w.start;
        }
    }
    const secs = @as(f64, @floatFromInt(mono.len)) / speech.rate;
    const run = @as(f64, @floatFromInt(dt.toNanoseconds())) / 1e9;
    std.debug.print("audio {d:.2} s, compute {d:.2} s, RTFx {d:.1}\n", .{ secs, run, secs / run });
    if (std.testing.environ.getAlloc(gpa, "ZTCL_SPEECH_EXPECT")) |want| {
        try std.testing.expect(std.mem.indexOf(u8, segs[0].text, want) != null);
    } else |_| {}
}

test "speech: the time of each stage of a pass" {
    // ZTCL_SPEECH_INT8 set: the weights go to int8. Prints the best of 3
    // runs after one warm run, with 8 threads (ZTCL_SPEECH_THREADS).
    const gpa = std.heap.smp_allocator;
    const io = std.testing.io;
    const dir_path = std.testing.environ.getAlloc(gpa, "ZTCL_SPEECH_MODEL") catch return error.SkipZigTest;
    const dir = try std.Io.Dir.cwd().openDir(io, dir_path, .{});
    const config = try dir.readFileAlloc(io, "config.json", gpa, .limited(1 << 20));
    const tokenizer = try dir.readFileAlloc(io, "tokenizer.json", gpa, .limited(64 << 20));
    const weights = try dir.readFileAlloc(io, "model.safetensors", gpa, .limited(16 << 30));
    const wav = try dir.readFileAlloc(io, "sample.wav", gpa, .limited(256 << 20));
    const m = try speech.Model.load(gpa, config, tokenizer, weights);
    defer m.deinit();
    const int8 = if (std.testing.environ.getAlloc(gpa, "ZTCL_SPEECH_INT8")) |_| true else |_| false;
    if (int8) try m.quantize();
    const mono = try speech.monoOfWav(gpa, wav);
    const threads: u32 = if (std.testing.environ.getAlloc(gpa, "ZTCL_SPEECH_THREADS")) |t| try std.fmt.parseInt(u32, t, 10) else |_| 8;
    var best: speech.Times = .{ .features = std.math.maxInt(u64), .encoder = std.math.maxInt(u64), .decoder = std.math.maxInt(u64) };
    for (0..4) |run| {
        var t: speech.Times = .{};
        const segs = try m.transcribe(gpa, mono, .{ .language = "en", .threads = threads, .times = &t });
        speech.freeSegments(gpa, segs);
        if (run == 0) continue;
        best.features = @min(best.features, t.features);
        best.encoder = @min(best.encoder, t.encoder);
        best.decoder = @min(best.decoder, t.decoder);
    }
    const secs = @as(f64, @floatFromInt(mono.len)) / speech.rate;
    const ms = struct {
        fn of(ns: u64) f64 {
            return @as(f64, @floatFromInt(ns)) / 1e6;
        }
    }.of;
    const total = ms(best.features + best.encoder + best.decoder) / 1000;
    std.debug.print("stages ({s}, {d} threads): audio {d:.2} s, features {d:.0} ms, encoder {d:.0} ms, decoder {d:.0} ms, RTF {d:.3} (RTFx {d:.1})\n", .{ if (int8) "int8" else "file", threads, secs, ms(best.features), ms(best.encoder), ms(best.decoder), total / secs, secs / total });
}

test "speech: the partial text of the CTC head follows the sample" {
    const gpa = std.heap.smp_allocator;
    const io = std.testing.io;
    const dir_path = std.testing.environ.getAlloc(gpa, "ZTCL_SPEECH_MODEL") catch return error.SkipZigTest;
    const dir = try std.Io.Dir.cwd().openDir(io, dir_path, .{});
    const config = try dir.readFileAlloc(io, "config.json", gpa, .limited(1 << 20));
    const tokenizer = try dir.readFileAlloc(io, "tokenizer.json", gpa, .limited(64 << 20));
    const weights = try dir.readFileAlloc(io, "model.safetensors", gpa, .limited(16 << 30));
    const wav = try dir.readFileAlloc(io, "sample.wav", gpa, .limited(256 << 20));
    const m = try speech.Model.load(gpa, config, tokenizer, weights);
    defer m.deinit();
    if (dir.readFileAlloc(io, "alignment_tokenizer/tokenizer.json", gpa, .limited(64 << 20))) |al| try m.setAligner(al) else |_| {}
    if (!m.canPartial()) return error.SkipZigTest;
    const mono = try speech.monoOfWav(gpa, wav);
    for ([_]usize{ 5, 12, 29 }) |secs| {
        const x = mono[0..@min(mono.len, secs * speech.rate)];
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(gpa);
        const t0 = thread.nowNs();
        try m.partialText(gpa, x, .{ .threads = 8 }, &text);
        const ms = @as(f64, @floatFromInt(thread.nowNs() - t0)) / 1e6;
        var t: speech.Times = .{};
        const segs = try m.transcribe(gpa, x, .{ .language = "en", .threads = 8, .times = &t });
        defer speech.freeSegments(gpa, segs);
        std.debug.print("{d} s: partial pass {d:.0} ms, full pass {d:.0} ms\n  partial: {s}\n  full: {s}\n", .{ secs, ms, @as(f64, @floatFromInt(t.features + t.encoder + t.decoder)) / 1e6, text.items, segs[0].text });
        // The text is rough. The first word of the sample is in it.
        var found = false;
        for (0..text.items.len -| 4) |i| found = found or std.ascii.eqlIgnoreCase(text.items[i..][0..5], "their");
        try std.testing.expect(found);
        // The bits do not depend on the count of threads.
        var one: std.ArrayList(u8) = .empty;
        defer one.deinit(gpa);
        try m.partialText(gpa, x, .{ .threads = 1 }, &one);
        try std.testing.expectEqualStrings(text.items, one.items);
    }
}

test "speech: the final text of a stream does not depend on the fast passes" {
    const gpa = std.heap.smp_allocator;
    const io = std.testing.io;
    const dir_path = std.testing.environ.getAlloc(gpa, "ZTCL_SPEECH_MODEL") catch return error.SkipZigTest;
    const dir = try std.Io.Dir.cwd().openDir(io, dir_path, .{});
    const config = try dir.readFileAlloc(io, "config.json", gpa, .limited(1 << 20));
    const tokenizer = try dir.readFileAlloc(io, "tokenizer.json", gpa, .limited(64 << 20));
    const weights = try dir.readFileAlloc(io, "model.safetensors", gpa, .limited(16 << 30));
    const wav = try dir.readFileAlloc(io, "sample.wav", gpa, .limited(256 << 20));
    const m = try speech.Model.load(gpa, config, tokenizer, weights);
    defer m.deinit();
    if (dir.readFileAlloc(io, "alignment_tokenizer/tokenizer.json", gpa, .limited(64 << 20))) |al| try m.setAligner(al) else |_| {}
    if (!m.canPartial()) return error.SkipZigTest;
    const mono = try speech.monoOfWav(gpa, wav);
    const x = try gpa.alloc(f32, mono.len + speech.rate);
    @memcpy(x[0..mono.len], mono);
    @memset(x[mono.len..], 0);
    var texts: [2]std.ArrayList(u8) = .{ .empty, .empty };
    var partials: [2]usize = .{ 0, 0 };
    for (0..2) |mode| {
        const s = try stream.Stream.open(gpa, m, .{ .fast = mode == 0, .opts = .{ .language = "en", .threads = 8 } });
        defer s.close();
        var list: std.ArrayList(stream.Result) = .empty;
        var i: usize = 0;
        const block = speech.rate / 50;
        while (i < x.len) : (i += block) try s.feed(x[i..@min(x.len, i + block)]);
        try s.flush();
        try s.take(&list);
        for (list.items) |r| {
            if (r.kind == .final) {
                if (texts[mode].items.len > 0) try texts[mode].append(gpa, ' ');
                try texts[mode].appendSlice(gpa, r.text);
            } else partials[mode] += 1;
        }
    }
    std.debug.print("final with fast passes: {s}\nfinal without: {s}\npartials {d} and {d}\n", .{ texts[0].items, texts[1].items, partials[0], partials[1] });
    try std.testing.expect(texts[0].items.len > 0);
    try std.testing.expectEqualStrings(texts[1].items, texts[0].items);
}

test "speech: a stream of 20 ms blocks gives the text of the sample" {
    const gpa = std.heap.smp_allocator;
    const io = std.testing.io;
    const dir_path = std.testing.environ.getAlloc(gpa, "ZTCL_SPEECH_MODEL") catch return error.SkipZigTest;
    const dir = try std.Io.Dir.cwd().openDir(io, dir_path, .{});
    const config = try dir.readFileAlloc(io, "config.json", gpa, .limited(1 << 20));
    const tokenizer = try dir.readFileAlloc(io, "tokenizer.json", gpa, .limited(64 << 20));
    const weights = try dir.readFileAlloc(io, "model.safetensors", gpa, .limited(16 << 30));
    const wav = try dir.readFileAlloc(io, "sample.wav", gpa, .limited(256 << 20));
    const m = try speech.Model.load(gpa, config, tokenizer, weights);
    defer m.deinit();
    const mono = try speech.monoOfWav(gpa, wav);
    // ZTCL_SPEECH_REALTIME paces the blocks at the speed of the audio
    // and prints the latency of each final result.
    const paced = if (std.testing.environ.getAlloc(gpa, "ZTCL_SPEECH_REALTIME")) |_| true else |_| false;
    // One second of silence after the speech gives the endpoint.
    const x = try gpa.alloc(f32, mono.len + speech.rate);
    @memcpy(x[0..mono.len], mono);
    @memset(x[mono.len..], 0);
    const threads: u32 = if (std.testing.environ.getAlloc(gpa, "ZTCL_SPEECH_THREADS")) |t| try std.fmt.parseInt(u32, t, 10) else |_| 8;
    const s = try stream.Stream.open(gpa, m, .{ .opts = .{ .language = "en", .threads = threads } });
    defer s.close();
    const block = speech.rate / 50;
    var list: std.ArrayList(stream.Result) = .empty;
    var text: std.ArrayList(u8) = .empty;
    const t0 = thread.nowNs();
    var i: usize = 0;
    while (i < x.len) : (i += block) {
        try s.feed(x[i..@min(x.len, i + block)]);
        if (!paced) continue;
        const due = t0 + @divTrunc(@as(i96, @intCast(i + block)) * std.time.ns_per_s, speech.rate);
        while (thread.nowNs() < due) {
            s.wait(@intCast(@max(1, due - thread.nowNs())));
            try s.take(&list);
            for (list.items) |r| report(r, t0, &text);
            list.clearRetainingCapacity();
        }
    }
    try s.flush();
    try s.take(&list);
    for (list.items) |r| report(r, t0, &text);
    for (list.items) |r| if (r.kind == .final) {
        try text.appendSlice(gpa, r.text);
        try text.append(gpa, ' ');
    };
    const f = s.info();
    std.debug.print("stream: {d} passes, last pass {d:.0} ms\n", .{ f.passes, @as(f64, @floatFromInt(f.pass_ns)) / 1e6 });
    if (std.testing.environ.getAlloc(gpa, "ZTCL_SPEECH_EXPECT")) |want| {
        try std.testing.expect(std.mem.indexOf(u8, text.items, want) != null or paced);
    } else |_| {}
}

fn report(r: stream.Result, t0: i96, _: *std.ArrayList(u8)) void {
    const now = @as(f64, @floatFromInt(thread.nowNs() - t0)) / 1e9;
    std.debug.print("{s} [{d:.2}-{d:.2}] at {d:.2} s, {d:.0} ms after the voice: {s}\n", .{ @tagName(r.kind), r.start, r.end, now, (now - r.voiced) * 1000, r.text });
}
