# Observe a running program

`ztcl top` shows the interpreters and the threads of a program while it runs: the state of each one, its compute units each second and their trend, its memory against its limit, the proc that it runs, and its WebAssembly instances. The program serves the numbers when it runs with `--observe`. The service is off by default, it listens only on the local machine, and no script can reach it.

```sh
ztcl --allow thread,event --observe app.tcl &
ztcl top PID
```

![The panel of ztcl top: four interpreters with their state, compute units each second, trend, memory, and proc](images/observe/overview-light.svg)

On a terminal, `ztcl top` opens a panel that updates 10 times a second. Each picture on this page comes from the panel itself: `ztcl top --shots DIR` draws each screen of a fixed program, and a check of the CI compares them with the pictures here.

## Start the service

Each of these turns the service on for a run of the `ztcl` program:

- The flag `--observe`, or `--observe=ADDRESS` for an address of your choice.
- The environment variable `ZTCL_OBSERVE=1`, or `ZTCL_OBSERVE=ADDRESS`.

The program prints the address on stderr before the first script runs, and removes the socket and the token file when it ends. The default address depends on the system:

| System | Default address | Description |
|---|---|---|
| Linux | `$XDG_RUNTIME_DIR/ztcl/observe-PID.sock` | A Unix socket of mode 0600. With no `XDG_RUNTIME_DIR`, the folder is `ztcl-UID` in `TMPDIR` or `/tmp`. |
| macOS | `$TMPDIR/ztcl-UID/observe-PID.sock` | A Unix socket of mode 0600. |
| Windows | `\\.\pipe\ztcl-observe-PID` | A named pipe that only the user can open, and no remote client. |

A build with `-Dobserve=false` has no service: `--observe` then gives the error `--observe is not in this build`.

## The panel

```sh
ztcl top PID
ztcl top ADDRESS
```

PID is the process of the program, which finds the default address. ADDRESS is the address that `--observe=ADDRESS` named. With no service at the address, `ztcl top` prints `no observe service: start the program with --observe` and exits with 1.

The panel fills the terminal, and it is made for 80 columns and 24 rows or more. Only the cells that change go to the terminal, so it does not flicker. It uses the colors that the terminal has: 24-bit color, 256 colors, 16 colors, or none with `NO_COLOR`. Each state has a mark besides its color, such as `●` for busy and `○` for idle. `--ascii` draws the panel with ASCII characters only.

### The threads

The first screen has one row for each interpreter, and a line for each WebAssembly instance under the row of its interpreter. The cursor row is in reverse.

| Column | Description |
|---|---|
| `ID` | The number of the interpreter in the service. It stays the same while the interpreter lives. |
| `NAME` | `main` for the interpreter of the program, the id of a thread such as `tid0x2`, or `interpN` for a child interpreter. |
| `KIND` | At 100 columns and more: `interp` for the main interpreter, `thread` for the interpreter of a thread, and `child` for an interpreter of `interp create`. |
| `STATE` | `● busy` when the interpreter used compute units since the last sample, and `○ idle` otherwise. |
| `CU/S` | The compute units each second over the last sample. |
| `TREND` | The compute units each second of the last samples, the newest at the right, scaled to the largest one that it shows. |
| `MEM / LIMIT MiB` | A meter of the memory against the limit (green, yellow above 50 %, red above 80 %), the memory, and the limit, or `none`. |
| `PROC` | The innermost proc at the last sample. |

At 120 columns, the panel has the kind and a longer trend:

![The threads at 120 columns, with the column KIND](images/observe/overview-wide-light.svg)

`--ascii` draws the same screen with ASCII characters, for a terminal or a font with no box and block characters:

![The threads in ASCII](images/observe/overview-ascii-light.svg)

### A thread

Enter, or the right arrow, opens the detail of the thread at the cursor: its state and capabilities, a trend of its compute units over the last 60 samples, its memory against its limit with its peak, and its stack of procs, innermost first, with the line of the innermost proc when the line is known. Code of the JIT has no line. The up and down arrows go to the next thread, and esc goes back.

![The detail of a thread: its compute trend, memory, and stack of procs](images/observe/detail-light.svg)

An interpreter with WebAssembly instances has a table of them: the handle, the module, the pages of its memory, the calls of `ztcl::wasm call`, the calls of the module to Tcl commands (its imports of `-imports`), the traps, and the engine, `jit` or `interp`.

![The detail of the main interpreter, with its WebAssembly instance](images/observe/detail-wasm-light.svg)

### Memory

`m` shows the memory of each interpreter: what it uses, its peak, its limit, and a meter of the use.

![The memory of each interpreter](images/observe/memory-light.svg)

### WebAssembly

`w` lists the WebAssembly instances of all the interpreters. A count of traps above 0 is red.

![The WebAssembly instances](images/observe/wasm-light.svg)

### Pause, filter, and help

`p` or space pauses the view: the numbers stop, and the service still sends them, so the top line has the time of the view and the time of the newest data. `p` again shows the newest data.

![The panel paused](images/observe/paused-light.svg)

`/` starts a filter: the threads whose name, kind, or proc has the text, with no case. Enter keeps the filter, and esc clears it.

![A filter on the text net](images/observe/filter-light.svg)

