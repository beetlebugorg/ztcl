//! Tests of the commands of `ztcl::speech` that need no model files: the
//! families, the capability `file` of `load`, and the errors of a bad
//! model folder.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const tcl = @import("../ztcl.zig");

const on = @import("build_options").mod_speech and @import("build_options").mod_tensor;

fn run(it: *tcl.Interp, script: []const u8) ![]const u8 {
    if (it.eval(script)) |v| return it.str(v) else |e| {
        if (e != error.TclError) return e;
        return std.fmt.allocPrint(it.alloc(), "!{s}", .{try it.str(it.result)});
    }
}

test "speech: families, and load needs the capability file" {
    if (!on) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("package require ztcl::speech");
    try std.testing.expectEqualStrings("cohere_asr_v2 whisper", try run(&it, "ztcl::speech families"));
    try std.testing.expectEqualStrings("!ztcl::speech load: a file needs the capability \"file\"", try run(&it, "ztcl::speech load /x"));
    try std.testing.expectEqualStrings("!wrong # args: should be \"ztcl::speech load path ?-weights file|int8?\"", try run(&it, "ztcl::speech load"));
}

/// A whisper model of zeros, the smallest that `load` takes, in the
/// folder `m` of the root of the interp. The script gives the folder.
const tiny_model =
    \\set d m
    \\file mkdir $d
    \\set f [open $d/config.json w]
    \\puts $f {{"model_type":"whisper","d_model":16,"encoder_layers":1,"decoder_layers":1,
    \\ "encoder_attention_heads":1,"decoder_attention_heads":1,"encoder_ffn_dim":16,
    \\ "decoder_ffn_dim":16,"num_mel_bins":8,"vocab_size":16,"max_source_positions":1500,
    \\ "max_target_positions":8,"eos_token_id":0}}
    \\close $f
    \\set f [open $d/tokenizer.json w]
    \\puts $f {{"model":{"vocab":{"<|startoftranscript|>":0,"<|en|>":1,"<|translate|>":2,"<|transcribe|>":3}}}}
    \\close $f
    \\set t {}
    \\proc add {name args} {lappend ::t $name $args}
    \\proc attn {p} {
    \\    foreach x {q k v out} {add $p.${x}_proj.weight 16 16}
    \\    foreach x {q v out} {add $p.${x}_proj.bias 16}
    \\}
    \\proc ln {p} {add $p.weight 16; add $p.bias 16}
    \\add model.encoder.conv1.weight 16 8 3
    \\add model.encoder.conv1.bias 16
    \\add model.encoder.conv2.weight 16 16 3
    \\add model.encoder.conv2.bias 16
    \\add model.encoder.embed_positions.weight 1500 16
    \\set p model.encoder.layers.0
    \\ln $p.self_attn_layer_norm; attn $p.self_attn; ln $p.final_layer_norm
    \\add $p.fc1.weight 16 16; add $p.fc1.bias 16; add $p.fc2.weight 16 16; add $p.fc2.bias 16
    \\ln model.encoder.layer_norm
    \\add model.decoder.embed_tokens.weight 16 16
    \\add model.decoder.embed_positions.weight 8 16
    \\set p model.decoder.layers.0
    \\ln $p.self_attn_layer_norm; attn $p.self_attn; ln $p.encoder_attn_layer_norm
    \\attn $p.encoder_attn; ln $p.final_layer_norm
    \\add $p.fc1.weight 16 16; add $p.fc1.bias 16; add $p.fc2.weight 16 16; add $p.fc2.bias 16
    \\ln model.decoder.layer_norm
    \\set at 0
    \\set h {}
    \\foreach {name shape} $t {
    \\    set n 4
    \\    foreach s $shape {set n [expr {$n * $s}]}
    \\    lappend h "\"$name\":{\"dtype\":\"F32\",\"shape\":\[[join $shape ,]\],\"data_offsets\":\[$at,[incr at $n]\]}"
    \\}
    \\set h "{[join $h ,]}"
    \\set f [open $d/model.safetensors wb]
    \\puts -nonewline $f [binary format w [string length $h]]$h[binary format x$at]
    \\close $f
    \\set d
;

/// Makes the folder DIR the root of `it`, with the files and channels.
fn modelRoot(it: *tcl.Interp, dir: anytype) !void {
    if (comptime @import("builtin").os.tag == .windows) return error.SkipZigTest;
    const linux = tcl.sys.os;
    const rc = if (@import("builtin").os.tag == .macos)
        linux.openat(dir.handle, ".", .{ .DIRECTORY = true, .CLOEXEC = true }, 0)
    else
        linux.openat(dir.handle, ".", .{ .DIRECTORY = true, .PATH = true, .CLOEXEC = true }, 0);
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(rc));
    it.fs.fd = @intCast(rc);
    try it.allow(@backingInt(tcl.interp.Capability.file) | @backingInt(tcl.interp.Capability.channels));
}

