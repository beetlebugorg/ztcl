//! Prints the speed of the HTML tokenizer (src/html/) on files, in MB/s
//! of input, the best of 5 runs: with the vector scans of runs, and with
//! each character through `consume` (`Tokenizer.runs` false). It also
//! prints the peak of the memory that the tokenizer holds, beside the
//! input.
//!
//!   zig build html-bench -- FILE|DIR ...
//!
//! A directory gives each .html file under it, joined as one input of
//! one tokenizer for each file.
//!
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Io = std.Io;
const tk = @import("html").tokenizer;

/// An allocator that counts the bytes it holds and their peak.
const Counting = struct {
    child: std.mem.Allocator,
    now: usize = 0,
    peak: usize = 0,

    fn allocator(c: *Counting) std.mem.Allocator {
        return .{ .ptr = c, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }
    fn add(c: *Counting, n: usize) void {
        c.now += n;
        c.peak = @max(c.peak, c.now);
    }
    fn alloc(p: *anyopaque, n: usize, al: std.mem.Alignment, ra: usize) ?[*]u8 {
        const c: *Counting = @ptrCast(@alignCast(p));
        const r = c.child.rawAlloc(n, al, ra) orelse return null;
        c.add(n);
        return r;
    }
    fn resize(p: *anyopaque, m: []u8, al: std.mem.Alignment, n: usize, ra: usize) bool {
        const c: *Counting = @ptrCast(@alignCast(p));
        if (!c.child.rawResize(m, al, n, ra)) return false;
        c.now -= m.len;
        c.add(n);
        return true;
    }
    fn remap(p: *anyopaque, m: []u8, al: std.mem.Alignment, n: usize, ra: usize) ?[*]u8 {
        const c: *Counting = @ptrCast(@alignCast(p));
        const r = c.child.rawRemap(m, al, n, ra) orelse return null;
        c.now -= m.len;
        c.add(n);
        return r;
    }
    fn free(p: *anyopaque, m: []u8, al: std.mem.Alignment, ra: usize) void {
        const c: *Counting = @ptrCast(@alignCast(p));
        c.child.rawFree(m, al, ra);
        c.now -= m.len;
    }
};

/// Tokenizes each file; gives the count of tokens.
fn tokenize(a: std.mem.Allocator, files: []const []const u8, runs: bool) !usize {
    var n: usize = 0;
    for (files) |f| {
        const src = try tk.prepare(a, f);
        defer if (src.ptr != f.ptr) a.free(src);
        var t = tk.Tokenizer.init(a, src);
        defer t.deinit();
        t.runs = runs;
        while (try t.next() != .eof) n += 1;
    }
    return n;
}

fn addFile(a: std.mem.Allocator, io: Io, files: *std.ArrayList([]const u8), dir: Io.Dir, path: []const u8) !void {
    try files.append(a, try dir.readFileAlloc(io, path, a, .unlimited));
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const a = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var files: std.ArrayList([]const u8) = .empty;
    for (args[1..]) |path| {
        var d = Io.Dir.cwd().openDir(io, path, .{ .iterate = true }) catch {
            try addFile(a, io, &files, Io.Dir.cwd(), path);
            continue;
        };
        defer d.close(io);
        var w = try d.walk(a);
        defer w.deinit();
        while (try w.next(io)) |e| {
            if (e.kind == .file and std.mem.endsWith(u8, e.basename, ".html")) try addFile(a, io, &files, d, e.path);
        }
    }
    if (files.items.len == 0) {
        std.debug.print("usage: html-bench FILE|DIR ...\n", .{});
        std.process.exit(2);
    }
    var bytes: usize = 0;
    for (files.items) |f| bytes += f.len;
    std.debug.print("{d} files, {d} bytes\n", .{ files.items.len, bytes });
    for ([_]bool{ true, false }) |runs| {
        var best: u64 = std.math.maxInt(u64);
        var n: usize = 0;
        var c: Counting = .{ .child = a };
        for (0..5) |_| {
            const t0 = Io.Clock.awake.now(io);
            n = try tokenize(c.allocator(), files.items, runs);
            best = @min(best, @as(u64, @intCast(t0.untilNow(io, .awake).toNanoseconds())));
        }
        const mbs = @as(f64, @floatFromInt(bytes)) / (@as(f64, @floatFromInt(@max(best, 1))) / 1e9) / 1e6;
        std.debug.print("{s}\t{d} tokens\t{d:.1} MB/s\tpeak {d} bytes\n", .{ if (runs) "runs" else "no runs", n, mbs, c.peak });
    }
}
