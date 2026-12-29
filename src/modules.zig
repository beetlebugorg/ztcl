//! The table of built-in modules.
//!
//! A module is Zig code in the binary with an optional Tcl script. The
//! build puts a module in the table when its flag is on (`-Dbatteries`
//! and `-Dmod-NAME` in build.zig). `package require NAME` finds the
//! module by its name or by an alias, and `load` installs it in the
//! interpreter: the native commands first, then the embedded script.
//! The script is text in the binary, so no file is read. A module
//! installs once for each interpreter. An alias installs the module and
//! then runs its own script once, for the compatible commands.
//!
//! The script runs through `evalScript` at the global level, so the step
//! limit, the memory limit, and the nesting limits apply to it.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const options = @import("build_options");
const interp = @import("interp/interp.zig");
const Interp = interp.Interp;
const Error = interp.Error;

pub const Alias = struct {
    name: []const u8,
    version: []const u8,
    /// The Tcl code of the compatible commands, or empty.
    script: []const u8 = "",
};

pub const Module = struct {
    name: []const u8,
    version: []const u8,
    aliases: []const Alias = &.{},
    /// The bits of `interp.Capability` that the module needs.
    needs: u64 = 0,
    /// Registers the native commands.
    install: ?*const fn (it: *Interp) Error!void = null,
    /// The Tcl code of the module, or empty.
    script: []const u8 = "",
};

/// The modules of the build, in a fixed order.
pub const table: []const Module = blk: {
    var list: []const Module = &.{};
    if (options.mod_hello) list = list ++ @import("hello.zig").modules;
    if (options.mod_json) list = list ++ @import("json/cmd.zig").modules;
    if (options.mod_csv) list = list ++ @import("csv/cmd.zig").modules;
    if (options.mod_uri) list = list ++ @import("uri/cmd.zig").modules;
    if (options.mod_vt) list = list ++ @import("vt.zig").modules;
    if (options.mod_keys) list = list ++ @import("keys/cmd.zig").modules;
    if (options.mod_probe) list = list ++ @import("probe.zig").modules;
    if (options.mod_disasm) list = list ++ @import("disasm.zig").modules;
    if (options.mod_text) list = list ++ @import("text/cmd.zig").modules;
    if (options.mod_highlight) list = list ++ @import("highlight/cmd.zig").modules;
    if (options.mod_search) list = list ++ @import("search/cmd.zig").modules;
    // The crypto commands are for native builds: a page has the Web
    // Crypto API, so they stay out of the wasm builds and their size.
    if (options.mod_crypto and !@import("builtin").cpu.arch.isWasm()) list = list ++ @import("crypto/cmd.zig").modules;
    if (options.mod_markdown) list = list ++ @import("markdown/cmd.zig").modules;
    if (options.mod_html) list = list ++ @import("html/cmd.zig").modules;
    if (options.mod_template) list = list ++ @import("template/cmd.zig").modules;
    // TLS needs the TCP sockets of `sys.zig` (not on aarch64 Windows)
    // and the entropy and clock of the host.
    if (options.mod_tls and (@import("sys.zig").supported or @import("sys.zig").network_service_build) and !@import("builtin").cpu.arch.isWasm()) list = list ++ @import("tls/cmd.zig").modules;
    // The agent loop is Tcl code on ztcl::json. In a build without json
    // its `package require ztcl::json` fails, and the size rows of the
    // two stay apart.
    if (options.mod_agent) list = list ++ @import("agent.zig").modules;
    // The client of the Messages API is Tcl code on ztcl::json.
    if (options.mod_ai) list = list ++ @import("ai.zig").modules;
    if (options.mod_code) list = list ++ @import("codetools.zig").modules;
    // Downloads and tar archives, with the files of `fsroot.zig`.
    if (options.mod_fetch and @import("fsroot.zig").supported and !@import("builtin").cpu.arch.isWasm()) list = list ++ @import("fetch/cmd.zig").modules;
    // The compiler of the AVR subset of Tcl and its fake board.
    if (options.mod_avr) list = list ++ @import("avr/cmd.zig").modules;
    if (options.mod_c64) list = list ++ @import("m6502/cmd.zig").modules;
    // The typesetter is in the native builds and in ztcl-shell.wasm, the
    // build of the site: build.zig keeps it out of the other wasm builds.
    if (options.mod_typeset) list = list ++ @import("typeset/cmd.zig").modules;
    // The wasm engine is for native builds: it stays out of ztcl.wasm. Its
    // WASI host needs the files of `fsroot.zig` (not on aarch64 Windows).
    if (options.mod_wasmrt and @import("fsroot.zig").supported and !@import("builtin").cpu.arch.isWasm()) list = list ++ @import("wasmrt/cmd.zig").modules;
    // The tensor commands are in each build, wasm too: the kernels have
    // no host call and give the same bits (`tensor/kernels.zig`).
    if (options.mod_tensor) list = list ++ @import("tensor/cmd.zig").modules;
    // Speech to text reads tensors for `-samples`, so it needs tensor.
    if (options.mod_speech and options.mod_tensor and !@import("builtin").cpu.arch.isWasm() and @import("builtin").os.tag != .freestanding) list = list ++ @import("speech/cmd.zig").modules;
    // The commands of tcludp are Tcl code on `ztcl::socket udp`, which
    // has the sockets of `sys.zig`.
    if (options.mod_udp and @import("sys.zig").supported and !@import("builtin").cpu.arch.isWasm()) list = list ++ @import("udp.zig").modules;
    // `ztcl::dns resolve` is on the resolver of `socket`.
    if (options.mod_dns and @import("sys.zig").supported and !@import("builtin").cpu.arch.isWasm()) list = list ++ @import("dnscmd.zig").modules;
    // A board with no files (TclOS) has no library folder for the
    // package http, so the program carries it; a host loads lib/http.tcl.
    if (@import("builtin").os.tag == .freestanding and options.mod_tls) list = list ++ @import("httpmod.zig").modules;
    break :blk list;
};

