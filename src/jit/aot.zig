//! The AOT target of the code generators of tier 1 (docs/dev/aot-tasks/,
//! task 05).
//!
//! `tier1` makes the code of one `Code` into a buffer: the verifier gives
//! the depth of each instruction, and the templates of `tier1_x64.zig`
//! or `tier1_a64.zig` make the bytes, as `tier1.compile` does for the
//! JIT. It needs no executable region, no system call, and no address of
//! the process: the code reaches the helpers through the table of the
//! context of `enter` and each other place through an offset of the
//! layout, so the same `Code` and the same layout give the same bytes in
//! each process. The layout comes from the record of the runtime of the
//! target (`layout.decode`).
//!
//! The templates of the host are the templates of the target for now;
//! the other CPU comes in task 08.
//!
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const vm = @import("../vm.zig");
const verify = @import("verify.zig");
const layout = @import("layout.zig");
const tier1 = @import("tier1.zig");

const Allocator = std.mem.Allocator;

/// The code of one `Code`: the bytes, and the offset of the code of each
/// instruction or `tier1.no_entry`. The caller frees both.
pub const Out = struct {
    bytes: []u8,
    entries: []u32,

    pub fn free(o: Out, a: Allocator) void {
        a.free(o.bytes);
        a.free(o.entries);
    }
};

/// The tier 1 code of `code` for the layout `l`, or null when the
/// verifier or the templates refuse it. `tier2` adds the counters of the
/// loop heads, as the JIT does with tier 2 on.
pub fn tier1Code(a: Allocator, l: layout.Layout, code: *const vm.Code, tier2: bool) Allocator.Error!?Out {
    return tier1.assembleOnly(a, l, code, tier2);
}
