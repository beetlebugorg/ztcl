//! Tests of `ztcl::linux::dbus` (linux.zig, dbus_linux.zig): the
//! capability is off by default, a message of the bus is checked, and
//! calls on a private `dbus-daemon` when the program is on the host.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const tcl = @import("ztcl.zig");
const cap = tcl.interp.Capability;
const t = std.testing;
const ev = @import("testkit.zig").eval;
const on = builtin.os.tag == .linux;
const bus = if (on) @import("dbus_linux.zig") else struct {};

/// Starts a private `dbus-daemon`, and returns its address and its process
/// ID on two lines. The bus has no service files. With the ones of the
/// computer (`--session`), a call to a name with no owner starts the
/// installed service, such as the portal of the desktop, and then the
/// service has the name that a test needs for its fake.
fn startBus(it: *tcl.Interp) ![]const u8 {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(t.io, .{ .sub_path = "bus.conf", .data =
        \\<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN" "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
        \\<busconfig>
        \\  <type>session</type>
        \\  <listen>unix:tmpdir=/tmp</listen>
        \\  <auth>EXTERNAL</auth>
        \\  <policy context="default">
        \\    <allow send_destination="*" eavesdrop="true"/>
        \\    <allow eavesdrop="true"/>
        \\    <allow own="*"/>
        \\  </policy>
        \\</busconfig>
        \\
    });
    const script = try std.fmt.allocPrint(it.alloc(), "exec /usr/bin/dbus-daemon --config-file=.zig-cache/tmp/{s}/bus.conf --print-address --fork --print-pid", .{tmp.sub_path});
    return ev(it, script);
}

test "ztcl::linux is absent by default and comes with the capability linux" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try t.expectEqualStrings("", try ev(&it, "info commands ztcl::linux::*"));
    try it.allow(@backingInt(cap.linux));
    try t.expectEqualStrings("::ztcl::linux::dbus ::ztcl::linux::screenshot ::ztcl::linux::settings", try ev(&it, "lsort [info commands ztcl::linux::*]"));
    // A child gets it only from a parent that has it.
    try it.allow(@backingInt(cap.interp));
    try t.expectEqualStrings("{} 3", try ev(&it, "list [interp eval [interp create -safe] {info commands ztcl::linux::*}] [llength [interp eval [interp create] {info commands ztcl::linux::*}]]"));
}

test "dbus: a message of the bus is checked before it is read" {
    if (!on) return error.SkipZigTest;
    const linux = std.os.linux;
    const cases = [_]struct { []const u8, anyerror }{
        // Big endian.
        .{ "B\x02\x00\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00", error.BadMessage },
        // A body longer than the limit.
        .{ "l\x02\x00\x01\xff\xff\xff\x7f\x01\x00\x00\x00\x00\x00\x00\x00", error.TooLong },
        // A field array that ends early, then the end of the stream.
        .{ "l\x02\x00\x01\x00\x00\x00\x00\x01\x00\x00\x00\x08\x00\x00\x00\x05", error.Closed },
        // A field with a string past the end of the array.
        .{ "l\x02\x00\x01\x00\x00\x00\x00\x01\x00\x00\x00\x08\x00\x00\x00\x02\x01s\x00\x09\x00\x00\x00", error.Truncated },
    };
    for (cases) |cs| {
        var fds: [2]i32 = undefined;
        try t.expect(linux.errno(linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0, &fds)) == .SUCCESS);
        defer _ = linux.close(fds[1]);
        _ = linux.write(fds[1], cs[0].ptr, cs[0].len);
        _ = linux.shutdown(fds[1], linux.SHUT.WR);
        var c: bus.Conn = .{ .fd = fds[0], .deadline = bus.deadlineIn(2000) };
        defer c.close(t.allocator);
        try t.expectError(cs[1], bus.read(&c, t.allocator));
    }
}

test "dbus: the address of the session bus" {
    if (!on) return error.SkipZigTest;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("unix:path=/x", (try bus.sessionAddress(a, &.{ "XDG_RUNTIME_DIR=/r", "DBUS_SESSION_BUS_ADDRESS=unix:path=/x" })).?);
    try t.expectEqualStrings("unix:path=/r/bus", (try bus.sessionAddress(a, &.{"XDG_RUNTIME_DIR=/r"})).?);
    try t.expect((try bus.sessionAddress(a, &.{"HOME=/h"})) == null);
}

