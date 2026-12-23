//! The reader of the project file `ztcl.project` (docs/dev/init-and-packages.md,
//! section 2), for `ztcl init`, `ztcl run`, `ztcl test`, `ztcl build`, and
//! the same commands of ztk.
//!
//! The file is Tcl words: one `key value` pair on each line, with `#`
//! comments. The script parser of ztcl splits it into commands and words,
//! and the reader runs no command. Each command has exactly a key and a
//! value. A word with `$`, a `[` command, `{*}`, or a backslash out of
//! braces is an error, so the file means the same thing as its text. A
//! key given two times, a key that format 1 does not know, and a key of
//! another kind of project are errors too, so a typing error is found at
//! once. A list value is a Tcl list, and a dict value is a list of an
//! even count of elements, with no comments inside it.
//!
//! A line end can stand between the elements of a list or a dict. A
//! single value with a line end or a NUL is an error: the manifest of a
//! program has one line for each setting, and a value with a line end
//! adds a line to it, such as `allow exec`.
//!
//! `read` gives the project, or the line and the message of the first
//! error. The memory of the result comes from the allocator of the call,
//! an arena of the caller.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("../interp/interp.zig");
const value = @import("../value.zig");
const buildnative = @import("buildnative.zig");

const Allocator = std.mem.Allocator;

/// `firmware`: a script of the subset of a board, such as the AVR boards
/// of `ztcl avr`, that `ztcl build` compiles to a HEX file.
pub const Kind = enum { app, tool, library, firmware };
pub const Platform = enum { macos, windows, linux, web, ios, android };

pub const Pair = struct { key: []const u8, value: []const u8 };

/// The settings of one platform of `targets`.
pub const Target = struct {
    platform: Platform,
    files: []const []const u8 = &.{},
    allow: []const []const u8 = &.{},
    desktop: ?bool = null,
    devices: []const []const u8 = &.{},
    orientations: []const []const u8 = &.{},
    usage: []const Pair = &.{},
    schemes: []const []const u8 = &.{},
    /// The document types of the platform, in place of the list of the
    /// project (`Project.documents`). Null: the list of the project.
    documents: ?[]const []const Pair = null,
    permissions: []const Pair = &.{},
    version_code: ?u32 = null,
    display_name: ?[]const u8 = null,
    menu_bar_only: ?bool = null,
    console: ?bool = null,
    /// The work that goes on with the app in the background: `audio`,
    /// with the capability `audio`. iOS gets `UIBackgroundModes`.
    background: []const []const u8 = &.{},
    /// The CPUs of a desktop build: `x64` and `arm64`. Empty: the CPU of
    /// the host.
    arch: []const []const u8 = &.{},
};

pub const Project = struct {
    format: u32 = 1,
    kind: Kind,
    name: ?[]const u8 = null,
    path: ?[]const u8 = null,
    provides: []const []const u8 = &.{},
    id: ?[]const u8 = null,
    version: ?[]const u8 = null,
    tcl: ?interp.TclVersion = null,
    main: ?[]const u8 = null,
    /// The board of a firmware project, a name of `ztcl avr boards`.
    board: ?[]const u8 = null,
    files: []const []const u8 = &.{},
    data: []const []const u8 = &.{},
    allow: []const []const u8 = &.{},
    net: ?[]const u8 = null,
    limits: []const Pair = &.{},
    /// The host folders that `file` and the channels read, and nothing
    /// else (`--read-only` of the `ztcl` program). A relative folder is
    /// below the folder of the project: `resolveFolders` makes it
    /// absolute.
    read_only: []const []const u8 = &.{},
    /// The host folders that `file` and the channels read and write
    /// (`--write`), in the same list as `read_only`.
    write: []const []const u8 = &.{},
    /// The longest run time of a pipeline of `exec` in milliseconds
    /// (`--exec-timeout`), or 0 for no limit (ztcl#1370).
    exec_timeout: u32 = 0,
    /// The whole environment of each program of `exec` (`--exec-env`):
    /// `NAME`, a variable of the user, or `NAME=VALUE`. Null: the key is
    /// absent, and a program gets the array `env`. Empty: no variable.
    exec_env: ?[]const []const u8 = null,
    tests: []const u8 = "tests",
    /// The capabilities of the tests of `ztcl test` (ztcl#1371). The key
    /// `allow` of the program gives the tests no capability.
    test_allow: []const []const u8 = &.{},
    icon: ?[]const u8 = null,
    /// The document types of an app (ztk#2346): each one is a dict, such as
    /// of `name`, `ext`, `mime`, `uti`, `icon`, and `role`. A target can
    /// give its own list.
    documents: []const []const Pair = &.{},
    /// The Go and Rust sources of commands (ztcl#2379): each one a dict
    /// of `path`, and perhaps `lang`, `mode`, `namespace`, `names`, and
    /// `helper`. Null: each folder of the project with a `Cargo.toml`
    /// (`extbuild.zig`).
    extensions: ?[]const []const Pair = null,
    targets: []const Target = &.{},
    /// An import path and its version.
    requires: []const Pair = &.{},
    /// An import path and a local folder.
    replace: []const Pair = &.{},
    license: []const []const u8 = &.{},
    made_by: []const []const u8 = &.{},
};

/// The document types of a platform: the list of its target, else the
/// list of the project.
pub fn documentsOf(p: Project, platform: Platform) []const []const Pair {
    for (p.targets) |t| if (t.platform == platform) return t.documents orelse p.documents;
    return p.documents;
}

/// The project, or the first error: its line (1 is the first) and its text.
pub const Result = union(enum) {
    ok: Project,
    err: struct { line: u32, message: []const u8 },
};

/// The keys of format 1 and the kinds that take each one.
/// The keys of `limits` that set a limit of the threads: each one is a
/// flag of `ztcl` with no `--` (`src/limitflags.zig`), and `ztcl build`
/// writes it into the program (ztcl#1915).
pub const thread_limits = [_][]const u8{ "threads", "threads-process", "thread-compute", "thread-mem", "threads-compute", "threads-mem" };

/// The key of `limits` with the most threads of one `ztcl::tensor`
/// kernel, as the flag `--tensor-threads` (ztcl#1858).
pub const tensor_threads_key = "tensor-threads";

pub fn isThreadLimit(key: []const u8) bool {
    for (thread_limits) |k| if (std.mem.eql(u8, k, key)) return true;
    return false;
}

const Key = enum { format, kind, name, path, provides, id, version, tcl, main, files, data, allow, net, limits, tests, icon, documents, targets, requires, replace, license, @"made-by", read_only, write, extensions, board, exec_timeout, exec_env, test_allow };

