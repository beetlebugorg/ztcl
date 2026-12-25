//! The optional channel commands (capability `channels`).
//!
//! A channel is a file below the root of `fsroot.zig`. Each channel has
//! a read buffer and a write buffer. The translation of line ends and
//! the encoding apply at these buffers. `utf-8` and `binary` need no
//! table; the other encodings are the tables of `enc.zig`.
//!
//! The end of the input is a flag of the channel. As in Tcl, each `gets`
//! and `read` clears it first and reads the descriptor again, so a read
//! of a file finds the data that a writer appended after the end. The
//! end at the `-eofchar` character stays until a `seek`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const sock_mod = @import("sock.zig");
const enc = @import("enc.zig");
/// The process code of the target: `proc_windows.zig` on Windows.
const proc_mod = if (@import("builtin").os.tag == .windows) @import("proc_windows.zig") else @import("proc.zig");
const pty_mod = if (@import("builtin").os.tag == .windows) @import("pty_windows.zig") else @import("pty.zig");
const pty_windows = @import("builtin").os.tag == .windows and pty_mod.supported;
const interp = @import("interp/interp.zig");
const value = @import("value.zig");
const fsroot = @import("fsroot.zig");
const vfs = @import("vfs.zig");
const cmds = @import("cmds.zig");
const Value = value.Value;
const Interp = interp.Interp;
const Cmd = interp.Cmd;
const Error = interp.Error;
const sys = @import("sys.zig");
const chanlimit = @import("chanlimit.zig");
const serial = @import("serial.zig");
const builtin = @import("builtin");
const proc_ok = proc_mod.supported;
const ProcTree = if (proc_ok) proc_mod.Tree else struct {};
const ProcJob = if (proc_ok and @hasDecl(proc_mod, "Job")) proc_mod.Job else void;
const event = @import("event.zig");
const refl_mod = @import("chanrefl.zig");
const xform_mod = @import("chanxform.zig");

pub const Translation = enum { auto, lf, cr, crlf, binary };
/// The line end of the output of a file of the platform, as in Tcl:
/// crlf on Windows, lf elsewhere. `-translation auto` and `platform`
/// give it for the output side.
pub const platform_eol: Translation = if (builtin.os.tag == .windows) .crlf else .lf;

/// A layer between the buffers of a channel and its descriptor, such as
/// TLS (`src/tls/cmd.zig`). `read` fills `buf` with data for the channel
/// and gives 0 at the end. `write` gives all of `data` to the layer.
/// `closeWrite` ends the output of the layer, and `deinit` frees the
/// layer before the descriptor closes.
///
/// A layer with `buffered` can work on a channel of `-blocking 0`: the
/// channel sets `blocking` false, and a `read` with no data to give
/// returns 0 with `again` set, as a read of the descriptor gives EAGAIN.
/// `buffered` is true while the layer holds input that a `read` gives
/// with no new bytes from the descriptor, so the event loop runs the
/// readable handler for it.
pub const Filter = struct {
    read: *const fn (f: *Filter, it: *Interp, fd: i32, buf: []u8) Error!usize,
    write: *const fn (f: *Filter, it: *Interp, fd: i32, data: []const u8) Error!void,
    closeWrite: *const fn (f: *Filter, it: *Interp, fd: i32) void,
    deinit: *const fn (f: *Filter, it: *Interp) void,
    buffered: ?*const fn (f: *const Filter) bool = null,
    blocking: bool = true,
    again: bool = false,
};

/// The methods of the driver of a channel with no descriptor. Its
/// `Filter` reads and writes the data; these are the other methods.
/// `seek` gives null when the driver cannot seek. `cget` and `cgetall`
/// give null, and `configure` false, when the driver has no options.
/// A driver and the filter that is a part of it.
pub const Layer = struct { drv: *Driver, filter: *Filter };

pub const Driver = struct {
    vt: *const VTable,
    /// The driver can seek, so the reads and the writes share one place.
    seeks: bool = false,
    /// The last read had no data yet, and is not the end.
    again: bool = false,
    /// The last write ended with `EAGAIN`. The output waits for a write
    /// event of the driver, or for the close.
    waits: bool = false,
    /// A write event came while the output waits.
    room: bool = false,
    /// The bytes at the end of the last write of a layer above the driver
    /// that the driver did not take.
    left: usize = 0,

    pub const VTable = struct {
        /// A copy of the driver for the record `c`, with the memory of `it`.
        copy: *const fn (d: *Driver, it: *Interp, c: *Channel) Error!Layer,
        /// Tells the driver which events have handlers now.
        rewatch: *const fn (d: *Driver, it: *Interp) Error!void,
        seek: *const fn (d: *Driver, it: *Interp, off: i64, whence: usize) Error!?i64,
        blocking: *const fn (d: *Driver, it: *Interp, on: bool) Error!void,
        cget: *const fn (d: *Driver, it: *Interp, name: []const u8) Error!?Value,
        cgetall: *const fn (d: *Driver, it: *Interp) Error!?Value,
        configure: *const fn (d: *Driver, it: *Interp, name: []const u8, v: Value) Error!bool,
    };
};

pub const Channel = struct {
    name: []const u8,
    /// The count of other interps that hold the channel after
    /// `interp share`. The last holder to close it closes the descriptor.
    refs: u32 = 0,
    fd: i32,
    readable: bool,
    writable: bool,
    append: bool = false,
    rbuf: std.ArrayList(u8) = .empty,
    rpos: usize = 0,
    wbuf: std.ArrayList(u8) = .empty,
    /// The bytes that a layer writes now, while its handler runs.
    in_write: []const u8 = "",
    at_eof: bool = false,
    /// `gets` in the mode auto ended a line at a CR that was the last
    /// byte of the buffer: an LF that comes next is part of that line
    /// end, as in Tcl.
    auto_cr: bool = false,
    hit_eof: bool = false,
    /// The `fcopy` that reads from the channel, and the one that writes
    /// to it. Each direction is busy on its own, as in Tcl.
    copy_in: ?*const Fcopy = null,
    copy_out: ?*const Fcopy = null,
    input: Translation = .auto,
    output: Translation = .lf,
    binary: bool = false,
    /// The `-profile` of the channel. Null is the default of the
    /// release: `strict` in Tcl 9.1, `tcl8` in Tcl 8.6.
    profile: ?enc.Profile = null,
    /// The table encoding, or null for `utf-8` and `binary`.
    enc: ?enc.Encoding = null,
    /// The name of `-encoding`, or "" for `utf-8` or `binary`.
    enc_name: []const u8 = "",
    /// True for stdout and stderr until a write or `-encoding`: the
    /// first write takes the encoding of `encoding system`.
    lazy_enc: bool = false,
    /// The state of the escape-driven encodings, for input and output.
    in_state: enc.State = .{},
    out_state: enc.State = .{},
    buffering: []const u8 = "full",
    buffersize: i64 = 4096,
    blocking: bool = true,
    /// True after a read that found no whole line or no data on a
    /// channel that does not block.
    blocked: bool = false,
    /// The scripts of `fileevent`, one record for each interpreter that
    /// has one, as in Tcl: the loop runs a script only in the
    /// interpreter that set it.
    handlers: ?*Handler = null,
    kind: enum { file, socket, server, pipe, udp } = .file,
    /// The state of a UDP channel (`udp.State`), for the kind `.udp`.
    udp: ?*anyopaque = null,
    /// A file of `vfs.zig`: the read buffer has all of the data, and
    /// `fd` is -1.
    mem: bool = false,
    /// The terminal options of Tcl 9.1 mode (`serial.zig`).
    tty: serial.Tty = .{},
    /// `open` found a serial port or a terminal, which cannot seek.
    port: bool = false,
    /// The mount point of zipfs of a file the channel reads, or empty:
    /// `zipfs unmount` of it fails while the channel is open.
    zip_point: []const u8 = "",
    /// The command of a server socket. It gets each new connection.
    accept: []const u8 = "",
    /// The interpreter that made the server socket: it accepts, whichever
    /// interpreter holds the channel, as in Tcl (ztcl#2580). Null after
    /// its delete.
    maker: ?*Interp = null,
    /// A connect that continues in the background.
    connecting: bool = false,
    /// The error of a background connect, for `fconfigure -error`.
    fail: ?sys.Fail = null,
    /// The error of a write of the event loop, which `close` reports, as
    /// the unreported error of Tcl (socket.test 14.11.0).
    late: ?sys.Fail = null,
    /// The addresses of the host that a background connect tries after
    /// the one now, with their ports, and the local address.
    later: []const sys.Addr = &.{},
    later_local: ?sys.Addr = null,
    /// The local address came from -myaddr: an address of the other
    /// family is not tried.
    later_my: bool = false,
    /// The DNS lookup of `socket -async`, or of `ztcl::dns resolve` in a
    /// hidden channel, while it runs (a `dnsjob.Job`).
    /// `fd` is then the read end of the pipe of the job.
    dns_job: ?*anyopaque = null,
    /// The descriptor of the write side, when it differs from `fd`.
    wfd: i32 = -1,
    /// The processes of a command pipeline.
    pids: []const i32 = &.{},
    /// The memory file of the error output of the pipeline, or -1.
    err_fd: i32 = -1,
    /// The start time of the pipeline, for the time limit.
    started: i64 = 0,
    /// The process tree of the pipeline.
    tree: ProcTree = .{},
    /// The job of a pipeline outside the host (`open "|-vm ..."`).
    job: ?ProcJob = null,
    /// True for the master side of a PTY of `ztcl::pty`.
    pty: bool = false,
    /// The end-of-file characters of `-eofchar`, or 0 for none. Input
    /// stops at `eof_in`, and `close` writes `eof_out`.
    eof_in: u8 = 0,
    eof_out: u8 = 0,
    /// The count of read bytes after `eof_in` that the read buffer
    /// dropped, for `tell` and `seek`.
    eof_drop: usize = 0,
    /// The wait status of the program of a PTY after it ended.
    pty_status: ?u32 = null,
    /// True for a closed channel that still has output to write. The
    /// event loop writes the rest and then closes the descriptor.
    draining: bool = false,
    /// The second listening channel of a server on both loopback
    /// addresses. It has a name that no script can give.
    sibling: ?*Channel = null,
    /// The host word of a client socket, for the network policy.
    peer_host: []const u8 = "",
    read_closed: bool = false,
    write_closed: bool = false,
    /// The count of bytes that `writeText` gave to the write buffer,
    /// after the encoding and the line ends, for `Tcl_WriteChars`.
    wrote: u64 = 0,
    filter: ?*Filter = null,
    /// The driver of a channel with no descriptor, or null: a reflected
    /// channel of `chan create` (`chanrefl.zig`), or a layer of a channel
    /// of a C package (`cext/cdrv.zig`).
    drv: ?*Driver = null,
    /// The top transform of `chan push` (`chanxform.zig`), or null.
    /// The top transform is also `filter`.
    xform: ?*xform_mod.Xform = null,
    /// The records of the channel in other heaps, or null (`Link`).
    link: ?*Link = null,
    /// No interpreter holds this record of a linked channel. The maker of
    /// a server socket accepts with it, or a background `fcopy` uses it.
    idle: bool = false,
    /// The count of the methods of a handler that run now. The state
    /// stays in its record until they end.
    calls: u32 = 0,

    /// The record with the state of the channel.
    pub fn state(c: *Channel) *Channel {
        return if (c.link) |l| l.cur else c;
    }

    /// The events with a script in a record of the channel: 1 read,
    /// 2 write.
    pub fn wants(c: *const Channel) u8 {
        const l = c.link orelse return own(c);
        var m: u8 = 0;
        for (l.list.items) |h| m |= own(h.c);
        return m;
    }

    fn own(c: *const Channel) u8 {
        var m: u8 = 0;
        var h = c.handlers;
        while (h) |x| : (h = x.next) m |= x.mask();
        return m;
    }

    /// The scripts of `it`, or none.
    pub fn on(c: *const Channel, it: *const Interp) Handler {
        var h = c.handlers;
        while (h) |x| : (h = x.next) if (x.it == it) return x.*;
        return .{ .it = it };
    }

    /// Sets or drops a script of `it`. `text` is in memory of the heap.
    fn setHandler(c: *Channel, it: *Interp, readable: bool, text: ?[]const u8) Error!void {
        var h = c.handlers;
        while (h) |x| : (h = x.next) if (x.it == it) break;
        if (h == null) {
            if (text == null) return;
            h = try it.alloc().create(Handler);
            h.?.* = .{ .it = it, .next = c.handlers };
            c.handlers = h;
        }
        // The script that was added last runs first. A new text of a script
        // that is there keeps its place.
        if (text != null and (if (readable) h.?.read else h.?.write) == null) h.?.write_first = !readable;
        if (readable) h.?.read = text else h.?.write = text;
        if (text == null) h.?.posted &= if (readable) 2 else 1;
        if (h.?.read == null and h.?.write == null) c.dropHandler(it);
    }

    /// `it` no longer holds the channel, or has no script.
    fn dropHandler(c: *Channel, it: *const Interp) void {
        var at = &c.handlers;
        while (at.*) |x| {
            if (x.it == it) at.* = x.next else at = &x.next;
        }
    }

    /// Drops each script for one event, at the close of that side.
    pub fn dropSide(c: *Channel, readable: bool) void {
        const l = c.link orelse return c.dropOwn(readable);
        for (l.list.items) |h| h.c.dropOwn(readable);
    }

    fn dropOwn(c: *Channel, readable: bool) void {
        var at = &c.handlers;
        while (at.*) |x| {
            if (readable) x.read = null else x.write = null;
            x.posted &= if (readable) 2 else 1;
            if (x.read == null and x.write == null) at.* = x.next else at = &x.next;
        }
    }
};

/// The scripts of `fileevent` of one interpreter on a channel.
pub const Handler = struct {
    it: *const Interp,
    read: ?[]const u8 = null,
    write: ?[]const u8 = null,
    /// The script for writable was added after the one for readable: it
    /// runs first when both can run, as in Tcl.
    write_first: bool = false,
    /// The events of a driver (`chan postevent`, `Tcl_NotifyChannel`) that
    /// wait for these scripts: 1 read, 2 write.
    posted: u8 = 0,
    next: ?*Handler = null,

    fn mask(h: Handler) u8 {
        return @as(u8, @intFromBool(h.read != null)) | @as(u8, @intFromBool(h.write != null)) << 1;
    }
};

/// A channel that interps of two heaps hold (ztcl#2569). A heap can end
/// before the other one, and no collector marks for another heap, so each
/// heap has its own record of the channel. One record, `cur`, has the
/// state: the buffers, the flags, and the options. `sync` copies the
/// state to the record that a command uses next. The scripts of
/// `fileevent` stay in the record of their interp, as in Tcl. The link
/// itself is in memory of the embedder, and goes with the second last
/// record.
pub const Link = struct {
    gpa: std.mem.Allocator,
    cur: *Channel,
    /// A record, and the interp that owns its heap.
    list: std.ArrayList(struct { root: *Interp, c: *Channel }) = .empty,

    fn at(l: *const Link, root: *const Interp) ?*Channel {
        for (l.list.items) |h| if (h.root == root) return h.c;
        return null;
    }

    fn rootOf(l: *const Link, c: *const Channel) *Interp {
        for (l.list.items) |h| if (h.c == c) return h.root;
        unreachable;
    }

    /// True when an interpreter holds a record other than `c`.
    fn others(l: *const Link, c: *const Channel) bool {
        for (l.list.items) |h| if (h.c != c and !h.c.idle) return true;
        return false;
    }

    /// Copies the state to the record `c`, with the memory of `it`.
    fn move(l: *Link, it: *Interp, c: *Channel) Error!void {
        const old = l.cur;
        const a = it.alloc();
        var n = old.*;
        n.name = c.name;
        n.refs = c.refs;
        n.link = c.link;
        n.handlers = c.handlers;
        n.maker = c.maker;
        n.sibling = c.sibling;
        n.idle = c.idle;
        n.calls = 0;
        n.copy_in = c.copy_in;
        n.copy_out = c.copy_out;
        n.rbuf = .empty;
        try n.rbuf.appendSlice(a, old.rbuf.items);
        n.wbuf = .empty;
        try n.wbuf.appendSlice(a, old.wbuf.items);
        n.enc_name = try a.dupe(u8, old.enc_name);
        n.buffering = try a.dupe(u8, old.buffering);
        n.zip_point = try a.dupe(u8, old.zip_point);
        n.accept = try a.dupe(u8, old.accept);
        n.peer_host = try a.dupe(u8, old.peer_host);
        n.later = try a.dupe(sys.Addr, old.later);
        n.pids = try a.dupe(i32, old.pids);
        // A table of an encoding is in the heap of its interp.
        if (old.enc != null and old.enc.? != .utf16) n.enc = try enc.forChannel(it, old.enc_name) orelse
            return it.failCode("TCL OPERATION INTERP HEAP", "cannot use channel \"{s}\": its encoding \"{s}\" is not in this interpreter", .{ c.name, old.enc_name });
        if (old.udp != null) n.udp = try @import("udp.zig").copyState(a, old);
        try xform_mod.copyLayers(it, l.rootOf(old), old, &n, c);
        c.* = n;
        old.rbuf = .empty;
        old.wbuf = .empty;
        old.rpos = 0;
        l.cur = c;
    }

    /// Takes the record `c` out. The state goes to another record first.
    /// With no memory for the buffers, that record gets the rest. With no
    /// memory for a handler or a transform, the channel is closed: its
    /// bytes must not go out with no transform.
    fn drop(l: *Link, c: *Channel) void {
        const next = for (l.list.items) |h| {
            if (h.c != c) break h;
        } else unreachable;
        if (l.cur == c) l.move(next.root, next.c) catch {
            if (c.drv != null or c.xform != null) {
                if (!c.mem) sys.close(c.fd);
                c.fd = -1;
                c.read_closed = true;
                c.write_closed = true;
                next.c.fail = .{ .name = "ENOMEM", .text = "not enough memory" };
            } else next.c.filter = c.filter;
            next.c.mem = c.mem;
            next.c.fd = c.fd;
            next.c.wfd = c.wfd;
            next.c.read_closed = c.read_closed;
            next.c.write_closed = c.write_closed;
            l.cur = next.c;
        };
        for (l.list.items, 0..) |h, i| if (h.c == c) {
            _ = l.list.swapRemove(i);
            break;
        };
        c.link = null;
        if (l.list.items.len > 1) return;
        // The last record has the state now, or takes it.
        if (l.cur != next.c) unreachable;
        next.c.link = null;
        l.list.deinit(l.gpa);
        l.gpa.destroy(l);
    }
};

/// Makes the record `c` of `it` the one with the state.
fn sync(it: *Interp, c: *Channel) Error!void {
    const l = c.link orelse return;
    if (l.cur == c) return;
    if (l.cur.calls > 0) return it.fail("channel \"{s}\" is busy", .{c.name});
    try l.move(it, c);
}

/// The channel `name` of `it`, with its state, or null.
fn synced(it: *Interp, name: []const u8) ?*Channel {
    const c = heldOrServer(it, name) orelse return null;
    if (c.link == null) return c;
    const res = it.result;
    const code = it.err.code;
    sync(it, c) catch {
        it.result = res;
        it.err.code = code;
        return null;
    };
    return c;
}

/// No interpreter of the heap of `it` holds the record `c` of a linked
/// channel any more. The maker of a server socket keeps its record, and
/// a background `fcopy` keeps the record that it uses to its end.
fn leave(it: *Interp, c: *Channel) void {
    if (c.maker != null) {
        c.idle = true;
        return;
    }
    if (c.copy_in != null or c.copy_out != null) {
        const root = it.heapRoot();
        if (root.chans.lent.append(root.alloc(), c)) |_| {
            c.idle = true;
            return;
        } else |_| {}
    }
    c.link.?.drop(c);
}

/// The last interpreter that holds the linked channel `c` closes it. The
/// records that no interpreter holds go, and `c` is alone.
fn endLink(it: *Interp, c: *Channel) void {
    sync(it, c) catch {};
    while (c.link) |l| {
        const m = for (l.list.items) |h| {
            if (h.c != c) break h.c;
        } else unreachable;
        l.drop(m);
        m.idle = false;
        m.copy_in = null;
        m.copy_out = null;
        endServer(m);
    }
}

/// True when an `fcopy` reads (`in`) or writes the channel.
fn copying(c: *const Channel, in: bool) bool {
    const l = c.link orelse return if (in) c.copy_in != null else c.copy_out != null;
    for (l.list.items) |h| if (if (in) h.c.copy_in != null else h.c.copy_out != null) return true;
    return false;
}

/// The error of a command that reads (`in`) or writes (`out`) a channel
/// that an `fcopy` uses, as in Tcl.
inline fn notCopying(it: *Interp, c: *const Channel, in: bool, out: bool, what: []const u8) Error!void {
    if (c.link == null and c.copy_in == null and c.copy_out == null) return;
    if ((in and copying(c, true)) or (out and copying(c, false))) return busyError(it, c, what);
}

noinline fn busyError(it: *Interp, c: *const Channel, what: []const u8) Error {
    @branchHint(.cold);
    const f: sys.Fail = .{ .name = "EBUSY", .text = if (it.tcl9()) "device or resource busy" else "file busy" };
    return sysError(it, f, try std.fmt.allocPrint(it.alloc(), "error {s} \"{s}\": ", .{ what, c.name }));
}

/// An `fcopy` no longer uses the record `c`.
fn copyEnd(c: *Channel, in: bool) void {
    if (in) c.copy_in = null else c.copy_out = null;
    if (!c.idle or c.maker != null or c.copy_in != null or c.copy_out != null) return;
    c.idle = false;
    if (c.link) |l| l.drop(c);
}

/// The first of the other sockets of a server on more than one address.
pub fn siblings(c: *const Channel) ?*Channel {
    const l = c.link orelse return c.sibling;
    for (l.list.items) |h| if (h.c.sibling) |s| return s;
    return null;
}

