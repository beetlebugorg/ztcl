//! The tests of `ztcl::audio` (`cmd.zig`), with the device offline, so
//! each run gives the same bytes: the engine, the patterns, the tempo,
//! and the events of a fake output.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("../interp/interp.zig");
const value = @import("../value.zig");
const device = @import("../device.zig");
const sound = @import("sound.zig");
const Interp = interp.Interp;
const Value = value.Value;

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
        try std.testing.expectEqualStrings(code, try it.str(it.err.code));
        return;
    };
    return error.TestUnexpectedResult;
}

test "audio engine: a note takes a voice at its start, so 10,000 queued notes all sound (#2517)" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    try expectEval(&it,
        \\ztcl::audio configure -device offline -rate 48000
        \\set s [ztcl::audio load -wave sine -freq 440 -length 100 -gain 0.2]
        \\set d [ztcl::audio cget -schedule]
        \\ztcl::audio configure -schedule 16384
        \\for {set i 0} {$i < 10000} {incr i} { ztcl::audio play $s -at [expr {$i * 288}] }
        \\list $d [ztcl::audio info engine]
    , "256 {playing 0 queued 10000 voices 64 schedule 16384}");
    // Each second of the render has sound: no note was stolen before it
    // started.
    try expectEval(&it,
        \\set pcm [ztcl::audio render 60000 -format s16]
        \\set zero [string repeat \x00 192000]
        \\set silent 0
        \\for {set k 0} {$k < 60} {incr k} {
        \\    if {[string range $pcm [expr {$k * 192000}] [expr {$k * 192000 + 191999}]] eq $zero} {incr silent}
        \\}
        \\list $silent [dict get [ztcl::audio info engine] queued]
    , "0 0");
    // A stop before the start of a note: the note never sounds. A voice
    // count of 1 steals the playing note, never a note that waits.
    try expectEval(&it,
        \\ztcl::audio render 1000
        \\ztcl::audio configure -voices 1
        \\set a [ztcl::audio play $s -in 10]
        \\ztcl::audio stop $a
        \\set b [ztcl::audio play $s -in 500]
        \\set c [ztcl::audio play $s -in 520]
        \\set pcm [ztcl::audio render 400 -format s16]
        \\list [expr {$pcm eq [string repeat \x00 [string length $pcm]]}] [ztcl::audio cget -voices] [dict get [ztcl::audio info engine] queued]
    , "1 1 2");
    try expectError(&it, "ztcl::audio configure -voices 65", "bad voice count \"65\": must be 1 to 64", "ZTCL AUDIO VALUE");
    // A full schedule refuses a play: it drops no note.
    try expectError(&it,
        \\ztcl::audio configure -voices 64
        \\for {set i 0} {$i < 20000} {incr i} { ztcl::audio play $s -in 1000000 }
    , "the schedule of the audio engine is full: 16384 notes wait", "ZTCL AUDIO FULL");
    // The schedule takes its size from -schedule, and does not shrink
    // below the notes that wait (#2544).
    try expectError(&it, "ztcl::audio configure -schedule 0", "bad schedule \"0\": must be 1 to 16384", "ZTCL AUDIO VALUE");
    try expectError(&it, "ztcl::audio configure -schedule 10", "can't make the schedule 10: 16384 notes wait", "ZTCL AUDIO BUSY");
}

test "audio engine: a voice starts at its exact frame, and render is the same each run" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    try expectEval(&it, "ztcl::audio configure -device offline -rate 48000; ztcl::audio cget -device", "offline");
    try expectEval(&it, "ztcl::audio cget -lead", "0");
    try expectError(&it, "ztcl::audio configure -lead 5", "option \"-lead\" is read-only", "NONE");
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

test "audio engine: the schedule takes the size of -schedule at the first play (#2544)" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    try expectEval(&it,
        \\ztcl::audio configure -device none
        \\ztcl::audio configure -device offline -schedule 3
        \\set s [ztcl::audio load -wave sine -length 10]
        \\set r [list [catch {foreach k {1 2 3 4} {ztcl::audio play $s -in 100}} m] $m]
        \\ztcl::audio configure -schedule 8
        \\lappend r [string match voice* [ztcl::audio play $s -in 100]] [ztcl::audio info engine]
    , "1 {the schedule of the audio engine is full: 3 notes wait} 1 {playing 0 queued 4 voices 64 schedule 8}");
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

test "audio engine: play FILE on the engine, with -volume, -loop, volume, and the unload at the end (ztcl#1140)" {
    // A host with no player of its own plays a file on the engine. The
    // sound of 8 frames plays 3 times, so 24 frames of the render sound.
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    const ta = std.testing.allocator;
    const wav = try sound.wavBytes(ta, 24000, 1, &.{ 16384, 16384, 16384, 16384 });
    defer ta.free(wav);
    try it.setVar("wav", try @import("../more.zig").bytesValue(&it, try it.alloc().dupe(u8, wav)));
    try expectEval(&it,
        \\proc sounding {ms} {
        \\    binary scan [ztcl::audio render $ms] s* out
        \\    expr {([llength $out] - [llength [lsearch -all -exact $out 0]]) / 2}
        \\}
        \\ztcl::audio configure -device offline -rate 48000
        \\set v [ztcl::audio play -data $wav -volume 0.5 -loop 3 -command {lappend ::ends}]
        \\list $v [ztcl::audio volume $v] [ztcl::audio info]
    , "voice2 0.5 {sound1 voice2}");
    // The end of the voice unloads its sound.
    try expectEval(&it, "set n [sounding 1]; update; list $n $::ends [ztcl::audio info]", "24 {{status done}} {}");
    // -loop 0 plays until stop, and volume sets the gain of the voice.
    try expectEval(&it,
        \\set ::ends {}
        \\set w [ztcl::audio play -data $wav -loop 0 -command {lappend ::ends}]
        \\ztcl::audio volume $w 0.25
        \\binary scan [ztcl::audio render 1] s* out
        \\list [sounding 1] [tcl::mathfunc::max {*}$out]
    , "48 4728");
    try expectEval(&it, "ztcl::audio stop $w; ztcl::audio render 10; update; list $::ends [ztcl::audio info]", "{{status stopped}} {}");
    try expectEval(&it, "catch {ztcl::audio volume $w} m; set m", "voice \"voice4\" doesn't exist");
}

