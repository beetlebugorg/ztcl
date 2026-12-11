# The ztcl program

This page has each form of the command line of `ztcl`: the subcommands, and each flag of the runner. It comes from the help texts of the program (`ztcl --help` and `ztcl SUBCOMMAND --help`), through `tools/docs/cli-doc.tcl`.

A script gets no host access by default. `--allow` turns on capabilities, and [Limits](limits.md) and [Quick start](quickstart.md) tell how. A program with the name `tclsh`, `tclsh9.1`, or `tclsh8.6` acts as tclsh: see [Run as tclsh](install.md#run-as-tclsh).

## The runner and its flags

```text
usage: ztcl ?flags? script.tcl ?arg ...?             the words after the script are its argv
       ztcl ?flags? a.tcl ?flags? b.tcl ...          more scripts in one interpreter
       ztcl --tclsh [flags] script.tcl [arguments]   the words after the script are its arguments
       ztcl version                                  the version (also --version)
       ztcl init [--library] NAME|PATH               write a new project
       ztcl run [options] [ARG...]                   run the project of this folder
       ztcl test [FILE...]                           run the tests of the project of this folder
       ztcl env [-json | NAME ...]                   the settings of the host and of the build
       ztcl code [SCRIPT | COMMAND ARG ...]          the tools of ztcl::code with short output
       ztcl debug [options] script.tcl               run with probes and write a report
       ztcl lsp                                      a language server on stdin and stdout
       ztcl build [options] -o OUT script.tcl ...    make one program file from scripts
       ztcl runtime list|install|path ...            the runtimes of ztcl build --target
       ztcl sdk install|path|env                     the SDK of ztcl for C, Go, and Rust
       ztcl compile [options] -o OUT ...             compile to WebAssembly
       ztcl bench [options] [FILE ...]               run benchmarks
       ztcl top [--json] PID|ADDRESS                 the threads of a program with --observe
       ztcl doc NAME | -all                          the synopsis and the options of a command
       ztcl bug [--print]                            start a bug report
A subcommand prints its own usage: ztcl SUBCOMMAND --help

Capabilities and limits:
  --allow LIST          turn on capabilities, such as file,channels,clock (default: none)
  --root DIR            keep file and channels inside DIR (default: the paths of the host)
  --root-paths RULES    the path rules of the root on Windows: windows or posix (default: windows)
  --read-only A,B       give file and channels the host folders A,B for reading only
  --write A,B           give file and channels the host folders A,B for reading and writing, beside --read-only
  --net POLICY          the network policy of socket (default: loopback)
  --compute N           the compute limit, in compute units
  --mem BYTES           the memory limit
  --tensor-threads N    the most threads of one ztcl::tensor kernel (default: 1)
  --gpu-memory BYTES    the GPU memory of ztcl::tensor with --allow gpu (default: 2 GiB)
  --exec-allow A,B      the programs that exec can run
  --exec-allow-root A,B the files below the root folder that exec can run
  --exec-env NAME=VALUE one variable of the environment of each program, in place of yours (give it again for more)
  --exec-timeout MS     the longest run time of a pipeline (0: no limit)
  --threads N           the most threads at one time at the level interp (default: 256)
  --threads-process N   the most threads at the level process (default: 32)
  --threads-vm N        the most threads at the level vm (default: 4)
  --thread-compute N    the compute limit of one thread
  --thread-mem BYTES    the memory limit of one thread
  --threads-compute N   the compute limit of all threads
  --threads-mem BYTES   the memory limit of all threads
  --registry-allow K,K  the registry keys of ztcl::win::registry (Windows)
  --credential-allow S,S the services of ztcl::win::credential (Windows)
  --dde-allow S,S       the services of the dde client, or * (Windows)
  --dde-strict          dde servername needs -handler (Windows)
  --keychain-allow S,S  the services of ztcl::mac::keychain (macOS)
  --defaults-allow D,D  the domains of ztcl::mac::defaults (macOS)
  --services-allow T,T  the DNS-SD types of ztcl::device services, such as _http._tcp

The run:
  --tcl 8.6|9.0|9.1     the Tcl release that the script follows (default 9.1, or ZTCL_TCL)
  --tclsh               the next word is the script, and the words after it are its arguments
  --cwd DIR             with --tclsh and --root: the current folder, a folder below the root
  --library DIR         the value of tcl_library
  --tclsh-mode          follow the rules of tclsh that --tclsh gives, with the scripts of ztcl
  --keep-going          run each command of the file: an error does not stop the file
  --verbose             with --keep-going, print each error
  --time                print the run time of each script: the best run of --repeat
  --repeat N            run each script N times
  --report              print the compute units and the memory at the end
  --fake-device         fixed answers for ztcl::device, location, motion, and audio
  --observe[=ADDRESS]   serve the observe panel (ztcl top) on a local socket

The collector and the JIT:
  --gc on|off           turn the collector on or off
  --gc-stress N         start a collection at each Nth allocation
  --no-jit              turn the JIT off
  --no-inline           run each command in its plain form, with no inline form
  --jit-threshold N     the calls of a proc before it compiles
  --no-jit-tier2        turn tier 2 off
  --jit-tier2-count N   the passes of a loop before tier 2 compiles it
  --jit-stats           print what compiled
  --jit-dump DIR        write the code of each compiled function to DIR
  --jit-aot-check       compare the code of tier 1 with the code of the AOT target
  --jit-stress N        the stress modes of the JIT, for its tests
  --jit-stress-alloc N  the number of the allocation of the compiler that fails first, for its tests

A script can request capabilities and a root folder in lines "#: allow NAME ..." and
"#: root DIR" before its first command: `ztcl` then reads the answer of the user.

  --help, -h            print this text
  --version             print the version

Docs: https://beetlebug.org/ztcl/
```

## ztcl debug

Run a script with probes, a debugger, or the MCP tools of an agent. See [Debugging](debugging.md).

```text
Use: ztcl debug [options] [ztcl options] script.tcl
     ztcl debug --mcp [ztcl options]
     ztcl debug --dap [ztcl options] [script.tcl]

Runs the script with probes and writes a report: the status, the
error with the stack and the locals, the probes, and the records.

  --probe SPEC, -p SPEC  adds a probe: the words of ztcl::probe add,
                         such as "-proc parse -line 4 -capture i"
  --explain              after an error, runs the script again with a
                         probe on each line of the proc of the error,
                         and gives the last changes of its variables
  --json                 writes the report as one JSON object
  --budget N             the most bytes of the report (default 4000)
  --detail PART          summary, stack, changes, records, or all
  --last N               the count of records (default 10)
  --record FILE          writes the inputs of the run to FILE: the
                         clock, the event loop, and each read of a
                         channel
  --replay FILE          runs again with the inputs of FILE, also
                         with new probes
  --who-set VAR          gives the last write of a global variable,
                         with its value, its time, and the stack
  --when VAR VALUE       gives the first write of VALUE to VAR
  --mcp                  serves the tools on stdin and stdout (MCP)
  --dap                  serves a debugger on stdin and stdout (DAP),
                         with breakpoints, steps, and the stack
```

## ztcl build

Make one program file from scripts. See [Build a program](build.md).

```text
usage: ztcl build ?--target T? ?--runtime FILE? ?--allow LIST? ?--root PATH? ?--read-only A,B? ?--no-jit? ?--aot? ?--threads N ...?
                  [--tcl 8.6] [--compress] [--yes] [--embed PATH]... -o OUT script.tcl...
       ztcl build [--target T] [--aot]         in the folder of a project: build/NAME from ztcl.project
       ztcl build --strip [--keep LIST] [--drop-module LIST] [--trust-scan] [--check] [--profile]
                  [--test FILE]... [--strip-manifest FILE] [--src DIR] [other options] -o OUT script.tcl...
       ztcl build --wasm [--base ztcl.wasm] [--tcl 8.6] [--embed PATH]... -o OUT.wasm script.tcl...
       ztcl build --component [--base ztcl.component.wasm] [--allow LIST] [--root PATH]
                  [--compress] [--embed PATH]... -o OUT.wasm script.tcl...
```

## ztcl compile

Compile the procs of a script to WebAssembly. See [WebAssembly](webassembly.md).

```text
usage: ztcl compile --wasm ?--no-inline? ?--runtime FILE? ?--record FILE ...? -o OUT ?SCRIPT ...?
usage: ztcl compile FILE -proc NAME -o OUT.wasm ?-simd on|off? ?-max-mem BYTES? ?-features a,b,...? ?-manifest FILE?
```

## ztcl code

The tools of `ztcl::code` for a coding agent. See [`ztcl::code`](modules/code.md).

```text
usage: ztcl code 'SCRIPT'         run the script and print each result
       ztcl code COMMAND ARG ...  run one command with the words as they are
       ztcl code                  run the script of stdin
       ztcl code claude ?OPT ...? ?-- ARG ...?
                                  run Claude Code in a harness, with each ARG for it
The commands:
grep PAT ?PATH..? ?-re -w -i -glob G -c N -n MAX -files?  search; literal unless -re
def NAME ?PATH..?  ?-show?    definitions of NAME (a.b = b inside a)
outline FILE ..   ?-full?     definitions with line ranges
show FILE ?A-B|A+N|A|-N|NAME ..?   lines with numbers
files ?PATH..? ?-glob G?      the files of the tree (git ls-files)
tree ?PATH? ?-depth N?        folders with counts of files
replace FILE OLD NEW ?-all?   change one exact text
edit FILE {OLD NEW ..}        several changes, all or none
lines FILE A B TEXT ?-expect T?   replace lines A-B (TEXT "" deletes)
insert FILE LINE|end TEXT     insert before LINE
write FILE TEXT               make or replace a file
sub OLD NEW ?PATH..? ?-re -w -i -glob G -dry?   change in many files
run ?-keep RE -c N -tail N -all -ask Q -cd DIR? CMD ..  run; short output, log
digest ?-q QUESTION? ?-words N? TEXT   ask a cheap model about TEXT
A change prints FILE:A-B +ADDED -REMOVED. A command error stops the script.
```

## ztcl bench

Run the bench procs of `*_bench.tcl` files.

```text
usage: ztcl bench ?ztcl flags? ?-run PATTERN? ?-count N? ?-time DURATION? ?-json? ?-compare OLD.json? ?FILE ...?
```

## ztcl top

Show the interpreters and the threads of a program that runs with `--observe`. See [Observe a running program](observe.md).

```text
usage: ztcl top ?--once | --json? ?--ascii? PID|ADDRESS
The threads of a program that runs with --observe: their state, compute
units, memory, procs, and WebAssembly instances. On a terminal, a panel
with keys (? lists them); else one table. PID is the process of the
program; ADDRESS is the address that --observe=ADDRESS named.
  --once    print one table and end
  --json    print the snapshot of the service as JSON
  --ascii   draw the panel with ASCII characters only
```

## ztcl doc

Print the synopsis, the subcommands, and the options of a command.

```text
usage: ztcl doc NAME | -all
```

## ztcl env

Print the settings of the host and of the build.

```text
usage: ztcl env ?-json | NAME ...?
```

## ztcl bug

Start a bug report with the output of `ztcl env`.

```text
usage: ztcl bug ?--print?
```

## ztcl version

Print the version, the Tcl release, the target, and the build mode.

```text
usage: ztcl version
```