/// `interp share` and `interp transfer` of the channel `c` of `src` to an
/// interp `dst` with another heap.
fn passAcross(it: *Interp, src: *Interp, dst: *Interp, c: *Channel, move: bool) Error!void {
    const root = dst.heapRoot();
    if (c.link == null) {
        const gpa = @import("probe.zig").embedderAlloc(it);
        const l = try gpa.create(Link);
        l.* = .{ .gpa = gpa, .cur = c };
        l.list.append(gpa, .{ .root = src.heapRoot(), .c = c }) catch |e| {
            gpa.destroy(l);
            return e;
        };
        c.link = l;
    }
    const l = c.link.?;
    errdefer if (l.list.items.len == 1) {
        c.link = null;
        l.list.deinit(l.gpa);
        l.gpa.destroy(l);
    };
    if (l.at(root)) |d| {
        // The heap has a record: `dst` holds it, or another interp there.
        if (dst.chans.table.get(c.name) != d) {
            try dst.chans.table.put(dst.alloc(), d.name, d);
            if (d.idle) d.idle = false else d.refs += 1;
            if (d.maker == dst) _ = dst.chans.servers.orderedRemove(d.name);
        }
    } else {
        const a = dst.alloc();
        const d = try a.create(Channel);
        d.* = .{ .name = try a.dupe(u8, c.name), .fd = c.fd, .readable = c.readable, .writable = c.writable };
        try dst.chans.table.put(a, d.name, d);
        l.list.append(l.gpa, .{ .root = root, .c = d }) catch |e| {
            _ = dst.chans.table.orderedRemove(d.name);
            return e;
        };
        d.link = l;
    }
    try xform_mod.keepHandlers(l.cur);
    if (move) {
        try letGo(src, c);
        if (c.refs > 0) c.refs -= 1 else leave(src, c);
    }
}

/// True when the channel `name` with no descriptor has an event to
/// serve: a reflected channel or a channel of a C package.
pub fn extReady(it: *Interp, name: []const u8) bool {
    const c = it.chans.table.get(name) orelse return false;
    if (c.state().drv == null) return false;
    const h = c.on(it);
    return h.posted != 0 or dataWaits(c, h);
}

/// True when the channel has read data for the handler `h` of `c`.
fn dataWaits(c: *Channel, h: Handler) bool {
    const s = c.state();
    return h.read != null and s.rpos < s.rbuf.items.len and !s.blocked;
}

/// Posts the events `mask` (1 read, 2 write) of a driver to each
/// interpreter with a script for one of them.
pub fn post(c: *Channel, mask: u8) void {
    if (c.state().drv) |d| {
        if (mask & 2 != 0 and d.waits) d.room = true;
    }
    const l = c.link orelse return postOwn(c, mask);
    for (l.list.items) |h| postOwn(h.c, mask);
}

fn postOwn(c: *Channel, mask: u8) void {
    var h = c.handlers;
    while (h) |x| : (h = x.next) x.posted |= mask & x.mask();
}

/// The channel `name` of `it`, whichever record has the state.
pub fn peek(it: *Interp, name: []const u8) ?*Channel {
    return it.chans.table.get(name);
}

/// Serves the events of the channel `name` with no descriptor.
pub fn extServe(cur: *Interp, it: *Interp, name: []const u8) Error!bool {
    const c = synced(it, name) orelse return false;
    if (c.drv == null) return false;
    try writeWaiting(it, c);
    if (synced(it, name) != c) return true;
    const h = c.on(it);
    const rd = h.posted & 1 != 0 or dataWaits(c, h);
    const wr = h.posted & 2 != 0;
    var p = c.handlers;
    while (p) |x| : (p = x.next) if (x.it == it) {
        x.posted = 0;
    };
    return serve(cur, it, c.name, rd, wr);
}

pub const State = struct {
    table: std.StringArrayHashMapUnmanaged(*Channel) = .empty,
    /// The server sockets of this interpreter that only others hold.
    servers: std.StringArrayHashMapUnmanaged(*Channel) = .empty,
    next: u32 = 3,
    next_sock: u32 = 0,
    /// The number of the next name `rcN` of `chan create`.
    next_rc: u32 = 0,
    /// The number of the next handle `rtN` of `chan push`.
    next_rt: u32 = 0,
    /// True while `closeAll` runs: `chan create` and `chan push` fail.
    ending: bool = false,
    /// True after a `chan create` or a `chan push` of this interpreter.
    handles: bool = false,
    /// The words of the handlers of this interpreter for channels that
    /// other heaps hold, by the name `rcN` or `rtN`. They live here.
    handlers: std.StringArrayHashMapUnmanaged([]const Value) = .empty,
    /// The records of this heap that a background `fcopy` uses and that
    /// no interpreter of the heap holds.
    lent: std.ArrayList(*Channel) = .empty,
    /// The error of a `finalize` of a reflected channel or transform in
    /// the last close, for `close` to give.
    close_error: ?struct { result: Value, code: Value } = null,
    /// The standard channels that a script closed: bit 0 stdin, bit 1
    /// stdout, bit 2 stderr. The next new channel gets the first of
    /// them (`newName`). A closed one is in no list of `chan names`.
    std_closed: u3 = 0,
    /// True after `useStdio`: a closed standard channel leaves an empty slot.
    std_on: bool = false,
    /// The counters of the names of a thread group. With them, each
    /// channel of the group has its own name, so a channel can move to
    /// another thread (`tchan.zig`).
    shared: ?*Counters = null,
    /// The most open descriptors of this interpreter and of those below it
    /// (`chanlimit.zig`), or null for no limit.
    limit: ?usize = null,

    /// The name of a new channel. As in Tcl_CreateChannel (tclIO.c), a new
    /// channel takes the first empty slot of stdin, stdout, and stderr.
    fn newName(it: *Interp, a: std.mem.Allocator, prefix: []const u8) std.mem.Allocator.Error![]const u8 {
        const s = &it.chans;
        if (s.freeStd()) |n| return n;
        // A name of a file after its descriptor (`fileName`) can hold a
        // number of the count: the count goes on past it.
        while (true) {
            const n = try std.fmt.allocPrint(a, "{s}{d}", .{ prefix, if (eql(prefix, "sock")) number(it, .next_sock) else number(it, .next) });
            if (s.table.get(n) == null) return n;
        }
    }

    /// The name of a closed standard channel that a new channel takes.
    fn freeStd(s: *State) ?[]const u8 {
        for ([_][]const u8{ "stdin", "stdout", "stderr" }) |n| {
            const b = stdBit(n);
            if (s.table.get(n) == null and (s.std_on or s.std_closed & b != 0)) {
                s.std_closed &= ~b;
                return n;
            }
        }
        return null;
    }

    /// The name of a channel of a file of the host: `file` and the
    /// number of its descriptor, as `TclpOpenFileChannel` of
    /// `unix/tclUnixChan.c` in Tcl names it. A descriptor is unique in the
    /// process while it is open, in each thread too, and the name of a
    /// closed file comes back with its descriptor (ioCmd.test 12.4).
    /// Windows, a file in memory, and a name in use take the count.
    fn fileName(it: *Interp, a: std.mem.Allocator, fd: i32) std.mem.Allocator.Error![]const u8 {
        const s = &it.chans;
        if (s.freeStd()) |n| return n;
        if (comptime builtin.os.tag == .linux or builtin.os.tag == .macos) {
            if (fd > 2 and !@import("memfs.zig").isMem(fd)) {
                const n = try std.fmt.allocPrint(a, "file{d}", .{fd});
                if (s.table.get(n) == null) return n;
            }
        }
        return newName(it, a, "file");
    }

    /// The number of the next name of the kind `of`. The interpreters of
    /// one tree have one count, at its root, so a channel keeps its name
    /// in each interpreter that it goes to, as in Tcl (ztcl#2581).
    pub fn number(it: *Interp, comptime of: enum { next, next_sock, next_rc, next_rt }) u32 {
        var root = it;
        while (root.parent) |p| root = p;
        const s = &root.chans;
        if (of == .next or of == .next_sock) {
            if (s.shared) |c| return @field(c, @tagName(of)).fetchAdd(1, .monotonic);
        }
        const n = &@field(s, @tagName(of));
        defer n.* += 1;
        return n.*;
    }
};

/// The name counters of a thread group.
pub const Counters = struct {
    next: std.atomic.Value(u32) = .init(3),
    next_sock: std.atomic.Value(u32) = .init(0),
};

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

pub fn findChannel(it: *Interp, v: Value) Error!*Channel {
    return find(it, v);
}

/// The descriptor of the output of `c`, for the filters.
pub fn writeFd(c: *const Channel) i32 {
    return outFd(c);
}

/// Waits until the descriptor of `w` is ready. An interpreter with a time
/// limit waits no longer than to the end of it: then the check of the
/// limit runs, as in a sleep of `after`, and the wait ends with the error
/// of the limit. So a child cannot hold its parent with a read from a
/// peer that sends nothing. With no time limit the wait has no end, as
/// before.
///
/// The command of a limit is a script: it can close the channel, and the
/// wait then ends with an error, so the caller reads no closed descriptor.
pub fn waitIo(it: *Interp, c: *Channel, w: *[1]sys.Want) Error!void {
    const limit = @import("interplimit.zig");
    while (true) {
        const left = limit.timeLeftUs(it) orelse return sys.poll(it.alloc(), w, -1);
        // At most one second at a time, so a limit that a script sets
        // lower in a handler of another interpreter is seen.
        const ms: i32 = @intCast(std.math.clamp(@divFloor(left +| 999, 1000), 1, 1000));
        sys.poll(it.alloc(), w, if (left == 0) 0 else ms);
        if (w[0].can_read or w[0].can_write) return;
        if (limit.fire(it)) try it.limitOut();
        if (it.chans.table.get(c.name) != c or c.fd < 0) return it.fail("can not find channel named \"{s}\"", .{c.name});
        // The command of the limit gave more time, or took the limit away.
        if (left == 0) if (limit.timeLeftUs(it)) |now| if (now == 0) sys.poll(it.alloc(), w, 1);
    }
}

/// The wait of a channel that blocks, before a read of its descriptor
/// that would block in the system. Only with a time limit, and only for a
/// socket or a pipe: the read of a file does not wait.
fn waitRead(it: *Interp, c: *Channel) Error!void {
    if (comptime !sys.supported) return;
    if (!c.blocking or c.fd < 0 or c.mem or c.kind == .file or c.kind == .server) return;
    if (@import("interplimit.zig").timeLeftUs(it) == null) return;
    var w = [_]sys.Want{.{ .fd = c.fd, .read = true }};
    try waitIo(it, c, &w);
}

/// The wait for the end of a background connect, before a read of a
/// channel that blocks, with a time limit. `settle` waits with no end.
fn waitConnect(it: *Interp, c: *Channel) Error!void {
    if (comptime !sys.supported) return;
    if (!c.connecting or !c.blocking) return;
    while (c.connecting) {
        if (@import("interplimit.zig").timeLeftUs(it) == null) return;
        var w = [_]sys.Want{if (c.dns_job != null) .{ .fd = c.fd, .read = true } else .{ .fd = c.fd, .write = true }};
        try waitIo(it, c, &w);
        progress(it, c);
    }
}

/// Reads the descriptor of `c` with no filter, for a transform. A
/// channel that does not block waits here for data.
pub fn rawRead(it: *Interp, c: *Channel, buf: []u8) Error!usize {
    while (true) {
        try waitRead(it, c);
        if (comptime pty_windows) if (c.pty) pty_mod.beforeRead(it, c);
        switch (try @import("tape.zig").read(it, c.fd, buf)) {
            .n => |n| {
                meterIo(it, c, true, n);
                return n;
            },
            .again => {
                var w = [_]sys.Want{.{ .fd = c.fd, .read = true }};
                sys.poll(it.alloc(), &w, -1);
            },
            .err => |f| {
                if ((c.kind != .file and eql(f.name, "ECONNRESET")) or (c.pty and eql(f.name, "EIO"))) return 0;
                return sysError(it, f, try std.fmt.allocPrint(it.alloc(), "error reading \"{s}\": ", .{c.name}));
            },
        }
    }
}

/// Writes all of `data` to the descriptor of `c` with no filter, for
/// a transform.
pub fn rawWrite(it: *Interp, c: *Channel, data: []const u8) Error!void {
    var at: usize = 0;
    while (at < data.len) {
        switch (sys.write(outFd(c), data[at..])) {
            .n => |n| {
                at += n;
                meterIo(it, c, false, n);
            },
            .again => {
                var w = [_]sys.Want{.{ .fd = outFd(c), .write = true }};
                sys.poll(it.alloc(), &w, -1);
            },
            .err => |f| return sysError(it, f, try std.fmt.allocPrint(it.alloc(), "error writing \"{s}\": ", .{c.name})),
        }
    }
}

/// True for a TLS channel: a filter under the transforms that is not
/// a reflected channel.
fn isTls(c: *const Channel) bool {
    if (c.drv != null) return false;
    var f = c.filter;
    var x = c.xform;
    while (x) |t| : (x = t.under) f = t.below;
    return f != null;
}

/// The bit of a standard channel name in `std_closed`, or 0.
fn stdBit(name: []const u8) u3 {
    if (eql(name, "stdin")) return 1;
    if (eql(name, "stdout")) return 2;
    if (eql(name, "stderr")) return 4;
    return 0;
}

/// True for a standard channel that an interp has no entry for and that
/// a script did not close.
fn virtualStd(it: *Interp, name: []const u8) bool {
    const b = stdBit(name);
    return b != 0 and it.chans.table.get(name) == null and it.chans.std_closed & b == 0;
}

/// `interp share` and `interp transfer` of a channel: the interp `dst`
/// gets the channel `name` of `src`. With `move`, `src` loses it. A
/// standard channel that `src` has no entry for is only a bit.
/// This follows Tcl_ShareChannel and Tcl_UnregisterChannel of
/// generic/tclIO.c (core-8-6-16).
pub fn passChan(it: *Interp, src: *Interp, dst: *Interp, name: []const u8, move: bool) Error!void {
    const b = stdBit(name);
    const c = src.chans.table.get(name) orelse {
        if (b != 0 and src.chans.std_closed & b == 0) {
            dst.chans.std_closed &= ~b;
            if (move) src.chans.std_closed |= b;
            return;
        }
        return it.failCode(try std.fmt.allocPrint(it.alloc(), "TCL LOOKUP CHANNEL {s}", .{name}), "can not find channel named \"{s}\"", .{name});
    };
    if (src == dst) return;
    if (dst.chans.table.get(name)) |d| if (d != c and (c.link == null or d.link != c.link))
        return it.failCode("TCL OPERATION INTERP CHANNEL", "the interpreter has another channel named \"{s}\"", .{name});
    if (src.heap != dst.heap) {
        try passAcross(it, src, dst, c, move);
        if (b != 0) dst.chans.std_closed &= ~b;
        return;
    }
    if (dst.chans.table.get(name) == c) {
        // The two interps hold it already: a move leaves one holder.
        if (move) {
            try letGo(src, c);
            if (c.refs > 0) c.refs -= 1;
        }
        return;
    }
    // The key is the name of the channel, which lives as long as the channel.
    try dst.chans.table.put(dst.alloc(), c.name, c);
    if (b != 0) dst.chans.std_closed &= ~b;
    if (c.maker == dst) _ = dst.chans.servers.orderedRemove(c.name);
    if (move) {
        try letGo(src, c);
    } else c.refs += 1;
}

pub fn find(it: *Interp, v: Value) Error!*Channel {
    const name = try it.str(v);
    const c = it.chans.table.get(name) orelse return it.failCode(try std.fmt.allocPrint(it.alloc(), "TCL LOOKUP CHANNEL {s}", .{name}), "can not find channel named \"{s}\"", .{name});
    try sync(it, c);
    return c;
}

/// ENOTCONN with the text of the release: Tcl 9.1 says "transport
/// endpoint is not connected".
pub fn notConn(it: *Interp) sys.Fail {
    return .{ .name = "ENOTCONN", .text = if (it.tcl9()) "transport endpoint is not connected" else "socket is not connected" };
}

fn sysError(it: *Interp, f0: sys.Fail, what: []const u8) Error {
    const f = sys.atLevel(f0, it.tcl9());
    const code = try std.fmt.allocPrint(it.alloc(), "POSIX {s} {{{s}}}", .{ f.name, f.text });
    return it.failCode(code, "{s}{s}", .{ what, f.text });
}

fn outFd(c: *const Channel) i32 {
    return if (c.wfd >= 0) c.wfd else c.fd;
}

/// Waits for the end of a background connect.
fn settle(it: *Interp, c: *Channel) void {
    if (!c.connecting) return;
    if (!c.blocking) {
        // A non-blocking channel does not wait, but a connect that has
        // ended counts now, with no turn of the event loop
        // (socket.test 14.8.2).
        progress(it, c);
        return;
    }
    if (c.dns_job != null) {
        // A signal can end the wait early (EINTR): the job is done only
        // when its pipe is ready.
        var r = [_]sys.Want{.{ .fd = c.fd, .read = true }};
        while (!r[0].can_read) sys.poll(it.alloc(), &r, -1);
        @import("sock.zig").finishLookup(it, c);
        if (!c.connecting) return;
    }
    // A failed address goes on to the next one, so the wait can be
    // for more than one connect.
    while (c.connecting) {
        var w = [_]sys.Want{.{ .fd = c.fd, .write = true }};
        sys.poll(it.alloc(), &w, -1);
        connected(c);
    }
}

/// The end of a background connect. A failed connect with more
/// addresses of the host starts the connect to the next one, as Tcl
/// tries each address (socket.test 14.0.1).
fn connected(c: *Channel) void {
    c.connecting = false;
    c.fail = sys.connectError(c.fd);
    if (c.fail != null and c.later.len > 0 and @import("sock.zig").retry(c)) return;
    if (c.blocking) sys.setBlocking(c.fd, true);
}

/// Counts the bytes of a system read or write in the meter of `it`.
fn meterIo(it: *Interp, c: *Channel, read: bool, n: usize) void {
    if (n == 0) return;
    const m = @import("meter.zig");
    const kind: m.IoKind = switch (c.kind) {
        .socket, .server, .udp => .socket,
        .pipe => .pipe,
        .file => .file,
    };
    m.countIo(it, kind, read, n, c.peer_host);
}

/// The last byte of a line end in the output of `c`, after the
/// translation: `\r` in the mode cr, else `\n`.
fn eolByte(c: *const Channel) u8 {
    return if (c.output == .cr) '\r' else '\n';
}

/// Writes the full buffers of `c`: as in Tcl, each `-buffersize` bytes
/// of output go out, and the rest waits for the next write or a flush.
fn flushFull(it: *Interp, c: *Channel) Error!void {
    const bs: usize = @intCast(@max(c.buffersize, 1));
    const len = c.wbuf.items.len;
    // A UDP channel sends its buffer as one datagram at the flush.
    if (len < bs or c.kind == .udp) return;
    if (c.filter) |f| if (!c.connecting and c.fail == null) return flushLayer(it, c, f, false);
    const n = len - len % bs;
    const keep = try it.alloc().dupe(u8, c.wbuf.items[n..]);
    c.wbuf.items.len = n;
    try flushOut(it, c);
    try c.wbuf.appendSlice(it.alloc(), keep);
}

/// Gives the output to the layer `f`, as Tcl does: a script handler gets
/// at most `-buffersize` bytes in a call. The layer has the bytes in
/// `in_write`, so a handler can write to its own channel: the new bytes
/// go to `wbuf`, after them. A flush in the handler goes on with
/// `in_write`, which writes the bytes of the outer call again
/// (iortrans-5.11). After `EAGAIN` the rest waits for a write event.
/// With `whole` false, only full buffers go.
fn flushLayer(it: *Interp, c: *Channel, f: *Filter, whole: bool) Error!void {
    const nested = c.in_write.len > 0;
    const script = c.drv != null or if (c.xform) |x| x.zl == null else false;
    const size: usize = @intCast(@max(c.buffersize, 1));
    defer if (!nested) {
        c.in_write = "";
    };
    // The buffer of the first bytes, for the next output.
    var first: ?std.ArrayList(u8) = null;
    while (if (c.drv) |d| !d.waits else true) {
        if (c.in_write.len == 0) {
            const len = c.wbuf.items.len;
            const n = if (whole) len else len - len % size;
            if (n == 0) break;
            var rest: std.ArrayList(u8) = .empty;
            try rest.appendSlice(it.alloc(), c.wbuf.items[n..]);
            c.in_write = c.wbuf.items[0..n];
            if (first == null) first = c.wbuf;
            c.wbuf = rest;
        }
        const all = c.in_write;
        const data = if (script) all[0..@min(size, all.len)] else all;
        // A transform that gives no bytes does not call the driver, so the
        // count of an earlier `EAGAIN` must not stay.
        if (c.drv) |d| d.left = 0;
        f.write(f, it, outFd(c), data) catch |e| {
            c.in_write = "";
            return e;
        };
        // A handler closed the channel, or took the layer away.
        if (c.filter != f) {
            c.in_write = "";
            return;
        }
        // `Direct` moves `in_write` on for a driver with no transform.
        if (c.drv != null and c.xform == null) continue;
        const left = if (c.drv) |d| @min(d.left, data.len) else 0;
        if (c.in_write.ptr == all.ptr and c.in_write.len == all.len) c.in_write = all[data.len - left ..];
    }
    if (nested) return;
    if (c.in_write.len > 0) return c.wbuf.insertSlice(it.alloc(), 0, c.in_write);
    if (first) |*b| if (b.capacity > c.wbuf.capacity) {
        b.items.len = c.wbuf.items.len;
        @memcpy(b.items, c.wbuf.items);
        c.wbuf = b.*;
    };
}

