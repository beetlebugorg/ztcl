//! A thread of Windows that reserves its stack and commits only the
//! pages it uses (ztcl#1276). `std.Thread` gives the stack size to
//! `NtCreateThreadEx` as the commit size, so each thread committed all
//! of its stack.
// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

const HANDLE = *anyopaque;
const DWORD = u32;
/// `dwStackSize` is the reserve of the stack: the commit stays the one
/// of the executable.
const stack_size_param_is_a_reservation: DWORD = 0x00010000;
const infinite: DWORD = 0xFFFFFFFF;

extern "kernel32" fn CreateThread(attrs: ?*anyopaque, stack: usize, start: *const fn (?*anyopaque) callconv(.winapi) DWORD, param: ?*anyopaque, flags: DWORD, id: ?*DWORD) callconv(.winapi) ?HANDLE;
extern "kernel32" fn WaitForSingleObject(h: HANDLE, ms: DWORD) callconv(.winapi) DWORD;
extern "kernel32" fn CloseHandle(h: HANDLE) callconv(.winapi) i32;

pub const SpawnConfig = struct {
    stack_size: usize,
    allocator: std.mem.Allocator,
};

pub const Thread = struct {
    handle: HANDLE,
    free: *const fn (*anyopaque) void,
    ctx: *anyopaque,

    pub fn spawn(config: SpawnConfig, comptime f: anytype, args: anytype) !Thread {
        const Args = @TypeOf(args);
        const Ctx = struct {
            args: Args,
            gpa: std.mem.Allocator,
            fn entry(p: ?*anyopaque) callconv(.winapi) DWORD {
                const c: *@This() = @ptrCast(@alignCast(p.?));
                _ = @call(.auto, f, c.args);
                return 0;
            }
            fn free(p: *anyopaque) void {
                const c: *@This() = @ptrCast(@alignCast(p));
                c.gpa.destroy(c);
            }
        };
        const c = try config.allocator.create(Ctx);
        errdefer config.allocator.destroy(c);
        c.* = .{ .args = args, .gpa = config.allocator };
        const h = CreateThread(null, config.stack_size, Ctx.entry, c, stack_size_param_is_a_reservation, null) orelse return error.SystemResources;
        return .{ .handle = h, .free = Ctx.free, .ctx = c };
    }

    pub fn join(t: Thread) void {
        _ = WaitForSingleObject(t.handle, infinite);
        _ = CloseHandle(t.handle);
        t.free(t.ctx);
    }
};
