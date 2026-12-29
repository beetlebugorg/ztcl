//! Tests of the built-in modules and packages: `ztcl::vt`, `ztcl::tls`,
//! http, idna, msgcat, and `ztcl::code`.
//!
//! A module with much to test has a file of its own.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");
const testkit = @import("testkit.zig");
const modules = @import("modules.zig");
const tmpFolder = testkit.tmpFolder;
const removeFolder = testkit.removeFolder;

test "ztcl::vt keeps a terminal state with no capability" {
    if (modules.find("ztcl::vt") == null) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.deny(@backingInt(tcl.interp.Capability.clock));
    try std.testing.expectEqual(@as(u64, 0), it.capabilities);
    try std.testing.expectEqualStrings("vt0 {[2;7R} {hello {red 中}} {6 1} 2", try it.str(try it.eval(
        \\package require ztcl::vt
        \\set t [ztcl::vt new -size {10 3}]
        \\ztcl::vt dirty $t
        \\set r [ztcl::vt feed $t "hello\r\n\x1b\[1;31mred\x1b\[0m \u4e2d\x1b\[6n"]
        \\list $t [string range $r 1 end] [ztcl::vt rows $t 0 1] [ztcl::vt cursor $t] [llength [ztcl::vt dirty $t]]
    )));
    try std.testing.expectEqualStrings("{r 1 1 {} bold} {中 2 {} {} {}} {{} 0 {} {} {}}", try it.str(try it.eval(
        \\set row [lindex [ztcl::vt cells $t 1] 0]
        \\list [lindex $row 0] {*}[lrange $row 4 5]
    )));
    try std.testing.expectEqualStrings("1 {4 2} 1", try it.str(try it.eval(
        \\ztcl::vt feed $t "a\r\nb\r\nc\r\n"
        \\ztcl::vt resize $t 4 2
        \\list [expr {[ztcl::vt scrollback $t] > 0}] [ztcl::vt size $t] [dict get [ztcl::vt modes $t] cursor_visible]
    )));
    // The interpreter frees a terminal that the script did not delete.
    _ = try it.eval("ztcl::vt new");
    try std.testing.expectEqualStrings("can not find terminal \"vt0\"", try it.str(try it.eval("ztcl::vt delete vt0; catch {ztcl::vt size vt0} m; set m")));
}

test "ztcl::vt checks the subcommand and the count before the handle (#713)" {
    if (modules.find("ztcl::vt") == null) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("package require ztcl::vt");
    const cases = [_][2][]const u8{
        .{ "ztcl::vt g vt0", "{unknown subcommand \"g\": must be new, feed, resize, size, cursor, modes, rows, cells, dirty, scrollback, title, bells, or delete} {TCL LOOKUP SUBCOMMAND g}" },
        .{ "ztcl::vt bogus", "{unknown subcommand \"bogus\": must be new, feed, resize, size, cursor, modes, rows, cells, dirty, scrollback, title, bells, or delete} {TCL LOOKUP SUBCOMMAND bogus}" },
        .{ "ztcl::vt size vt99 x", "{wrong # args: should be \"ztcl::vt size handle\"} {TCL WRONGARGS}" },
        .{ "ztcl::vt size", "{wrong # args: should be \"ztcl::vt size handle\"} {TCL WRONGARGS}" },
        .{ "ztcl::vt resize vt99 10", "{wrong # args: should be \"ztcl::vt resize handle cols rows\"} {TCL WRONGARGS}" },
        .{ "ztcl::vt rows vt99 0 1 2", "{wrong # args: should be \"ztcl::vt rows|cells handle ?first? ?last?\"} {TCL WRONGARGS}" },
        .{ "ztcl::vt rows vt99 0 1", "{can not find terminal \"vt99\"} {ZTCL VT HANDLE}" },
    };
    for (cases) |c| {
        const script = try std.fmt.allocPrint(it.alloc(), "catch {{{s}}} m o; list $m [dict get $o -errorcode]", .{c[0]});
        try std.testing.expectEqualStrings(c[1], try it.str(try it.eval(script)));
    }
}