test "audio engine: the errors of load -layers" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    _ = try it.eval("ztcl::audio configure -device offline");
    try expectError(&it, "ztcl::audio load -layers {}", "bad layers: must be a list of a top gain and its files, for each layer", "NONE");
    try expectError(&it, "ztcl::audio load -layers {0.5}", "bad layers: must be a list of a top gain and its files, for each layer", "NONE");
    try expectError(&it, "ztcl::audio load -layers {0.5 {}}", "bad layers: a layer needs one file at least", "NONE");
    try expectError(&it, "ztcl::audio load -layers {0.5 a.wav 0.5 b.wav}", "bad layers: each top gain must be above the one before it and above 0", "NONE");
    try expectError(&it, "ztcl::audio load -layers {0 a.wav}", "bad layers: each top gain must be above the one before it and above 0", "NONE");
    try expectError(&it, "ztcl::audio load -layers {0.5 a.wav} -freq 3", "bad option \"-freq\": must be -gain", "NONE");
}

test "audio engine: the errors" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    try expectError(&it, "ztcl::audio load -wave sine", "no audio device: use ztcl::audio configure -device", "ZTCL AUDIO DEVICE");
    try expectError(&it, "ztcl::audio configure -device default", "the audio device is not available on this platform", "ZTCL AUDIO UNAVAILABLE");
    try expectError(&it, "ztcl::audio configure -device loud", "bad device \"loud\": must be default, none, or offline", "NONE");
    try expectError(&it, "ztcl::audio configure -fast 1", "bad option \"-fast\": must be -audible, -category, -command, -device, -interruption, -latency, -lead, -nowplaying, -rate, -schedule, or -voices", "NONE");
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

// ---- Tests of the sequencer ----

/// The procs of the tests of patterns: `onsets BYTES CHANNEL` gives the
/// frame of each start of sound in s16 stereo, and `last BYTES CHANNEL`
/// the last frame with sound.
const seq_procs =
    \\proc onsets {b ch {base 0}} {
    \\    binary scan $b s* s
    \\    set on {}
    \\    set prev 0
    \\    for {set i $ch} {$i < [llength $s]} {incr i 2} {
    \\        set v [expr {[lindex $s $i] != 0}]
    \\        if {$v && !$prev} { lappend on [expr {$base + $i / 2}] }
    \\        set prev $v
    \\    }
    \\    return $on
    \\}
    \\proc last {b ch} {
    \\    binary scan $b s* s
    \\    for {set i [expr {[llength $s] - 2 + $ch}]} {$i >= 0} {incr i -2} {
    \\        if {[lindex $s $i] != 0} { return [expr {$i / 2}] }
    \\    }
    \\    return -1
    \\}
    \\ztcl::audio configure -device offline -rate 48000
    \\set k [ztcl::audio load -wave square -freq 1 -length 5 -attack 0 -release 0]
    \\set long [ztcl::audio load -wave square -freq 1 -length 1500 -attack 0 -release 0]
;

fn seqInterp(it: *Interp) !void {
    try testInterp(it);
    _ = try it.eval(seq_procs);
}

test "audio pattern: the frame of each onset in straight time, and the beats" {
    var it: Interp = undefined;
    try seqInterp(&it);
    defer it.deinit();
    // 120 BPM, sixteenths: a step is 6,000 frames. {x 240} is one step late.
    try expectEval(&it,
        \\set m [ztcl::audio pattern [list $k {X . x . {x 240} . . . x x x x . . . .}] -subdivision 4 -loop 1 -command {lappend ::beats}]
        \\onsets [ztcl::audio render 2100] 0
    , "0 12000 30000 48000 54000 60000 66000");
    try expectEval(&it, "update; set ::beats",
        \\{bar 1 beat 1 step 1 accent 1 muted 0 frame 0} {bar 1 beat 2 step 5 accent 0 muted 0 frame 24000} {bar 1 beat 3 step 9 accent 0 muted 0 frame 48000} {bar 1 beat 4 step 13 accent 0 muted 0 frame 72000}
    );
    // -loop 1 ended the pattern at bar 2.
    try expectEval(&it, "list [ztcl::audio info] [ztcl::audio stop $m]", "{sound1 sound2} {}");
}

test "audio pattern: each beat at 120 BPM is a multiple of 24,000 frames after 10 minutes" {
    var it: Interp = undefined;
    try seqInterp(&it);
    defer it.deinit();
    try expectEval(&it,
        \\set ::f {}
        \\set m [ztcl::audio pattern [list $k {X x x x}] -command {apply {{b} {lappend ::f [dict get $b frame]}}}]
        \\for {set i 0} {$i < 60} {incr i} { ztcl::audio render 10000; update }
        \\set bad {}
        \\foreach x $::f { if {$x % 24000} { lappend bad $x } }
        \\list [llength $::f] [lindex $::f end] $bad [ztcl::audio position $m]
    , "1200 28776000 {} {bar 300 beat 4 step 4 muted 0}");
}

test "audio pattern: a tempo change at a frame keeps the position, and the beats stay exact" {
    var it: Interp = undefined;
    try seqInterp(&it);
    defer it.deinit();
    // 96 BPM is 30,000 frames a beat, so frame 45,000 is beat 1.5. From
    // there 120 BPM: beat 2 is half a beat of 24,000 frames later.
    try expectEval(&it,
        \\set ::f {}
        \\set m [ztcl::audio pattern [list $k {X x x x}] -tempo 96 -command {apply {{b} {lappend ::f [dict get $b frame]}}}]
        \\ztcl::audio tempo $m 120 -at 45000
        \\for {set i 0} {$i < 60} {incr i} { ztcl::audio render 10000; update }
        \\set bad {}
        \\foreach x [lrange $::f 2 end] { if {($x - 57000) % 24000} { lappend bad $x } }
        \\list [lrange $::f 0 3] $bad [ztcl::audio cget $m -tempo]
    , "{0 30000 57000 81000} {} 120");
}

