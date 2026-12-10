//! AWS credentials for the `ztcl` program.
//!
//! `load` tries each source of the policy in order. The environment gives a
//! key pair when `AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY` are set.
//! The file source reads one shared credentials file and picks one profile.
//! `parseFile` scans the lines of that file and copies the values of the
//! profile. A missing key of a pair stops the search with `error.Incomplete`.
//! A message names files, profiles, and variables only. Each secret buffer
//! is zeroed before it is freed.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");

const Allocator = std.mem.Allocator;

pub const Creds = struct {
    access_key: []u8,
    secret_key: []u8,
    token: []u8, // token "" when absent
    expires: i64 = 0, // Unix seconds; 0: no expiry

    /// Fills each byte with zeros (std.crypto.secureZero), then frees.
    pub fn wipe(c: *Creds, a: Allocator) void {
        wipeFree(a, c.access_key);
        wipeFree(a, c.secret_key);
        wipeFree(a, c.token);
        c.* = .{ .access_key = &.{}, .secret_key = &.{}, .token = &.{} };
    }
};

pub const Source = enum { env, file };

pub const Env = struct {
    get: *const fn (ctx: ?*anyopaque, name: []const u8) ?[]const u8,
    ctx: ?*anyopaque = null,

    fn value(env: Env, name: []const u8) ?[]const u8 {
        return env.get(env.ctx, name);
    }
};

/// Fills `b` with zeros, then frees it. `Allocator.free` writes the
/// undefined pattern over the zeros in a safe build, so this uses `rawFree`.
fn wipeFree(a: Allocator, b: []u8) void {
    std.crypto.secureZero(u8, b);
    if (b.len == 0) return;
    a.rawFree(b, .fromByteUnits(@alignOf(u8)), @returnAddress());
}

fn makeCreds(a: Allocator, access: []const u8, secret: []const u8, token: []const u8) error{OutOfMemory}!Creds {
    const access_copy = try a.dupe(u8, access);
    errdefer wipeFree(a, access_copy);
    const secret_copy = try a.dupe(u8, secret);
    errdefer wipeFree(a, secret_copy);
    const token_copy = try a.dupe(u8, token);
    return .{ .access_key = access_copy, .secret_key = secret_copy, .token = token_copy };
}

fn addPart(msg: *std.ArrayList(u8), a: Allocator, first: *bool, text: []const u8) error{OutOfMemory}!void {
    if (!first.*) try msg.appendSlice(a, "; ");
    first.* = false;
    try msg.appendSlice(a, text);
}

fn startPart(msg: *std.ArrayList(u8), a: Allocator, first: *bool) error{OutOfMemory}!void {
    if (!first.*) try msg.appendSlice(a, "; ");
    first.* = false;
}

pub fn parseFile(a: Allocator, text: []const u8, profile: []const u8) error{ OutOfMemory, Incomplete }!?Creds {
    var access: ?[]const u8 = null;
    var secret: ?[]const u8 = null;
    var token: ?[]const u8 = null;
    var in_profile = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const terminated = lines.index != null;
        const line = if (terminated and raw.len > 0 and raw[raw.len - 1] == '\r') raw[0 .. raw.len - 1] else raw;
        const trimmed = std.mem.trim(u8, line, " \t");
        if (trimmed.len == 0) continue;
        if (trimmed[0] == '#' or trimmed[0] == ';') continue;
        if (trimmed[0] == '[') {
            const close = std.mem.indexOfScalar(u8, trimmed, ']') orelse continue;
            const name = std.mem.trim(u8, trimmed[1..close], " \t");
            in_profile = std.mem.eql(u8, name, profile);
            continue;
        }
        if (!in_profile) continue;
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const key = std.mem.trim(u8, line[0..eq], " \t");
        const val = std.mem.trim(u8, line[eq + 1 ..], " \t");
        if (std.ascii.eqlIgnoreCase(key, "aws_access_key_id")) {
            access = val;
        } else if (std.ascii.eqlIgnoreCase(key, "aws_secret_access_key")) {
            secret = val;
        } else if (std.ascii.eqlIgnoreCase(key, "aws_session_token")) {
            token = val;
        }
    }
    if (access == null and secret == null) return null;
    if (access == null or secret == null) return error.Incomplete;
    return try makeCreds(a, access.?, secret.?, token orelse "");
}
pub fn fromEnv(a: Allocator, env: Env) error{ OutOfMemory, Incomplete }!?Creds {
    const access = env.value("AWS_ACCESS_KEY_ID");
    const secret = env.value("AWS_SECRET_ACCESS_KEY");
    if (access == null and secret == null) return null;
    if (access == null or secret == null) return error.Incomplete;
    const token = env.value("AWS_SESSION_TOKEN") orelse "";
    return try makeCreds(a, access.?, secret.?, token);
}