![A filter with no match](images/observe/no-match-light.svg)

`?` shows each key, and each other key closes the help.

![The keys](images/observe/help-light.svg)

| Key | Description |
|---|---|
| `↑` `↓` `j` `k` | Move the cursor. |
| `PgUp` `PgDn` | Move the cursor 10 rows. |
| `enter` `→` | Open the detail of the thread at the cursor. |
| `esc` `←` | Go back to the threads. |
| `m` | Show the memory of each interpreter, or go back. |
| `w` | Show the WebAssembly instances, or go back. |
| `/` | Start a filter. |
| `p` `space` | Pause the view, or show the newest data. |
| `?` | Show the keys. |
| `q` `ctrl-c` | Quit. |

### The states of the connection

Before the first data, the panel says where it connects. When the program ends, the top line says so and the panel keeps the last data until `q`.

![The panel while it connects](images/observe/connecting-light.svg)

![The panel after the end of the program](images/observe/ended-light.svg)

## One table or JSON

```sh
ztcl top --once PID
ztcl top --json PID
```

`--once` prints one table and ends, as `ztcl top` does when its output is no terminal, such as in a pipe. `--json` prints the snapshot as the service sends it.

```console
$ ztcl --allow thread,event --observe app.tcl &
ztcl: observe at \\.\pipe\ztcl-observe-7976
$ ztcl top --once 7976
app.tcl  pid 7976  protocol 1
 ID  NAME            KIND    STATE  CU/S      UNITS     MEM/LIMIT MiB  PROC
  1  main            interp  busy   81        156       0.7/2048.0
     wasm0 wasmmod0  pages 1  calls 16  to Tcl 16  traps 0  jit
  2  tid0x2          thread  busy   1.2G      2.4G      0.6/256.0      poll
```

This is a run on Windows of a program with two parts. The main interpreter calls a WebAssembly instance from a timer, and the instance calls a Tcl command at each call. A thread runs `poll`, a loop, from `fetchAll`. The table has the columns of the panel, with `UNITS`, the compute units since the service saw the interpreter start, in place of the trend.

## Privacy and safety

- The service is off unless the person who starts the program turns it on. No script command turns it on or reads it, and a script sees nothing new.
- It listens on a Unix socket of mode 0600 or a named pipe with an access list of the user. It never listens on a network.
- A client first sends a token. The program writes the token to a file of mode 0600 next to the socket (on Windows, in `%LOCALAPPDATA%\ztcl`, with the access list of the user). A wrong token closes the connection with no answer.
- The service only reads. It cannot change the program, run a script, or pause a thread.

## Cost

With the service off, a run does the same work as before: the interpreter has no hook on the path of a command. The hooks run when an interpreter starts or ends.

The service asks each interpreter for its stack at each sample. The interpreter writes it at its next check of the memory limit, a check that it makes anyway, so a busy interpreter answers within one sample and an idle one keeps its last stack. The counts of the WebAssembly instances are additions at each call of `ztcl::wasm call` and of an import, and they are there with the service off too.

With the service on, a thread of the service samples the counters 10 times a second. It reads the compute units and the memory of each interpreter, and the interpreters do not wait for it. Each client has a thread of its own, so a slow client gets fewer updates and the program never waits for it.

## The protocol

A client can be any program that opens the socket or the pipe. Each message is one JSON object on one line.

1. The client sends the token: `{"token":"HEX"}`, with the text of the token file.
2. The service answers `{"hello":1,"level":"read","pid":PID,"program":"NAME"}`. The number of `hello` is the version of the protocol.
3. The client sends requests with an `id`, and each answer has the same `id`.

| Request | Description |
|---|---|
| `{"id":1,"op":"snapshot"}` | One answer `{"id":1,"snapshot":{...}}` with `protocol`, `program`, `pid`, `t` (ms since the start of the service), `hz`, and `nodes`, one object for each interpreter. |
| `{"id":2,"op":"subscribe","topic":"threads","hz":10}` | The answer `{"id":2,"ok":true,"hz":10}`, then at that rate (1 to 60) a message `{"topic":"threads","t":MS,"nodes":[...],"gone":[...]}` with the nodes that changed and the ids of the interpreters that ended. A message with no change is not sent. |
| `{"id":3,"op":"unsubscribe","topic":"threads"}` | Ends the messages of the topic. |

A node has the fields `id`, `kind`, `name`, `parent` (the id of the parent interpreter of a child, or 0), `state`, `units`, `units_s`, `mem`, `mem_peak`, `mem_limit` (`null` with no limit), `caps`, the capabilities that are on, `proc` and `line` (the innermost proc and its line, or `""` and 0), `depth` (the count of proc frames), `stack` (the names of the procs, innermost first), and `wasm`, one object for each WebAssembly instance with `name`, `module`, `pages`, `max_pages`, `calls`, `host_calls`, `traps`, and `engine`. A request that is no JSON object gets `{"error":"bad request"}`, and an unknown request or topic gets an error with its `id`. New fields can come with no change of the version; a removed or changed field gives a new version.

## See also

- [Debugging](debugging.md): probes, `ztcl debug`, record and replay, and a debugger for an editor.
- [The `ztcl` program](cli.md): each flag of the runner.
