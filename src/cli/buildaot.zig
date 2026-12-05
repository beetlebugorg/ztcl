//! The compiled code of `ztcl build --aot` (docs/dev/aot-tasks/, task 06).
//!
//! `compile` finds each `proc` command of the top level of each script
//! with four literal words, and runs only those commands in a scratch
//! interpreter with no capability. Then the body of each proc compiles to
//! bytecode as at its first call (`vm.compileProc`), and the AOT target
//! of tier 1 (`jit/aot.zig`) makes its machine code for the layout of the
//! runtime, with no tier 2. The code of each function goes into the code
//! region of the runtime file (`jit/aotregion.zig`) at an offset aligned
//! to 16 bytes, and the trap instructions of the region stay in each gap.
//! The table gives the hash of the bytecode of each function, its place
//! in the region, and its entries. A `Code` that the verifier or the
//! templates refuse, or a proc command that fails in the scratch
//! interpreter, has no function, and it runs in the interpreter.
//!
//! The functions use only byte slices and the interpreter, so the same
//! code can run in `ztcl.wasm`. The caller signs a Mach-O file after the
//! change of the region (`buildnative.bundle`).
//!
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("../interp.zig");
const vm = @import("../vm.zig");
const value = @import("../value.zig");
const aot = @import("../jit/aot.zig");
const aotregion = @import("../jit/aotregion.zig");
const layout = @import("../jit/layout.zig");

const Allocator = std.mem.Allocator;
const Interp = interp.Interp;

/// A script of the program.
pub const Script = struct { name: []const u8, text: []const u8 };

pub const Result = struct {
    /// The bytes of the table entry, or null when the code does not fit.
    table: ?[]u8,
    /// The procs with a function, and the procs found.
    funcs: usize,
    procs: usize,
    /// The bytes of code, with the gaps, and the bytes of the region.
    code_len: usize,
    region_len: usize,
};

pub const Error = error{ NoRegion, TwoRegions, BadLayout } || Allocator.Error;

/// Compiles the procs of `scripts` and writes their code into the region
/// of `bin`. `record` is the layout record of the runtime. `a` is an
/// arena. `gpa` is the allocator of the scratch interpreter.
pub fn compile(a: Allocator, gpa: Allocator, bin: []u8, record: []const u8, tcl: interp.TclVersion, scripts: []const Script) Error!Result {
    const region = try aotregion.find(bin);
    const l = layout.decode(record) orelse return error.BadLayout;
    var it: Interp = undefined;
    try it.init(gpa);
    defer it.deinit();
    it.disableJit();
    it.setTclVersion(tcl) catch {};

    const Item = struct { hash: u64, code: *vm.Code };
    var items: std.ArrayList(Item) = .empty;
    var procs: usize = 0;
    for (scripts) |s| {
        const parsed = it.compile(try it.alloc().dupe(u8, s.text)) catch continue;
        for (parsed.cmds) |*cmd| {
            const code = procCode(&it, cmd) orelse continue;
            procs += 1;
            const h = aot.codeHash(code);
            for (items.items) |x| {
                if (x.hash == h) break;
            } else try items.append(a, .{ .hash = h, .code = code });
        }
    }
    std.mem.sortUnstable(Item, items.items, {}, struct {
        fn less(_: void, x: Item, y: Item) bool {
            return x.hash < y.hash;
        }
    }.less);

    // A copy of the region, so each gap keeps its trap instructions.
    const buf = try a.dupe(u8, bin[region.off..][0..region.len]);
    var funcs: std.ArrayList(aot.Func) = .empty;
    var at: usize = 0;
    for (items.items) |x| {
        const out = (try aot.tier1Code(a, l, x.code, false)) orelse continue;
        at = std.mem.alignForward(usize, at, 16);
        if (out.bytes.len > buf.len -| at) {
            at += out.bytes.len;
            continue;
        }
        @memcpy(buf[at..][0..out.bytes.len], out.bytes);
        try funcs.append(a, .{ .hash = x.hash, .off = @intCast(at), .len = @intCast(out.bytes.len), .entries = out.entries });
        at += out.bytes.len;
    }
    if (at > buf.len) return .{ .table = null, .funcs = funcs.items.len, .procs = procs, .code_len = at, .region_len = buf.len };
    @memcpy(bin[region.off..][0..region.len], buf);
    const sum = std.hash.Wyhash.hash(0, buf[0..at]);
    const table = try aot.writeTable(a, record, @intCast(at), sum, funcs.items);
    return .{ .table = table, .funcs = funcs.items.len, .procs = procs, .code_len = at, .region_len = buf.len };
}