test "dbus: a send after the deadline goes out when the socket has room" {
    if (!on) return error.SkipZigTest;
    const linux = std.os.linux;
    var fds: [2]i32 = undefined;
    try t.expectEqual(@as(usize, 0), linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM, 0, &fds));
    defer _ = linux.close(fds[1]);
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    // A read used up the deadline: the reply still goes out.
    var c: bus.Conn = .{ .fd = fds[0], .deadline = bus.deadlineIn(0) - 1 };
    defer c.close(it.alloc());
    _ = try bus.send(&it, &c, .{ .kind = .signal, .path = "/a", .interface = "a.b", .member = "C" }, &.{});
    var b: [256]u8 = undefined;
    try t.expect(linux.read(fds[1], &b, b.len) > 0);
}

test "ztcl::linux::dbus call on a private bus" {
    if (!on) return error.SkipZigTest;
    const daemon = "/usr/bin/dbus-daemon";
    std.Io.Dir.cwd().access(t.io, daemon, .{}) catch return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(cap.linux) | @backingInt(cap.exec) | @backingInt(cap.channels));
    const out = try startBus(&it);
    var lines = std.mem.tokenizeScalar(u8, out, '\n');
    const address = lines.next() orelse return error.SkipZigTest;
    const pid = try std.fmt.parseInt(i32, std.mem.trim(u8, lines.next() orelse return error.SkipZigTest, " "), 10);
    defer _ = std.os.linux.kill(pid, std.os.linux.SIG.TERM);
    it.hosts.dbus_session = try it.alloc().dupe(u8, address);
    try t.expectEqualStrings("org.freedesktop.DBus", try ev(&it,
        \\ztcl::linux::dbus call org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus GetNameOwner -signature s org.freedesktop.DBus
    ));
    // Only the bus itself: no call can start a service of the computer.
    try t.expectEqualStrings("org.freedesktop.DBus", try ev(&it,
        \\ztcl::linux::dbus call org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus ListActivatableNames
    ));
    // A reply with a list, and a call with a time limit.
    try t.expectEqualStrings("1", try ev(&it,
        \\expr {"org.freedesktop.DBus" in [lindex [ztcl::linux::dbus call -timeout 2000 org.freedesktop.DBus / org.freedesktop.DBus ListNames] 0]}
    ));
    // An error reply: the name in the error code.
    try t.expectEqualStrings("1 {DBUS org.freedesktop.DBus.Error.NameHasNoOwner}", try ev(&it,
        \\list [catch {ztcl::linux::dbus call org.freedesktop.DBus / org.freedesktop.DBus GetNameOwner -signature s no.such.name} m o] [dict get $o -errorcode]
    ));
    try t.expectEqualStrings("1 {wrong # args: should be \"ztcl::linux::dbus call ?-system? ?-timeout MS? dest path interface method ?-signature SIG? ?arg ...?\"}", try ev(&it,
        \\list [catch {ztcl::linux::dbus call a b c} m] $m
    ));
}

test "linux: the path of a portal request and of a file URI" {
    const linux = @import("linux.zig");
    const a = t.allocator;
    const p = try linux.requestPath(a, ":1.42", "ztcl0");
    defer a.free(p);
    try t.expectEqualStrings("/org/freedesktop/portal/desktop/request/1_42/ztcl0", p);
    var arena: std.heap.ArenaAllocator = .init(a);
    defer arena.deinit();
    try t.expectEqualStrings("/tmp/a b%.png", try linux.uriPath(arena.allocator(), "file:///tmp/a%20b%.png"));
}

