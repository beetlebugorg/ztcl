//! A local stream socket that only the user of the process can reach,
//! for the observe service (`observe.zig`) and its clients.
//!
//! On Linux and macOS it is a Unix socket (`localsock_posix.zig`):
//! `Listener.open` binds the
//! path and sets its mode to 0600 before `listen`, so no other user can
//! connect (a connect needs the right to write the file). On Windows it
//! is a named pipe with a DACL that names only the user, and it rejects
//! remote clients (`localsock_windows.zig`). Neither form listens on a
//! network. On both, `Listener.accept` drops a client of another user,
//! and `connect` gives error.Unsafe for a server of another user, before
//! the caller sends a byte.
//!
//! A wait has a timeout in milliseconds, so the thread of a server can
//! check a stop flag: `Listener.accept` and `Conn.wait` return null or
//! false at the end of the time. `writeSecret` writes a file of mode
//! 0600 (or with the DACL of the user) that did not exist, and
//! `readSecret` reads one: the token of a service.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");

pub const supported = switch (builtin.os.tag) {
    .linux, .macos, .windows => true,
    else => false,
};

pub const Error = error{ Failed, TooLong, Unsafe, OutOfMemory };

const win = builtin.os.tag == .windows;
const impl = if (win) @import("localsock_windows.zig") else if (supported) @import("localsock_posix.zig") else @import("localsock_none.zig");

pub const Listener = impl.Listener;
pub const Conn = impl.Conn;
pub const connect = impl.connect;
pub const writeSecret = impl.writeSecret;
pub const readSecret = impl.readSecret;
pub const remove = impl.remove;
pub const pid = impl.pid;
pub const privateDir = impl.privateDir;
pub const checkDir = impl.checkDir;
pub const checkFile = impl.checkFile;

/// Writes all of `bytes` to `c`.
pub fn writeAll(c: *Conn, bytes: []const u8) Error!void {
    var off: usize = 0;
    while (off < bytes.len) off += try c.write(bytes[off..]);
}