fn kindsOf(k: Key) []const Kind {
    return switch (k) {
        .format, .kind => &.{ .app, .tool, .library, .firmware },
        .tcl, .files, .data, .allow, .tests, .requires, .replace, .@"made-by", .extensions, .exec_timeout, .exec_env, .test_allow => &.{ .app, .tool, .library },
        .name, .version, .main => &.{ .app, .tool, .firmware },
        .path => &.{ .app, .tool, .library },
        .net, .limits, .targets, .read_only, .write => &.{ .app, .tool },
        .board => &.{.firmware},
        .provides, .license => &.{.library},
        .id, .icon, .documents => &.{.app},
    };
}

/// The keys of a target and the platforms that take each one.
const TargetKey = enum { files, allow, desktop, devices, orientations, usage, schemes, documents, permissions, @"version-code", @"display-name", @"menu-bar-only", console, background, arch };

fn platformsOf(k: TargetKey) []const Platform {
    return switch (k) {
        .files, .allow, .documents => &.{ .macos, .windows, .linux, .web, .ios, .android },
        .desktop => &.{.linux},
        .devices, .usage => &.{.ios},
        .orientations, .schemes, .@"display-name", .background => &.{ .ios, .android },
        .permissions, .@"version-code" => &.{.android},
        .@"menu-bar-only" => &.{.macos},
        .console => &.{.windows},
        .arch => &.{ .macos, .windows, .linux },
    };
}

const Fail = error{ OutOfMemory, Bad };

const Reader = struct {
    a: Allocator,
    line: u32 = 0,
    message: []const u8 = "",

    fn fail(r: *Reader, comptime fmt: []const u8, args: anytype) Fail {
        r.message = std.fmt.allocPrint(r.a, fmt, args) catch return error.OutOfMemory;
        return error.Bad;
    }

    /// One value with no line end and no NUL (`Manifest.write` has the
    /// same rule).
    fn line1(r: *Reader, key: []const u8, text: []const u8) Fail!void {
        if (buildnative.badValue(text)) return r.fail("the value of {s} has a line end or a NUL", .{key});
    }

    /// The elements of a list, each one a single value.
    fn list(r: *Reader, key: []const u8, text: []const u8) Fail![]const []const u8 {
        const out = try r.rawList(key, text);
        for (out) |w| try r.line1(key, w);
        return out;
    }

    /// The elements of a list with lists or dicts in it.
    fn rawList(r: *Reader, key: []const u8, text: []const u8) Fail![]const []const u8 {
        const items = value.parseList(r.a, text) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.BadList => return r.fail("the value of {s} is not a list", .{key}),
        };
        const out = try r.a.alloc([]const u8, items.len);
        for (items, out) |v, *o| o.* = try textOf(r.a, v);
        return out;
    }

    /// A dict of single values.
    fn dict(r: *Reader, key: []const u8, text: []const u8) Fail![]const Pair {
        const out = try r.rawDict(key, text);
        for (out) |p| try r.line1(p.key, p.value);
        return out;
    }

    /// A dict with a list or a dict as a value. Its keys are single values.
    fn rawDict(r: *Reader, key: []const u8, text: []const u8) Fail![]const Pair {
        const items = try r.rawList(key, text);
        if (items.len % 2 != 0) return r.fail("the value of {s} is not a dict: it has an odd count of elements", .{key});
        const out = try r.a.alloc(Pair, items.len / 2);
        for (out, 0..) |*p, i| {
            p.* = .{ .key = items[2 * i], .value = items[2 * i + 1] };
            try r.line1(key, p.key);
            for (out[0..i]) |q| if (std.mem.eql(u8, q.key, p.key)) return r.fail("the value of {s} has the key {s} two times", .{ key, p.key });
        }
        return out;
    }

    /// A list of dicts, such as the document types of `documents`. The
    /// value `names` of an extension is a list, which can have line ends
    /// between its elements.
    fn dicts(r: *Reader, key: []const u8, text: []const u8) Fail![]const []const Pair {
        const items = try r.rawList(key, text);
        const out = try r.a.alloc([]const Pair, items.len);
        for (items, out) |d, *o| {
            const pairs = try r.rawDict(key, d);
            for (pairs) |p| {
                if (std.mem.eql(u8, key, "extensions") and std.mem.eql(u8, p.key, "names")) {
                    _ = try r.list(p.key, p.value);
                } else try r.line1(p.key, p.value);
            }
            o.* = pairs;
        }
        return out;
    }

    fn flag(r: *Reader, key: []const u8, text: []const u8) Fail!bool {
        if (std.mem.eql(u8, text, "1")) return true;
        if (std.mem.eql(u8, text, "0")) return false;
        return r.fail("the value of {s} is not 0 or 1: \"{s}\"", .{ key, text });
    }

    fn target(r: *Reader, platform_name: []const u8, text: []const u8) Fail!Target {
        const platform = std.meta.stringToEnum(Platform, platform_name) orelse
            return r.fail("bad platform \"{s}\" of targets: must be android, ios, linux, macos, web, or windows", .{platform_name});
        var t: Target = .{ .platform = platform };
        for (try r.rawDict(platform_name, text)) |p| {
            const k = std.meta.stringToEnum(TargetKey, p.key) orelse
                return r.fail("unknown key \"{s}\" of the target {s}", .{ p.key, platform_name });
            if (std.mem.indexOfScalar(Platform, platformsOf(k), platform) == null)
                return r.fail("the key {s} is not for the target {s}", .{ p.key, platform_name });
            switch (k) {
                .files => t.files = try r.list(p.key, p.value),
                .allow => t.allow = try r.capabilities(p.value),
                .desktop => t.desktop = try r.flag(p.key, p.value),
                .devices => t.devices = try r.list(p.key, p.value),
                .orientations => t.orientations = try r.list(p.key, p.value),
                .usage => t.usage = try r.dict(p.key, p.value),
                .schemes => t.schemes = try r.list(p.key, p.value),
                .documents => t.documents = try r.dicts(p.key, p.value),
                .permissions => t.permissions = try r.dict(p.key, p.value),
                .@"version-code" => t.version_code = buildnative.countOf(p.value) orelse
                    return r.fail("the value of version-code is not a count: \"{s}\"", .{p.value}),
                .@"display-name" => {
                    try r.line1(p.key, p.value);
                    t.display_name = p.value;
                },
                .@"menu-bar-only" => t.menu_bar_only = try r.flag(p.key, p.value),
                .console => t.console = try r.flag(p.key, p.value),
                .arch => {
                    t.arch = try r.list(p.key, p.value);
                    for (t.arch) |w| if (!std.mem.eql(u8, w, "x64") and !std.mem.eql(u8, w, "arm64"))
                        return r.fail("bad arch \"{s}\" of the target {s}: must be arm64 or x64", .{ w, platform_name });
                },
                .background => {
                    t.background = try r.list(p.key, p.value);
                    for (t.background) |w| if (!std.mem.eql(u8, w, "audio"))
                        return r.fail("bad background \"{s}\" of the target {s}: must be audio", .{ w, platform_name });
                },
            }
        }
        return t;
    }

    /// The names of `allow`: each one a capability of `--allow`, or a
    /// grant of ztk (`host_grants`).
    fn capabilities(r: *Reader, text: []const u8) Fail![]const []const u8 {
        const names = try r.list("allow", text);
        for (names) |n| if (std.meta.stringToEnum(interp.Capability, n) == null and !isHostGrant(n) and !isBuildGrant(n))
            return r.fail("unknown capability \"{s}\" in allow", .{n});
        return names;
    }

    /// The names of `test_allow`: each one a capability of `--allow`. The
    /// tests get no grant of ztk and no grant of the build.
    fn testCapabilities(r: *Reader, text: []const u8) Fail![]const []const u8 {
        const names = try r.list("test_allow", text);
        for (names) |n| if (std.meta.stringToEnum(interp.Capability, n) == null)
            return r.fail("unknown capability \"{s}\" in test_allow", .{n});
        return names;
    }

    /// The words of `exec_env`: `NAME`, a variable of the user, or
    /// `NAME=VALUE`. A name has no space and no control character, and it
    /// is in the list one time.
    fn environment(r: *Reader, text: []const u8) Fail![]const []const u8 {
        const words = try r.list("exec_env", text);
        // The names so far are in a set. A compare of each word with
        // each earlier word takes a time that grows with the square of
        // the count: more than one minute for 40,000 words.
        var names: std.StringHashMapUnmanaged(void) = .empty;
        try names.ensureTotalCapacity(r.a, std.math.cast(u32, words.len) orelse return error.OutOfMemory);
        for (words, 0..) |w, i| {
            const name = nameOf(w);
            const bad = name.len == 0 or for (name) |c| {
                if (c <= ' ' or c == 0x7f) break true;
            } else false;
            if (bad) return r.fail("bad variable {d} of exec_env: must be NAME or NAME=VALUE", .{i + 1});
            if (names.fetchPutAssumeCapacity(name, {}) != null) return r.fail("exec_env has the variable {s} two times", .{name});
        }
        return words;
    }

    fn nameOf(word: []const u8) []const u8 {
        return word[0 .. std.mem.indexOfScalar(u8, word, '=') orelse word.len];
    }
};