test "a built-in module installs once and runs with the limits" {
    if (modules.find("ztcl::hello") == null) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try std.testing.expectEqualStrings("1.0 0.9 1 {hello, a}", try it.str(try it.eval(
        \\list [package require ztcl::hello] [package require hello] $::ztcl::hello::installs [hello a]
    )));
    // The full command sees the modules too.
    try it.allow(@backingInt(tcl.interp.Capability.package));
    try std.testing.expectEqualStrings("1.0 1", try it.str(try it.eval("list [package require ztcl::hello] $::ztcl::hello::installs")));
    // `package forget` hides a built-in name, as it does a script package.
    try std.testing.expectEqualStrings("0 1 1", try it.str(try it.eval("package forget ztcl::hello; list [expr {\"ztcl::hello\" in [package names]}] [expr {\"hello\" in [package names]}] [catch {package require ztcl::hello}]")));

    // The script of a module stops at the compute limit.
    var it2: tcl.Interp = undefined;
    try it2.init(std.testing.allocator);
    defer it2.deinit();
    it2.compute_limit = 3;
    try std.testing.expectError(error.TclError, it2.eval("package require ztcl::hello"));
    try std.testing.expect(it2.findCommand("ztcl::hello") == null);
}

test "a module that needs a capability gives an error" {
    if (modules.find("ztcl::hellonet") == null) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try std.testing.expectEqualStrings("1 {module \"ztcl::hellonet\" needs the capability socket} {ZT PACKAGE CAPABILITY socket}", try it.str(try it.eval(
        \\list [catch {package require ztcl::hellonet} m o] $m [dict get $o -errorcode]
    )));
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    try std.testing.expectEqualStrings("{} 1.0", try it.str(try it.eval(
        \\package require ztcl::hello; interp create c; list [c eval {info commands ztcl::hello}] [c eval {package require ztcl::hello}]
    )));
}

test "ztcl::tls needs socket and channels" {
    if (modules.find("ztcl::tls") == null) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try std.testing.expectEqualStrings("1 {ZT PACKAGE CAPABILITY channels}", try it.str(try it.eval(
        \\list [catch {package require ztcl::tls} m o] [dict get $o -errorcode]
    )));
    try it.allow(@backingInt(tcl.interp.Capability.socket) | @backingInt(tcl.interp.Capability.channels));
    try std.testing.expectEqualStrings("0.1", try it.str(try it.eval("package require ztcl::tls")));
    // The default network policy allows loopback only.
    try std.testing.expectEqualStrings("1 {ZTCL NET DENIED}", try it.str(try it.eval(
        \\list [catch {ztcl::tls socket 192.0.2.1 443} m o] [dict get $o -errorcode]
    )));
    try std.testing.expectEqualStrings("1 {bad option \"-x\": must be -alpn, -cadata, -servername, -timeout, or -verify}", try it.str(try it.eval(
        \\list [catch {ztcl::tls socket -x 1 127.0.0.1 443} m] $m
    )));
    try std.testing.expectEqualStrings("1 {-cadata has no certificate}", try it.str(try it.eval(
        \\list [catch {ztcl::tls socket -cadata junk 127.0.0.1 443} m] $m
    )));
}

/// A TCP server on loopback that reads the ClientHello, answers with
/// bytes that are not TLS, and closes.
const NotTls = struct {
    server: std.Io.net.Server,

    fn run(n: *NotTls) void {
        const io = std.testing.io;
        const s = n.server.accept(io) catch return;
        defer s.close(io);
        var buf: [512]u8 = undefined;
        var r = s.reader(io, &buf);
        _ = r.interface.peek(5) catch return;
        var wb: [64]u8 = undefined;
        var w = s.writer(io, &wb);
        w.interface.writeAll("HTTP/1.0 400 Bad Request\r\n\r\n") catch return;
        w.interface.flush() catch return;
    }
};

