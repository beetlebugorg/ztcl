//! The tests of `ztcl::wasm component -wit`: the parser of WIT texts, and
//! the check of a component against a world. The component is hex text that
//! `wasm-tools component embed --dummy` and `component new` made from the
//! world `plugin` of `text`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("../ztcl.zig");
const mod = @import("module.zig");
const component = @import("component.zig");
const Check = @import("component_wit.zig").Check;

const text =
    \\package demo:house@1.2.0-rc.1;
    \\
    \\/// The words of both worlds.
    \\interface types {
    \\  type degrees = f64;
    \\  record reading { name: string, value: degrees, at: option<u64> }
    \\  variant answer { show(list<reading>), wait(u32), nothing }
    \\  enum trend { up, down, steady }
    \\  flags rights { read, change }
    \\  type pair = tuple<trend, rights>;
    \\}
    \\
    \\interface clock {
    \\  use types.{reading as entry, pair};
    \\  now: func() -> u64;
    \\  keep: func(e: entry, p: pair) -> result<_, string>;
    \\}
    \\
    \\world base {
    \\  use types.{trend};
    \\  import log: func(line: string, how: trend);
    \\}
    \\
    \\world plugin {
    \\  include base;
    \\  import clock;
    \\  import notes: interface { add: func(text: list<char>); }
    \\  use types.{answer, reading as r};
    \\  export look: func(news: string, old: list<r>) -> result<answer, string>;
    \\  export rest: func(x: result<u8>, %list: bool, a: s8, b: s16, c: s32, d: s64, e: u16, f: f32);
    \\}
    \\
;
const house = "0061736d0d00010007a90101420e017504000764656772656573030000016b77017203046e616d65730576616c7565010261740204000772656164696e670300030170040171030473686f770105000477616974017900076e6f7468696e670000040006616e73776572030006016d0302757004646f776e067374656164790400057472656e64030008016e020472656164066368616e676504000672696768747303000a016f02090b0400047061697203000c0a2001001b64656d6f3a686f7573652f747970657340312e322e302d72632e3105000614020300000772656164696e67030000047061697207480142090203020101040005656e74727903000002030201020400047061697203000201400000770400036e6f770104016a00017301400201650101700300050400046b65657001060a2001001b64656d6f3a686f7573652f636c6f636b40312e322e302d72632e3105030719014203017074014001047465787400010004000361646401010a0a0100056e6f7465730504060b0103000006616e737765720a0c010006616e73776572030005060c010300000772656164696e670a0701000172030007060a01030000057472656e640a0b0100057472656e640300090710014002046c696e657303686f770a01000a080100036c6f67010b01da020061736d010000000136086000017e60087f7f7c7f7e7f7f7f0060027f7f0060037f7f7f0060047f7f7f7f017f60017f0060097f7f7f7f7f7f7e7f7d0060000002740422636d333270327c64656d6f3a686f7573652f636c6f636b40312e322e302d72632e31036e6f77000022636d333270327c64656d6f3a686f7573652f636c6f636b40312e322e302d72632e31046b65657000010c636d333270327c6e6f74657303616464000206636d33327032036c6f6700030307060405060704070503010000077c070c636d333270327c7c6c6f6f6b000411636d333270327c7c6c6f6f6b5f706f737400050c636d333270327c7c72657374000611636d333270327c7c726573745f706f737400070d636d333270325f6d656d6f727902000e636d333270325f7265616c6c6f63000811636d333270325f696e697469616c697a6500090a16060300000b02000b0300000b02000b0300000b02000b017d0061736d0100000001170360087f7f7c7f7e7f7f7f0060027f7f0060037f7f7f00030403000102040501700103030718040130000001310001013200020824696d706f72747301000a330317002000200120022003200420052006200741001100000b0b002000200141011101000b0d0020002001200241021102000b020401000100060801010001036e6f77080501010001000607010000010001300210010102036e6f770000046b656570000106070100000100013102090101010361646400020607010000010001320249020101036c6f67000300000322636d333270327c64656d6f3a686f7573652f636c6f636b40312e322e302d72632e3112010c636d333270327c6e6f746573120206636d333270321203061301000201040d636d333270325f6d656d6f72790182010061736d01000000011a0460087f7f7c7f7e7f7f7f0060027f7f0060037f7f7f00600000024e050661637475616c013000000661637475616c013100010661637475616c01320002046d61696e11636d333270325f696e697469616c697a650003047368696d0824696d706f72747301700103030801030909010041000b03000102061c02010001046b656570000001040e636d333270325f7265616c6c6f63080a0101000203030004040006080101000203616464080e020100030103000100000203000002290201030130000501310006013200070002030661637475616c1205046d61696e1204047368696d120007170370086a010601734002046e65777373036f6c640c000d062802000001040c636d333270327c7c6c6f6f6b0000010411636d333270327c7c6c6f6f6b5f706f7374080d0100000804030004040005090e0b0a0100046c6f6f6b0104000724026a017d00400801780f046c6973747f01617e01627c01637a01647801657b0166760100062802000001040c636d333270327c7c726573740000010411636d333270327c7c726573745f706f737408080100000a01050b100b0a01000472657374010600";

