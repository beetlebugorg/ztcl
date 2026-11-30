//! The subcommands of `ztcl::audio` for the audio engine, stage 1 of
//! docs/dev/audio-engine.md: the engine, its sounds, and its voices,
//! with the device `offline`.
//!
//!   ztcl::audio configure ?-device none|default|offline? ?-rate HZ? ?-latency MS? ?-command SCRIPT?
//!   ztcl::audio cget OPTION
//!   ztcl::audio load FILE|-data BYTES|-wave SHAPE ?OPTION VALUE ...?   -> sound1
//!   ztcl::audio unload SOUND
//!   ztcl::audio play SOUND ?-in MS|-at FRAME? ?-gain G? ?-pan P? ?-choke GROUP? ?-command SCRIPT?   -> voice2
//!   ztcl::audio stop VOICE ?-in MS|-at FRAME?
//!   ztcl::audio configure ID ?OPTION? ?VALUE OPTION VALUE ...?
//!   ztcl::audio cget ID OPTION
//!   ztcl::audio position
//!   ztcl::audio render MS ?-format s16|f32?
//!   ztcl::audio info ?ID?
//!
//! The ids share the counter of the handles of `device.zig`: `sound1`,
//! `voice2`. A voice is a handle there, so its `-command` runs from the
//! event loop with `{status done}` or `{status stopped}` appended, as a
//! sound of the host does.
//!
//! With the device `offline` the engine runs on the thread of the
//! interpreter: `render` mixes the frames and gives their bytes, and the
//! events and the freed sounds come back at once. The device `default`
//! needs the host of stage 3 and gives `ZTCL AUDIO UNAVAILABLE` until
//! then. The memory of the engine and of each sound comes from the
//! counting allocator of the interpreter, so it counts in its memory
//! limit; `render` spends one compute unit for each block of 64 frames
//! of each voice, and one for each block with no voice.
//!
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const interp = @import("../interp.zig");
const value = @import("../value.zig");
const device = @import("../device.zig");
const engine_mod = @import("engine.zig");
const sound = @import("sound.zig");
const Interp = interp.Interp;
const Value = value.Value;
const Error = interp.Error;
const Engine = engine_mod.Engine;
const Sound = engine_mod.Sound;

pub const Device = enum { none, default, offline };

const VoiceInfo = struct { sound: u32, gain: f32, pan: f32 };

pub const State = struct {
    engine: ?*Engine = null,
    device: Device = .none,
    rate: u32 = 48000,
    latency: f64 = 10,
    command: []const u8 = "",
    sounds: std.AutoArrayHashMapUnmanaged(u32, *Sound) = .empty,
    voices: std.AutoArrayHashMapUnmanaged(u32, VoiceInfo) = .empty,
};

/// The longest `render`: 10 minutes.
pub const max_render_ms = 600_000;
const block = 256;

fn gpa(it: *Interp) std.mem.Allocator {
    return it.counter.allocator();
}

pub fn state(it: *Interp) Error!*State {
    const d = try device.state(it);
    if (d.audio) |p| return @ptrCast(@alignCast(p));
    const s = try gpa(it).create(State);
    s.* = .{};
    d.audio = s;
    d.audio_close = close;
    return s;
}

/// Frees the engine and the sounds, when the interpreter ends.
fn close(it: *Interp, p: *anyopaque) void {
    const s: *State = @ptrCast(@alignCast(p));
    const a = gpa(it);
    for (s.sounds.values()) |snd| freeSound(a, snd);
    s.sounds.deinit(a);
    s.voices.deinit(a);
    if (s.engine) |e| a.destroy(e);
    a.destroy(s);
}

fn freeSound(a: std.mem.Allocator, snd: *Sound) void {
    a.free(snd.pcm);
    a.destroy(snd);
}

// ---- Values and errors ----

fn real(it: *Interp, v: Value, what: []const u8, lo: f64, hi: f64) Error!f64 {
    const n = v.asNumber() orelse return it.fail("expected floating-point number but got {s}", .{try it.gotText(v)});
    const x: f64 = if (n == .int) @floatFromInt(n.int) else n.double;
    if (!(x >= lo and x <= hi)) return it.failCode("ZTCL AUDIO VALUE", "bad {s} \"{s}\": must be {d} to {d}", .{ what, try it.str(v), lo, hi });
    return x;
}

/// The error of an id that does not exist, with the errorCode
/// `TCL LOOKUP AUDIO id`, as `TCL LOOKUP COMMAND name` of Tcl.
fn lookup(it: *Interp, text: []const u8) Error {
    var code: std.ArrayList(u8) = .empty;
    try code.appendSlice(it.alloc(), "TCL LOOKUP AUDIO ");
    try value.appendElement(it.alloc(), &code, text, false);
    return it.failCode(code.items, "{s} \"{s}\" doesn't exist", .{ kindOf(text), text });
}