/// A fake portal on a private bus: it answers `Settings.ReadOne` (or
/// only `Read` with `old`) and `Screenshot`, whose `Response` gives
/// `code` and a file URI.
const FakePortal = struct {
    address: []const u8,
    old: bool = false,
    code: u32 = 0,
    ready: std.atomic.Value(bool) = .init(false),
    failed: bool = false,

    fn run(f: *FakePortal) void {
        f.serve() catch {
            f.failed = true;
            f.ready.store(true, .release);
        };
    }

    fn serve(f: *FakePortal) !void {
        var it: tcl.Interp = undefined;
        try it.init(std.heap.page_allocator);
        defer it.deinit();
        var c = try bus.connect(&it, f.address, bus.deadlineIn(10_000));
        defer c.close(it.alloc());
        const owner = try bus.call(&it, &c, .{ .dest = "org.freedesktop.DBus", .path = "/org/freedesktop/DBus", .interface = "org.freedesktop.DBus", .member = "RequestName", .signature = "su" }, &.{ .{ .str = "org.freedesktop.portal.Desktop" }, .{ .int = 4 } });
        if (owner.kind == .err) return error.NoName;
        f.ready.store(true, .release);
        var served: u32 = 0;
        while (served < 2) {
            const m = try bus.read(&c, it.alloc());
            if (m.kind != .call) continue;
            served += 1;
            const back: bus.Out = .{ .kind = .reply, .dest = m.sender, .reply_serial = m.serial };
            if (std.mem.eql(u8, m.member, "ReadOne") and !f.old) {
                var o = back;
                o.signature = "v";
                _ = try bus.send(&it, &c, o, &.{.{ .str = "u 1" }});
            } else if (std.mem.eql(u8, m.member, "Read")) {
                var o = back;
                o.signature = "v";
                _ = try bus.send(&it, &c, o, &.{.{ .str = "v {u 2}" }});
            } else if (std.mem.eql(u8, m.member, "Screenshot")) {
                // The token is the second value of the options.
                const body = try it.list(try bus.bodyList(&it, &m));
                const opts = try it.list(body[1]);
                var token: []const u8 = "";
                var k: usize = 0;
                while (k + 1 < opts.len) : (k += 2) {
                    if (std.mem.eql(u8, try it.str(opts[k]), "handle_token")) token = try it.str((try it.list(opts[k + 1]))[1]);
                }
                const path = try @import("linux.zig").requestPath(it.alloc(), m.sender, token);
                var o = back;
                o.signature = "o";
                _ = try bus.send(&it, &c, o, &.{.{ .str = path }});
                const results = try std.fmt.allocPrint(it.alloc(), "{d} {{uri {{s file:///tmp/shot%201.png}}}}", .{f.code});
                _ = try bus.send(&it, &c, .{ .kind = .signal, .dest = m.sender, .path = path, .interface = "org.freedesktop.portal.Request", .member = "Response", .signature = "ua{sv}" }, try it.list(.{ .str = results }));
            } else {
                var o = back;
                o.kind = .err;
                o.error_name = "org.freedesktop.DBus.Error.UnknownMethod";
                o.signature = "s";
                _ = try bus.send(&it, &c, o, &.{.{ .str = "no such method" }});
                served -= 1;
            }
        }
    }
};

test "ztcl::linux::settings and screenshot on a fake portal" {
    if (!on) return error.SkipZigTest;
    const daemon = "/usr/bin/dbus-daemon";
    std.Io.Dir.cwd().access(t.io, daemon, .{}) catch return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(cap.linux) | @backingInt(cap.exec) | @backingInt(cap.channels));
    const out = try startBus(&it);
    var lines = std.mem.tokenizeScalar(u8, out, '\n');
    const address = lines.next() orelse return error.SkipZigTest;
    const pid = try std.fmt.parseInt(i32, std.mem.trim(u8, lines.next() orelse return error.SkipZigTest, " "), 10);
    defer _ = std.os.linux.kill(pid, std.os.linux.SIG.TERM);
    it.hosts.dbus_session = try it.alloc().dupe(u8, address);
    for ([_]bool{ false, true }) |old| {
        var f: FakePortal = .{ .address = address, .old = old, .code = if (old) 1 else 0 };
        const th = try std.Thread.spawn(.{}, FakePortal.run, .{&f});
        defer th.join();
        while (!f.ready.load(.acquire)) std.Thread.yield() catch {};
        try t.expect(!f.failed);
        // ReadOne gives a variant; Read of an old portal a variant in a
        // variant. The result is the value.
        try t.expectEqualStrings(if (old) "2" else "1", try ev(&it, "ztcl::linux::settings read -timeout 3000 org.freedesktop.appearance color-scheme"));
        if (old) {
            try t.expectEqualStrings("1 {DBUS CANCELED}", try ev(&it, "list [catch {ztcl::linux::screenshot -timeout 3000} m o] [dict get $o -errorcode]"));
        } else {
            try t.expectEqualStrings("/tmp/shot 1.png", try ev(&it, "ztcl::linux::screenshot -interactive -timeout 3000"));
        }
    }
}

