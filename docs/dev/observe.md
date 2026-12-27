# The observe panel

This is the design of a panel that shows the inside of a running ztcl or ztk program: the threads, the scripts, the event loop, the channels, the network, the memory, and the frames of ztk. A terminal front end is `ztcl top`. A window front end is `ztk observe`. Both read one service in the observed program. The code comes in the stages of section 14.

## 1. Goal and non-goals

The goal is one tool that answers "what does this program do now, and what did it do a minute ago", with each number linked to the script, the proc, and the line behind it. The data exists in parts today: `--report`, `ztcl::meter`, probes, the tape, the MCP tools of `ztcl debug`, and the inspector of ztk. The panel joins them.

Non-goals: a profiler UI for programs in other languages, remote monitoring of a fleet of production programs, and a replacement of `ztcl debug --dap` for breakpoints in an editor. The service listens on a local socket only.

## 2. User view

The service is off by default. Three ways turn it on, for the `ztcl` program only:

- The flag `ztcl --observe[=SOCKET] app.tcl` or `ztk --observe app.tcl`.
- The environment variable `ZTCL_OBSERVE=1` or `ZTCL_OBSERVE=SOCKET`.
- The key `observe = on` in `ztcl.project` (`src/cli/project.zig`), for a debug build only.

`ztcl top [TARGET]` opens the terminal panel. The terminal panel is interactive and graphical: keys, the mouse, charts, and images where the terminal supports them. `ztk observe [TARGET]` opens the window panel. TARGET is a pid, a socket path, or a recording (section 11). With no TARGET, the panel lists the programs of the user that have a service, and a person picks one.

```text
$ ztk --observe app.tcl &      # pid 48211
$ ztcl top 48211
attached to app.tcl (pid 48211), protocol 1, level read
> thread 2                          # palette: Ctrl-K, then fuzzy text
thread 2 "fetch"   busy  1.2M cu/s  CPU 31%  mem 18/64 MiB
  proc ::net::poll  line 14  [socket sock5 readable]
> enter                             # drill down into sock5
sock5  10.0.0.4:443  rule allow=10.0.0.0/8:443  TLS 1.3  in 2.1 MiB
> p                                 # pause the view; collection goes on
paused at 12:04:31.200   [ and ] scrub   p resumes
```

The screens, in the TUI. The ztk panel has the same content:

```text
-- overview: one row for each interpreter, thread, isolate, and guest --
app.tcl  pid 48211  up 00:12:40  level read           [/] filter  ^K palette
 NAME            STATE  CU/S   CPU   MEM/LIMIT     EVENTS  NET IN/OUT   TREND
 main            idle   12K    2%    40/256 MiB    3       0/0          ▁▁▂▁▁▁▂▁
 thread2 fetch   busy   1.2M   31%   18/64 MiB     1       2.1M/40K     ▂▄▆█▆▄▅▆
 thread3 iso     wait   0      0%    9/32 MiB      0       0/0          ▁▁▁▁▁▁▁▁
 vm1 guest       run    300K   12%   120/512 MiB   -       60K/12K      ▃▃▄▃▃▄▃▃

-- a thread --
thread2 "fetch"  busy  isolation none  caps channels,socket,event
 STACK                              LINE  CU     TIER
 ::net::poll                        14    880K   jit tier 2
 ::app::fetchAll                    31    1.1M   jit tier 1
 heap 18 MiB  peak 22 MiB  gc 41 runs  pause p50 0.2 ms p99 1.1 ms   [s] source [d] bytecode

-- the event loop --
event loop of main           due now 1  idle 0  watches 2
 KIND    ID         DUE      LAST RUN   SCRIPT
 after   after#14   +120 ms  0.4 ms     ::ui::tick
 file    sock5 r    ready    2.1 ms     ::net::onRead sock5
 slowest callbacks (60 s): ::net::onRead 9.8 ms, ::ui::tick 1.3 ms

-- the network --
 CHAN   LOCAL           PEER           RULE                 TLS   IN      OUT
 sock5  10.0.0.2:51544  10.0.0.4:443   allow 10.0.0.0/8:443 1.3   2.1M    40K
 sock7  127.0.0.1:8080  127.0.0.1:5521 loopback             -     12K     380K
 DNS  api.example.test -> 10.0.0.4 (2 ms)   denied 1: 8.8.8.8:53 (no rule)
 exec  pid 48302 "git status"  exit 0  0.03 s   traffic [t] (off: --observe-traffic)

-- memory --
 INTERP     USED     PEAK     LIMIT    JIT CODE  GC RUNS  FREED/S
 main       40 MiB   44 MiB   256 MiB  1.2 MiB   120      3.1 MiB
 thread2    18 MiB   22 MiB   64 MiB   0.4 MiB   41       0.9 MiB

-- a ztk frame --
 frame 18211  16.6 ms budget   renderer vulkan  GPU 34 MiB
 events 0.3  style 0.8  layout 4.9  paint 2.1  render 3.0 ms   p99 14.2 ms
 dirty .main.list (layout: 2,400 rows)  draws 312  glyph runs 88
 [w] widget tree   [x] X-ray   [m] mark   [f] diff to mark
```

