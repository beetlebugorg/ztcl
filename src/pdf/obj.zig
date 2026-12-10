//! The objects of a PDF file (ISO 32000-2, 7.3): null, booleans,
//! numbers, names, strings, arrays, dictionaries, streams, and the
//! references to indirect objects.
//!
//! The objects of a document live in the arena of the document. A name
//! and a string hold their decoded bytes: a name has no `#xx` escapes,
//! and a string has no escapes and no hex digits. The data of a stream
//! is its raw bytes, before the filters, as a slice of the file or of
//! the arena.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

pub const Ref = struct {
    num: u32,
    gen: u16,

    pub fn eql(a: Ref, b: Ref) bool {
        return a.num == b.num and a.gen == b.gen;
    }
};

pub const Object = union(enum) {
    null,
    boolean: bool,
    int: i64,
    real: f64,
    name: []const u8,
    string: []const u8,
    array: []const Object,
    dict: Dict,
    ref: Ref,
    stream: Stream,

    /// The number of an int or a real.
    pub fn number(o: Object) ?f64 {
        return switch (o) {
            .int => |i| @floatFromInt(i),
            .real => |r| r,
            else => null,
        };
    }

    pub fn integer(o: Object) ?i64 {
        return switch (o) {
            .int => |i| i,
            // A real with no fraction, as some producers write a count.
            .real => |r| if (r == @trunc(r) and @abs(r) < 1e15) @intFromFloat(r) else null,
            else => null,
        };
    }

    pub fn isName(o: Object, n: []const u8) bool {
        return o == .name and std.mem.eql(u8, o.name, n);
    }

    /// The dictionary of a dictionary or of a stream.
    pub fn dictOf(o: Object) ?Dict {
        return switch (o) {
            .dict => |d| d,
            .stream => |s| s.dict,
            else => null,
        };
    }
};

/// A dictionary: the keys (decoded names) and the values in the order
/// of the file. A key that is in the file twice has the value of the
/// last one.
pub const Dict = struct {
    keys: []const []const u8 = &.{},
    vals: []const Object = &.{},

    pub fn get(d: Dict, key: []const u8) ?Object {
        var i = d.keys.len;
        while (i > 0) {
            i -= 1;
            if (std.mem.eql(u8, d.keys[i], key)) return d.vals[i];
        }
        return null;
    }

    pub fn count(d: Dict) usize {
        return d.keys.len;
    }
};

/// A stream: its dictionary and its raw data.
pub const Stream = struct {
    dict: Dict,
    raw: []const u8,
};

test "a dictionary gives the last value of a key" {
    const d: Dict = .{ .keys = &.{ "A", "B", "A" }, .vals = &.{ .{ .int = 1 }, .{ .int = 2 }, .{ .int = 3 } } };
    try std.testing.expectEqual(@as(i64, 3), d.get("A").?.int);
    try std.testing.expectEqual(@as(i64, 2), d.get("B").?.int);
    try std.testing.expect(d.get("C") == null);
}