fn kindOf(text: []const u8) []const u8 {
    if (std.mem.startsWith(u8, text, "sound")) return "sound";
    if (std.mem.startsWith(u8, text, "voice")) return "voice";
    return "audio id";
}

fn idOf(text: []const u8, prefix: []const u8) ?u32 {
    if (!std.mem.startsWith(u8, text, prefix)) return null;
    return std.fmt.parseInt(u32, text[prefix.len..], 10) catch null;
}

fn running(it: *Interp, s: *State) Error!*Engine {
    return s.engine orelse it.failCode("ZTCL AUDIO DEVICE", "no audio device: use ztcl::audio configure -device", .{});
}

fn num(it: *Interp, x: f64) Error!Value {
    if (x == @floor(x) and @abs(x) < 1e15) return .{ .int = @intFromFloat(x) };
    return .{ .str = try std.fmt.allocPrint(it.alloc(), "{d}", .{x}) };
}

/// The frame of `-in MS` or `-at FRAME`.
fn whenOf(it: *Interp, e: *const Engine, opt: []const u8, v: Value) Error!u64 {
    if (std.mem.eql(u8, opt, "-at")) {
        const n = try it.int(v);
        if (n < 0) return it.failCode("ZTCL AUDIO VALUE", "bad frame \"{d}\": must be 0 or more", .{n});
        return @intCast(n);
    }
    const ms = try real(it, v, "time", 0, 86_400_000);
    return e.frame + @as(u64, @intFromFloat(@round(ms * @as(f64, @floatFromInt(e.rate)) / 1000)));
}

// ---- The engine: configure and cget ----

fn engineOption(it: *Interp, s: *State, name: []const u8) Error!Value {
    const eql = std.mem.eql;
    if (eql(u8, name, "-device")) return .{ .str = @tagName(s.device) };
    if (eql(u8, name, "-rate")) return .{ .int = s.rate };
    if (eql(u8, name, "-latency")) return num(it, if (s.device == .offline) 0 else s.latency);
    if (eql(u8, name, "-command")) return .{ .str = s.command };
    return it.fail("bad option \"{s}\": must be -command, -device, -latency, or -rate", .{name});
}

const engine_options = [_][]const u8{ "-command", "-device", "-latency", "-rate" };

fn configureEngine(it: *Interp, s: *State, args: []const Value) Error!Value {
    if (args.len == 0) {
        var items: std.ArrayList(Value) = .empty;
        for (engine_options) |o| try items.appendSlice(it.alloc(), &.{ .{ .str = o }, try engineOption(it, s, o) });
        return value.newList(it.alloc(), items.items);
    }
    if (args.len == 1) return engineOption(it, s, try it.str(args[0]));
    if (args.len % 2 != 0) return it.fail("value for \"{s}\" missing", .{try it.str(args[args.len - 1])});
    // Check each value first, so an error changes no option.
    var dev = s.device;
    var rate = s.rate;
    var latency = s.latency;
    var command = s.command;
    var i: usize = 0;
    while (i < args.len) : (i += 2) {
        const name = try it.str(args[i]);
        const v = args[i + 1];
        if (std.mem.eql(u8, name, "-device")) {
            const t = try it.str(v);
            dev = std.meta.stringToEnum(Device, t) orelse return it.fail("bad device \"{s}\": must be default, none, or offline", .{t});
        } else if (std.mem.eql(u8, name, "-rate")) {
            rate = @intFromFloat(try real(it, v, "rate", 8000, 192000));
        } else if (std.mem.eql(u8, name, "-latency")) {
            latency = try real(it, v, "latency", 1, 1000);
        } else if (std.mem.eql(u8, name, "-command")) {
            command = try gpa(it).dupe(u8, try it.str(v));
        } else _ = try engineOption(it, s, name);
    }
    if (rate != s.rate and s.sounds.count() > 0) return it.failCode("ZTCL AUDIO BUSY", "can't change -rate with sounds loaded: unload them first", .{});
    if (dev == .default) return it.failCode("ZTCL AUDIO UNAVAILABLE", "the audio device is not available on this platform", .{});
    if (dev != s.device or rate != s.rate) {
        // The voices of the old device end; the sounds stay.
        if (s.engine) |e| {
            for (s.voices.keys()) |id| try device.finishWith(it, id, .{ .sound = .stopped });
            s.voices.clearRetainingCapacity();
            gpa(it).destroy(e);
            s.engine = null;
        }
        if (dev == .offline) {
            const e = try gpa(it).create(Engine);
            e.* = Engine.init(rate);
            s.engine = e;
        }
    }
    s.device = dev;
    s.rate = rate;
    s.latency = latency;
    s.command = command;
    return Value.empty;
}