Three states of the interaction:

```text
-- the palette, open --
 ┌ ^K  net po_                                      ┐
 │ proc   ::net::poll         thread2  line 14      │
 │ proc   ::net::policyCheck  main     line 3       │
 │ socket sock5  10.0.0.4:443 (peer)                │
 └ enter open   tab detail pane   esc close         ┘

-- a drill-down, with the breadcrumb and the history --
 app.tcl › thread2 › ::net::poll › line 14 › sock5         alt-← back  alt-→ fwd
 14  set n [chan read $s 65536]     CU 880K  calls 9,120  last 0.1 ms
 sock5  10.0.0.4:443  in 2.1 MiB  blocked no  eof no   [c] copy as JSON

-- the timeline, paused --
 PAUSED at 12:04:31.200 (live is 12:04:39.950)     p resume  [ ] step 100 ms
 cu/s  ▂▂▃▃▄█████▆▃▂▂▁▁▁▁▂▂  thread2
 mem   ▃▃▃▃▄▅▆▇▇▇▆▅▄▃▃▃▃▃▃▃  main
```

## 3. The observe service

- The service runs in the observed process, on a thread of its own. It has one listener on a local socket: a Unix socket at `$XDG_RUNTIME_DIR/ztcl/observe-PID.sock` (mode 0600), or a named pipe `\\.\pipe\ztcl-observe-PID` with an ACL of the user on Windows. It never listens on TCP.
- A client sends a token first. The token is in a file of mode 0600 next to the socket. A wrong token closes the connection.
- The level is `read` by default. `--observe-control` sets the level `control`: pause, step, eval, set and clear probes, and a forced collection. Each control action shows in the log of the program with its client.
- The service is a feature of the embedder (`src/cli/main.zig` and `ztk/src/main.zig`), outside the interpreter. No script command turns it on, and a script cannot see it (rule 3). The library and the wasm library of ztcl have no service. An embedder of libztcl calls `observe.start(&opts)`. The browser build of ztk has the service with a transport of its own (section 8, "The browser build").
- A child interpreter or thread never observes its parent. The service sees the whole tree. A script in the tree sees only what it sees today.
- Off: the build option `-Dobserve=false` removes the code. With the code in and the service off, each hook is one load of a global pointer and one branch.
- On: the service samples the counters at 10 Hz by default (1 to 60 Hz). An interpreter publishes its stack at the check of the compute limit, which it does now. Each stream has a ring with a cap (4 MiB in total by default). A full ring drops the oldest entry and counts the drop.
- Budget: with the service on and one client at 10 Hz, `zig build bench` and `tools/bench/jit-perf.tcl --check off` slow by 2% or less. With the service off, the two show no change. Section 13 has the tests.

## 4. Data model (version 1)