/// The code generator of `compileAny`.
pub const Backend = enum { tier1, llvm, llvm_tbaa };

/// `compileLlvm` for an LLVM backend in a build with `-Dllvm-aot`, else
/// `compile`.
pub fn compileAny(a: Allocator, gpa: Allocator, io: std.Io, backend: Backend, bin: []u8, record: []const u8, tcl: interp.TclVersion, scripts: []const Script) (Error || error{LlvmFailed})!Result {
    const options = @import("build_options");
    if (comptime @hasDecl(options, "llvm_aot") and options.llvm_aot) if (backend != .tier1) return compileLlvm(a, gpa, io, backend == .llvm_tbaa, bin, record, tcl, scripts);
    return compile(a, gpa, bin, record, tcl, scripts);
}

/// `compile` through LLVM (`-Dllvm-aot`, a spike): the procs go to one
/// module of LLVM IR (`jit/llvm_ir.zig`), `zig cc -O2 -c` makes an ELF
/// object of it, and the section `.text` of the object goes into the
/// region. The object must have no relocation of `.text`: the code
/// reaches each other place through the context. Each entry of a
/// function is its offset 0. With `tbaa`, each load and store has an
/// access tag of the type-based alias analysis of LLVM. The files stay in `.ztcl-llvm-aot/` of the
/// current folder. Only x86-64 Linux has this form.
pub fn compileLlvm(a: Allocator, gpa: Allocator, io: std.Io, tbaa: bool, bin: []u8, record: []const u8, tcl: interp.TclVersion, scripts: []const Script) (Error || error{LlvmFailed})!Result {
    const llvm_ir = @import("../jit/llvm_ir.zig");
    const verify = @import("../jit/verify.zig");
    const elf = std.elf;
    const region = try aotregion.find(bin);
    const l = layout.decode(record) orelse return error.BadLayout;
    var it: Interp = undefined;
    try it.init(gpa);
    defer it.deinit();
    it.disableJit();
    it.setTclVersion(tcl) catch {};

    const Item = struct { hash: u64, code: *vm.Code, entries: []u32 = &.{} };
    var items: std.ArrayList(Item) = .empty;
    var procs: usize = 0;
    for (scripts) |s| {
        const parsed = it.compile(try it.alloc().dupe(u8, s.text)) catch continue;
        for (parsed.cmds) |*cmd| {
            const code = procCode(&it, cmd) orelse continue;
            procs += 1;
            const h = aot.codeHash(code);
            for (items.items) |x| {
                if (x.hash == h) break;
            } else try items.append(a, .{ .hash = h, .code = code });
        }
    }
    std.mem.sortUnstable(Item, items.items, {}, struct {
        fn less(_: void, x: Item, y: Item) bool {
            return x.hash < y.hash;
        }
    }.less);

    var ir: std.Io.Writer.Allocating = .init(a);
    llvm_ir.header(&ir.writer) catch return error.OutOfMemory;
    var names: std.ArrayList(?[]const u8) = .empty;
    for (items.items) |*x| {
        var info = (try verify.verify(a, x.code)) orelse {
            try names.append(a, null);
            continue;
        };
        defer info.deinit(a);
        const name = try std.fmt.allocPrint(a, "ztcl_aot_{x:0>16}", .{x.hash});
        const mark = ir.writer.end;
        llvm_ir.function(a, &ir.writer, name, x.code, &info, l, tbaa) catch |e| switch (e) {
            error.OutOfMemory, error.WriteFailed => return error.OutOfMemory,
            error.Layout => {
                ir.writer.end = mark;
                try names.append(a, null);
                continue;
            },
        };
        x.entries = try a.alloc(u32, x.code.ins.len);
        for (x.entries, info.reachable) |*en, r| en.* = if (r) 0 else std.math.maxInt(u32);
        try names.append(a, name);
    }
    const dir = ".ztcl-llvm-aot";
    const cwd = std.Io.Dir.cwd();
    cwd.createDirPath(io, dir) catch return error.LlvmFailed;
    cwd.writeFile(io, .{ .sub_path = dir ++ "/aot.ll", .data = ir.written() }) catch return error.LlvmFailed;
    const r = std.process.run(a, io, .{
        .argv = &.{ "zig", "cc", "-target", "x86_64-linux", "-mcpu=baseline", "-O2", "-fno-asynchronous-unwind-tables", "-fno-unwind-tables", "-Wno-override-module", "-c", dir ++ "/aot.ll", "-o", dir ++ "/aot.o" },
        .stderr_limit = .limited(16 << 20),
        .stdout_limit = .limited(16 << 20),
    }) catch return error.LlvmFailed;
    if (r.term != .exited or r.term.exited != 0) {
        std.debug.print("{s}", .{r.stderr});
        return error.LlvmFailed;
    }
    const obj = cwd.readFileAlloc(io, dir ++ "/aot.o", a, .limited(64 << 20)) catch return error.LlvmFailed;

    // The ELF object: the section `.text`, no relocation of it, and the
    // symbol of each function.
    if (obj.len < @sizeOf(elf.Elf64_Ehdr)) return error.LlvmFailed;
    const eh = std.mem.bytesToValue(elf.Elf64_Ehdr, obj[0..@sizeOf(elf.Elf64_Ehdr)]);
    const shdrs = try a.alloc(elf.Elf64_Shdr, eh.e_shnum);
    for (shdrs, 0..) |*sh, k| {
        const at = eh.e_shoff + k * eh.e_shentsize;
        sh.* = std.mem.bytesToValue(elf.Elf64_Shdr, obj[at..][0..@sizeOf(elf.Elf64_Shdr)]);
    }
    const strtab = obj[shdrs[eh.e_shstrndx].sh_offset..];
    var text_ix: ?usize = null;
    for (shdrs, 0..) |sh, k| {
        if (std.mem.eql(u8, std.mem.sliceTo(strtab[sh.sh_name..], 0), ".text")) text_ix = k;
    }
    const ti = text_ix orelse return error.LlvmFailed;
    for (shdrs) |sh| {
        if ((sh.sh_type == elf.SHT_RELA or sh.sh_type == elf.SHT_REL) and sh.sh_info == ti) {
            std.debug.print("llvm aot: the object has relocations of .text\n", .{});
            return error.LlvmFailed;
        }
    }
    const text = obj[shdrs[ti].sh_offset..][0..shdrs[ti].sh_size];
    if (text.len > region.len) return .{ .table = null, .funcs = 0, .procs = procs, .code_len = text.len, .region_len = region.len };
    var funcs: std.ArrayList(aot.Func) = .empty;
    for (shdrs) |sh| {
        if (sh.sh_type != elf.SHT_SYMTAB) continue;
        const names_of = obj[shdrs[sh.sh_link].sh_offset..];
        const syms = sh.sh_size / @sizeOf(elf.Elf64_Sym);
        for (items.items, names.items) |x, nm| {
            const want = nm orelse continue;
            for (0..syms) |k| {
                const at = sh.sh_offset + k * @sizeOf(elf.Elf64_Sym);
                const sym = std.mem.bytesToValue(elf.Elf64_Sym, obj[at..][0..@sizeOf(elf.Elf64_Sym)]);
                if (sym.st_shndx != ti) continue;
                if (!std.mem.eql(u8, std.mem.sliceTo(names_of[sym.st_name..], 0), want)) continue;
                try funcs.append(a, .{ .hash = x.hash, .off = @intCast(sym.st_value), .len = @intCast(sym.st_size), .entries = x.entries });
                break;
            }
        }
    }
    const buf = try a.dupe(u8, bin[region.off..][0..region.len]);
    @memcpy(buf[0..text.len], text);
    @memcpy(bin[region.off..][0..region.len], buf);
    const sum = std.hash.Wyhash.hash(0, buf[0..text.len]);
    const table = try aot.writeTable(a, record, @intCast(text.len), sum, funcs.items);
    return .{ .table = table, .funcs = funcs.items.len, .procs = procs, .code_len = text.len, .region_len = buf.len };
}

