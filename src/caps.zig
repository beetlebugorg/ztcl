//! The Tcl release that an interpreter follows (`TclVersion`), the
//! capabilities that an embedder turns on (`Capability`), and the return
//! codes of `return -code` (`ReturnCode`), from `interp.zig`. The
//! capabilities are bits of `Interp.capabilities`; `Interp.allow` turns
//! them on and registers their commands. `interp.zig` names each public
//! declaration of this file, so the other files keep their `interp.X`
//! names.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");

/// The Tcl release whose behavior an interpreter follows. Each command
/// whose behavior differs between the releases reads `Interp.tcl`.
/// `Interp.init` gives 8.6. `Tcl_CreateInterp` of libztcl gives the
/// release of its C API level (`-Dtcl-api`, src/cext/api.zig). The hosts
/// of ztcl (the `ztcl` program, the programs of `ztcl build`, and the
/// wasm builds) start at `host_default`.
pub const TclVersion = enum {
    v8_6,
    /// Tcl 9.0 (ztcl#1359): the commands follow 9.1, and `info
    /// patchlevel` gives 9.0.4, the release of the C API level 9.0 of
    /// libztcl.
    v9_0,
    v9_1,

    /// The version of a `--tcl` option or of `interp create -tcl`:
    /// "8.6", "9.0", or "9.1". Null for other text.
    pub fn parse(text: []const u8) ?TclVersion {
        if (std.mem.eql(u8, text, "8.6")) return .v8_6;
        if (std.mem.eql(u8, text, "9.0")) return .v9_0;
        if (std.mem.eql(u8, text, "9.1")) return .v9_1;
        return null;
    }

    /// The release of an interpreter of a host of ztcl, with no `--tcl`
    /// option and no `ZTCL_TCL`.
    pub const host_default: TclVersion = .v9_1;

    /// The value of `info tclversion`.
    pub fn version(v: TclVersion) []const u8 {
        return switch (v) {
            .v8_6 => "8.6",
            .v9_0 => "9.0",
            .v9_1 => "9.1",
        };
    }

    /// The value of `info patchlevel` and of `package provide Tcl`.
    pub fn patchLevel(v: TclVersion) []const u8 {
        return switch (v) {
            .v8_6 => "8.6.16",
            .v9_0 => "9.0.4",
            .v9_1 => "9.1.0",
        };
    }
};

test "caps: the release 9.0" {
    try std.testing.expectEqual(TclVersion.v9_0, TclVersion.parse("9.0").?);
    try std.testing.expectEqualStrings("9.0", TclVersion.v9_0.version());
    try std.testing.expectEqualStrings("9.0.4", TclVersion.v9_0.patchLevel());
    try std.testing.expect(TclVersion.parse("9.2") == null);
}