/// The grants of ztk that the key `allow` takes next to the capabilities
/// of ztcl: the web view, its Chromium engine, and global hotkeys. ztk
/// gives them to the app. ztcl has no such command, so they change
/// nothing in `ztcl run` and `ztcl build`.
pub const host_grants = [_][]const u8{ "webview", "chromium", "hotkey" };

/// The names of `allow` with no grant of ztk or of the build, joined by commas, as
/// `--allow` takes them.
pub fn joinCapabilities(a: Allocator, names: []const []const u8) Allocator.Error![]const u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    for (names) |n| if (!isHostGrant(n) and !isBuildGrant(n)) {
        if (out.items.len > 0) try out.append(a, ',');
        try out.appendSlice(a, n);
    };
    return out.toOwnedSlice(a);
}

/// The grants of `ztcl build`: `native` lets it link the extensions of
/// the mode native into the program (ztcl#2379). They are not
/// capabilities of the program.
pub const build_grants = [_][]const u8{"native"};

pub fn isBuildGrant(name: []const u8) bool {
    for (build_grants) |g| if (std.mem.eql(u8, g, name)) return true;
    return false;
}

pub fn isHostGrant(name: []const u8) bool {
    for (host_grants) |g| if (std.mem.eql(u8, g, name)) return true;
    return false;
}

/// The text of a literal value of the parser: a word such as `1` is an
/// int, and its text is its decimal form, as written.
fn textOf(a: Allocator, v: value.Value) Allocator.Error![]const u8 {
    return switch (v) {
        .str => |s| s,
        .int => |n| try std.fmt.allocPrint(a, "{d}", .{n}),
        else => "",
    };
}

/// True when `text` has a backslash out of braces: a substitution of the
/// parser, which a project file must not have.
fn backslashOutOfBraces(text: []const u8) bool {
    var depth: usize = 0;
    var i: usize = 0;
    while (i < text.len) : (i += 1) {
        switch (text[i]) {
            '{' => depth += 1,
            '}' => depth -|= 1,
            '\\' => if (depth == 0) return true else {
                i += 1;
            },
            else => {},
        }
    }
    return false;
}

/// The name of an app or a tool, and of a folder of `init`: `a-z`, `0-9`,
/// `-`, and `_`, with a letter first.
pub fn validName(name: []const u8) bool {
    if (name.len == 0 or name[0] < 'a' or name[0] > 'z') return false;
    for (name) |c| if (!((c >= 'a' and c <= 'z') or (c >= '0' and c <= '9') or c == '-' or c == '_')) return false;
    return true;
}

/// True for `MAJOR.MINOR.PATCH` of decimal numbers.
pub fn validVersion(v: []const u8) bool {
    var it = std.mem.splitScalar(u8, v, '.');
    var n: usize = 0;
    while (it.next()) |part| : (n += 1) {
        if (part.len == 0 or (part[0] == '0' and part.len > 1)) return false;
        for (part) |c| if (c < '0' or c > '9') return false;
    }
    return n == 3;
}

/// Reads the text of a project file.
pub fn read(a: Allocator, text: []const u8) Allocator.Error!Result {
    var r: Reader = .{ .a = a };
    const p = readInner(&r, text) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Bad => return .{ .err = .{ .line = r.line, .message = r.message } },
    };
    return .{ .ok = p };
}

