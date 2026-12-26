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
//!   the code of an entry of `fails`. A fail with `result` has its
//!   message in the text of `result`.
//! - `eval` is a method that gives 0 or 1 and leaves its text, the value
//!   or the message of the error, in the text of `result`.
//! - `text` is a method that gives a text, valid until the next call with
//!   the handle. In C it also gives the length.
//! - `static` takes no handle.
//!
//! A function with `c_only` is in the C header only: the other languages
//! do its work in their own code, as Go and Rust read the text of `eval`.
//!
//! A type `text` is one string: a pointer and a length in C. A type
//! `output` is a callback and its context in C, and a writer in the
//! other languages. A type `command` is a callback and its context in C,
//! and a function in the other languages: it gets the words of the
//! command and gives a text or an error. In a doc text, `{name}` names
//! another function; each language writes it with its own name.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

pub const Type = enum { void, handle, text, u64, usize, output, command, status, bool, cstr };

pub const Param = struct { name: []const u8, type: Type };

/// An error code of a function: its text, and the parameter whose value
/// ends the text, if any.
pub const Fail = struct { code: u8, text: []const u8, arg: []const u8 = "", result: bool = false };

pub const Kind = enum { new, delete, method, eval, text, static };

pub const Fn = struct {
    name: []const u8,
    kind: Kind,
    doc: []const u8,
    params: []const Param = &.{},
    ret: Type = .void,
    fails: []const Fail = &.{},
    c_only: bool = false,
};

pub const oom: Fail = .{ .code = 2, .text = "out of memory" };

pub const name = "ztcl";

pub const doc =
    \\An interpreter of Tcl with one capability, clock: no command reaches
    \\the files, the network, the processes, or the environment of the
    \\host, and puts goes to the writer of {set_output}. {deny} turns clock
    \\off, {set_root} turns on the files of one folder, and {allow} turns
    \\on other capabilities. A handle is for one thread at a time.
;

pub const fns = [_]Fn{
    .{ .name = "new", .kind = .new, .ret = .handle, .doc = "Makes an interpreter of Tcl 9.1, with the capability clock, no compute limit, and a memory limit of 2 GiB." },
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
    .{ .name = "set_clock_precision", .kind = .method, .params = &.{.{ .name = "microseconds", .type = .u64 }}, .doc = "Sets the step of the times of clock and time in microseconds: 1, the default, is the full precision of the host, and 1000 makes clock clicks and time give multiples of 1 ms, for scripts that are not trusted." },
    .{ .name = "set_wait_limit", .kind = .method, .params = &.{.{ .name = "microseconds", .type = .u64 }}, .doc = "Sets the most wall time that one vwait, update, or after, one read or write of a pipe or a socket, one lookup of a name, one connect, or one TLS handshake can wait, or 0 for no limit, the default. It holds for each child interpreter too. A wait past it ends with a Tcl error, with the error code TCL LIMIT WAIT, so the host gets its thread back." },
    .{ .name = "set_child_heap", .kind = .method, .params = &.{.{ .name = "own", .type = .bool }}, .doc = "Gives each child that interp create makes after the call a heap of its own when own is true, and its children get the flag too. The memory count of such a child, and its limit of interp limit memory, then depend only on its own scripts: the garbage of the parent does not move them. Values pass between the heaps as copies. interp share and interp transfer pass a channel between two heaps. The default, false, puts each child on the heap of its parent, where interp limit memory counts pages that the collector of the parent keeps, and the step at which a child stops can change with the garbage of the parent." },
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
        \\is on by default, with the clock and the zones of the system ({deny}
        \\turns it off). event gets the clock of the host, and channels makes
        \\stdin, stdout, and stderr channels on the descriptors 0, 1, and 2 of
        \\the process. file and channels give the files of the host when there
        \\is no root of {set_root}. exec and env get a copy of the environment
        \\of the process. A capability gives a script that power of the host:
        \\exec gives it the power of the user. A build with no file layer
        \\knows no name of the host.
        ,
    },
    .{
        .name = "deny",
        .kind = .method,
        .params = &.{.{ .name = "names", .type = .text }},
        .ret = .status,
        .fails = &.{ .{ .code = 1, .text = "unknown capability in", .arg = "names" }, oom },
        .doc =
        \\Turns off the capabilities of a list of names with commas, as the
        \\flag --deny of the ztcl program does. clock is on in a new
        \\interpreter: deny "clock" before the first script makes the output
        \\of a script depend only on the script and its inputs.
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
    .{ .name = "result", .kind = .text, .ret = .cstr, .c_only = true, .doc = "Gives the text of the last {eval}, {get_var}, or {set_var}: a value or the message of an error." },
    .{ .name = "error_info", .kind = .text, .ret = .cstr, .doc = "Gives the trace of the last error, the value of errorInfo." },
    .{
        .name = "set_var",
        .kind = .method,
        .params = &.{ .{ .name = "name", .type = .text }, .{ .name = "value", .type = .text } },
        .ret = .status,
        .fails = &.{ .{ .code = 1, .text = "a Tcl error", .result = true }, oom },
        .doc = "Sets the variable name to value. A name can have a namespace, or an element of an array, as a(k).",
    },
    .{
        .name = "get_var",
        .kind = .eval,
        .params = &.{.{ .name = "name", .type = .text }},
        .ret = .status,
        .fails = &.{.{ .code = 1, .text = "a Tcl error, with its message in {result}" }},
        .doc = "Gives the value of the variable name, or an error when it does not exist.",
    },
    .{
        .name = "register",
        .kind = .method,
        .params = &.{ .{ .name = "name", .type = .text }, .{ .name = "f", .type = .command } },
        .ret = .status,
        .fails = &.{oom},
        .doc = "Makes the command name, which calls f with the words of each call, the name of the command first. f gives the result of the command, or an error with its message. f can call {eval}. A command of the same name goes.",
    },
    .{
        .name = "set_result",
        .kind = .method,
        .params = &.{.{ .name = "text", .type = .text }},
        .c_only = true,
        .doc = "Sets the result of a command of {register}, in its function. The function then gives 0 for a result, or 1 for an error with this text as its message.",
    },
    .{ .name = "has_jit", .kind = .static, .ret = .bool, .doc = "Tells whether the build has the JIT. An iOS build has none." },
    .{ .name = "wasm_guard_pages", .kind = .static, .ret = .bool, .doc = "Turns on guard pages for the memories of WebAssembly in the process, and gives whether the system has them (Linux on x86-64 and arm64, and arm64 macOS). The JIT code then has no bounds checks, and a handler of SIGSEGV and SIGBUS makes an access past the end of a memory a trap. It sends each other fault to the handler that was there before. They are off by default, so the library installs no signal handler unless the embedder calls this. Call it before the first module. A signal handler that the embedder installs after this call must send the faults that it does not handle to the handler before it." },
    .{ .name = "version", .kind = .static, .ret = .cstr, .doc = "Gives the version of ztcl." },
};