/// An optional group of commands. The default interpreter has none.
/// The embedder turns one on with `Interp.allow`.
pub const Capability = enum(u64) {
    package = 1,
    interp = 2,
    clock = 4,
    channels = 8,
    file = 16,
    /// The event loop: `after`, `vwait`, `update`, and `fileevent`.
    event = 32,
    /// `socket`, for loopback addresses only.
    socket = 64,
    /// `exec`, `pid`, and command pipelines. A process is outside the
    /// root folder and outside each limit: this capability gives a
    /// script the full power of the user. It is not sandboxed. It
    /// includes `env`, and each program gets the environment of the host
    /// (ztcl#1179).
    exec = 128,
    /// Entropy from the system: `ztcl::crypto random`, `uuid`, and keys.
    random = 256,
    /// A read of the environment: the array `env`, `info hostname`, and
    /// the folders of the user. It starts no program.
    env = 512,
    /// `sqlite3` (src/sqlite/cmd.zig), in a build with the module sqlite.
    /// A database in memory needs only this; a file also needs `file`.
    sqlite = 1024,
    /// The commands of the Thread package: `thread::*`, `tsv::*`, and
    /// `tpool::*`. Each thread has its own interpreter (`thread.zig`).
    thread = 2048,
    /// Reads of the zip mounts of `vfs.zig` (`//zipfs:/`): `open` for
    /// reading, `source`, `glob`, the `file` queries, and `zipfs`. A
    /// path outside a mount is an error, so it gives no access to the
    /// host.
    embedded = 4096,
    /// `ztcl::open`: a URL or a file in the default app of the host. A
    /// file also needs `file`. The app is outside the root folder and
    /// outside each limit, with the power of the user. It is not
    /// sandboxed.
    launch = 8192,
    /// `ztcl::win::registry`: the keys of `Interp.hosts.registry_allow` and the
    /// keys below them, on Windows. A key such as `Run` starts a program
    /// at the next login, so the list is the only reach.
    registry = 16384,
    // 16384 is `registry`, and 32768 is `notify`.
    /// `ztcl::mac::keychain`: the generic passwords of the login keychain,
    /// for the services of `Interp.hosts.keychain_allow` only, on macOS.
    keychain = 65536,
    /// `ztcl::mac::defaults`: the user defaults of the domains of
    /// `Interp.hosts.defaults_allow` only, on macOS.
    defaults = 131072,
    /// `ztcl::notify`: a notification of the system with the texts of the
    /// script. 16384 is `registry` of ztcl#150.
    notify = 32768,
    /// `ztcl::vm`: small Linux guests on the hypervisor of the host
    /// (ztcl#203), within `Interp.hosts.vm`. A path of a guest also needs
    /// `file`, and a channel of a guest needs `channels`.
    vm = 262144,
    /// `load` of Tcl C packages, in a build with `-Dcext`. The code of a
    /// package runs with the rights of the process, outside the root
    /// folder and outside each limit. It is not sandboxed.
    cext = 524288,
    /// `ztcl::win::credential`: the generic credentials of the Credential
    /// Manager, for the services of `Interp.hosts.credential_allow` only, on
    /// Windows.
    credential = 1048576,
    /// `ztcl::meter`, and `-meter` of `thread::create` and `interp
    /// create`: the counts of compute units, time, memory, and I/O of
    /// ztcl#243. The counts of time depend on the host.
    meter = 2097152,
    /// `-allow-downgrade` of `ztcl::vm image install` and `fetch`: a
    /// release with a counter below the highest of the store. Each program
    /// that uses the store then boots the older image.
    vm_downgrade = 4194304,
    /// `ztcl::location`: the position of the device, within
    /// `Interp.hosts.device` (docs/dev/device-apis.md). The user's
    /// permission of the OS comes first.
    location = 8388608,
    /// `ztcl::motion`: the motion sensors and the heading of the device,
    /// within `Interp.hosts.device` (docs/dev/device-apis.md).
    sensors = 16777216,
    /// `ztcl::audio`: sounds and the audio session, within
    /// `Interp.hosts.device`. A sound file also needs `channels`.
    audio = 33554432,
    /// `ztcl::device`: vibration, haptics, battery, and network state,
    /// within `Interp.hosts.device` (docs/dev/device-apis.md).
    device = 67108864,
    /// `tui::`: widgets of Tk drawn in a terminal (docs/modules/tui.md).
    /// The commands read the keys and write the terminal of the process.
    tui = 134217728,
    /// `ztcl::sysinfo`: the numbers of the host, read only: the
    /// processors, the memory, the processes, the disks, the network, the
    /// GPUs, and the battery (docs/modules/sysinfo.md). The values depend
    /// on the host, and the list of processes shows the names and the
    /// command lines of the other programs of the user.
    sysinfo = 268435456,
    /// `ztcl::sysinfo signal` and `nice`: send a signal to a process, or
    /// change its priority (docs/modules/sysinfo.md). The OS decides
    /// which processes the user can reach, so a script can end each
    /// program of the user.
    signal = 536870912,
    /// The GPU backend of `ztcl::tensor` (docs/dev/tensor-gpu.md): the
    /// command `ztcl::tensor gpu` and the device `gpu` of `ztcl::tensor
    /// to`, in a build with `-Dgpu=true`. The kernels run on the GPU of
    /// the host within `Interp.gpu_memory_limit`. The driver of NVIDIA
    /// keeps a cache of compiled code in the home folder of the user.
    gpu = 1073741824,
    /// `ztcl::audio listen` and `inputs`: the samples of a microphone or
    /// other sound input, within `Interp.hosts.device` (`audio/mic.zig`).
    /// The OS can ask the user for permission first.
    mic = 2147483648,
    /// `dde` of Tcl on Windows (`dde.zig`): the package `dde` (1.5.0, or
    /// 1.4.4 of Tcl 8.6). A client reaches the services of
    /// `Interp.hosts.dde_allow`. A server of `dde servername` lets each program
    /// of the desktop of the user run a script in the interpreter, unless
    /// a `-handler` proc decides what runs (`Interp.dde_strict` makes the
    /// proc a need).
    dde = 1 << 32,
    /// `ztcl::linux::*` (`linux.zig`): calls on the D-Bus buses of the
    /// desktop of the user, on Linux. A call reaches each service of the
    /// session bus, such as the portals, and the system bus with
    /// `-system`.
    linux = 1 << 33,
    /// `ztcl::screen` (`screen/cmd.zig`): pictures of the screen of the
    /// user, of a display, and of a window. The consent of the system is
    /// the second gate (ztcl#2378).
    screen = 1 << 34,
    /// `ztcl::service` (`service.zig`): messages to the service manager
    /// of the process (systemd on Linux), such as READY=1 and
    /// WATCHDOG=1. They go to the socket of NOTIFY_SOCKET of
    /// `Interp.hosts.env` and to no other (ztcl#2648).
    service = 1 << 35,
    /// The bits of a list of names such as "package,interp".
    pub fn parse(text: []const u8) ?u64 {
        var bits: u64 = 0;
        var iter = std.mem.tokenizeScalar(u8, text, ',');
        while (iter.next()) |w| {
            const c = std.meta.stringToEnum(Capability, w) orelse return null;
            bits |= @backingInt(c);
        }
        return bits;
    }
};

