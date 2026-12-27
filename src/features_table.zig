//! The table of the features of a stripped build.
//!
//! A feature is a group of commands, or one option of a command, that
//! the build can leave out with `-Ddrop=NAME,NAME`. `ztcl build --strip`
//! maps each command and option of the scripts to a feature with this
//! table, and builds a runtime with the features that the scripts do
//! not use left out. A feature in `needs` stays in the build when the
//! feature that needs it stays.
//!
//! The file has no imports, so build.zig, the interpreter
//! (`features.zig`), and the scan (`stripscan.zig`) use the same table.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

pub const Kind = enum {
    /// Commands of the interpreter that each script can call.
    commands,
    /// The commands of a capability. A program without the capability
    /// in `--allow` cannot call them.
    capability,
    /// A built-in module of `package require`.
    module,
    /// A part of the runtime that no command name shows, such as the JIT.
    engine,
    /// A table that commands of other features read. It stays when a
    /// script has one of the words of the feature.
    data,
};

pub const Feature = struct {
    name: []const u8,
    kind: Kind,
    /// The commands of the feature, with no leading `::`. An entry that
    /// ends in `::` stands for each command in that namespace.
    commands: []const []const u8 = &.{},
    /// The options of other commands that need the feature, as
    /// "command option" or "command subcommand option".
    options: []const []const u8 = &.{},
    /// The words of a data feature. A script can write an option with
    /// fewer letters, so the start of a word counts from two letters on.
    words: []const []const u8 = &.{},
    /// The features that stay in the build when this feature stays.
    needs: []const []const u8 = &.{},
    /// The names of `package require` of a module feature.
    packages: []const []const u8 = &.{},
    /// The capability name of `--allow`, for a capability feature.
    capability: []const u8 = "",
    /// The capability `embedded` gives the commands too, for the files
    /// that `ztcl build` puts in the program.
    embedded: bool = false,
};

