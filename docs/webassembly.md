# WebAssembly

`zig build wasm` builds the interpreter for the browser and for Node.js. The module runs Tcl scripts with an exact compute limit and a memory limit, so a page can run scripts that its users write. [The playground](https://beetlebug.org/ztcl/playground/) uses this build.

The WebAssembly build has the interpreter only, with no JIT. It has no command that reaches the host, and it has no capability that an embedder can turn on: no files, sockets, `exec`, `clock`, `interp`, or event loop. `coroutine` is present and returns an error. The `point` command is not installed. The build `ztcl-host.wasm` has `clock` by default, with the time of the page (`deny: ["clock"]` turns it off), and adds the event loop and `dom` when the page allows them: [Tcl in a web page](dom.md) has a live example.

## Install from npm

The package [`@beetlebug/ztcl`](https://www.npmjs.com/package/@beetlebug/ztcl) has `ztcl.wasm`, the JS module, the worker, and the TypeScript types. It works with a bundler, in Node.js, and from a CDN with no build step. See [Install](install.md#npm).

```sh
npm install @beetlebug/ztcl
```

```js
import { Interp } from "@beetlebug/ztcl";

const tcl = await Interp.create({ computeLimit: 1_000_000, memLimit: 64 << 20 });
console.log(tcl.eval("expr {6 * 7}").result); // 42
```

With no source, `Interp.create` and `WorkerInterp` load the `ztcl.wasm` file next to `ztcl.mjs`.

## Build

```sh
zig build wasm
```

The result is `zig-out/lib/ztcl.wasm`. It builds in `ReleaseSmall`. With Zig 0.16.0, the file is 825 KB, and 287 KB with `gzip -9`. The module has no imports.

## Load the module

`web/ztcl.mjs` is a small ES module over the exports. It runs in a page, in a Web Worker, and in Node.js 22 or later. Copy `web/ztcl.mjs`, `web/ztcl-worker.mjs`, and `ztcl.wasm` to your site.

In a page:

```html
<script type="module">
import { Interp } from "./ztcl.mjs";

const tcl = await Interp.create("./ztcl.wasm", {
  computeLimit: 1_000_000,
  memLimit: 64 << 20,
  onOutput: (text) => console.log(text),
});
const r = tcl.eval("puts hello; expr {6 * 7}");
// r is { ok: true, result: "42", output: "hello\n" }
</script>
```

Serve the file with the type `application/wasm`. Then `compile` uses `WebAssembly.compileStreaming`.

In Node.js, give a file path or a `file:` URL:

```js
import { Interp } from "./web/ztcl.mjs";

const tcl = await Interp.create("zig-out/lib/ztcl.wasm", { computeLimit: 1_000_000 });
console.log(tcl.eval("string repeat ab 3").result); // ababab
tcl.close();
```

## The JS module

| Function or field | Use |
|---|---|
| `compile(source)` | Compiles `ztcl.wasm`. `source` is a URL, a file path in Node.js, a `Response`, bytes, or a `WebAssembly.Module`. With no source, it is the `ztcl.wasm` file next to `ztcl.mjs`. |
| `Interp.create(source, options)` | Makes an interpreter in a new WebAssembly instance. `source` is as for `compile`, and it can be left out: `Interp.create(options)`. Compile once and pass the module to make many interpreters. |
| `options.computeLimit` | The compute units of each `eval`. `null` is no limit, and it is the default. |
| `options.memLimit` | The memory limit in bytes. The default is 2 GiB. |
| `options.onOutput(text)` | Gets the text of `puts` when each `eval` ends. With `ztcl-host.wasm`, it gets the text of each `puts` at the time of the call. |
| `interp.eval(script)` | Runs a script. Returns `{ ok, result, output }`. `result` is the value of the script, or the error message when `ok` is false. |
| `interp.call(name, ...args)` | Calls the command `name` with each argument as one word, with no script text. A value with spaces, braces, `[`, or `$` reaches the command as it is, so a value from a user cannot run a command. Returns the result as a string. An error throws a `TclError` with `message`, `code` (the `-errorcode`), and `info` (the `-errorinfo`). A number or a boolean becomes its text, and an array a Tcl list. See [Call commands from JavaScript](#call-commands-from-javascript). |
| `interp.tcl` | The commands as methods: `interp.tcl.NAME(...args)` is `interp.call("NAME", ...args)`, and `interp.tcl.NAME.SUB(...args)` is `interp.call("NAME", "SUB", ...args)`. |
| `interp.computeLimit`, `interp.memLimit` | Change the limits for the next `eval`. |
| `interp.memorySize` | The size of the linear memory in bytes. The memory never shrinks, so this is the peak. |
| `interp.close()` | Frees the interpreter. |
| `options.allow` | A list of capabilities. `ztcl.wasm` has only `"file"`, for the files of a bundle. See [Bundle a script](#bundle-a-script). With `ztcl-host.wasm`, a group of the Web APIs such as `"web:serial"` turns on the commands [`web::`](modules/web.md). |
| `options.deny` | A list of capabilities to turn off. `["clock"]` turns off `clock`, which `ztcl-host.wasm` has by default, so the output of a script depends only on the script and its inputs. |
| `options.clockPrecision` | With `ztcl-host.wasm`: the step of the times of `clock` and `time` in microseconds. The default, 1, is the full precision of the page; 1000 gives multiples of 1 ms, for a page that runs scripts it does not trust. |
| `options.web` | The module `web/ztcl-web.mjs`, for a group of `web:` in `allow`. |
| `options.files` | Files for `allow: ["file"]`, in place of the files of a bundle: an object of names and bytes (`Uint8Array` or `ArrayBuffer`). `WorkerInterp` takes it too. |
| `interp.setFiles(files)` | Gives the scripts the files of `files`, as `options.files` does. |
| `interp.fileNames()` and `interp.readFile(name)` | With `ztcl-shell.wasm`: the names of the files that the scripts wrote, and a copy of the bytes of one, or `null`. `WorkerInterp.eval(script, { collect: true })` gives them in `files`. |
| `options.webRoot` | The global object of the paths of `web::root`, `globalThis` by default. |
| `interp.runEvents(now)` | With `ztcl-host.wasm` and `allow: ["event"]`: runs the events (`after`, `after idle`) that are due at `now`, as `update` runs them. `now` is in milliseconds on the clock of `options.now` (`Date.now` by default), and it can be left out. Returns `{ ok, result, output }`. After each `eval` and each run, a timer of `setTimeout` calls it at the time of the next event. `vwait` and `after ms` with no script give an error, because a call into wasm cannot wait for the page. |
| `options.onEvents(r)` | Gets the `{ ok, result, output }` of each run of the events from the timer. |
| `options.media` | With `ztcl-host.wasm` and `allow: ["mic"]`: the object with `navigator`, `AudioContext`, `AudioWorkletNode`, `Blob`, and `URL` for the microphone of `ztcl::audio listen`. The default is `globalThis`. `mic` turns on `event` too. The page asks for the microphone at the first `listen`, and an error of the page, such as no permission, goes to `onEvents`. |
| `options.screen` | With `ztcl-host.wasm` and `allow: ["screen"]`: a function that gives the bytes of a PNG for `ztcl::screen capture -command`. The default takes one frame of `getDisplayMedia`, with `navigator` and `document` of `options.media`. A rejection with `NotAllowedError` is the code `ZTCL SCREEN DENIED`, `AbortError` `ZTCL SCREEN CANCELED`, and another `ZTCL SCREEN UNSUPPORTED`. `screen` turns on `event` too. |
| `options.now()` | With `ztcl-host.wasm`: the time of `clock` in milliseconds since 1970. The default is `Date.now`. |
| `options.zone(name)` | With `ztcl-host.wasm`: the TZif bytes of a zone name, such as `America/New_York`, as a `Uint8Array`, or `null`. With no `zone`, each zone but UTC and the fixed offsets is an error, and the local zone is UTC. |
| `options.localZone` | The name of the local zone of `clock`. The default is the zone of the browser of the person at the page, from `Intl.DateTimeFormat().resolvedOptions().timeZone`; `zone` gives its bytes. |
| `interp.run()` | Runs the scripts of a bundle. Returns `{ ok, result, output }`. |
| `interp.bundleSize` | The bytes of the scripts and files of a bundle, or 0. |
| `run(source, options)` | Makes an interpreter for the bundle `source`, runs its scripts, and frees it. Returns a promise of `{ ok, result, output }`. |
| `new WorkerInterp(wasmUrl, options)` | Runs scripts in a Web Worker (`ztcl-worker.mjs`). The options are as for `Interp.create`. `wasmUrl` can be left out. When `ztcl.mjs` comes from another origin, such as a CDN, the worker starts from a blob script that imports `ztcl-worker.mjs`. |
| `wasmURL()` | The URL of the `ztcl.wasm` file next to `ztcl.mjs`. |
| `worker.eval(script)` | Returns a promise of `{ ok, result, output, memorySize }`. |
| `worker.call(name, ...args)`, `worker.tcl` | As `interp.call` and `interp.tcl`, in the worker: each call returns a promise of the result, and an error rejects it with a `TclError`. |
| `worker.reset()` | Makes a new interpreter in the worker for the next `eval`. |
| After a crash | When the module itself stops, such as at a trap, `eval` rejects, and the next script runs in a new interpreter. An `Interp` is closed then. A `ThreadInterp` goes on, so make a new one. |
| `worker.stop()` | Ends the worker and the script in it. A pending `eval` gives `{ ok: false, result: "stopped" }`, and a pending `call` rejects with a `TclError` "stopped". The next `eval` starts a new worker. |

One interpreter keeps its procs and variables from one `eval` to the next. Each `Interp` has its own instance and its own linear memory, so `close` and a new `Interp` give the memory back to the host.

## Call commands from JavaScript

`interp.tcl` gives each command of the interpreter as a function. Each argument is one word, with no script text to quote:

```js
const t = interp.tcl;
t.package.require("Tk");
t.label(".foo", "-text", "Hello World");
t.pack(".foo");
```

`t.NAME.SUB(...)` calls a subcommand, such as `t.string.length("abc")` or `t.dict.get(["a", 1], "a")`. A name with `::` goes in brackets: `t["ztcl::vt"](...)`. `interp.call("label", ".foo", "-text", text)` is the same call with the name as a string.

A value from a user goes in as data: `t.set("name", "[exec rm -rf /]")` sets the variable to that text, and runs nothing. `eval` with a script that puts the value in its text would run it.

```js
import { Interp, TclError } from "ztcl";
const interp = await Interp.create();
try {
  interp.tcl.nosuch();
} catch (e) {
  if (e instanceof TclError) console.log(e.code); // TCL LOOKUP COMMAND nosuch
}
```

`WorkerInterp` has the same `call` and `tcl`, and each call returns a promise: `await worker.tcl.string.length("abc")`.

## The exports

`ztcl.mjs` uses these exports of `src/wasm.zig`. A host in another language can call them directly.

| Export | Use |
|---|---|
| `ztcl_new()` | Makes an interpreter. Returns a handle, or 0. The memory limit is 2 GiB, and there is no compute limit. |
| `ztcl_delete(h)` | Frees the interpreter. |
| `ztcl_alloc(len)`, `ztcl_free(ptr, len)` | Allocate and free memory for the text of a script. |
| `ztcl_eval(h, ptr, len)` | Runs the UTF-8 script at `ptr`. Returns 0 on success and 1 on an error. |
| `ztcl_call(h, argc, ptrs, lens)` | Calls a command from `argc` words, with no parse of the words: word `i` is the UTF-8 text at `ptrs[i]` with `lens[i]` bytes (two arrays of `u32`). Returns 0 on success and 1 on an error, as `ztcl_eval` does. |
| `ztcl_error_get(h, which)` | After an error, sets the result to its error code (`which` 0) or its trace (1). Returns 0, or 1 for another `which`. |
| `ztcl_result_ptr(h)`, `ztcl_result_len(h)` | The result or the error message. It is valid until the next `ztcl_eval`. |
| `ztcl_output_ptr(h)`, `ztcl_output_len(h)`, `ztcl_output_clear(h)` | The text of `puts` since the last clear. |
| `ztcl_set_compute_limit(h, n)` | Sets the compute units that are left, as a `u64` (a `BigInt` in JS). Each script uses compute units from this count. |
| `ztcl_on_page(h)` | Lets scripts nest about twice as deep. Call it on the main thread of a page or in Node.js, and not in a worker of a browser, which has a smaller stack. `web/ztcl.mjs` does this. |
| `ztcl_set_mem_limit(h, bytes)` | Sets the memory limit. |
| `ztcl_set_seed(h, seed)` | Fixes the seed of `rand()`. The module has no entropy source, so `web/ztcl.mjs` calls it after `ztcl_new` with a seed from `crypto.getRandomValues`. |
| `ztcl_set_gc_stress(h, n)` | A test mode: a collection at each Nth safe point. 0 turns it off. |
| `ztcl_bundle_size()` | The bytes of the payload of a bundle, or 0. |
| `ztcl_bundle_run(h)` | Runs the scripts of a bundle in order. Returns 0 on success and 1 on an error. |
| `ztcl_allow(h, bits)` | Turns on capabilities. This module has only `file` (16). Returns 0 on success, 1 when the memory ends, and 2 for another bit. |
| `ztcl_files_set(h, ptr, len)` | Gives the interpreter a bundle payload (the form of `src/wasmbundle.zig`) in place of the bundle of the module. The interpreter keeps a copy. Returns 0, or 1 when the memory ends. |
| `ztcl_file_names(h)` and `ztcl_file_get(h, name, len)` | Set the result to the names of the files that the scripts wrote in memory, or to the bytes of one. `ztcl_file_get` returns 1 for no such file. |
| `ztcl_events_allow(h)` | In `ztcl-host.wasm` only: turns on `event` with the clock of the host. Returns 0, or 1 when the memory ends. |
| `ztcl_mic_allow(h)` | In `ztcl-host.wasm` only: turns on `audio` and `mic`. Returns 0, or 1 when the memory ends. |
| `ztcl_mic_rate(h)` | The rate in Hz of the input of `ztcl::audio listen`, or 0 when no input is open. The host reads it after each call, and starts or stops the microphone. |
| `ztcl_mic_push(h, ptr, n)` | Adds `n` mono samples (`f32` at `ptr`) at that rate to the ring of the input. Returns 0, or 1 when no input is open. Run the events after it. |
| `ztcl_run_events(h, now_ms)` | In `ztcl-host.wasm` only: runs the events that are due at `now_ms` (an `f64`). Returns 0 on success and 1 on an error. |
| `ztcl_next_event(h, now_ms)` | In `ztcl-host.wasm` only: the milliseconds from `now_ms` to the next event (an `f64`), 0 for a due event, and -1 for no event. |
| `memory` | The linear memory. |

`Interp.eval` sets the compute limit before each call. So the limit applies to each `eval`, and not to the sum of all calls.

## tcl_platform

The JS module sets the array `tcl_platform` to the values of the host:

| Key | In a browser | In Node.js |
|---|---|---|
| `platform` | `unix` | `unix`, or `windows` on Windows |
| `os` | `web` | `Linux`, `Darwin`, or `Windows NT`, as tclsh gives it |
| `osVersion` | `0` | the release of the kernel (`os.release()`) |
| `machine` | `wasm32` | `wasm32` |
| `wordSize`, `pointerSize` | `4` | `4` |
| `byteOrder` | `littleEndian` | `littleEndian` |
| `engine` | `ztcl` | `ztcl` |
| `user` | empty | the user of the process |

An embedder with no JS module keeps the fixed values of the sandbox, with `wordSize` and `pointerSize` of the target.

## Limits

- **Compute units.** Each command and each loop pass uses compute units. At the limit, the script stops with the error `compute limit reached`. `catch` and `try` cannot catch it. The same script stops at the same point in each browser and in Node.js.
- **Memory.** At the limit, the script stops with the error `the script used too much memory`. `catch` cannot catch it. The heap has a hard cap of twice the limit, so the linear memory can grow to about twice the limit. A script that doubles a string with a limit of 64 MiB stopped with 116 MiB of linear memory.
- After the memory error, the data of the script can stay live above the limit. The next `eval` in the same interpreter runs a collection first. While the live data stays above the limit, only the hard cap applies, so the script can run and free its data with `unset`. When a collection brings the count below the limit, the limit applies again. Use `close` and a new `Interp` to give the memory back to the host.
- **Output.** `ztcl.wasm` has no imports, so `puts` goes into a buffer. `eval` returns the text, and `onOutput` gets it when the script ends. `ztcl-host.wasm` (`zig build wasm-host`) imports `ztcl_host.output`, and `onOutput` gets each `puts` at once, so a long script can show its output as it runs. The `onOutput` of a `WorkerInterp` gets the text in the same way, as a message from the worker. Each write of `puts` costs one compute unit in both modules. When `stop` ends a worker, the output that `onOutput` did not get is lost.
- **Stop.** A script on the main thread blocks the page until it ends or hits a limit. Use `WorkerInterp` when a person must be able to stop a script.

## Bundle a script

`ztcl build --wasm` writes a copy of `ztcl.wasm` with Tcl scripts and read-only files in it. The command patches the module and needs no Zig toolchain.

```sh
zig build wasm
ztcl build --wasm --base zig-out/lib/ztcl.wasm --embed data -o app.wasm lib.tcl app.tcl
```

```
app.wasm: 1014418 bytes (ztcl.wasm: 1014098 bytes, bundle: 311 bytes)
```

- The scripts run in order in one interpreter, as `ztcl --scripts lib.tcl app.tcl` runs them. An error stops the scripts.
- `--embed PATH` adds a file, or each file below a folder. Give a relative path with no `..`. Use `--embed` more than one time for more paths.
- `--base FILE` is the module to copy. With no `--base`, the command uses the environment variable `ZTCL_WASM`, then `../lib/ztcl.wasm` from the folder of the `ztcl` program. Use the `ztcl.wasm` of the same version as the `ztcl` program, or the `ztcl.wasm` of the npm package. The module of `zig build wasm-threads` is not a base.
- The bundle has the source text of the scripts. The interpreter compiles them when the bundle runs.
- The bundle is the size of the base module plus the scripts and the files, plus a few bytes. The scripts and the files go in a new data segment above the initial memory, so the initial memory grows by the same number of 64 KiB pages.

Run the bundle with the JS module or the npm package:

```js
import { Interp, run } from "@beetlebug/ztcl";

// Make an interpreter, run the scripts, and free the interpreter.
const r = await run(new URL("./app.wasm", import.meta.url), {
  computeLimit: 1_000_000,
  memLimit: 64 << 20,
  allow: ["file"],
  onOutput: (text) => console.log(text),
});

// Or keep the interpreter, and call procs of the bundle after the run.
const tcl = await Interp.create("app.wasm", { allow: ["file"] });
tcl.run();
tcl.eval("sq 9");
tcl.close();
```

- `run()` returns `{ ok, result, output }` as `eval` does. On an error, `result` is `name:line: message`, as `ztcl` writes it.
- The compute limit and the memory limit apply as for `eval`. The compute limit of one `run()` applies to all the scripts together.
- The files of `--embed` and the scripts are under the mount `//zipfs:/app/`, with the path as given to `ztcl build`. A relative name is relative to the mount, so `open data/a.txt` reads the file of `--embed data`. With `allow: ["file"]`, the module has `source`, `glob`, and `open` with the access `r`, `read`, `gets`, `eof`, and `close` on these files. `open` of a file of the mount to write keeps the new data in memory, and a new file gives the error `operation not supported`. A name outside the mount is not found. The shell of the site (`ztcl-shell.wasm`) also lets a script write files in memory and make pipes: [The shell](shell.md) tells how. Without the capability, the module has none of these commands.
- `read` and `gets` give the bytes of the file as UTF-8 text, with no end-of-line translation. A channel of `open name rb`, or one with `fconfigure -translation binary` in `ztcl-shell.wasm`, gives a character for each byte, as a binary channel of the native `ztcl` program does, so `ztcl::typeset font load [read $f]` gets the bytes of a font. A write to a binary channel puts one byte for each character.
- A non-JS host calls `ztcl_new`, then `ztcl_allow(h, 16)` for the files, then `ztcl_bundle_run(h)`.

`node tests/web/wasm-bundle.mjs zig-out/bin/ztcl zig-out/lib/ztcl.wasm` checks that the output of each bundle equals the output of `ztcl`, the limits, and the files. The npm package tests run a bundle in Node.js and in headless Chromium.

The bundle is level 1 of [issue #3](https://github.com/beetlebugorg/ztcl/issues/3) in a short form, for a browser and Node.js. The WASI component of the next section is the full level 1. The virtual file system of [#40](https://github.com/beetlebugorg/ztcl/issues/40), with `glob`, `file`, and zip archives, replaces the file table of the bundle.

## Bundle a script as a WASI component

`ztcl build --component` writes a copy of the command component of WASI 0.3.2 (`zig build wasi-component`) with the scripts and the files in it. The payload is the payload of a native app of `ztcl build`: a zip archive of the scripts, the files of `--embed`, and a manifest. The command patches the core module of the component and needs no Zig toolchain and no `wasm-tools`.

```sh
zig build wasi-component
ztcl build --component --base zig-out/bin/ztcl.component.wasm --embed data.txt -o app.wasm app.tcl
wasmtime run app.wasm one two
```

```
app.wasm: 2888538 bytes (ztcl.component.wasm: 2888052 bytes, payload: 477 bytes)
```

- The component runs the scripts in order, as the native app of `ztcl build` does. The words after the program name are `$argv`, and `exit` sets the exit code. The scripts and the files are under `//zipfs:/app/`.
- `--allow LIST` and `--root PATH` go in the manifest. `--root` names a preopen of the runtime, such as `/` for `wasmtime run --dir .::/`. With no capability in the list, the app has only the read-only files of the bundle.
- `--base FILE` is the component to copy. With no `--base`, the command uses the environment variable `ZTCL_COMPONENT`, then `../lib/ztcl.component.wasm` from the folder of the `ztcl` program.
- A component with no payload is the `ztcl` program itself: `wasmtime run --dir .::/ ztcl.component.wasm --allow file,channels --root / /script.tcl` reads the flags of `ztcl`.

`tools/wasm/wasi-component.tcl` checks that a bundle gives the output and the exit code of the native app of the same scripts. The tests run under wasmtime only. A second component runtime is task 09 of [the WASI tasks](dev/wasi-tasks/README.md).

## Compile procs to WebAssembly

`ztcl compile --wasm` makes a module with a WebAssembly function for each proc of a script. The runtime stays in the module for lists, strings, dicts, and each slow path. The command patches the module and needs no Zig toolchain.

```sh
zig build wasm-aot
ztcl compile --wasm -o app.wasm app.tcl
```

```
app.wasm: 6 procs compiled to 6 functions, 0 skipped
```

- The runtime is `ztcl-aot.wasm`. Each release archive and the Homebrew formula have it, and `zig build wasm-aot` makes it. The `ztcl` program also finds it in its own folder. It is `ztcl.wasm` with the helpers of the compiled code as exports. `--runtime FILE` gives another path. With no `--runtime`, the command uses `../lib/ztcl-aot.wasm` from the folder of the `ztcl` program.
- `app.wasm` has the exports of `ztcl.wasm`, so `web/ztcl.mjs` and the npm package load it. The host runs the script with `eval` as before. When a proc body compiles to the same bytecode as a function of the module, that function runs in place of the interpreter.
- The command finds each `proc`, `method`, `constructor`, and `destructor` with literal words in the scripts, also in literal words that are scripts, such as the body of `namespace eval`. A proc that the script makes from a computed string runs in the interpreter. `--record FILE` adds the procs of a run in the record mode of the runtime (`ztcl_aot_record`), so each proc of that run gets a function.
- The output, the errors, `errorInfo`, the count of compute units, and the memory limit are the same as in the interpreter. A function keeps the state of the interpreter at each bytecode instruction, and each rare case calls the code of the interpreter. A function that the runtime cannot use, for example after a change of the runtime, leaves its proc in the interpreter.
- Coroutines are not in the WebAssembly build, so a compiled proc never suspends.

Speed in Node.js 26 on an x86-64 Linux machine with other load, the best of 5 runs of each `eval`, against `tclsh` 8.6.16 (the whole process, best of 5):

| Script | `ztcl.wasm` interpreter | Compiled | Compiled / interpreter | `tclsh` |
|---|---|---|---|---|
| `bench/sum.tcl` | 42.5 ms | 11.8 ms | 0.28 | 60.2 ms |
| `bench/foreach.tcl` | 33.0 ms | 17.8 ms | 0.54 | 35.0 ms |
| `bench/readloop.tcl` | 23.7 ms | 13.4 ms | 0.56 | 29.3 ms |
| `bench/nested.tcl` | 77.6 ms | 49.6 ms | 0.64 | 75.6 ms |
| `bench/fib.tcl` | 29.6 ms | 19.8 ms | 0.67 | 52.7 ms |
| `bench/dict.tcl` | 51.7 ms | 36.4 ms | 0.70 | 50.5 ms |
| `bench/dsum.tcl` | 92.3 ms | 65.1 ms | 0.71 | 98.4 ms |
| `bench/strbuild.tcl` | 52.6 ms | 38.7 ms | 0.74 | 65.8 ms |
| `bench/dictgrow.tcl` | 145.5 ms | 128.7 ms | 0.88 | 107.4 ms |
| kostya `bf.tcl bench.b`, one run | 207.58 s | 148.38 s | 0.71 | 257.33 s |
| kostya `base64/test.tcl`, one run | 1.77 s | 1.80 s | 1.01 | 4.35 s |

The gain is in the bytecode of the procs. Work in the builtins, such as `binary encode base64`, runs at the same speed in both modules. The rows of `dictgrow.tcl` and `base64/test.tcl` are after the faster base64 code and the XxHash32 hash of dict keys on wasm32. Before them, `base64/test.tcl` ran in 4.54 s and `dictgrow.tcl` in 136.6 ms compiled. On wasm, `dictgrow.tcl` is still slower than `tclsh`: its time is in the hash table, the text of each key, and the `dict` command, and the native build of ztcl runs it in 73 ms against 108 ms for `tclsh`. `node tests/web/wasm-aot-bench.mjs --kostya bench/*.tcl` makes this table. `tests/web/wasm-aot.mjs`, `tests/web/wasm-aot-suite.mjs`, and `tools/fuzz/wasm-aot-fuzz.tcl` compare the compiled modules with the interpreter. [The design](dev/wasm-aot.md) has the details.

## Compile a point proc

`ztcl compile FILE -proc NAME -o OUT.wasm` makes a small module from one point proc: no interpreter and no imports. A host such as a slicer runs it over columns of points in its own memory.

```sh
ztcl compile tests/point/fuzzy.tcl -proc fuzzy -o fuzzy.wasm -manifest fuzzy.json
node examples/point-wasm/run.mjs fuzzy.wasm
```

```
fuzzy: 2000 points, 35 compute units
offset: 0.000000 -0.007489 -0.017769 -0.031562 ...
```

| Option | Description |
|---|---|
| `-simd on\|off` | `on` (the default) uses wasm SIMD, two points in each `v128`. `off` makes a module for a runtime with no SIMD. |
| `-max-mem BYTES` | The size of the memory, such as `64M` (K, M, and G are units of 1,024). The module cannot grow it, so `cap`, the most points for one call, comes from this size. The default is 16 MiB. |
| `-features a,b,...` | The names of the feature numbers, in order. |
| `-manifest FILE` | Writes a JSON fragment for the manifest of a host: the exports, the global of each column, the compute units, `cap`, the memory size, and an empty list of imports. |

The module of ABI version 1 has these parts:

- `memory`, with a fixed size.
- The `i32` globals `abi`, `cap`, `limits`, `in_<field>` for each parameter, `feature` for the feature number of each point (one byte), and `out_<column>` for each output that the proc writes. Each is a byte offset in `memory`.
- `run(n, seed, in_mask, out_mask, compute_limit) -> i64`. Bit k of `in_mask` marks the field k as present, in the order `x y z width height speed flow feature layer path dist`. Bit k of `out_mask` marks the output k, in the order `offset move_x move_y width flow speed skip`. The result is the count of compute units, -1 at the compute limit, or -2 when `n` is more than `cap`.
- The custom section `ztcl.point`: JSON with the proc, its parameters and outputs, the feature names, the block size, and the compute units of the setup and of one block of points.

The host writes the columns at the offsets, calls `run`, and reads the outputs. A module keeps no state between calls. The outputs of a call are equal, bit for bit, to `Program.run` of the native interpreter: `tools/jit/point-wasm-diff.tcl` checks each fixed proc of `tests/point/`. [The design](dev/wasm-compile.md) has the details, and `bench/point-wasm.tsv` has the speed against the native `Program.run`. On an Intel Core i7-6700K with Node.js 26.12.0, a module is 1.7 to 2.7 times slower than the native `Program.run` for the procs `branches`, `elseif_noise`, and `ops`, about equal for `fuzzy`, and faster for `int_zero`.

## Examples

The examples are in [`examples/web/`](../examples/web/). To run the browser examples, build the module and serve the root of the repository:

```sh
zig build wasm
python3 -m http.server --bind 127.0.0.1 8000
```

Then open `http://127.0.0.1:8000/examples/web/repl.html`, `rules.html`, or `worker.html`. `node tests/web/wasm-web.mjs zig-out/lib/ztcl.wasm` tests the JS module and the Node.js example.

### A REPL

[`repl.html`](../examples/web/repl.html) runs each line in one interpreter, so procs and variables stay. Up and Down go through the history. Each line can use 1,000,000 compute units.

```js
const tcl = await Interp.create("../../zig-out/lib/ztcl.wasm", {
  computeLimit: 1_000_000,
  memLimit: 64 << 20,
  onOutput: (text) => show(text),
});
const r = tcl.eval(line.value);
if (!r.ok) show(r.result, "bad");
```

### A rule engine

[`rules.html`](../examples/web/rules.html) lets the user write a `price` proc in Tcl. The page calls it for each line of an order, with 10,000 compute units and 8 MiB for each call. Select "A rule that never ends" and the Price column shows `stopped: compute limit reached`. The page stays live.

```js
const tcl = await Interp.create(module, { computeLimit: 100_000, memLimit: 8 << 20 });
const def = tcl.eval(ruleText);
tcl.computeLimit = 10_000;
for (const [item, qty, unit] of order) {
  const r = tcl.eval(`price ${Number(qty)} ${Number(unit)}`);
  cell.textContent = r.ok ? r.result : `stopped: ${r.result}`;
}
```

Put only numbers or quoted lists into the text of a command. A value from a user can contain `[`, `$`, or `;`.

### A Web Worker with Cancel

[`worker.html`](../examples/web/worker.html) runs a loop of 50 million passes in a worker. A clock updates while it runs, and Cancel ends the worker.

```js
const tcl = new WorkerInterp("../../zig-out/lib/ztcl.wasm", { memLimit: 64 << 20 });
const r = await tcl.eval(code);   // the page stays live
cancel.onclick = () => tcl.stop(); // r is { ok: false, result: "stopped" }
```

### Node.js

[`run.mjs`](../examples/web/run.mjs) runs a script file with limits:

```sh
node examples/web/run.mjs --compute 1000000 --mem 16 examples/web/scripts/forever.tcl
```

```
error: compute limit reached
49.6 ms, 9.2 MiB of linear memory
```

The second line goes to stderr, with the time of the script. The exit code is 1 on an error of the script. `--compute` sets the compute limit and `--mem` sets the memory limit in MiB.

### Point procs

`ztcl-simd.wasm` (`zig build wasm-simd`) and `ztcl-host.wasm` (`zig build wasm-host`) have point procs. `ztcl.wasm` does not, so that it stays in its size limit. With the option `point: true`, `Interp.create` adds `point proc` and the output commands. `pointProc(name)` gives the columns that the proc writes (`outputs`) and `run`, which runs the proc over typed arrays:

```js
const tcl = await Interp.create("ztcl-simd.wasm", { point: true });
tcl.eval(`point proc fuzzy {x y z feature} {
    if {$feature ne "outer_wall"} { return }
    offset [expr {[noise3 $x $y [expr {$z * 4}]] * 0.3}]
}`);
const fuzzy = tcl.pointProc("fuzzy");
const n = 1000;
const offset = new Float64Array(n);
const units = fuzzy.run({ n, inputs: { x, y, z }, feature, outputs: { offset } });
```

`inputs` maps the names `x y z width height speed flow layer path dist` to `Float64Array` columns, `feature` is a `Uint8Array` of feature numbers, and `outputs` maps the names `offset move_x move_y width flow speed skip` to `Float64Array` columns with the start values. `run` writes the new values into `outputs` and gives the compute units. The compute limit of the Interp applies to each call. The results equal the native `Program.run`, bit for bit: `node tests/web/wasm-point.mjs zig-out/lib/ztcl-simd.wasm` checks the procs of `tests/point/`. `ztcl-simd.wasm` is built with the SIMD instructions of wasm (`simd128`), so the compiler can use them in the loops of `Program.run`. [Point procs](embedding.md#point-procs) also work in a Zig program.

## Threads

`zig build wasm-threads` makes two more modules with the capability `thread`. The JS module `web/ztcl-threads.mjs` (`ztcl/threads` in the npm package) loads them. Each ztcl thread runs in its own worker: a Web Worker in a browser, or a `worker_threads` worker in Node.js. The main interpreter runs in a worker too, so a wait never blocks the page.

```js
import { ThreadInterp } from "./ztcl-threads.mjs";

const t = await ThreadInterp.create({ allow: ["thread", "event"], limits: { maxThreads: 4 } });
const r = await t.eval("set id [thread::create]; thread::send $id {expr {6 * 7}}");
// r.result is "42"
t.close();
```

The host picks one of two modes:

| Mode | When | Module | Commands |
|---|---|---|---|
| `shared` | Node.js, or a page that is cross-origin isolated. | `ztcl-threads.wasm` | Each command of [Threads](threads.md), with `tsv`, the mutexes, the conditions, and `tpool`. The capabilities `event`, `clock`, `package`, and `interp` can also be on. |
| `async` | A page with no cross-origin isolation. | `ztcl-async.wasm` | `thread::create`, `thread::send -async`, `thread::broadcast`, `thread::wait` in a thread, `thread::id`, `thread::names`, `thread::exists`, `thread::preserve`, `thread::release`, and `tpool::create`, `tpool::post`, `tpool::get`, `tpool::names`, `tpool::preserve`, and `tpool::release`. |

- In the `shared` mode, all workers use one shared `WebAssembly.Memory`. Each worker has its own instance of the one compiled module, its own stack, and one interpreter with its own heap. The locks and the waits use `Atomics` on the shared memory, as the futex does on Linux. A value crosses threads as a copy, as on the native platforms. The limits of [Threads](threads.md#the-capability-and-the-limits) apply. The stacks of the threads are 8 MiB each, and the memory can grow to 2 GiB.
- In the `async` mode, each worker has its own memory. A message is a script, and a reply is the result in a byte form that keeps the kind of each value. The host routes them with `postMessage`. A worker runs a message only between scripts, so the variable of `thread::send -async id script var` gets its value after the current `eval` ends. Only the main interpreter can make threads and pools. Each command that waits gives an error that names the headers, for example `thread::send without -async needs a cross-origin isolated page (COOP and COEP headers)`. The commands of `tsv`, the mutexes, the conditions, `thread::join`, `thread::cancel`, and `tpool::wait` give the same error. `tpool::get` of a job that runs gives it too. Only the limits of one thread apply, and `max_threads` counts the threads of the main interpreter. `thread::create -isolation interp` starts a worker, and `-isolation process` or `-isolation vm` gives `thread::create -isolation process: the WebAssembly build has only the level interp`.
- A program that embeds ztcl in its own WebAssembly module, as the web build of ztk, can use the `async` mode with its main interpreter on the main thread of the page. It calls `ztcl.webasync.init(1, true)` and `ztcl.webasync.register` on the interpreter, and exports `recv`, `reply`, `gone`, and the bytes of `msgBytes` to its host. Its threads run in workers of `web/ztcl-thread-worker.mjs` with `ztcl-async.wasm`, which a build that depends on ztcl gets with `namedLazyPath("ztcl-async.wasm")`. In both modes, `package present Thread` gives 2.8.11, as on the native platforms.
- A page is cross-origin isolated when its server sends `Cross-Origin-Opener-Policy: same-origin` and `Cross-Origin-Embedder-Policy: require-corp`. [Embedding](embedding.md#threads-on-the-web) has a service worker for a host that cannot send these headers, such as GitHub Pages.

`tests/web/wasm-threads.mjs` runs the 9 files of `tests/thread/` that need no channel in Node.js and in headless Chromium on a server with the headers. It also runs `tests/web/threads-async.tcl` in Chromium on a server with no such headers.

## More

The [issues](https://github.com/beetlebugorg/ztcl/issues) track the planned WebAssembly work, such as the rest of the WASI host ([#202](https://github.com/beetlebugorg/ztcl/issues/202)).