/// The place in `data`, the bytes of one write of a driver. When
/// `flushLayer` calls the driver with no transform above it, the place is
/// the one of `in_write`, which a flush in the handler can move.
pub const Direct = struct {
    c: ?*Channel,
    data: []const u8,

    pub fn init(c: *Channel, data: []const u8) Direct {
        if (c.drv) |d| d.left = 0;
        return .{ .c = if (c.in_write.len > 0 and c.in_write.ptr == data.ptr) c else null, .data = data };
    }

    /// The bytes to write now, or null at the end.
    pub fn rest(w: *const Direct) ?[]const u8 {
        const c = w.c orelse return if (w.data.len > 0) w.data else null;
        const at = @intFromPtr(c.in_write.ptr) -% @intFromPtr(w.data.ptr);
        return if (c.in_write.len == 0 or at >= w.data.len) null else w.data[at..];
    }

    /// The driver took `n` bytes.
    pub fn took(w: *Direct, n: usize) void {
        const now = w.rest() orelse return;
        const k = @min(n, now.len);
        if (w.c) |c| c.in_write = c.in_write[k..] else w.data = w.data[k..];
    }

    /// The driver gave `EAGAIN`.
    pub fn wait(w: *const Direct, d: *Driver) void {
        d.waits = true;
        d.left = if (w.c == null) w.data.len else 0;
    }
};

/// Writes the output that waited for a write event of the driver.
fn writeWaiting(it: *Interp, c: *Channel) Error!void {
    const d = c.drv orelse return;
    if (!d.room) return;
    d.room = false;
    d.waits = false;
    flushOut(it, c) catch |e| {
        if (e != error.TclError or it.uncatchable()) return e;
        it.err.active = false;
        it.result = Value.empty;
    };
    if (c.drv == d) try d.vt.rewatch(d, it);
}

fn flushOut(it: *Interp, c: *Channel) Error!void {
    if (c.wbuf.items.len == 0 and c.in_write.len == 0) return;
    settle(it, c);
    if (c.connecting) {
        // The data waits for the end of the connect.
        try event.watch(it, c.name);
        return;
    }
    if (c.fail != null) {
        c.wbuf.clearRetainingCapacity();
        return sysError(it, notConn(it), try std.fmt.allocPrint(it.alloc(), "error writing \"{s}\": ", .{c.name}));
    }
    if (c.kind == .udp) {
        defer c.wbuf.clearRetainingCapacity();
        return @import("udp.zig").send(it, c, c.wbuf.items);
    }
    if (c.filter) |f| return flushLayer(it, c, f, true);
    var at: usize = 0;
    while (at < c.wbuf.items.len) {
        switch (sys.write(outFd(c), c.wbuf.items[at..])) {
            .n => |n| {
                at += n;
                meterIo(it, c, false, n);
            },
            .again => {
                if (!c.blocking) {
                    // The rest stays in the buffer. The event loop
                    // writes it when the peer has room.
                    std.mem.copyForwards(u8, c.wbuf.items[0 .. c.wbuf.items.len - at], c.wbuf.items[at..]);
                    c.wbuf.items.len -= at;
                    try event.watch(it, c.name);
                    return;
                }
                var w = [_]sys.Want{.{ .fd = outFd(c), .write = true }};
                sys.poll(it.alloc(), &w, -1);
            },
            .err => |f| {
                c.wbuf.clearRetainingCapacity();
                return sysError(it, f, try std.fmt.allocPrint(it.alloc(), "error writing \"{s}\": ", .{c.name}));
            },
        }
    }
    c.wbuf.clearRetainingCapacity();
}

/// Writes the output before a read of the same channel, when the channel
/// can seek: its reads and its writes share one place, so the read must see
/// the output. A pipe, a socket, a serial port, a terminal, and a channel
/// of a handler with no `seek` have two ways. Their output stays in the
/// buffer until a flush, as in Tcl (io-36.1.1).
fn flushForRead(it: *Interp, c: *Channel) Error!void {
    if (if (c.drv) |d| d.seeks else (c.kind == .file and !c.port) or c.kind == .udp) try flushOut(it, c);
}

pub fn flushChannel(it: *Interp, c: *Channel) Error!void {
    return flushOut(it, c);
}

const Fill = enum { data, eof, again };

/// Reads more bytes.
fn fillMore(it: *Interp, c: *Channel) Error!Fill {
    if (c.hit_eof) return .eof;
    if (c.rpos > 0) {
        const rest = c.rbuf.items.len - c.rpos;
        std.mem.copyForwards(u8, c.rbuf.items[0..rest], c.rbuf.items[c.rpos..]);
        c.rbuf.items.len = rest;
        c.rpos = 0;
    }
    try waitConnect(it, c);
    settle(it, c);
    if (c.connecting) return .again;
    if (c.fail != null) return sysError(it, notConn(it), try std.fmt.allocPrint(it.alloc(), "error reading \"{s}\": ", .{c.name}));
    // A layer waits in its own read (`rawRead`), and a TLS filter can
    // hold data that the descriptor does not show. The wait stands before
    // the room is made: the command of a limit can read the channel.
    if (c.drv == null and c.xform == null and c.filter == null) {
        try waitRead(it, c);
        if (c.hit_eof) return .eof;
    }
    // A UDP read takes one datagram, so the room holds the largest.
    try c.rbuf.ensureUnusedCapacity(it.alloc(), if (c.kind == .udp) @import("udp.zig").max_recv else 16384);
    // A handler of a layer can read the channel, which changes the read
    // buffer: the layer reads into a buffer of its own. It goes at once,
    // because a long read with no script has no collection. A handler can
    // run one, so a precise build pins the buffer.
    const tmp = it.heap.eagerAllocator();
    const pins = it.gc.pins.items.len;
    const own: ?[]u8 = if (c.drv != null or c.xform != null)
        try tmp.alloc(u8, @intCast(std.math.clamp(c.buffersize, 16384, 1 << 20)))
    else
        null;
    defer if (own) |b| {
        it.gc.pins.items.len = pins;
        tmp.free(b);
    };
    if (comptime @import("gc.zig").precise) if (own) |b| try it.pin(@intFromPtr(b.ptr));
    const room = own orelse c.rbuf.unusedCapacitySlice();
    if (comptime pty_windows) if (c.pty) pty_mod.beforeRead(it, c);
    const got: sys.IoResult = if (c.kind == .udp) try @import("udp.zig").read(it, c, room) else if (c.filter) |f| .{ .n = try f.read(f, it, c.fd, room) } else try @import("tape.zig").read(it, c.fd, room);
    switch (got) {
        .n => |n| {
            meterIo(it, c, true, n);
            if (n == 0) if (c.drv) |d| if (d.again) {
                d.again = false;
                return .again;
            };
            if (n == 0) if (c.filter) |f| if (f.again) {
                f.again = false;
                return .again;
            };
            if (n == 0) {
                c.hit_eof = true;
                return .eof;
            }
            const old = c.rbuf.items.len;
            if (own) |b| try c.rbuf.appendSlice(it.alloc(), b[0..n]) else c.rbuf.items.len += n;
            cutAtEof(c, old);
            if (c.rbuf.items.len == old) return .eof;
            return .data;
        },
        .again => {
            // A socket of the network table of an embedder (TclOS) gives
            // `.again` also in blocking mode, where a socket of a host
            // blocks in its read: wait for the data here, as `flushOut`
            // waits for room.
            if (comptime sys.network_service_build) if (c.blocking and c.kind != .udp and sys.isNetworkService(c.fd)) {
                var w = [_]sys.Want{.{ .fd = c.fd, .read = true }};
                sys.poll(it.alloc(), &w, -1);
                return fillMore(it, c);
            };
            return .again;
        },
        .err => |f| {
            // A reset connection reads as the end of the data.
            // A PTY whose other side closed reads EIO on Linux.
            if ((c.kind != .file and eql(f.name, "ECONNRESET")) or (c.pty and eql(f.name, "EIO"))) {
                c.hit_eof = true;
                return .eof;
            }
            return sysError(it, f, try std.fmt.allocPrint(it.alloc(), "error reading \"{s}\": ", .{c.name}));
        },
    }
}

/// Ends the input at the first `eof_in` character at or after `from`
/// in the read buffer.
fn cutAtEof(c: *Channel, from: usize) void {
    if (c.eof_in == 0 or c.mem or from >= c.rbuf.items.len) return;
    const k = std.mem.indexOfScalarPos(u8, c.rbuf.items, from, c.eof_in) orelse return;
    c.eof_drop += c.rbuf.items.len - k;
    c.rbuf.items.len = k;
    c.hit_eof = true;
}

/// Clears the end of the input at the start of `gets` and `read`, so the
/// next fill reads the descriptor again. A closed pipe or socket then
/// reads the end again. The end at the `-eofchar` character, the end of
/// a channel in memory, and the end of a filter such as TLS stay.
fn clearEof(c: *Channel) void {
    if (c.xform != null and c.eof_drop == 0 and c.hit_eof) {
        // A transform asks the layers below again.
        xform_mod.reopen(c);
        c.hit_eof = false;
        c.at_eof = false;
        return;
    }
    if (c.mem or c.filter != null or c.eof_drop != 0) return;
    c.hit_eof = false;
    c.at_eof = false;
}

/// Reads more bytes. Gives false at the end of the file and when a
/// channel that does not block has no data.
fn fill(it: *Interp, c: *Channel) Error!bool {
    switch (try fillMore(it, c)) {
        .data => return true,
        .eof => return false,
        .again => {
            c.blocked = true;
            return false;
        },
    }
}

/// The text of input bytes after the translation and the encoding.
/// `last` is true when no byte of the input follows `raw`: a character
/// that `raw` cuts is then invalid.
fn decode(it: *Interp, c: *Channel, raw: []const u8, last: bool) Error![]const u8 {
    if (c.enc) |e| return (try decodeTable(it, c, e, raw, true, std.math.maxInt(usize))).text;
    return translate(it, c, raw, c.binary, last);
}

/// The text of input bytes in a table encoding, at most `limit`
/// characters. `used` is the count of bytes of the text.
fn decodeTable(it: *Interp, c: *Channel, e: enc.Encoding, raw: []const u8, end: bool, limit: usize) Error!struct { text: []const u8, used: usize } {
    var out: std.ArrayList(u8) = .empty;
    // Tcl 9 decodes with the profile of the channel (TIP 656): with
    // strict, a byte with no character is an error of the read, and the
    // text before it is the -data of the error.
    if (it.tcl9()) {
        c.in_state.profile = c.profile orelse enc.defaultProfile(it);
        c.in_state.fail = null;
    }
    // A CR LF of the input is one character of the text, so a count of
    // characters decodes more until the text has the count (#2418). A
    // pass with fewer than `want` characters stopped at a character that
    // `raw` cuts, so a larger count gives no more text.
    const start = c.in_state;
    var want = limit;
    var got = try enc.toUtf(it, e, &c.in_state, raw, end, want, &out);
    while (got.chars == want and got.used < raw.len and c.in_state.fail == null) {
        const n = std.unicode.utf8CountCodepoints(try translate(it, c, out.items, false, false)) catch break;
        if (n >= limit) break;
        want += limit - n;
        c.in_state = start;
        out.clearRetainingCapacity();
        got = try enc.toUtf(it, e, &c.in_state, raw, end, want, &out);
    }
    if (c.in_state.fail != null) {
        c.in_state.fail = null;
        const before = try translate(it, c, out.items, false, false);
        // A channel that does not block gives the text before the byte
        // first, and the error with no -data at the next read (io-75.11).
        if (!c.blocking and before.len > 0) return .{ .text = before, .used = got.used };
        const msg = "invalid or incomplete multibyte or wide character";
        const err = it.failCode("POSIX EILSEQ {" ++ msg ++ "}", "error reading \"{s}\": " ++ msg, .{c.name});
        if (c.blocking and it.result == .str) {
            it.err.data = .{ .str = before };
            it.err.data_msg = it.result.str.ptr;
        }
        return err;
    }
    return .{ .text = try translate(it, c, out.items, false, false), .used = got.used };
}

/// Reserves room in the read buffer for the rest of a regular file, so
/// that a `read` to the end of the file grows the buffer one time and
/// reads it with one system call. A channel whose `seek` fails, such as
/// a FIFO, keeps the reads of 16 KiB.
fn reserveRest(it: *Interp, c: *Channel) Error!void {
    if (c.kind != .file or c.mem or c.filter != null or c.pty or c.hit_eof) return;
    if (it.traces.tape != null) return;
    const cur = switch (sys.seek(c.fd, 0, 1)) {
        .at => |p| p,
        .err => return,
    };
    const end = switch (sys.seek(c.fd, 0, 2)) {
        .at => |p| p,
        .err => return,
    };
    _ = sys.seek(c.fd, cur, 0);
    if (end <= cur) return;
    // The length can have no meaning: the end of a directory is near 2^63
    // on ext4 and overlayfs. The buffer then grows with the bytes that
    // come, as for a file above 1 GiB.
    if (end - cur > 1 << 30) return;
    const rest: usize = @intCast(end - cur);
    // The extra 16 KiB is the room of the read that finds the end.
    try c.rbuf.ensureUnusedCapacity(it.alloc(), rest + 16384);
}

/// The UTF-8 text of bytes with one character for each byte (the
/// `binary` encoding with the translation `lf`), in a new block: `raw`
/// is a view of the read buffer, which changes.
fn latin1ToUtf8(a: std.mem.Allocator, raw: []const u8) Error![]const u8 {
    const t = try value.bytesToUtf8(a, raw);
    return if (t.ptr == raw.ptr) a.dupe(u8, raw) else t;
}

/// The text of input bytes after the translation of line ends. With
/// `binary`, each byte is one character.
fn translate(it: *Interp, c: *const Channel, raw: []const u8, binary: bool, last: bool) Error![]const u8 {
    const a = it.alloc();
    if (binary and c.input == .lf) return latin1ToUtf8(a, raw);
    var out: std.ArrayList(u8) = .empty;
    try out.ensureTotalCapacity(a, raw.len);
    var i: usize = 0;
    while (i < raw.len) : (i += 1) {
        // A run of bytes with no CR, and no high byte in binary mode,
        // goes to the output as it is.
        var j = i;
        if (binary) {
            while (j < raw.len and raw[j] != '\r' and raw[j] < 0x80) j += 1;
        } else j = std.mem.indexOfScalarPos(u8, raw, i, '\r') orelse raw.len;
        try out.appendSlice(a, raw[i..j]);
        i = j;
        if (i == raw.len) break;
        var ch = raw[i];
        switch (c.input) {
            .auto, .crlf => if (ch == '\r' and i + 1 < raw.len and raw[i + 1] == '\n') {
                i += 1;
                ch = '\n';
            } else if (ch == '\r' and c.input == .auto) {
                ch = '\n';
            },
            .cr => if (ch == '\r') {
                ch = '\n';
            },
            else => {},
        }
        if (binary and ch >= 0x80) {
            try out.append(a, 0xC0 | (ch >> 6));
            try out.append(a, 0x80 | (ch & 63));
        } else try out.append(a, ch);
    }
    if (!binary and c.enc == null) {
        const p = c.profile orelse enc.defaultProfile(it);
        return checkUtf8(it, c, out.items, p, last);
    }
    return out.items;
}

/// The text of UTF-8 input under a profile. A valid sequence stays. A
/// surrogate half in its three-byte form and the two bytes C0 80 are one
/// character each, and each other byte that starts no valid sequence is
/// one character. With `strict` such a character is an error, with
/// `replace` it is U+FFFD, and with `tcl8` it is the surrogate, U+0000,
/// or the character of the byte (`encuni.tcl8Byte`). A sequence that the end
/// of the input cuts stays as it is, unless the input is `last`: no byte
/// follows it.
fn checkUtf8(it: *Interp, c: *const Channel, text: []u8, p: enc.Profile, last: bool) Error![]const u8 {
    var i: usize = 0;
    var out: ?std.ArrayList(u8) = null;
    var copied: usize = 0;
    while (i < text.len) {
        if (text[i] < 0x80) {
            i += 1;
            continue;
        }
        const n = std.unicode.utf8ByteSequenceLength(text[i]) catch 0;
        if (n > 0 and i + n > text.len and !last) {
            // A cut sequence at the end: the start of a valid one.
            const tail = text[i..];
            var ok = true;
            for (tail[1..]) |b| ok = ok and b & 0xC0 == 0x80;
            if (ok) break;
        }
        // The bytes of one bad character, and its text with `tcl8`.
        var bad: usize = 1;
        var buf: [4]u8 = undefined;
        var as_tcl8: []const u8 = undefined;
        if (n > 0 and i + n <= text.len) {
            const seq = text[i .. i + n];
            if (std.unicode.utf8Decode(seq)) |_| {
                i += n;
                continue;
            } else |_| {}
            if (n == 3 and !std.meta.isError(std.unicode.wtf8Decode(seq))) {
                // A surrogate half.
                if (p == .tcl8) {
                    i += n;
                    continue;
                }
                bad = 3;
            } else if (n == 2 and seq[0] == 0xC0 and seq[1] == 0x80) {
                bad = 2;
                buf[0] = 0;
                as_tcl8 = buf[0..1];
            }
        }
        if (bad == 1) {
            const n8 = std.unicode.utf8Encode(@import("encuni.zig").tcl8Byte(text[i]), &buf) catch unreachable;
            as_tcl8 = buf[0..n8];
        }
        if (p == .strict) {
            const msg = "invalid or incomplete multibyte or wide character";
            const before: []const u8 = if (out) |o| try std.mem.concat(it.alloc(), u8, &.{ o.items, text[copied..i] }) else text[0..i];
            const e = it.failCode("POSIX EILSEQ {" ++ msg ++ "}", "error reading \"{s}\": " ++ msg, .{c.name});
            if (it.tcl9() and it.result == .str) {
                it.err.data = .{ .str = before };
                it.err.data_msg = it.result.str.ptr;
            }
            return e;
        }
        const a = it.alloc();
        if (out == null) out = .empty;
        try out.?.appendSlice(a, text[copied..i]);
        try out.?.appendSlice(a, if (p == .tcl8) as_tcl8 else "\u{FFFD}");
        i += bad;
        copied = i;
    }
    if (out) |*o| {
        try o.appendSlice(it.alloc(), text[copied..]);
        return o.items;
    }
    return text;
}

/// Sets the encoding of a channel, as `-encoding` does.
fn setEncoding(it: *Interp, c: *Channel, e: []const u8) Error!void {
    const a = it.alloc();
    var table: ?enc.Encoding = null;
    var bin = false;
    if (eql(e, "binary") or eql(e, "iso8859-1") or e.len == 0) {
        bin = true;
    } else if (enc.hidden(it, e)) {
        return it.failCode(try std.fmt.allocPrint(a, "TCL LOOKUP ENCODING {s}", .{e}), "unknown encoding \"{s}\"", .{e});
    } else if (!eql(e, "utf-8") and !eql(e, "identity")) {
        table = (try enc.forChannel(it, e)) orelse return it.failCode(try std.fmt.allocPrint(a, "TCL LOOKUP ENCODING {s}", .{e}), "unknown encoding \"{s}\"", .{e});
    }
    try endEncoding(it, c);
    c.binary = bin;
    c.enc = table;
    c.enc_name = if (e.len == 0) "" else try a.dupe(u8, e);
    c.in_state = .{};
    c.out_state = .{};
}

/// Gives a standard channel the system encoding at its first write, as
/// Tcl makes the standard channels at their first use.
fn settleEncoding(it: *Interp, c: *Channel) Error!void {
    c.lazy_enc = false;
    if (eql(it.sys_encoding, "utf-8")) return;
    try setEncoding(it, c, it.sys_encoding);
}

/// Before a write to a file that has read ahead, the file goes back to
/// the place of the script and the read buffer empties, as in Tcl: after
/// `gets` on a file of `r+`, `puts` writes after the line and not at the
/// end of the bytes read ahead.
fn dropReadAhead(c: *Channel) void {
    if (c.kind != .file or c.mem or c.drv != null or c.filter != null or !c.readable) return;
    const back = c.rbuf.items.len - c.rpos + c.eof_drop;
    if (back == 0) return;
    switch (sys.seek(c.fd, -@as(i64, @intCast(back)), 1)) {
        .at => {},
        .err => return,
    }
    c.rbuf.clearRetainingCapacity();
    c.rpos = 0;
    c.at_eof = false;
    c.hit_eof = false;
    c.eof_drop = 0;
}

fn writeText(it: *Interp, c: *Channel, text: []const u8) Error!void {
    if (!c.writable) return it.fail("channel \"{s}\" wasn't opened for writing", .{c.name});
    dropReadAhead(c);
    if (c.lazy_enc) try settleEncoding(it, c);
    const a = it.alloc();
    const before = c.wbuf.items.len;
    if (c.enc) |e| {
        var lines: std.ArrayList(u8) = .empty;
        for (text) |ch| switch (ch) {
            '\n' => switch (c.output) {
                .cr => try lines.append(a, '\r'),
                .crlf => try lines.appendSlice(a, "\r\n"),
                else => try lines.append(a, ch),
            },
            else => try lines.append(a, ch),
        };
        // Tcl 9 encodes with the profile of the channel (TIP 656).
        if (it.tcl9()) {
            c.out_state.profile = c.profile orelse enc.defaultProfile(it);
            c.out_state.fail = null;
        }
        try enc.fromUtf(it, e, &c.out_state, lines.items, false, &c.wbuf);
        if (c.out_state.fail != null) {
            c.out_state.fail = null;
            const msg = "invalid or incomplete multibyte or wide character";
            return it.failCode("POSIX EILSEQ {" ++ msg ++ "}", "error writing \"{s}\": " ++ msg, .{c.name});
        }
    } else try writeBytes(it, c, text);
    c.wrote += c.wbuf.items.len -| before;
    const line = eql(c.buffering, "line") and std.mem.indexOfScalar(u8, text, '\n') != null;
    if (eql(c.buffering, "none")) return flushOut(it, c);
    try flushFull(it, c);
    // Line buffering writes the rest when it has a line end.
    if (line and std.mem.indexOfScalar(u8, c.wbuf.items, eolByte(c)) != null) try flushOut(it, c);
}

/// `puts` of a byte array. A channel with `-translation binary` gets the
/// bytes with no conversion. Another channel gets the string form.
fn writeData(it: *Interp, c: *Channel, v: Value, newline: bool) Error!void {
    if (!try rawOut(it, c)) {
        try writeText(it, c, try it.str(v));
        if (newline) try writeText(it, c, "\n");
        return;
    }
    try writeRaw(it, c, v.bytes.data, newline);
}