comptime {
    // `pkg.State.installed` has one bit for each module, and
    // `pkg.State.forgotten` one bit for each name.
    std.debug.assert(nameCount() <= 64);
}

pub const Found = struct {
    index: usize,
    /// The index in `aliases`, or null for the name of the module.
    alias: ?usize,
    mod: *const Module,
    /// The place of the name among all names: each module and each alias.
    ordinal: usize,

    pub fn module(f: Found) *const Module {
        return f.mod;
    }

    pub fn version(f: Found) []const u8 {
        return if (f.alias) |a| f.mod.aliases[a].version else f.mod.version;
    }
};

/// The module of a name or an alias.
pub fn find(name: []const u8) ?Found {
    comptime var ord: usize = 0;
    inline for (table, 0..) |*m, i| {
        if (std.mem.eql(u8, m.name, name)) return .{ .index = i, .alias = null, .mod = m, .ordinal = ord };
        ord += 1;
        inline for (m.aliases, 0..) |al, j| {
            if (std.mem.eql(u8, al.name, name)) return .{ .index = i, .alias = j, .mod = m, .ordinal = ord };
            ord += 1;
        }
    }
    return null;
}

/// The count of names: each module and each alias.
pub fn nameCount() usize {
    var n: usize = 0;
    inline for (table) |m| n += 1 + m.aliases.len;
    return n;
}

/// Calls `f(ctx, name)` for each name, in the order of the table.
pub fn eachName(ctx: anytype, comptime f: anytype) !void {
    inline for (table) |m| {
        try f(ctx, m.name);
        inline for (m.aliases) |al| try f(ctx, al.name);
    }
}

/// Installs the module of `found` in `it`, once, and runs the script of
/// the alias. The caller provides the name after this.
pub fn load(it: *Interp, found: Found, installed: *u64) Error!void {
    const m = found.module();
    const missing = m.needs & ~it.capabilities;
    if (missing != 0) {
        const bit: u32 = @as(u32, 1) << @intCast(@ctz(missing));
        const cap = std.enums.tagName(interp.Capability, @fromBackingInt(@intCast(bit))) orelse "unknown";
        const name = if (found.alias) |a| m.aliases[a].name else m.name;
        return it.failCode(try std.fmt.allocPrint(it.alloc(), "ZT PACKAGE CAPABILITY {s}", .{cap}), "module \"{s}\" needs the capability {s}", .{ name, cap });
    }
    const bit = @as(u64, 1) << @intCast(found.index);
    if (installed.* & bit == 0) {
        // The bit is on while the script runs, so a `package require` of
        // the same module inside it installs nothing.
        installed.* |= bit;
        errdefer installed.* &= ~bit;
        if (m.install) |f| try f(it);
        try runScript(it, m.script);
    }
    if (found.alias) |a| try runScript(it, m.aliases[a].script);
}

pub fn runScript(it: *Interp, text: []const u8) Error!void {
    if (text.len == 0) return;
    const script = try it.compile(try it.alloc().dupe(u8, text));
    // The names of the script are global, also when a namespace asks for it.
    const saved = it.frame;
    const saved_ns = it.ns;
    it.frame = &it.global;
    it.setNs("");
    defer {
        it.frame = saved;
        it.setNs(saved_ns);
    }
    _ = it.evalScript(script) catch |e| switch (e) {
        error.TclReturn => {
            it.ret_code = .ok;
            it.ret_level = 1;
            it.ret_opts = &.{};
        },
        else => return e,
    };
}