test "each capability keeps its bit in the set of 64 bits" {
    // The bits of the 32 capabilities of the set of 32 bits (ztcl#2186):
    // a store, a message of an isolated thread, and a mask of an
    // embedder keep their meaning.
    const want = [_]struct { []const u8, u64 }{
        .{ "package", 1 },          .{ "interp", 2 },        .{ "clock", 4 },              .{ "channels", 8 },
        .{ "file", 16 },            .{ "event", 32 },        .{ "socket", 64 },            .{ "exec", 128 },
        .{ "random", 256 },         .{ "env", 512 },         .{ "sqlite", 1024 },          .{ "thread", 2048 },
        .{ "embedded", 4096 },      .{ "launch", 8192 },     .{ "registry", 16384 },       .{ "notify", 32768 },
        .{ "keychain", 65536 },     .{ "defaults", 131072 }, .{ "vm", 262144 },            .{ "cext", 524288 },
        .{ "credential", 1 << 20 }, .{ "meter", 1 << 21 },   .{ "vm_downgrade", 1 << 22 }, .{ "location", 1 << 23 },
        .{ "sensors", 1 << 24 },    .{ "audio", 1 << 25 },   .{ "device", 1 << 26 },       .{ "tui", 1 << 27 },
        .{ "sysinfo", 1 << 28 },    .{ "signal", 1 << 29 },  .{ "gpu", 1 << 30 },          .{ "mic", 1 << 31 },
    };
    for (want) |w| {
        const c = std.meta.stringToEnum(Capability, w[0]).?;
        try std.testing.expectEqual(w[1], @backingInt(c));
        try std.testing.expectEqual(w[1], Capability.parse(w[0]).?);
    }
    try std.testing.expectEqual(@as(u64, 1 | (1 << 31)), Capability.parse("package,mic").?);
    try std.testing.expectEqual(@as(u64, 1 << 32), Capability.parse("dde").?);
    try std.testing.expectEqual(@as(u64, 1 << 33), Capability.parse("linux").?);
    try std.testing.expectEqual(@as(u64, 1 << 34), Capability.parse("screen").?);
    try std.testing.expectEqual(@as(u64, 1 << 35), Capability.parse("service").?);
}

pub const ReturnCode = enum(u32) { ok = 0, @"error" = 1, @"return" = 2, @"break" = 3, @"continue" = 4, _ };