fn readInner(r: *Reader, text: []const u8) Fail!Project {
    var parser: interp.Parser = .{ .a = r.a, .src = text };
    const script = parser.parseScript(false) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            r.line = parser.line;
            return r.fail("the project file is not valid Tcl: {s}", .{parser.message});
        },
    };
    // The value of each key, in the order of the file, and its line.
    var seen = std.EnumMap(Key, struct { text: []const u8, line: u32 }){};
    for (script.cmds) |cmd| {
        r.line = cmd.line;
        if (cmd.words.len == 0) continue;
        const key_word = cmd.words[0];
        if (key_word.kind != .lit or key_word.expand) return r.fail("the project file has a substitution in a key", .{});
        const key = try textOf(r.a, key_word.kind.lit);
        if (cmd.words.len != 2) {
            if (cmd.words.len == 1) return r.fail("the key {s} has no value", .{key});
            return r.fail("the line of {s} has {d} words: a key and a value", .{ key, cmd.words.len });
        }
        const val_word = cmd.words[1];
        if (val_word.kind != .lit or val_word.expand or cmd.has_expand or backslashOutOfBraces(cmd.text))
            return r.fail("the project file has a substitution in {s}", .{key});
        const k = std.meta.stringToEnum(Key, key) orelse return r.fail("unknown key \"{s}\" of format 1", .{key});
        if (seen.contains(k)) return r.fail("the key {s} is given two times", .{key});
        seen.put(k, .{ .text = try textOf(r.a, val_word.kind.lit), .line = cmd.line });
    }

    r.line = 1;
    const format = seen.get(.format) orelse return r.fail("the project file has no key format", .{});
    r.line = format.line;
    const f = buildnative.countOf(format.text) orelse return r.fail("the value of format is not a count: \"{s}\"", .{format.text});
    if (f != 1) return r.fail("the project file has format {d}, and this program reads format 1: a newer version of ztcl reads it", .{f});
    r.line = 1;
    const kind_v = seen.get(.kind) orelse return r.fail("the project file has no key kind", .{});
    r.line = kind_v.line;
    const kind = std.meta.stringToEnum(Kind, kind_v.text) orelse return r.fail("bad kind \"{s}\": must be app, firmware, library, or tool", .{kind_v.text});

    var p: Project = .{ .kind = kind };
    var it = seen.iterator();
    while (it.next()) |e| {
        const k = e.key;
        const v = e.value.text;
        const key = @tagName(k);
        r.line = e.value.line;
        if (std.mem.indexOfScalar(Kind, kindsOf(k), kind) == null) return r.fail("the key {s} is not for a project of the kind {s}", .{ key, @tagName(kind) });
        switch (k) {
            // A list or a dict: the reader of each one checks its elements.
            .provides, .files, .data, .allow, .read_only, .write, .exec_env, .test_allow, .limits, .documents, .extensions, .targets, .requires, .replace, .license, .@"made-by" => {},
            .format, .kind, .name, .path, .id, .version, .tcl, .main, .board, .net, .tests, .icon, .exec_timeout => try r.line1(key, v),
        }
        switch (k) {
            .format, .kind => {},
            .name => {
                if (!validName(v)) return r.fail("bad name \"{s}\": a name has only a-z, 0-9, - and _, and starts with a letter", .{v});
                p.name = v;
            },
            .path => p.path = v,
            .provides => p.provides = try r.list(key, v),
            .id => p.id = v,
            .version => {
                if (!validVersion(v)) return r.fail("bad version \"{s}\": must be MAJOR.MINOR.PATCH", .{v});
                p.version = v;
            },
            .tcl => p.tcl = interp.TclVersion.parse(v) orelse return r.fail("bad tcl \"{s}\": must be 8.6, 9.0, or 9.1", .{v}),
            .main => p.main = v,
            .board => p.board = v,
            .files => p.files = try r.list(key, v),
            .data => p.data = try r.list(key, v),
            .allow => p.allow = try r.capabilities(v),
            .net => p.net = v,
            .read_only, .write => {
                const dirs = try r.list(key, v);
                for (dirs) |d| if (d.len == 0 or std.mem.indexOfScalar(u8, d, ',') != null)
                    return r.fail("bad folder \"{s}\" in {s}: must be a path with no comma", .{ d, key });
                if (k == .write) p.write = dirs else p.read_only = dirs;
            },
            .limits => {
                p.limits = try r.dict(key, v);
                for (p.limits) |l| if (!std.mem.eql(u8, l.key, "compute") and !std.mem.eql(u8, l.key, "mem") and !isThreadLimit(l.key) and !std.mem.eql(u8, l.key, tensor_threads_key))
                    return r.fail("unknown key \"{s}\" of limits: must be compute, mem, threads, threads-process, thread-compute, thread-mem, threads-compute, threads-mem, or tensor-threads", .{l.key});
            },
            .exec_timeout => p.exec_timeout = buildnative.countOf(v) orelse
                return r.fail("the value of exec_timeout is not a count of milliseconds: \"{s}\"", .{v}),
            .exec_env => p.exec_env = try r.environment(v),
            .tests => p.tests = v,
            .test_allow => p.test_allow = try r.testCapabilities(v),
            .icon => p.icon = v,
            .documents => p.documents = try r.dicts(key, v),
            .extensions => {
                const list = try r.dicts(key, v);
                for (list) |d| {
                    var has_path = false;
                    for (d) |q| {
                        const eq = std.mem.eql;
                        if (eq(u8, q.key, "path")) {
                            has_path = true;
                        } else if (eq(u8, q.key, "helper")) {
                            _ = try r.flag("helper", q.value);
                        } else if (eq(u8, q.key, "lang")) {
                            if (!eq(u8, q.value, "rust") and !eq(u8, q.value, "go")) return r.fail("bad lang \"{s}\" of extensions: must be go or rust", .{q.value});
                        } else if (eq(u8, q.key, "mode")) {
                            if (!eq(u8, q.value, "wasm") and !eq(u8, q.value, "native")) return r.fail("bad mode \"{s}\" of extensions: must be native or wasm", .{q.value});
                        } else if (!eq(u8, q.key, "namespace") and !eq(u8, q.key, "names")) {
                            return r.fail("unknown key \"{s}\" of extensions: must be helper, lang, mode, names, namespace, or path", .{q.key});
                        }
                    }
                    if (!has_path) return r.fail("an entry of extensions has no path", .{});
                }
                p.extensions = list;
            },
            .targets => {
                const pairs = try r.rawDict(key, v);
                const out = try r.a.alloc(Target, pairs.len);
                for (pairs, out) |pair, *o| o.* = try r.target(pair.key, pair.value);
                p.targets = out;
            },
            .requires => p.requires = try r.dict(key, v),
            .replace => p.replace = try r.dict(key, v),
            .license => p.license = try r.list(key, v),
            .@"made-by" => p.made_by = try r.list(key, v),
        }
    }
    r.line = 1;
    switch (kind) {
        .app, .tool => {
            if (p.name == null) return r.fail("a project of the kind {s} has no key name", .{@tagName(kind)});
            if (p.main == null) return r.fail("a project of the kind {s} has no key main", .{@tagName(kind)});
        },
        .library => if (p.path == null) return r.fail("a library has no key path", .{}),
        .firmware => {
            if (p.name == null) return r.fail("a firmware project has no key name", .{});
            if (p.main == null) return r.fail("a firmware project has no key main", .{});
            if (p.board == null) return r.fail("a firmware project has no key board: a name of ztcl avr boards, such as cr10v3", .{});
        },
    }
    return p;
}

