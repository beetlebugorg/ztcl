//! The usage text of the `ztcl` program, for `--help`, `-h`, and an
//! unknown flag.
//!
//! `main` holds the forms of the command line and one line for each
//! flag of the `ztcl` program loop of `main.zig`. `value_flags` are the flags
//! that read the next word, so the `ztcl` program can say that a value is
//! missing. `isHelp` is the test of a help word. A subcommand prints
//! its own text for `ztcl SUBCOMMAND --help`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const limitflags = @import("../limitflags.zig");

pub const main =
    \\usage: ztcl ?flags? script.tcl ?arg ...?             the words after the script are its argv
    \\       ztcl ?flags? --scripts a.tcl ?flags? b.tcl ... more scripts in one interpreter, with an empty argv
    \\       ztcl --tclsh [flags] script.tcl [arguments]   the words after the script are its arguments
    \\       ztcl version                                  the version (also --version)
    \\       ztcl help [COMMAND]                           the usage, or the usage of a command
    \\       ztcl init [--library] NAME|PATH               write a new project
    \\       ztcl run [options] [--] [ARG...]              run the project of this folder
    \\       ztcl test [--allow LIST] [FILE...]            run the tests of the project of this folder
    \\       ztcl serve [options] handler.tcl              an HTTP server that calls the proc handle of a script
    \\       ztcl env [-json | NAME ...]                   the settings of the host and of the build
    \\       ztcl code [SCRIPT | COMMAND ARG ...]          the tools of ztcl::code with short output
    \\       ztcl debug [options] script.tcl               run with probes and write a report
    \\       ztcl fmt [-l] [-d] FILE|FOLDER ...           write Tcl source in one format
    \\       ztcl vet [options] [FILE|FOLDER ...]          find mistakes in Tcl code, and run none of it
    \\       ztcl lsp                                      a language server on stdin and stdout
    \\       ztcl build [options] -o OUT script.tcl ...    make one program file from scripts
    \\       ztcl runtime list|install|path ...            the runtimes of ztcl build --target
    \\       ztcl sdk install|path|env                     the SDK of ztcl for C, Go, and Rust
    \\       ztcl compile [options] -o OUT ...             compile to WebAssembly
    \\       ztcl avr check|build|run FILE [options]       compile to an AVR board
    \\       ztcl c64 check|build|run FILE [options]       compile to a C64 or a C128
    \\       ztcl firmware [FILE.hex] [-port DEVICE]       upload to a board, or save its flash with -read
    \\       ztcl bench [options] [FILE ...]               run benchmarks
    \\       ztcl top [--json] PID|ADDRESS                 the threads of a program with --observe
    \\       ztcl doc NAME | -all                          the page of a command or of a module
    \\       ztcl bug [--print]                            start a bug report
    \\A subcommand prints its own usage: ztcl SUBCOMMAND --help
    \\
    \\Capabilities and limits:
    \\  --allow LIST          turn on capabilities, such as file,channels,event (default: clock)
    \\  --deny LIST           turn off capabilities, such as clock; it wins over --allow
    \\  --root DIR            keep file and channels inside DIR (default: the paths of the host)
    \\  --root-paths RULES    the path rules of the root on Windows: windows or posix (default: windows)
    \\  --read-only A,B       give file and channels the host folders A,B for reading only
    \\  --write A,B           give file and channels the host folders A,B for reading and writing, beside --read-only
    \\  --net POLICY          the network policy of socket: loopback (default), any, or allow=RULE,RULE
    \\                        a RULE: HOST, *.SUFFIX, ADDRESS, or ADDRESS/BITS, each with :PORT or not;
    \\                        in:ADDRESS (only peers of a server); dns:NAME (only a lookup of ztcl::dns)
    \\  --compute N           the compute limit, in compute units
    \\  --mem BYTES           the memory limit, such as 64M (K, M, G: units of 1,024)
    \\  --seed N              start rand() from the integer N, for the same numbers in each run
    \\  --tensor-threads N    the most threads of one ztcl::tensor kernel (default: the CPUs, at most 8)
    \\  --gpu-memory BYTES    the GPU memory of ztcl::tensor with --allow gpu (default: 2 GiB)
    \\  --exec-allow A,B      the programs that exec can run
    \\  --exec-allow-root A,B the files below the root folder that exec can run
    \\  --exec-env NAME=VALUE one variable of the environment of each program, in place of yours (give it again for more)
    \\  --exec-timeout MS     the longest run time of a pipeline (0: no limit)