The tree is program → interpreters → threads, isolates, guests, and WebAssembly instances → procs. The table gives the source of each field. "New" marks a counter to add.

| Field | Source today |
|---|---|
| Thread state, name; command, proc stack | `thread.zig` `Worker` (`name`, `hasFlag`); the frames of `Interp.frame`. Done in stage 1: `observehook.zig` `Slot`, which the interpreter writes in `memPoint` when the service asks |
| Compute units, CPU and wall time | `Interp.compute_limit` (`interp.zig`), `meter.zig` `Counts.units`, `cpu_ns`, `wall_ns`, `meter.cpuNs` |
| Memory, peak, limit; capabilities | `Interp.counter.used`, `counter.mem_peak`, `Interp.mem_limit` (as `--report`, `src/cli/main.zig` `report`); `caps.zig` `Capability` |
| JIT totals | `jit.zig` `Stats` (`compiled`, `tier2`, `exits`, `code_bytes`). New: the tier and the exits of each proc |
| Collector | `heap.zig` `Heap.Stats` (`gc_ns`, pauses ring, `freed`, `peak_bytes`) |
| Timers, idles, watches; callback times | `event.zig` `State` (`timers`, `idles`, `watches`), `nextDue`. New: a time around `runHandler` and `runEvent` |
| Channels: kind, name, blocked, eof | `chan.zig` `Channel` (`kind`, `name`, `blocked`, `at_eof`) |
| Bytes of each channel | `meter.zig` `Counts.io` has totals by kind. New: counts on each `Channel` |
| Sockets: local, peer, rule | `sys.zig` addresses of the descriptor. `sock.zig` `permits` returns a bool. New: return the index of the rule |
| TLS state, connection times | New: the version and cipher from `src/tls/client.zig` and `server.zig`; times of resolve, connect, handshake, first byte |
| DNS lookups | `sys.zig` `resolve`. New: a log of each lookup and its result |
| Processes of `exec` | `proc.zig` pid and words. New: CPU and memory of each child |
| Files open below the root | `chan.zig` channels of kind `file` |
| Isolates, guests, meter records | `meter.zig` `Counts` (`threads_process`, `vm_guests`, `vm_run_ns`), `Meter.snapshot` |
| Probes, traces | `probe.zig` records, `trace.zig` traces of variables |
| ztk frame stages | `ztk/src/stats.zig` `Stage` ring (events, style, layout, paint, render) |
| ztk tree, input, dirty widgets, renderer | `ztk/src/snapshot.zig` (`ztk::tree`), `debugtrace.zig` records, `render/renderer.zig` |
| ztk draw counts, GPU memory | New, in each renderer |
| WebAssembly instances: handle, module, memory pages and their most, engine (JIT or interpreter) | `wasmrt/cmd.zig` `State.insts` and `exec.Instance.memory`, written into the slot of the interpreter (stage 1) |
| WebAssembly work: calls of `ztcl::wasm call`, calls of the module to Tcl (imports), traps | Done in stage 1: `calls`, `host_calls`, and `traps` of `wasmrt/cmd.zig` `Rec`. New: the count and the time of each export by name, and of each import by `family.fn` |
| WebAssembly boundary: each import call with its args as text and its error, the grant of `ztcl::wasm::host` (tk, native, device, vm) | New: a stream of the `log` topic from `hostRun`, and the families of the grant |
| WebAssembly faults: the function index or name and the offset of a trap, a hit of `-limit` | New: `engineError` keeps the function and the offset |
| WebAssembly audio: the time of a DSP callback against its budget | New, with the audio engine |

Logs, probe records, and trace records are one stream of events with a time and the id of a node.

A WebAssembly instance is a node under its interpreter. The service has no node inside a WebAssembly build of ztcl itself: that build has no service (section 3). The screen "WebAssembly" of `ztcl top` and of the ztk panel lists the instances, and the detail of one has its exports and imports with their counts, and a chart of its call rate.

## 5. Protocol