/// True when the output of `c` is its bytes with no conversion: a channel
/// with `-translation binary`.
fn rawOut(it: *Interp, c: *Channel) Error!bool {
    if (!c.writable) return it.fail("channel \"{s}\" wasn't opened for writing", .{c.name});
    if (c.lazy_enc) try settleEncoding(it, c);
    return c.enc == null and c.binary and c.output == .lf;
}

/// Writes bytes to a channel with `rawOut`.
fn writeRaw(it: *Interp, c: *Channel, data: []const u8, newline: bool) Error!void {
    dropReadAhead(c);
    try c.wbuf.appendSlice(it.alloc(), data);
    if (newline) try c.wbuf.append(it.alloc(), '\n');
    const line = eql(c.buffering, "line") and (newline or std.mem.indexOfScalar(u8, data, '\n') != null);
    if (eql(c.buffering, "none")) return flushOut(it, c);
    try flushFull(it, c);
    // Line buffering writes the rest when it has a line end.
    if (line and std.mem.indexOfScalar(u8, c.wbuf.items, eolByte(c)) != null) try flushOut(it, c);
}

fn writeBytes(it: *Interp, c: *Channel, text: []const u8) Error!void {
    const a = it.alloc();
    var i: usize = 0;
    // Tcl 9 writes a character above U+00FF to a channel with
    // -translation binary as an
    // error of the profile strict (tclIO.c: WriteChars, TIP 656).
    // A file in iso8859-1 by the system encoding keeps the question mark
    // unless the script set -profile strict.
    const strict9 = c.binary and (c.enc_name.len == 0 or c.profile != null) and it.tcl9() and (c.profile orelse enc.defaultProfile(it)) == .strict;
    while (i < text.len) : (i += 1) {
        var ch = text[i];
        if (strict9 and ch >= 0xC4) {
            const n = std.unicode.utf8ByteSequenceLength(ch) catch 1;
            if (n >= 2 and i + n <= text.len) {
                const cp = std.unicode.utf8Decode(text[i .. i + n]) catch 0;
                if (cp > 0xff) {
                    const msg = "invalid or incomplete multibyte or wide character";
                    return it.failCode("POSIX EILSEQ {" ++ msg ++ "}", "error writing \"{s}\": " ++ msg, .{c.name});
                }
            }
        }
        if (c.binary and ch >= 0xC0) {
            // The low byte of the character, as in Tcl.
            const n = std.unicode.utf8ByteSequenceLength(ch) catch 1;
            // iso8859-1 writes a character above U+00FF as a question mark.
            if (n >= 2 and i + n <= text.len and eql(c.enc_name, "iso8859-1")) {
                if (std.unicode.utf8Decode(text[i .. i + n])) |cp| {
                    try c.wbuf.append(a, if (cp > 0xff) '?' else @intCast(cp));
                    i += n - 1;
                    continue;
                } else |_| {}
            }
            if (n == 2 and i + 1 < text.len) {
                // Two bytes, also the form C0 80 of a NUL.
                try c.wbuf.append(a, (ch << 6) | (text[i + 1] & 63));
                i += 1;
                continue;
            }
            if (n > 2 and i + n <= text.len) {
                if (std.unicode.utf8Decode(text[i .. i + n])) |cp| {
                    try c.wbuf.append(a, @truncate(cp));
                    i += n - 1;
                    continue;
                } else |_| {}
            }
        }
        if (ch == '\n') switch (c.output) {
            .cr => ch = '\r',
            .crlf => try c.wbuf.append(a, '\r'),
            else => {},
        };
        try c.wbuf.append(a, ch);
    }
}

/// `puts` of the value `v` on a channel of this module. Gives false for
/// an unknown name.
pub fn putsValue(it: *Interp, name: []const u8, v: Value, newline: bool) Error!bool {
    if (v != .bytes) return putsTo(it, name, try it.str(v), newline);
    const c = it.chans.table.get(name) orelse return false;
    try sync(it, c);
    try notCopying(it, c, false, c.writable, "writing");
    try writeData(it, c, v, newline);
    return true;
}

/// `puts` on a channel of this module. Gives false for an unknown name.
pub fn putsTo(it: *Interp, name: []const u8, text: []const u8, newline: bool) Error!bool {
    const c = it.chans.table.get(name) orelse return false;
    try sync(it, c);
    try notCopying(it, c, false, c.writable, "writing");
    try writeText(it, c, text);
    if (newline) try writeText(it, c, "\n");
    return true;
}

fn parseMode(it: *Interp, text: []const u8) Error!struct { flags: sys.OpenFlags, read: bool, write: bool, append: bool, binary: bool = false } {
    var f: sys.OpenFlags = .{};
    // The flag b and BINARY give a channel with -translation binary.
    var bin = false;
    var r = false;
    var w = false;
    var ap = false;
    if ((text.len > 0 and std.ascii.isUpper(text[0])) or (text.len == 0 and it.tcl9())) {
        // Tcl 9.1 refuses a mode that two words give or that repeats
        // (tclIOCmd.c, ParseOpenModeList).
        var seen: [8][]const u8 = undefined;
        var seen_n: usize = 0;
        const words = it.list(.{ .str = text }) catch |e| {
            if (e == error.TclError) it.startContext("\n    while processing open access modes \"{s}\"", .{text});
            return e;
        };
        for (words) |v| {
            const m = try it.str(v);
            if (it.tcl9()) {
                const access = eql(m, "RDONLY") or eql(m, "WRONLY") or eql(m, "RDWR");
                if (access and (r or w)) {
                    const e = it.failCode("TCL OPENMODE INVALID", "invalid access mode \"{s}\": modes RDONLY, RDWR, and WRONLY cannot be combined", .{m});
                    it.startContext("\n    while processing open access modes \"{s}\"", .{text});
                    return e;
                }
                for (seen[0..seen_n]) |p| if (eql(p, m)) {
                    const e = it.failCode("TCL OPENMODE INVALID", "access mode \"{s}\" repeated", .{m});
                    it.startContext("\n    while processing open access modes \"{s}\"", .{text});
                    return e;
                };
                if (seen_n < seen.len) {
                    seen[seen_n] = m;
                    seen_n += 1;
                }
            }
            if (eql(m, "RDONLY")) {
                r = true;
            } else if (eql(m, "WRONLY")) {
                w = true;
            } else if (eql(m, "RDWR")) {
                r = true;
                w = true;
            } else if (eql(m, "APPEND")) {
                ap = true;
                f.append = true;
            } else if (eql(m, "CREAT")) {
                f.create = true;
            } else if (eql(m, "EXCL")) {
                f.exclusive = true;
            } else if (eql(m, "TRUNC")) {
                f.truncate = true;
            } else if (eql(m, "BINARY")) {
                bin = true;
            } else if (eql(m, "NONBLOCK")) {
                f.nonblock = true;
            } else if (!eql(m, "NOCTTY")) {
                if (!it.tcl9()) return it.failCode("TCL LOOKUP INDEX flag", "invalid access mode \"{s}\": must be RDONLY, WRONLY, RDWR, APPEND, BINARY, CREAT, EXCL, NOCTTY, NONBLOCK, or TRUNC", .{m});
                return it.failCode("TCL OPENMODE INVALID", "invalid access mode \"{s}\": must be APPEND, BINARY, CREAT, EXCL, NOCTTY, NONBLOCK, RDONLY, RDWR, TRUNC, or WRONLY", .{m});
            }
        }
        if (!r and !w) return if (it.tcl9()) it.fail("access mode must include either RDONLY, RDWR, or WRONLY", .{}) else it.fail("access mode must include either RDONLY, WRONLY, or RDWR", .{});
    } else {
        var body = text;
        if (std.mem.indexOfScalar(u8, body, 'b')) |k| {
            bin = true;
            body = try std.mem.concat(it.alloc(), u8, &.{ body[0..k], body[k + 1 ..] });
        }
        if (eql(body, "r")) {
            r = true;
        } else if (eql(body, "r+")) {
            r = true;
            w = true;
        } else if (eql(body, "w")) {
            w = true;
            f.create = true;
            f.truncate = true;
        } else if (eql(body, "w+")) {
            r = true;
            w = true;
            f.create = true;
            f.truncate = true;
        } else if (eql(body, "a")) {
            w = true;
            ap = true;
            f.create = true;
            f.append = true;
        } else if (eql(body, "a+")) {
            // The channel starts at the end, but with no O_APPEND: a seek
            // places the next write (ioCmd.test 13.11, Tcl bug 1773127).
            r = true;
            w = true;
            ap = true;
            f.create = true;
        } else return it.fail("illegal access mode \"{s}\"", .{text});
    }
    f.access = if (r and w) .read_write else if (w) .write else .read;
    return .{ .flags = f, .read = r, .write = w, .append = ap, .binary = bin };
}

/// True for the name of the null device of Windows: NUL in any case, with
/// or without the prefix \\.\ or //./.
pub fn isNullName(path: []const u8) bool {
    var name = path;
    if (std.mem.startsWith(u8, name, "\\\\.\\") or std.mem.startsWith(u8, name, "//./")) name = name[4..];
    return std.ascii.eqlIgnoreCase(name, "nul");
}

test "the null device of Windows" {
    try std.testing.expect(isNullName("NUL"));
    try std.testing.expect(isNullName("nul"));
    try std.testing.expect(isNullName("//./NUL"));
    try std.testing.expect(isNullName("\\\\.\\nul"));
    try std.testing.expect(!isNullName("nul.txt"));
    try std.testing.expect(!isNullName("dir/NUL"));
}

fn cmdOpen(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2 or argv.len > 4) return it.wrongArgs("open fileName ?access? ?permissions?");
    const a = it.alloc();
    const path = try it.str(argv[1]);
    // `exec` is absent, so a command pipeline is an error.
    const m = try parseMode(it, if (argv.len >= 3) try it.str(argv[2]) else "r");
    if (path.len > 0 and path[0] == '|') {
        // A command pipeline needs the capability `exec`.
        if (it.capabilities & @backingInt(interp.Capability.exec) == 0) return it.fail("couldn't open \"{s}\": command pipelines are not available", .{path});
        if (comptime !proc_ok) return it.fail("couldn't open \"{s}\": exec is not available on this target", .{path});
        // The ends of the channel, and the error output of the programs.
        try chanlimit.room(it, @as(usize, 1) + @intFromBool(m.read) + @intFromBool(m.write), "couldn't open \"{s}\"", .{path});
        const v = try proc_mod.openPipeline(it, path[1..], m.read, m.write);
        if (m.binary) if (it.chans.table.get(try it.str(v))) |c| setBinary(c);
        return v;
    }
    const zip = try vfs.gate(it, path, .channels, "couldn't open");
    if (zip) |h| if (!m.write) {
        const data = try vfs.read(it, h, "couldn't open", path);
        const c = try a.create(Channel);
        const name = try State.newName(it, a, "file");
        c.* = .{ .name = name, .fd = -1, .readable = true, .writable = false, .mem = true, .hit_eof = true };
        if (h.m) |mp| c.zip_point = mp.point;
        if (m.binary) setBinary(c);
        try c.rbuf.appendSlice(a, data);
        try it.chans.table.put(a, name, c);
        return .{ .str = c.name };
    };
    try chanlimit.room(it, 1, "couldn't open \"{s}\"", .{path});
    var perm: u32 = 0o666;
    // Host mode keeps the bits of set-user-ID, set-group-ID, and sticky, as
    // in Tcl. A script of a root folder makes no file with them.
    const keep: i32 = if (it.fs.host) 0o7777 else 0o777;
    if (argv.len == 4) perm = @intCast((try it.cInt(try it.modeValue(argv[3]))) & keep);
    // A Windows serial port, `COM3`, is a device of the system, so it
    // needs host mode.
    const win_port = if (comptime builtin.os.tag == .windows) serial.winPortPath(path) else null;
    if (win_port != null and !it.fs.host) return it.failCode("POSIX EACCES {permission denied}", "couldn't open \"{s}\": permission denied", .{path});
    // NUL is the null device of Windows, as /dev/null is on POSIX. A
    // root has no devices, so it needs host mode too.
    const win_null = comptime builtin.os.tag == .windows;
    const fd = if (zip) |h| try vfs.openWrite(it, h, path, m.flags) else if (win_port) |p| try serial.openWin(it, p, m.read, m.write) else if (win_null and it.fs.host and isNullName(path)) blk: {
        break :blk sys.win.fdOfHandle(try proc_mod.openNull(it)) orelse return it.fail("couldn't open \"{s}\": bad handle", .{path});
    } else blk: {
        try fsroot.noUser(it, path);
        // No name holds a NUL, as tclsh words it.
        if (std.mem.indexOfScalar(u8, path, 0) != null) return it.fail("couldn't open \"{s}\": filename is invalid on this platform", .{path});
        const rel = (try fsroot.normal(it, path)) orelse return it.failCode("POSIX EACCES {permission denied}", "couldn't open \"{s}\": permission denied", .{path});
        break :blk switch (try fsroot.openRel(it, rel, m.flags, perm)) {
            .fd => |x| x,
            .err => |e| return fsroot.posixError(it, e, try std.fmt.allocPrint(a, "couldn't open \"{s}\": ", .{path})),
        };
    };
    // A serial port goes into raw mode, as in Tcl.
    var tty: serial.Tty = .{};
    var port = win_port != null;
    if (comptime serial.supported) {
        port = port or serial.isPort(fd);
        if (win_port == null and port) serial.opened(fd, &tty, it.tcl9()) catch |e| {
            sys.close(fd);
            return e;
        };
    }
    const c = try a.create(Channel);
    const name = try State.fileName(it, a, fd);
    // A file writes the line end of the platform, as in Tcl: crlf on
    // Windows.
    c.* = .{ .name = name, .fd = fd, .readable = m.read, .writable = m.write, .append = m.append, .output = platform_eol, .tty = tty, .port = port };
    // A file in append mode starts at its end, so `tell` gives its size.
    if (m.append) _ = sys.seek(fd, 0, 2);
    // A new channel takes the system encoding, as in Tcl.
    if (!m.binary and !eql(it.sys_encoding, "utf-8")) try setEncoding(it, c, it.sys_encoding);
    if (m.binary) setBinary(c);
    try it.chans.table.put(a, name, c);
    return .{ .str = c.name };
}

/// A new channel is the first standard channel that a script closed, in
/// the order stdin, stdout, stderr, as Tcl_CreateChannel does (the manual
/// Tcl_StandardChannels; io-14.4, io-14.8, Tcl_Main-6.6): it gets that
/// name, so `open` gives `stdout` after `close stdout`. The caller gives
/// `c.name` after this call.
pub fn takeStd(it: *Interp, c: *Channel) Error!void {
    const s = &it.chans;
    if (s.std_closed == 0) return;
    for ([_][]const u8{ "stdin", "stdout", "stderr" }, 0..) |n, k| {
        const b: u3 = @as(u3, 1) << @intCast(k);
        if (s.std_closed & b == 0) continue;
        try s.table.put(it.alloc(), n, c);
        _ = s.table.orderedRemove(c.name);
        s.std_closed &= ~b;
        c.name = n;
        return;
    }
}

/// The close of a standard channel leaves its slot to the next new
/// channel.
fn dropStd(it: *Interp, c: *Channel) void {
    if (it.chans.table.get(c.name) == c) it.chans.std_closed |= stdBit(c.name);
}

/// The flag `b` or `BINARY` of `open`, for each kind of channel: a file
/// of the disk, a file of a zip mount, and a command pipeline.
fn setBinary(c: *Channel) void {
    c.binary = true;
    // Tcl reports the translation of a binary channel as lf.
    if (c.readable) c.input = .lf;
    c.output = .lf;
}

fn closeFds(it: *Interp, c: *Channel) void {
    c.copy_in = null;
    c.copy_out = null;
    if (c.filter) |f| {
        if (!c.write_closed) f.closeWrite(f, it, outFd(c));
        f.deinit(f, it);
        c.filter = null;
    }
    if (c.mem) return;
    if (c.dns_job) |j| {
        // The thread of the lookup ends with no one to read it.
        @as(*@import("dnsjob.zig").Job, @ptrCast(@alignCast(j))).release();
        c.dns_job = null;
    }
    serial.closing(c.fd, &c.tty);
    if (!c.read_closed or c.wfd < 0) sys.close(c.fd);
    if (c.wfd >= 0 and !c.write_closed) sys.close(c.wfd);
    // A command that runs now can still have the record: its reads and
    // writes fail, and do not go to a new file with the number.
    c.fd = -1;
    c.wfd = -1;
}

/// Takes the channel out of the table and the event loop, unless its name
/// is the name of another channel now.
fn unlist(it: *Interp, c: *Channel) void {
    if (it.chans.table.get(c.name) != c) return;
    event.unwatch(it, c.name);
    _ = it.chans.table.orderedRemove(c.name);
}

pub fn closeChan(it: *Interp, c: *Channel) Error!void {
    if (c.refs > 0) {
        // Another interp holds the channel: this interp lets it go.
        try flushOut(it, c);
        // A handler of the flush can have closed the channel.
        if (it.chans.table.get(c.name) != c) return;
        try letGo(it, c);
        c.refs -= 1;
        return;
    }
    if (c.link) |l| {
        if (l.others(c)) {
            const r = flushOut(it, c);
            if (it.chans.table.get(c.name) != c) return r;
            c.dropHandler(it);
            if (l.cur == c) if (c.drv) |d| d.vt.rewatch(d, it) catch {};
            try letGo(it, c);
            leave(it, c);
            return r;
        }
        try sync(it, c);
        endLink(it, c);
    }
    // The channel leaves the table first, as in Tcl: a handler that runs
    // in the close finds no channel, so the close runs one time.
    if (!c.draining) dropStd(it, c);
    unlist(it, c);
    var r: Error!void = if (c.writable and !c.draining) endEncoding(it, c) else {};
    if (c.writable and c.eof_out != 0 and !c.draining) {
        c.wbuf.append(it.alloc(), c.eof_out) catch |e| {
            r = e;
        };
        c.eof_out = 0;
    }
    // The close writes the output that waits.
    const waited = if (c.drv) |d| d.waits else false;
    if (waited) c.drv.?.waits = false;
    const w = flushOut(it, c);
    if (waited) if (c.drv) |d| d.vt.rewatch(d, it) catch {};
    if (r) |_| {
        r = w;
    } else |_| {}
    if (c.wbuf.items.len > 0 and !c.blocking and !c.draining) {
        // The channel leaves the table of the script under a name that
        // no script can give, and the event loop ends the write.
        if (!it.chans.table.contains(c.name)) event.unwatch(it, c.name);
        errdefer closeFds(it, c);
        c.name = try std.fmt.allocPrint(it.alloc(), "\x00drain{d}", .{State.number(it, .next)});
        c.draining = true;
        c.copy_in = null;
        c.copy_out = null;
        c.handlers = null;
        try it.chans.table.put(it.alloc(), c.name, c);
        try event.watch(it, c.name);
        return;
    }
    closeFds(it, c);
    // The flush can have asked for a write event.
    if (!it.chans.table.contains(c.name)) event.unwatch(it, c.name);
    endServer(c);
    if (c.draining) return;
    try r;
    if (c.late) |f| return sysError(it, f, "");
    if (comptime proc_ok) {
        if (c.pty) {
            pty_mod.hangup(it, c);
        } else if (c.pids.len > 0) try proc_mod.reap(it, c);
    }
}

/// Gives each terminal of the process its first settings.
pub const resetAll = serial.resetAll;

/// Ends the terminal options of the channels of `it` and its children,
/// and gives each terminal of the process its first settings, for a
/// program that ends with its channels open.
pub fn resetTerminals(it: *Interp) void {
    endTerminals(it);
    serial.resetAll();
}

fn endTerminals(it: *Interp) void {
    // A flush can run a handler that changes the table.
    var i: usize = 0;
    while (i < it.chans.table.count()) : (i += 1) {
        const c = it.chans.table.values()[i];
        if (c.mem or (c.tty.id == 0 and c.tty.close == .default)) continue;
        flushOut(it, c) catch {};
        serial.endOutput(c.fd, &c.tty);
    }
    var kids = it.children.valueIterator();
    while (kids.next()) |k| endTerminals(k.*.it);
}

/// Takes the standard channels out of `it` with their descriptors open,
/// for an embedder that keeps them after the interp.
pub fn dropStdio(it: *Interp) void {
    for ([_][]const u8{ "stdin", "stdout", "stderr" }) |n| {
        const c = it.chans.table.get(n) orelse continue;
        _ = it.chans.table.orderedRemove(n);
        // Another interp that holds the channel ends the options.
        if (c.refs > 0) c.refs -= 1 else if (!c.mem) serial.closing(c.fd, &c.tty);
    }
}

/// `it` no longer holds `c`, which another interpreter holds. The maker
/// of a server socket still accepts its connections.
fn letGo(it: *Interp, c: *Channel) Error!void {
    if (c.maker == it) try it.chans.servers.put(it.alloc(), c.name, c) else event.unwatch(it, c.name);
    c.dropHandler(it);
    _ = it.chans.table.orderedRemove(c.name);
}

/// The end of a server socket: its maker waits for no connection any
/// more, and the sockets of its other addresses close. They are in the
/// table of the maker.
fn endServer(c: *Channel) void {
    const m = c.maker orelse return;
    event.unwatch(m, c.name);
    _ = m.chans.servers.orderedRemove(c.name);
    var next = c.sibling;
    while (next) |sib| : (next = sib.sibling) {
        sys.close(sib.fd);
        event.unwatch(m, sib.name);
        _ = m.chans.table.orderedRemove(sib.name);
    }
    c.sibling = null;
}

/// The maker of the server socket `c` ends, and another interpreter
/// holds `c`. The sockets of the other addresses end with the maker.
fn makerGone(c: *Channel) void {
    c.maker = null;
    c.sibling = null;
}