++ "\n" ++ limitflags.usage ++
    \\  --registry-allow K,K  the registry keys of ztcl::win::registry (Windows)
    \\  --credential-allow S,S the services of ztcl::win::credential (Windows)
    \\  --dde-allow S,S       the services of the dde client, or * (Windows)
    \\  --dde-strict          dde servername needs -handler (Windows)
    \\  --keychain-allow S,S  the services of ztcl::mac::keychain (macOS)
    \\  --defaults-allow D,D  the domains of ztcl::mac::defaults (macOS)
    \\  --services-allow T,T  the DNS-SD types of ztcl::device services, such as _http._tcp
    \\
    \\The run:
    \\  --tcl 8.6|9.0|9.1     the Tcl release that the script follows (default 9.1, or ZTCL_TCL)
    \\  --tclsh               the next word is the script, and the words after it are its arguments
    \\  --cwd DIR             with --tclsh and --root: the current folder, a folder below the root
    \\  --library DIR         the value of tcl_library
    \\  --tclsh-mode          follow the rules of tclsh that --tclsh gives, with the scripts of ztcl
    \\  --scripts             each word after it is a script or a flag: run more scripts in one interpreter
    \\  --keep-going          run each command of the file: an error does not stop the file
    \\  --verbose             with --keep-going, print each error
    \\  --test-commands       add the test commands of the Tcl test suite (./dev suite run)
    \\  --time                print the run time of each script: the best run of --repeat
    \\  --repeat N            run each script N times
    \\  --report              print the compute units and the memory at the end
    \\  --fake-device         fixed answers for ztcl::device, location, motion, and audio
    \\  --observe[=ADDRESS]   serve the observe panel (ztcl top) on a local socket
    \\
    \\The collector and the JIT:
    \\  --gc on|off           turn the collector on or off
    \\  --gc-stress N         start a collection at each Nth allocation
    \\  --no-jit              turn the JIT off
    \\  --no-inline           run each command in its plain form, with no inline form
    \\  --jit-threshold N     the calls of a proc before it compiles
    \\  --no-jit-tier2        turn tier 2 off
    \\  --jit-tier2-count N   the passes of a loop before tier 2 compiles it
    \\  --jit-stats           print what compiled
    \\  --jit-dump DIR        write the code of each compiled function to DIR
    \\  --spec-dump DIR       write the bytecode of each compiled body to DIR, for tools/spec
    \\  --jit-aot-check       compare the code of tier 1 with the code of the AOT target
    \\  --jit-stress N        the stress modes of the JIT, for its tests
    \\  --jit-stress-alloc N  the number of the allocation of the compiler that fails first, for its tests
    \\
    \\A script can request capabilities and a root folder in lines "#: allow NAME ..." and
    \\"#: root DIR" before its first command: `ztcl` then reads the answer of the user.
    \\
    \\  --help, -h            print this text
    \\  --version             print the version
    \\
    \\Docs: https://beetlebug.org/ztcl/
    \\
;

pub const code =
    \\usage: ztcl code 'SCRIPT'         run the script and print each result
    \\       ztcl code COMMAND ARG ...  run one command with the words as they are
    \\       ztcl code                  run the script of stdin
    \\       ztcl code claude ?OPT ...? ?-- ARG ...?
    \\                                  run Claude Code in a harness, with each ARG for it
    \\The commands:
    \\
;

/// The flags of the `ztcl` program that read the next word.
pub const value_flags = [_][]const u8{
    "--allow",          "--deny",             "--root",           "--net",             "--compute",        "--mem",
    "--exec-allow",     "--exec-allow-root",  "--exec-env",       "--exec-timeout",    "--registry-allow", "--credential-allow",
    "--keychain-allow", "--defaults-allow",   "--tcl",            "--cwd",             "--library",        "--repeat",
    "--gc",             "--gc-stress",        "--jit-threshold",  "--jit-tier2-count", "--jit-dump",       "--jit-stress",
    "--spec-dump",      "--jit-stress-alloc", "--iso-handle",     "--exe-name",        "--tensor-threads", "--read-only",
    "--gpu-memory",     "--root-paths",       "--services-allow", "--dde-allow",       "--write",          "--seed",
} ++ limitflags.flags;

/// True for `--help` and `-h`.
pub fn isHelp(word: []const u8) bool {
    return std.mem.eql(u8, word, "--help") or std.mem.eql(u8, word, "-h");
}

/// True for a flag of `value_flags`.
pub fn takesValue(word: []const u8) bool {
    for (value_flags) |f| if (std.mem.eql(u8, f, word)) return true;
    return false;
}

test "each flag with a value has a line in the usage, and the help words" {
    for (value_flags) |f| {
        // Two flags are for the tests of the `ztcl` program and have no line.
        if (std.mem.eql(u8, f, "--iso-handle") or std.mem.eql(u8, f, "--exe-name")) continue;
        errdefer std.debug.print("flag: {s}\n", .{f});
        const needle = try std.fmt.allocPrint(std.testing.allocator, "\n  {s} ", .{f});
        defer std.testing.allocator.free(needle);
        try std.testing.expect(std.mem.indexOf(u8, main, needle) != null);
    }
    try std.testing.expect(isHelp("--help") and isHelp("-h") and !isHelp("--helpx") and !isHelp("help"));
    try std.testing.expect(takesValue("--mem") and !takesValue("--no-jit") and !takesValue("--nosuch"));
}

/// The ::argv of the first script, from the words after it: each word,
/// as in tclsh, a -- too (ztcl#1862, ztcl#2385). With --scripts before
/// the scripts, the words are more scripts and ::argv is empty.
pub fn scriptArgv(after: []const []const u8, many: bool) []const []const u8 {
    return if (many) after[0..0] else after;
}

test "scriptArgv gives each word after the script, as tclsh" {
    const w = [_][]const u8{ "x", "--out", "y", "--", "b.tcl", "--allow", "clock" };
    try std.testing.expectEqual(@as(usize, 7), scriptArgv(&w, false).len);
    try std.testing.expectEqualStrings("--", scriptArgv(&w, false)[3]);
    try std.testing.expectEqual(@as(usize, 0), scriptArgv(&w, true).len);
}