// ---- Sounds ----

fn load(it: *Interp, s: *State, args: []const Value, readFile: *const fn (*Interp, Value) Error![]const u8) Error!Value {
    const usage = "ztcl::audio load file|-data bytes|-wave shape ?option value ...?";
    if (args.len == 0) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s}\"", .{usage});
    const e = try running(it, s);
    const eql = std.mem.eql;
    var i: usize = 1;
    var data: ?Value = null;
    var wave: ?sound.Wave = null;
    const first = try it.str(args[0]);
    if (eql(u8, first, "-data") or eql(u8, first, "-wave")) {
        if (args.len < 2) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s}\"", .{usage});
        if (eql(u8, first, "-data")) data = args[1] else {
            const t = try it.str(args[1]);
            wave = .{ .shape = std.meta.stringToEnum(sound.Shape, t) orelse return it.fail("bad wave \"{s}\": must be noise, saw, sine, or square", .{t}) };
        }
        i = 2;
    }
    if ((args.len - i) % 2 != 0) return it.fail("value for \"{s}\" missing", .{try it.str(args[args.len - 1])});
    var g: f64 = 1;
    while (i < args.len) : (i += 2) {
        const name = try it.str(args[i]);
        const v = args[i + 1];
        if (eql(u8, name, "-gain")) {
            g = try real(it, v, "gain", 0, 1);
            continue;
        }
        const w = if (wave) |*w| w else return it.fail("bad option \"{s}\": must be -gain", .{name});
        if (eql(u8, name, "-freq")) w.freq = try real(it, v, "frequency", 1, 24000)
        else if (eql(u8, name, "-length")) w.length = try real(it, v, "length", 0, 600_000)
        else if (eql(u8, name, "-attack")) w.attack = try real(it, v, "attack", 0, 60_000)
        else if (eql(u8, name, "-decay")) w.decay = try real(it, v, "decay", 0, 60_000)
        else if (eql(u8, name, "-sustain")) w.sustain = try real(it, v, "sustain", 0, 1)
        else if (eql(u8, name, "-release")) w.release = try real(it, v, "release", 0, 60_000)
        else return it.fail("bad option \"{s}\": must be -attack, -decay, -freq, -gain, -length, -release, or -sustain", .{name});
    }
    const a = gpa(it);
    const pcm = if (wave) |w| sound.fromWave(a, w, e.rate) catch |err| return soundError(it, err) else blk: {
        const bytes = if (data) |d| try @import("../more.zig").bytesOf(it, d) else try readFile(it, args[0]);
        break :blk sound.fromWav(a, bytes, e.rate) catch |err| return soundError(it, err);
    };
    const snd = a.create(Sound) catch |err| {
        a.free(pcm);
        return err;
    };
    snd.* = .{ .pcm = pcm, .gain = @floatCast(g) };
    // The memory limit sees the PCM at once.
    it.checkMem() catch |err| {
        freeSound(a, snd);
        return err;
    };
    const d = try device.state(it);
    const id = d.next;
    d.next += 1;
    s.sounds.put(a, id, snd) catch |err| {
        freeSound(a, snd);
        return err;
    };
    return .{ .str = try std.fmt.allocPrint(it.alloc(), "sound{d}", .{id}) };
}

fn soundError(it: *Interp, err: sound.Error) Error {
    return switch (err) {
        error.BadWav => it.failCode("ZTCL AUDIO FORMAT", "not a WAV file of PCM or float, with 1 or 2 channels", .{}),
        error.TooLong => it.failCode("ZTCL AUDIO VALUE", "a sound is longer than 20 minutes", .{}),
        error.OutOfMemory => error.OutOfMemory,
    };
}

fn unload(it: *Interp, s: *State, text: []const u8) Error!Value {
    const id = idOf(text, "sound") orelse return lookup(it, text);
    const snd = s.sounds.get(id) orelse return lookup(it, text);
    _ = s.sounds.swapRemove(id);
    if (s.engine) |e| {
        // The engine stops each voice of the sound and gives it back.
        if (!e.cmds.push(.{ .free = snd })) return it.failCode("ZTCL AUDIO BUSY", "the audio engine is busy", .{});
        try pump(it, s);
    } else freeSound(gpa(it), snd);
    return Value.empty;
}

// ---- Voices ----

