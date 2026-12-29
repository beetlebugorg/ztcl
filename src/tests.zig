//! The list of the unit tests: the files whose tests are in the test
//! program. A test block runs only when this file, or a file of the
//! list, names its file.
//!
//! It has no test of its own. The tests of a module are in its file, in
//! `NAME_tests.zig` beside it, or in a script of tests/unit when they
//! need no host. The helpers are in testkit.zig.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

test {
    _ = @import("json/tests.zig");
    _ = @import("infonames.zig");
    _ = @import("cloud/sigv4.zig");
    _ = @import("cloud/xml.zig");
    _ = @import("cloud/xml_fuzz.zig");
    _ = @import("cloud/creds.zig");
    _ = @import("cloud/tarball.zig");
    _ = @import("cloud/table.zig");
    _ = @import("cloud/val.zig");
    _ = @import("cloud/models.zig");
    _ = @import("cloud/models_tests.zig");
    _ = @import("cloud/proto_query.zig");
    _ = @import("cloud/wire.zig");
    _ = @import("cloud/rest.zig");
    _ = @import("cloud/proto_json.zig");
    _ = @import("cloud/proto_restxml.zig");
    _ = @import("cloud/proto_fuzz.zig");
    _ = @import("cloud/aws_boot.zig");
    _ = @import("cloud/fake_aws_tests.zig");
    _ = @import("cloud/waiter.zig");
    if (@import("build_options").mod_wasmrt and @import("fsroot.zig").supported) _ = @import("wasmrt/tests.zig");
    _ = @import("text/tests.zig");
    _ = @import("uk/pi/pl011.zig");
    _ = @import("uk/a64/mmu.zig");
    _ = @import("uk/a64/timer.zig");
    _ = @import("uk/pi/fb.zig");
    _ = @import("uk/pi/net.zig");
    _ = @import("uk/pi/tcp.zig");
    _ = @import("uk/pi/netfd.zig");
    _ = @import("uk/pi/stages.zig");
    _ = @import("uk/pi/store.zig");
    _ = @import("uk/pi/files.zig");
    _ = @import("uk/pi/wifi.zig");
    _ = @import("uk/pi/escan.zig");
    _ = @import("uk/pool.zig");
    _ = @import("uk/heap.zig");
    _ = @import("uk/pi/watchdog.zig");
    _ = @import("uk/pi/pwm.zig");
    _ = @import("uk/bus.zig");
    _ = @import("uk/class.zig");
    _ = @import("qpu/enc.zig");
    _ = @import("qpu/gen.zig");
    _ = @import("qpu/sim.zig");
    _ = @import("uk/pi/v3d.zig");
    _ = @import("uk/pi/v3d7.zig");
    _ = @import("uk/pi5/hdmi.zig");
    _ = @import("uk/pi5/usb.zig");
    _ = @import("uk/pi5/eth.zig");
    _ = @import("uk/pi/bootfile.zig");
    _ = @import("uk/pi/sdcard.zig");
    _ = @import("uk/pi/abboot.zig");
    _ = @import("uk/pi/usb.zig");
    _ = @import("uk/pi/wifiset.zig");
    _ = @import("uk/pi/cursor.zig");
    _ = @import("text/bidi.zig");
    _ = @import("crypto/tests.zig");
    _ = @import("tensor/tests.zig");
    _ = @import("tensor/value.zig");
    _ = @import("tensor/kernels.zig");
    _ = @import("speech/safetensors.zig");
    _ = @import("speech/tokenizer.zig");
    _ = @import("speech/features.zig");
    _ = @import("speech/kernels.zig");
    _ = @import("speech/speech.zig");
    _ = @import("speech/stream.zig");
    _ = @import("speech/capi.zig");
    _ = @import("speech/whisper.zig");
    _ = @import("speech/model_tests.zig");
    _ = @import("speech/cmd_tests.zig");
    if (@import("build_options").mod_typeset and !@import("builtin").cpu.arch.isWasm()) _ = @import("typeset/root.zig");
    if (@import("build_options").mod_sqlite and !@import("builtin").cpu.arch.isWasm()) _ = @import("sqlite/sqlite.zig");
    _ = @import("channels_tests.zig");
    _ = @import("commands_tests.zig");
    _ = @import("encoding_tests.zig");
    _ = @import("errors_tests.zig");
    _ = @import("exec_tests.zig");
    _ = @import("files_tests.zig");
    _ = @import("format_tests.zig");
    _ = @import("interp_tests.zig");
    _ = @import("jail_tests.zig");
    _ = @import("limits_tests.zig");
    _ = @import("links_tests.zig");
    _ = @import("lists_tests.zig");
    _ = @import("modules_tests.zig");
    _ = @import("numbers_tests.zig");
    _ = @import("oo_tests.zig");
    _ = @import("sockets_tests.zig");
    _ = @import("strings_tests.zig");
    _ = @import("vars_tests.zig");
}

comptime {
    _ = @import("thread_tests.zig");
    _ = @import("launch_tests.zig");
    _ = @import("vm_tests.zig");
    _ = @import("vmfresh_tests.zig");
    _ = @import("isolate_tests.zig");
    _ = @import("gc_tests.zig");
    _ = @import("cmdvalue_tests.zig");
    _ = @import("numscan_tests.zig");
    _ = @import("testkit.zig");
    _ = @import("observe_tests.zig");
    if (@import("builtin").os.tag == .windows) _ = @import("localsock_windows.zig");
    _ = @import("tui/cmd_tests.zig");
}
