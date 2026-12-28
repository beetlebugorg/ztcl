//! The groups of the state of an interpreter: the channels of the embedder, the parse caches, the collector, the services of the host, the traces, the caches, and the error state.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const I = @import("interp.zig");
const Interp = I.Interp;
const std = @import("std");
const proc_mod = if (@import("builtin").os.tag == .windows) @import("../proc_windows.zig") else @import("../proc.zig");
const Allocator = std.mem.Allocator;
const value = @import("../value.zig");
const expr = @import("../expr.zig");
const vm = @import("../vm.zig");
const trace = @import("../trace.zig");
const gc = @import("../gc.zig");
const Value = I.Value;
const Error = I.Error;
const parse = @import("../parse.zig");
const Part = I.Part;
const Cmd = I.Cmd;
const Script = I.Script;
const Frame = I.Frame;
const Proc = I.Proc;
const Command = I.Command;

/// The channels of an embedder outside `chan.zig`. `puts` to a channel
/// name calls `puts`, which gives false for a name that is not one of
/// its channels. The event loop calls `ready` for each channel of
/// `fileevent`, and `serve` for each one that is ready: `serve` runs the
/// handlers with `event.runHandler` and gives true when one ran.
pub const SoftChans = struct {
    puts: *const fn (it: *Interp, name: []const u8, text: []const u8, newline: bool) Error!bool,
    ready: *const fn (it: *Interp, name: []const u8) bool,
    serve: *const fn (cur: *Interp, it: *Interp, name: []const u8) Error!bool,
};

// The release, the capabilities, and the return codes (`caps.zig`).
pub const caps_mod = @import("../caps.zig");
pub const TclVersion = caps_mod.TclVersion;
pub const Capability = caps_mod.Capability;

// Each group of host commands has its own gate. A target gets channels
// and sockets from `sys.zig`, the file commands from the jail of
// `fsroot.zig`, and `exec` from `proc.zig`.
// A system with no files of its own (wasm32-freestanding) gets the
// channels and the file commands for the root in memory of `memfs.zig`.
pub const on_free = @import("builtin").os.tag == .freestanding;
pub const chan_supported = @import("../sys.zig").channels;
/// True with the module sqlite (`-Dmod-sqlite=true`), on a target with
/// a file system: the command `sqlite3` (src/sqlite/cmd.zig).
pub const crypto_on = @hasDecl(@import("build_options"), "mod_crypto") and @import("build_options").mod_crypto and !@import("builtin").cpu.arch.isWasm();
pub const sqlite_on = @hasDecl(@import("build_options"), "mod_sqlite") and @import("build_options").mod_sqlite and !@import("builtin").cpu.arch.isWasm();
pub const fs_supported = @import("../fsroot.zig").files;
pub const exec_supported = proc_mod.supported;
// The loader of C packages is only in a build with `-Dcext`.
pub const cext_mod = if ((@hasDecl(@import("build_options"), "cext") and @import("build_options").cext)) @import("../cext/cext.zig") else struct {
    pub const supported = false;
    pub fn register(_: *Interp) Allocator.Error!void {}
    pub fn drop(_: *Interp) void {}
    pub const drop_hook: ?*const fn (*Interp) void = null;
};
pub const FsState = @import("../fsroot.zig").State;
pub const ProcHost = if (exec_supported) proc_mod.Host else struct {};
pub const ProcState = if (exec_supported) proc_mod.State else struct {};
pub const ChanState = if (chan_supported) @import("../chan.zig").State else struct {};

pub const ReturnCode = caps_mod.ReturnCode;

pub const list_cache_bits = 8;
pub const list_cache_size = 1 << list_cache_bits;
/// The empty string parses with no allocation.
pub const list_cache_min = 1;