fn decoded(comptime hex: []const u8) ![hex.len / 2]u8 {
    var out: [hex.len / 2]u8 = undefined;
    _ = try std.fmt.hexToBytes(&out, hex);
    return out;
}

/// The message of the check of `house` against a text, or "" when it
/// matches.
fn check(a: std.mem.Allocator, wit: []const u8, world: []const u8) ![]const u8 {
    const bytes = try decoded(house);
    var st: mod.Diag = .{};
    const c = try component.decode(a, &bytes, &st);
    defer c.deinit();
    var k: Check = .{ .a = a, .c = c };
    k.run(wit, world) catch |e| switch (e) {
        error.OutOfMemory => return e,
        else => return k.msg,
    };
    return "";
}

fn expectMessage(from: []const u8, to: []const u8, want: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    if (from.len > 0) try std.testing.expect(std.mem.count(u8, text, from) == 1);
    const wit = if (from.len > 0) try std.mem.replaceOwned(u8, a, text, from, to) else to;
    try std.testing.expectEqualStrings(want, try check(a, wit, "plugin"));
}

test "a component matches its world" {
    try expectMessage("", text, "");
    // An alias has no type of its own, and the names of types do not count.
    try expectMessage("  type degrees = f64;", "  type d2 = f64; type degrees = d2;", "");
    try expectMessage("at: option<u64> }", "at: option<u64>, }", "");
    // The world can have more imports than the component has.
    try expectMessage("  import clock;", "  import clock; import more: func() -> u8;", "");
    try expectMessage("  now: func", "  zone: func() -> string; now: func", "");
    // The component can have more exports than the world has.
    try expectMessage("  export rest: func(x: result<u8>, %list: bool, a: s8, b: s16, c: s32, d: s64, e: u16, f: f32);", "", "");
    try expectMessage("interface clock", "/* a /* b */ c */ // d\n@since(version = 1.0.0)\ninterface clock", "");
}

test "a component that asks for more than its world" {
    const start = "the component imports what the world \"plugin\" does not have: ";
    try expectMessage("  include base;", "", start ++ "\"log\"");
    try expectMessage("  import clock;", "", start ++ "\"demo:house/clock@1.2.0-rc.1 now\", \"demo:house/clock@1.2.0-rc.1 keep\"");
    try expectMessage("  now: func() -> u64;", "", start ++ "\"demo:house/clock@1.2.0-rc.1 now\"");
    try expectMessage("import notes", "import note", start ++ "\"notes add\"");
    try expectMessage("house@1.2.0-rc.1", "house@1.2.0", start ++ "\"demo:house/clock@1.2.0-rc.1 now\", \"demo:house/clock@1.2.0-rc.1 keep\"");
}

test "a component without an export of its world" {
    try expectMessage("export look", "export find: func(); export look2", "the component does not export what the world \"plugin\" has: \"find\", \"look2\"");
}