/// Closes all channels when the interpreter ends, the newest one first.
/// The end of a channel can run a handler that opens or closes others, so
/// each channel leaves the table before its end. `chan create` and `chan
/// push` fail while it runs, so the loop ends.
pub fn closeAll(it: *Interp) void {
    it.chans.ending = true;
    defer it.chans.ending = false;
    while (it.chans.table.pop()) |kv| {
        const c = kv.value;
        flushOut(it, c) catch {};
        if (c.refs > 0) {
            c.dropHandler(it);
            c.refs -= 1;
            if (c.maker == it) makerGone(c);
            continue;
        }
        if (c.link) |l| {
            if (c.maker == it) makerGone(c);
            if (l.others(c)) {
                c.dropHandler(it);
                leave(it, c);
                continue;
            }
            endLink(it, c);
        }
        // The descriptors 0, 1, and 2 of `useStdio` belong to the process,
        // which writes to them after the interp: the report of the leak
        // check of a Debug build goes to stderr at the exit. In a sandbox
        // child of Windows, stdout and stderr are one handle, so a close of
        // stdout here made that write raise STATUS_INVALID_HANDLE. A close
        // of `stdout` by a script still closes it.
        if (!c.mem and c.filter == null and c.wfd < 0 and c.fd >= 0 and c.fd <= 2) {
            // The terminal gets its input mode back, as at a close.
            serial.closing(c.fd, &c.tty);
            continue;
        }
        closeFds(it, c);
        if (c.maker != it) endServer(c);
        if (comptime proc_ok) {
            if (c.pids.len > 0) proc_mod.abandon(c);
        }
    }
    it.chans.table = .empty;
    for (it.chans.servers.values()) |c| {
        makerGone(c);
        if (c.idle) if (c.link) |l| l.drop(c);
    }
    it.chans.servers = .empty;
    for (it.chans.lent.items) |c| if (c.idle) {
        c.idle = false;
        if (c.link) |l| l.drop(c);
    };
    it.chans.lent = .empty;
    ownerGone(it);
}

/// The interpreter `gone` ends. A channel that it made, or that has a
/// transform of it, and that another interpreter holds now, loses the
/// handler (ztcl#2579). `gone` has no children any more, and an
/// interpreter with no handler has nothing to look for.
fn ownerGone(gone: *Interp) void {
    if (!gone.chans.handles) return;
    var root = gone;
    while (root.parent) |p| root = p;
    if (root != gone) ownerGoneIn(root, gone);
}

fn ownerGoneIn(it: *Interp, gone: *Interp) void {
    for (it.chans.table.values()) |c| {
        refl_mod.ownerGone(c, gone);
        xform_mod.ownerGone(c, gone);
    }
    var kids = it.children.valueIterator();
    while (kids.next()) |k| ownerGoneIn(k.*.it, gone);
}

/// Adds a channel on an open descriptor. `prefix` starts its name.
pub fn adopt(it: *Interp, prefix: []const u8, fd: i32, readable: bool, writable: bool) Error!*Channel {
    const a = it.alloc();
    const c = try a.create(Channel);
    const name = try State.newName(it, a, prefix);
    c.* = .{ .name = name, .fd = fd, .readable = readable, .writable = writable };
    try it.chans.table.put(a, name, c);
    return c;
}

/// Makes `stdin`, `stdout`, and `stderr` channels on the descriptors 0,
/// 1, and 2 of the process. A `ztcl` program that acts as `tclsh` calls it.
/// Without this call the three names are not channels, and `puts`
/// writes to the callback of the embedder.
pub fn useStdio(it: *Interp) Error!void {
    it.chans.std_on = true;
    const a = it.alloc();
    const specs = [_]struct { []const u8, i32, bool }{ .{ "stdin", 0, true }, .{ "stdout", 1, false }, .{ "stderr", 2, false } };
    for (specs) |sp| {
        const c = try a.create(Channel);
        // The output writes the line end of the platform, as in Tcl:
        // crlf on Windows (#1625).
        c.* = .{ .name = sp[0], .fd = sp[1], .readable = sp[2], .writable = !sp[2], .kind = .pipe, .output = platform_eol };
        c.lazy_enc = sp[1] != 0;
        if (sp[1] == 1) c.buffering = "line";
        if (sp[1] == 2) c.buffering = "none";
        // A standard channel on a socket is a socket channel, with
        // -peername and -sockname, as in Tcl (unixInit.test 1.2).
        if (comptime @import("builtin").os.tag != .windows) {
            if (sys.sockName(sp[1]) != null) c.kind = .socket;
        }
        try it.chans.table.put(a, sp[0], c);
    }
}

/// Adds a channel that no script can name.
pub fn adoptHidden(it: *Interp, fd: i32) Error!*Channel {
    const a = it.alloc();
    const c = try a.create(Channel);
    const name = try std.fmt.allocPrint(a, "\x00sib{d}", .{State.number(it, .next)});
    c.* = .{ .name = name, .fd = fd, .readable = false, .writable = false };
    try it.chans.table.put(a, name, c);
    return c;
}

/// Checks the end of a background connect with no wait.
pub fn progress(it: *Interp, c: *Channel) void {
    if (c.dns_job != null) {
        var r = [_]sys.Want{.{ .fd = c.fd, .read = true }};
        sys.poll(it.alloc(), &r, 0);
        if (!r[0].can_read) return;
        @import("sock.zig").finishLookup(it, c);
        if (!c.connecting) return;
    }
    var w = [_]sys.Want{.{ .fd = c.fd, .write = true }};
    sys.poll(it.alloc(), &w, 0);
    if (w[0].can_write) connected(c);
}

/// Removes the channel `name` from the table of `it` and from the event
/// loop with no close. Gives the record, or null. `thread::detach` uses
/// it.
pub fn release(it: *Interp, name: []const u8) ?*Channel {
    const c = it.chans.table.get(name) orelse return null;
    // Another heap has a record with this name.
    if (c.link != null) return null;
    event.unwatch(it, name);
    _ = it.chans.table.orderedRemove(name);
    return c;
}

/// Adds a channel record to the table of `it` under its name.
/// `thread::attach` uses it.
pub fn install(it: *Interp, c: *Channel) Error!void {
    try it.chans.table.put(it.alloc(), c.name, c);
}

pub fn lookup(it: *Interp, name: []const u8) ?*Channel {
    return synced(it, name);
}

/// The names of the channels of `it` that match `pat`, for `chan names`
/// and `file channels`. A child has the standard channels of the
/// embedder without an entry in its table: they count as well. A name
/// with a leading zero byte is a channel that no script can name.
pub fn channelNames(it: *Interp, pat: ?[]const u8) Error!Value {
    var out: std.ArrayList(Value) = .empty;
    for ([_][]const u8{ "stderr", "stdin", "stdout" }) |n| {
        if (!virtualStd(it, n)) continue;
        if (pat) |q| if (!cmds.globMatch(q, n, false)) continue;
        try out.append(it.alloc(), .{ .str = n });
    }
    for (it.chans.table.keys()) |k| {
        if (k.len > 0 and k[0] == 0) continue;
        if (pat) |q| if (!cmds.globMatch(q, k, false)) continue;
        try out.append(it.alloc(), .{ .str = k });
    }
    return value.wrapList(it.alloc(), out.items);
}

/// The channel `name` of `it`, or its server socket that only others hold.
fn heldOrServer(it: *Interp, name: []const u8) ?*Channel {
    return it.chans.table.get(name) orelse it.chans.servers.get(name);
}

/// What the event loop waits for on a channel, or null.
pub fn wanted(it: *Interp, name: []const u8) ?struct { fd: i32, wfd: i32, read: bool, write: bool, ready: bool } {
    const c = synced(it, name) orelse return null;
    // A channel of a C package or a reflected channel has no
    // descriptor: see `extReady`.
    if (c.drv != null) return null;
    if (c.kind == .server) return .{ .fd = c.fd, .wfd = c.fd, .read = true, .write = false, .ready = false };
    // A lookup of `socket -async`: the pipe of its end.
    if (c.dns_job != null) return .{ .fd = c.fd, .wfd = c.fd, .read = true, .write = false, .ready = false };
    const h = c.on(it);
    const r = h.read != null;
    const pending = c.wbuf.items.len > 0 and !c.blocking;
    const w = h.write != null or c.connecting or pending;
    if (!r and !w) return null;
    const held = if (c.filter) |f| if (f.buffered) |b| b(f) else false else false;
    const has_data = (c.rpos < c.rbuf.items.len and !c.blocked) or held;
    return .{ .fd = c.fd, .wfd = outFd(c), .read = r and !c.hit_eof, .write = w, .ready = r and (has_data or c.hit_eof) };
}

/// The descriptors of a channel for `vwait -readable` or `-writable`,
/// and whether it can read now from its buffer. Null for a channel with
/// no descriptor, which `vwait` takes as ready.
pub fn probeFds(it: *Interp, name: []const u8) ?struct { fd: i32, wfd: i32, ready: bool } {
    const c = synced(it, name) orelse return null;
    if (c.drv != null) return null;
    const held = if (c.filter) |f| if (f.buffered) |b| b(f) else false else false;
    const has_data = (c.rpos < c.rbuf.items.len and !c.blocked) or held;
    return .{ .fd = c.fd, .wfd = outFd(c), .ready = has_data or c.hit_eof };
}

/// Runs the handlers of a channel that is ready. `cur` runs the loop.
pub fn serve(cur: *Interp, it: *Interp, name: []const u8, can_read: bool, can_write: bool) Error!bool {
    const c = synced(it, name) orelse return false;
    var ran = false;
    if (c.kind == .server) {
        const conn = try @import("sock.zig").nextConn(it, c) orelse return false;
        if (!chanlimit.has(it, 1)) {
            // The peer sees the end of the connection, and the port goes on.
            sys.close(conn.fd);
            return false;
        }
        const n = try adopt(it, "sock", conn.fd, true, true);
        n.kind = .socket;
        var text: std.ArrayList(u8) = .empty;
        try text.appendSlice(it.alloc(), c.accept);
        try text.print(it.alloc(), " {s} {s} {d}", .{ n.name, try @import("sock.zig").addrText(it, conn.peer), conn.peer.port });
        switch (try event.runHandler(cur, it, text.items)) {
            .ok, .gone => {},
            // A failed accept command closes the connection.
            .failed => if (it.chans.table.get(n.name) == n) closeChan(it, n) catch {},
        }
        return true;
    }
    if (c.dns_job != null) {
        if (c.kind != .socket) {
            // A lookup of `ztcl::dns resolve`, with its script.
            if (comptime !@import("build_options").mod_dns) return false;
            return can_read and try @import("dnscmd.zig").deliver(cur, it, c);
        }
        if (can_read) @import("sock.zig").finishLookup(it, c);
        // The handlers wait for the end of the connect.
        return false;
    }
    if (can_write and c.connecting) {
        connected(c);
        // A failed address started the connect to the next one: the
        // handlers wait for the end of that one, as Tcl runs them only
        // after the last address (socket.test 14.2, where localhost has
        // ::1 and 127.0.0.1 on macOS).
        if (c.connecting) return false;
        if (c.fail == null and !@import("sock.zig").checkPeer(it, c)) {
            // The policy does not allow the address of the connection.
            sys.shutdown(c.fd, 0);
            sys.shutdown(c.fd, 1);
            c.fail = .{ .name = "EACCES", .text = "permission denied" };
        }
    }
    if (can_write and c.wbuf.items.len > 0 and !c.blocking) {
        flushOut(it, c) catch {
            // A write after a failed connect: the error of the write.
            if (c.fail != null) c.late = notConn(it);
        };
        if (c.draining and c.wbuf.items.len == 0) {
            c.draining = false;
            closeChan(it, c) catch {};
            return true;
        }
        if (c.wbuf.items.len == 0 and c.on(it).read == null and c.on(it).write == null) event.unwatch(it, c.name);
        ran = true;
    }
    const first = c.on(it).write_first;
    for ([2]bool{ !first, first }) |readable| {
        if (!(if (readable) can_read else can_write)) continue;
        const h = c.on(it);
        const script = (if (readable) h.read else h.write) orelse continue;
        ran = true;
        switch (try event.runHandler(cur, it, script)) {
            .ok => {},
            .gone => return true,
            .failed => if (it.chans.table.get(name) == c) {
                try c.setHandler(it, readable, null);
            },
        }
        if (it.chans.table.get(name) != c) return ran;
    }
    return ran;
}

pub fn cmdFileevent(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 3 and argv.len != 4) {
        // `chan event` calls this with the word "event" first.
        if (eql(try it.str(argv[0]), "event")) return it.wrongArgs("chan event channelId event ?script?");
        return it.wrongArgs("fileevent channelId event ?script?");
    }
    const ev = try it.str(argv[2]);
    // A unique prefix names the event, as in Tcl: `fileevent $f read`.
    const readable = ev.len > 0 and std.mem.startsWith(u8, "readable", ev);
    if (!readable and !(ev.len > 0 and std.mem.startsWith(u8, "writable", ev))) return it.failWord("TCL LOOKUP INDEX {event name}", ev, "bad event name \"{s}\": must be readable or writable", .{ev});
    const c = try find(it, argv[1]);
    if (readable and !c.readable) return it.fail("channel is not readable", .{});
    if (!readable and !c.writable) return it.fail("channel is not writable", .{});
    if (argv.len == 3) return .{ .str = (if (readable) c.on(it).read else c.on(it).write) orelse "" };
    const script = try it.str(argv[3]);
    if (script.len == 0) {
        try c.setHandler(it, readable, null);
        if (c.on(it).read == null and c.on(it).write == null and !c.connecting) event.unwatch(it, c.name);
    } else {
        try c.setHandler(it, readable, try it.alloc().dupe(u8, script));
        try event.watch(it, c.name);
    }
    if (c.drv) |d| try d.vt.rewatch(d, it);
    return Value.empty;
}

fn cmdFblocked(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2) return it.wrongArgs("fblocked channelId");
    const c = try find(it, argv[1]);
    if (!c.readable) return it.fail("channel \"{s}\" wasn't opened for reading", .{c.name});
    return .{ .int = @intFromBool(c.blocked) };
}

fn cmdClose(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2 and argv.len != 3) return it.wrongArgs("close channelId ?direction?");
    if (argv.len == 2 and virtualStd(it, try it.str(argv[1]))) {
        it.chans.std_closed |= stdBit(try it.str(argv[1]));
        return Value.empty;
    }
    const c = try find(it, argv[1]);
    if (argv.len == 3) {
        const dir = try it.str(argv[2]);
        const rd = dir.len > 0 and std.mem.startsWith(u8, "read", dir);
        if (!rd and !(dir.len > 0 and std.mem.startsWith(u8, "write", dir))) return it.failCode("TCL LOOKUP INDEX direction", "bad direction \"{s}\": must be read or write", .{dir});
        if (rd and !c.readable) return it.fail("Half-close of read-side not possible, side not opened or already closed", .{});
        if (!rd and !c.writable) return it.fail("Half-close of write-side not possible, side not opened or already closed", .{});
        if (c.readable and c.writable) {
            if (rd) {
                c.readable = false;
                c.read_closed = true;
                c.dropSide(true);
                if (c.kind == .socket) sys.shutdown(c.fd, 0) else if (c.wfd >= 0) sys.close(c.fd);
            } else {
                try flushOut(it, c);
                if (c.filter) |f| f.closeWrite(f, it, outFd(c));
                c.writable = false;
                c.write_closed = true;
                c.dropSide(false);
                if (c.kind == .socket) sys.shutdown(c.fd, 1) else if (c.wfd >= 0) sys.close(c.wfd);
            }
            return Value.empty;
        }
    }
    it.chans.close_error = null;
    try closeChan(it, c);
    // An error of `finalize` is the error of `close`.
    if (it.chans.close_error) |fe| {
        it.chans.close_error = null;
        it.result = fe.result;
        it.err.code = fe.code;
        return error.TclError;
    }
    return Value.empty;
}

fn cmdFlush(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2) return it.wrongArgs("flush channelId");
    const name = try it.str(argv[1]);
    if (virtualStd(it, name)) {
        if (eql(name, "stdin")) return it.fail("channel \"stdin\" wasn't opened for writing", .{});
        return Value.empty;
    }
    const c = try find(it, argv[1]);
    if (!c.writable) return it.fail("channel \"{s}\" wasn't opened for writing", .{name});
    try notCopying(it, c, false, true, "flushing");
    flushOut(it, c) catch |e| {
        // The error of `flush` names the flush, as in Tcl.
        if (e == error.TclError) {
            const msg = it.str(it.result) catch return e;
            if (std.mem.startsWith(u8, msg, "error writing ")) it.result = .{ .str = try std.fmt.allocPrint(it.alloc(), "error flushing {s}", .{msg["error writing ".len..]}) };
        }
        return e;
    };
    return Value.empty;
}

fn cmdEof(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2) return it.wrongArgs("eof channelId");
    const c = try find(it, argv[1]);
    return .{ .int = @intFromBool(c.at_eof) };
}

fn cmdGets(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2 and argv.len != 3) return it.wrongArgs("gets channelId ?varName?");
    const c = try find(it, argv[1]);
    // The error of an invalid byte in a line has no -data (io-75.14).
    const g = readLine(it, c) catch |err| {
        it.err.data = null;
        return err;
    };
    if (argv.len == 3) {
        try it.setVar(try it.str(argv[2]), .{ .str = g.line });
        return .{ .int = if (g.got_any) @intCast(cmds.charCount(g.line)) else -1 };
    }
    return .{ .str = g.line };
}

const Line = struct { line: []const u8, got_any: bool };

/// Reads one line of `c` for `gets`. `got_any` is false at the end of
/// the data, or for a partial line of a channel that does not block.
/// Drops the LF after a CR that ended the last line of `gets` in the
/// mode auto, when the LF came in a later read of the channel.
fn dropAutoLf(c: *Channel, unit: usize) void {
    if (!c.auto_cr or c.rpos >= c.rbuf.items.len) return;
    c.auto_cr = false;
    if (c.input == .auto and c.rbuf.items[c.rpos] == '\n') c.rpos += unit;
}

fn readLine(it: *Interp, c: *Channel) Error!Line {
    if (!c.readable) return it.fail("channel \"{s}\" wasn't opened for reading", .{c.name});
    try notCopying(it, c, true, false, "reading");
    try flushForRead(it, c);
    c.blocked = false;
    clearEof(c);
    var scan: usize = c.rpos;
    var end: ?usize = null;
    // In `unicode` (UTF-16), a line end is a unit of two bytes, at an
    // even offset from the read position.
    const unit: usize = if (c.enc != null and c.enc.? == .utf16) 2 else 1;
    var short = false;
    while (true) {
        dropAutoLf(c, unit);
        if (scan < c.rpos) scan = c.rpos;
        var k = scan;
        while (k + unit <= c.rbuf.items.len) : (k += unit) {
            const ch = c.rbuf.items[k];
            if (unit == 2 and c.rbuf.items[k + 1] != 0) continue;
            // A lone `\n` is data in the modes cr and crlf, as in Tcl.
            if ((ch == '\n' and c.input != .cr and c.input != .crlf) or (ch == '\r' and (c.input == .cr or c.input == .auto))) {
                end = k;
                break;
            }
            if (ch == '\r' and c.input == .crlf and k + unit < c.rbuf.items.len and c.rbuf.items[k + unit] == '\n') {
                end = k;
                break;
            }
        }
        if (end != null) break;
        // A channel that does not block stops at a short read with no
        // line end, as Tcl does: the partial line waits for more data.
        if (short) {
            c.blocked = true;
            break;
        }
        scan = k - c.rpos;
        if (!try fill(it, c)) break;
        short = !c.blocking and c.rbuf.items.len < c.rbuf.capacity;
    }
    var line: []const u8 = undefined;
    var got_any = true;
    if (end) |e| {
        line = try decode(it, c, c.rbuf.items[c.rpos..e], true);
        var next = e + unit;
        if (c.rbuf.items[e] == '\r' and next < c.rbuf.items.len and c.rbuf.items[next] == '\n' and c.input != .cr) next += unit;
        c.auto_cr = c.input == .auto and c.rbuf.items[e] == '\r' and next >= c.rbuf.items.len and !c.at_eof;
        c.rpos = next;
    } else if (c.blocked) {
        // A partial line stays in the buffer for the next call. A bad
        // byte in it with the profile strict is the error now: the line
        // cannot end, as in Tcl 9 (io-75.6.3). A character cut at the
        // end waits for its next bytes.
        if (it.tcl9() and (c.profile orelse enc.defaultProfile(it)) == .strict) {
            const pend = c.rbuf.items[c.rpos..];
            _ = try decode(it, c, pend[0 .. pend.len - partialTail(pend)], true);
        }
        got_any = false;
        line = "";
    } else {
        got_any = c.rpos < c.rbuf.items.len;
        line = try decode(it, c, c.rbuf.items[c.rpos..], true);
        c.rpos = c.rbuf.items.len;
        c.at_eof = true;
    }
    return .{ .line = line, .got_any = got_any };
}

/// The count of bytes at the end that start a UTF-8 character and do
/// not complete it.
fn partialTail(raw: []const u8) usize {
    var back: usize = 1;
    while (back <= 3 and back <= raw.len) : (back += 1) {
        const ch = raw[raw.len - back];
        if (ch < 0x80) return 0;
        if (ch >= 0xC0) {
            const need: usize = if (ch >= 0xF0) 4 else if (ch >= 0xE0) 3 else 2;
            return if (need > back) back else 0;
        }
    }
    return 0;
}

/// The span of the bytes of `raw` that `read` gives for `n` characters:
/// a count of characters after the translation of the line ends and the
/// decoding of UTF-8, as in Tcl. CR LF in `auto` and `crlf` is one
/// character. `more` is true when the span stops at a CR or at the start
/// of a character whose next bytes have not come yet, and the data has
/// no end (`at_eof` false): the next byte decides what the CR is.
const CharSpan = struct { end: usize, chars: usize, more: bool };