/// A notification server of freedesktop on a private bus: it answers
/// GetCapabilities, with `body-markup` when `markup` is set, and keeps
/// the summary and the body of one Notify.
const FakeNotifier = struct {
    address: []const u8,
    markup: bool,
    ready: std.atomic.Value(bool) = .init(false),
    failed: bool = false,
    summary: [64]u8 = undefined,
    summary_len: usize = 0,
    body: [64]u8 = undefined,
    body_len: usize = 0,

    fn run(f: *FakeNotifier) void {
        f.serve() catch {
            f.failed = true;
            f.ready.store(true, .release);
        };
    }

    fn serve(f: *FakeNotifier) !void {
        var it: tcl.Interp = undefined;
        try it.init(std.heap.page_allocator);
        defer it.deinit();
        var c = try bus.connect(&it, f.address, bus.deadlineIn(10_000));
        defer c.close(it.alloc());
        const owner = try bus.call(&it, &c, .{ .dest = "org.freedesktop.DBus", .path = "/org/freedesktop/DBus", .interface = "org.freedesktop.DBus", .member = "RequestName", .signature = "su" }, &.{ .{ .str = "org.freedesktop.Notifications" }, .{ .int = 4 } });
        if (owner.kind == .err) return error.NoName;
        f.ready.store(true, .release);
        while (true) {
            const m = try bus.read(&c, it.alloc());
            if (m.kind != .call) continue;
            var o: bus.Out = .{ .kind = .reply, .dest = m.sender, .reply_serial = m.serial };
            if (std.mem.eql(u8, m.member, "GetCapabilities")) {
                o.signature = "as";
                _ = try bus.send(&it, &c, o, &.{.{ .str = if (f.markup) "actions body body-markup" else "body" }});
            } else if (std.mem.eql(u8, m.member, "Notify")) {
                const body = try it.list(try bus.bodyList(&it, &m));
                const s = try it.str(body[3]);
                const b = try it.str(body[4]);
                @memcpy(f.summary[0..s.len], s);
                f.summary_len = s.len;
                @memcpy(f.body[0..b.len], b);
                f.body_len = b.len;
                o.signature = "u";
                _ = try bus.send(&it, &c, o, &.{.{ .int = 7 }});
                return;
            }
        }
    }
};

test "ztcl::notify on a fake notification server of freedesktop" {
    if (!on) return error.SkipZigTest;
    const daemon = "/usr/bin/dbus-daemon";
    std.Io.Dir.cwd().access(t.io, daemon, .{}) catch return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(cap.notify) | @backingInt(cap.exec) | @backingInt(cap.channels));
    // No bus.
    it.hosts.dbus_session = "unix:path=/nonexistent/ztcl-bus";
    try t.expectEqualStrings("ZTCL NOTIFY UNAVAILABLE", try ev(&it, "catch {ztcl::notify a}; set ::errorCode"));
    const out = try startBus(&it);
    var lines = std.mem.tokenizeScalar(u8, out, '\n');
    const address = lines.next() orelse return error.SkipZigTest;
    const pid = try std.fmt.parseInt(i32, std.mem.trim(u8, lines.next() orelse return error.SkipZigTest, " "), 10);
    defer _ = std.os.linux.kill(pid, std.os.linux.SIG.TERM);
    it.hosts.dbus_session = try it.alloc().dupe(u8, address);
    // A bus with no notification service.
    try t.expectEqualStrings("ZTCL NOTIFY UNAVAILABLE", try ev(&it, "catch {ztcl::notify a}; set ::errorCode"));
    for ([_]bool{ false, true }) |markup| {
        var f: FakeNotifier = .{ .address = address, .markup = markup };
        const th = try std.Thread.spawn(.{}, FakeNotifier.run, .{&f});
        while (!f.ready.load(.acquire)) std.Thread.yield() catch {};
        try t.expect(!f.failed);
        const r = ev(&it, "ztcl::notify Build -subtitle {a & b} -body {<pass>}");
        th.join();
        try t.expectEqualStrings("", try r);
        try t.expect(!f.failed);
        try t.expectEqualStrings("Build", f.summary[0..f.summary_len]);
        try t.expectEqualStrings(if (markup) "a &amp; b\n&lt;pass&gt;" else "a & b\n<pass>", f.body[0..f.body_len]);
    }
}