fn play(it: *Interp, s: *State, args: []const Value) Error!Value {
    const text = try it.str(args[0]);
    const sid = idOf(text, "sound") orelse return lookup(it, text);
    const snd = s.sounds.get(sid) orelse return lookup(it, text);
    const e = try running(it, s);
    if ((args.len - 1) % 2 != 0) return it.fail("value for \"{s}\" missing", .{try it.str(args[args.len - 1])});
    var at = e.frame;
    var gain: f64 = 1;
    var pan: f64 = 0;
    var choke: u16 = 0;
    var script: Value = Value.empty;
    var i: usize = 1;
    const eql = std.mem.eql;
    while (i < args.len) : (i += 2) {
        const name = try it.str(args[i]);
        const v = args[i + 1];
        if (eql(u8, name, "-in") or eql(u8, name, "-at")) {
            at = try whenOf(it, e, name, v);
        } else if (eql(u8, name, "-gain")) {
            gain = try real(it, v, "gain", 0, 1);
        } else if (eql(u8, name, "-pan")) {
            pan = try real(it, v, "pan", -1, 1);
        } else if (eql(u8, name, "-choke")) {
            const n = try it.int(v);
            if (n < 0 or n > 65535) return it.failCode("ZTCL AUDIO VALUE", "bad choke group \"{d}\": must be 0 to 65535", .{n});
            choke = @intCast(n);
        } else if (eql(u8, name, "-command")) {
            script = v;
        } else return it.fail("bad option \"{s}\": must be -at, -choke, -command, -gain, -in, or -pan", .{name});
    }
    const Start = struct {
        e: *Engine,
        snd: *Sound,
        at: u64,
        gain: f32,
        pan: f32,
        choke: u16,
        fn go(x: @This(), _: *device.Sink, h: u32) bool {
            return x.e.cmds.push(.{ .play = .{ .id = h, .sound = x.snd, .at = x.at, .gain = x.gain, .pan = x.pan, .choke = x.choke } });
        }
    };
    const st: Start = .{ .e = e, .snd = snd, .at = at, .gain = @floatCast(gain), .pan = @floatCast(pan), .choke = choke };
    const h = try device.open(it, script, .{ .script = "" }, st, Start.go) orelse
        return it.failCode("ZTCL AUDIO BUSY", "the audio engine is busy", .{});
    try s.voices.put(gpa(it), h, .{ .sound = sid, .gain = st.gain, .pan = st.pan });
    try pump(it, s);
    return .{ .str = try std.fmt.allocPrint(it.alloc(), "voice{d}", .{h}) };
}

fn stop(it: *Interp, s: *State, args: []const Value) Error!Value {
    const text = try it.str(args[0]);
    const id = idOf(text, "voice") orelse return lookup(it, text);
    if (args.len != 1 and args.len != 3) return it.wrongArgs("ztcl::audio stop id ?-in ms|-at frame?");
    // As `after cancel`: an id that ended is no error.
    if (!s.voices.contains(id)) return Value.empty;
    const e = try running(it, s);
    var at = e.frame;
    if (args.len == 3) {
        const opt = try it.str(args[1]);
        if (!std.mem.eql(u8, opt, "-in") and !std.mem.eql(u8, opt, "-at")) return it.fail("bad option \"{s}\": must be -at or -in", .{opt});
        at = try whenOf(it, e, opt, args[2]);
    }
    if (!e.cmds.push(.{ .stop = .{ .id = id, .at = at } })) return it.failCode("ZTCL AUDIO BUSY", "the audio engine is busy", .{});
    try pump(it, s);
    return Value.empty;
}

/// Stops each voice, when a voice handle ends with the interpreter.
pub fn stopAll(it: *Interp) void {
    const d = it.device orelse return;
    const p = d.audio orelse return;
    const s: *State = @ptrCast(@alignCast(p));
    const e = s.engine orelse return;
    for (s.voices.keys()) |id| _ = e.cmds.push(.{ .stop = .{ .id = id, .at = e.frame } });
}

// ---- Options of an id ----

fn idOption(it: *Interp, s: *State, text: []const u8, name: []const u8) Error!Value {
    const eql = std.mem.eql;
    if (idOf(text, "sound")) |id| {
        const snd = s.sounds.get(id) orelse return lookup(it, text);
        if (eql(u8, name, "-gain")) return num(it, snd.gain);
        if (eql(u8, name, "-frames")) return .{ .int = @intCast(snd.frames()) };
        if (eql(u8, name, "-length")) return num(it, @as(f64, @floatFromInt(snd.frames())) * 1000 / @as(f64, @floatFromInt(s.rate)));
        return it.fail("bad option \"{s}\": must be -frames, -gain, or -length", .{name});
    }
    if (idOf(text, "voice")) |id| {
        const v = s.voices.get(id) orelse return lookup(it, text);
        if (eql(u8, name, "-gain")) return num(it, v.gain);
        if (eql(u8, name, "-pan")) return num(it, v.pan);
        if (eql(u8, name, "-sound")) return .{ .str = try std.fmt.allocPrint(it.alloc(), "sound{d}", .{v.sound}) };
        return it.fail("bad option \"{s}\": must be -gain, -pan, or -sound", .{name});
    }
    return lookup(it, text);
}