fn charSpan(c: *const Channel, raw: []const u8, n: usize, at_eof: bool) CharSpan {
    var i: usize = 0;
    var k: usize = 0;
    while (i < raw.len and k < n) : (k += 1) {
        const b = raw[i];
        if (b == '\r' and (c.input == .auto or c.input == .crlf)) {
            if (i + 1 == raw.len and !at_eof) return .{ .end = i, .chars = k, .more = true };
            i += if (i + 1 < raw.len and raw[i + 1] == '\n') 2 else 1;
            continue;
        }
        if (c.binary or b < 0x80) {
            i += 1;
            continue;
        }
        const len = std.unicode.utf8ByteSequenceLength(b) catch 1;
        if (i + len > raw.len) {
            if (!at_eof) return .{ .end = i, .chars = k, .more = true };
            // A sequence that the end of the file cuts: each of its
            // bytes is one character, as each invalid byte is.
            i += 1;
            continue;
        }
        // A surrogate half in its three-byte form and C0 80 are one
        // character each. Each byte of another invalid sequence is one.
        const seq = raw[i .. i + len];
        const one = len > 1 and (!std.meta.isError(std.unicode.wtf8Decode(seq)) or (len == 2 and seq[0] == 0xC0 and seq[1] == 0x80));
        i += if (one) len else 1;
    }
    return .{ .end = i, .chars = k, .more = false };
}

/// The count of bytes of `raw` before its first invalid UTF-8 sequence.
fn firstInvalid(raw: []const u8) usize {
    var i: usize = 0;
    while (i < raw.len) {
        if (invalidAt(raw, i, true)) return i;
        i += if (raw[i] < 0x80) 1 else std.unicode.utf8ByteSequenceLength(raw[i]) catch unreachable;
    }
    return i;
}

/// True when the bytes of `raw` at `i` start no valid character. A
/// sequence that the buffer cuts is valid until the end of the file.
fn invalidAt(raw: []const u8, i: usize, at_eof: bool) bool {
    const b = raw[i];
    if (b < 0x80) return false;
    const len = std.unicode.utf8ByteSequenceLength(b) catch return true;
    if (i + len > raw.len) return at_eof;
    return std.meta.isError(std.unicode.utf8Decode(raw[i .. i + len]));
}

/// True when the read buffer of `c` has fewer than `n` characters for
/// `read`. A channel with an encoding of `readTable` counts bytes here.
fn readShort(c: *const Channel, n: usize) bool {
    const raw = c.rbuf.items[c.rpos..];
    // Each character has at least one byte, so fewer bytes than n are
    // short with no scan.
    if (c.enc != null or raw.len < n) return raw.len < n;
    const r = charSpan(c, raw, n, c.hit_eof);
    return r.chars < n or r.more;
}

fn cmdRead(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    var args = argv[1..];
    var nonl = false;
    if (args.len > 0 and eql(try it.str(args[0]), "-nonewline")) {
        nonl = true;
        args = args[1..];
    }
    if (args.len < 1 or args.len > 2) return it.wrongArgs("read channelId ?numChars?\" or \"read ?-nonewline? channelId");
    const c = try find(it, args[0]);
    if (!c.readable) return it.fail("channel \"{s}\" wasn't opened for reading", .{c.name});
    try notCopying(it, c, true, false, "reading");
    try flushForRead(it, c);
    c.blocked = false;
    clearEof(c);
    var want: ?usize = null;
    if (args.len == 2) {
        // Tcl gives this text and code for each count that is no
        // integer of 0 or more.
        const n = it.int(args[1]) catch return it.failCode("TCL VALUE NUMBER", "expected non-negative integer but got \"{s}\"", .{try it.str(args[1])});
        if (n < 0) return it.failCode("TCL VALUE NUMBER", "expected non-negative integer but got \"{s}\"", .{try it.str(args[1])});
        want = @intCast(n);
    }
    if (want == null and c.blocking) try reserveRest(it, c);
    while (want == null or readShort(c, want.?)) {
        if (!try fill(it, c)) break;
        // A channel that does not block stops at a short read, as Tcl
        // does: a read that left free space in the buffer. The end of
        // the file shows at the next read.
        if (!c.blocking and c.rbuf.items.len < c.rbuf.capacity) break;
    }
    dropAutoLf(c, if (c.enc != null and c.enc.? == .utf16) 2 else 1);
    if (c.enc) |e| return readTable(it, c, e, want, nonl);
    var raw = c.rbuf.items[c.rpos..];
    if (want) |n| {
        const r = charSpan(c, raw, n, c.hit_eof);
        if (r.end < raw.len) {
            // A CR at the end of the count needs the next character to be
            // one: with the strict profile of Tcl 9, an invalid byte there
            // is the error of this read, with the text before as its -data
            // (Tcl bug 73bb42fb).
            const cr = !c.binary and (c.input == .auto or c.input == .crlf) and r.end > 0 and raw[r.end - 1] == '\r';
            const end = if (cr and it.tcl9() and (c.profile orelse enc.defaultProfile(it)) == .strict and invalidAt(raw, r.end, c.hit_eof)) r.end + 1 else r.end;
            raw = raw[0..end];
            // A CR or a part of a character waits for its next byte.
            if (r.more) c.blocked = true;
        } else c.at_eof = c.hit_eof;
    } else c.at_eof = c.hit_eof;
    if (!c.binary and !c.hit_eof and c.rpos + raw.len == c.rbuf.items.len) {
        // The first bytes of a character with no end yet stay in the
        // buffer until more data arrives.
        const cut = partialTail(raw);
        if (cut > 0) {
            raw = raw[0 .. raw.len - cut];
            c.blocked = true;
        }
    }
    if (c.binary and c.input == .lf) return readData(it, c, raw, nonl);
    const at = c.rpos;
    c.rpos += raw.len;
    c.auto_cr = c.input == .auto and !c.binary and raw.len > 0 and raw[raw.len - 1] == '\r' and c.rpos >= c.rbuf.items.len;
    // The slice ends at a character, or at the end of the input: a
    // partial character at its end waits in the buffer above, so a cut
    // sequence in it is invalid.
    var text = translate(it, c, raw, c.binary, true) catch |err| {
        if (it.err.data == null) return err;
        // Tcl 9 (TIP 656): the read stops at the invalid byte, and the
        // next read meets it again.
        const good = firstInvalid(raw);
        c.rpos = at + good;
        // The read stopped before the end of the input (io-75.8).
        c.at_eof = false;
        // A channel that does not block gives the text before the byte
        // first, and the error at the next read, with no -data
        // (io-75.13).
        if (!c.blocking) {
            it.err.data = null;
            if (good > 0) {
                it.result = .{ .str = "" };
                var t = try translate(it, c, raw[0..good], c.binary, true);
                if (nonl and t.len > 0 and t[t.len - 1] == '\n') t = t[0 .. t.len - 1];
                return .{ .str = t };
            }
            return err;
        }
        // The CR before the invalid byte waits for a next character, so
        // it is not in the -data of the error.
        if (it.err.data) |d| if (d == .str and d.str.len > 0 and d.str[d.str.len - 1] == '\r' and (c.input == .auto or c.input == .crlf)) {
            it.err.data = .{ .str = d.str[0 .. d.str.len - 1] };
        };
        return err;
    };
    if (nonl and text.len > 0 and text[text.len - 1] == '\n') text = text[0 .. text.len - 1];
    return .{ .str = text };
}

/// The result of `read` on a channel with `-translation binary`: a byte
/// array of `raw`, the bytes at the read position. When `raw` is all of
/// the read buffer, the value gets the block of the buffer, and the
/// channel starts a new buffer. A read to the end of a file thus copies
/// no byte. Other bytes are copied, because the next fill moves the rest
/// of the buffer to its start.
fn readData(it: *Interp, c: *Channel, raw: []const u8, nonl: bool) Error!Value {
    var data = raw;
    if (!c.mem and c.rpos == 0 and raw.len == c.rbuf.items.len and raw.len >= 16384) {
        c.rbuf = .empty;
    } else {
        c.rpos += raw.len;
        data = try it.alloc().dupe(u8, raw);
    }
    if (nonl and data.len > 0 and data[data.len - 1] == '\n') data = data[0 .. data.len - 1];
    if (data.len == 0) return Value.empty;
    return value.newBytes(it.alloc(), data);
}

/// Reads up to `dst.len` bytes of the channel `v` into `dst`, for
/// `ztcl::tensor read`, and gives the count. A count below `dst.len`
/// means the end of the data, or no more data now on a channel that does
/// not block. The channel needs `-translation binary`, so each byte of
/// the channel is one byte of `dst`. The bytes in the read buffer go
/// first. Then a file with no filter and no `-eofchar` reads straight
/// into `dst`, with no copy in the read buffer. Each other channel fills
/// the read buffer and copies from it.
pub fn readBytes(it: *Interp, v: Value, dst: []u8) Error!usize {
    const c = try find(it, v);
    if (!c.readable) return it.fail("channel \"{s}\" wasn't opened for reading", .{c.name});
    if (!c.binary or c.enc != null or c.input != .lf or c.eof_in != 0) {
        return it.fail("channel \"{s}\" needs -translation binary", .{c.name});
    }
    try notCopying(it, c, true, false, "reading");
    try flushForRead(it, c);
    c.blocked = false;
    clearEof(c);
    var got: usize = 0;
    while (true) {
        const have = c.rbuf.items.len - c.rpos;
        const take = @min(dst.len - got, have);
        @memcpy(dst[got..][0..take], c.rbuf.items[c.rpos..][0..take]);
        c.rpos += take;
        got += take;
        if (got == dst.len) return got;
        if (c.kind == .file and !c.mem and c.filter == null and c.drv == null) break;
        if (!try fill(it, c)) {
            c.at_eof = c.hit_eof;
            return got;
        }
    }
    while (got < dst.len and !c.hit_eof) {
        switch (try @import("tape.zig").read(it, c.fd, dst[got..])) {
            .n => |n| {
                meterIo(it, c, true, n);
                if (n == 0) c.hit_eof = true;
                got += n;
            },
            .again => {
                c.blocked = true;
                return got;
            },
            .err => |f| return sysError(it, f, try std.fmt.allocPrint(it.alloc(), "error reading \"{s}\": ", .{c.name})),
        }
    }
    if (got < dst.len) c.at_eof = c.hit_eof;
    return got;
}

/// `read` on a channel with a table encoding: `want` counts characters.
fn readTable(it: *Interp, c: *Channel, e: enc.Encoding, want: ?usize, nonl: bool) Error!Value {
    while (true) {
        if (want) |n| {
            var st = c.in_state;
            var tmp: std.ArrayList(u8) = .empty;
            const got = try enc.toUtf(it, e, &st, c.rbuf.items[c.rpos..], c.hit_eof, std.math.maxInt(usize), &tmp);
            const text = try translate(it, c, tmp.items, false, false);
            if ((std.unicode.utf8CountCodepoints(text) catch got.chars) >= n) break;
        }
        if (!try fill(it, c)) break;
        if (!c.blocking and c.rbuf.items.len < c.rbuf.capacity) break;
    }
    const raw = c.rbuf.items[c.rpos..];
    const r = try decodeTable(it, c, e, raw, c.hit_eof, want orelse std.math.maxInt(usize));
    c.rpos += r.used;
    if (c.rpos >= c.rbuf.items.len) c.at_eof = c.hit_eof;
    if (r.used < raw.len and !c.hit_eof and want == null) c.blocked = true;
    var text = r.text;
    if (nonl and text.len > 0 and text[text.len - 1] == '\n') text = text[0 .. text.len - 1];
    return .{ .str = text };
}

/// Ends the output of an escape-driven encoding: the bytes that select
/// the first table, and the `final` bytes.
fn endEncoding(it: *Interp, c: *Channel) Error!void {
    const e = c.enc orelse return;
    if (e != .escape or !c.out_state.started) return;
    try enc.fromUtf(it, e, &c.out_state, "", true, &c.wbuf);
}

fn cmdSeek(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 3 and argv.len != 4) return it.wrongArgs("seek channelId offset ?origin?");
    const c = try find(it, argv[1]);
    const off = try it.int(argv[2]);
    var whence: usize = 0;
    var adjust: i64 = 0;
    if (argv.len == 4) {
        // A unique prefix of an origin is the origin, as in Tcl.
        const o = try it.str(argv[3]);
        const pre = struct {
            fn f(x: []const u8, word: []const u8) bool {
                return x.len > 0 and std.mem.startsWith(u8, word, x);
            }
        }.f;
        if (pre(o, "current")) {
            whence = 1;
            adjust = -@as(i64, @intCast(c.rbuf.items.len - c.rpos + c.eof_drop));
        } else if (pre(o, "end")) {
            whence = 2;
        } else if (!pre(o, "start")) {
            return it.failCode("TCL LOOKUP INDEX origin", "bad origin \"{s}\": must be start, current, or end", .{o});
        }
    }
    try notCopying(it, c, true, true, "during seek on");
    if (xform_mod.noPlace(c)) return badSeek(it, c);
    if (c.drv) |d| {
        try flushOut(it, c);
        try xform_mod.clearAll(it, c);
        const to = std.math.add(i64, off, adjust) catch return badSeek(it, c);
        _ = try d.vt.seek(d, it, to, whence) orelse return badSeek(it, c);
        c.rbuf.clearRetainingCapacity();
        c.rpos = 0;
        c.at_eof = false;
        c.hit_eof = false;
        c.eof_drop = 0;
        return Value.empty;
    }
    if (c.mem) return memSeek(it, c, off, whence);
    // A pipe has no place to seek to.
    if (c.kind == .pipe) return badSeek(it, c);
    const to = std.math.add(i64, off, adjust) catch return badSeek(it, c);
    try flushOut(it, c);
    try xform_mod.clearAll(it, c);
    switch (sys.seek(c.fd, to, @intCast(whence))) {
        .at => {},
        .err => |e| return fsroot.posixError(it, e, try std.fmt.allocPrint(it.alloc(), "error during seek on \"{s}\": ", .{c.name})),
    }
    c.rbuf.clearRetainingCapacity();
    c.rpos = 0;
    c.at_eof = false;
    c.hit_eof = false;
    c.eof_drop = 0;
    return Value.empty;
}

fn badSeek(it: *Interp, c: *Channel) Error {
    return it.failCode("POSIX EINVAL {invalid argument}", "error during seek on \"{s}\": invalid argument", .{c.name});
}

/// `seek` on a channel of `vfs.zig`: the position in the read buffer.
fn memSeek(it: *Interp, c: *Channel, off: i64, whence: usize) Error!Value {
    const len: i64 = @intCast(c.rbuf.items.len);
    const from: i64 = switch (whence) {
        0 => 0,
        1 => @intCast(c.rpos),
        else => len,
    };
    const to = from +| off;
    if (to < 0) return badSeek(it, c);
    c.rpos = @intCast(@min(to, len));
    c.at_eof = false;
    return Value.empty;
}

fn cmdTell(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2) return it.wrongArgs("tell channelId");
    const c = try find(it, argv[1]);
    if (copying(c, true) or copying(c, false) or xform_mod.noPlace(c)) return .{ .int = -1 };
    if (c.drv) |d| {
        const at = try d.vt.seek(d, it, 0, 1) orelse return .{ .int = -1 };
        return .{ .int = at -| @as(i64, @intCast(c.rbuf.items.len - c.rpos)) +| @as(i64, @intCast(c.wbuf.items.len)) };
    }
    if (c.mem) return .{ .int = @intCast(c.rpos) };
    const at: i64 = switch (sys.seek(c.fd, 0, 1)) {
        .at => |x| x,
        .err => return .{ .int = -1 },
    };
    return .{ .int = at - @as(i64, @intCast(c.rbuf.items.len - c.rpos + c.eof_drop)) + @as(i64, @intCast(c.wbuf.items.len)) };
}

fn parseTranslation(it: *Interp, v: Value) Error!Translation {
    const s = try it.str(v);
    if (eql(s, "platform")) return platform_eol;
    return std.meta.stringToEnum(Translation, s) orelse it.fail("bad value for -translation: must be one of auto, binary, cr, lf, crlf, or platform", .{});
}

/// Appends the options of a `zlib push` on the channel, which come
/// after -translation and the options of the channel (zlib-8.6).
fn zlibOptions(a: std.mem.Allocator, c: *Channel, out: *std.ArrayList(Value)) Error!void {
    const zx = c.xform orelse return;
    if (zx.zl == null) return;
    for ([_][]const u8{ "-checksum", "-dictionary", "-header" }) |opt| {
        if (xform_mod.zlibGet(c, opt)) |v| try out.appendSlice(a, &.{ .{ .str = opt }, v });
    }
}

/// The descriptor of a channel that can be a terminal with the options of
/// Tcl 9.1: an open file, or a standard channel of the process. Null in
/// 8.6 mode, where only `serial.get` and `serial.set` serve a file.
fn terminalFd(it: *Interp, c: *const Channel) ?i32 {
    if (!it.tcl9() or c.mem or c.drv != null) return null;
    if (c.kind == .file) return c.fd;
    const std_fd = c.kind == .pipe and !c.pty and c.wfd < 0 and c.pids.len == 0 and c.fd >= 0 and c.fd <= 2;
    return if (std_fd) c.fd else null;
}