fn credentialPath(a: Allocator, env: Env) error{OutOfMemory}!?[]u8 {
    if (env.value("AWS_SHARED_CREDENTIALS_FILE")) |path| return try a.dupe(u8, path);
    var home = env.value("HOME");
    if (home == null and builtin.os.tag == .windows) home = env.value("USERPROFILE");
    const h = home orelse return null;
    return try std.fmt.allocPrint(a, "{s}/.aws/credentials", .{h});
}

pub fn load(
    a: Allocator,
    sources: []const Source,
    profile: []const u8,
    env: Env,
    read: *const fn (a: Allocator, path: []const u8) ?[]u8,
    msg: *std.ArrayList(u8),
) error{ OutOfMemory, NoCredentials }!Creds {
    const msg_start = msg.items.len;
    try msg.appendSlice(a, "no AWS credentials: ");
    var first = true;
    var name: ?[]const u8 = null;
    for (sources) |source| {
        switch (source) {
            .env => {
                const maybe = fromEnv(a, env) catch |err| switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    error.Incomplete => {
                        try addPart(msg, a, &first, "the environment has an incomplete key");
                        return error.NoCredentials;
                    },
                };
                if (maybe) |creds| {
                    msg.shrinkRetainingCapacity(msg_start);
                    return creds;
                }
                try addPart(msg, a, &first, "the environment has no AWS_ACCESS_KEY_ID");
            },
            .file => {
                if (name == null) name = if (profile.len > 0) profile else env.value("AWS_PROFILE") orelse "default";
                const path = try credentialPath(a, env);
                defer {
                    if (path) |p| a.free(p);
                }
                const shown = path orelse "HOME/.aws/credentials";
                const text = (if (path) |p| read(a, p) else null) orelse {
                    try startPart(msg, a, &first);
                    try msg.print(a, "{s} cannot be read", .{shown});
                    continue;
                };
                defer wipeFree(a, text);
                if (text.len > 1024 * 1024) {
                    try startPart(msg, a, &first);
                    try msg.print(a, "{s} cannot be read", .{shown});
                    continue;
                }
                const maybe = parseFile(a, text, name.?) catch |err| switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    error.Incomplete => {
                        try startPart(msg, a, &first);
                        try msg.print(a, "{s} has an incomplete profile [{s}]", .{ shown, name.? });
                        return error.NoCredentials;
                    },
                };
                if (maybe) |creds| {
                    msg.shrinkRetainingCapacity(msg_start);
                    return creds;
                }
                try startPart(msg, a, &first);
                try msg.print(a, "{s} has no profile [{s}]", .{ shown, name.? });
            },
        }
    }
    return error.NoCredentials;
}

const testing = std.testing;

const sample = "# comment\n" ++
    "[default]\n" ++
    "aws_access_key_id = AKIDEXAMPLE\n" ++
    "AWS_Secret_Access_Key=wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY\n" ++
    "[dev]\n" ++
    "aws_access_key_id = AKID2\n" ++
    "aws_secret_access_key = S2\n" ++
    "aws_session_token = T2\n";

const sample_crlf = "# comment\r\n" ++
    "[default]\r\n" ++
    "aws_access_key_id = AKIDEXAMPLE\r\n" ++
    "AWS_Secret_Access_Key=wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY\r\n" ++
    "[dev]\r\n" ++
    "aws_access_key_id = AKID2\r\n" ++
    "aws_secret_access_key = S2\r\n" ++
    "aws_session_token = T2\r\n";

