//! The model of the C API of ztcl (`include/ztcl.h`, `src/capi.zig`):
//! one entry for each function, with its parameters, its result, its
//! errors, and its doc text. The model knows no language. bindgen
//! (`tools/bindgen/`) writes it as JSON and renders the templates of
//! each language with it: the C header, the Go package, and the Rust
//! crate. `src/capi.zig` checks at compile time that each function of
//! the model is an export with the C types of the model, so the model
//! and the library cannot drift apart.
//!
//! The kinds of a function:
//!
//! - `new` makes a handle; null is "out of memory".
//! - `delete` frees a handle.
//! - `method` takes the handle first. A result of type `status` is 0, or
//!   the code of an entry of `fails`.
//! - `eval` is a method that gives 0 or 1 and leaves its text in the
//!   function of kind `result`.
//! - `result` gives the text of the last `eval`, valid until the next
//!   call with the handle. Only C sees it: the other languages get the
//!   text from their `eval`.
//! - `static` takes no handle.
//!
//! A type `text` is one string: a pointer and a length in C. A type
//! `output` is a callback and its context in C, and a writer in the
//! other languages. In a doc text, `{name}` names another function; each
//! language writes it with its own name.
//!
//! SPDX-License-Identifier: BSD-2-Clause

pub const Type = enum { void, handle, text, u64, usize, output, status, bool, cstr };

pub const Param = struct { name: []const u8, type: Type };

/// An error code of a function: its text, and the parameter whose value
/// ends the text, if any.
pub const Fail = struct { code: u8, text: []const u8, arg: []const u8 = "" };

pub const Kind = enum { new, delete, method, eval, result, static };

pub const Fn = struct {
    name: []const u8,
    kind: Kind,
    doc: []const u8,
    params: []const Param = &.{},
    ret: Type = .void,
    fails: []const Fail = &.{},
};

pub const oom: Fail = .{ .code = 2, .text = "out of memory" };

pub const name = "ztcl";

pub const doc =
    \\An interpreter of Tcl with no capability: no command reaches the
    \\files, the network, the processes, the clock, or the environment of
    \\the host, and puts goes to the writer of {set_output}. {set_root}
    \\turns on the files of one folder, and {allow} turns on other
    \\capabilities. A handle is for one thread at a time.
;

pub const fns = [_]Fn{
    .{ .name = "new", .kind = .new, .ret = .handle, .doc = "Makes an interpreter of Tcl 9.1, with no capability, no compute limit, and a memory limit of 2 GiB." },
    .{ .name = "delete", .kind = .delete, .doc = "Frees the interpreter." },
    .{ .name = "set_output", .kind = .method, .params = &.{.{ .name = "w", .type = .output }}, .doc = "Sends the text of puts to w. With none, the text is lost." },
    .{ .name = "set_error_output", .kind = .method, .params = &.{.{ .name = "w", .type = .output }}, .doc = "Sends the text of puts stderr to w. With none, it goes to the writer of {set_output}." },
    .{
        .name = "set_tcl_version",
        .kind = .method,
        .params = &.{.{ .name = "v", .type = .text }},
        .ret = .status,
        .fails = &.{ .{ .code = 1, .text = "no Tcl level", .arg = "v" }, oom },
        .doc = "Sets the Tcl level: \"8.6\", \"9.0\", or \"9.1\".",
    },
    .{ .name = "set_compute_limit", .kind = .method, .params = &.{.{ .name = "units", .type = .u64 }}, .doc = "Sets the compute units that the scripts can use." },
    .{ .name = "compute_left", .kind = .method, .ret = .u64, .doc = "Gives the compute units that the scripts can still use." },
    .{ .name = "set_mem_limit", .kind = .method, .params = &.{.{ .name = "bytes", .type = .usize }}, .doc = "Sets the memory limit in bytes." },
    .{
        .name = "set_root",
        .kind = .method,
        .params = &.{.{ .name = "dir", .type = .text }},
        .ret = .status,
        .fails = &.{ .{ .code = 1, .text = "cannot open the folder", .arg = "dir" }, oom },
        .doc = "Turns on the file commands and the file channels in the folder dir, the root folder of the scripts. A build with no file layer cannot open it.",
    },
    .{
        .name = "allow",
        .kind = .method,
        .params = &.{.{ .name = "names", .type = .text }},
        .ret = .status,
        .fails = &.{ .{ .code = 1, .text = "unknown capability in", .arg = "names" }, oom },
        .doc =
        \\Turns on the capabilities of a list of names with commas, such as
        \\"event,package", as the flag --allow of the ztcl program does. clock
        \\and event get the clock of the host, in UTC, and channels makes
        \\stdin, stdout, and stderr channels on the descriptors 0, 1, and 2 of
        \\the process. file and channels give the files of the host when there
        \\is no root of {set_root}. exec and env get a copy of the environment
        \\of the process. A capability gives a script that power of the host:
        \\exec gives it the power of the user. A build with no file layer
        \\knows no name of the host.
        ,
    },
    .{
        .name = "eval",
        .kind = .eval,
        .params = &.{.{ .name = "script", .type = .text }},
        .ret = .status,
        .fails = &.{.{ .code = 1, .text = "a Tcl error, with its message in {result}" }},
        .doc = "Runs script and gives its result, or the message of its error.",
    },
    .{ .name = "result", .kind = .result, .ret = .cstr, .doc = "Gives the text of the last {eval}, valid until the next call with the handle. len gets its length when it is not null." },
    .{ .name = "has_jit", .kind = .static, .ret = .bool, .doc = "Tells whether the build has the JIT. An iOS build has none." },
    .{ .name = "version", .kind = .static, .ret = .cstr, .doc = "Gives the version of ztcl." },
};