/// A parse cache of strings by their text: the lists of
/// `Interp.cachedList`, and the templates of `subst`. The hit or the
/// miss of a string depends only on the bytes of the strings that the
/// script read before, never on an address. So the allocations, and the
/// memory count, are the same in each run of a script, with the JIT on
/// and off. A collection empties each cache (`gc.dropAddressCaches`),
/// so the entries hold no block.
pub fn ParseCache(comptime T: type) type {
    return struct {
        const C = @This();
        /// The entries by the hash of the text.
        entries: [list_cache_size]Entry = @splat(.{}),
        /// A shortcut by address to an entry: no hash and no compare of
        /// the text. It changes only the speed of a lookup.
        places: [list_cache_size]Place = @splat(.{}),
        /// The count of stores to `entries`, for `Place.gen`.
        gen: u32 = 0,

        const Entry = struct {
            hash: u64 = 0,
            /// The copy of the text, and its parse. A null parse with a
            /// hash marks a text that came one time, or a text with no
            /// parse when `none` is set. The text is null with no parse:
            /// a default of all zero bytes keeps the two caches of the
            /// interpreter out of the data of a wasm module (ztcl#1306).
            text: ?[]const u8 = null,
            val: ?T = null,
            none: bool = false,
            gen: u32 = 0,
        };

        /// A string in a block of the heap that has the text of entry
        /// `slot`, checked after the collection `gc`. Between two
        /// collections no block is freed, and the bytes of a value do
        /// not change, so the same address and length name the same
        /// text, as for `caches.script`.
        const Place = struct {
            ptr: ?[*]const u8 = null,
            len: usize = 0,
            gc: u64 = 0,
            slot: u16 = 0,
            gen: u32 = 0,
        };

        /// The cached parse of `s` with the options `salt`. A text that
        /// comes a second time gets a copy and a parse by `make`. This
        /// gives null at the first read, and for a text that `make`
        /// gives null for. Then the caller parses `s` itself.
        pub fn find(
            c: *C,
            it: *Interp,
            s: []const u8,
            salt: u64,
            comptime make: fn (*Interp, []const u8, u64) Error!?T,
        ) Error!?T {
            const where = ((@as(u64, @intFromPtr(s.ptr)) >> 3 ^ s.len) +% salt) *% 0x9e3779b97f4a7c15;
            const p = &c.places[@intCast(where >> (64 - list_cache_bits))];
            if (p.ptr == s.ptr and p.len == s.len and p.gc == it.heap.collections) {
                const e = &c.entries[p.slot];
                if (e.gen == p.gen) if (e.val) |v| return v;
            }
            const h = std.hash.Wyhash.hash(salt, s);
            const slot: u16 = @intCast(h >> (64 - list_cache_bits));
            const e = &c.entries[slot];
            if (e.hash != h or ((e.val != null or e.none) and !std.mem.eql(u8, e.text.?, s))) {
                e.* = .{ .hash = h };
                return null;
            }
            if (e.none) return null;
            if (e.val == null) {
                const text = try it.alloc().dupe(u8, s);
                const v = try make(it, text, salt) orelse {
                    e.* = .{ .hash = h, .text = text, .none = true };
                    return null;
                };
                c.gen +%= 1;
                e.* = .{ .hash = h, .text = text, .val = v, .gen = c.gen };
            }
            if (it.heap.find(@intFromPtr(s.ptr)) != null) {
                p.* = .{ .ptr = s.ptr, .len = s.len, .gc = it.heap.collections, .slot = slot, .gen = e.gen };
            }
            return e.val.?;
        }
    };
}

pub const ListCache = ParseCache([]const Value);

/// The parts of the text of `subst`: literal bytes after the
/// backslashes, variables, and command scripts.
pub const SubstCache = ParseCache([]const Part);

/// The count of entries of the text cache.
pub const text_cache_size = 32;
/// The most bytes of text in the text cache.
pub const text_cache_bytes = 256 << 10;
/// A longer text does not go in the text cache.
pub const text_cache_max = 64 << 10;

pub const TextCacheEntry = struct {
    hash: u64 = 0,
    /// A copy of the text in the heap. The script points into it.
    text: []const u8 = &.{},
    script: ?*Script = null,
    /// The bit of the clock: set at each hit, cleared when the hand
    /// goes past.
    used: bool = false,
};

/// The bytes above the frame address that the stack scan also reads. A
/// target can keep locals of a frame above its frame record.
pub const host_margin: usize = 128;

/// The state of the collector in an interpreter: the switch, the roots
/// of the embedder, and the safe points of precise builds.
pub const Gc = struct {
    /// False turns the collector off. The memory limit is then exact.
    on: bool = true,
    /// Ranges of embedder memory that can hold values. Each range is a
    /// root of the collector.
    roots: std.ArrayList([]const u8) = .empty,
    /// True while `collect` runs, so a collection can run outside a script.
    manual: bool = false,
    /// Above zero, `native_base` is valid and a collection can scan the
    /// native stack. Only `evalTop` and `enterHost` set it. A host call
    /// of `evalCmd`, `call`, or `callWords` at nest 0 leaves it at zero,
    /// so the frames of the host stay safe and no collection runs.
    scope: u32 = 0,
    /// Precise builds: the `nest` of the innermost clean `vm.run`. The
    /// chain is clean only when this equals `nest`, so a frame of any
    /// other kind between two runs ends it. Zero means no clean run.
    clean_nest: u32 = 0,
    /// Precise builds: the next `vm.run` continues a clean chain.
    token: bool = false,
    /// Precise builds: the address of the words of a body command that
    /// `vm.exec` called directly. Zero means no such call.
    direct: usize = 0,
    /// Precise builds: the next `evalCmd` comes from `vm.exec`.
    from_exec: bool = false,
    /// Precise builds: the current safe point is in `vm.exec`.
    vm_point: bool = false,
    /// Precise builds: addresses that only a clean native frame holds.
    pins: std.ArrayList(usize) = .empty,
};