test "a component with another type than its world" {
    const look = "the export \"look\" has another type than in the world \"plugin\": ";
    const rest = "the export \"rest\" has another type than in the world \"plugin\": ";
    const log = "the import \"log\" has another type than in the world \"plugin\": ";
    const keep = "the import \"demo:house/clock@1.2.0-rc.1 keep\" has another type than in the world \"plugin\": ";
    try expectMessage("degrees = f64", "degrees = f32", keep ++ "parameter \"e\", field \"value\": the component has f64, and the world has f32");
    try expectMessage("option<u64>", "option<s64>", keep ++ "parameter \"e\", field \"at\", value of the option: the component has u64, and the world has s64");
    try expectMessage(", at: option<u64>", "", keep ++ "parameter \"e\": the component has the field \"at\", and the world has no such field");
    try expectMessage("at: option<u64>", "at: option<u64>, no: u8", keep ++ "parameter \"e\": the component has no field \"no\", and the world has it");
    try expectMessage("tuple<trend, rights>", "tuple<rights, trend>", keep ++ "parameter \"p\", value 0: the component has enum, and the world has flags");
    try expectMessage("tuple<trend, rights>", "tuple<trend>", keep ++ "parameter \"p\": the component has 2 values, and the world has 1 values");
    try expectMessage("result<_, string>;", "result<u8, string>;", keep ++ "result, ok: the component has no value, and the world has u8");
    try expectMessage("read, change", "read, write", keep ++ "parameter \"p\", value 1: the component has the flag \"change\", and the world has the flag \"write\"");
    try expectMessage("up, down, steady", "up, down", keep ++ "parameter \"p\", value 0: the component has the case \"steady\", and the world has no such case");
    try expectMessage("wait(u32)", "wait", look ++ "result, ok, case \"wait\": the component has u32, and the world has no value");
    try expectMessage("wait(u32)", "hold(u32)", look ++ "result, ok: the component has the case \"wait\", and the world has the case \"hold\"");
    try expectMessage("old: list<r>", "old: r", look ++ "parameter \"old\": the component has list, and the world has record");
    try expectMessage("-> result<answer, string>", "", look ++ "result: the component has result, and the world has no value");
    try expectMessage("d: s64,", "", rest ++ "parameter \"e\": the component has \"d\", and the world has \"e\"");
    try expectMessage(", f: f32", "", rest ++ "parameter \"f\": the component has one, and the world has none");
    try expectMessage("%list: bool", "%list: char", rest ++ "parameter \"list\": the component has bool, and the world has char");
    try expectMessage("line: string", "text: string", log ++ "parameter \"text\": the component has \"line\", and the world has \"text\"");
}

test "a wrong WIT text" {
    try expectMessage("", "", "line 1: the text has no \"package\" line");
    try expectMessage("", "\x00\xff", "line 1: the text has no \"package\" line");
    try expectMessage("", "package a:b;\nworld x {", "line 2: expected an import, an export, or a type");
    try expectMessage("", "package a:b;\nuse c:d/e", "line 2: expected \";\"");
    try expectMessage("", "package a:b;\n/* x", "line 2: a comment has no end at \"/*\"");
    try expectMessage("", "package a:b;\nworld x {}", "the text has no world \"plugin\". It has: \"x\"");
    try expectMessage("down, steady", "down steady", "line 8: expected \",\" or \"}\" at \"steady\"");
    try expectMessage("down, steady", "down, up", "line 8: this name is there twice at \"up\"");
    try expectMessage("world base", "world plugin", "line 24: this world is there twice at \"{\"");
    try expectMessage("enum trend", "enum answer", "line 8: this name is there twice at \"answer\"");
    try expectMessage("enum trend", "enum a-Bc", "line 8: a name must have words of letters and digits with \"-\" between them at \"a-Bc\"");
    try expectMessage("degrees = f64", "degrees = degrees", "a type of \"demo:house/types@1.2.0-rc.1\" has itself inside");
    try expectMessage("degrees = f64", "degrees = list<answer>", "a type of \"demo:house/types@1.2.0-rc.1\" has itself inside");
    try expectMessage("wait(u32)", "wait(who)", "\"demo:house/types@1.2.0-rc.1\" has no type \"who\"");
    try expectMessage("use types.{trend}", "use typos.{trend}", "\"demo:house/base@1.2.0-rc.1\" has no type \"trend\"");
    try expectMessage("include base", "include basis", "the text has no world \"demo:house/basis@1.2.0-rc.1\"");
    try expectMessage("import clock", "import clocks", "the text has no interface \"demo:house/clocks@1.2.0-rc.1\"");
    try expectMessage("import clock;", "import clock; import log: func();", "two worlds of the \"include\" lines have the name \"log\"");
}

test "a world with a part that ztcl does not support" {
    try expectMessage("import clock;", "export clock;", "the world \"plugin\" exports the interface \"demo:house/clock@1.2.0-rc.1\"");
    try expectMessage("export look: func", "export look: async func", "the world \"plugin\" has the async function \"look\"");
    try expectMessage("news: string", "news: stream<u8>", "the function \"look\" of the world \"plugin\" has a resource, a stream, or a future");
    try expectMessage("include base;", "include base with { log as l };", "line 25: other names in an \"include\" are not supported at \"with\"");
    try expectMessage("", text ++ "package c:d { interface e {} }", "line 32: a package inside a file is not supported at \"{\"");
    try expectMessage("interface clock", "@unstable(feature = x) interface clock", "line 13: an unstable item is not supported at \"unstable\"");
}

