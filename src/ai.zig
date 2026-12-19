//! The module `ztcl::ai` (ztcl#2531): a client of the Messages API of
//! Claude. The module is Tcl code (`ai.tcl`) on `ztcl::json`, the sockets
//! of the host, and `ztcl::tls` for an https endpoint. `send` posts one
//! request and reads the reply; `stream` reads the reply as server-sent
//! events from `fileevent` and calls a command with each piece of text.
//! The key goes only into the header of the request.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const mods = @import("modules.zig");
const interp = @import("interp/interp.zig");

pub const modules: []const mods.Module = &.{.{
    .name = "ztcl::ai",
    .version = "0.1",
    .needs = @backingInt(interp.Capability.socket) | @backingInt(interp.Capability.channels),
    .script = @embedFile("ai.tcl"),
}};