fn cmdConfigure(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    // The count of the words comes before the channel, as in Tcl.
    if (argv.len < 2 or (argv.len > 3 and argv.len % 2 != 0)) return it.wrongArgs("fconfigure channelId ?-option value ...?");
    const a = it.alloc();
    const name = try it.str(argv[1]);
    if (virtualStd(it, name)) {
        // The defaults of Tcl: stdin and stdout by line, stderr none.
        if (argv.len == 3 and eql(try it.str(argv[2]), "-buffering")) return .{ .str = if (eql(name, "stderr")) "none" else "line" };
        return Value.empty;
    }
    const c = try find(it, argv[1]);
    const opts = argv[2..];
    const get = struct {
        fn f(x: *Interp, ch: *Channel, o: []const u8) Error!?Value {
            if (xform_mod.zlibGet(ch, o)) |zv| return zv;
            if (eql(o, "-blocking")) return .{ .int = @intFromBool(ch.blocking) };
            if (eql(o, "-buffering")) return .{ .str = ch.buffering };
            if (eql(o, "-buffersize")) return .{ .int = ch.buffersize };
            if (eql(o, "-encoding")) {
                if (ch.lazy_enc) return .{ .str = x.sys_encoding };
                return .{ .str = if (ch.enc_name.len > 0) ch.enc_name else if (ch.binary) (if (x.tcl9()) "iso8859-1" else "binary") else "utf-8" };
            }
            // A server socket reads and writes nothing: its -eofchar is a
            // list of one empty element, and its -translation auto.
            if (!ch.readable and !ch.writable) {
                if (eql(o, "-eofchar")) return if (x.tcl9()) Value.empty else try value.newList(x.alloc(), &.{Value.empty});
                if (eql(o, "-translation")) return .{ .str = "auto" };
            }
            if (eql(o, "-eofchar")) {
                const in: Value = .{ .str = if (ch.eof_in == 0) "" else try x.alloc().dupe(u8, &.{ch.eof_in}) };
                // Tcl 9 has an end character of the input only (TIP 646).
                if (x.tcl9()) return if (ch.readable) in else Value.empty;
                const out: Value = .{ .str = if (ch.eof_out == 0) "" else try x.alloc().dupe(u8, &.{ch.eof_out}) };
                if (ch.readable and ch.writable) return try value.newList(x.alloc(), &.{ in, out });
                return if (ch.readable) in else out;
            }
            if (x.tcl9() and eql(o, "-profile")) return .{ .str = @tagName(ch.profile orelse enc.defaultProfile(x)) };
            if (ch.kind == .file and !ch.mem and !x.tcl9()) {
                if (try serial.get(x, ch.fd, o)) |v| return v;
            }
            if (ch.kind != .file and ch.kind != .pipe) {
                if (try @import("sock.zig").option(x, ch, o)) |v| return v;
            }
            if (eql(o, "-translation")) {
                if (ch.readable and ch.writable) return try value.newList(x.alloc(), &.{ .{ .str = @tagName(ch.input) }, .{ .str = @tagName(ch.output) } });
                return .{ .str = @tagName(if (ch.readable) ch.input else ch.output) };
            }
            return null;
        }
    }.f;
    const known = if (it.tcl9()) "-blocking, -buffering, -buffersize, -encoding, -eofchar, -profile, or -translation" else "-blocking, -buffering, -buffersize, -encoding, -eofchar, or -translation";
    if (opts.len == 0) {
        var out: std.ArrayList(Value) = .empty;
        const base: []const []const u8 = if (it.tcl9()) &.{ "-blocking", "-buffering", "-buffersize", "-encoding", "-eofchar", "-profile", "-translation" } else &.{ "-blocking", "-buffering", "-buffersize", "-encoding", "-eofchar", "-translation" };
        for (base) |o| {
            try out.append(a, .{ .str = o });
            try out.append(a, (try get(it, c, o)).?);
        }
        if (c.kind == .socket or c.kind == .server) try @import("sock.zig").options(it, c, &out);
        if (c.kind == .udp) try @import("udp.zig").options(it, c, &out);
        if (terminalFd(it, c)) |fd| {
            try serial.termOptions(it, fd, &c.tty, &out);
        } else if (c.kind == .file and !c.mem) try serial.options(it, c.fd, &out);
        if (c.drv) |d| if (try d.vt.cgetall(d, it)) |all| {
            // The options of the handler come after -translation.
            const extra = try it.list(all);
            if (extra.len % 2 != 0) return it.fail("Expected list with even number of elements, got {d} element{s} instead", .{ extra.len, if (extra.len == 1) "" else "s" });
            try out.appendSlice(a, extra);
            try zlibOptions(a, c, &out);
            return value.wrapList(a, out.items);
        };
        // The list is in the order of Tcl: -translation is last, and
        // before the options of a socket.
        if (c.kind == .socket or c.kind == .server or c.kind == .udp) {
            try zlibOptions(a, c, &out);
            return value.wrapList(a, out.items);
        }
        const n = out.items.len;
        const t = 2 * (base.len - 1);
        // tclsh 9.1 has the options of a terminal after -translation.
        if (n > t + 2 and !it.tcl9()) {
            const tr = [2]Value{ out.items[t], out.items[t + 1] };
            std.mem.copyForwards(Value, out.items[t .. n - 2], out.items[t + 2 .. n]);
            out.items[n - 2] = tr[0];
            out.items[n - 1] = tr[1];
        }
        try zlibOptions(a, c, &out);
        return value.wrapList(a, out.items);
    }
    const names = [_][]const u8{ "-blocking", "-buffering", "-buffersize", "-encoding", "-eofchar", "-translation", "-peername", "-sockname", "-error", "-connecting", "-profile", "-keepalive", "-nodelay" };
    const is_sock = c.kind == .socket or c.kind == .server;
    const full = struct {
        fn f(x: *Interp, v: Value, table: []const []const u8) Error![]const u8 {
            const o = try x.str(v);
            var hit: ?[]const u8 = null;
            if (o.len < 2) return o;
            for (table) |n| {
                if (eql(n, o)) return n;
                if (std.mem.startsWith(u8, n, o)) {
                    if (hit != null) return o;
                    hit = n;
                }
            }
            return hit orelse o;
        }
    }.f;
    // The option -stat of a file channel of Tcl 9: the data of the open
    // file. Only a name of it gives it, and the list of each option has
    // it not.
    const has_stat = it.tcl9() and c.kind == .file and !c.mem and c.drv == null;
    if (opts.len == 1 and has_stat) {
        const o = try it.str(opts[0]);
        if (o.len > 1 and std.mem.startsWith(u8, "-stat", o)) return switch (fsroot.statFd(c.fd)) {
            .ok => |st| @import("filecmd.zig").statList(it, st),
            .err => |e| fsroot.posixError(it, e, "couldn't read file channel status: "),
        };
    }
    // The options of UDP have the names of tcludp, with no abbreviation.
    if (opts.len == 1 and c.kind == .udp) if (try @import("udp.zig").option(it, c, try it.str(opts[0]))) |v| return v;
    if (opts.len == 1) {
        const o = try full(it, opts[0], if (is_sock and it.tcl9()) &names else names[0..11]);
        if (try get(it, c, o)) |v| return v;
        if (c.drv) |d| if (try d.vt.cget(d, it, o)) |v| return v;
        if (terminalFd(it, c)) |fd| if (try serial.termGet(it, fd, &c.tty, try it.str(opts[0]))) |v| return v;
        if (has_stat) return it.fail("bad option \"{s}\": should be one of -blocking, -buffering, -buffersize, -encoding, -eofchar, -profile, -translation, or -stat", .{o});
        if (c.kind == .udp) return @import("udp.zig").badOption(it, o);
        if (is_sock and !it.tcl9()) return it.fail("bad option \"{s}\": should be one of -blocking, -buffering, -buffersize, -encoding, -eofchar, -translation, -connecting, -peername, or -sockname", .{o});
        if (is_sock and it.tcl9()) return it.fail("bad option \"{s}\": should be one of -blocking, -buffering, -buffersize, -encoding, -eofchar, -profile, -translation, -connecting, -keepalive, -nodelay, -peername, or -sockname", .{o});
        return it.fail("bad option \"{s}\": should be one of {s}", .{ o, known });
    }
    if (opts.len % 2 != 0) return it.wrongArgs("fconfigure channelId ?-option value ...?");
    if (copying(c, true) or copying(c, false)) return it.fail("unable to set channel options: background copy in progress", .{});
    var i: usize = 0;
    while (i < opts.len) : (i += 2) {
        if (c.kind == .udp and try @import("udp.zig").set(it, c, try it.str(opts[i]), opts[i + 1])) continue;
        const o = try full(it, opts[i], if (it.tcl9() and is_sock) &.{ "-blocking", "-buffering", "-buffersize", "-encoding", "-eofchar", "-translation", "-profile", "-keepalive", "-nodelay" } else if (it.tcl9()) &.{ "-blocking", "-buffering", "-buffersize", "-encoding", "-eofchar", "-translation", "-profile" } else names[0..6]);
        const v = opts[i + 1];
        if (eql(o, "-blocking")) {
            const b = try @import("expr.zig").truthy(it, v);
            if (c.drv) |d| {
                try d.vt.blocking(d, it, b);
                c.blocking = b;
                continue;
            }
            // A layer that can give EAGAIN works in both modes; a
            // transform above TLS still blocks.
            if (!b and isTls(c) and (c.xform != null or c.filter.?.buffered == null)) return it.fail("-blocking 0 is not supported on a TLS channel", .{});
            applyBlocking(c, b);
        } else if (eql(o, "-buffering")) {
            const b = try it.str(v);
            if (!eql(b, "full") and !eql(b, "line") and !eql(b, "none")) return it.fail("bad value for -buffering: must be one of full, line, or none", .{});
            c.buffering = try a.dupe(u8, b);
        } else if (eql(o, "-buffersize")) {
            c.buffersize = std.math.clamp(try it.int86(v), 1, 1 << 20);
        } else if (eql(o, "-encoding")) {
            c.blocked = false;
            c.lazy_enc = false;
            const en = try it.str(v);
            if (it.tcl9() and eql(en, "binary")) return it.fail("unknown encoding \"binary\": No longer supported.\n\tplease use either \"-translation binary\" or \"-encoding iso8859-1\"", .{});
            try setEncoding(it, c, en);
        } else if (eql(o, "-translation")) {
            // A new translation can decode bytes that waited for more
            // data, as a new encoding can: the channel can be readable
            // again (Tcl_SetChannelOption, tclIO.c: CHANNEL_NEED_MORE_DATA).
            c.blocked = false;
            const l = try it.list(v);
            if (l.len == 0 or l.len > 2) return it.fail("bad value for -translation: must be a one or two element list", .{});
            const x = try parseTranslation(it, l[0]);
            const y = if (l.len == 2) try parseTranslation(it, l[1]) else x;
            if (c.readable) c.input = x;
            // The output of auto is crlf on a socket, as in Tcl.
            if (c.writable) c.output = if (y == .auto) (if (c.kind == .socket) .crlf else platform_eol) else y;
            if (x == .binary) {
                c.lazy_enc = false;
                try endEncoding(it, c);
                c.binary = true;
                c.enc = null;
                c.enc_name = "";
                c.eof_in = 0;
                c.eof_out = 0;
            }
            // Tcl reports each side of a binary channel as lf.
            if (c.readable and c.input == .binary) c.input = .lf;
            if (c.writable and c.output == .binary) c.output = .lf;
        } else if (eql(o, "-eofchar")) {
            // Tcl 9.1 takes no list: the empty string, one ASCII
            // character, or a character and `{}` (tclIO.c,
            // Tcl_SetChannelOption).
            var nine: [2]Value = undefined;
            const l = if (it.tcl9()) blk: {
                const t = try it.str(v);
                if (t.len == 0) break :blk nine[0..0];
                if (t[0] == 0 or t[0] >= 0x80 or !(t.len == 1 or std.mem.eql(u8, t[1..], " {}")))
                    return it.fail("bad value for -eofchar: must be non-NUL ASCII character", .{});
                nine[0] = .{ .str = t[0..1] };
                if (t.len > 1) nine[1] = .{ .str = "" };
                break :blk nine[0..if (t.len > 1) 2 else 1];
            } else try it.list(v);
            if (l.len > 2) return it.fail("bad value for -eofchar: should be a list of zero, one, or two elements", .{});
            var ch = [2]u8{ 0, 0 };
            for (l, 0..) |e, k| {
                const t = try it.str(e);
                if (t.len > 0 and (t[0] == 0 or t[0] >= 0x80)) return it.fail("bad value for -eofchar: must be non-NUL ASCII character", .{});
                ch[k] = if (t.len > 0) t[0] else 0;
            }
            if (l.len == 1) ch[1] = ch[0];
            // A new -eofchar ends the old end of the input. The bytes that
            // the old one cut off are read again from the file.
            if (c.eof_drop != 0 and c.kind == .file and !c.mem and c.drv == null and c.xform == null) {
                switch (sys.seek(c.fd, -@as(i64, @intCast(c.eof_drop)), 1)) {
                    .at => {
                        c.eof_drop = 0;
                        c.hit_eof = false;
                        c.at_eof = false;
                    },
                    .err => {},
                }
            }
            c.eof_in = ch[0];
            // Tcl 9 writes no end character at the close (TIP 646).
            c.eof_out = if (it.tcl9()) 0 else ch[1];
            cutAtEof(c, c.rpos);
        } else if (try xform_mod.zlibSet(it, c, o, v)) {
            // An option of `zlib push`.
        } else if (it.tcl9() and eql(o, "-profile")) {
            c.profile = try enc.parseProfile(it, v);
        } else if (if (terminalFd(it, c)) |fd| try serial.termSet(it, fd, &c.tty, try it.str(opts[i]), v) else c.kind == .file and !c.mem and try serial.set(it, c.fd, o, v)) {
            // An option of a terminal or a serial port.
        } else if (c.drv != null and try c.drv.?.vt.configure(c.drv.?, it, o, v)) {
            // An option of the driver.
        } else if (is_sock and it.tcl9() and sock_mod.flagOf(o) != null) {
            try sock_mod.setFlag(it, c, sock_mod.flagOf(o).?, v);
        } else if (is_sock and it.tcl9()) {
            return it.fail("bad option \"{s}\": should be one of -blocking, -buffering, -buffersize, -encoding, -eofchar, -profile, -translation, -keepalive, or -nodelay", .{o});
        } else {
            if (c.kind == .udp) return @import("udp.zig").badOption(it, o);
            return it.fail("bad option \"{s}\": should be one of {s}", .{ o, known });
        }
    }
    return Value.empty;
}

/// Sets the blocking mode of a channel that has no reflected driver: of
/// its layer and of its descriptors.
fn applyBlocking(c: *Channel, b: bool) void {
    if (c.xform == null) if (c.filter) |f| {
        f.blocking = b;
    };
    c.blocking = b;
    if (!c.connecting) {
        sys.setBlocking(c.fd, c.blocking);
        if (c.kind == .file and !c.mem) serial.setBlocking(c.fd, c.blocking);
        if (c.wfd >= 0) sys.setBlocking(c.wfd, c.blocking);
    }
}

fn cmdFcopy(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 3 or argv.len > 7 or argv.len % 2 == 0) return it.wrongArgs("fcopy input output ?-size size? ?-command callback?");
    const from = try find(it, argv[1]);
    const to = try find(it, argv[2]);
    if (copying(from, true)) return it.fail("channel \"{s}\" is busy", .{from.name});
    if (copying(to, false)) return it.fail("channel \"{s}\" is busy", .{to.name});
    if (!from.readable) return it.fail("channel \"{s}\" wasn't opened for reading", .{from.name});
    if (!to.writable) return it.fail("channel \"{s}\" wasn't opened for writing", .{to.name});
    var limit: ?usize = null;
    var command: ?Value = null;
    var i: usize = 3;
    while (i + 1 < argv.len) : (i += 2) {
        // A unique start of an option names it, as in Tcl: -s is -size.
        const o = try it.str(argv[i]);
        const size = std.mem.startsWith(u8, "-size", o);
        const cmd = std.mem.startsWith(u8, "-command", o);
        if (size and cmd) return it.failWord("TCL LOOKUP INDEX option", o, "ambiguous option \"{s}\": must be -size or -command", .{o});
        if (size) {
            const n = try it.int(argv[i + 1]);
            if (n >= 0) limit = @intCast(n);
        } else if (cmd) {
            command = argv[i + 1];
        } else return it.failWord("TCL LOOKUP INDEX option", o, "bad option \"{s}\": must be -size or -command", .{o});
    }
    if (command) |cb| {
        // A background copy: each step copies the data that is ready
        // and does not block, then the callback runs with the count.
        const task = try it.alloc().create(Fcopy);
        task.* = .{ .from = from, .to = to, .limit = limit, .command = cb };
        from.copy_in = task;
        to.copy_out = task;
        try event.later(it, 0, fcopyStep, task);
        return Value.empty;
    }
    // Both channels are busy for another `fcopy` of a script that runs
    // during the copy: a handler of `chan create` or `chan push`.
    const task = try it.alloc().create(Fcopy);
    task.* = .{ .from = from, .to = to, .limit = limit, .command = Value.empty };
    from.copy_in = task;
    to.copy_out = task;
    defer {
        if (from.copy_in == task) copyEnd(from, true);
        if (to.copy_out == task) copyEnd(to, false);
    }
    // A copy with no -command blocks until it ends (fcopy.n): a
    // nonblocking input blocks for the copy, so a short read is no end.
    const unblock = !from.blocking and from.drv == null;
    if (unblock) applyBlocking(from, true);
    defer if (unblock) applyBlocking(from, false);
    var total: usize = 0;
    var read_side = false;
    copyData(it, from, to, limit, &total, &read_side) catch |e| {
        if (to.drv != null and !read_side) return copyFail(it, e, to, "writing");
        return e;
    };
    // The copy ends with the output written, as in Tcl.
    flushOut(it, to) catch |e| {
        if (to.drv != null) return copyFail(it, e, to, "writing");
        return e;
    };
    return .{ .int = @intCast(total) };
}

/// Reads more bytes for a copy. A reflected channel that has no data yet
/// is read again when the copy blocks, so a blocked read is not the end.
fn fillCopy(it: *Interp, from: *Channel, read_side: *bool) Error!bool {
    read_side.* = true;
    const r = try fillCopyIn(it, from);
    read_side.* = false;
    return r;
}

fn fillCopyIn(it: *Interp, from: *Channel) Error!bool {
    while (true) {
        if (from.drv != null) {
            const got = fill(it, from) catch |e| return copyFail(it, e, from, "reading");
            if (got) return true;
        } else if (try fill(it, from)) return true;
        if (from.drv == null or !from.blocked or !from.blocking) return false;
        from.blocked = false;
    }
}

/// A script error of a reflected driver ends a copy with the error of the
/// channel and EINVAL, as in Tcl: the message of the driver is lost.
/// This follows TclCopyChannel and CopyData in generic/tclIO.c of Tcl 8.6.
fn copyFail(it: *Interp, e: Error, c: *Channel, what: []const u8) Error {
    if (e != error.TclError or it.uncatchable()) return e;
    const f: sys.Fail = .{ .name = "EINVAL", .text = "invalid argument" };
    return sysError(it, f, std.fmt.allocPrint(it.alloc(), "error {s} \"{s}\": ", .{ what, c.name }) catch return error.OutOfMemory);
}

/// Copies input to output until the end of the input, `limit` bytes,
/// or no data without a block. The bytes count as read before the write:
/// a write to a file drops its read buffer, so for one channel as input
/// and output, or for an output whose script reads the input, the write
/// changes the place in the read buffer.
fn copyData(it: *Interp, from: *Channel, to: *Channel, limit: ?usize, total: *usize, read_side: *bool) Error!void {
    while (limit == null or total.* < limit.?) {
        if (from.rpos >= from.rbuf.items.len) {
            // The output of a copy is unbuffered, as in Tcl
            // (TclCopyChannel, tclIO.c): the bytes go out before the
            // next read, which can wait for the other side to answer
            // them (io-53.12.1).
            try flushOut(it, to);
            if (!try fillCopy(it, from, read_side)) break;
        }
        var chunk = from.rbuf.items[from.rpos..];
        // The write empties the read buffer of a channel that is also the
        // output, and the script of a layer can close the input: the copy
        // keeps bytes of its own, as `fillMore` does.
        const tmp = it.heap.eagerAllocator();
        const pins = it.gc.pins.items.len;
        const own: ?[]u8 = if (from == to or to.drv != null or to.xform != null) try tmp.dupe(u8, chunk) else null;
        defer if (own) |b| {
            it.gc.pins.items.len = pins;
            tmp.free(b);
        };
        if (own) |b| {
            if (comptime @import("gc.zig").precise) try it.pin(@intFromPtr(b.ptr));
            chunk = b;
        }
        const all = chunk;
        if (limit) |n| chunk = chunk[0..@min(chunk.len, n - total.*)];
        if (from.enc) |e| {
            const r = try decodeTable(it, from, e, chunk, from.hit_eof, std.math.maxInt(usize));
            // A binary output takes the UTF-8 bytes of the text as they are.
            // Tcl 9 checks the text against the profile of a binary output.
            from.rpos += r.used;
            if (!it.tcl9() and try rawOut(it, to)) try writeRaw(it, to, r.text, false) else try writeText(it, to, r.text);
            total.* += r.used;
            // The first bytes of a character wait for the rest.
            if (r.used < chunk.len and !from.hit_eof and !try fillCopy(it, from, read_side)) break;
            continue;
        }
        // Binary input to binary output: the bytes, with no conversion.
        if (from.binary and from.input == .lf and try rawOut(it, to)) {
            from.rpos += chunk.len;
            try writeRaw(it, to, chunk, false);
            total.* += chunk.len;
        } else if (from.binary and from.enc == null and to.enc != null and from.input == .lf and it.tcl9()) {
            // Tcl 9: each byte of a binary input is the character of its
            // code, 0 to 255, for an output with an encoding, so the profile
            // of the output checks it (io-52.11).
            var text: std.ArrayList(u8) = .empty;
            for (chunk) |b| {
                var buf: [2]u8 = undefined;
                const n = std.unicode.utf8Encode(b, &buf) catch unreachable;
                try text.appendSlice(it.alloc(), buf[0..n]);
            }
            from.rpos += chunk.len;
            try writeText(it, to, text.items);
            total.* += chunk.len;
        } else if (from.binary and from.enc == null and to.enc != null and from.input == .lf) {
            // Binary input is UTF-8 text for an output with an encoding.
            // The bytes of an unfinished character wait for the rest.
            // At the size limit they do not wait: Tcl counts bytes here.
            // This follows CopyData and WriteChars in generic/tclIO.c of
            // Tcl 8.6: binary input goes to the output as characters.
            var n = chunk.len;
            const at_limit = limit != null and total.* + chunk.len >= limit.?;
            if (!from.hit_eof and !at_limit) {
                var k: usize = 0;
                while (k < 3 and k < n) : (k += 1) {
                    const b = chunk[n - 1 - k];
                    if (b & 0xC0 == 0x80) continue;
                    const need: usize = if (b >= 0xF0) 4 else if (b >= 0xE0) 3 else if (b >= 0xC0) 2 else 1;
                    if (need > k + 1) n -= k + 1;
                    break;
                }
            }
            if (n == 0) {
                // At the end of the input, the next pass writes the bytes.
                if (!try fillCopy(it, from, read_side) and !from.hit_eof) break;
                continue;
            }
            from.rpos += n;
            try writeText(it, to, chunk[0..n]);
            total.* += n;
            continue;
        } else if (limit != null and it.tcl9() and !from.binary) {
            // Tcl 9 counts the -size of a text input in characters
            // (io-52.24): a character that the buffer cuts waits for the
            // rest.
            const r = charSpan(from, all, limit.? - total.*, from.hit_eof);
            if (r.end == 0) {
                if (!try fillCopy(it, from, read_side)) break;
                continue;
            }
            const text = try decode(it, from, all[0..r.end], false);
            from.rpos += r.end;
            try writeText(it, to, text);
            total.* += r.chars;
            continue;
        } else {
            const text = try decode(it, from, chunk, false);
            from.rpos += chunk.len;
            try writeText(it, to, text);
            total.* += chunk.len;
        }
    }
    if (from.hit_eof and from.rpos >= from.rbuf.items.len) from.at_eof = true;
}

/// An `fcopy`: the record of a background one lives to its end.
const Fcopy = struct {
    from: *Channel,
    to: *Channel,
    limit: ?usize,
    command: Value,
    total: usize = 0,
};

fn fcopyStep(it: *Interp, ctx: *anyopaque) Error!void {
    const task: *Fcopy = @ptrCast(@alignCast(ctx));
    const a = it.alloc();
    // The records are the ones of the copy, whichever interpreter holds
    // the channels now. The close of a channel ends the copy with no
    // callback.
    const from = task.from;
    const to = task.to;
    if (from.copy_in != task or to.copy_out != task) {
        if (from.copy_in == task) copyEnd(from, true);
        if (to.copy_out == task) copyEnd(to, false);
        return;
    }
    for ([_]*Channel{ from, to }) |c| sync(it, c) catch |e| {
        if (e != error.TclError or it.uncatchable()) return e;
        // A handler of the channel runs now.
        it.err.active = false;
        it.result = Value.empty;
        return event.later(it, 5, fcopyStep, task);
    };
    var err: ?[]const u8 = null;
    // The step reads only the data that is ready.
    const was = from.blocking;
    if (was and !from.mem) sys.setBlocking(from.fd, false);
    from.blocking = false;
    var rs = false;
    copyData(it, from, to, task.limit, &task.total, &rs) catch |e| {
        if (e != error.TclError or it.uncatchable()) return e;
        err = try it.str(it.result);
    };
    from.blocking = was;
    if (was and !from.mem) sys.setBlocking(from.fd, true);
    const done = err != null or from.at_eof or (task.limit != null and task.total >= task.limit.?);
    if (!done) {
        from.blocked = false;
        return event.later(it, 5, fcopyStep, task);
    }
    flushOut(it, to) catch {};
    copyEnd(from, true);
    copyEnd(to, false);
    var words: std.ArrayList(Value) = .empty;
    try words.appendSlice(a, try it.list(task.command));
    try words.append(a, .{ .int = @intCast(task.total) });
    if (err) |m| try words.append(a, .{ .str = m });
    try event.runEvent(it, it, try it.str(try value.wrapList(a, words.items)));
}