test "audio pattern: a tempo change at a bar and at once" {
    var it: Interp = undefined;
    try seqInterp(&it);
    defer it.deinit();
    // 96 BPM to 104 BPM at bar 3, frame 240,000: a beat is 27,692.3 frames.
    try expectEval(&it,
        \\set m [ztcl::audio pattern [list $k {X x x x}] -tempo 96]
        \\ztcl::audio tempo $m 104 -bar 3
        \\set on [onsets [ztcl::audio render 7000] 0]
        \\list [lrange $on 7 11] [ztcl::audio cget $m -tempo]
    , "{210000 240000 267692 295384 323076} 104");
    // At once: the next beat comes at the new tempo from the frame of now.
    try expectEval(&it,
        \\ztcl::audio configure -device none
        \\ztcl::audio configure -device offline
        \\set m [ztcl::audio pattern [list $k {X x x x}] -tempo 120]
        \\set b [ztcl::audio render 750]
        \\ztcl::audio tempo $m 60
        \\onsets [ztcl::audio render 2000] 0 36000
    , "60000 108000");
    // configure -tempo applies at the next bar.
    try expectEval(&it,
        \\ztcl::audio configure -device none
        \\ztcl::audio configure -device offline
        \\set m [ztcl::audio pattern [list $k {X x x x}] -tempo 120]
        \\ztcl::audio render 100
        \\ztcl::audio configure $m -tempo 60
        \\list [onsets [ztcl::audio render 3000] 0 4800] [ztcl::audio cget $m -tempo]
    , "{24000 48000 72000 96000 144000} 60");
}

test "audio pattern: swing of a third and of a half, with subdivision 2 and 4" {
    var it: Interp = undefined;
    try seqInterp(&it);
    defer it.deinit();
    try expectEval(&it,
        \\set out {}
        \\foreach {sub sw} {2 0 2 0.333 2 0.5 4 0.333 4 0.5} {
        \\    ztcl::audio configure -device none
        \\    ztcl::audio configure -device offline
        \\    ztcl::audio pattern [list $k [lrepeat [expr {4 * $sub}] x]] -subdivision $sub -swing $sw -loop 1
        \\    lappend out [lrange [onsets [ztcl::audio render 1000] 0] 0 3]
        \\}
        \\join $out \n
    ,
        \\0 12000 24000 36000
        \\0 16000 24000 40000
        \\0 18000 24000 42000
        \\0 8000 12000 20000
        \\0 9000 12000 21000
    );
}

test "audio pattern: a gap of 4 bars and 2, and a count-in" {
    var it: Interp = undefined;
    try seqInterp(&it);
    defer it.deinit();
    // A bar is 96,000 frames. Bars 5 and 6 are muted, and post their beats.
    try expectEval(&it,
        \\set ::m {}
        \\set p [ztcl::audio pattern [list $k {X . . .}] -gap {4 2} -command {apply {{b} {if {[dict get $b beat] == 1} {lappend ::m [dict get $b muted]}}}}]
        \\set on [onsets [ztcl::audio render 4100] 0]
        \\set mid [ztcl::audio position $p]
        \\lappend on {*}[onsets [ztcl::audio render 4000] 0 196800]
        \\set muted [ztcl::audio position -heard $p]
        \\lappend on {*}[onsets [ztcl::audio render 6000] 0 388800]
        \\update
        \\list $on $::m $mid $muted
    , "{0 96000 192000 288000 576000 672000} {0 0 0 0 1 1 0 0} {bar 3 beat 1 step 1 muted 0} {bar 5 beat 1 step 1 muted 1}");
    // A count-in of one bar: four clicks, then bar 1 at frame 96,000.
    try expectEval(&it,
        \\ztcl::audio configure -device none
        \\ztcl::audio configure -device offline
        \\set ::b {}
        \\ztcl::audio pattern [list $k {X . x .}] -countin 1 -command {apply {{b} {lappend ::b [dict get $b bar].[dict get $b beat]}}}
        \\set on [onsets [ztcl::audio render 4100] 0]
        \\update
        \\list $on $::b
    , "{0 24000 48000 72000 96000 144000 192000} {0.1 0.2 0.3 0.4 1.1 1.2 1.3 1.4 2.1}");
}

test "audio pattern: a pattern of two bars with a shorter track, and a choke group" {
    var it: Interp = undefined;
    try seqInterp(&it);
    defer it.deinit();
    // The kick has 8 steps, two bars, on the left; the hi-hat 1 step, on
    // each beat, on the right. The cycle is the longest track.
    try expectEval(&it,
        \\ztcl::audio pattern [list [list $k -pan -1] {X . . . . . X .} [list $k -pan 1 -gain 0.5] {x}] -loop 4
        \\set b [ztcl::audio render 8100]
        \\list [onsets $b 0] [llength [onsets $b 1]] [ztcl::audio info]
    , "{0 144000 192000 336000} 16 {sound1 sound2}");
    // The open hi-hat (left) and the closed one (right) share choke group
    // 1: the closed hit at beat 3 stops the open one with a fade of 64
    // frames.
    try expectEval(&it,
        \\ztcl::audio configure -device none
        \\ztcl::audio configure -device offline
        \\ztcl::audio pattern [list [list $long -pan -1 -choke 1] {X . . .} [list $k -pan 1 -choke 1] {. . x .}] -loop 1
        \\set b [ztcl::audio render 2000]
        \\list [last $b 0] [onsets $b 1]
    , "48063 48000");
}