const testing = std.testing;

test "project: a firmware project names its board" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const r = try read(arena.allocator(), "format 1\nkind firmware\nname dial\nversion 0.1.0\nmain main.tcl\nboard cr10v3\n");
    const p = r.ok;
    try testing.expectEqual(Kind.firmware, p.kind);
    try testing.expectEqualStrings("cr10v3", p.board.?);
    try expectErr("format 1\nkind firmware\nname dial\nmain main.tcl\n", 1, "a firmware project has no key board: a name of ztcl avr boards, such as cr10v3");
    try expectErr("format 1\nkind app\nname a\nmain m.tcl\nboard cr10v3\n", 5, "the key board is not for a project of the kind app");
    try expectErr("format 1\nkind firmware\nname dial\nmain m.tcl\nboard cr10v3\nallow file\n", 6, "the key allow is not for a project of the kind firmware");
}

fn expectErr(text: []const u8, line: u32, message: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    switch (try read(arena.allocator(), text)) {
        .ok => return error.TestExpectedError,
        .err => |e| {
            try testing.expectEqualStrings(message, e.message);
            try testing.expectEqual(line, e.line);
        },
    }
}

test "project: the file of ztcl init foobar" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const text =
        \\# The project file. ztcl reads it with no command run.
        \\format   1
        \\kind     tool
        \\name     foobar
        \\version  0.1.0
        \\tcl      9.1
        \\main     main.tcl
        \\files    {lib}
        \\allow    {}
        \\tests    tests
        \\requires {}
        \\made-by  {ztcl 1.0.0-beta.4 tool 1}
    ;
    const p = (try read(arena.allocator(), text)).ok;
    try testing.expectEqual(Kind.tool, p.kind);
    try testing.expectEqualStrings("foobar", p.name.?);
    try testing.expectEqualStrings("0.1.0", p.version.?);
    try testing.expectEqual(interp.TclVersion.v9_1, p.tcl.?);
    try testing.expectEqualStrings("main.tcl", p.main.?);
    try testing.expectEqual(@as(usize, 1), p.files.len);
    try testing.expectEqualStrings("lib", p.files[0]);
    try testing.expectEqual(@as(usize, 0), p.allow.len);
    try testing.expectEqual(@as(usize, 4), p.made_by.len);
}

test "project: a library and an app with targets" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const lib = (try read(arena.allocator(),
        \\format 1
        \\kind library
        \\path beetlebugorg/ztcl-std/base64
        \\provides {base64 2.6.1}
        \\files {base64.tcl}
        \\license {TCL license.terms}
        \\requires {beetlebugorg/ztcl-std/sha1 v1.2.0}
    )).ok;
    try testing.expectEqualStrings("beetlebugorg/ztcl-std/base64", lib.path.?);
    try testing.expectEqualStrings("v1.2.0", lib.requires[0].value);
    const app = (try read(arena.allocator(),
        \\format 1
        \\kind app
        \\name foobar
        \\id org.example.foobar
        \\main main.tcl
        \\allow {file channels}
        \\limits {compute 1000000 mem 64000000}
        \\targets {
        \\    ios {devices {iphone ipad} usage {camera "Foobar scans codes."}}
        \\    android {version-code 3 permissions {android.permission.CAMERA "Scans codes."}}
        \\    linux {desktop 1}
        \\}
    )).ok;
    try testing.expectEqual(@as(usize, 3), app.targets.len);
    try testing.expectEqual(Platform.ios, app.targets[0].platform);
    try testing.expectEqualStrings("Foobar scans codes.", app.targets[0].usage[0].value);
    try testing.expectEqual(@as(u32, 3), app.targets[1].version_code.?);
    try testing.expect(app.targets[2].desktop.?);
}