pub fn cmdSource(it: *Interp, argv: []const Value, cmd: ?*Cmd) Error!Value {
    if (argv.len != 2 and argv.len != 4) return it.wrongArgs("source ?-encoding name? fileName");
    it.next_site = cmd;
    const a = it.alloc();
    var e_name: []const u8 = "utf-8";
    if (argv.len == 4) {
        const o = try it.str(argv[1]);
        if (!eql(o, "-encoding")) return it.fail("bad option \"{s}\": must be -encoding", .{o});
        e_name = try it.str(argv[2]);
    }
    const path = try it.str(argv[argv.len - 1]);
    if (try vfs.gate(it, path, .channels, "couldn't read file")) |h| return sourceText(it, argv, path, try sourceDecode(it, e_name, try vfs.read(it, h, "couldn't read file", path)));
    try fsroot.noUser(it, path);
    const rel = (try fsroot.normal(it, path)) orelse return it.failCode("POSIX EACCES {permission denied}", "couldn't read file \"{s}\": permission denied", .{path});
    const fd = switch (try fsroot.openRel(it, rel, .{}, 0)) {
        .fd => |x| x,
        .err => |e| return fsroot.posixError(it, e, try std.fmt.allocPrint(a, "couldn't read file \"{s}\": ", .{path})),
    };
    defer sys.close(fd);
    var text: std.ArrayList(u8) = .empty;
    while (true) {
        try text.ensureUnusedCapacity(a, 16384);
        const room = text.unusedCapacitySlice();
        const got = switch (sys.readFile(fd, room)) {
            .n => |x| x,
            .err => |e| return fsroot.posixError(it, e, try std.fmt.allocPrint(a, "couldn't read file \"{s}\": ", .{path})),
        };
        if (got == 0) break;
        text.items.len += got;
        try it.checkMem();
    }
    return sourceText(it, argv, path, try sourceDecode(it, e_name, text.items));
}

/// The text of the bytes of a script file in the encoding `name`.
fn sourceDecode(it: *Interp, name: []const u8, raw: []const u8) Error![]const u8 {
    return Interp.scriptLines(it.alloc(), try sourceBytes(it, name, raw));
}

/// The text of the bytes before the change of the line ends.
fn sourceBytes(it: *Interp, name: []const u8, raw: []const u8) Error![]const u8 {
    if (eql(name, "utf-8") or eql(name, "identity")) return raw;
    const a = it.alloc();
    var out: std.ArrayList(u8) = .empty;
    if (eql(name, "binary") or eql(name, "iso8859-1")) {
        for (raw) |b| try value.appendCodepoint(a, &out, b);
        return out.items;
    }
    const e = (try enc.forChannel(it, name)) orelse return it.failCode(try std.fmt.allocPrint(a, "TCL LOOKUP ENCODING {s}", .{name}), "unknown encoding \"{s}\"", .{name});
    var st: enc.State = .{};
    _ = try enc.toUtf(it, e, &st, raw, true, std.math.maxInt(usize), &out);
    return out.items;
}

/// Runs the text of the file `path` as `source` does. In a direct call of
/// a precise build the script runs in the clean chain (`Interp.evalBody`):
/// the frame keeps the text, the compiled script, and the old script name
/// across the run, so each of them goes in the `keep` list.
fn sourceText(it: *Interp, argv: []const Value, path: []const u8, text: []const u8) Error!Value {
    const a = it.alloc();
    // The ^Z character ends a script, and a byte order mark at the start
    // is not part of it.
    var body = text;
    if (std.mem.startsWith(u8, body, "\xEF\xBB\xBF")) body = body[3..];
    if (std.mem.indexOfScalar(u8, body, 26)) |k| body = body[0..k];
    const saved = it.script_name;
    it.script_name = try a.dupe(u8, path);
    defer it.script_name = saved;
    try @import("pkg.zig").noteSource(it, path);
    // The `ztcl` program as tclsh names the main file in ::tcl::tclshSource.
    // The first `source` of it at level 0 is the main one and takes the
    // name away, so a nested `source` of the same path passes a break
    // as Tcl does.
    var main_file = false;
    if (it.frame.level == 0) if (it.getVarPlain("::tcl::tclshSource")) |v| {
        if (eql(try it.str(v), path)) {
            main_file = true;
            _ = try it.unsetVar("::tcl::tclshSource");
        }
    } else |_| {};
    const script = try it.compile(body);
    Interp.markFile(script);
    const keep = [_]usize{ @intFromPtr(script), @intFromPtr(text.ptr), @intFromPtr(saved.ptr) };
    return it.evalBody(script, argv, &keep) catch |e0| {
        var e = e0;
        // The loop of the `ztcl` program as tclsh sources the script at
        // level 0: a break, a continue, or a return code there is an
        // error with a trace, as in Tcl_EvalFile (generic/tclBasic.c). A
        // `source` of the same file in a proc passes the code on.
        if (main_file and (e == error.TclBreak or e == error.TclContinue or e == error.TclCustom or e == error.TclReturn)) {
            if (e != error.TclReturn or it.ret_level > 1 or (it.ret_code != .ok and it.ret_code != .@"error")) e = it.unexpectedCode(e);
        }
        // A return in the file ends it, and its -code and -level apply
        // as at the end of a proc body, as TclUpdateReturnInfo of Tcl.
        if (e == error.TclReturn) {
            if (it.ret_level > 1) {
                it.ret_level -= 1;
                return error.TclReturn;
            }
            const code = it.ret_code;
            it.ret_code = .ok;
            if (code == .ok) it.ok_opts = it.ret_opts;
            it.ret_opts = &.{};
            switch (code) {
                .ok => return it.result,
                .@"error" => {
                    // A given -errorinfo ends at the file: the call logs
                    // a line, as at the end of a proc.
                    if (it.err.active) {
                        it.err.skip_info = false;
                        it.endEvaluation();
                    }
                    return error.TclError;
                },
                .@"break" => return error.TclBreak,
                .@"continue" => return error.TclContinue,
                .@"return" => return error.TclReturn,
                else => {
                    it.err.custom_code = @backingInt(code);
                    return error.TclCustom;
                },
            }
        }
        if (e == error.TclError and it.err.active) {
            it.err.info.print(a, "\n    (file \"{s}\" line {d})", .{ path, it.err.proc_line }) catch {};
        }
        // A line of this file is not a line of the file around it.
        it.err.file_line = 0;
        return e;
    };
}

/// Puts `chan SUB` in place of the command name in a usage message of a
/// command that `chan SUB` runs, as in Tcl.
fn usageOfChan(it: *Interp, sub: []const u8) Error!void {
    const head = "wrong # args: should be \"";
    const msg = try it.str(it.result);
    if (!std.mem.startsWith(u8, msg, head)) return;
    const rest = msg[head.len..];
    if (std.mem.startsWith(u8, rest, "chan ")) return;
    const end = std.mem.indexOfAny(u8, rest, " \"") orelse return;
    if (end == 0) return;
    // Each form of the usage starts with the name, as in `"read ..." or
    // "read ..."`.
    const a = it.alloc();
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (std.mem.indexOfPos(u8, msg, i, rest[0..end])) |k| {
        const after = k + end;
        if (k > 0 and msg[k - 1] == '"' and after < msg.len and (msg[after] == ' ' or msg[after] == '"')) {
            try out.appendSlice(a, msg[i..k]);
            try out.print(a, "chan {s}", .{sub});
        } else try out.appendSlice(a, msg[i..after]);
        i = after;
    }
    try out.appendSlice(a, msg[i..]);
    it.result = .{ .str = out.items };
}

/// The subcommands of `chan`. `isbinary` is in Tcl 9.1 only. A unique
/// prefix names a subcommand, as in an ensemble of Tcl.
/// `create` and `postevent` are in `chanrefl.zig`, and `push` and
/// `pop` in `chanxform.zig`.
const ChanSub = enum { blocked, close, configure, copy, create, eof, event, flush, gets, isbinary, names, pending, pipe, pop, postevent, push, puts, read, seek, tell, truncate };

fn cmdChan(it: *Interp, argv: []const Value, cmd: ?*Cmd) Error!Value {
    return chanSub(it, argv, cmd) catch |e| {
        // Tcl 9 names the argument `channel` in each usage of `chan`.
        if (e == error.TclError and it.tcl9()) {
            const msg = try it.str(it.result);
            if (std.mem.startsWith(u8, msg, "wrong # args: should be \"chan ")) {
                it.result = .{ .str = try std.mem.replaceOwned(u8, it.alloc(), msg, "channelId", "channel") };
            }
        }
        return e;
    };
}

fn chanSub(it: *Interp, argv: []const Value, cmd: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("chan subcommand ?arg ...?");
    const word = try it.str(argv[1]);
    const picked = @import("tcl9.zig").pick(it, ChanSub, word, .{ .v9_1 = &.{.isbinary}, .code = "TCL LOOKUP SUBCOMMAND" }) catch |e| {
        if (e == error.TclError) it.err.code = try value.newList(it.alloc(), &.{ .{ .str = "TCL" }, .{ .str = "LOOKUP" }, .{ .str = "SUBCOMMAND" }, .{ .str = word } });
        return e;
    };
    const sub = @tagName(picked);
    const forward = struct {
        fn f(x: *Interp, g: interp.NativeFn, v: []const Value, c: ?*Cmd, name: []const u8) Error!Value {
            return g(x, v[1..], c) catch |e| {
                if (e == error.TclError) try usageOfChan(x, name);
                return e;
            };
        }
    }.f;
    if (eql(sub, "truncate")) return chanTruncate(it, argv);
    if (eql(sub, "create")) return refl_mod.create(it, argv);
    if (eql(sub, "postevent")) return refl_mod.postevent(it, argv);
    if (eql(sub, "push")) return xform_mod.push(it, argv);
    if (eql(sub, "pop")) return xform_mod.pop(it, argv);
    if (eql(sub, "isbinary")) {
        if (argv.len != 3) return it.wrongArgs("chan isbinary channelId");
        const c = try find(it, argv[2]);
        return .{ .int = @intFromBool(isBinary(c)) };
    }
    if (eql(sub, "close")) return forward(it, cmdClose, argv, cmd, sub);
    if (eql(sub, "configure")) return forward(it, cmdConfigure, argv, cmd, sub);
    if (eql(sub, "copy")) return forward(it, cmdFcopy, argv, cmd, sub);
    if (eql(sub, "eof")) return forward(it, cmdEof, argv, cmd, sub);
    if (eql(sub, "event")) return forward(it, cmdFileevent, argv, cmd, sub);
    if (eql(sub, "blocked")) return forward(it, cmdFblocked, argv, cmd, sub);
    if (eql(sub, "pending")) {
        if (argv.len != 4) return it.wrongArgs("chan pending mode channelId");
        const mode = try it.str(argv[2]);
        const c = try find(it, argv[3]);
        if (eql(mode, "input")) return .{ .int = if (c.readable) @intCast(c.rbuf.items.len - c.rpos) else -1 };
        if (eql(mode, "output")) return .{ .int = if (c.writable) @intCast(c.wbuf.items.len) else -1 };
        return it.failCode("TCL LOOKUP INDEX mode", "bad mode \"{s}\": must be input or output", .{mode});
    }
    if (eql(sub, "pipe")) {
        // The space at the end is in the message of Tcl too.
        if (argv.len != 2) return it.wrongArgs("chan pipe ");
        try chanlimit.room(it, 2, "couldn't create pipe", .{});
        const fds = sys.pipe() orelse {
            // With pipes on the target, only a descriptor is missing.
            if (comptime sys.supported and builtin.os.tag != .wasi) return sysError(it, .{ .name = "EMFILE", .text = "too many open files" }, "couldn't create pipe: ");
            return it.fail("couldn't create pipe: chan pipe is not available on this system", .{});
        };
        const r = try adopt(it, "file", fds[0], true, false);
        r.kind = .pipe;
        const w = try adopt(it, "file", fds[1], false, true);
        w.kind = .pipe;
        return value.newList(it.alloc(), &.{ .{ .str = r.name }, .{ .str = w.name } });
    }
    if (eql(sub, "flush")) return forward(it, cmdFlush, argv, cmd, sub);
    if (eql(sub, "gets")) return forward(it, cmdGets, argv, cmd, sub);
    if (eql(sub, "read")) return forward(it, cmdRead, argv, cmd, sub);
    if (eql(sub, "seek")) return forward(it, cmdSeek, argv, cmd, sub);
    if (eql(sub, "tell")) return forward(it, cmdTell, argv, cmd, sub);
    // `chan puts` runs the built-in puts, also when a script replaced the
    // command `puts`, as in Tcl.
    if (eql(sub, "puts")) return forward(it, cmds.cmdPuts, argv, cmd, sub);
    if (eql(sub, "names")) {
        if (argv.len > 3) return it.wrongArgs("chan names ?pattern?");
        return channelNames(it, if (argv.len == 3) try it.str(argv[2]) else null);
    }
    unreachable;
}

/// A channel with no change of its bytes: the binary encoding, the
/// translation `lf` on each open side, and no `-eofchar`.
fn isBinary(c: *const Channel) bool {
    const lf_in = !c.readable or c.input == .lf;
    const lf_out = !c.writable or c.output == .lf;
    return c.binary and c.enc == null and lf_in and lf_out and c.eof_in == 0 and c.eof_out == 0;
}

/// `chan truncate channelId ?length?`: writes the buffered output, then
/// sets the size of the file to `length`, or to the current position.
fn chanTruncate(it: *Interp, argv: []const Value) Error!Value {
    if (argv.len != 3 and argv.len != 4) return it.wrongArgs("chan truncate channelId ?length?");
    const c = try find(it, argv[2]);
    var len: i64 = 0;
    if (argv.len == 4) {
        len = try it.int(argv[3]);
        if (len < 0) return it.fail("cannot truncate to negative length of file", .{});
    }
    const prefix = try std.fmt.allocPrint(it.alloc(), "error during truncate on \"{s}\": ", .{c.name});
    if (c.mem or c.kind != .file) return fsroot.posixError(it, .INVAL, prefix);
    try flushOut(it, c);
    if (argv.len == 3 and xform_mod.noPlace(c)) return it.failCode("POSIX EINVAL {invalid argument}", "could not determine current location in \"{s}\": invalid argument", .{c.name});
    if (argv.len == 3) len = (try cmdTell(it, &.{ .{ .str = "tell" }, argv[2] }, null)).int;
    return switch (sys.truncate(c.fd, len)) {
        .at => Value.empty,
        .err => |e| fsroot.posixError(it, e, prefix),
    };
}

pub fn register(it: *Interp) std.mem.Allocator.Error!void {
    try it.register("open", cmdOpen);
    try it.register("close", cmdClose);
    try it.register("read", cmdRead);
    try it.register("gets", cmdGets);
    try it.register("seek", cmdSeek);
    try it.register("tell", cmdTell);
    try it.register("eof", cmdEof);
    try it.register("flush", cmdFlush);
    try it.register("fconfigure", cmdConfigure);
    try it.register("fblocked", cmdFblocked);
    try it.register("fcopy", cmdFcopy);
    try it.register("chan", cmdChan);
    try it.register("source", cmdSource);
    try it.register("encoding", @import("enc.zig").cmdEncoding);
}

test "latin1ToUtf8 gives the UTF-8 of each byte at each length and offset" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var raw: [300]u8 = undefined;
    var prng = std.Random.DefaultPrng.init(696);
    for (&raw, 0..) |*b, k| b.* = if (k < 100) @intCast(k % 128) else prng.random().int(u8);
    var len: usize = 0;
    while (len <= raw.len) : (len += 7) {
        const got = try latin1ToUtf8(a, raw[0..len]);
        var want: std.ArrayList(u8) = .empty;
        for (raw[0..len]) |b| {
            var buf: [2]u8 = undefined;
            const n = try std.unicode.utf8Encode(b, &buf);
            try want.appendSlice(a, buf[0..n]);
        }
        try std.testing.expectEqualSlices(u8, want.items, got);
    }
}

// ---- Typed functions for the channel slots of the Tcl C API ----
//
// `cext/chan.zig` calls these through the typed call `host.call`
// (`cext/zside.zig`) for a channel of ztcl that a C package uses, with
// no script. Each one runs the code of its command.

fn slotWord(s: []const u8) Value {
    return .{ .str = s };
}

/// `read name ?n?`: all the data with no `n`.
pub fn slotRead(it: *Interp, name: []const u8, n: ?i64) Error!Value {
    if (n) |k| return cmdRead(it, &.{ slotWord("read"), slotWord(name), .{ .int = k } }, null);
    return cmdRead(it, &.{ slotWord("read"), slotWord(name) }, null);
}

/// `puts -nonewline name text`.
/// `Tcl_Ungets`: the bytes of `text`, one for each character, go back
/// into the input of the channel, at the start or at the end of the
/// buffered input. Gives their count.
pub fn slotUngets(it: *Interp, name: []const u8, text: []const u8, at_end: bool) Error!Value {
    const c = try find(it, slotWord(name));
    if (!c.readable) return it.fail("channel \"{s}\" wasn't opened for reading", .{c.name});
    var b: std.ArrayList(u8) = .empty;
    const view = std.unicode.Utf8View.init(text) catch return it.fail("bad text for Tcl_Ungets", .{});
    var cps = view.iterator();
    while (cps.nextCodepoint()) |cp| try b.append(it.alloc(), @truncate(cp));
    // The buffer keeps only the bytes from `rpos`.
    const a = it.alloc();
    var nb: std.ArrayList(u8) = .empty;
    if (!at_end) try nb.appendSlice(a, b.items);
    try nb.appendSlice(a, c.rbuf.items[c.rpos..]);
    if (at_end) try nb.appendSlice(a, b.items);
    c.rbuf.clearRetainingCapacity();
    try c.rbuf.appendSlice(it.alloc(), nb.items);
    c.rpos = 0;
    c.at_eof = false;
    c.hit_eof = false;
    c.blocked = false;
    return .{ .int = @intCast(b.items.len) };
}

/// Gives the count of bytes after the encoding and the line ends.
pub fn slotWrite(it: *Interp, name: []const u8, text: []const u8) Error!Value {
    const c = try find(it, slotWord(name));
    const w0 = c.wrote;
    _ = try cmds.cmdPuts(it, &.{ slotWord("puts"), slotWord("-nonewline"), slotWord(name), slotWord(text) }, null);
    return .{ .int = @intCast(c.wrote - w0) };
}

pub fn slotClose(it: *Interp, name: []const u8) Error!void {
    _ = try cmdClose(it, &.{ slotWord("close"), slotWord(name) }, null);
}

/// The list {count line} of `gets`: count -1 at the end of the data.
pub fn slotGets(it: *Interp, name: []const u8) Error!Value {
    const c = try find(it, slotWord(name));
    const g = try readLine(it, c);
    const count: i64 = if (g.got_any) @intCast(cmds.charCount(g.line)) else -1;
    return value.newList(it.alloc(), &.{ .{ .int = count }, slotWord(g.line) });
}

pub fn slotFlush(it: *Interp, name: []const u8) Error!void {
    _ = try cmdFlush(it, &.{ slotWord("flush"), slotWord(name) }, null);
}

/// `seek name offset whence`, with whence start, current, or end.
pub fn slotSeek(it: *Interp, name: []const u8, offset: i64, whence: []const u8) Error!void {
    _ = try cmdSeek(it, &.{ slotWord("seek"), slotWord(name), .{ .int = offset }, slotWord(whence) }, null);
}

pub fn slotTell(it: *Interp, name: []const u8) Error!Value {
    return cmdTell(it, &.{ slotWord("tell"), slotWord(name) }, null);
}

pub fn slotEof(it: *Interp, name: []const u8) Error!Value {
    return cmdEof(it, &.{ slotWord("eof"), slotWord(name) }, null);
}

pub fn slotBlocked(it: *Interp, name: []const u8) Error!Value {
    return cmdFblocked(it, &.{ slotWord("fblocked"), slotWord(name) }, null);
}

/// `chan pending dir name`.
pub fn slotPending(it: *Interp, dir: []const u8, name: []const u8) Error!Value {
    return cmdChan(it, &.{ slotWord("chan"), slotWord("pending"), slotWord(dir), slotWord(name) }, null);
}

/// `fconfigure name ?option? ?value?`.
pub fn slotConfigure(it: *Interp, name: []const u8, words: []const Value) Error!Value {
    const argv = try it.alloc().alloc(Value, words.len + 2);
    argv[0] = slotWord("fconfigure");
    argv[1] = slotWord(name);
    @memcpy(argv[2..], words);
    return cmdConfigure(it, argv, null);
}

/// The list {failed input output} of the channel `name`: 1 when
/// `fconfigure -blocking` fails, and the counts of `chan pending`.
pub fn slotState(it: *Interp, name: []const u8) Error!Value {
    const failed = if (slotConfigure(it, name, &.{slotWord("-blocking")})) |_| false else |e| blk: {
        if (e == error.OutOfMemory or it.uncatchable()) return e;
        break :blk true;
    };
    if (failed) return value.newList(it.alloc(), &.{ .{ .int = 1 }, .{ .int = -1 }, .{ .int = -1 } });
    return value.newList(it.alloc(), &.{ .{ .int = 0 }, try slotPending(it, "input", name), try slotPending(it, "output", name) });
}

/// `chan pipe`: the list of the names of the read and the write end.
pub fn slotPipe(it: *Interp) Error!Value {
    return cmdChan(it, &.{ slotWord("chan"), slotWord("pipe") }, null);
}

test "the typed channel functions of the C API work with no script" {
    if (sys.pipe() == null) return error.SkipZigTest;
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(interp.Capability.channels));
    const ends = try it.list(try slotPipe(&it));
    const r = try it.str(ends[0]);
    const wr = try it.str(ends[1]);
    _ = try slotWrite(&it, wr, "ab\ncd");
    try slotFlush(&it, wr);
    try slotClose(&it, wr);
    try std.testing.expectEqualStrings("2 ab", try it.str(try slotGets(&it, r)));
    try std.testing.expectEqualStrings("1", try it.str(try slotConfigure(&it, r, &.{slotWord("-blocking")})));
    try std.testing.expectEqualStrings("0 2 -1", try it.str(try slotState(&it, r)));
    try std.testing.expectEqualStrings("cd", try it.str(try slotRead(&it, r, null)));
    try std.testing.expectEqualStrings("1", try it.str(try slotEof(&it, r)));
    try std.testing.expectEqualStrings("-1 {}", try it.str(try slotGets(&it, r)));
    try slotClose(&it, r);
    try std.testing.expectError(error.TclError, slotTell(&it, r));
}