fn optionsOf(text: []const u8) []const []const u8 {
    if (std.mem.startsWith(u8, text, "sound")) return &.{ "-frames", "-gain", "-length" };
    return &.{ "-gain", "-pan", "-sound" };
}

fn configureId(it: *Interp, s: *State, text: []const u8, args: []const Value) Error!Value {
    if (args.len == 0) {
        _ = try idOption(it, s, text, "-gain");
        var items: std.ArrayList(Value) = .empty;
        for (optionsOf(text)) |o| try items.appendSlice(it.alloc(), &.{ .{ .str = o }, try idOption(it, s, text, o) });
        return value.newList(it.alloc(), items.items);
    }
    if (args.len == 1) return idOption(it, s, text, try it.str(args[0]));
    if (args.len % 2 != 0) return it.fail("value for \"{s}\" missing", .{try it.str(args[args.len - 1])});
    const eql = std.mem.eql;
    if (idOf(text, "sound")) |id| {
        const snd = s.sounds.get(id) orelse return lookup(it, text);
        var g: f64 = snd.gain;
        var i: usize = 0;
        while (i < args.len) : (i += 2) {
            const name = try it.str(args[i]);
            if (eql(u8, name, "-gain")) g = try real(it, args[i + 1], "gain", 0, 1) else if (eql(u8, name, "-frames") or eql(u8, name, "-length"))
                return it.fail("option \"{s}\" is read-only", .{name})
            else _ = try idOption(it, s, text, name);
        }
        // The gain of a sound is read by the mixer; one f32 store.
        @atomicStore(f32, &snd.gain, @floatCast(g), .release);
        return Value.empty;
    }
    const id = idOf(text, "voice") orelse return lookup(it, text);
    const v = s.voices.getPtr(id) orelse return lookup(it, text);
    var g: f64 = v.gain;
    var p: f64 = v.pan;
    var i: usize = 0;
    while (i < args.len) : (i += 2) {
        const name = try it.str(args[i]);
        if (eql(u8, name, "-gain")) g = try real(it, args[i + 1], "gain", 0, 1) else if (eql(u8, name, "-pan")) p = try real(it, args[i + 1], "pan", -1, 1) else if (eql(u8, name, "-sound"))
            return it.fail("option \"-sound\" is read-only", .{})
        else _ = try idOption(it, s, text, name);
    }
    const e = try running(it, s);
    if (!e.cmds.push(.{ .set = .{ .id = id, .gain = @floatCast(g), .pan = @floatCast(p) } })) return it.failCode("ZTCL AUDIO BUSY", "the audio engine is busy", .{});
    v.gain = @floatCast(g);
    v.pan = @floatCast(p);
    try pump(it, s);
    return Value.empty;
}

// ---- The clock, render, and info ----

fn position(it: *Interp, s: *State) Error!Value {
    const e = try running(it, s);
    const r: f64 = @floatFromInt(e.rate);
    const f: f64 = @floatFromInt(e.frame);
    return value.newList(it.alloc(), &.{
        .{ .str = "frame" }, .{ .int = @intCast(e.frame) },
        .{ .str = "ms" },    try num(it, f * 1000 / r),
        .{ .str = "time" },  .{ .int = @intCast(e.frame * 1_000_000_000 / e.rate) },
    });
}

/// Applies the commands of an offline engine at once: its voice ends and
/// its freed sounds.
fn pump(it: *Interp, s: *State) Error!void {
    const e = s.engine orelse return;
    if (s.device != .offline) return;
    var none: [0]f32 = .{};
    e.render(&none);
    try drain(it, s);
}

fn drain(it: *Interp, s: *State) Error!void {
    const e = s.engine orelse return;
    while (e.events.pop()) |ev| {
        if (!s.voices.swapRemove(ev.id)) continue;
        try device.finishWith(it, ev.id, .{ .sound = if (ev.stopped) .stopped else .done });
    }
    while (e.freed.pop()) |snd| freeSound(gpa(it), snd);
}