/// The OpenURI portal on a private bus: it keeps the method, the
/// signature, and the second value of each call, and answers with a
/// request object, or with an error when `fail` is set.
const FakeOpenPortal = struct {
    address: []const u8,
    calls: u32,
    fail: bool = false,
    ready: std.atomic.Value(bool) = .init(false),
    failed: bool = false,
    log: [256]u8 = undefined,
    log_len: usize = 0,

    fn run(f: *FakeOpenPortal) void {
        f.serve() catch {
            f.failed = true;
            f.ready.store(true, .release);
        };
    }

    fn serve(f: *FakeOpenPortal) !void {
        var it: tcl.Interp = undefined;
        try it.init(std.heap.page_allocator);
        defer it.deinit();
        var c = try bus.connect(&it, f.address, bus.deadlineIn(10_000));
        defer c.close(it.alloc());
        const owner = try bus.call(&it, &c, .{ .dest = "org.freedesktop.DBus", .path = "/org/freedesktop/DBus", .interface = "org.freedesktop.DBus", .member = "RequestName", .signature = "su" }, &.{ .{ .str = "org.freedesktop.portal.Desktop" }, .{ .int = 4 } });
        if (owner.kind == .err) return error.NoName;
        f.ready.store(true, .release);
        var served: u32 = 0;
        while (served < f.calls) {
            const m = try bus.read(&c, it.alloc());
            if (m.kind != .call) continue;
            served += 1;
            const body = try it.list(try bus.bodyList(&it, &m));
            const line = try std.fmt.allocPrint(it.alloc(), "{s} {s} {s};", .{ m.member, m.signature, try it.str(body[1]) });
            @memcpy(f.log[f.log_len..][0..line.len], line);
            f.log_len += line.len;
            var o: bus.Out = .{ .kind = .reply, .dest = m.sender, .reply_serial = m.serial };
            if (f.fail) {
                o.kind = .err;
                o.error_name = "org.freedesktop.portal.Error.NotAllowed";
                o.signature = "s";
                _ = try bus.send(&it, &c, o, &.{.{ .str = "not allowed" }});
            } else {
                o.signature = "o";
                _ = try bus.send(&it, &c, o, &.{.{ .str = "/org/freedesktop/portal/desktop/request/1_1/t" }});
            }
        }
    }
};