test "audio pattern: configure -tracks applies at the next step, with no hit played twice" {
    var it: Interp = undefined;
    try seqInterp(&it);
    defer it.deinit();
    try expectEval(&it,
        \\set m [ztcl::audio pattern [list $k {x x x x}] -loop 1]
        \\set b [ztcl::audio render 530]
        \\ztcl::audio configure $m -tracks [list $k {x x . X}]
        \\set on [concat [onsets $b 0] [onsets [ztcl::audio render 1500] 0 25440]]
        \\list $on [ztcl::audio info]
    , "{0 24000 72000} {sound1 sound2}");
    try expectError(&it, "set m [ztcl::audio pattern [list $k {x x x x}]]; ztcl::audio configure $m -tracks [list $k {x x x x x x x x}]", "bad tracks: a cycle of 8 steps must stay 4 steps", "ZTCL AUDIO VALUE");
    try expectEval(&it, "ztcl::audio cget $m -tracks", "sound1 {x x x x}");
    try expectEval(&it, "ztcl::audio configure $m -tracks [list $k {x . . .} $long {. x}]; ztcl::audio cget $m -tracks", "sound1 {x . . .} sound2 {. x}");
    try expectEval(&it, "ztcl::audio info $m", "type pattern accent 0.6 command {} countin 0 gap {} loop 0 meter 4/4 subdivision 1 swing 0 tempo 120 tracks {sound1 {x . . .} sound2 {. x}}");
}

test "audio pattern: the limits and the errors" {
    var it: Interp = undefined;
    try seqInterp(&it);
    defer it.deinit();
    try expectError(&it, "ztcl::audio pattern [list $k {x}] -tempo 500", "bad tempo \"500\": must be 20 to 400", "ZTCL AUDIO VALUE");
    try expectError(&it, "ztcl::audio pattern [list $k {x}] -tempo fast", "expected floating-point number but got \"fast\"", "NONE");
    try expectError(&it, "ztcl::audio pattern [list $k {x}] -meter 5/3", "bad meter \"5/3\": must be N/D with N from 1 to 32 and D 1, 2, 4, 8, 16, or 32", "ZTCL AUDIO VALUE");
    try expectError(&it, "ztcl::audio pattern [list $k {x}] -subdivision 7", "bad subdivision \"7\": must divide the 960 ticks of a beat", "ZTCL AUDIO VALUE");
    try expectError(&it, "ztcl::audio pattern [list $k {x}] -subdivision 17", "bad subdivision \"17\": must be 1 to 16", "ZTCL AUDIO VALUE");
    try expectError(&it, "ztcl::audio pattern [list $k {x}] -swing 0.6", "bad swing \"0.6\": must be 0 to 0.5", "ZTCL AUDIO VALUE");
    try expectError(&it, "ztcl::audio pattern [list $k {x}] -gap {1 2 3}", "bad gap \"1 2 3\": must be {} or {PLAY MUTE}", "ZTCL AUDIO VALUE");
    try expectError(&it, "ztcl::audio pattern [list $k {x}] -fast 1", "bad option \"-fast\": must be -accent, -at, -command, -countin, -gap, -in, -loop, -meter, -subdivision, -swing, or -tempo", "NONE");
    try expectError(&it, "ztcl::audio pattern [list $k {x y}]", "bad step \"y\": must be X, x, ., a gain from 0 to 1, or {X TICKS}", "NONE");
    try expectError(&it, "ztcl::audio pattern [list $k {x 2}]", "bad gain \"2\": must be 0 to 1", "ZTCL AUDIO VALUE");
    try expectError(&it, "ztcl::audio pattern [list $k {{x 960}}]", "bad offset \"960\": must be 0 to 959", "ZTCL AUDIO VALUE");
    try expectError(&it, "ztcl::audio pattern [list $k {x x x x x x}]", "bad track of 6 steps: a track longer than a bar has whole bars of 4 steps", "ZTCL AUDIO VALUE");
    try expectError(&it, "ztcl::audio pattern [list $k {}]", "a track has no steps", "ZTCL AUDIO VALUE");
    try expectError(&it, "ztcl::audio pattern [list $k]", "bad tracks: must be a list of SOUND STEPS pairs", "NONE");
    try expectError(&it, "ztcl::audio pattern [list [list $k -loud 1] x]", "bad option \"-loud\": must be -choke, -gain, or -pan", "NONE");
    try expectError(&it, "ztcl::audio pattern [list sound9 x]", "sound \"sound9\" doesn't exist", "TCL LOOKUP AUDIO sound9");
    try expectError(&it, "ztcl::audio tempo pattern9 100", "pattern \"pattern9\" doesn't exist", "TCL LOOKUP AUDIO pattern9");
    try expectError(&it, "ztcl::audio cget pattern9 -tempo", "pattern \"pattern9\" doesn't exist", "TCL LOOKUP AUDIO pattern9");
    try expectError(&it, "ztcl::audio position pattern9", "pattern \"pattern9\" doesn't exist", "TCL LOOKUP AUDIO pattern9");
    try expectError(&it, "ztcl::audio pattern", "wrong # args: should be \"ztcl::audio pattern tracks ?option value ...?\"", "TCL WRONGARGS");
    // The limits: tracks, steps, patterns, and tempo changes that wait.
    try expectError(&it, "ztcl::audio pattern [concat {*}[lrepeat 65 [list $k x]]]", "too many tracks: at most 64", "ZTCL AUDIO LIMIT");
    try expectError(&it, "ztcl::audio pattern [list $k [lrepeat 260 x]]", "too many steps in a track: at most 256", "ZTCL AUDIO LIMIT");
    try expectEval(&it, "set m [ztcl::audio pattern [list $k x]]; for {set i 3} {$i < 11} {incr i} { ztcl::audio tempo $m 100 -bar $i }", "");
    try expectError(&it, "ztcl::audio tempo $m 100 -bar 20", "too many tempo changes wait: at most 8", "ZTCL AUDIO LIMIT");
    try expectError(&it, "ztcl::audio tempo $m 100 -bar 0", "bad bar \"0\": must be 1 or more", "ZTCL AUDIO VALUE");
    try expectError(&it, "ztcl::audio tempo $m 100 -in 5", "bad option \"-in\": must be -at or -bar", "NONE");
    try expectError(&it, "ztcl::audio configure $m -countin 2", "option \"-countin\" is read-only", "NONE");
    try expectError(&it, "ztcl::audio configure $m -swing 0.2 -fast 1", "bad option \"-fast\": must be -accent, -command, -countin, -gap, -loop, -meter, -subdivision, -swing, -tempo, or -tracks", "NONE");
    try expectEval(&it, "ztcl::audio cget $m -swing", "0");
    try expectEval(&it, "for {set i 0} {$i < 15} {incr i} { ztcl::audio pattern [list $k x] }", "");
    try expectError(&it, "ztcl::audio pattern [list $k x]", "too many patterns: at most 16", "ZTCL AUDIO LIMIT");
    // stop ends a pattern at once, and frees its slot.
    try expectEval(&it, "ztcl::audio stop $m; ztcl::audio pattern [list $k x]", "pattern19");
}