pub const table = [_]Feature{
    .{ .name = "regexp", .kind = .commands, .commands = &.{ "regexp", "regsub" }, .options = &.{ "switch -regexp", "lsearch -regexp", "array names -regexp", "array get -regexp", "array unset -regexp" } },
    .{ .name = "oo", .kind = .commands, .commands = &.{ "oo::", "self", "next", "nextto", "my", "info object", "info class" } },
    .{ .name = "coroutine", .kind = .commands, .commands = &.{ "coroutine", "yield", "yieldto" } },
    .{ .name = "binary", .kind = .commands, .commands = &.{"binary"} },
    .{ .name = "zlib", .kind = .commands, .commands = &.{"zlib"} },
    .{ .name = "clock", .kind = .capability, .capability = "clock", .commands = &.{ "clock", "time", "timerate", "msgcat::" } },
    .{ .name = "interp", .kind = .capability, .capability = "interp", .commands = &.{"interp"} },
    .{ .name = "event", .kind = .capability, .capability = "event", .commands = &.{ "after", "timer", "vwait", "update", "fileevent", "tcl::Bgerror" } },
    .{ .name = "launch", .kind = .capability, .capability = "launch", .commands = &.{"ztcl::open"} },
    .{ .name = "channels", .kind = .capability, .capability = "channels", .embedded = true, .commands = &.{ "open", "close", "read", "gets", "seek", "tell", "eof", "flush", "fconfigure", "fblocked", "fileevent", "chan", "fcopy", "source" }, .options = &.{ "zlib push", "interp share", "interp transfer" } },
    .{ .name = "file", .kind = .capability, .capability = "file", .embedded = true, .commands = &.{ "file", "glob", "cd", "pwd", "zipfs" }, .needs = &.{"channels"} },
    .{ .name = "exec", .kind = .capability, .capability = "exec", .commands = &.{ "exec", "pid", "tcl::process", "ztcl::process", "ztcl::pty" }, .needs = &.{"channels"} },
    .{ .name = "socket", .kind = .capability, .capability = "socket", .commands = &.{ "socket", "ztcl::socket" }, .needs = &.{"channels"} },
    .{ .name = "thread", .kind = .capability, .capability = "thread", .commands = &.{ "thread::", "tsv::", "tpool::" }, .needs = &.{"channels"} },
    .{ .name = "vm", .kind = .capability, .capability = "vm", .commands = &.{"ztcl::vm"}, .needs = &.{"channels"} },
    .{ .name = "meter", .kind = .capability, .capability = "meter", .commands = &.{ "ztcl::meter", "ztcl::gc" } },
    .{ .name = "linux", .kind = .capability, .capability = "linux", .commands = &.{"ztcl::linux::dbus"} },
    .{ .name = "screen", .kind = .capability, .capability = "screen", .commands = &.{"ztcl::screen"} },
    .{ .name = "service", .kind = .capability, .capability = "service", .commands = &.{"ztcl::service"} },
    .{ .name = "notify", .kind = .capability, .capability = "notify", .commands = &.{"ztcl::notify"} },
    .{ .name = "device", .kind = .capability, .capability = "device", .commands = &.{"ztcl::device"} },
    .{ .name = "location", .kind = .capability, .capability = "location", .commands = &.{"ztcl::location"} },
    .{ .name = "motion", .kind = .capability, .capability = "sensors", .commands = &.{"ztcl::motion"} },
    .{ .name = "audio", .kind = .capability, .capability = "audio", .commands = &.{"ztcl::audio"} },
    .{ .name = "mic", .kind = .capability, .capability = "mic", .commands = &.{ "ztcl::audio::listen", "ztcl::audio::inputs" } },
    .{ .name = "tui", .kind = .capability, .capability = "tui", .commands = &.{ "tui::", "ztcl::lineedit" } },
    .{ .name = "sysinfo", .kind = .capability, .capability = "sysinfo", .commands = &.{"ztcl::sysinfo"} },
    .{ .name = "signal", .kind = .capability, .capability = "signal", .commands = &.{ "ztcl::sysinfo::signal", "ztcl::sysinfo::nice" }, .needs = &.{"sysinfo"} },
    .{ .name = "watch", .kind = .capability, .capability = "file", .commands = &.{"ztcl::watch"}, .needs = &.{"file"} },
    .{ .name = "appdata", .kind = .capability, .capability = "file", .commands = &.{"ztcl::appdata"}, .needs = &.{"file"} },
    .{ .name = "filesync", .kind = .capability, .capability = "file", .commands = &.{"ztcl::file"}, .needs = &.{"file"} },
    .{ .name = "registry", .kind = .capability, .capability = "registry", .commands = &.{"ztcl::win::registry"} },
    .{ .name = "credential", .kind = .capability, .capability = "credential", .commands = &.{"ztcl::win::credential"} },
    .{ .name = "folder", .kind = .capability, .capability = "env", .commands = &.{"ztcl::win::folder"} },
    .{ .name = "keychain", .kind = .capability, .capability = "keychain", .commands = &.{"ztcl::mac::keychain"} },
    .{ .name = "defaults", .kind = .capability, .capability = "defaults", .commands = &.{"ztcl::mac::defaults"} },
    .{ .name = "jit", .kind = .engine },
    // The command `encoding`, and the option `-encoding` of `chan`,
    // `exec`, and `source`. A built program does not read the locale.
    .{ .name = "encodings", .kind = .data, .words = &.{"encoding"} },
    .{ .name = "hello", .kind = .module, .commands = &.{ "ztcl::hello", "ztcl::hello::", "hello" }, .packages = &.{ "ztcl::hello", "hello", "ztcl::hellonet" } },
    .{ .name = "json", .kind = .module, .commands = &.{ "ztcl::json", "ztcl::json::", "json::" }, .packages = &.{ "ztcl::json", "json", "json::write" } },
    .{ .name = "csv", .kind = .module, .commands = &.{ "ztcl::csv", "ztcl::csv::", "csv::" }, .packages = &.{ "ztcl::csv", "csv" } },
    .{ .name = "uri", .kind = .module, .commands = &.{ "ztcl::uri", "ztcl::uri::" }, .packages = &.{"ztcl::uri"} },
    .{ .name = "vt", .kind = .module, .commands = &.{"ztcl::vt"}, .packages = &.{"ztcl::vt"} },
    .{ .name = "probe", .kind = .module, .commands = &.{ "ztcl::probe", "ztcl::probe::" }, .packages = &.{"ztcl::probe"} },
    .{ .name = "disasm", .kind = .module, .commands = &.{ "ztcl::disasm", "ztcl::disasm::" }, .packages = &.{"ztcl::disasm"} },
    .{ .name = "tls", .kind = .module, .commands = &.{ "ztcl::tls::", "tls::" }, .packages = &.{ "ztcl::tls", "tls" }, .needs = &.{"socket"} },
    .{ .name = "agent", .kind = .module, .commands = &.{ "ztcl::agent", "ztcl::agent::" }, .packages = &.{"ztcl::agent"} },
    .{ .name = "ai", .kind = .module, .commands = &.{ "ztcl::ai", "ztcl::ai::" }, .packages = &.{"ztcl::ai"} },
    .{ .name = "code", .kind = .module, .commands = &.{ "ztcl::code", "ztcl::code::" }, .packages = &.{ "ztcl::code", "ztcl::code::claude" } },
    .{ .name = "fetch", .kind = .module, .commands = &.{ "ztcl::fetch", "ztcl::fetch::" }, .packages = &.{"ztcl::fetch"} },
    .{ .name = "wasmrt", .kind = .module, .commands = &.{ "ztcl::wasm", "ztcl::wasm::" }, .packages = &.{ "ztcl::wasm", "ztcl::wasm::host" } },
    .{ .name = "text", .kind = .module, .commands = &.{ "ztcl::text", "ztcl::text::" }, .packages = &.{"ztcl::text"}, .options = &.{ "string -grapheme", "split -grapheme" } },
    .{ .name = "crypto", .kind = .module, .commands = &.{ "ztcl::crypto", "ztcl::crypto::" }, .packages = &.{"ztcl::crypto"} },
    .{ .name = "markdown", .kind = .module, .commands = &.{ "ztcl::markdown", "ztcl::markdown::" }, .packages = &.{"ztcl::markdown"} },
    .{ .name = "html", .kind = .module, .commands = &.{ "ztcl::html", "ztcl::html::" }, .packages = &.{"ztcl::html"} },
    .{ .name = "typeset", .kind = .module, .commands = &.{ "ztcl::typeset", "ztcl::typeset::", "ztcl::pdf", "ztcl::pdf::" }, .packages = &.{ "ztcl::typeset", "ztcl::pdf" } },
    .{ .name = "tensor", .kind = .module, .commands = &.{ "ztcl::tensor", "ztcl::tensor::", "ztcl::train", "ztcl::train::" }, .packages = &.{ "ztcl::tensor", "ztcl::train" }, .needs = &.{"channels"} },
    .{ .name = "speech", .kind = .module, .commands = &.{ "ztcl::speech", "ztcl::speech::" }, .packages = &.{"ztcl::speech"}, .needs = &.{"tensor"} },
    .{ .name = "template", .kind = .module, .commands = &.{ "ztcl::template", "ztcl::template::" }, .packages = &.{ "ztcl::template", "ztcl::template::rt" } },
    .{ .name = "highlight", .kind = .module, .commands = &.{"ztcl::highlight"}, .packages = &.{"ztcl::highlight"} },
    .{ .name = "keys", .kind = .module, .commands = &.{ "ztcl::keys", "ztcl::keys::" }, .packages = &.{"ztcl::keys"} },
    .{ .name = "search", .kind = .module, .commands = &.{ "ztcl::search", "ztcl::search::" }, .packages = &.{"ztcl::search"} },
    .{ .name = "udp", .kind = .module, .commands = &.{ "udp_open", "udp_conf" }, .packages = &.{"udp"}, .needs = &.{"socket"} },
    .{ .name = "dns", .kind = .module, .commands = &.{ "ztcl::dns", "ztcl::dns::" }, .packages = &.{"ztcl::dns"}, .needs = &.{"socket"} },
    .{ .name = "http", .kind = .module, .commands = &.{ "http::", "http_get", "http_config", "http_reset", "http_wait" }, .packages = &.{"http"} },
    .{ .name = "cookiejar", .kind = .module, .commands = &.{ "http::cookiejar", "tcl::idna", "tcl::idna::" }, .packages = &.{ "cookiejar", "tcl::idna" }, .needs = &.{"http"} },
    .{ .name = "opt", .kind = .module, .commands = &.{ "tcl::OptProc", "tcl::OptProcArgGiven", "tcl::OptParse", "tcl::OptKeyRegister", "tcl::OptKeyParse", "tcl::OptKeyDelete", "tcl::OptKeyError" }, .packages = &.{"opt"} },
    .{ .name = "safe", .kind = .module, .commands = &.{"safe::"}, .packages = &.{"safe"}, .needs = &.{"opt"} },
    .{ .name = "websocket", .kind = .module, .commands = &.{ "ztcl::websocket", "ztcl::websocket::" }, .packages = &.{"ztcl::websocket"} },
    .{ .name = "cdp", .kind = .module, .commands = &.{ "ztcl::cdp", "ztcl::cdp::" }, .packages = &.{"ztcl::cdp"}, .needs = &.{"websocket"} },
    .{ .name = "browser", .kind = .module, .commands = &.{ "ztcl::browser", "ztcl::browser::" }, .packages = &.{"ztcl::browser"}, .needs = &.{"cdp"} },
    .{ .name = "avr", .kind = .module, .commands = &.{ "ztcl::avr", "ztcl::avr::" }, .packages = &.{"ztcl::avr"} },
    .{ .name = "c64", .kind = .module, .commands = &.{ "ztcl::c64", "ztcl::c64::", "ztcl::nes", "ztcl::nes::" }, .packages = &.{ "ztcl::c64", "ztcl::nes" } },
};