const FakeEnv = struct {
    access: ?[]const u8 = null,
    secret: ?[]const u8 = null,
    token: ?[]const u8 = null,
    profile: ?[]const u8 = null,
    shared: ?[]const u8 = null,
    home: ?[]const u8 = null,
    userprofile: ?[]const u8 = null,
    saw_access: bool = false,
    saw_secret: bool = false,
    saw_token: bool = false,

    const Self = @This();

    fn get(ctx: ?*anyopaque, name: []const u8) ?[]const u8 {
        const self: *Self = @ptrCast(@alignCast(ctx.?));
        if (std.mem.eql(u8, name, "AWS_ACCESS_KEY_ID")) {
            self.saw_access = true;
            return self.access;
        }
        if (std.mem.eql(u8, name, "AWS_SECRET_ACCESS_KEY")) {
            self.saw_secret = true;
            return self.secret;
        }
        if (std.mem.eql(u8, name, "AWS_SESSION_TOKEN")) {
            self.saw_token = true;
            return self.token;
        }
        if (std.mem.eql(u8, name, "AWS_PROFILE")) return self.profile;
        if (std.mem.eql(u8, name, "AWS_SHARED_CREDENTIALS_FILE")) return self.shared;
        if (std.mem.eql(u8, name, "HOME")) return self.home;
        if (std.mem.eql(u8, name, "USERPROFILE")) return self.userprofile;
        return null;
    }

    fn env(self: *Self) Env {
        return .{ .get = get, .ctx = self };
    }
};

var read_called = false;
var read_path_buf: [256]u8 = undefined;
var read_path_len: usize = 0;
var read_text: ?[]const u8 = null;

fn recordPath(path: []const u8) void {
    read_path_len = @min(path.len, read_path_buf.len);
    @memcpy(read_path_buf[0..read_path_len], path[0..read_path_len]);
}

fn fakeRead(a: Allocator, path: []const u8) ?[]u8 {
    read_called = true;
    recordPath(path);
    const text = read_text orelse return null;
    return a.dupe(u8, text) catch null;
}

fn expectCreds(c: Creds, access: []const u8, secret: []const u8, token: []const u8) !void {
    try testing.expectEqualStrings(access, c.access_key);
    try testing.expectEqualStrings(secret, c.secret_key);
    try testing.expectEqualStrings(token, c.token);
}

test "parseFile reads the default and dev profiles" {
    const a = testing.allocator;
    var def = (try parseFile(a, sample, "default")).?;
    defer def.wipe(a);
    try expectCreds(def, "AKIDEXAMPLE", "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY", "");
    var dev = (try parseFile(a, sample, "dev")).?;
    defer dev.wipe(a);
    try expectCreds(dev, "AKID2", "S2", "T2");
    try testing.expect(try parseFile(a, sample, "nope") == null);
}

test "parseFile accepts CRLF line ends" {
    const a = testing.allocator;
    var def = (try parseFile(a, sample_crlf, "default")).?;
    defer def.wipe(a);
    try expectCreds(def, "AKIDEXAMPLE", "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY", "");
    var dev = (try parseFile(a, sample_crlf, "dev")).?;
    defer dev.wipe(a);
    try expectCreds(dev, "AKID2", "S2", "T2");
}

test "parseFile reports a profile with one key" {
    const text = "[default]\naws_access_key_id = AKIDONLY\n";
    try testing.expectError(error.Incomplete, parseFile(testing.allocator, text, "default"));
}

test "fromEnv reads the variables" {
    const a = testing.allocator;
    var full = FakeEnv{ .access = "A", .secret = "S", .token = "T" };
    var creds = (try fromEnv(a, full.env())).?;
    defer creds.wipe(a);
    try expectCreds(creds, "A", "S", "T");

    var none = FakeEnv{};
    try testing.expect(try fromEnv(a, none.env()) == null);

    var half = FakeEnv{ .access = "A" };
    try testing.expectError(error.Incomplete, fromEnv(a, half.env()));

    var secret_only = FakeEnv{ .secret = "S" };
    try testing.expectError(error.Incomplete, fromEnv(a, secret_only.env()));
}

test "load prefers the environment and does not read the file" {
    const a = testing.allocator;
    var fe = FakeEnv{ .access = "ENVA", .secret = "ENVS", .token = "ENVT", .home = "/h" };
    read_called = false;
    read_text = sample;
    var msg: std.ArrayList(u8) = .empty;
    defer msg.deinit(a);
    var creds = try load(a, &.{ .env, .file }, "", fe.env(), fakeRead, &msg);
    defer creds.wipe(a);
    try expectCreds(creds, "ENVA", "ENVS", "ENVT");
    try testing.expect(!read_called);
}

fn testLoadFromHome(a: Allocator, read: *const fn (Allocator, []const u8) ?[]u8) !void {
    var fe = FakeEnv{ .home = "/h" };
    read_called = false;
    read_text = sample;
    var msg: std.ArrayList(u8) = .empty;
    defer msg.deinit(a);
    var creds = try load(a, &.{ .env, .file }, "", fe.env(), read, &msg);
    defer creds.wipe(a);
    try expectCreds(creds, "AKIDEXAMPLE", "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY", "");
    try testing.expectEqualStrings("/h/.aws/credentials", read_path_buf[0..read_path_len]);
}