test "audio load: a file that is no WAV goes to the decoder of the host" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    var f: FakeOutput = .{};
    var host = f.table();
    host.audio_decode = FakeOutput.decode;
    it.hosts.device = host;
    // The device offline decodes only WAV.
    _ = try it.eval("ztcl::audio configure -device offline");
    try expectError(&it, "ztcl::audio load -data FAKE", "not a WAV file of PCM or float, with 1 or 2 channels", "ZTCL AUDIO FORMAT");
    _ = try it.eval("ztcl::audio configure -device default");
    try expectEval(&it, "set s [ztcl::audio load -data FAKE]; ztcl::audio play $s; llength [ztcl::audio info]", "2");
    try std.testing.expectEqual(@as(f32, 0.5), f.pull(50));
    try expectError(&it, "ztcl::audio load -data MP3?", "not a WAV file or an audio file that this host decodes", "ZTCL AUDIO FORMAT");
    // A WAV file still decodes in ztcl.
    const wav = try sound.wavBytes(std.testing.allocator, 48000, 1, &.{ 8192, 8192 });
    defer std.testing.allocator.free(wav);
    try it.setVar("wav", try @import("../more.zig").bytesValue(&it, try it.alloc().dupe(u8, wav)));
    try expectEval(&it, "ztcl::audio load -data $wav", "sound3");
    _ = try it.eval("ztcl::audio configure -device none");
}

test "audio pattern: the bytes of a render are the same on each run" {
    var it: Interp = undefined;
    try seqInterp(&it);
    defer it.deinit();
    const script =
        \\ztcl::audio configure -device none
        \\ztcl::audio configure -device offline
        \\set tone [ztcl::audio load -wave sine -freq 220 -length 120 -decay 100 -sustain 0]
        \\set hat [ztcl::audio load -wave noise -length 40 -decay 35 -sustain 0]
        \\set m [ztcl::audio pattern [list $tone {X . x . . . {x 120} . X . x . . . 0.3 .} [list $hat -pan 0.4 -gain 0.7 -choke 2] {x x x 0.5}] -tempo 112 -subdivision 4 -swing 0.333 -gap {2 1} -countin 1]
        \\ztcl::audio tempo $m 126 -bar 3
        \\ztcl::audio render 6000 -format f32
    ;
    const a = try @import("../more.zig").bytesOf(&it, try it.eval(script));
    const first = try std.testing.allocator.dupe(u8, a);
    defer std.testing.allocator.free(first);
    const b = try @import("../more.zig").bytesOf(&it, try it.eval(script));
    try std.testing.expectEqualSlices(u8, first, b);
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(b, &digest, .{});
    try std.testing.expectEqualStrings("8f5a05ea2c80950f50dc2276c7081daf43a1539ce3fc8acb16f88286d8081120", &std.fmt.bytesToHex(digest, .lower));
}

/// A host with a sound output for the tests: `audio_open` keeps the
/// stream, and the test calls its `render` as the audio thread does.
const FakeOutput = struct {
    stream: ?*const device.AudioStream = null,
    opens: u32 = 0,
    closes: u32 = 0,
    rate: u32 = 0,
    latency: u32 = 0,
    /// False: the system has no sound output.
    has_output: bool = true,
    paused: bool = false,
    /// False: the system does not let the output start again.
    may_resume: bool = true,
    /// The buffers that the output lost (`Host.audio_late`).
    late: u32 = 0,
    /// What `Host.audio_audible` gives for the category `alarm`.
    alarm_audible: device.Audible = .yes,
    title: [32]u8 = undefined,
    title_len: usize = 0,
    duration: f64 = 0,
    /// The categories that the host got, in order.
    categories: [8]device.AudioCategory = undefined,
    ncategories: usize = 0,

    fn open(ctx: ?*anyopaque, stream: *const device.AudioStream, rate: u32, latency_ms: u32) ?device.AudioInfo {
        const f: *FakeOutput = @ptrCast(@alignCast(ctx.?));
        if (!f.has_output) return null;
        f.opens += 1;
        f.stream = stream;
        f.rate = rate;
        f.latency = latency_ms;
        return .{ .rate = rate, .buffer = 480, .latency_ms = 12 };
    }

    fn close(ctx: ?*anyopaque) void {
        const f: *FakeOutput = @ptrCast(@alignCast(ctx.?));
        f.closes += 1;
        f.stream = null;
    }

    fn pause(ctx: ?*anyopaque) void {
        const f: *FakeOutput = @ptrCast(@alignCast(ctx.?));
        f.paused = true;
    }

    fn @"resume"(ctx: ?*anyopaque) bool {
        const f: *FakeOutput = @ptrCast(@alignCast(ctx.?));
        if (!f.may_resume) return false;
        f.paused = false;
        return true;
    }

    fn nowplaying(ctx: ?*anyopaque, np: *const device.NowPlaying) bool {
        const f: *FakeOutput = @ptrCast(@alignCast(ctx.?));
        f.title_len = @min(np.title.len, f.title.len);
        @memcpy(f.title[0..f.title_len], np.title[0..f.title_len]);
        f.duration = np.duration;
        return true;
    }

    fn audibleOf(ctx: ?*anyopaque, c: device.AudioCategory) device.Audible {
        const f: *FakeOutput = @ptrCast(@alignCast(ctx.?));
        // As a phone with the volume of alarms at zero.
        return if (c == .alarm) f.alarm_audible else .yes;
    }

    fn category(ctx: ?*anyopaque, c: device.AudioCategory) void {
        const f: *FakeOutput = @ptrCast(@alignCast(ctx.?));
        f.categories[f.ncategories] = c;
        f.ncategories += 1;
    }

    fn table(f: *FakeOutput) device.Host {
        return .{ .ctx = f, .audio_open = FakeOutput.open, .audio_close = FakeOutput.close, .audio_pause = FakeOutput.pause, .audio_resume = FakeOutput.@"resume", .audio_nowplaying = FakeOutput.nowplaying, .audio_category = FakeOutput.category, .audio_audible = FakeOutput.audibleOf, .audio_late = FakeOutput.lateOf };
    }

    fn lateOf(ctx: ?*anyopaque) u32 {
        const f: *FakeOutput = @ptrCast(@alignCast(ctx.?));
        return f.late;
    }

    /// A decoder of the host that knows one format: the bytes `FAKE`,
    /// 100 frames of a gain of one half.
    fn decode(_: ?*anyopaque, a: std.mem.Allocator, bytes: []const u8, _: u32, max_frames: u64) device.DecodeError![]f32 {
        if (!std.mem.eql(u8, bytes, "FAKE")) return error.BadFormat;
        if (max_frames < 100) return error.TooLong;
        const pcm = try a.alloc(f32, 200);
        @memset(pcm, 0.5);
        return pcm;
    }

    /// An event of the audio session, posted as the host does.
    fn post(f: *FakeOutput, ev: device.AudioEvent) void {
        f.stream.?.event(ev);
    }

    /// One buffer of `frames` frames of the audio thread. Gives the
    /// largest sample.
    fn pull(f: *FakeOutput, frames: usize) f32 {
        const st = f.stream orelse return -1;
        if (f.paused) return -1;
        var buf: [2 * 4800]f32 = undefined;
        const out = buf[0 .. 2 * frames];
        st.render(st.engine, out, 0);
        var m: f32 = 0;
        for (out) |x| m = @max(m, @abs(x));
        return m;
    }
};