test "ztcl::open on a fake OpenURI portal: a URL, and a file as a descriptor" {
    if (!on) return error.SkipZigTest;
    const daemon = "/usr/bin/dbus-daemon";
    std.Io.Dir.cwd().access(t.io, daemon, .{}) catch return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(cap.launch) | @backingInt(cap.exec) | @backingInt(cap.channels) | @backingInt(cap.file));
    try tcl.fsroot.setHost(&it);
    const out = try startBus(&it);
    var lines = std.mem.tokenizeScalar(u8, out, '\n');
    const address = lines.next() orelse return error.SkipZigTest;
    const pid = try std.fmt.parseInt(i32, std.mem.trim(u8, lines.next() orelse return error.SkipZigTest, " "), 10);
    defer _ = std.os.linux.kill(pid, std.os.linux.SIG.TERM);
    it.hosts.dbus_session = try it.alloc().dupe(u8, address);
    _ = try ev(&it,
        \\set d [file join [pwd] .zig-cache ztcl-open-portal]
        \\file delete -force $d
        \\file mkdir $d
        \\close [open $d/a.txt w]
    );
    defer _ = ev(&it, "file delete -force $d") catch {};
    // No portal and no xdg-open: the bus has no owner of the name.
    if (std.Io.Dir.cwd().access(t.io, "/usr/bin/xdg-open", .{})) |_| {} else |_| {
        try t.expectEqualStrings("ZTCL OPEN UNAVAILABLE", try ev(&it, "catch {ztcl::open https://example.com/}; set ::errorCode"));
    }
    for ([_]bool{ false, true }) |fail| {
        var f: FakeOpenPortal = .{ .address = address, .calls = 2, .fail = fail };
        const th = try std.Thread.spawn(.{}, FakeOpenPortal.run, .{&f});
        while (!f.ready.load(.acquire)) std.Thread.yield() catch {};
        const r = ev(&it, "list [catch {ztcl::open https://example.com/a?b=1}] [catch {ztcl::open $d/a.txt}]");
        th.join();
        try t.expect(!f.failed);
        try t.expectEqualStrings(if (fail) "1 1" else "0 0", try r);
        // The file goes as the descriptor of index 0, not as a path.
        try t.expectEqualStrings("OpenURI ssa{sv} https://example.com/a?b=1;OpenFile sha{sv} 0;", f.log[0..f.log_len]);
    }
    try t.expectEqualStrings("ZTCL OPEN FAILED", try ev(&it, "set ::errorCode"));
}

/// The manager of systemd on a private bus: ListUnits gives two units.
const FakeSystemd = struct {
    address: []const u8,
    ready: std.atomic.Value(bool) = .init(false),
    failed: bool = false,

    fn run(f: *FakeSystemd) void {
        f.serve() catch {
            f.failed = true;
            f.ready.store(true, .release);
        };
    }

    fn serve(f: *FakeSystemd) !void {
        var it: tcl.Interp = undefined;
        try it.init(std.heap.page_allocator);
        defer it.deinit();
        var c = try bus.connect(&it, f.address, bus.deadlineIn(10_000));
        defer c.close(it.alloc());
        const owner = try bus.call(&it, &c, .{ .dest = "org.freedesktop.DBus", .path = "/org/freedesktop/DBus", .interface = "org.freedesktop.DBus", .member = "RequestName", .signature = "su" }, &.{ .{ .str = "org.freedesktop.systemd1" }, .{ .int = 4 } });
        if (owner.kind == .err) return error.NoName;
        f.ready.store(true, .release);
        while (true) {
            const m = try bus.read(&c, it.alloc());
            if (m.kind != .call or !std.mem.eql(u8, m.member, "ListUnits")) continue;
            const o: bus.Out = .{ .kind = .reply, .dest = m.sender, .reply_serial = m.serial, .signature = "a(ssssssouso)" };
            _ = try bus.send(&it, &c, o, &.{.{ .str = "{web.service {The web} loaded active running {} /org/freedesktop/systemd1/unit/web 0 {} /} {db.service {The db} loaded failed failed {} /org/freedesktop/systemd1/unit/db 0 {} /}" }});
            return;
        }
    }
};