test "load uses the file after an empty environment" {
    try testLoadFromHome(testing.allocator, fakeRead);
}

test "load uses AWS_SHARED_CREDENTIALS_FILE" {
    const a = testing.allocator;
    var fe = FakeEnv{ .home = "/h", .shared = "/s/creds" };
    read_called = false;
    read_text = sample;
    var msg: std.ArrayList(u8) = .empty;
    defer msg.deinit(a);
    var creds = try load(a, &.{ .env, .file }, "", fe.env(), fakeRead, &msg);
    defer creds.wipe(a);
    try expectCreds(creds, "AKIDEXAMPLE", "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY", "");
    try testing.expectEqualStrings("/s/creds", read_path_buf[0..read_path_len]);
}

test "load reports the sources when no credentials exist" {
    const a = testing.allocator;
    var fe = FakeEnv{ .home = "/h" };
    read_text = "[other]\naws_access_key_id = OTHERACCESS\naws_secret_access_key = OTHERSECRET\n";
    var msg: std.ArrayList(u8) = .empty;
    defer msg.deinit(a);
    try testing.expectError(error.NoCredentials, load(a, &.{ .env, .file }, "", fe.env(), fakeRead, &msg));
    try testing.expectEqualStrings(
        "no AWS credentials: the environment has no AWS_ACCESS_KEY_ID; /h/.aws/credentials has no profile [default]",
        msg.items,
    );
    try testing.expect(std.mem.indexOf(u8, msg.items, "OTHERACCESS") == null);
    try testing.expect(std.mem.indexOf(u8, msg.items, "OTHERSECRET") == null);
}

test "an incomplete file stops the search" {
    const a = testing.allocator;
    var fe = FakeEnv{ .home = "/h", .access = "ENVA", .secret = "ENVS" };
    read_text = "[default]\naws_access_key_id = FILEACCESS\n";
    var msg: std.ArrayList(u8) = .empty;
    defer msg.deinit(a);
    try testing.expectError(error.NoCredentials, load(a, &.{ .file, .env }, "", fe.env(), fakeRead, &msg));
    try testing.expect(std.mem.indexOf(u8, msg.items, "has an incomplete profile [default]") != null);
    try testing.expect(!fe.saw_access);
    try testing.expect(!fe.saw_secret);
    try testing.expect(std.mem.indexOf(u8, msg.items, "FILEACCESS") == null);
    try testing.expect(std.mem.indexOf(u8, msg.items, "ENVA") == null);
    try testing.expect(std.mem.indexOf(u8, msg.items, "ENVS") == null);
}

const RecordingAllocator = struct {
    backing: Allocator,
    chunks: [8][64]u8 = undefined,
    lens: [8]usize = [_]usize{ 0, 0, 0, 0, 0, 0, 0, 0 },
    count: usize = 0,

    const Self = @This();

    fn allocator(self: *Self) Allocator {
        return .{ .ptr = self, .vtable = &vtable };
    }

    const vtable = Allocator.VTable{
        .alloc = alloc,
        .resize = resize,
        .remap = remap,
        .free = free,
    };

    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ra: usize) ?[*]u8 {
        const self: *Self = @ptrCast(@alignCast(ctx));
        return self.backing.rawAlloc(len, alignment, ra);
    }

    fn resize(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ra: usize) bool {
        const self: *Self = @ptrCast(@alignCast(ctx));
        return self.backing.rawResize(memory, alignment, new_len, ra);
    }

    fn remap(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ra: usize) ?[*]u8 {
        const self: *Self = @ptrCast(@alignCast(ctx));
        return self.backing.rawRemap(memory, alignment, new_len, ra);
    }

    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ra: usize) void {
        const self: *Self = @ptrCast(@alignCast(ctx));
        if (self.count < self.chunks.len) {
            self.lens[self.count] = memory.len;
            const n = @min(memory.len, self.chunks[0].len);
            @memcpy(self.chunks[self.count][0..n], memory[0..n]);
        }
        self.count += 1;
        self.backing.rawFree(memory, alignment, ra);
    }
};

test "wipe zeros each buffer before the free" {
    var rec = RecordingAllocator{ .backing = testing.allocator };
    const a = rec.allocator();
    var creds = (try parseFile(a, sample, "dev")).?;
    creds.wipe(a);
    try testing.expectEqual(@as(usize, 3), rec.count);
    for (0..rec.count) |i| {
        try testing.expect(rec.lens[i] > 0);
        for (rec.chunks[i][0..rec.lens[i]]) |b| try testing.expectEqual(@as(u8, 0), b);
    }
}