test "audio engine: the device default plays on the sound output of the host" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    var f: FakeOutput = .{};
    it.hosts.device = .{ .ctx = &f, .audio_open = FakeOutput.open, .audio_close = FakeOutput.close };
    try expectEval(&it, "ztcl::audio configure -device default -rate 44100 -latency 20; list [ztcl::audio cget -device] [ztcl::audio cget -latency]", "default 12");
    try std.testing.expectEqual(@as(u32, 1), f.opens);
    try std.testing.expectEqual(@as(u32, 44100), f.rate);
    try std.testing.expectEqual(@as(u32, 20), f.latency);
    // The engine renders on the audio thread of the host, and the end of
    // a voice comes to the event loop.
    _ = try it.eval("set s [ztcl::audio load -wave sine -length 50]; ztcl::audio play $s -command {lappend ::ends done}");
    try std.testing.expect(f.pull(4410) > 0.1);
    _ = f.pull(4410);
    try expectEval(&it, "update; set ::ends", "done {status done}");
    // render is for the device offline.
    try expectError(&it, "ztcl::audio render 10", "render needs the device offline", "ZTCL AUDIO DEVICE");
    // A new device closes the output first, and no buffer renders after.
    try expectEval(&it, "ztcl::audio configure -device offline; ztcl::audio cget -device", "offline");
    try std.testing.expectEqual(@as(u32, 1), f.closes);
    try std.testing.expect(f.stream == null);
    // The end of the interpreter closes an open output.
    _ = try it.eval("ztcl::audio configure -device default");
    try std.testing.expectEqual(@as(u32, 2), f.opens);
}

/// A host with named outputs: `audio_name` keeps the name of the next
/// open, and accepts only the names that start with `hw` or `hdmi`.
const NamedOutput = struct {
    out: FakeOutput = .{},
    name: [32]u8 = undefined,
    name_len: usize = 0,
    names: u32 = 0,

    fn setName(ctx: ?*anyopaque, name: ?[]const u8) bool {
        const n: *NamedOutput = @ptrCast(@alignCast(ctx.?));
        n.names += 1;
        const t = name orelse "";
        if (t.len > 0 and !std.mem.startsWith(u8, t, "hw") and !std.mem.startsWith(u8, t, "hdmi")) return false;
        @memcpy(n.name[0..t.len], t);
        n.name_len = t.len;
        return true;
    }
    fn open(ctx: ?*anyopaque, stream: *const device.AudioStream, rate: u32, latency_ms: u32) ?device.AudioInfo {
        const n: *NamedOutput = @ptrCast(@alignCast(ctx.?));
        return FakeOutput.open(&n.out, stream, rate, latency_ms);
    }
    fn close(ctx: ?*anyopaque) void {
        const n: *NamedOutput = @ptrCast(@alignCast(ctx.?));
        FakeOutput.close(&n.out);
    }
};

test "audio engine: -device NAME opens a named output of the host" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    var n: NamedOutput = .{};
    it.hosts.device = .{ .ctx = &n, .audio_open = NamedOutput.open, .audio_close = NamedOutput.close, .audio_name = NamedOutput.setName };
    try expectEval(&it, "ztcl::audio configure -device hdmi:CARD=vc4hdmi0; ztcl::audio cget -device", "hdmi:CARD=vc4hdmi0");
    try std.testing.expectEqualStrings("hdmi:CARD=vc4hdmi0", n.name[0..n.name_len]);
    try std.testing.expectEqual(@as(u32, 1), n.out.opens);
    // The same name again keeps the output open.
    _ = try it.eval("ztcl::audio configure -device hdmi:CARD=vc4hdmi0");
    try std.testing.expectEqual(@as(u32, 1), n.out.opens);
    // The device default opens the default output, with no name.
    try expectEval(&it, "ztcl::audio configure -device default; ztcl::audio cget -device", "default");
    try std.testing.expectEqual(@as(usize, 0), n.name_len);
    try std.testing.expectEqual(@as(u32, 2), n.out.opens);
    try std.testing.expectEqual(@as(u32, 1), n.out.closes);
    // A name that the host has no output for.
    try expectError(&it, "ztcl::audio configure -device loud", "the system has no sound output", "ZTCL AUDIO UNAVAILABLE");
    try expectEval(&it, "ztcl::audio cget -device", "none");
    try expectError(&it, "ztcl::audio configure -device {}", "bad device \"\": must be default, none, or offline", "NONE");
    try expectEval(&it, "ztcl::audio configure -device hw:1; ztcl::audio cget -device", "hw:1");
    _ = try it.eval("ztcl::audio configure -device offline");
    try expectEval(&it, "ztcl::audio cget -device", "offline");
}