test "project: the errors of the reader, with their lines" {
    try expectErr("format 1\nkind tool\nname $x\nmain m.tcl", 3, "the project file has a substitution in name");
    try expectErr("format 1\nkind tool\nname [x]\nmain m.tcl", 3, "the project file has a substitution in name");
    try expectErr("format 1\nkind tool\nname a\\x\nmain m.tcl", 3, "the project file has a substitution in name");
    try expectErr("format 1\nkind tool\nname {*}{a}\nmain m.tcl", 3, "the project file has a substitution in name");
    try expectErr("format 1\nkind tool\nname a\nname b\nmain m.tcl", 4, "the key name is given two times");
    try expectErr("format 1\nkind tool\nnmae a\nmain m.tcl", 3, "unknown key \"nmae\" of format 1");
    try expectErr("format 1\nkind tool\nname a b\nmain m.tcl", 3, "the line of name has 3 words: a key and a value");
    try expectErr("format 1\nkind tool\nname\nmain m.tcl", 3, "the key name has no value");
    try expectErr("kind tool\nname a\nmain m.tcl", 1, "the project file has no key format");
    try expectErr("format 2\nkind tool", 1, "the project file has format 2, and this program reads format 1: a newer version of ztcl reads it");
    try expectErr("format 1\nkind game", 2, "bad kind \"game\": must be app, firmware, library, or tool");
    try expectErr("format 1\nkind tool\nname a\nmain m.tcl\nid org.x", 5, "the key id is not for a project of the kind tool");
    try expectErr("format 1\nkind tool\nname Foo\nmain m.tcl", 3, "bad name \"Foo\": a name has only a-z, 0-9, - and _, and starts with a letter");
    try expectErr("format 1\nkind tool\nname a\nmain m.tcl\nversion 1.0", 5, "bad version \"1.0\": must be MAJOR.MINOR.PATCH");
    try expectErr("format 1\nkind tool\nname a\nmain m.tcl\ntcl 8.5", 5, "bad tcl \"8.5\": must be 8.6, 9.0, or 9.1");
    try expectErr("format 1\nkind tool\nname a\nmain m.tcl\nallow {file disk}", 5, "unknown capability \"disk\" in allow");
    // The grants of ztk are names of `allow` too.
    try std.testing.expect(isHostGrant("webview") and isHostGrant("chromium") and isHostGrant("hotkey") and !isHostGrant("disk"));
    // `native` is a grant of the build, not a capability of the program.
    {
        var ar = std.heap.ArenaAllocator.init(testing.allocator);
        defer ar.deinit();
        const p = (try read(ar.allocator(), "format 1\nkind app\nname a\nmain m.tcl\nallow {file native}")).ok;
        try std.testing.expectEqualStrings("file", try joinCapabilities(ar.allocator(), p.allow));
    }
    try expectErr("format 1\nkind tool\nname a\nmain m.tcl\nrequires {x}", 5, "the value of requires is not a dict: it has an odd count of elements");
    // The limits of the threads (ztcl#1915).
    var tl_arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer tl_arena.deinit();
    const tl = (try read(tl_arena.allocator(), "format 1\nkind tool\nname a\nmain m.tcl\nlimits {thread-mem 1073741824 threads 8}")).ok;
    try testing.expect(isThreadLimit(tl.limits[0].key) and isThreadLimit(tl.limits[1].key));
    try testing.expect(!isThreadLimit("mem"));
    const tt = (try read(tl_arena.allocator(), "format 1\nkind tool\nname a\nmain m.tcl\nlimits {tensor-threads 4}")).ok;
    try testing.expectEqualStrings(tensor_threads_key, tt.limits[0].key);
    try expectErr("format 1\nkind tool\nname a\nmain m.tcl\nlimits {cpu 1}", 5, "unknown key \"cpu\" of limits: must be compute, mem, threads, threads-process, thread-compute, thread-mem, threads-compute, threads-mem, or tensor-threads");
    try expectErr("format 1\nkind app\nname a\nmain m.tcl\ntargets {ios {console 1}}", 5, "the key console is not for the target ios");
    try expectErr("format 1\nkind app\nname a\nmain m.tcl\ntargets {tv {}}", 5, "bad platform \"tv\" of targets: must be android, ios, linux, macos, web, or windows");
    try expectErr("format 1\nkind tool\nname a", 1, "a project of the kind tool has no key main");
    try expectErr("format 1\nkind library", 1, "a library has no key path");
    try expectErr("format 1\nkind tool\nname \"a", 3, "the project file is not valid Tcl: missing \"");
}

test "project: a hostile project file runs none of its commands" {
    // The reader has no interpreter, so a command in the file can only be
    // an error: each of these stops at its line, and no command runs.
    try expectErr("format 1\nkind tool\nname [exec rm -rf ~]\nmain m.tcl", 3, "the project file has a substitution in name");
    try expectErr("format 1\nkind tool\nname a\nmain m.tcl\nallow $caps", 5, "the project file has a substitution in allow");
    try expectErr("format 1\nkind tool\nname a\nmain m.tcl\nfile delete victim", 5, "the line of file has 3 words: a key and a value");
    try expectErr("format 1\nkind tool\nname a\nmain m.tcl\nsource evil.tcl", 5, "unknown key \"source\" of format 1");
    try expectErr("format 1\nkind tool\nname a\nmain m.tcl\nfiles [list a b]", 5, "the project file has a substitution in files");
    try expectErr("format 1\nkind tool\nname a\nmain m.tcl\n[socket a 1] x", 5, "the project file has a substitution in a key");
}

test "project: a backslash in braces is text, and out of braces a substitution" {
    try testing.expect(!backslashOutOfBraces("main {a\\b}"));
    try testing.expect(backslashOutOfBraces("main a\\b"));
    try testing.expect(!backslashOutOfBraces("files {{a\\}b} c}"));
}

/// The folders `dirs` with each relative folder joined to the absolute
/// folder `base` of the project. An absolute folder stays as it is.
pub fn resolveFolders(a: Allocator, base: []const u8, dirs: []const []const u8) Allocator.Error![]const []const u8 {
    const out = try a.alloc([]const u8, dirs.len);
    for (dirs, out) |d, *o| o.* = if (std.fs.path.isAbsolute(d)) d else try std.fs.path.join(a, &.{ base, d });
    return out;
}

test "project: read_only and write are lists of folders, relative to the project or absolute (#2463)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = switch (try read(a, "format 1\nkind tool\nname a\nmain m.tcl\nread_only {/proc config}\nwrite data")) {
        .ok => |x| x,
        .err => return error.TestUnexpectedResult,
    };
    try testing.expectEqual(@as(usize, 2), p.read_only.len);
    try testing.expectEqualStrings("config", p.read_only[1]);
    try testing.expectEqualStrings("data", p.write[0]);
    const ro = try resolveFolders(a, "/srv/svc", p.read_only);
    try testing.expectEqualStrings("/proc", ro[0]);
    // The separator of the host joins a relative folder (#2481).
    try testing.expectEqualStrings(try std.fs.path.join(a, &.{ "/srv/svc", "config" }), ro[1]);
    try expectErr("format 1\nkind tool\nname a\nmain m.tcl\nread_only {a,b}", 5, "bad folder \"a,b\" in read_only: must be a path with no comma");
    try expectErr("format 1\nkind tool\nname a\nmain m.tcl\nwrite {{}}", 5, "bad folder \"\" in write: must be a path with no comma");
    try expectErr("format 1\nkind library\nread_only /proc", 3, "the key read_only is not for a project of the kind library");
    try expectErr("format 1\nkind library\nwrite /tmp", 3, "the key write is not for a project of the kind library");
}