The protocol is JSON, one message on each line. `debugmcp.zig` and `dap.zig` use JSON now, so the panel, the MCP tools, and a person with a socket tool read the same text. At 10 Hz the size is small. A binary form can come later under a new version if a test shows the need.

- Request and response: `{"id":1,"op":"snapshot"}` gives the full tree once. Each response has the `id` of its request. Subscriptions: `{"op":"subscribe","topic":"threads","hz":10}` gives deltas at that rate. Topics: `threads`, `events`, `channels`, `net`, `memory`, `frames`, `log`, `traffic`.
- Backpressure: the service writes into a ring for each client. A slow client gets a `gap` message with the count of lost messages, and then a fresh snapshot. The observed program never waits for a client.
- The section of an embedder: an embedder names a section in `Options.section` (1 to 16 of a-z, 0-9, and _), and its thread calls `Service.publish` with a JSON object of at most 16 KiB. The service checks that the text is one JSON object, copies it under a lock of its own, and writes it into each snapshot as the field of that name, such as `"ztk":{...}`. The service calls no code of the embedder, and no request of a client reaches it. ztk uses it for its frames and widgets. `observe.snapshotOf` is the client side of one snapshot, for `ztcl top` and the panel of ztk.
- Versioning: the first message is `{"hello":1,"level":"read",...}`. New fields go in with no version change. A removed or changed field gives version 2.
- MCP: the tools of `ztcl debug --mcp` get a mode that attaches to a running program. `ztcl_records` maps to the `log` topic. `ztcl_eval` maps to `eval` (control level). `ztcl_disasm` maps to `disasm`. `ztcl_run` and `ztcl_explain` start a new run and stay as they are. A new tool `ztcl_observe` gives a snapshot with a byte budget.

## 6. Traffic view

- Off unless `--observe-traffic` is given. The flag needs the service on.
- Capture is at the channel layer: before the TLS encryption and after the decryption. Each connection has a ring (64 KiB by default) and each message has a size cap.
- Redaction by default: the values of the headers `Authorization`, `Cookie`, `Set-Cookie`, and `Proxy-Authorization` are masked. `--observe-redact` adds header names and patterns of the body.
- Decode views: HTTP/1, HTTP/2 (frames of `src/h2/`), and WebSocket. Other bytes show as hex and text. Export gives a file in the HAR shape, with the redaction applied.
- The docs say: the traffic view shows plaintext. Turn it on only for your own program. A person with the token can read the traffic.

## 7. Script inspection

The read level shows the source of a running proc with the current line (`probe.zig` `scriptOf`), its bytecode and JIT state (`disasm.zig`, as `ztcl::disasm`), and `who-set VAR` over the records of the session (`debug.zig`, as `ztcl debug --who-set`). The control level adds the variables of a paused frame and a probe from the panel, with the words of `ztcl::probe add` (`probe.zig` `add`).

## 8. Front ends

- The TUI needs a small terminal kit. ztcl has the shell (`src/shell/`: raw mode, `render.zig` draws lines), its key decoder (`src/keys/decoder.zig`), and `ztcl::vt` (`vt.zig`), the state of a terminal on libghostty-vt. The kit adds a screen buffer with diff output, mouse decode, panes, a list with virtual rows, a table, a sparkline, and a palette. It goes in `src/tui/`. A general TUI framework is a separate planned item, and it can grow from this kit.
- The ztk panel is a normal ztk app, shipped as `ztk observe`. It uses flex (`ztk/src/flex.zig`) and a sparkline and chart widget. ztk has no chart widget today, so stage 3 adds one. In a debug build an app can dock the panel in a side pane.
- Layout: one focus on each screen. Each action has a key. The mouse and touch reach each action too.
- The TUI is interactive. Each view reacts to keys and to the mouse, as the ztk panel does.

### The browser build

The browser build of ztk (`ztk.wasm`, `docs/web.md` of ztk) gets the same panel as a native program, at the level of the mock-up (`ztk/examples/observe-mock/`): the same screens, the same data where the browser has it, and the same smoothness. The panel is the same ztk app, built for the browser.

