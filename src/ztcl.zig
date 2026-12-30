//! ztcl: a Tcl interpreter in Zig.
//!
//! The module stands alone: it uses only the standard library. See
//! docs/dev/design.md for the design.
//!
//! ```zig
//! var it: ztcl.Interp = undefined;
//! try it.init(gpa);
//! defer it.deinit();
//! it.compute_limit = 1_000_000;
//! const v = try it.eval("expr {6 * 7}");
//! ```
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

pub const value = @import("value.zig");
pub const features = @import("features.zig");
/// True in the app runtime of `zig build app-runtime`: the binary runs
/// only the payload of `ztcl build`.
pub const app_only = @hasDecl(@import("build_options"), "app_only") and @import("build_options").app_only;
/// The bytes of data of `-Dsize-plant` in an app runtime with no module
/// hello, for the test of the size check of the edge runtimes.
pub const app_plant: usize = if (app_only and !@import("build_options").mod_hello) @import("build_options").size_plant else 0;
/// Keeps the bytes of `app_plant` in the program.
pub inline fn keepPlant() void {
    if (comptime app_plant > 0) std.mem.doNotOptimizeAway(&struct {
        const plant: [app_plant]u8 = @splat(0xa5);
    }.plant);
}
/// The version of ztcl (build.zig.zon), or "unknown" in a build with no
/// such option, such as the WebAssembly and the enclave builds.
/// The `std.Io` of the locks and clocks, and on iOS the `Io` of the files.
pub const procio = @import("procio.zig");
/// Counters, gauges, and histograms for an embedder (ztcl#1299).
pub const metrics = @import("metrics/metrics.zig");
/// The model of the C API (`include/ztcl.h`), for `src/capi.zig` and bindgen.
pub const api = @import("api/ztcl.zig");
/// The rows of `zig build api-dump` for the slots and the commands.
pub const api_dump = @import("api/dump.zig");
/// The board layer of the Raspberry Pi for an image with no operating
/// system (ztcl#2440), for an embedder such as the image of ztk.
pub const pi = @import("uk/pi/pi.zig");
/// The same for the Raspberry Pi 5. An image takes one of the two.
pub const pi5 = @import("uk/pi5/pi5.zig");
/// True when the build has the JIT compiler.
pub const has_jit: bool = @import("build_options").jit;
// SQLite (src/sqlite) has no command yet. Its C functions and its OS
// layer go in each native program that imports ztcl with the module
// sqlite, since build.zig adds the C source of SQLite to this module.
comptime {
    if (@hasDecl(@import("build_options"), "mod_sqlite") and @import("build_options").mod_sqlite and !@import("builtin").cpu.arch.isWasm()) _ = @import("sqlite/sqlite.zig");
}
pub const version: []const u8 = if (@hasDecl(@import("build_options"), "version")) @import("build_options").version else "unknown";
pub const interp = @import("interp/interp.zig");
pub const trace = @import("trace.zig");
/// The host of the Tcl unit tests of `tests/unit/` (test builds only:
/// only `tools/build/tcl_tests.zig` and the unit tests use it).
pub const testhost = @import("testhost.zig");
pub const expr = @import("expr.zig");
pub const noise = @import("noise.zig");
pub const point = @import("point.zig");
/// The writer of WebAssembly modules, for `ztcl compile`.
pub const wasm_out = @import("wasm_out.zig");
pub const wasm_link = @import("wasm_link.zig");
pub const point_wasm = @import("point_wasm.zig");
/// The compilers of a strict subset of Tcl (docs/dev/avr-aot.md).
pub const subset = @import("subset/front.zig");
/// The shader compiler of the QPU of the VideoCore IV (src/qpu), its
/// emulator, and the text of its shaders, for the tests of the GPU path
/// of ztk.
pub const qpu = struct {
    pub const gen = @import("qpu/gen.zig");
    pub const sim = @import("qpu/sim.zig");
};
pub const avr = struct {
    pub const board = @import("avr/board.zig");
    pub const gen = @import("avr/gen.zig");
    pub const sim = @import("avr/sim.zig");
    pub const hex = @import("avr/hex.zig");
    pub const stk500v2 = @import("avr/stk500v2.zig");
    pub const dis = @import("avr/dis.zig");
    pub const rt = @import("avr/rt.zig");
};
/// The 6502 back end of the subset, for the C64 and the C128
/// (docs/dev/6502-plan.md).
pub const m6502 = struct {
    pub const board = @import("m6502/board.zig");
    pub const gen = @import("m6502/gen.zig");
    pub const sim = @import("m6502/sim.zig");
    pub const enc = @import("m6502/enc.zig");
    pub const rt = @import("m6502/rt.zig");
    pub const nes = @import("m6502/nes.zig");
    pub const nes_sim = @import("m6502/nes_sim.zig");
};
pub const point_fuzz = @import("point_fuzz.zig");
pub const compact = @import("compact.zig");
/// The core of an HTTP handler: one request in, one response out, on an
/// interpreter that is new for each request.
pub const edge = struct {
    pub const handler = @import("edge/handler.zig");
    /// The HTTP/1.1 server of `ztcl serve` (Linux and macOS).
    pub const serve = @import("edge/serve.zig");
};
pub const servecmd = @import("cli/servecmd.zig");
pub const heap = @import("heap.zig");
pub const gc = @import("gc.zig");
pub const coro = @import("coro.zig");
pub const tcl9 = @import("tcl9.zig");
pub const pkg = @import("pkg.zig");
pub const more = @import("more.zig");
pub const regex = @import("regex.zig");
/// The Unicode classes of Tcl: `ucd.isWordChar` is the word rule of
/// `string wordend` and `tcl_wordchars`.
pub const ucd = @import("ucd.zig");
pub const fsroot = @import("fsroot.zig");
pub const memfs = @import("memfs.zig");
pub const fileattr = @import("fileattr.zig");
pub const launch = @import("launch.zig");
pub const winreg = @import("winreg.zig");
pub const dde = @import("dde.zig");
pub const mac = @import("mac.zig");
pub const proc = if (@import("builtin").os.tag == .windows) @import("proc_windows.zig") else @import("proc.zig");
pub const pty = if (@import("builtin").os.tag == .windows) @import("pty_windows.zig") else @import("pty.zig");
/// The terminal state of the module `ztcl::vt`, on libghostty-vt.
pub const vt = @import("vt.zig");
/// Grapheme clusters, words, sentences, and display width (UAX #29,
/// UAX #11). `ztk` uses it for the cursor, selection, and wrap.
pub const text = @import("text/seg.zig");
/// The Markdown reader (src/markdown/), for tools/test/markdown-spec.zig and
/// tools/fuzz/markdown-fuzz.zig.
pub const markdown = @import("markdown/markdown.zig");
/// The PDF reader of `ztcl::pdf` (src/pdf/).
pub const pdf = @import("pdf");
/// The PDF writer of `ztcl::pdf` (src/typeset/pdf.zig): pages of
/// vectors, embedded subsets of TrueType fonts, and images. `ztk` writes
/// the PDF export of a canvas with it.
pub const pdf_writer = @import("typeset/pdf.zig");
/// The handles of `ztcl::pdf` (`readDocument`).
pub const pdf_cmd = @import("typeset/cmd.zig");
pub const notify = @import("notify.zig");
pub const watch = @import("watch.zig");
pub const appdata = @import("appdata.zig");
/// The Linux calls that Android allows on x86_64 too (lookout-marine#133).
pub const linux_calls = @import("linux_calls.zig");
pub const filesync = @import("filesync.zig");
pub const probe = @import("probe.zig");
pub const debug = @import("debug.zig");
pub const debugmcp = @import("debugmcp.zig");
pub const dap = @import("dap.zig");
pub const lsp = @import("lsp.zig");
pub const tape = @import("tape.zig");
pub const vfs = @import("vfs.zig");
pub const zipread = @import("zipread.zig");
pub const zipwrite = @import("zipwrite.zig");
pub const tzdata = @import("tzdata.zig");
pub const encdata = @import("encdata.zig");
pub const encuni = @import("encuni.zig");
pub const winzone = @import("winzone.zig");
pub const hostclock = @import("hostclock.zig");
/// The writers of a boot image: the MBR, FAT32, squashfs, and the
/// `dm-verity` tree, and the parts of its first process: the file
/// `/app/boot.conf` and the kernel command line (docs/dev/boot-images.md).
pub const image = struct {
    pub const mbr = @import("image/mbr.zig");
    pub const fat = @import("image/fat.zig");
    pub const squashfs = @import("image/squashfs.zig");
    pub const verity = @import("image/verity.zig");
    pub const bootconf = @import("image/bootconf.zig");
    pub const cmdline = @import("image/cmdline.zig");
};
pub const device = @import("device.zig");
pub const location = @import("location.zig");
pub const motion = @import("motion.zig");
pub const audio = @import("audio.zig");
pub const wasapi = @import("audio/wasapi.zig");
pub const alsa = @import("audio/alsa.zig");
/// The loader of the libraries of the sound devices (`setLoader`).
pub const dynlib = @import("audio/dynlib.zig");
pub const coreaudio = @import("audio/coreaudio.zig");
pub const aaudio = @import("audio/aaudio.zig");
pub const device_fake = @import("device_fake.zig");
pub const services = @import("services.zig");
pub const dnssd_darwin = @import("dnssd_darwin.zig");
pub const dnssd_avahi = @import("dnssd_avahi.zig");
pub const buildnative = @import("cli/buildnative.zig");
pub const release = @import("cli/release.zig");
pub const runtimes = @import("cli/runtimes.zig");
pub const runtimecmd = @import("cli/runtimecmd.zig");
pub const sdkcmd = @import("cli/sdkcmd.zig");
pub const doccmd = @import("cli/doccmd.zig");
pub const vetcmd = @import("cli/vetcmd.zig");
pub const fmtcmd = @import("cli/fmtcmd.zig");
pub const buildaot = @import("cli/buildaot.zig");
pub const envcmd = @import("cli/envcmd.zig");
pub const bugcmd = @import("cli/bugcmd.zig");
pub const project = @import("cli/project.zig");
pub const initcmd = @import("cli/initcmd.zig");
pub const runcmd = @import("cli/runcmd.zig");
pub const extensions = @import("cli/extbuild.zig");
pub const native_ext = @import("native_ext.zig");
pub const testcmd = @import("cli/testcmd.zig");
pub const benchcmd = @import("cli/benchcmd.zig");
pub const topcmd = @import("cli/topcmd.zig");
pub const topui = @import("cli/topui.zig");
pub const usage = @import("cli/usage.zig");
pub const cliwords = @import("cli/cliwords.zig");
pub const libpath = @import("cli/libpath.zig");
pub const scriptallow = @import("cli/scriptallow.zig");
/// The question for the consent of the user before a run, for `ztk run`.
pub const consent = @import("cli/consent.zig");
pub const caphint = @import("cli/caphint.zig");
pub const stripscan = @import("cli/stripscan.zig");
pub const stripbuild = @import("cli/stripbuild.zig");
pub const dbus = @import("dbus.zig");
pub const macho = @import("cli/macho.zig");
pub const isoproto = @import("isoproto.zig");
pub const isothread = @import("isothread.zig");
pub const isovm = @import("isovm.zig");
pub const isolate_mac = @import("isolate_mac.zig");
pub const isobroker = @import("isobroker.zig");
pub const vmimage = @import("vmimage.zig");
pub const vmstore = @import("vmstore.zig");
pub const microvm = @import("microvm.zig");
pub const isolate_linux = @import("isolate_linux.zig");
pub const filecmd = @import("filecmd.zig");
pub const sys = @import("sys.zig");
pub const hostplatform = @import("hostplatform.zig");
pub const thread = @import("thread.zig");
/// The capability `thread` of a WebAssembly build with a memory in each
/// worker. A program with its own module, as the web build of ztk,
/// registers the commands and exports the calls of its host.
pub const webasync = @import("webasync.zig");
/// The limit flags of threads for each program (ztcl#1269).
pub const limitflags = @import("limitflags.zig");
pub const observe = @import("observe.zig");
pub const meter = @import("meter.zig");
pub const observehook = @import("observehook.zig");
pub const localsock = @import("localsock.zig");
pub const chan = @import("chan.zig");
pub const enc = @import("enc.zig");
pub const event = @import("event.zig");
pub const sock = @import("sock.zig");
pub const dns = @import("dns.zig");
pub const dnsjob = @import("dnsjob.zig");
pub const jit = @import("jit.zig");
/// The compiler of procs to WebAssembly: `ztcl compile --wasm`.
pub const wasm_aot = @import("wasm_aot/aot.zig");
/// The bytecode and the verifier of the JIT, for the tools of the JIT.
pub const vm = @import("vm.zig");
/// The listings of the bytecode, and the raw form of `--spec-dump`.
pub const disasm = @import("disasm.zig");
pub const jit_verify = @import("jit/verify.zig");
pub const jit_tier2 = @import("jit/tier2.zig");
/// The driver of tier 1, its region, and its layout, for
/// `tools/bench/compile-bench.zig`.
pub const jit_tier1 = @import("jit/tier1.zig");
pub const jit_mem = @import("jit/mem.zig");
pub const jit_layout = @import("jit/layout.zig");
/// The decoder and the JIT of the wasm engine, for the same tool.
pub const has_wasmrt = @import("build_options").mod_wasmrt and @import("fsroot.zig").supported and !@import("builtin").cpu.arch.isWasm();
pub const wasmrt_module = if (has_wasmrt) @import("wasmrt/module.zig") else struct {};
pub const wasmrt_jit = if (has_wasmrt) @import("wasmrt/jit.zig") else struct {};
pub const wasmrt_jit_rt = if (has_wasmrt) @import("wasmrt/jit_rt.zig") else struct {};
/// Turns on guard pages for the memories of WebAssembly in the process
/// (`wasmrt/guard.zig`): the JIT code has no bounds checks, and a handler
/// of SIGSEGV and SIGBUS makes an access past the end of a memory a
/// trap. They are off by default, so a library installs no signal
/// handler. Gives false when the build
/// or the system has no form of them.
pub fn wasmGuardPages() bool {
    if (comptime !has_wasmrt) return false;
    return @import("wasmrt/guard.zig").enable();
}
/// As `wasmGuardPages`, but the guard pages come with the first memory or
/// the first compiled module of WebAssembly, and not now. Until then the
/// process has no region for JIT code of the engine and no signal handler,
/// so a program that runs no WebAssembly never has them. The `ztcl`
/// program calls this at its start. Gives false when the build or the
/// system has no form of guard pages.
pub fn wasmGuardPagesAtFirstUse() bool {
    if (comptime !has_wasmrt) return false;
    return @import("wasmrt/guard.zig").enableAtFirstUse();
}
/// The command `dom` and the queue of its events, for a WebAssembly
/// module that links ztcl and gives the import `ztcl_host.dom`, such as
/// `ztk.wasm`. Only a module that calls `wasmdom.allow` has the command.
pub const wasmdom = @import("wasmdom.zig");
/// The commands `web::`, the Tcl wrappers of their groups (`libs`,
/// `loadLib`), and the list split of the host (`split`), for a
/// WebAssembly module that links ztcl and loads `ztcl-web.mjs`, such as
/// `ztk.wasm`. The replies of the host go through `webasync.reply`.
pub const wasmweb = @import("wasmweb.zig");
/// The bundle of `ztcl build --wasm`.
pub const wasmbundle = @import("wasmbundle.zig");
/// The interactive shell of the `ztcl` program and its terminal, for the `ztcl` program
/// and for the WebAssembly builds with a shell.
/// The command table of the reference, for `ztcl doc`.
pub const reftable = @import("shell/reftable.zig");
pub const shell = @import("shell/shell.zig");
/// The pictures of the design of the shell (`ztcl --shell-shots DIR`).
pub const shell_design = @import("shell/design.zig");
pub const shell_term = if (@import("builtin").os.tag == .freestanding) @import("shell/term_web.zig") else @import("shell/term.zig");
/// The JSON parser, for the tools of the JSON module.
pub const json = struct {
    pub const index = @import("json_index");
    pub const build = @import("json/build.zig");
};