test "project: a line end or a NUL in a value of each key is an error" {
    const Case = struct { kind: []const u8, key: []const u8, before: []const u8 = "", after: []const u8 = "", shown: ?[]const u8 = null };
    const cases = [_]Case{
        .{ .kind = "tool", .key = "name" },
        .{ .kind = "tool", .key = "version" },
        .{ .kind = "tool", .key = "tcl" },
        .{ .kind = "tool", .key = "main" },
        .{ .kind = "tool", .key = "path" },
        .{ .kind = "tool", .key = "net" },
        .{ .kind = "tool", .key = "tests" },
        .{ .kind = "firmware", .key = "board" },
        .{ .kind = "app", .key = "id" },
        .{ .kind = "app", .key = "icon" },
        .{ .kind = "tool", .key = "files", .before = "{", .after = "}" },
        .{ .kind = "tool", .key = "data", .before = "{", .after = "}" },
        .{ .kind = "tool", .key = "allow", .before = "{", .after = "}" },
        .{ .kind = "tool", .key = "read_only", .before = "{", .after = "}" },
        .{ .kind = "tool", .key = "write", .before = "{", .after = "}" },
        .{ .kind = "tool", .key = "exec_env", .before = "{", .after = "}" },
        .{ .kind = "tool", .key = "exec_env", .before = "{A=", .after = "}" },
        .{ .kind = "tool", .key = "exec_timeout" },
        .{ .kind = "tool", .key = "test_allow", .before = "{", .after = "}" },
        .{ .kind = "library", .key = "provides", .before = "{", .after = "}" },
        .{ .kind = "library", .key = "license", .before = "{", .after = "}" },
        .{ .kind = "tool", .key = "made-by", .before = "{", .after = "}" },
        .{ .kind = "tool", .key = "limits", .before = "thread-mem {", .after = "}", .shown = "thread-mem" },
        .{ .kind = "tool", .key = "limits", .before = "{", .after = "} 1" },
        .{ .kind = "tool", .key = "requires", .before = "a/b {", .after = "}", .shown = "a/b" },
        .{ .kind = "tool", .key = "replace", .before = "a/b {", .after = "}", .shown = "a/b" },
        .{ .kind = "app", .key = "documents", .before = "{name {", .after = "}}", .shown = "name" },
        .{ .kind = "tool", .key = "extensions", .before = "{path {", .after = "}}", .shown = "path" },
        .{ .kind = "tool", .key = "extensions", .before = "{path x names {{", .after = "}}}", .shown = "names" },
        .{ .kind = "app", .key = "targets", .before = "ios {files {{", .after = "}}}", .shown = "files" },
        .{ .kind = "app", .key = "targets", .before = "ios {allow {{", .after = "}}}", .shown = "allow" },
        .{ .kind = "app", .key = "targets", .before = "ios {display-name {", .after = "}}", .shown = "display-name" },
        .{ .kind = "app", .key = "targets", .before = "ios {usage {camera {", .after = "}}}", .shown = "camera" },
        .{ .kind = "app", .key = "targets", .before = "ios {schemes {{", .after = "}}}", .shown = "schemes" },
        .{ .kind = "app", .key = "targets", .before = "web {documents {{name {", .after = "}}}}", .shown = "name" },
        .{ .kind = "app", .key = "targets", .before = "android {permissions {x {", .after = "}}}", .shown = "x" },
    };
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for (cases) |c| for ([_][]const u8{ "/usr\nallow exec", "/usr\rallow exec", "/usr\x00" }) |bad| {
        const text = try std.fmt.allocPrint(a, "format 1\nkind {s}\n{s} {{{s}{s}{s}}}\n", .{ c.kind, c.key, c.before, bad, c.after });
        const want = try std.fmt.allocPrint(a, "the value of {s} has a line end or a NUL", .{c.shown orelse c.key});
        expectErr(text, 3, want) catch |e| {
            std.debug.print("the case of {s}: {s}\n", .{ c.key, text });
            return e;
        };
    };
    // Each key of format 1 but format and kind has a case.
    for (std.enums.values(Key)) |k| {
        if (k == .format or k == .kind) continue;
        const found = for (cases) |c| {
            if (std.mem.eql(u8, c.key, @tagName(k))) break true;
        } else false;
        if (!found) std.debug.print("no case for the key {s}\n", .{@tagName(k)});
        try testing.expect(found);
    }
    // A line end between the elements of a list or a dict stays valid.
    const p = (try read(a, "format 1\nkind app\nname a\nmain m.tcl\nread_only {\n    /usr\n    conf\n}\nlimits {\n    threads 2\n}\ndocuments {\n    {name A\n     ext b}\n}\nextensions {\n    {path x names {a\n b}}\n}\ntargets {\n    ios {\n        usage {\n camera {Scans codes.}\n }\n    }\n}")).ok;
    try testing.expectEqualStrings("conf", p.read_only[1]);
    try testing.expectEqualStrings("Scans codes.", p.targets[0].usage[0].value);
}

test "project: exec_timeout and exec_env (#1370, #1372)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const head = "format 1\nkind tool\nname a\nmain m.tcl\n";
    const p = (try read(a, head ++ "exec_timeout 5000\nexec_env {PATH ProgramFiles(x86) {GREETING=hello, you} EMPTY= A=b=c}")).ok;
    try testing.expectEqual(@as(u32, 5000), p.exec_timeout);
    try testing.expectEqual(@as(usize, 5), p.exec_env.?.len);
    try testing.expectEqualStrings("ProgramFiles(x86)", p.exec_env.?[1]);
    try testing.expectEqualStrings("GREETING=hello, you", p.exec_env.?[2]);
    try testing.expectEqualStrings("A=b=c", p.exec_env.?[4]);
    // No key is the environment of the user, and {} is no variable.
    const none = (try read(a, head)).ok;
    try testing.expectEqual(@as(u32, 0), none.exec_timeout);
    try testing.expect(none.exec_env == null);
    try testing.expectEqual(@as(usize, 0), (try read(a, head ++ "exec_env {}")).ok.exec_env.?.len);
    try expectErr(head ++ "exec_timeout 5s", 5, "the value of exec_timeout is not a count of milliseconds: \"5s\"");
    try expectErr(head ++ "exec_timeout -1", 5, "the value of exec_timeout is not a count of milliseconds: \"-1\"");
    // A count has digits only: no sign, no underscore, and no space.
    try expectErr(head ++ "exec_timeout +5", 5, "the value of exec_timeout is not a count of milliseconds: \"+5\"");
    try expectErr(head ++ "exec_timeout 1_000", 5, "the value of exec_timeout is not a count of milliseconds: \"1_000\"");
    try expectErr(head ++ "exec_timeout {5 }", 5, "the value of exec_timeout is not a count of milliseconds: \"5 \"");
    try expectErr(head ++ "exec_timeout 4294967296", 5, "the value of exec_timeout is not a count of milliseconds: \"4294967296\"");
    try testing.expectEqual(@as(u32, 4294967295), (try read(a, head ++ "exec_timeout 4294967295")).ok.exec_timeout);
    try testing.expectEqual(@as(u32, 7), (try read(a, head ++ "exec_timeout 007")).ok.exec_timeout);
    try expectErr("format +1\nkind tool\nname a\nmain m.tcl\n", 1, "the value of format is not a count: \"+1\"");
    try expectErr(head ++ "exec_env {PATH =x}", 5, "bad variable 2 of exec_env: must be NAME or NAME=VALUE");
    try expectErr(head ++ "exec_env {{A B}}", 5, "bad variable 1 of exec_env: must be NAME or NAME=VALUE");
    try expectErr(head ++ "exec_env {{}}", 5, "bad variable 1 of exec_env: must be NAME or NAME=VALUE");
    try expectErr(head ++ "exec_env {PATH PATH=/bin}", 5, "exec_env has the variable PATH two times");
}