/// The services that the embedder gives an interpreter: the hosts of
/// the clock, the events, the processes, and the devices, the grants
/// of the capabilities, and the network policy (ztcl#1638).
/// Entropy from the embedder: `fill` writes each byte of `buf` and gives
/// true, or gives false when it has no entropy. The threads of a group
/// share the host, so `fill` must be safe to call from each thread.
pub const RandomHost = struct {
    ctx: ?*anyopaque = null,
    fill: *const fn (ctx: ?*anyopaque, buf: []u8) bool,
};

pub const Hosts = struct {
    /// The time and zone callbacks of the `clock` capability.
    clock: ?@import("../clock.zig").Host = null,
    /// The clock and the sleep of the event loop, from the embedder.
    event: ?@import("../event.zig").Host = null,
    /// The opener of `ztcl::open`, from the embedder. Null: the system.
    launch: ?@import("../launch.zig").Host = null,
    /// The source of the bytes of `ztcl::crypto random`, from the
    /// embedder. Null: the command fails. No PRNG takes its place
    /// (ztcl#2536).
    random: ?RandomHost = null,
    /// The registry keys that `ztcl::win::registry` reaches, with the keys
    /// below them. Empty: no key.
    registry_allow: []const []const u8 = &.{},
    /// The services of `ztcl::win::credential`. Empty: none.
    credential_allow: []const []const u8 = &.{},
    /// The keychain services of `ztcl::mac::keychain`. Empty: none.
    keychain_allow: []const []const u8 = &.{},
    /// The services of the client side of `dde` ("*" for each). Empty:
    /// none.
    dde_allow: []const []const u8 = &.{},
    /// The defaults domains of `ztcl::mac::defaults`. Empty: none.
    defaults_allow: []const []const u8 = &.{},
    /// The DNS-SD service types of `ztcl::device services`, such as
    /// `_http._tcp` (#2183). Empty: none.
    services_allow: []const []const u8 = &.{},
    /// The notifier of `ztcl::notify`, from the embedder. Null: the system.
    notify: ?@import("../notify.zig").Host = null,
    /// The device services of the embedder for `ztcl::device`, and the
    /// state of its watches.
    device: ?@import("../device.zig").Host = null,
    /// The limits of the guests of `ztcl::vm`.
    vm: @import("../microvm.zig").Host = .{},
    /// The network policy of `socket`. The embedder sets it.
    net: @import("../sock.zig").Policy = .loopback,
    /// Asked when the network policy refuses a connection of the root
    /// interpreter to `host` and `port`, or the DNS lookup of `host`,
    /// with `net_ask_ctx`: the embedder can show a dialog
    /// (beetlebugorg/ztk#1937). When it returns true, it has changed
    /// `net`, and the check runs once again with the new policy. A child
    /// interpreter never asks: its parent gives its policy.
    net_ask: ?*const fn (ctx: ?*anyopaque, it: *Interp, host: []const u8, port: u16) bool = null,
    net_ask_ctx: ?*anyopaque = null,
    /// The name servers of the DNS client of `socket` (`dns.zig`), with
    /// their ports. Null: the servers of the system. The embedder sets
    /// it on the root interpreter; a script cannot change it.
    dns_servers: ?[]const @import("../sys.zig").Addr = null,
    /// The address of the mDNS queries of the names below `local`.
    /// Null: the group of RFC 6762. The tests give a server on loopback.
    mdns_target: ?@import("../sys.zig").Addr = null,
    /// The longest time of one DNS lookup, in milliseconds.
    dns_timeout_ms: u32 = 5000,
    /// The answers of the DNS client, on the root interpreter
    /// (`dns.Cache`). Its records come from the backing allocator.
    dns_cache: @import("../dns.zig").Cache = .{},
    /// The program list, the time limit, and the environment of `exec`.
    exec: ProcHost = .{},
    /// The environment of the host as `NAME=VALUE`, from the embedder:
    /// the capability `env` puts it in the array `env`, and `exec` gives
    /// it to each program when `exec_host.env` has no environment of its
    /// own (ztcl#1179). Empty: the embedder gives no environment.
    env: []const [:0]const u8 = &.{},
    /// The address of the session bus of `ztcl::linux::dbus`, from the
    /// embedder. Null: `DBUS_SESSION_BUS_ADDRESS` of `host_env`, else
    /// `$XDG_RUNTIME_DIR/bus`.
    dbus_session: ?[]const u8 = null,
};