- Turn on: the page calls `mount` or `start` with the option `observe: true`. The option is off by default, and a script cannot turn it on.
- Transport: a page has no Unix socket, so the service and the panel talk over a `MessageChannel` with the JSON lines of section 5. The page gives one port to the module and one to the panel. The port is the capability: only code with the port reaches the service, so the transport needs no token. The page never uses a `BroadcastChannel`, which each page of the origin can read.
- Threads: the module runs on the main thread of the page. The service reads its samples at the end of a frame and in a wait of JSPI, so it runs at the rate of the frames, with a cap of 60 Hz. The panel runs in a Worker with an `OffscreenCanvas`, so its frames never take the time of the frames of the app. With no `OffscreenCanvas` in the Worker, the panel runs on the main thread and says so in its status bar.
- Docking: the panel can be a pane of the same page, or a second window of the page (`window.open`, which gets its port with `postMessage`).

The browser cannot give some data. A field with no source in the browser shows the state "not in the browser", with the reason in its tooltip and a link to the docs. It never shows 0 or an empty value. A view with no data at all (processes, guests) is gone from the navigation, and the overview names it once. The `hello` message has `"platform":"web"` and the list `absent` of the missing fields, so the panel knows them before the first snapshot.

| Data | In the browser |
|---|---|
| CPU time of a thread | Absent. The panel shows the wall time of the frames and of the scripts from `performance.now()`, at the precision of the page: 5 µs with cross-origin isolation, 100 µs or more without it. |
| Memory of the process | The size of the linear memory of `ztk.wasm` and the count of ztcl (`Interp.counter.used`). The memory of JavaScript and of the page is absent. |
| GPU memory | The bytes of the buffers and the textures that the WebGPU or WebGL 2 renderer of ztk made. The memory of the browser for the canvas is absent. |
| Threads of ztcl | The build has no `thread` capability: one interpreter and its children. |
| Isolated threads, guests of `ztcl::vm`, processes of `exec` | Absent: the build has none. |
| Sockets, DNS, TLS | Absent: the build has no sockets. |
| Traffic | The requests of the `web::` commands, with their headers and bodies as the page sees them. The times come from the Resource Timing API, and a host with no `Timing-Allow-Origin` gives only the total time. The TLS version and the cipher are absent. |
| Files | The mounts of the page (`//zipfs:/`) and the dropped files. |
| JIT | The build has no native JIT. The panel shows the interpreter and the compiled point procs of the wasm library. |
| Frame stages of ztk | The same as native, and the time of the draw of the renderer of the page. |

Acceptance of the browser build, with tests in a headless Chromium (as `tools/docs/site-shell.tcl` of ztcl):

1. Each screen of the mock-up and each designed state of section 9 has a picture of the browser build in light and dark. A check compares each one with the native picture of the same state, with a tolerance for the text.
2. The flows F1 to F6 pass with the same `ztk::inject` scripts as native. F5 uses a request of `web::fetch`.
3. The frame of the panel: p99 at 16.7 ms or less, at 1100x700 and scale 2, with values at 5 samples a second, with WebGPU and with WebGL 2.
4. The cost in the app: with the panel attached at 10 Hz, the frame of the observed app grows by 1 ms or less at p50.
5. The first useful paint 200 ms or less after attach.
6. A field of the table above shows "not in the browser", and no test finds a 0 or an empty value in its place.
7. A page with no `observe: true` has no service, and a script cannot reach the port.

### Graphics in the terminal

- Character charts: sparklines with block elements (`▁` to `█`), bar meters, line and area charts with braille dots (2x4 dots in each cell), histograms, and a stacked bar of the time of each proc in the style of a flame graph.
- A map of threads and connections with box-drawing lines.
- Heat colors, each with a second cue: a glyph or a letter. Colors step down from true color to 256, 16, and mono, with the same data in each tier.
- Images: the kit asks the terminal for the kitty graphics protocol, the iTerm2 inline images, and sixel, with a timeout. It writes only the escapes of a protocol that the terminal confirms. With an image protocol, the TUI draws full charts and a live thumbnail of the frame of a ztk app.
- `--ascii` uses ASCII only: `#` and `.` for charts, and `+-|` for lines.
- A resize reflows each pane. The kit compares each frame with the last one and writes only the changed cells, so the screen does not flicker.
- Budget: a full redraw at 160x48 uses 4 ms of CPU or less. A test measures it.