test "ztcl::tls socket closes the channel after a failed handshake" {
    if (modules.find("ztcl::tls") == null) return error.SkipZigTest;
    const io = std.testing.io;
    const addr = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
    var n: NotTls = .{ .server = try addr.listen(io, .{}) };
    defer n.server.deinit(io);
    const th = try std.Thread.spawn(.{}, NotTls.run, .{&n});
    defer th.join();
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.socket) | @backingInt(tcl.interp.Capability.channels));
    const script = try std.fmt.allocPrint(std.testing.allocator,
        \\package require ztcl::tls
        \\list [catch {{ztcl::tls socket -verify 0 127.0.0.1 {d}}} m o] [dict get $o -errorcode] $m [llength [lsearch -all [chan names] sock*]]
    , .{n.server.socket.address.getPort()});
    defer std.testing.allocator.free(script);
    // The first byte of the HTTP reply is no content type of TLS (#735).
    try std.testing.expectEqualStrings("1 {ZTCL TLS ERROR unexpected_message} {TLS error: UnexpectedMessage (alert unexpected_message)} 0", try it.str(try it.eval(script)));
}

test "the script of a module runs at the global level, whatever namespace asks" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("namespace eval web {}");
    const saved = it.ns;
    it.setNs("web");
    try modules.runScript(&it, "namespace eval mine {}; proc mine::go {} {}");
    try std.testing.expectEqualStrings("web", it.ns);
    it.setNs(saved);
    try std.testing.expectEqualStrings("::mine::go {}", try it.str(try it.eval("list [info commands ::mine::*] [info commands ::web::mine::*]")));
}

test "the package tcl::idna" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    try it.allow(@backingInt(tcl.interp.Capability.package));
    try std.testing.expectEqualStrings(
        "1.0.1 abc-k50ab xn--bcher-kva.example bücher.example {PUNYCODE BAD_INPUT CHAR}",
        try it.str(try it.eval(
            \\package require tcl::idna 1.0
            \\list [::tcl::idna version] [::tcl::idna puny encode a\u20acb\u20acc] \
            \\    [::tcl::idna encode b\u00fccher.example] [::tcl::idna decode xn--bcher-kva.example] \
            \\    [expr {[catch {::tcl::idna puny decode !} m opts] ? [dict get $opts -errorcode] : 0}]
        )),
    );
}