/// The state of the traces of an interpreter: the count of the variables
/// with traces, the execution hooks, the probes, and the tape of a
/// record or a replay (ztcl#1638). The JIT reads `vars` by offset.
pub const Traces = struct {
    /// The count of variables with traces. Above zero, the inline
    /// forms of the bytecode and the direct forms are off.
    vars: u32 = 0,
    /// The execution hooks (`trace.ExecHook`), oldest first. While one
    /// exists, the command sites keep no cache, and each call goes
    /// through `hooked`.
    hooks: std.ArrayList(*trace.ExecHook) = .empty,
    /// The count of strict hooks. Above zero, the inline forms are off.
    strict: u32 = 0,
    /// Above zero, the hooks do not run: the bridge of the C packages
    /// runs a script for a call of the C API, and Tcl traces no command
    /// of such a call.
    quiet: u32 = 0,
    /// The count of the command substitutions that run while a hook
    /// exists (`trace.evalSubst`).
    subst: u32 = 0,
    /// The command that `resolve` gives while a hook exists.
    hooked: Command = .{ .name = "", .impl = .{ .native = trace.hookedCall } },
    /// The error trace of the last trace script that failed, for the
    /// error trace of the command that ran the trace.
    info: ?[]const u8 = null,
    /// The local name of an element link while its trace runs. A trace
    /// callback gets this name with an empty index, as in Tcl.
    shown: ?[]const u8 = null,
    /// The frame and the namespace of the caller while a C call with
    /// `TCL_GLOBAL_ONLY` uses the global level. The scripts of a trace
    /// run there.
    home: ?struct { frame: *Frame, space: []const u8 } = null,
    /// A write trace unset the variable: the `set` that wrote gives the
    /// empty string (`trace.after`).
    write_wiped: bool = false,
    /// The count of command and execution traces made so far.
    made: u32 = 0,
    /// The words of a call whose leave traces wait for its end, by
    /// address, or 0. A tail call that a proc of this call scheduled goes
    /// to `held`, and it runs after the leave traces.
    keep: usize = 0,
    held: ?Held = null,
    /// The rename and delete traces of each import, by its key: an
    /// import has the command of its target, but traces of its own, as
    /// the imported command of Tcl (`trace.commandEvent`).
    imports: std.StringHashMapUnmanaged(*trace.CmdTraces) = .empty,
    /// The probes and their records (`probe.zig`), or null with no
    /// probe. The state lives in the allocator of the embedder.
    probes: ?*@import("../probe.zig").State = null,
    /// The tape of a record or a replay (`tape.zig`), or null.
    tape: ?*@import("../tape.zig").Tape = null,
};

/// The tail call of `tail_words`, `tail_ns`, and `tail_name` for the time of
/// the leave traces of the call that scheduled it.
pub const Held = struct { words: []const Value, space: []const u8, name: Value };

/// The caches of an interpreter (ztcl#1638).
pub const Caches = struct {
    /// The scripts and expressions of strings that are not literal words.
    /// The tables of the two caches live outside the heap. The collector
    /// keeps an entry while its text is live (see `gc.zig`).
    script: std.AutoHashMapUnmanaged(Interp.SliceKey, *Script) = .empty,
    expr: std.AutoHashMapUnmanaged(Interp.SliceKey, *expr.Node) = .empty,
    /// The procs of the lambdas of `apply`. The key is the bytes of a
    /// string, or the items of a list with `lambda_list_bit` in the
    /// length. The collector keeps an entry while its key is live, as for
    /// `script`.
    lambda: std.AutoHashMapUnmanaged(Interp.SliceKey, *Proc) = .empty,
    /// The caches of fixed size, out of the record and made at their
    /// first use (`Interp.fixedCaches`): a child that runs little does
    /// not pay their 44 KB. The collector marks their words as words of
    /// the record.
    fixed: ?*Fixed = null,
    /// The parsed form of strings that a read command sees again, made
    /// at its first use (`Interp.listCache`). Each interp has its own:
    /// a hit on a parse of another interp would change the memory count.
    list: ?*ListCache = null,

    pub const Fixed = struct {
        /// The scripts of texts that come again at a new address, such as
        /// event scripts and the joined words of `eval`. The key is the text.
        /// The entries are in the interpreter, so a collection marks each
        /// script and its text as a root.
        text: [text_cache_size]TextCacheEntry = @splat(.{}),
        text_hand: u32 = 0,
        text_used: usize = 0,
        /// The parsed form of strings that `subst` sees again.
        subst: SubstCache = .{},
        /// The last compiled regular expressions.
        regex: [@import("../regex.zig").cache_size]@import("../regex.zig").CacheEntry = @splat(.{}),
    };
};