/// The index of the feature `name`, or null.
pub fn index(name: []const u8) ?usize {
    @setEvalBranchQuota(100_000);
    for (table, 0..) |f, i| {
        if (eql(f.name, name)) return i;
    }
    return null;
}

/// The feature of the command `name` (no leading `::`), or null for a
/// command of the core.
pub fn ofCommand(name: []const u8) ?usize {
    for (table, 0..) |f, i| {
        for (f.commands) |c| {
            if (c.len > 2 and c[c.len - 2] == ':' and c[c.len - 1] == ':') {
                if (name.len > c.len and startsWith(name, c)) return i;
            } else if (eql(c, name)) return i;
        }
    }
    return null;
}

/// Sets `on[i]` for each feature that a feature in the build needs.
/// Gives true when it changed a flag.
pub fn closeNeeds(on: *[table.len]bool) bool {
    return closeNeedsIn(&table, on);
}

/// `closeNeeds` for the features of `tbl`, such as the table of ztk.
/// A name in `needs` that is not in `tbl` is skipped.
pub fn closeNeedsIn(tbl: []const Feature, on: []bool) bool {
    var any = false;
    var changed = true;
    while (changed) {
        changed = false;
        for (tbl, 0..) |f, i| {
            if (!on[i]) continue;
            for (f.needs) |n| {
                const j = for (tbl, 0..) |g, k| {
                    if (eql(g.name, n)) break k;
                } else continue;
                if (!on[j]) {
                    on[j] = true;
                    changed = true;
                    any = true;
                }
            }
        }
    }
    return any;
}

/// Gives true when the comma list `list` has `name`.
pub fn listHas(list: []const u8, name: []const u8) bool {
    var at: usize = 0;
    while (at <= list.len) {
        var end = at;
        while (end < list.len and list[end] != ',') end += 1;
        if (eql(list[at..end], name)) return true;
        at = end + 1;
    }
    return false;
}

fn eql(a: []const u8, b: []const u8) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| if (x != y) return false;
    return true;
}

fn startsWith(a: []const u8, p: []const u8) bool {
    return a.len >= p.len and eql(a[0..p.len], p);
}
