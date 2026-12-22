# Debugging

ztcl has tools that find a bug with no `puts` in the code. Each tool gives a short answer as text or as JSON, so a person, a test, or an agent can read it.

| Problem | Tool | Page |
|---|---|---|
| A script fails, and you want the values that led to the error. | `ztcl debug --explain` | [Probes and ztcl debug](debug/probes.md#ztcl-debug) |
| A proc gives a wrong result. | A probe: `ztcl::probe add`, or `ztcl debug -p` | [Probes and ztcl debug](debug/probes.md) |
| You want to know which command set a variable. | `ztcl debug --who-set VAR` and `--when VAR VALUE` | [Probes and ztcl debug](debug/probes.md#questions-over-a-run) |
| A bug happens only with the clock, files, or sockets of one run. | `ztcl debug --record` and `--replay` | [Record and replay](debug/replay.md) |
| A script stops at its compute limit or its memory limit. | `--report` and a probe | [Over a limit](debug/limits.md) |
| A proc is slow. | `--time`, `--report`, and `ztcl::disasm` | [A slow proc](debug/slow.md) |
| An agent must run and debug a script. | `ztcl debug --mcp` | [MCP tools](debug/mcp.md) |
| You want breakpoints and steps in an editor. | `ztcl debug --dap` | [A debugger in the editor](debug/editor.md) |

The lesson [Debug a script](learn/91-debug-a-script.md) finds two bugs with a probe and with `ztcl debug`, in the shell of the page.

## The tools

- `ztcl::probe` records values at a proc, a line, a command, a variable, or an error, with no change to the script ([module page](modules/probe.md)).
- `ztcl debug` runs a script with probes and writes a short report: the error, the stack with the locals of each frame, the probes, and the last records.
- `ztcl debug --mcp` gives the same tools to an agent over the Model Context Protocol.
- `ztcl debug --dap` is a debugger for an editor: breakpoints, steps, the stack, the locals, watches, and hot reload.
- `ztcl::disasm` shows the bytecode of a proc or a script under the source line of each command ([module page](modules/disasm.md)).
- `--report` and `--time` of the `ztcl` program give the compute units, the memory, and the run time of a script.
- `ztcl top` shows the interpreters and the threads of a program that runs with `--observe`: their state, compute units, and memory ([Observe a running program](observe.md)).
- `ztcl code` has tools with short output for an agent that works on a source tree: search, read, edit, and run ([module page](modules/code.md)).

The examples of these pages are in `examples/debug/` of the repository. `tests/debug-examples.tcl` runs each one and checks the lines that the pages show.

## A crash of ztcl

A script must not crash the `ztcl` program. When the program finds a fault of its own, it prints `panic:`, a reason, and one line for each frame of its stack. The Linux programs of a release have no debug data, so each line has an address and no name:

```text
thread 4711 panic: reached unreachable code
???:?:?: 0x158e62d in ??? (/usr/local/bin/ztcl)
???:?:?: 0x158e19c in ??? (/usr/local/bin/ztcl)
```

Put these lines, as they are, and the line of `ztcl version` in the issue. The addresses are enough to find the lines of the source.

To read them yourself, get the archive `ztcl-VERSION-TARGET.symbols.tar.gz` of the same release and the same target. It has the file `ztcl.debug`. Then do one of these:

- Decode the lines of a report: `llvm-symbolizer --obj=ztcl.debug 0x158e62d 0x158e19c`, or `addr2line -fpe ztcl.debug 0x158e62d 0x158e19c`. Each address gives a function, a file, and a line.
- Put `ztcl.debug` in the folder of the `ztcl` program and run the script again. The report then has the functions, the files, and the lines. `gdb` finds the file there too, also for a core dump of a segmentation fault, which prints no report.

A program of `ztcl build` from a release runtime has the same addresses, so the same file decodes its report. The [files of a release](sdks.md#the-ztcl-program) lists the archives.