test "ztcl::sysinfo: the states of the systemd units from ListUnits" {
    if (!on) return error.SkipZigTest;
    const daemon = "/usr/bin/dbus-daemon";
    std.Io.Dir.cwd().access(t.io, daemon, .{}) catch return error.SkipZigTest;
    const si = @import("sysinfo.zig");
    const sl = @import("sysinfo_linux.zig");
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(cap.exec) | @backingInt(cap.channels));
    const a = it.alloc();
    var x: si.Ctx = .{ .it = &it, .a = a, .opts = .{}, .out = .init(a), .missing = .init(a) };
    // No bus: the reason goes to missing.
    try t.expect(try sl.unitStates(&x, "unix:path=/nonexistent/ztcl-bus") == null);
    const out = try startBus(&it);
    var lines = std.mem.tokenizeScalar(u8, out, '\n');
    const address = lines.next() orelse return error.SkipZigTest;
    const pid = try std.fmt.parseInt(i32, std.mem.trim(u8, lines.next() orelse return error.SkipZigTest, " "), 10);
    defer _ = std.os.linux.kill(pid, std.os.linux.SIG.TERM);
    // A bus with no systemd.
    try t.expect(try sl.unitStates(&x, address) == null);
    try t.expectEqualStrings("units.state {no D-Bus system bus: the state of a unit comes from systemd over D-Bus} units.state {no systemd on the D-Bus system bus}", try it.str(try x.missing.done()));
    var f: FakeSystemd = .{ .address = address };
    const th = try std.Thread.spawn(.{}, FakeSystemd.run, .{&f});
    while (!f.ready.load(.acquire)) std.Thread.yield() catch {};
    const r = sl.unitStates(&x, address);
    th.join();
    try t.expect(!f.failed);
    const st = (try r).?;
    try t.expectEqual(@as(usize, 2), st.count());
    const db = st.get("db.service").?.state;
    try t.expectEqualStrings("loaded failed failed", try std.mem.join(a, " ", &db));
    const web = st.get("web.service").?.state;
    try t.expectEqualStrings("loaded active running", try std.mem.join(a, " ", &web));
}

/// The Avahi daemon on a private bus: a browser that sends two ItemNew
/// and one ItemRemove after Start, and a ResolveService.
const FakeAvahi = struct {
    address: []const u8,
    ready: std.atomic.Value(bool) = .init(false),
    quit: std.atomic.Value(bool) = .init(false),
    failed: bool = false,

    fn run(f: *FakeAvahi) void {
        f.serve() catch {
            f.failed = true;
            f.ready.store(true, .release);
        };
    }

    fn serve(f: *FakeAvahi) !void {
        var it: tcl.Interp = undefined;
        try it.init(std.heap.page_allocator);
        defer it.deinit();
        var c = try bus.connect(&it, f.address, bus.deadlineIn(10_000));
        defer c.close(it.alloc());
        const owner = try bus.call(&it, &c, .{ .dest = "org.freedesktop.DBus", .path = "/org/freedesktop/DBus", .interface = "org.freedesktop.DBus", .member = "RequestName", .signature = "su" }, &.{ .{ .str = "org.freedesktop.Avahi" }, .{ .int = 4 } });
        if (owner.kind == .err) return error.NoName;
        f.ready.store(true, .release);
        const path = "/Client1/ServiceBrowser1";
        while (!f.quit.load(.acquire)) {
            c.deadline = bus.deadlineIn(100);
            const m = bus.read(&c, it.alloc()) catch |e| switch (e) {
                error.Timeout => continue,
                else => return e,
            };
            if (m.kind != .call) continue;
            var o: bus.Out = .{ .kind = .reply, .dest = m.sender, .reply_serial = m.serial };
            if (std.mem.eql(u8, m.member, "ServiceBrowserPrepare") and !std.mem.eql(u8, m.interface, "org.freedesktop.Avahi.Server2")) {
                // As the real daemon: the older interface has no such method.
                o.kind = .err;
                o.error_name = "org.freedesktop.DBus.Error.UnknownMethod";
                o.signature = "s";
                _ = try bus.send(&it, &c, o, &.{.{ .str = "no such method" }});
            } else if (std.mem.eql(u8, m.member, "ServiceBrowserPrepare")) {
                o.signature = "o";
                _ = try bus.send(&it, &c, o, &.{.{ .str = path }});
            } else if (std.mem.eql(u8, m.member, "Start")) {
                _ = try bus.send(&it, &c, o, &.{});
                const sig: bus.Out = .{ .kind = .signal, .dest = m.sender, .path = path, .interface = "org.freedesktop.Avahi.ServiceBrowser", .signature = "iisssu" };
                var add = sig;
                add.member = "ItemNew";
                var rm = sig;
                rm.member = "ItemRemove";
                _ = try bus.send(&it, &c, add, try it.list(.{ .str = "2 0 web _http._tcp local 0" }));
                _ = try bus.send(&it, &c, add, try it.list(.{ .str = "2 0 {Box two} _http._tcp local 0" }));
                _ = try bus.send(&it, &c, rm, try it.list(.{ .str = "2 0 web _http._tcp local 0" }));
            } else if (std.mem.eql(u8, m.member, "ResolveService")) {
                o.signature = "iissssisqaayu";
                _ = try bus.send(&it, &c, o, try it.list(.{ .str = "2 0 web _http._tcp local host.local 0 192.0.2.5 8080 {{112 61 49} {120}} 0" }));
            }
        }
    }
};

