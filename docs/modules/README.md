# Modules

The `ztcl::` modules are built into ztcl. A module loads with `package require`, for example `package require ztcl::json`. A module that reaches the host needs a capability, and only an embedder or a flag of the `ztcl` program turns it on. [Limits and capabilities](../limits.md) tells how.

| Module | What it does | Capability | Platforms |
|---|---|---|---|
| [`ztcl::json`](json.md) | Parses and writes JSON. | none | each target, and WebAssembly |
| [`ztcl::csv`](csv.md) | Reads and writes CSV text. | none | each target, and WebAssembly |
| [`ztcl::uri`](uri.md) | Parses, formats, and resolves URIs, and encodes their parts and queries. | none | each target, and WebAssembly |
| [`ztcl::vt`](vt.md) | Keeps the state of a terminal: the cells, the cursor, the modes, and the scrollback. | none | each target, and WebAssembly except `ztcl-threads.wasm` |
| [`ztcl::keys`](keys.md) | Decodes the bytes of a terminal to events: keys with their modifiers, pastes, mouse reports, the focus, and the size. | none | each native target, and the WebAssembly shell (`ztcl-shell.wasm`) |
| [`ztcl::tui`](tui.md) | Draws widgets of Tk in a grid of cells: frames, labels, and buttons, the packer, bindings, and the focus, with a test backend. | `tui` | each target |
| [`ztcl::lineedit`](lineedit.md) | Asks a person for one input in the terminal, with the line editor of the shell, also while the program prints above it. | `tui` | each native target |
| [`ztcl::crypto`](crypto.md) | Gives MD5, SHA-1, SHA-256, SHA-384, and SHA-512 hashes and HMACs of bytes, checks Ed25519, ML-DSA, and ECDSA P-256 signatures, signs bytes with an Ed25519 or ML-DSA seed, and gives random bytes. | none; `random` for `random` | each native target |
| [`ztcl::text`](text.md) | Cuts text into grapheme clusters, words, and sentences (Unicode 18), and gives its display width. | none | each target, and WebAssembly |
| [`sqlite3`](sqlite.md) | Opens SQLite databases and runs SQL, with the Tcl binding of SQLite. | `sqlite` (a file also needs `file`) | each native target, in a build with `-Dmod-sqlite=true` |
| [`ztcl::markdown`](markdown.md) | Reads Markdown (CommonMark 0.31.2 and GFM) and gives its HTML, its events with their ranges in the source, or its tree. | none | each target, and WebAssembly |
| [`ztcl::highlight`](highlight.md) | Gives the ranges of source code with their class, such as keyword or string, for 17 languages and for a diff. | none | each native target, and the WebAssembly shell (`ztcl-shell.wasm`) |
| [`ztcl::search`](search.md) | Builds a full-text index of documents as one byte string, and finds the documents of a query, ranked by BM25. | none | each target, and WebAssembly |
| [`ztcl::html`](html.md) | Parses HTML as a browser does (the HTML Living Standard) and gives its tree, its HTML, its text, its elements of some names, or its parse errors. | none | each target, and WebAssembly |
| [`ztcl::tensor`](tensor.md) | Typed tensors of f32, f64, or i32 with broadcast arithmetic, matmul, reductions, and softmax, bit-exact in each build. | none (`read` needs `channels`) | each target, WebAssembly too |
| [`ztcl::speech`](speech.md) | Loads a speech-to-text model (Cohere Transcribe 2 or Whisper) and gives the text of a WAV file or of samples, with native code on the CPU. | none (`load` and a file need `file`; `fetch` needs `socket`) | each native target |
| [`ztcl::train`](train.md) | Trains a decoder-only transformer (GPT style) with a byte-level BPE tokenizer, AdamW, a warmup and a cosine schedule, checkpoints, distillation, and int8 export, on the CPU or the GPU. | none (the GPU needs `gpu`) | each target, WebAssembly too |
| [`ztcl::avr`](avr.md) | Compiles a subset of Tcl to native code for AVR boards (ATmega2560, ATmega328P, ATmega1284P, the Creality CR-10 V3), writes Intel HEX files, and runs the code in a simulator of the chip. | none | each target |
| [`ztcl::c64`](c64.md) | Compiles a subset of Tcl to 6502 code for the Commodore 64 and 128, writes `.prg` files, and runs the code in a simulator of the 6502 with the writes to the SID. | none | each target |
| [`ztcl::nes`](nes.md) | Compiles the 6502 subset to NES cartridges (NROM, CNROM, and UxROM), writes `.nes` files, and runs them in a simulator of the NES with the PPU, the controllers, and PNG frames. | none | each target |
| [`ztcl::pdf`](pdf.md) | Writes PDF files: pages, text in embedded TrueType and OpenType fonts, images, links, and the outline. | none | each native target |
| [`ztcl::typeset`](typeset.md) | Breaks paragraphs into lines with the algorithm of Knuth and Plass, hyphenates words, and lays out Markdown into PDF pages. | none | each native target |
| [`ztcl::probe`](probe.md) | Records the values of a running script at a proc, a line, a command, a variable, or an error, with no change to the script. | none | each target, and the WebAssembly shell (`ztcl-shell.wasm`) |
| [`ztcl::disasm`](disasm.md) | Shows the bytecode of a proc, a lambda, or a script under the source line of each command, and gives `::tcl::unsupported::disassemble`. | none | each target, and the WebAssembly shell (`ztcl-shell.wasm`) |
| [`ztcl::wasm`](wasm.md) | Runs WebAssembly modules, and WASI programs of C, Zig, Rust, or Go, in the limits of the interpreter. | none; `file`, `clock`, and `random` for WASI | each native target |
| [`ztcl::wasm::host`](wasm-host.md) | Gives a WebAssembly module the import families of ztcl features: the Linux guests of `ztcl::vm` in this version. | the capability of each family: `vm` | each native target |
| [The device APIs for WebAssembly](wasm-device.md) | The import families `info`, `location`, `motion`, and `audio` of `ztcl::wasm::host`: the APIs of a phone for a module, with the package `ztcl:device` of WIT. | `device`, `location`, `sensors`, `audio` | with a host callback: ztk on Android and iOS |
| [`ztcl::template`](template.md) | Fills text templates in the style of Handlebars with Tcl values. | `package` | each target, and WebAssembly |
| [`ztcl::tls`](tls.md) | Opens a TLS 1.3 connection to a server, as a channel. | `socket`, `channels` | Linux, macOS, x86-64 Windows |
| [`ztcl::fetch`](fetch.md) | Downloads a file with a check of its SHA-256, and extracts tar archives into a new folder. | `file`, `channels`; `package`, `socket`, `event`, and `clock` for `get` | Linux, macOS, x86-64 Windows |
| [`ztcl::websocket`](websocket.md) | A WebSocket client and server: text and binary messages, ping, fragments, and limits. | `package`, `socket`, `channels`, `event`, `clock` | each native target |
| [`ztcl::cdp`](cdp.md) | Drives a headless Chrome or Chromium with the Chrome DevTools Protocol. | the capabilities of `ztcl::websocket`, `file`, `exec` | Linux, macOS, Windows with a Chrome |
| [`ztcl::browser`](browser.md) | Drives web pages in the style of Expect, on a pool of headless Chromium browsers. | the capabilities of `ztcl::cdp` | Linux, macOS, Windows with a Chrome |
| [`ztcl::pty`](pty.md) | Runs a program on a pseudo-terminal, as a channel. | `exec` | Linux, macOS, x86-64 Windows |
| [`ztcl::process`](process.md) | Waits for a background process and gives its exit code and its peak memory. | `exec` | Linux, macOS, x86-64 Windows |
| [`ztcl::watch`](watch.md) | Gives the changes of the files below a folder. | `file` | Linux, macOS, x86-64 Windows |
| [`ztcl::appdata`](appdata.md) | Gives the data folder of an app for the user, with no `env` capability. | `file` | Linux, macOS, x86-64 Windows |
| [`ztcl::file`](file.md) | Flushes a file channel and syncs its file to the disk, or syncs a folder. | `file` | Linux, macOS, x86-64 Windows; WASI preview 1 |
| [`ztcl::open`](open.md) | Opens a URL or a file in the default app of the system. | `launch` | macOS, Windows, Linux |
| [`ztcl::linux`](linux.md) | Calls the services of the D-Bus buses of a Linux desktop, and its Settings and Screenshot portals. | `linux` | Linux |
| [`ztcl::socket`](socket.md) | Opens a UDP socket, with broadcast and multicast, as a channel; `package require udp` gives the commands of tcludp. | `socket` | Linux, macOS, Windows |
| [`ztcl::dns`](dns.md) | Gives the addresses of a host name, with no connection. | `socket` | Linux, macOS, x86-64 Windows |
| [`ztcl::screen`](screen.md) | Takes a picture of the screen, of one display, or of one window, as a PNG. | `screen` | Linux, Windows; the other platforms are planned |
| [`ztcl::notify`](notify.md) | Shows a notification of the system. | `notify` | macOS, Windows, Linux; the others with a host callback |
| [`ztcl::service`](service.md) | Reports to systemd that a service is ready and alive. | `service` | Linux; the others have no service manager, and it gives 0 |
| [`ztcl::location`](location.md) | Gives the position of a phone. | `location` | with a host callback: ztk on iOS and macOS |
| [`ztcl::motion`](motion.md) | Gives the readings of the accelerometer, the gyroscope, the rotation, and the heading of a phone. | `sensors` | with a host callback: ztk on iOS and Android |
| [`ztcl::audio`](audio.md) | Plays sounds on a phone, and sets its audio session. | `audio`; `channels` for a file | with a host callback: ztk on Android and iOS |
| [`ztcl::device`](device.md) | Gives the vibration, the haptics, the battery, and the network state of a phone. | `device` | with a host callback: ztk on Android and iOS |
| [`ztcl::vm`](vm.md) | Starts a small Linux guest on the hypervisor of the host. | `vm` | macOS |
| [`ztcl::sysinfo`](sysinfo.md) | Reads the processors, the memory, the processes, the disks, the network, the GPUs, and the battery of the host, for a monitor such as top; with `signal`, sends signals and changes priorities. | `sysinfo`, `signal` | macOS and Linux; Windows to come |
| [`ztcl::meter`](meter.md) | Counts the compute units, the time, the memory, and the I/O of threads, for billing. | `meter` | each target with threads |
| [`ztcl::gc`](gc.md) | Gives the counts of the collector: the pauses, the times, the bytes of the heap, and the resident set. | `meter` | each target |
| [`ztcl::win`](win.md) | The registry, the credentials, and the known folders of Windows. | `registry`, `credential`, `env` | Windows |
| [web](web.md) | The Web APIs of the page, such as Web Serial, through the table of the Web IDL. | a group of `web:` in `allow` | `ztcl-host.wasm` in a browser |
| [`web::bluetooth`](web-bluetooth.md) | The Bluetooth Low Energy devices of Web Bluetooth: GATT services, reads, writes, and notifications. | `web:bluetooth` in `allow` | `ztcl-host.wasm` in a browser |
| [`web::gamepad`](web-gamepad.md) | The game controllers of the Gamepad API: the state, a poll, the events of a new pad, and rumble. | `web:gamepad` in `allow` | `ztcl-host.wasm` in a browser |
| [`web::midi`](web-midi.md) | The MIDI ports of Web MIDI: the inputs and outputs, the messages, and notes. | `web:midi` in `allow` | `ztcl-host.wasm` in a browser |
| [`web::usb`](web-usb.md) | The USB devices of WebUSB: the endpoints as a channel, and control transfers. | `web:usb` in `allow` | `ztcl-host.wasm` in a browser |
| [`web::hid`](web-hid.md) | The HID devices of WebHID: input, output, and feature reports. | `web:hid` in `allow` | `ztcl-host.wasm` in a browser |
| [`ztcl::ai`](ai.md) | Sends messages to the Messages API of Claude and gives the text of the reply, at once or as it comes. | `socket` and `channels`; the event loop for `stream` | native targets |
| [`ztcl::agent`](agent.md) | Runs an LLM agent loop in an isolated thread with only the data and the tools of the host. | `thread`, and `socket` and `channels` for the endpoint | each target with threads |
| [`ztcl::code`](code.md) | Reads, searches, edits, and tests a source tree with short output for a coding agent, and asks a cheap model about long output. `ztcl code` runs the tools, and `ztcl code claude` runs Claude Code in an isolated thread with a panel of its tool calls (`ztcl::code::claude`). | `file` and `channels`; `exec` for `run` and `digest`; `exec` and `thread` for `ztcl::code::claude` | native targets |
| [`ztcl::mac`](mac.md) | The keychain and the defaults of macOS. | `keychain`, `defaults` | macOS |

[Targets](../targets.md) lists the features of each target.
