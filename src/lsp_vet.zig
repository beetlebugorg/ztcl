//! The findings of `ztcl vet` as the diagnostics of `ztcl lsp` (ztcl#567).
//!
//! The server checks the text of one open file. So it shows only what one
//! file proves: the arguments of a built-in command and of a proc of the
//! file, and the checks of variables, `expr`, and `return`. The check for
//! unknown commands needs all files of a program, and stays with
//! `ztcl vet`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const Allocator = std.mem.Allocator;
const lsp = @import("lsp.zig");
const vet = @import("vet.zig");

/// A larger text gets the errors of the parser only, as each key that the
/// user types starts a check.
const max_text = 1 << 20;

/// The findings of `text`, in memory of `a`.
pub fn diagnostics(a: Allocator, path: []const u8, text: []const u8) Allocator.Error![]const lsp.Diag {
    if (text.len > max_text) return &.{};
    var v: vet.Vet = .{ .a = a };
    try v.add(path, text);
    try v.run();
    const lines = try lsp.Lines.init(a, text);
    var out: std.ArrayList(lsp.Diag) = .empty;
    for (v.findings.items) |f| {
        if (f.check == .command or f.check == .syntax) continue;
        const at = lines.starts[f.line - 1] + f.column - 1;
        try out.append(a, .{
            .range = lines.rng(at, wordEnd(text, at)),
            .message = f.message,
            // A wrong count is an error, a dead variable is a hint in gray,
            // and the rest are warnings.
            .severity = switch (f.check) {
                .args => 1,
                .unused => 4,
                else => 2,
            },
            .dead = f.check == .unused,
            .code = @tagName(f.check),
        });
    }
    return out.items;
}

/// Sends the findings of the text `uri` to the editor.
pub fn publish(a: Allocator, w: *std.Io.Writer, uri: []const u8, diags: []const lsp.Diag) !void {
    const D = struct { range: lsp.Rng, severity: u8, source: []const u8, code: ?[]const u8, tags: ?[]const u32, message: []const u8 };
    const list = try a.alloc(D, diags.len);
    for (diags, list) |d, *o| o.* = .{
        .range = d.range,
        .severity = d.severity,
        .source = "ztcl",
        .code = d.code,
        .tags = if (d.dead) &.{1} else null,
        .message = d.message,
    };
    const params = try std.json.Stringify.valueAlloc(a, .{ .uri = uri, .diagnostics = list }, .{ .emit_null_optional_fields = false });
    const msg = try std.fmt.allocPrint(a, "{{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/publishDiagnostics\",\"params\":{s}}}", .{params});
    try lsp.writeFrame(w, msg);
}

/// The end of the name at `from`: the editor draws its line below it.
fn wordEnd(text: []const u8, from: usize) usize {
    var i = @min(from + 1, text.len);
    while (i < text.len and (std.ascii.isAlphanumeric(text[i]) or text[i] == '_' or text[i] == ':' or text[i] >= 0x80)) i += 1;
    return i;
}

const testing = std.testing;

test "lsp: the findings of vet that one file proves are diagnostics" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\proc area {w h} {expr {$w * $h}}
        \\proc go {} {
        \\    set über 1; area 2
        \\    puts $nmae
        \\    nosuch 1 2 3
        \\    string length
        \\}
    ;
    const d = try diagnostics(a, "/x/a.tcl", src);
    var out: std.ArrayList(u8) = .empty;
    for (d) |x| try out.appendSlice(a, try std.fmt.allocPrint(a, "{d}:{d}-{d} {d} {s}\n", .{ x.range.start.line, x.range.start.character, x.range.end.character, x.severity, x.code.? }));
    try testing.expectEqualStrings(
        \\2:16-20 1 args
        \\3:9-14 2 unset
        \\5:4-10 1 args
        \\
    , out.items);
    const dead = try diagnostics(a, "/x/b.tcl", "proc go {} {\n  set count 1\n  return 2\n}\n");
    try testing.expectEqual(@as(usize, 1), dead.len);
    try testing.expectEqual(@as(u8, 4), dead[0].severity);
    try testing.expect(dead[0].dead);
}

test "lsp: a text with a syntax error shows that error and no other" {
    const a = testing.allocator;
    var s = lsp.Server.init(a, null);
    defer s.deinit();
    const out = try lsp.run(&s, a, &.{
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"rootUri\":null}}",
        "{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didOpen\",\"params\":{\"textDocument\":{\"uri\":\"file:///x.tcl\",\"text\":\"string length\\n\"}}}",
        "{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didOpen\",\"params\":{\"textDocument\":{\"uri\":\"file:///y.tcl\",\"text\":\"string length\\nputs {x\"}}}",
        "{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didOpen\",\"params\":{\"textDocument\":{\"uri\":\"file:///z.tcl\",\"text\":\"string length a\\n\"}}}",
    });
    defer a.free(out);
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, out, "\"code\":\"args\""));
    try testing.expect(std.mem.indexOf(u8, out, "file:///z.tcl\",\"diagnostics\":[]") != null);
}