/// The state of the current error of an `Interp` (`Interp.err`): its
/// message trace, code, stack, and lines.
pub const Err = struct {
    /// The text that a read decoded before an encoding error of the
    /// profile strict: the option -data of the error in Tcl 9 (TIP 653).
    /// It goes with the message `data_msg`, so a later error has no
    /// such option.
    data: ?Value = null,
    data_msg: [*]const u8 = "",
    /// The code of error.TclCustom: a return code above 4.
    custom_code: u32 = 5,
    /// The line of the command that failed last.
    line: u32 = 0,
    /// The line of the file of the innermost command of an error that
    /// left a body of a command of the top level of a file, or 0. The
    /// ztcl program prints it.
    file_line: u32 = 0,
    /// The trace of the current error: the value of `errorInfo`.
    info: std.ArrayList(u8) = .empty,
    active: bool = false,
    /// The code of the current error: the value of `errorCode`.
    code: Value = .{ .str = "NONE" },
    /// True after `error msg info`: the trace starts with the given
    /// text, and the `error` command adds no line of its own.
    skip_info: bool = false,
    /// The line of the logged command of the current error, in the
    /// script of the last command of the unwind.
    proc_line: u32 = 0,
    /// The length of `error_info` after the last logged command. Tcl
    /// logs one command for each evaluation, and the commands around it
    /// in the same evaluation add no line. A context line, such as
    /// `(procedure "p" line 1)`, changes the length, so the next command
    /// logs again.
    logged_len: usize = std.math.maxInt(usize),
    /// The last command of the unwind, for the line of `proc_line`.
    log_cmd: ?*const Cmd = null,
    /// The outermost command that a break, continue, or return left, for
    /// the trace of the error that the top level makes of it.
    exc_cmd: ?*const Cmd = null,
    /// True when `proc_line` is already a line of the script around the
    /// command that raised the error again, such as the line of an error
    /// in the literal body of `try`. The next `noteLine` keeps it.
    line_known: bool = false,
    /// The frame of a `return -code error -errorline N`: until the error
    /// leaves that proc, the line of the proc in the trace stays N, as in
    /// Tcl (ztcl#2424).
    line_fixed: ?*Frame = null,
    /// The words of `-errorstack` of the current error: "INNER" and the
    /// failed command, then "CALL" and the words for each proc and "UP"
    /// and the levels for each `uplevel` that the error leaves.
    stack: std.ArrayList(Value) = .empty,
    /// The `-errorstack` of the last error that ended: `info errorstack`.
    last_stack: Value = Value.empty,
    /// True after `return -errorstack`: the next error keeps the stack.
    keep_stack: bool = false,
    /// True after a command with an `-errorinfo` of its own, which Tcl
    /// counts as logged: its frame adds no "CALL" and no "UP".
    stack_skip: bool = false,
    /// True while `skip_info` stands for an `-errorinfo` that a script gave.
    own_info: bool = false,
    /// The options that the command of the current error gave, in their
    /// order, such as `-zz 1` of `return -code error -zz 1`: the options
    /// dict of a catch starts with them.
    opts: []const Value = &.{},
    /// True after a command with such options: the next error keeps them.
    keep_opts: bool = false,
    /// True while the command that failed runs in a body that the
    /// level stack does not show: the body of a loop or of `if` that
    /// the bytecode keeps in the level of the loop, or a command of a
    /// word or a condition that the bytecode keeps in the level of its
    /// command. `noteLine` reads it (`inBody`); `vm.zig` sets it for
    /// the range of the command.
    in_loop_body: bool = false,
    /// The frame of the last `catch` of an error, for the line of a
    /// later `error msg info` in the same frame.
    caught_frame: ?*Frame = null,
    /// The nesting of scripts at that `catch`: an `error msg info` in a
    /// script nested deeper, or in a later script of the same frame,
    /// such as a body of `uplevel #0` or of an `after` handler, has the
    /// line of its own error (package-3.26).
    caught_nest: u32 = 0,
};