test "the http package of the Tcl library" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    // The library packages need the full `package` command.
    try std.testing.expectEqual(error.TclError, it.eval("package require http"));
    try it.allow(@backingInt(tcl.interp.Capability.package) | @backingInt(tcl.interp.Capability.socket) |
        @backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.event));
    testkit.clock = 0;
    testkit.fakeEvents(&it);
    try std.testing.expectEqualStrings("2.10.2 {1.0 2.10.2}", try it.str(try it.eval(
        \\list [package require http] [lsort [package versions http]]
    )));
    try std.testing.expectEqualStrings("a=1&b=x%20y%26z 1 {Unsupported URL: http:junk} 1 {Invalid port number: 99999}", try it.str(try it.eval(
        \\list [http::formatQuery a 1 b "x y&z"] [catch {http::geturl http:junk} m] $m [catch {http::geturl http://h:99999/} m] $m
    )));
    // A request to a server of the same interpreter, on loopback.
    try std.testing.expectEqualStrings("200 {GET /a?b=1} 5 text/plain", try it.str(try it.eval(
        \\proc accept {s a p} {
        \\    fconfigure $s -translation crlf -blocking 0
        \\    fileevent $s readable [list serve $s]
        \\}
        \\proc serve {s} {
        \\    if {[gets $s line] <= 0} return
        \\    set ::got [lrange $line 0 1]
        \\    while {[gets $s l] > 0} {}
        \\    puts $s "HTTP/1.1 200 OK\nContent-Type: text/plain\nContent-Length: 5\nConnection: close\n"
        \\    fconfigure $s -translation binary
        \\    puts -nonewline $s hello
        \\    close $s
        \\}
        \\set srv [socket -server accept -myaddr 127.0.0.1 0]
        \\set port [lindex [fconfigure $srv -sockname] 2]
        \\set t [http::geturl http://127.0.0.1:$port/a?b=1]
        \\close $srv
        \\list [http::ncode $t] $::got [http::size $t] [dict get [http::meta $t] content-type]
    )));
    // Tcl 8.6 mode has http 2.9.8 and no tcl::idna.
    var it8: tcl.Interp = undefined;
    try it8.init(std.testing.allocator);
    defer it8.deinit();
    try it8.allow(@backingInt(tcl.interp.Capability.package));
    try std.testing.expectEqualStrings("2.9.8 1", try it8.str(try it8.eval(
        \\list [package require http] [catch {package require tcl::idna}]
    )));
    // Version 1.0 has the global commands.
    var it1: tcl.Interp = undefined;
    try it1.init(std.testing.allocator);
    defer it1.deinit();
    try it1.allow(@backingInt(tcl.interp.Capability.package));
    try std.testing.expectEqualStrings("1.0 a+b=%7e", try it1.str(try it1.eval(
        \\list [package require http 1.0] [http_formatQuery "a b" ~]
    )));
}

test "msgcat: package require with the small package, and the locale of the environment" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.clock));
    // A build with modules has the small `package`, which finds msgcat too.
    if (std.mem.eql(u8, try it.str(try it.eval("llength [info commands package]")), "1")) {
        try std.testing.expectEqualStrings("1.6.1", try it.str(try it.eval("package require msgcat")));
    }
    // No environment: the locale c, as tclsh with no LANG.
    try std.testing.expectEqualStrings("c", try it.str(try it.eval("msgcat::mclocale")));
    _ = try it.eval("set ::env(LANG) de_DE.UTF-8; msgcat::InitLocale");
    try std.testing.expectEqualStrings("de_de", try it.str(try it.eval("msgcat::mclocale")));
    _ = try it.eval("set ::env(LC_MESSAGES) es_ES@euro; msgcat::InitLocale");
    try std.testing.expectEqualStrings("es_es_euro", try it.str(try it.eval("msgcat::mclocale")));
    _ = try it.eval("set ::env(LC_ALL) fr_FR; msgcat::InitLocale");
    try std.testing.expectEqualStrings("fr_fr fr {}", try it.str(try it.eval("msgcat::mcpreferences")));
    _ = try it.eval("msgcat::mcset fr Hello Bonjour; msgcat::mcset {} Files {%d files}");
    try std.testing.expectEqualStrings("Bonjour {3 files}", try it.str(try it.eval("list [msgcat::mc Hello] [msgcat::mc Files 3]")));
}

test "msgcat: mcset keeps a numeric translation as a string" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.clock));
    // A translation is a string, and is not read as a number: as in tclsh,
    // `mcset en abc 0x10` gives `0x10` and not `16`.
    try std.testing.expectEqualStrings("0x10 012 1.50 1e3 0b101", try it.str(try it.eval(
        "list [msgcat::mcset en abc 0x10] [msgcat::mcset en b 012] [msgcat::mcset en c 1.50] [msgcat::mcset en d 1e3] [msgcat::mcset en e 0b101]",
    )));
    try std.testing.expectEqualStrings("0x10", try it.str(try it.eval("msgcat::mclocale en; msgcat::mc abc")));
}