test "speech: deinit frees a model and a stream with no close" {
    if (!on) return error.SkipZigTest;
    // The root of the interp is a temp folder of its own, so two runs
    // never share the folder of the model.
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try modelRoot(&it, tmp.dir);
    _ = try it.eval("package require ztcl::speech");
    try std.testing.expectEqualStrings("", try run(&it, tiny_model ++ "\nreturn"));
    try std.testing.expectEqualStrings("whisper", try run(&it, "set m [ztcl::speech load $d]; dict get [$m info] family"));
    try std.testing.expectEqualStrings("stream1", try run(&it, "$m stream"));
}

test "speech: a script of a stream can close the stream (ztcl#2597)" {
    if (!on) return error.SkipZigTest;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try modelRoot(&it, tmp.dir);
    // The end of the text is a token of its own, so the model of zeros
    // gives a text for each utterance.
    _ = try it.eval("package require ztcl::speech");
    _ = try run(&it, tiny_model);
    _ = try run(&it,
        \\set f [open $d/config.json]; set x [read $f]; close $f
        \\set f [open $d/config.json w]; puts $f [string map {"eos_token_id\":0" "eos_token_id\":6"} $x]; close $f
        \\set f [open $d/tokenizer.json w]; fconfigure $f -encoding utf-8
        \\puts $f "{\"model\":{\"vocab\":{\"\u0120ab\":0,\"<|startoftranscript|>\":1,\"<|en|>\":2,\"<|translate|>\":3,\"<|transcribe|>\":4,\"<|notimestamps|>\":5,\"<|endoftext|>\":6}}}"
        \\close $f
    );
    // `flush` runs the scripts, and the first one deletes the command.
    try std.testing.expectEqualStrings("1 {}", try run(&it,
        \\set m [ztcl::speech load $d]
        \\set n 0
        \\proc cb d {incr ::n; rename $::s {}}
        \\set s [$m stream -end cb -final cb -partial cb -silence 200 -step 200]
        \\set r {}
        \\for {set i 0} {$i < 32000} {incr i} {lappend r [expr {0.5*sin($i*0.1)}]}
        \\$s feed $r
        \\$s feed [lrepeat 32000 0.0]
        \\$s flush
        \\list $n [info commands $s]
    ));
    // The event loop runs the scripts through the poller.
    it.hosts.event = .{ .now = realNow, .sleep = realSleep };
    try it.allow(@backingInt(tcl.interp.Capability.event));
    try std.testing.expectEqualStrings("1 {}", try run(&it,
        \\set n 0
        \\set s [$m stream -end cb -final cb -partial cb -silence 200 -step 200]
        \\$s feed $r
        \\$s feed [lrepeat 32000 0.0]
        \\after 60000 {set n late}
        \\vwait n
        \\list $n [info commands $s]
    ));
}

fn realNow(_: ?*anyopaque) i64 {
    return @divTrunc(@as(i64, @intCast(std.Io.Timestamp.now(std.testing.io, .awake).nanoseconds)), 1000);
}

fn realSleep(_: ?*anyopaque, us: i64) void {
    std.testing.io.sleep(.fromMicroseconds(us), .awake) catch {};
}

/// Runs SCRIPT, whose last word makes a command, with the failure of
/// allocation 0, 1, ... until it gives a result. `testing.allocator`
/// finds each leak and each double free.
fn sweep(script: []const u8, setup: []const u8) !void {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var fa = std.testing.FailingAllocator.init(std.testing.allocator, .{});
    var it: tcl.Interp = undefined;
    try it.init(fa.allocator());
    defer it.deinit();
    try modelRoot(&it, tmp.dir);
    _ = try it.eval("package require ztcl::speech");
    _ = try run(&it, tiny_model);
    // The name of the command goes in a namespace with a long name, so
    // its full name is an allocation of the backing allocator.
    _ = try it.eval("set ns [string repeat n 100000]; namespace eval $ns {}");
    _ = try it.eval(setup);
    var n: usize = 0;
    while (n < 5000) : (n += 1) {
        fa.fail_index = fa.alloc_index + n;
        const r = it.eval(script);
        fa.fail_index = std.math.maxInt(usize);
        if (r) |_| break else |_| {}
        // No poller of a stream that did not open stays.
        try std.testing.expect(!tcl.device.active(&it));
    }
    try std.testing.expect(n > 5 and n < 5000);
}

test "speech: a failed allocation of stream frees the stream one time (ztcl#2597)" {
    if (!on) return error.SkipZigTest;
    try sweep("namespace eval $ns {$::m stream -language en -partial a -final b -end c}", "set m [ztcl::speech load $d]");
}

test "speech: a failed allocation of load frees the model (ztcl#2597)" {
    if (!on) return error.SkipZigTest;
    try sweep("namespace eval $ns {ztcl::speech::_load $::d}", "");
}