fn render(it: *Interp, s: *State, args: []const Value) Error!Value {
    if (args.len != 1 and args.len != 3) return it.wrongArgs("ztcl::audio render ms ?-format s16|f32?");
    const e = try running(it, s);
    if (s.device != .offline) return it.failCode("ZTCL AUDIO DEVICE", "render needs the device offline", .{});
    var f32_out = false;
    if (args.len == 3) {
        const opt = try it.str(args[1]);
        if (!std.mem.eql(u8, opt, "-format")) return it.fail("bad option \"{s}\": must be -format", .{opt});
        const t = try it.str(args[2]);
        if (std.mem.eql(u8, t, "f32")) f32_out = true else if (!std.mem.eql(u8, t, "s16")) return it.fail("bad format \"{s}\": must be f32 or s16", .{t});
    }
    const ms = try real(it, args[0], "time", 0, max_render_ms);
    const frames: u64 = @intFromFloat(@round(ms * @as(f64, @floatFromInt(e.rate)) / 1000));
    const width: usize = if (f32_out) 4 else 2;
    const out = try it.alloc().alloc(u8, @intCast(frames * 2 * width));
    try it.checkMem();
    var buf: [block * 2]f32 = undefined;
    var done: u64 = 0;
    while (done < frames) {
        const n: usize = @intCast(@min(block, frames - done));
        const units: u64 = @max(1, e.live()) * ((n + 63) / 64);
        if (it.compute_limit < units) return it.fail("compute limit reached", .{});
        it.compute_limit -= units;
        e.render(buf[0 .. n * 2]);
        for (buf[0 .. n * 2], 0..) |x, k| {
            const at: usize = @intCast((done * 2 + k) * width);
            if (f32_out) {
                std.mem.writeInt(u32, out[at..][0..4], @bitCast(x), .little);
            } else {
                const c = std.math.clamp(x, -1, 1);
                std.mem.writeInt(i16, out[at..][0..2], @intFromFloat(@round(c * 32767)), .little);
            }
        }
        try drain(it, s);
        done += n;
    }
    return @import("../more.zig").bytesValue(it, out);
}

fn info(it: *Interp, s: *State, args: []const Value) Error!Value {
    if (args.len > 1) return it.wrongArgs("ztcl::audio info ?id?");
    if (args.len == 0) {
        var items: std.ArrayList(Value) = .empty;
        for (s.sounds.keys()) |id| try items.append(it.alloc(), .{ .str = try std.fmt.allocPrint(it.alloc(), "sound{d}", .{id}) });
        for (s.voices.keys()) |id| try items.append(it.alloc(), .{ .str = try std.fmt.allocPrint(it.alloc(), "voice{d}", .{id}) });
        return value.newList(it.alloc(), items.items);
    }
    const text = try it.str(args[0]);
    var items: std.ArrayList(Value) = .empty;
    try items.appendSlice(it.alloc(), &.{ .{ .str = "type" }, .{ .str = kindOf(text) } });
    _ = try idOption(it, s, text, "-gain");
    for (optionsOf(text)) |o| try items.appendSlice(it.alloc(), &.{ .{ .str = o[1..] }, try idOption(it, s, text, o) });
    return value.newList(it.alloc(), items.items);
}

/// Runs a subcommand of the engine. Gives null for a subcommand of
/// `audio.zig`.
pub fn dispatch(it: *Interp, sub: []const u8, args: []const Value, readFile: *const fn (*Interp, Value) Error![]const u8) Error!?Value {
    const eql = std.mem.eql;
    if (eql(u8, sub, "configure")) {
        const s = try state(it);
        if (args.len > 0) {
            const first = try it.str(args[0]);
            if (first.len > 0 and first[0] != '-') return try configureId(it, s, first, args[1..]);
        }
        return try configureEngine(it, s, args);
    }
    if (eql(u8, sub, "cget")) {
        const s = try state(it);
        if (args.len == 1) return try engineOption(it, s, try it.str(args[0]));
        if (args.len == 2) return try idOption(it, s, try it.str(args[0]), try it.str(args[1]));
        return it.wrongArgs("ztcl::audio cget ?id? option");
    }
    if (eql(u8, sub, "load")) return try load(it, try state(it), args, readFile);
    if (eql(u8, sub, "unload")) {
        if (args.len != 1) return it.wrongArgs("ztcl::audio unload sound");
        return try unload(it, try state(it), try it.str(args[0]));
    }
    if (eql(u8, sub, "position")) {
        if (args.len != 0) return it.wrongArgs("ztcl::audio position");
        return try position(it, try state(it));
    }
    if (eql(u8, sub, "render")) return try render(it, try state(it), args);
    if (eql(u8, sub, "info")) return try info(it, try state(it), args);
    // A word of the form soundN is an id of the engine, and FILE a file.
    if (eql(u8, sub, "play") and args.len >= 1 and idOf(try it.str(args[0]), "sound") != null) return try play(it, try state(it), args);
    if (eql(u8, sub, "stop") and args.len >= 1 and idOf(try it.str(args[0]), "voice") != null) return try stop(it, try state(it), args);
    return null;
}