test "msgcat: mcset and mcflset too many words give the variadic wrong # args" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.clock));
    // As the docs promise, and as the arity error of the same command: the
    // variadic form, with TCL WRONGARGS.
    try std.testing.expectEqualStrings(
        "1 {wrong # args: should be \"msgcat::mcset locale src ?dest?\"} {TCL WRONGARGS}",
        try it.str(try it.eval("list [catch {msgcat::mcset fr a b c} m o] $m [dict get $o -errorcode]")),
    );
    try std.testing.expectEqualStrings(
        "1 {wrong # args: should be \"msgcat::mcflset src ?dest?\"} {TCL WRONGARGS}",
        try it.str(try it.eval("list [catch {msgcat::mcflset a b c} m o] $m [dict get $o -errorcode]")),
    );
}

test "msgcat: mcpackageconfig reads the option before the subcommand" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.clock));
    // With a bad subcommand and a bad option, the option is named first: as in tclsh.
    try std.testing.expectEqualStrings(
        "1 {bad option \"badopt\": must be mcfolder, loadcmd, changecmd, or unknowncmd} NONE",
        try it.str(try it.eval("namespace eval ::msgcat {list [catch {mcpackageconfig badsub badopt val} m o] $m [dict get $o -errorcode]}")),
    );
    // The two cases of the docs stay.
    try std.testing.expectEqualStrings(
        "1 {bad option \"bogus\": must be mcfolder, loadcmd, changecmd, or unknowncmd} NONE",
        try it.str(try it.eval("namespace eval ::msgcat {list [catch {mcpackageconfig set bogus 1} m o] $m [dict get $o -errorcode]}")),
    );
    try std.testing.expectEqualStrings(
        "1 {unknown subcommand \"bogus\": must be get, isset, set, or unset} NONE",
        try it.str(try it.eval("namespace eval ::msgcat {list [catch {mcpackageconfig bogus mcfolder} m o] $m [dict get $o -errorcode]}")),
    );
}

test "msgcat: mcpackageconfig wrong # args names the call as in tclsh" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.clock));
    // A `set` with no value, and a `get`/`isset`/`unset` with a value: the
    // text is the call up to the option, with ` value` for the last three.
    try std.testing.expectEqualStrings(
        "1 {wrong # args: should be \"mcpackageconfig set mcfolder\"} NONE",
        try it.str(try it.eval("namespace eval ::msgcat {list [catch {mcpackageconfig set mcfolder} m o] $m [dict get $o -errorcode]}")),
    );
    try std.testing.expectEqualStrings(
        "1 {wrong # args: should be \"msgcat::mcpackageconfig isset mcfolder value\"} NONE",
        try it.str(try it.eval("list [catch {msgcat::mcpackageconfig isset mcfolder x} m o] $m [dict get $o -errorcode]")),
    );
}

test "msgcat: with no clock there is no package, with the small and the full package" {
    inline for (.{ 0, @backingInt(tcl.interp.Capability.package) }) |more| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.allow(@backingInt(tcl.interp.Capability.clock) | more);
        if (it.findCommand("package") == null) return;
        try it.deny(@backingInt(tcl.interp.Capability.clock));
        try std.testing.expectEqualStrings("1 {can't find package msgcat} {}", try it.str(try it.eval("list [catch {package require msgcat} m] $m [package provide msgcat]")));
        // The clock can come back, and msgcat with it.
        try it.allow(@backingInt(tcl.interp.Capability.clock));
        try std.testing.expectEqualStrings("1.6.1 c", try it.str(try it.eval("list [package require msgcat] [msgcat::mclocale]")));
    }
}