test "types of a WIT text that nest too deep" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, "package a:b; world plugin { type t = ");
    for (0..100_000) |_| try out.appendSlice(a, "list<");
    try std.testing.expectEqualStrings("line 1: types nest more than 100 levels at \"list\"", try check(a, out.items, ""));

    out.clearRetainingCapacity();
    try out.appendSlice(a, "package a:b; world plugin { type t0 = u8;");
    for (1..50_000) |i| try out.print(a, "type t{d} = list<t{d}>;", .{ i, i - 1 });
    try out.append(a, '}');
    try std.testing.expectEqualStrings("the types nest more than 200 levels", try check(a, out.items, ""));

    // Each type has the type before it two times.
    out.clearRetainingCapacity();
    try out.appendSlice(a, "package a:b; world plugin { type t0 = u8;");
    for (1..60) |i| try out.print(a, "type t{d} = tuple<t{d}, t{d}>;", .{ i, i - 1, i - 1 });
    try out.appendSlice(a, "export look: func(news: t59); }");
    try std.testing.expect(std.mem.startsWith(u8, try check(a, out.items, ""), "the component imports"));
}

test "a chain of use lines in a WIT text" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_]usize{ 20, 21 }, [_]?[]const u8{ null, "\"a:b/i21\" has no type \"t\" within 20 \"use\" lines" }) |n, want| {
        var out: std.ArrayList(u8) = .empty;
        try out.appendSlice(a, "package a:b; interface i0 { type t = u8; }");
        for (1..n + 1) |i| try out.print(a, "interface i{d} {{ use i{d}.{{t}}; }}", .{ i, i - 1 });
        try out.print(a, "world plugin {{ import i{d}; }}", .{n});
        const got = try check(a, out.items, "");
        if (want) |w| try std.testing.expectEqualStrings(w, got) else try std.testing.expect(std.mem.startsWith(u8, got, "the component imports"));
    }
}

test "cut and changed WIT texts" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for (0..text.len - 2) |n| {
        try std.testing.expect((try check(a, text[0..n], "plugin")).len > 0);
        _ = arena.reset(.retain_capacity);
    }
    var prng: std.Random.DefaultPrng = .init(7);
    const r = prng.random();
    for (0..5_000) |_| {
        const wit = try a.dupe(u8, text);
        for (0..1 + r.uintLessThan(usize, 3)) |_| {
            wit[r.uintLessThan(usize, wit.len)] = if (r.boolean()) text[r.uintLessThan(usize, text.len)] else r.int(u8);
        }
        _ = try check(a, wit, "plugin");
        _ = arena.reset(.retain_capacity);
    }
}

fn checkWith(a: std.mem.Allocator) !void {
    var arena: std.heap.ArenaAllocator = .init(a);
    defer arena.deinit();
    try std.testing.expectEqualStrings("", try check(arena.allocator(), text, "plugin"));
}

test "the check of a component when memory runs out" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, checkWith, .{});
}

test "ztcl::wasm component with -wit" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const setup = "package require ztcl::wasm; set b [binary decode hex {" ++ house ++ "}]; set w {" ++ text ++ "}";
    _ = try it.eval(setup);
    for ([_][2][]const u8{
        .{ "string match wasmcomp* [ztcl::wasm component $b -wit $w -world plugin]", "1" },
        .{ "catch {ztcl::wasm component $b -wit $w} m o; list $m [dict get $o -errorcode]", "{wrong WIT text: the text has 2 worlds, so -world must have the name of one: \"base\", \"plugin\"} {ZTCL WASM WIT}" },
        .{ "catch {ztcl::wasm component $b -wit $w -world base} m o; dict get $o -errorcode", "ZTCL WASM COMPONENT WORLD" },
        .{ "catch {ztcl::wasm component $b -wit [string map {{import clock} {export clock}} $w] -world plugin} m o; dict get $o -errorcode", "ZTCL WASM COMPONENT UNSUPPORTED" },
        .{ "catch {ztcl::wasm component $b -world plugin} m; set m", "-world needs -wit" },
        .{ "catch {ztcl::wasm component $b -wit} m; set m", "missing value for option \"-wit\"" },
        .{ "catch {ztcl::wasm component $b -with x} m; set m", "bad option \"-with\": must be -wit or -world" },
    }) |c| try std.testing.expectEqualStrings(c[1], try it.str(try it.eval(c[0])));
}