// ---- Tests: the device offline, so each run gives the same bytes ----

fn testInterp(it: *Interp) !void {
    try it.init(std.testing.allocator);
    @import("../testkit.zig").fakeEvents(it);
    try it.allow(@backingInt(interp.Capability.audio) | @backingInt(interp.Capability.event));
}

fn expectEval(it: *Interp, script: []const u8, want: []const u8) !void {
    const got = it.eval(script) catch {
        std.debug.print("error: {s}\n", .{try it.str(it.result)});
        return error.TestUnexpectedResult;
    };
    try std.testing.expectEqualStrings(want, try it.str(got));
}

fn expectError(it: *Interp, script: []const u8, msg: []const u8, code: []const u8) !void {
    _ = it.eval(script) catch {
        try std.testing.expectEqualStrings(msg, try it.str(it.result));
        try std.testing.expectEqualStrings(code, try it.str(it.error_code));
        return;
    };
    return error.TestUnexpectedResult;
}

test "audio engine: a voice starts at its exact frame, and render is the same each run" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    try expectEval(&it, "ztcl::audio configure -device offline -rate 48000; ztcl::audio cget -device", "offline");
    try expectEval(&it, "set click [ztcl::audio load -wave square -freq 1000 -length 5 -attack 0 -release 0]", "sound1");
    try expectEval(&it, "ztcl::audio cget $click -frames", "240");
    try expectEval(&it, "set v [ztcl::audio play $click -at 1000 -gain 0.5]", "voice2");
    // 30 ms = 1440 frames of s16 stereo: the first sound is frame 1000.
    try expectEval(&it,
        \\set b [ztcl::audio render 30]
        \\binary scan $b s* s
        \\list [string length $b] [expr {[lsearch -not -exact $s 0] / 2}] [lindex $s 2000] [lindex $s 2001]
    , "5760 1000 16384 16384");
    // The voice ended at frame 1240, before the end of the render.
    try expectEval(&it, "list [ztcl::audio info] [ztcl::audio position]", "sound1 {frame 1440 ms 30 time 30000000}");
    // The same script in a new engine gives the same bytes.
    try expectEval(&it,
        \\ztcl::audio configure -device none
        \\ztcl::audio configure -device offline
        \\ztcl::audio play $click -at 1000 -gain 0.5
        \\expr {[ztcl::audio render 30] eq $b}
    , "1");
}

test "audio engine: -command of a voice, stop, -choke, and configure of a voice" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    try expectEval(&it,
        \\ztcl::audio configure -device offline
        \\set s [ztcl::audio load -wave sine -length 100]
        \\set a [ztcl::audio play $s -command {lappend ::ends a}]
        \\set b [ztcl::audio play $s -in 10 -command {lappend ::ends b}]
        \\ztcl::audio configure $b -pan -0.5 -gain 0.25
        \\list [ztcl::audio cget $b -pan] [ztcl::audio configure $b]
    , "-0.5 {-gain 0.25 -pan -0.5 -sound sound1}");
    try expectEval(&it,
        \\ztcl::audio stop $a
        \\ztcl::audio render 50
        \\update
        \\set ::ends
    , "a {status stopped}");
    try expectEval(&it,
        \\ztcl::audio render 100
        \\update
        \\list $::ends [ztcl::audio stop $b] [ztcl::audio info]
    , "{a {status stopped} b {status done}} {} sound1");
    // A choke group stops the voice before it.
    try expectEval(&it,
        \\set ::ends {}
        \\set c [ztcl::audio play $s -choke 1 -command {lappend ::ends c}]
        \\set d [ztcl::audio play $s -choke 1 -in 20 -command {lappend ::ends d}]
        \\ztcl::audio render 30
        \\update
        \\set ::ends
    , "c {status stopped}");
}

test "audio engine: a WAV file, unload, and info" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    const ta = std.testing.allocator;
    const wav = try sound.wavBytes(ta, 24000, 1, &.{ 16384, 16384, 16384, 16384 });
    defer ta.free(wav);
    try it.setVar("wav", try @import("../more.zig").bytesValue(&it, try it.alloc().dupe(u8, wav)));
    try expectEval(&it,
        \\ztcl::audio configure -device offline -rate 48000
        \\set s [ztcl::audio load -data $wav -gain 0.5]
        \\list [ztcl::audio cget $s -frames] [ztcl::audio info $s]
    , "8 {type sound frames 8 gain 0.5 length 0.16666666666666666}");
    try expectEval(&it, "ztcl::audio unload $s; ztcl::audio info", "");
}