/// The bytecode of the proc of `cmd` when it is a `proc` command with
/// four literal words that runs with no error, or null.
fn procCode(it: *Interp, cmd: *const interp.Cmd) ?*vm.Code {
    if (cmd.words.len != 4 or cmd.has_expand) return null;
    var words: [4]value.Value = undefined;
    for (cmd.words, &words) |w, *v| {
        if (w.kind != .lit) return null;
        v.* = w.kind.lit;
    }
    const head = it.str(words[0]) catch return null;
    if (!std.mem.eql(u8, head, "proc")) return null;
    const text = it.str(value.newList(it.alloc(), &words) catch return null) catch return null;
    _ = it.eval(text) catch return null;
    const name = it.str(words[1]) catch return null;
    const c = it.findCommand(name) orelse return null;
    const p = switch (c.impl) {
        .proc => |p| p,
        else => return null,
    };
    if (p.code) |code| return code;
    if (p.script == null) p.script = it.compile(it.str(p.body) catch return null) catch return null;
    p.code = vm.compileProc(it, p, p.script.?) catch return null;
    return p.code;
}

test "buildaot: the procs of a script go into the region" {
    const jit = @import("../jit.zig");
    if (!jit.built) return error.SkipZigTest;
    const l = layout.probe() orelse return error.SkipZigTest;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const size = 4096;
    const bin = try a.alloc(u8, size + 64);
    @memset(bin, 0xee);
    const m = aotregion.marker();
    @memcpy(bin[32..48], &m);
    std.mem.writeInt(u32, bin[48..52], size, .little);
    const rec = layout.encode(l);
    const scripts = [_]Script{.{ .name = "main.tcl", .text =
        \\proc add {a b} { return [expr {$a + $b}] }
        \\proc add2 {a b} { return [expr {$a + $b}] }
        \\set x [list proc dyn {} {}]
        \\proc {*}$x
        \\if 1 { proc inner {} {} }
        \\add 1 2
    }};
    const r = try compile(a, std.testing.allocator, bin, &rec, interp.TclVersion.host_default, &scripts);
    // add and add2 have the same bytecode, so one function.
    try std.testing.expectEqual(@as(usize, 2), r.procs);
    try std.testing.expectEqual(@as(usize, 1), r.funcs);
    const t = (try aot.readTable(a, r.table.?)).?;
    try std.testing.expectEqual(@as(usize, 1), t.funcs.len);
    try std.testing.expectEqual(@as(u32, 0), t.funcs[0].off);
    // The bytes after the code keep the fill of the region.
    try std.testing.expectEqual(@as(u8, 0xee), bin[96 + t.code_len]);
    // A region with too little room gives no table.
    const small = try a.alloc(u8, 64 + 64);
    @memcpy(small[0..16], &m);
    std.mem.writeInt(u32, small[16..20], 128, .little);
    const r2 = try compile(a, std.testing.allocator, small, &rec, interp.TclVersion.host_default, &scripts);
    try std.testing.expect(r2.table == null);
    try std.testing.expect(r2.code_len > r2.region_len);
}