/// Takes `n` answers of the queue, at most 5 seconds, as one line each.
fn takeAnswers(q: *@import("services.zig").Queue, n: usize, got: *std.ArrayList(u8)) !void {
    var k: usize = 0;
    var tries: usize = 0;
    while (k < n) : (tries += 1) {
        if (tries > 500) return error.Timeout;
        const e = q.take() orelse {
            std.Io.sleep(t.io, .fromMilliseconds(10), .awake) catch {};
            continue;
        };
        defer q.done(e);
        try got.print(t.allocator, "{d} {s} {s} {s} {s} {s} {d} {d};", .{ e.handle, @tagName(e.kind), e.name, e.kind_name, e.domain, e.host, e.port, e.txt.len });
        k += 1;
    }
}

test "ztcl::device services on a fake Avahi daemon" {
    if (!on) return error.SkipZigTest;
    const daemon = "/usr/bin/dbus-daemon";
    std.Io.Dir.cwd().access(t.io, daemon, .{}) catch return error.SkipZigTest;
    const avahi = @import("dnssd_avahi.zig");
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(cap.exec) | @backingInt(cap.channels));
    const out = try startBus(&it);
    var lines = std.mem.tokenizeScalar(u8, out, '\n');
    const address = lines.next() orelse return error.SkipZigTest;
    const pid = try std.fmt.parseInt(i32, std.mem.trim(u8, lines.next() orelse return error.SkipZigTest, " "), 10);
    defer _ = std.os.linux.kill(pid, std.os.linux.SIG.TERM);
    const keep = avahi.address;
    defer avahi.address = keep;
    avahi.address = address;
    var q: @import("services.zig").Queue = .{};
    defer q.deinit();
    var got: std.ArrayList(u8) = .empty;
    defer got.deinit(t.allocator);
    // No daemon: the resolve ends with the reason.
    try t.expect(avahi.resolveFn(null, &q, 1, "web", "_http._tcp", "local"));
    try takeAnswers(&q, 1, &got);
    avahi.stopFn(null, 1);
    try t.expectEqualStrings("1 failed the Avahi daemon is not running    0 0;", got.items);
    got.clearRetainingCapacity();
    var f: FakeAvahi = .{ .address = address };
    const th = try std.Thread.spawn(.{}, FakeAvahi.run, .{&f});
    defer th.join();
    defer f.quit.store(true, .release);
    while (!f.ready.load(.acquire)) std.Thread.yield() catch {};
    try t.expect(!f.failed);
    try t.expect(avahi.browseFn(null, &q, 2, "_http._tcp", "local"));
    try takeAnswers(&q, 3, &got);
    avahi.stopFn(null, 2);
    try t.expectEqualStrings("2 found web _http._tcp local  0 0;2 found Box two _http._tcp local  0 0;2 lost web _http._tcp local  0 0;", got.items);
    got.clearRetainingCapacity();
    try t.expect(avahi.resolveFn(null, &q, 3, "web", "_http._tcp", "local"));
    try takeAnswers(&q, 1, &got);
    avahi.stopFn(null, 3);
    // The TXT record: 3 "p=1" 1 "x".
    try t.expectEqualStrings("3 resolved web   host.local 8080 6;", got.items);
    // A stop of a handle that is not there is no error.
    avahi.stopFn(null, 99);
}

test "dnssd_avahi: the TXT record of the aay of Avahi" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    const w = try @import("dnssd_avahi.zig").wire(&it, .{ .str = "{112 61 49} {} {120}" });
    try t.expectEqualSlices(u8, "\x03p=1\x00\x01x", w);
}