test "audio engine: the errors" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    try expectError(&it, "ztcl::audio load -wave sine", "no audio device: use ztcl::audio configure -device", "ZTCL AUDIO DEVICE");
    try expectError(&it, "ztcl::audio configure -device default", "the audio device is not available on this platform", "ZTCL AUDIO UNAVAILABLE");
    try expectError(&it, "ztcl::audio configure -device loud", "bad device \"loud\": must be default, none, or offline", "NONE");
    try expectError(&it, "ztcl::audio configure -fast 1", "bad option \"-fast\": must be -command, -device, -latency, or -rate", "NONE");
    _ = try it.eval("ztcl::audio configure -device offline; set s [ztcl::audio load -wave sine]");
    try expectError(&it, "ztcl::audio play sound9", "sound \"sound9\" doesn't exist", "TCL LOOKUP AUDIO sound9");
    try expectError(&it, "ztcl::audio cget voice7 -gain", "voice \"voice7\" doesn't exist", "TCL LOOKUP AUDIO voice7");
    try expectError(&it, "ztcl::audio play $s -gain 2", "bad gain \"2\": must be 0 to 1", "ZTCL AUDIO VALUE");
    try expectError(&it, "ztcl::audio play $s -gain loud", "expected floating-point number but got \"loud\"", "NONE");
    try expectError(&it, "ztcl::audio configure $s -frames 3", "option \"-frames\" is read-only", "NONE");
    try expectError(&it, "ztcl::audio configure -rate 44100", "can't change -rate with sounds loaded: unload them first", "ZTCL AUDIO BUSY");
    try expectError(&it, "ztcl::audio load -data notawav", "not a WAV file of PCM or float, with 1 or 2 channels", "ZTCL AUDIO FORMAT");
    // stop of a voice that ended is no error, as `after cancel`.
    try expectEval(&it, "ztcl::audio stop voice99", "");
}

test "audio engine: the memory and the compute limits" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    _ = try it.eval("ztcl::audio configure -device offline");
    it.mem_limit = it.memUsed() + (4 << 20);
    // 60 s of stereo f32 is 23 MB: an error of the limit, or of the
    // hard cap of the heap.
    if (it.eval("ztcl::audio load -wave sine -length 60000")) |_| return error.TestUnexpectedResult else |_| {}
    try std.testing.expectEqualStrings("", try it.str(try it.eval("ztcl::audio info")));
    it.mem_limit = std.math.maxInt(usize);
    _ = try it.eval("set s [ztcl::audio load -wave sine -length 1000]; ztcl::audio play $s");
    it.compute_limit = 100;
    try expectError(&it, "ztcl::audio render 1000", "compute limit reached", "NONE");
}

test "audio engine: the bytes of a render are the same on each platform" {
    // The hash of the same render on macOS arm64 and on macOS x86-64:
    // waves, a resampled WAV of 44.1 kHz, pan, gain, and -in.
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    const got = try it.eval(
        \\ztcl::audio configure -device offline -rate 48000
        \\set click [ztcl::audio load -wave square -freq 1500 -length 30 -decay 25 -sustain 0]
        \\set tone [ztcl::audio load -wave sine -freq 440 -length 500 -attack 10 -release 50]
        \\set noise [ztcl::audio load -wave noise -length 200]
        \\set pcm {}
        \\for {set i 0} {$i < 4410} {incr i} { lappend pcm [expr {(($i * 37) % 2000 - 1000) * 16}] }
        \\set data [binary format a4ia4a4issiissa4i RIFF [expr {36 + 8820}] WAVE {fmt } 16 1 1 44100 88200 2 16 data 8820][binary format s* $pcm]
        \\set wav [ztcl::audio load -data $data -gain 0.8]
        \\foreach beat {0 1 2 3} { ztcl::audio play $click -at [expr {$beat * 24000}] -gain [expr {$beat ? 0.6 : 1.0}] }
        \\ztcl::audio play $tone -at 1000 -pan -0.3 -gain 0.7
        \\ztcl::audio play $noise -in 300 -pan 0.5 -gain 0.2
        \\ztcl::audio play $wav -in 700
        \\ztcl::audio render 2000 -format f32
    );
    const bytes = try @import("../more.zig").bytesOf(&it, got);
    try std.testing.expectEqual(@as(usize, 768000), bytes.len);
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    try std.testing.expectEqualStrings("5207bb7345c3f6ce2b6f423168bf67062e9d053ee11e2771a9594bc3c4f1edfe", &std.fmt.bytesToHex(digest, .lower));
}