var static_text_buf: [sample.len]u8 = undefined;

fn staticRead(a: Allocator, path: []const u8) ?[]u8 {
    _ = a;
    read_called = true;
    recordPath(path);
    @memcpy(static_text_buf[0..sample.len], sample);
    return static_text_buf[0..sample.len];
}

const StaticFreeAllocator = struct {
    backing: Allocator,
    static_ptr: [*]u8,

    const Self = @This();

    fn allocator(self: *Self) Allocator {
        return .{ .ptr = self, .vtable = &vtable };
    }

    const vtable = Allocator.VTable{
        .alloc = alloc,
        .resize = resize,
        .remap = remap,
        .free = free,
    };

    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ra: usize) ?[*]u8 {
        const self: *Self = @ptrCast(@alignCast(ctx));
        return self.backing.rawAlloc(len, alignment, ra);
    }

    fn resize(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ra: usize) bool {
        const self: *Self = @ptrCast(@alignCast(ctx));
        return self.backing.rawResize(memory, alignment, new_len, ra);
    }

    fn remap(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ra: usize) ?[*]u8 {
        const self: *Self = @ptrCast(@alignCast(ctx));
        return self.backing.rawRemap(memory, alignment, new_len, ra);
    }

    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ra: usize) void {
        const self: *Self = @ptrCast(@alignCast(ctx));
        if (memory.ptr == self.static_ptr) return;
        self.backing.rawFree(memory, alignment, ra);
    }
};

fn testLoadFromHomeNoAlloc(a: Allocator) !void {
    var ignore = StaticFreeAllocator{ .backing = a, .static_ptr = &static_text_buf };
    try testLoadFromHome(ignore.allocator(), staticRead);
}

test "checkAllAllocationFailures on the file load" {
    try testing.checkAllAllocationFailures(testing.allocator, testLoadFromHomeNoAlloc, .{});
}

test "an incomplete environment stops the search" {
    const a = testing.allocator;
    var fe = FakeEnv{ .home = "/h", .access = "ENVA" };
    read_called = false;
    read_text = sample;
    var msg: std.ArrayList(u8) = .empty;
    defer msg.deinit(a);
    try testing.expectError(error.NoCredentials, load(a, &.{ .env, .file }, "", fe.env(), fakeRead, &msg));
    try testing.expectEqualStrings("no AWS credentials: the environment has an incomplete key", msg.items);
    try testing.expect(!read_called);
}

test "load with no home folder and a profile name" {
    const a = testing.allocator;
    var fe = FakeEnv{ .profile = "envprof" };
    read_called = false;
    var msg: std.ArrayList(u8) = .empty;
    defer msg.deinit(a);
    try testing.expectError(error.NoCredentials, load(a, &.{.file}, "", fe.env(), fakeRead, &msg));
    try testing.expectEqualStrings("no AWS credentials: HOME/.aws/credentials cannot be read", msg.items);
    try testing.expect(!read_called);

    fe.home = "/h";
    read_text = sample;
    msg.clearRetainingCapacity();
    var creds = try load(a, &.{.file}, "dev", fe.env(), fakeRead, &msg);
    defer creds.wipe(a);
    try expectCreds(creds, "AKID2", "S2", "T2");
    try testing.expectEqual(@as(usize, 0), msg.items.len);
}

test "load zeros the text of the file before the free" {
    var rec = RecordingAllocator{ .backing = testing.allocator };
    const a = rec.allocator();
    var fe = FakeEnv{ .home = "/h" };
    read_text = "[default]\naws_access_key_id = A\naws_secret_access_key = S\n";
    var msg: std.ArrayList(u8) = .empty;
    defer msg.deinit(testing.allocator);
    var creds = try load(a, &.{.file}, "", fe.env(), fakeRead, &msg);
    const freed_before_wipe = rec.count;
    creds.wipe(a);
    try testing.expect(freed_before_wipe >= 1);
    // The first free of the file source is the path, then the file text.
    var saw_text = false;
    for (0..@min(rec.count, rec.chunks.len)) |i| {
        if (rec.lens[i] == read_text.?.len) {
            saw_text = true;
            for (rec.chunks[i][0..rec.lens[i]]) |b| try testing.expectEqual(@as(u8, 0), b);
        }
    }
    try testing.expect(saw_text);
}
