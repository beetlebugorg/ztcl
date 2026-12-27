# Writes docs/cli.md, the page of the ztcl program, from the help texts
# that the program prints. The page and the program then give the same
# flags.
#
#   zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/docs/cli-doc.tcl zig-out/bin/ztcl > docs/cli.md
#
# The docs site of GitHub uses the program of the last release. With
# `-release` before RUNNER, a subcommand that this program does not have
# gets no section. Without it, a missing help text is an error.
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

set release [expr {[lindex $argv 0] eq "-release"}]
set runner [lindex $argv $release]
if {$runner eq ""} { puts stderr "usage: cli-doc.tcl ?-release? RUNNER"; exit 2 }
# exec takes a full path or a bare name.
set runner [file normalize $runner]

# The text that `RUNNER WORD... --help` prints. A subcommand that gives
# its usage with an error code is fine too.
proc help {args} {
    catch {exec {*}$args --help 2>@1} text
    regsub {\nchild process exited abnormally$} $text {} text
    if {![string match -nocase "us*" $text]} { puts stderr "cli-doc: no usage text from $args: [string range $text 0 80]"; exit 1 }
    return [string trimright $text]
}

puts "# The ztcl program"
puts ""
puts "This page has each form of the command line of `ztcl`: the subcommands, and each flag of the runner. It comes from the help texts of the program (`ztcl --help` and `ztcl SUBCOMMAND --help`), through `tools/docs/cli-doc.tcl`."
puts ""
puts "A script gets no host access by default. `--allow` turns on capabilities, and \[Limits\](limits.md) and \[Quick start\](quickstart.md) tell how. A program with the name `tclsh`, `tclsh9.1`, or `tclsh8.6` acts as tclsh: see \[Run as tclsh\](install.md#run-as-tclsh)."
puts ""
puts "## The runner and its flags"
puts ""
puts "```text"
puts [help $runner]
puts "```"

set subs {
    debug   {Run a script with probes, a debugger, or the MCP tools of an agent. See [Debugging](debugging.md).}
    build   {Make one program file from scripts. See [Build a program](build.md).}
    compile {Compile the procs of a script to WebAssembly. See [WebAssembly](webassembly.md).}
    code    {The tools of `ztcl::code` for a coding agent. See [`ztcl::code`](modules/code.md).}
    bench   {Run the bench procs of `*_bench.tcl` files.}
    top     {Show the interpreters and the threads of a program that runs with `--observe`. See [Observe a running program](observe.md).}
    doc     {Print the page of a command, a subcommand, or a module.}
    env     {Print the settings of the host and of the build.}
    serve   {Answer HTTP requests with the proc `handle` of a script. See [Serve HTTP](serve.md).}
    bug     {Start a bug report with the output of `ztcl env`.}
    version {Print the version, the Tcl release, the target, and the build mode.}
}

# True when RUNNER has no subcommand NAME: it takes the word as a script.
proc absent {runner name} {
    catch {exec $runner $name --help 2>@1} text
    return [string match "ztcl: couldn't read file \"$name\"*" $text]
}

foreach {name what} $subs {
    if {$release && [absent $runner $name]} {
        puts stderr "cli-doc: $runner has no subcommand $name yet"
        continue
    }
    puts ""
    puts "## ztcl $name"
    puts ""
    puts $what
    puts ""
    puts "```text"
    puts [help $runner $name]
    puts "```"
}
