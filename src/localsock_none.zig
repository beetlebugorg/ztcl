//! The form of `localsock.zig` for a target with no local socket, such
//! as WASI and the browser: each call fails, and the build has no call
//! of a system.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const Error = @import("localsock.zig").Error;

pub const Listener = struct {
    pub fn open(_: []const u8) Error!Listener {
        return error.Failed;
    }
    pub fn accept(_: *Listener, _: i32) Error!?Conn {
        return null;
    }
    pub fn wake(_: *Listener) void {}
    pub fn close(_: *Listener) void {}
};
pub const Conn = struct {
    pub fn read(_: *Conn, _: []u8) Error!usize {
        return error.Failed;
    }
    pub fn write(_: *Conn, _: []const u8) Error!usize {
        return error.Failed;
    }
    pub fn wait(_: *Conn, _: i32) bool {
        return false;
    }
    pub fn close(_: *Conn) void {}
};
pub fn connect(_: []const u8) Error!Conn {
    return error.Failed;
}
pub fn writeSecret(_: []const u8, _: []const u8) Error!void {
    return error.Failed;
}
pub fn readSecret(_: []const u8, _: []u8) Error![]u8 {
    return error.Failed;
}
pub fn remove(_: []const u8) void {}
pub fn privateDir(_: []const u8) Error!void {
    return error.Failed;
}
pub fn checkDir(_: []const u8) Error!void {
    return error.Failed;
}
pub fn checkFile(_: []const u8) Error!void {
    return error.Failed;
}
pub fn pid() u32 {
    return 0;
}
