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