test "audio engine: the device default plays on the WASAPI output of Windows" {
    const wasapi = @import("wasapi.zig");
    if (comptime !wasapi.supported) return error.SkipZigTest;
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    var o: wasapi.HostOutput = .{ .gpa = std.testing.allocator };
    var h: device.Host = .{};
    o.fill(&h);
    it.hosts.device = h;
    // A machine with no output, such as a server of CI, skips the test.
    const r = it.eval("ztcl::audio configure -device default -rate 48000 -latency 20") catch return error.SkipZigTest;
    _ = r;
    try std.testing.expect(o.dev != null);
    _ = try it.eval("set s [ztcl::audio load -wave sine -length 100]; ztcl::audio play $s -gain 0 -command {lappend ::ends done}");
    // The device renders on its own thread; the end of the voice comes
    // to the event loop. At most 3 seconds.
    var waited: u32 = 0;
    while (waited < 3000) : (waited += 20) {
        _ = try it.eval("update");
        if (std.mem.eql(u8, try it.str(try it.eval("info exists ::ends")), "1")) break;
        wasapi.Sleep(20);
    }
    try expectEval(&it, "set ::ends", "done {status done}");
    // A route event pauses the output, and the device default plays it again.
    it.hosts.device.?.audio_pause.?(it.hosts.device.?.ctx);
    try std.testing.expect(o.dev.?.paused.load(.acquire));
    try std.testing.expect(it.hosts.device.?.audio_resume.?(it.hosts.device.?.ctx));
    _ = try it.eval("ztcl::audio configure -device offline");
    try std.testing.expect(o.dev == null);
    // An output of no endpoint.
    try expectError(&it, "ztcl::audio configure -device {No output has this name}", "the system has no sound output", "ZTCL AUDIO UNAVAILABLE");
    try expectEval(&it, "ztcl::audio cget -device", "none");
}

test "audio engine: a host with no output, and no sound device without the capability" {
    var it: Interp = undefined;
    try testInterp(&it);
    var f: FakeOutput = .{ .has_output = false };
    it.hosts.device = .{ .ctx = &f, .audio_open = FakeOutput.open, .audio_close = FakeOutput.close };
    try expectError(&it, "ztcl::audio configure -device default", "the system has no sound output", "ZTCL AUDIO UNAVAILABLE");
    try expectEval(&it, "ztcl::audio cget -device", "none");
    it.deinit();
    // With no capability audio, a host with an output gives a script no
    // way to it: the command does not exist.
    var j: Interp = undefined;
    try j.init(std.testing.allocator);
    defer j.deinit();
    var g: FakeOutput = .{};
    j.hosts.device = .{ .ctx = &g, .audio_open = FakeOutput.open, .audio_close = FakeOutput.close };
    try std.testing.expect(j.findCommand("ztcl::audio") == null);
    try std.testing.expectEqual(@as(u32, 0), g.opens);
}

test "audio engine: the lost buffers of the output give {xrun COUNT} to -command (ztcl#1140)" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    var f: FakeOutput = .{};
    it.hosts.device = f.table();
    try expectEval(&it, "ztcl::audio configure -device default -command {lappend ::ev}; update; info exists ::ev", "0");
    // Each event gives the buffers that the output lost since the last one.
    f.late = 3;
    try expectEval(&it, "update; set ::ev", "{xrun 3}");
    try expectEval(&it, "update; set ::ev", "{xrun 3}");
    f.late = 5;
    try expectEval(&it, "update; set ::ev", "{xrun 3} {xrun 2}");
}

test "audio engine: an interruption pauses the output, and -interruption resume starts it again" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    var f: FakeOutput = .{};
    it.hosts.device = f.table();
    try expectEval(&it, "ztcl::audio configure -device default -command {lappend ::ev}; ztcl::audio cget -interruption", "pause");
    // With the policy pause the output stays paused after the end.
    f.post(.{ .interruption_began = .none });
    try expectEval(&it, "update; set ::ev", "{interruption began}");
    try std.testing.expect(f.paused);
    f.post(.{ .interruption_ended = .{ .may_resume = true } });
    try expectEval(&it, "update; lindex $::ev end", "interruption ended resume 1");
    try std.testing.expect(f.paused);
    // configure -device default starts it again.
    _ = try it.eval("ztcl::audio configure -device default");
    try std.testing.expect(!f.paused);
    try std.testing.expectEqual(@as(u32, 1), f.opens);
    // With the policy resume the end starts it, when the system allows it.
    _ = try it.eval("set ::ev {}; ztcl::audio configure -interruption resume");
    f.post(.{ .interruption_began = .none });
    f.post(.{ .interruption_ended = .{ .may_resume = false } });
    try expectEval(&it, "update; set ::ev", "{interruption began} {interruption ended resume 0}");
    // The reason of iOS 17 and later is a key of the dict (#2180), and a
    // lost route pauses the output as a call does.
    _ = try it.eval("set ::ev {}");
    f.post(.{ .interruption_began = .route });
    f.post(.{ .interruption_began = .suspended });
    f.post(.{ .interruption_began = .mic });
    try expectEval(&it, "update; set ::ev", "{interruption began reason route} {interruption began reason suspended} {interruption began reason mic}");
    try expectEval(&it, "dict get [lindex $::ev 0] reason", "route");
    try std.testing.expect(f.paused);
    try std.testing.expect(f.paused);
    f.post(.{ .interruption_began = .none });
    f.post(.{ .interruption_ended = .{ .may_resume = true } });
    _ = try it.eval("update");
    try std.testing.expect(!f.paused);
    // The system can refuse a start of the script.
    f.post(.{ .interruption_began = .none });
    _ = try it.eval("update");
    f.may_resume = false;
    try expectError(&it, "ztcl::audio configure -device default", "the system does not let the sound play now", "ZTCL AUDIO INTERRUPTED");
    f.may_resume = true;
    _ = try it.eval("ztcl::audio configure -device default");
    try std.testing.expect(!f.paused);
}