Two screens with charts:

```text
-- overview, with sparklines and bar meters --
 NAME           CU/S (60 s)          CPU               MEM / LIMIT
 main     ▁▁▂▁▁▁▂▁▁▂▁▁▂▁▁ 12K   ▏          2%   ███▏       40/256 MiB
 thread2  ▂▄▆█▆▄▅▆▇█▆▅▆▇█ 1.2M  ███▏      31% ! █████▋     18/64 MiB
 vm1      ▃▃▄▃▃▄▃▃▃▄▃▃▃▄▃ 300K  █▎        12%   ███▊      120/512 MiB
 proc time  [::net::poll 62%     |::app::fetchAll 21%|gc 9%|other 8%]

-- the network, with a braille chart of the rate --
 sock5 10.0.0.4:443   in ⣀⣀⣠⣤⣴⣶⣾⣿⣿⣷⣶⣦⣤⣄⣀⣀⣠⣤⣴⣶  2.1 MiB/s peak 3.4
                      out ⣀⣀⣀⣀⣀⣀⣠⣀⣀⣀⣀⣀⣀⣀⣀⣀⣀⣀⣀⣀  40 KiB/s
 main ──┬── thread2 ── sock5 (10.0.0.4:443)
        └── vm1 ────── sock9 (10.0.0.7:80)
```

## 9. Interaction quality

Each item is a requirement with a test:

1. An input gives a visible response in the next frame. The first useful paint comes 200 ms or less after attach. The panel never blocks the observed program.
2. A list of 10,000 rows scrolls at the display rate, with virtual rows.
3. Each action has a key. The palette (Ctrl-K) has a fuzzy find over threads, procs, sockets, and commands. Focus is always visible. The TUI accepts the vim keys and the arrow keys. The mouse and touch reach each action.
4. Live values update in place with no shift of the layout. Each metric has a sparkline of its last 60 samples.
5. Pause freezes the view, and collection continues. A timeline scrubs back over the ring.
6. Drill-down goes program → thread → proc → line → connections, with a breadcrumb and back and forward history.
7. Each list has search and a filter. A filter stays across the views. Layouts save, with split panes and a detail side pane.
8. Copy as JSON, as a curl command for a request, and as Tcl for a value.
9. Each view has designed states: empty, loading, disconnected, error, and permission denied.
10. Reduced motion. Status colors safe for color blindness, each with a shape. HiDPI.
11. The ztk panel uses the type scale, spacing, and color tokens of the site, in light and dark, on flex layout.
12. The TUI steps down by terminal: true color, 256 colors, mono, and Unicode, ASCII. It works at 80x24.

Checks: frame-time tests of the panel, a test with `ztk::inject` for each flow, and recordings of six flows for the owner at each stage. The flows: (F1) attach and find the busiest thread, (F2) jump to a proc with the palette, (F3) drill from a thread to a socket, (F4) pause and scrub back to a spike, (F5) open a request and copy it as curl, (F6) find a slow ztk frame and its widget.

## 10. Isolated threads and guests

- An isolated thread reaches its parent over the frames of `isoproto.zig`. A guest of `ztcl::vm` reaches it over vsock (`isovm.zig`, `vmagent.zig`). A new frame kind sends the samples of the child to the proxy in the parent (`isothread.zig`), in the form of `meter.zig` `Counts.encode`. The child sends at the rate that the parent asks.
- A child never learns that the service exists, the address of the socket, the token, or any data of its parent or of another child. The frame flows from the child to the parent only. A control action on a child goes as the existing frames of eval and stop.

## 11. Recording