test "project: a long exec_env reads in a time that grows with its length (#1370)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // 40,000 words: a compare of each word with each earlier word took
    // more than one minute here.
    var text: std.ArrayList(u8) = .empty;
    try text.appendSlice(a, "format 1\nkind tool\nname a\nmain m.tcl\nexec_env {");
    for (0..40_000) |i| try text.print(a, "V{d}=x ", .{i});
    const len = text.items.len;
    try text.appendSlice(a, "}");
    try testing.expectEqual(@as(usize, 40_000), (try read(a, text.items)).ok.exec_env.?.len);
    // A name that the list has already, as its last word.
    text.shrinkRetainingCapacity(len);
    try text.appendSlice(a, "V7}");
    try testing.expectEqualStrings("exec_env has the variable V7 two times", (try read(a, text.items)).err.message);
}

test "project: test_allow is a list of its own, empty by default (#1371)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const head = "format 1\nkind tool\nname a\nmain m.tcl\n";
    // The capabilities of the program are not the ones of the tests.
    const p = (try read(arena.allocator(), head ++ "allow {exec socket}")).ok;
    try testing.expectEqual(@as(usize, 0), p.test_allow.len);
    const q = (try read(arena.allocator(), head ++ "test_allow {file channels}")).ok;
    try testing.expectEqual(@as(usize, 2), q.test_allow.len);
    try testing.expectEqual(@as(usize, 0), q.allow.len);
    const lib = (try read(arena.allocator(), "format 1\nkind library\npath x/y\ntest_allow file")).ok;
    try testing.expectEqualStrings("file", lib.test_allow[0]);
    try expectErr(head ++ "test_allow {file disk}", 5, "unknown capability \"disk\" in test_allow");
    // The grants of ztk and of the build are not for the tests.
    try expectErr(head ++ "test_allow webview", 5, "unknown capability \"webview\" in test_allow");
    try expectErr(head ++ "test_allow native", 5, "unknown capability \"native\" in test_allow");
}

test "project: the background of a target is audio, on iOS and Android" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = switch (try read(a, "format 1\nkind app\nname a\nmain m.tcl\nallow audio\ntargets {ios {background audio}}")) {
        .ok => |p| p,
        .err => |e| return std.debug.panic("{s}", .{e.message}),
    };
    try testing.expectEqualStrings("audio", p.targets[0].background[0]);
    const bad = try read(a, "format 1\nkind app\nname a\nmain m.tcl\ntargets {ios {background fetch}}");
    try testing.expectEqualStrings("bad background \"fetch\" of the target ios: must be audio", bad.err.message);
    const mac = try read(a, "format 1\nkind app\nname a\nmain m.tcl\ntargets {macos {background audio}}");
    try testing.expectEqualStrings("the key background is not for the target macos", mac.err.message);
}

test "extensions of a project" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = switch (try read(a, "format 1\nkind app\nname a\nmain m.tcl\nextensions {{path rust/hello namespace ::hi} {path util helper 1}}")) {
        .ok => |p| p,
        .err => |e| return std.debug.panic("{s}", .{e.message}),
    };
    try testing.expectEqual(@as(usize, 2), p.extensions.?.len);
    try testing.expectEqualStrings("::hi", p.extensions.?[0][1].value);
    try expectErr("format 1\nkind app\nname a\nmain m.tcl\nextensions {{namespace x}}", 5, "an entry of extensions has no path");
    try expectErr("format 1\nkind app\nname a\nmain m.tcl\nextensions {{path x lang c}}", 5, "bad lang \"c\" of extensions: must be go or rust");
    try expectErr("format 1\nkind app\nname a\nmain m.tcl\nextensions {{path x ns c}}", 5, "unknown key \"ns\" of extensions: must be helper, lang, mode, names, namespace, or path");
}

test "documents of the project and of a target" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = switch (try read(a,
        \\format 1
        \\kind app
        \\name a
        \\main m.tcl
        \\documents {{name Drawing ext drw mime application/x-drw uti org.example.drw icon drw.png role editor}}
        \\targets {macos {} web {documents {}} linux {documents {{name Text ext txt}}}}
    )) {
        .ok => |p| p,
        .err => |e| return std.debug.panic("{s}", .{e.message}),
    };
    try testing.expectEqual(@as(usize, 1), p.documents.len);
    try testing.expectEqual(@as(usize, 6), p.documents[0].len);
    try testing.expectEqualStrings("role", p.documents[0][5].key);
    try testing.expectEqualStrings("editor", p.documents[0][5].value);
    // macos and windows have no list of their own; web has an empty one.
    try testing.expectEqualStrings("drw", documentsOf(p, .macos)[0][1].value);
    try testing.expectEqualStrings("drw", documentsOf(p, .windows)[0][1].value);
    try testing.expectEqual(@as(usize, 0), documentsOf(p, .web).len);
    try testing.expectEqualStrings("Text", documentsOf(p, .linux)[0][0].value);
    try expectErr("format 1\nkind tool\nname a\nmain m.tcl\ndocuments {}", 5, "the key documents is not for a project of the kind tool");
}

test "project: the CPUs of a desktop target in arch" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const arch = switch (try read(a, "format 1\nkind app\nname a\nmain m.tcl\ntargets {linux {arch {x64 arm64}} macos {arch arm64}}")) {
        .ok => |x| x,
        .err => |e| return std.debug.panic("{s}", .{e.message}),
    };
    try testing.expectEqualStrings("arm64", arch.targets[0].arch[1]);
    try testing.expectEqualStrings("arm64", arch.targets[1].arch[0]);
    const bad_arch = try read(a, "format 1\nkind app\nname a\nmain m.tcl\ntargets {linux {arch riscv}}");
    try testing.expectEqualStrings("bad arch \"riscv\" of the target linux: must be arm64 or x64", bad_arch.err.message);
    const ios_arch = try read(a, "format 1\nkind app\nname a\nmain m.tcl\ntargets {ios {arch arm64}}");
    try testing.expectEqualStrings("the key arch is not for the target ios", ios_arch.err.message);
}