test "audio engine: headphones out pause the output, and the events of a route and a remote" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    var f: FakeOutput = .{};
    it.hosts.device = f.table();
    _ = try it.eval("ztcl::audio configure -device default -interruption resume -command {lappend ::ev}");
    // Before an event route, the lead is the latency of the open.
    try expectEval(&it, "ztcl::audio cget -lead", "12");
    f.post(.{ .route = .{ .output = .headphones, .reason = .new, .lead_ms = 9 } });
    _ = try it.eval("update");
    try std.testing.expect(!f.paused);
    f.post(.{ .route = .{ .output = .speaker, .reason = .old, .lead_ms = 12 } });
    f.post(.{ .remote = .toggle });
    try expectEval(&it, "update; set ::ev", "{route headphones reason new lead 9} {route speaker reason old lead 12} {remote toggle}");
    // The lead follows the last event route.
    try expectEval(&it, "ztcl::audio cget -lead", "12");
    try std.testing.expect(f.paused);
    // The voices wait while no thread renders.
    try std.testing.expect(f.pull(480) < 0);
    // An event after the device changed runs the script and touches no
    // output.
    _ = try it.eval("set ::ev {}; ztcl::audio configure -device offline");
    try std.testing.expect(f.stream == null);
}

test "audio engine: -category goes to the host before the output starts, and at each change (#2096)" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    var f: FakeOutput = .{};
    it.hosts.device = f.table();
    // The default is playback, and a device that is not live sets nothing.
    try expectEval(&it, "ztcl::audio cget -category", "playback");
    try expectEval(&it, "ztcl::audio configure -category ambient; ztcl::audio cget -category", "ambient");
    try std.testing.expectEqual(@as(usize, 0), f.ncategories);
    try expectEval(&it, "ztcl::audio configure -device default", "");
    try std.testing.expectEqual(@as(usize, 1), f.ncategories);
    try std.testing.expectEqual(device.AudioCategory.ambient, f.categories[0]);
    try expectEval(&it, "ztcl::audio configure -category playback; ztcl::audio configure -category playback", "");
    try std.testing.expectEqual(@as(usize, 2), f.ncategories);
    try std.testing.expectEqual(device.AudioCategory.playback, f.categories[1]);
    try expectError(&it, "ztcl::audio configure -category loud", "bad category \"loud\": must be alarm, ambient, playandrecord, or playback", "NONE");
    try expectEval(&it, "catch {ztcl::audio configure -category ambient -interruption later}; ztcl::audio cget -category", "playback");
    try std.testing.expectEqual(@as(usize, 2), f.ncategories);
}

test "audio engine: -category alarm goes to the host before the output opens (#2668)" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    var f: FakeOutput = .{};
    it.hosts.device = f.table();
    // As Lookout asks for it: in the same configure as the device.
    try expectEval(&it, "ztcl::audio configure -category alarm -device default; ztcl::audio cget -category", "alarm");
    try std.testing.expect(f.ncategories >= 1);
    try std.testing.expectEqual(device.AudioCategory.alarm, f.categories[0]);
}

test "audio engine: cget -audible gives what the host says for the category, and unknown with no host (#2669)" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    // No host: nobody can tell. It needs no engine.
    try expectEval(&it, "ztcl::audio cget -audible", "unknown");
    var f: FakeOutput = .{ .alarm_audible = .no };
    it.hosts.device = f.table();
    // The volume of alarms is at zero, and that of the music is not.
    try expectEval(&it, "ztcl::audio cget -audible", "1");
    try expectEval(&it, "ztcl::audio configure -category alarm -device default; ztcl::audio cget -audible", "0");
    f.alarm_audible = .unknown;
    try expectEval(&it, "ztcl::audio cget -audible", "unknown");
    f.alarm_audible = .yes;
    try expectEval(&it, "ztcl::audio cget -audible", "1");
    try expectEval(&it, "lindex [ztcl::audio configure] 0", "-audible");
    try expectError(&it, "ztcl::audio configure -audible 1", "option \"-audible\" is read-only", "NONE");
}

test "audio engine: -nowplaying gives the lock screen a title and a duration" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    var f: FakeOutput = .{};
    it.hosts.device = f.table();
    try expectEval(&it, "ztcl::audio configure -nowplaying {title Rain artist Me duration 61.5}; ztcl::audio cget -nowplaying", "title Rain artist Me duration 61.5");
    try std.testing.expectEqualStrings("Rain", f.title[0..f.title_len]);
    try std.testing.expectEqual(@as(f64, 61.5), f.duration);
    try expectError(&it, "ztcl::audio configure -nowplaying {title}", "missing value to go with key", "NONE");
    try expectError(&it, "ztcl::audio configure -nowplaying {cover x}", "bad key \"cover\": must be album, artist, duration, or title", "NONE");
    try expectError(&it, "ztcl::audio configure -interruption later", "bad interruption \"later\": must be pause or resume", "NONE");
    // An error changes no option.
    try expectEval(&it, "catch {ztcl::audio configure -interruption resume -nowplaying {cover x}}; list [ztcl::audio cget -interruption] [ztcl::audio cget -nowplaying]", "pause {title Rain artist Me duration 61.5}");
    // A host with no lock screen keeps the option.
    it.hosts.device = .{ .ctx = &f, .audio_open = FakeOutput.open, .audio_close = FakeOutput.close };
    try expectEval(&it, "ztcl::audio configure -nowplaying {}; ztcl::audio cget -nowplaying", "");
}