test "msgcat runs its script at the first call of one of its commands" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.clock));
    const before = it.memUsed();
    try std.testing.expectEqualStrings("0 15", try it.str(try it.eval("list [llength [info procs ::msgcat::*]] [llength [info commands ::msgcat::*]]")));
    // A command that a script defines first stays, and an import gets
    // the proc of the script.
    _ = try it.eval("proc ::msgcat::mcunknown {locale src args} {return mine}; namespace eval app {namespace import ::msgcat::*}");
    const units = it.compute_limit;
    try std.testing.expectEqualStrings("mine", try it.str(try it.eval("app::mc nothing")));
    try std.testing.expect(units - it.compute_limit < 100);
    try std.testing.expect(it.memUsed() > before + 50_000);
    try std.testing.expectEqualStrings("bonjour ::msgcat::mc", try it.str(try it.eval("app::mcset fr hello bonjour; app::mclocale fr; list [app::mc hello] [namespace origin app::mc]")));
    // A proc that runs the first call gets no variable of the script.
    var it2: tcl.Interp = undefined;
    try it2.init(std.testing.allocator);
    defer it2.deinit();
    try it2.allow(@backingInt(tcl.interp.Capability.clock));
    try std.testing.expectEqualStrings("x 28", try it2.str(try it2.eval("proc f {} {set x 1; msgcat::mcmax a; info locals}; list [f] [llength [info procs ::msgcat::*]]")));
}

test "ztcl code def finds a definition and skips a file that only uses the name" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    const dir = try tmpFolder(&name, "codedef");
    defer removeFolder(dir);
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file) | @backingInt(cap.package));
    try tcl.fsroot.setHost(&it);
    const script = try std.fmt.allocPrint(it.alloc(),
        \\set d {{{s}}}
        \\set f [open $d/a.zig w]; puts $f "const x = 1;\npub fn widget(a: u8) u8 {{\n    return a;\n}}"; close $f
        \\set f [open $d/b.zig w]; puts $f "const y = widget(2);\nconst z = widget;"; close $f
        \\package require ztcl::code
        \\ztcl::code::def widget $d
    , .{dir});
    const got = try it.str(try it.eval(script));
    try std.testing.expect(std.mem.indexOf(u8, got, "a.zig:2-4 pub fn widget(a: u8) u8") != null);
    try std.testing.expect(std.mem.indexOf(u8, got, "b.zig") == null);
}

test "the size of an HTTP chunk is a number and never code: ztcl::agent and ztcl::code" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file) | @backingInt(cap.package) | @backingInt(cap.thread));
    // A `socket` that answers with `::reply` and drops what it gets.
    _ = try it.eval(
        \\proc serve {sub ch args} {
        \\    switch -- $sub {
        \\        initialize {return {initialize finalize watch read write}}
        \\        read {
        \\            set r [string range $::reply 0 [lindex $args 0]-1]
        \\            set ::reply [string range $::reply [lindex $args 0] end]
        \\            return $r
        \\        }
        \\        write {string length [lindex $args 0]}
        \\    }
        \\}
        \\proc socket args {chan create {read write} serve}
        \\proc try1 {cmd chunks} {
        \\    set ::ran no
        \\    set ::reply "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n$chunks"
        \\    list [catch $cmd r] $r $::ran
        \\}
        \\set chunks [list "5\r\nhello\r\n0\r\n\r\n" "5;name=x\r\nhello\r\n0\r\n\r\n" {5+[set ::ran yes]} "" ffffffffff]
    );
    if (modules.find("ztcl::agent") != null) {
        const none = "{1 {the endpoint sent a chunk with no size} no}";
        try std.testing.expectEqualStrings("{0 {status 200 body hello} no} {0 {status 200 body hello} no} " ++ none ++ " " ++ none ++ " " ++ none, try it.str(try it.eval(
            \\package require ztcl::agent
            \\lmap c $chunks {try1 {::ztcl::agent::post http://127.0.0.1:1/x {} hi} $c}
        )));
    }
    if (modules.find("ztcl::code") != null) {
        const none = "{1 {the model server sent a chunk with no size} no}";
        try std.testing.expectEqualStrings("{0 {200 hello} no} {0 {200 hello} no} " ++ none ++ " " ++ none ++ " " ++ none, try it.str(try it.eval(
            \\package require ztcl::code
            \\lmap c $chunks {try1 {::ztcl::code::Post http://127.0.0.1:1/x hi} $c}
        )));
    }
}