/// The exports of libztcl for a library built on it (`src/libtcl.zig`).
/// Only a build with `-Dcext=true` has it.
pub const libtcl = if (@hasDecl(@import("build_options"), "cext") and @import("build_options").cext) @import("libtcl.zig") else struct {};

pub const Value = value.Value;
pub const Interp = interp.Interp;
pub const Error = interp.Error;
pub const Output = interp.Output;

test {
    _ = @import("template/cmd.zig");
    _ = @import("notify_windows.zig");
    _ = @import("clockfree.zig");
    _ = @import("clockfree9.zig");
    _ = value;
    _ = limitflags;
    _ = dns;
    _ = @import("dns_tests.zig");
    if (@import("build_options").mod_dns) _ = @import("dnscmd_tests.zig");
    _ = @import("clock_tests.zig");
    _ = @import("child_tests.zig");
    _ = @import("childmem_tests.zig");
    _ = @import("heapmap.zig");
    _ = @import("oom_tests.zig");
    _ = @import("typeset/pdf_tests.zig");
    _ = @import("chanheap_tests.zig");
    _ = @import("chanlimit_tests.zig");
    _ = @import("chanslot.zig");
    _ = @import("chanreentry_tests.zig");
    _ = @import("proctmpl_tests.zig");
    _ = @import("chancompat_tests.zig");
    _ = @import("linux_tests.zig");
    _ = @import("service.zig");
    _ = @import("service_tests.zig");
    _ = @import("screen/tests.zig");
    _ = @import("udp_tests.zig");
    _ = @import("screen/png.zig");
    _ = @import("screen/x11.zig");
    _ = @import("screen/win.zig");
    _ = @import("screen/mac.zig");
    _ = @import("tls_package_tests.zig");
    _ = @import("http_package_tests.zig");
    _ = @import("websocket_package_tests.zig");
    if (@import("fsroot.zig").supported and @import("sys.zig").supported) {
        _ = @import("fetch/tests.zig");
        _ = @import("fetch/liar_tests.zig");
        _ = @import("fetch/cmd.zig");
        _ = @import("fetch/gzip.zig");
    }
    _ = @import("fsroot_ro_tests.zig");
    _ = @import("captree_tests.zig");
    _ = @import("edge/handler.zig");
    _ = @import("edge/handler_tests.zig");
    _ = @import("edge/pool.zig");
    _ = @import("edge/serve.zig");
    _ = @import("edge/serve_tests.zig");
    _ = @import("edge/wait_tests.zig");
    _ = @import("cli/servecmd.zig");
    _ = interp;
    _ = chan;
    _ = expr;
    _ = filecmd;
    _ = noise;
    _ = point;
    _ = wasm_out;
    _ = wasm_link;
    _ = point_wasm;
    _ = point_fuzz;
    _ = compact;
    _ = heap;
    _ = @import("tests.zig");
    _ = @import("testhost.zig");
    _ = @import("caps.zig");
    _ = @import("tclcommand.zig");
    _ = @import("api/dump.zig");
    _ = @import("scalar.zig");
    _ = @import("ns.zig");
    _ = @import("nsended.zig");
    if ((@hasDecl(@import("build_options"), "cext") and @import("build_options").cext)) {
        _ = @import("cext/cext.zig");
        _ = @import("cext/api.zig");
        _ = @import("cext/table.zig");
        _ = @import("cext/pkgs.zig");
    }
    _ = @import("pty_tests.zig");
    _ = @import("proc_windows_tests.zig");
    _ = @import("isolate_windows_tests.zig");
    _ = @import("pty_windows_tests.zig");
    _ = @import("watch_tests.zig");
    _ = @import("appdata_tests.zig");
    _ = @import("linux_calls.zig");
    _ = @import("filesync_tests.zig");
    _ = @import("diskcase_tests.zig");
    _ = @import("memfs_tests.zig");
    _ = @import("probe_tests.zig");
    _ = @import("debug_tests.zig");
    _ = @import("event_tests.zig");
    _ = @import("heap_tests.zig");
    _ = @import("regex_tests.zig");
    _ = @import("lsp.zig");
    _ = @import("lsp_complete_tests.zig");
    _ = @import("lsp_vet.zig");
    _ = @import("meter_tests.zig");
    _ = @import("sysinfo_tests.zig");
    _ = @import("meter.zig");
    _ = @import("procmem.zig");
    _ = @import("pagepool.zig");
    _ = @import("zipread.zig");
    _ = @import("zlib.zig");
    _ = @import("vfs_tests.zig");
    _ = @import("tcl9_tests.zig");
    _ = @import("trace_tests.zig");
    _ = @import("fileattr.zig");
    _ = @import("tcl9.zig");
    _ = @import("ucd.zig");
    _ = @import("unorm.zig");
    _ = @import("markdown/markdown.zig");
    if (@import("build_options").mod_markdown) _ = @import("markdown/cmd_tests.zig");
    if (@import("build_options").mod_html) _ = @import("html/cmd_tests.zig");
    if (@import("build_options").mod_search) _ = @import("search/cmd_tests.zig");
    _ = @import("highlight/tcl.zig");
    _ = @import("highlight/tests.zig");
    if (@import("build_options").mod_highlight) _ = @import("highlight/cmd_tests.zig");
    _ = @import("csv/index.zig");
    _ = @import("keys/decoder.zig");
    if (@import("build_options").mod_keys) _ = @import("keys/cmd_tests.zig");
    _ = @import("uri/uri.zig");
    if (@import("build_options").mod_uri) _ = @import("uri/cmd_tests.zig");
    _ = @import("math9.zig");
    _ = @import("libm/libm.zig");
    _ = @import("metrics/tests.zig");
    _ = @import("wasmweb.zig");
    _ = @import("serial.zig");
    _ = @import("serial_tests.zig");
    if (@import("builtin").os.tag == .linux) _ = @import("kvm.zig");
    if (@import("builtin").os.tag == .linux) _ = @import("vm/share_linux.zig");
    if (@import("builtin").os.tag == .linux or @import("builtin").os.tag == .windows) _ = @import("vmpty.zig");
    _ = @import("vm/virtio/mmio.zig");
    _ = @import("vm/virtio/vsock.zig");
    _ = @import("vm/boot.zig");
    _ = @import("vm/program.zig");
    if (@import("builtin").os.tag == .windows) _ = @import("whp.zig");
    if (@import("builtin").os.tag == .windows) _ = @import("sys_windows.zig");
    if (comptime @import("dns.zig").libc_resolver) _ = @import("sys_darwin_dns.zig");
    _ = @import("vm/virtio/ninep.zig");
    _ = @import("vm/virtio/fuse.zig");
    if (@import("builtin").os.tag == .windows) _ = @import("vm/dax_windows.zig");
    _ = @import("vm/nat/nat.zig");
    _ = @import("vm/virtio/net.zig");
    _ = @import("vm/nat/engine.zig");
    if (@import("builtin").os.tag == .windows) _ = @import("vm/nat/os_windows.zig");
    _ = @import("vm/virtio/balloon.zig");
    _ = @import("vm/virtio/gpu.zig");
    _ = @import("vm/virtio/input.zig");
    _ = @import("vm/kvm_snapshot.zig");
    _ = @import("isovm.zig");
    _ = @import("vm/nat/tcp.zig");
    _ = @import("vm/nat/policy.zig");
    _ = zipwrite;
    _ = tzdata;
    _ = encdata;
    _ = encuni;
    _ = winzone;
    _ = image.mbr;
    _ = image.fat;
    _ = image.squashfs;
    _ = image.bootconf;
    _ = image.cmdline;
    _ = device;
    _ = location;
    _ = motion;
    _ = audio;
    _ = @import("audio/cmd.zig");
    _ = @import("audio/tempo.zig");
    _ = @import("audio/engine.zig");
    _ = @import("audio/sound.zig");
    _ = @import("audio/wasapi.zig");
    _ = @import("audio/coreaudio.zig");
    _ = @import("services.zig");
    _ = @import("dnssd_darwin.zig");
    _ = @import("dnssd_avahi.zig");
    _ = @import("audio/coreaudio_in.zig");
    _ = @import("audio/coreaudio_session.zig");
    _ = @import("audio/aaudio.zig");
    _ = @import("audio/alsa.zig");
    _ = @import("audio/alsa_in.zig");
    _ = @import("audio/dynlib.zig");
    _ = @import("audio/wasapi_in.zig");
    _ = @import("audio/mic.zig");
    _ = device_fake;
    _ = buildnative;
    _ = native_ext;
    _ = release;
    _ = runtimecmd;
    _ = sdkcmd;
    _ = doccmd;
    _ = vetcmd;
    _ = @import("vet_tests.zig");
    _ = fmtcmd;
    _ = @import("fmt_tests.zig");
    _ = project;
    _ = initcmd;
    _ = runcmd;
    _ = usage;
    _ = cliwords;
    _ = libpath;
    _ = benchcmd;
    _ = bugcmd;
    _ = @import("tensor/ptx_attn.zig");
    _ = extensions;
    _ = testcmd;
    _ = topcmd;
    _ = topui;
    _ = @import("listsort.zig");
    _ = shell_design;
    _ = caphint;
    _ = shell;
    _ = scriptallow;
    _ = @import("builtinens.zig");
    _ = consent;
    _ = @import("tui/screen.zig");
    _ = @import("tui/app.zig");
    _ = @import("tui/widgets.zig");
    _ = buildaot;
    _ = stripscan;
    _ = features;
    _ = dbus;
    _ = macho;
    _ = isoproto;
    _ = isobroker;
    _ = vmimage;
    _ = vmstore;
    if (@import("builtin").os.tag == .macos) _ = isolate_mac;
    if (@import("builtin").os.tag == .linux) _ = @import("isolate_linux_tests.zig");
    _ = wasmbundle;
    _ = @import("wasmfiles.zig");
    _ = @import("procio.zig");
    _ = @import("jit/tests.zig");
    _ = @import("jit/tests_links.zig");
    _ = @import("jit/tests_lists.zig");
    _ = @import("jit/tests_loops.zig");
    _ = @import("jit/x64_dis.zig");
    _ = @import("jit/a64_dis.zig");
    _ = @import("avr/dis.zig");
    _ = @import("avr/sim.zig");
    _ = @import("avr/board.zig");
    _ = @import("avr/hex.zig");
    _ = @import("avr/gen_tests.zig");
    _ = @import("avr/font.zig");
    _ = @import("m6502/gen_tests.zig");
    _ = @import("m6502/enc.zig");
    _ = @import("m6502/sim.zig");
    _ = @import("m6502/board.zig");
    _ = @import("m6502/nes.zig");
    _ = @import("m6502/nes_sim.zig");
    _ = @import("subset/front.zig");
    _ = @import("subset/bound.zig");
    _ = @import("avr/st7920.zig");
    _ = @import("avr/stk500v2.zig");
}