- `--observe-record FILE` or the key `R` saves the session: the snapshot, the deltas, and the log, with a cap of size (64 MiB by default). `ztcl top FILE` and `ztk observe FILE` open a recording with no program, with the timeline of a live session.
- A recording can hold the tape of the run (`tape.zig`). Then `ztcl debug --replay` runs the same inputs again, and the panel shows the replay next to the recording.

## 12. Documentation

- User pages: `docs/observe.md` in ztcl (`ztcl top`), `docs/observe.md` in ztk (`ztk observe`), and a page of the concepts in ztcl (the service, the levels, the data model, privacy). The Debugging hub and the debugging part of the home page of each site link to them.
- Each screen has a section: what it shows, how to reach it, its keys, and its fields with units. A keys sheet lists each key of both front ends.
- Each screen and each designed state has a real picture in light and dark, made by the test scripts:
  - The ztk panel: headless with the CPU renderer at scale 2, through `ztk/tools/shots.sh`, with the names `observe-SCREEN-STATE-SCHEME.png` in `docs/site/shots/`.
  - The TUI: rendered through `ztcl::vt` (or `ztk::terminal`) into PNG at 80x24 and 160x48, plus a text capture for copy. The graphical TUI has a picture in each tier: true color, 256, 16, mono, `--ascii`, and an image protocol.
- CI makes the pictures again. A check fails when a picture differs from the committed one past a tolerance. The flows F1 to F6 have short recordings (GIF or WebM, 1 MiB or less each).

## 13. Tests

- A fake program with known activity: 3 threads, 2 timers, a loopback socket with 1 MiB each way, and an isolate. Its snapshot matches a golden file after the removal of times.
- Cost: the bench and `tools/bench/jit-perf.tcl --check off`, with the service off and at 10 Hz with one client. Protocol golden files for each message and for the version rules.
- The TUI renders into `ztcl::vt`, and a test compares the screen text at 80x24 in mono and in ASCII. The ztk panel runs headless, and screenshot tests compare each designed state.
- Security: a wrong token, a second user, and a script in the program each fail to reach the service.

## 14. Stages

Each stage is done when its tests pass and its docs and pictures (section 12) are in.

| Stage | Content | Tests | Pictures |
|---|---|---|---|
| 1 | Service, token, `snapshot`, `ztcl top` with threads, compute units, memory | Fake program, cost when off, security | TUI: overview, thread, memory, 5 states; F1 |
| 2 | Event loop, channels, sockets, DNS, `exec`, their new counters | Golden snapshots | TUI: event loop, network |
| 3 | ztk panel, frames, chart widget, palette, drill-down, timeline; the browser build of the panel and its transport | `ztk::inject` flows, screenshots, the acceptance list of the browser build | GUI: all 6 screens, palette, drill-down, paused, 5 states; F2, F3, F4, F6 |
| 4 | Traffic view, redaction, export | Loopback HTTP/1, HTTP/2, WebSocket with a masked `Authorization` | Both: traffic, a request; F5 |
| 5 | Control level, recording, isolates and guests, MCP mapping | Pause and step, an offline recording, `ztcl_observe` | Both: control actions, a recording |

## 15. Open questions

1. Has a program of `ztcl build` the service? Recommended: no, unless the project file asks for a debug build.
2. Can `eval` at the control level run in a program with no capability? Recommended: yes, under the limits and capabilities of the target interpreter.
3. Does the wasm build get a service? Decided by the owner: yes for the browser build of ztk, with the same panel as native (section 8). The wasm library of ztcl has no service.
4. Can an app dock the panel in a release build? Recommended: no, debug builds only.
5. Is the default rate 10 Hz? Recommended: yes, with 1 Hz for the network and memory views on battery power.
6. Has the traffic view a body cap of 64 KiB per message? Recommended: yes, with a flag to raise it.
7. Is `ztcl top` the name of the terminal panel? Recommended: yes, with `ztcl observe` as a second name.
8. Does the TUI kit become the base of the general TUI framework? Recommended: yes, in `src/tui/` with a small API.
