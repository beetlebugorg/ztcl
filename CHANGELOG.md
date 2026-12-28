# Changelog

## Unreleased

## v1.0.0-beta.30 (2026-12-28)

This release makes the limits of a child interpreter hold and makes built
programs much smaller. It adds `ztcl vet`, which finds mistakes before a script
runs, and `ztcl serve`, a small HTTP server. Update if you run scripts of other
people, use `ztcl::agent` or `ztcl::code`, or use ztcl on Android.

### Look at these in your own program

- **`eq`, `ne`, `in`, and `ni` have the same rank as `==` and `!=`**, and go
  from left to right, as in Tcl. `expr {"b" eq "a" == 0}` gives 1 now, and it
  gave 0. An expression with parentheses gives what it gave before.
- **Output with no `flush` stays in the buffer**, also on a channel with
  `-blocking 0` and `-buffering full` or `line`. In beta 29 the event loop sent
  it. A script that waits for an answer needs a `flush` first, as in Tcl.
- **The memory limit of a child counts more.** `interp limit CHILD memory` now
  counts the text of a result and the WebAssembly modules of the child. A child
  that was close to its limit can reach it now.
- **A safe child has at most 64 open descriptors**, together with its own
  children.
- **`ztcl run` and `ztcl test` stop at a symbolic link** in a path of the
  project, and at a `main` outside of its folder.
- **`--mem 64M` means 64 times 1,048,576 bytes.** The options for memory read
  K, M, and G as units of 1,024.
- **The first folder of `auto_path` wins** for a package that is in two folders,
  as in Tcl.
- **A new socket writes CR LF, as in Tcl.** A program that needs LF sets
  `-translation lf` or `binary`.
- **`2>@1` must be the last word of `exec`, as in Tcl.** `exec prog 2>@1 < file`
  is an error now, and `exec prog < file 2>@1` is right.
- **`clock scan` with no `-format` reads a date by the rules of Tcl 9.1.** Some
  short texts, such as `T03:04`, are an error now. Give a `-format` for a text
  that always has the same form.
- **On Windows, `exec` looks in the folders of Windows before `PATH`**, as in
  Tcl. With WSL, `exec bash` starts the `bash.exe` of Windows, and no longer the
  one of Git. Use the full path for another one.

### Safety

- **A child interpreter over its limit no longer stops the program around it.**
  A timer or a channel handler of the child that met its limit could end the
  event loop of the parent. One large command could end the whole program.
- **A time limit ends a wait** of a socket or a pipe, and no server can hold a
  TLS channel in a read or an `http` request past its `-timeout`. Two waits
  still go on: `exec` waits for its programs, and on Windows a write to a pipe
  can wait. Give `exec` to no script that you do not trust.
- **The compute limit counts all the work of WebAssembly.** A long loop body
  counted as one unit, so the limit came far too late.
- **A model server can no longer run Tcl code in a program that uses
  `ztcl::agent` or `ztcl::code`.** Update now if you use one of them. Until
  then, connect only to a server that you trust, over `https` or on your own
  computer.
- **`interp cancel` and `thread::cancel -unwind` stop a script in a child**
  interpreter too, as in Tcl.
- **A child interpreter that is deleted while it is in use** no longer crashes
  the program. A script in a child could cause that on purpose, so update if you
  run scripts of other people.
- **`gets` on a UTF-16 channel** no longer crashes the program when a line end
  arrives in two parts. Update if you read UTF-16 from files or connections of
  others.
- **A thread keeps the settings of `exec` of its creator**: the list of allowed
  programs, the time limit, and the environment.
- **Damaged fonts, PDF, PNG, and JPEG files** give an error, and no longer keep
  a program busy.

### New

- **`ztcl vet` finds mistakes in Tcl code and runs none of it**: commands that
  do not exist, wrong counts of arguments, and variables that are never set.
- **`ztcl lsp` completes commands, options, and variables**, shows the syntax of
  a command, and gives the findings of `ztcl vet` while you type.
- **`ztcl serve` answers HTTP requests with a Tcl proc.**
- **`ztcl doc` shows the full pages** of commands and modules in the terminal.
- **New modules:** `ztcl::fetch` for downloads with a check, `ztcl::uri`,
  `ztcl::highlight`, `ztcl::lineedit`, `ztcl::keys`, and `ztcl::service` for
  systemd.
- **`ztcl::typeset` and `ztcl::pdf`** take fonts with CFF outlines, write
  PDF/A-2b, and set margins with kerning. A book as EPUB can carry its fonts.

### Smaller and faster

- **`ztcl build --strip` leaves out what a program does not use.** Without
  its unused modules, "Hello world" went from 6.8 MB to 3.3 MB, and without the
  object system, the time zones, and the encodings to 2.27 MB.
- **Arithmetic on long integers is faster**: an addition of 3,000 digits takes
  0.6 microseconds, from 75.
- **`read CHANNEL COUNT` and a `regexp` for a long run**, such as a hash in a
  text, take a small part of the time. A loop with `lset` is about twice as fast
  in the second tier of the JIT.
- **Programs that run for a long time keep less memory**: deleted commands and
  names, ended coroutines, short parts of long strings, and `zlib` streams give
  it back.
- **Slow DNS lookups of one interpreter no longer stop the others.**

### Closer to Tcl

- Many results in channels, `expr`, `lsearch`, `lsort`, `clock`, and error codes
  are now those of Tcl 9.1. `clock add` was an hour off at some changes to summer
  time, and `clock scan` when the text named a zone.
- **Python gets `bytes`** for a byte array of Tcl.
- **`http` passes the tests of Tcl for persistent connections.**
- **`coroutine` works on an Intel Mac.**

### Android, iPhone, Windows, and macOS

- **An app on Android finds names on the network**, and an app for x86-64
  Android no longer ends at its first `open`.
- **An alarm on Android has the volume of alarms.**
- **An app on an iPhone or iPad** that prints with `std.debug.print` of Zig no
  longer ends there.
- **`close CHAN read` on a socket** no longer loses output on Windows and macOS.
- **File paths, `env`, and children with a heap of their own** on Windows are
  as in Tcl.

The folder `changes/1.0.0-beta.30/` has each change.

## v1.0.0-beta.29 (2026-12-24)

This release moves ztcl closer to Tcl. The network commands and the modules
hold up under load and low memory, and scripts written for Tcl 8.6 and 9.1 run
with fewer surprises. A few changes alter how a program that worked in beta 28
behaves: update now and read the next section if you read a reply right after a
write, depend on the order of channel events, or pass an integer of more than
64 bits.

### Look at these in your own program

- **A script that writes to a pipe or a socket and then reads the reply needs
  `flush` or `-buffering line`**, as Tcl requires. Without it the write can sit
  in the buffer while the read waits.
- **Channel events run in Tcl's order.** A channel ready for both `readable`
  and `writable` runs the handler added last first, and channel handlers run
  before timers that are due. A script that leaned on the old order can behave
  differently.
- **An integer of more than 64 bits is an error.** `string repeat a
  0xffffffffffffffff` gives `integer value too large to represent` in place of
  a count of -1.
- **`open FILE w 0600` reads the mode as octal now.** In beta 28 such a file
  got mode 0110, so the program could not read its own file. A file that beta
  28 made this way keeps the wrong mode: delete it, or set the mode once.

### Closer to Tcl

- **TclOO matches Tcl.** A program that uses TclOO with mixins, filters, and
  destructors now runs as in Tcl 8.6 and 9.1; the changelog lists the fixes.
- **Integers and indexes follow Tcl.** In Tcl 8.6 mode, counts such as `string
  repeat` and `lrepeat` are a 32-bit C int, as in Tcl. `double()` of a huge
  integer is `Inf`.
- **Names and procs read as in tclsh.** A final `args` with a default value
  collects the rest of the words, a name with extra colons such as `::a::::b`
  resolves to `::a::b`, `info args` and `info body` work on a proc with an
  execution trace, and a variable from `variable x` stays with its namespace.
- **Channels and events match Tcl.** `fcopy` marks its channels busy while it
  runs, and the write method of a `chan create` handler can write to its own
  channel without losing or doubling bytes.
- **Coroutines match Tcl.** A `yield` inside a call into a child interpreter
  or inside a channel handler gives `cannot yield: C stack busy`. A coroutine
  that deletes its own command ends at its next `yield` and runs its unset
  traces.
- **`file attributes -permissions` reads the set-user-ID and sticky letters**,
  as in Tcl.
- **`zlib` has Tcl's options and error messages**, including `-buffersize`
  for `zlib gunzip` and the per-mode options of `zlib stream` and `zlib push`.

### HTTP

- **An `https` request through a proxy stays private from the proxy.**
  `http::geturl` asks the proxy for a `CONNECT` tunnel and runs TLS with the
  server inside it, so the proxy no longer sees the request. The certificate
  check uses the server's name.
- **A `-keepalive` request is never lost.** When a server closed a persistent
  socket with requests waiting, one request could hang until its `-timeout`,
  or for ever without one. Requests now keep their turn in order, a failed
  request ends the ones behind it with `eof` as Tcl's manual says, and
  `http::init` closes sockets that no request uses.
- **`http` rejects a malformed reply.** A bad `Content-Length`, a bad chunk
  size, or headers with no end now end the request with a clear error in place
  of feeding framing into the body or filling memory. A header line has a
  limit of 65,536 bytes, and all headers of one request a limit of 1 MiB. A
  reply that ends too soon reports `eof` or `error` in place of `ok`, so a
  script no longer treats a partial download as the whole file.
- **Callbacks and headers behave.** `http::reset` and `unset` of a token work
  inside `-progress` and `-handler`, a `-command` runs after a refused
  connection, `-headers {Host NAME}` sends one `Host` header, and a URL path
  may hold a letter outside ASCII, as in Tcl.

### WebSocket

- **`ztcl::websocket` follows RFC 6455.** A bad UTF-8 message or close reason
  closes with code 1007, and an oversized control frame, a reserved bit, or a
  stray message inside a fragment closes with code 1002. The receive queue has
  a limit, so a peer can no longer fill memory, and `-onmessage` gets no
  message after `close`. A silent client no longer holds a `vwait`, and the
  handshake has a line and header-count limit.

### Windows and platforms

- **Drive paths and globbing on Windows match tclsh.** A root holds the drive
  of its real folder, `glob` reads a drive letter and a dot-first name as
  tclsh does, `platform::generic` names the system from `tcl_platform(os)`,
  and zipfs reads a backslash as a separator. `clock format -locale system`
  reads the date and time formats from the Control Panel.
- **A command pipe on Windows writes CRLF**, as in Tcl, so `open |cmd` gives
  the same bytes as tclsh.

### Speed

- **Several commands no longer slow down on large input.** `array unset` with
  a pattern on an array with an unset trace, a loop of `binary scan` over one
  long string in Tcl 9.1 mode, and the teardown of deeply nested objects now
  grow with the size of the work rather than with its square or cube. `info
  commands` for a single name is one lookup in place of a scan of every
  command.

### Reliability

- **Modules error in place of crashing when memory runs out.** `ztcl::pdf`,
  `ztcl::speech`, `ztcl::wasm`, sqlite, and the thread commands now report an
  error and stay usable when an allocation fails, where before a script could
  end the program.
- **Fix wrong values from the JIT for linked variables.** On x86-64, a loop
  that read a variable linked by `upvar`, `global`, `variable`, or `namespace
  upvar` could give a wrong value. `math::bigfloat` of tcllib hit this at its
  first square root. `--no-jit` was correct; the JIT now matches it.
- **A memory limit counts only what a child still holds.** `interp limit
  memory` could stop a child for a large value it had already dropped. It now
  counts the live data.
- **WebAssembly frees large values next to a big dict or array.** A page that
  ran for a long time could use more and more memory, because a hash of a key
  looked like the address of a large string and kept it alive.
- **`socket -server` accepts one connection per event, as Tcl does.** A single
  `vwait` no longer runs the accept script for several clients at once, and a
  busy port no longer holds back timers and other channels.

### Smaller changes

- **The install page gives the newest release.** Its Linux command had pointed
  at an old build.
- **`ztcl --allow` suggests the right name** for a typo such as `files` or a
  word such as `network`, and a missing script file reports "no such file or
  directory".

Each change has its own file in [changes/1.0.0-beta.29](https://github.com/beetlebugorg/ztcl/tree/main/changes/1.0.0-beta.29).


## v1.0.0-beta.28 (2026-12-23)

This release corrects security faults in `http`, `--read-only` on macOS, and `interp create -capabilities`, and wrong results of `sqrt` and of comparisons with large integers in hot loops. It has fewer crashes and results closer to Tcl 9.1. `ztcl::dns resolve` is new.

### Security

- **An event that deletes its interpreter** (#2597): a script of the event loop, the callback of `fcopy`, or a channel handler that deleted its own child interpreter could use freed memory, or gave a background error of the deleted interpreter, since 1.0.0-beta.1. A child with channels, events, and an alias that deletes it, such as `exit`, could crash the program. The loop now goes on, as in Tcl.
- **`fcopy` of a file onto itself could write past a buffer** (#2597). `fcopy $f $f` moved the place in the read buffer past its end, and a script could crash the program with one line. The releases 1.0.0-beta.21 to 1.0.0-beta.27 can crash. With `-size`, or with a small file, the copy now gives the count and the file of Tcl. With no `-size`, the count for a larger file depends on the size of the buffer and can differ from Tcl. A handler of `chan create` or `chan push` that starts an `fcopy` of a channel that a copy uses gets the error of Tcl. With an older release, do not give `fcopy` one channel as the input and the output.
- **`http::geturl` could send the credentials of one proxy to another proxy** (#2599). A request selects its proxy at once, but it read `-proxyauth` only when it went out, after the connection or after its wait for a socket of `-keepalive 1`. After an `http::config` for another proxy in that time, the first proxy got the credentials of the second one. A request now keeps the `-proxyauth` of its start. The releases v1.0.0-beta.18 to v1.0.0-beta.27 have the fault, at the level 9.1, which is the default. With such a release, change `-proxyauth` only when no request runs, or give each request its own `Proxy-Authorization` header in `-headers`.
- **`http::geturl` could send header lines, or a whole request, that came from a URL** (#2599). With a proxy, a line end in the host of a URL went into the request. The names of `-headers`, `-method`, `-protocol`, `-type`, the path with `-strict 0`, and `-useragent`, `-accept`, and `-proxyauth` of `http::config` had the same fault. A control character or a space in the host, the path, `-method`, or `-protocol` is now an error, and so is a control character in a header name. A value loses its control characters. As in Tcl, a space inside a header name is sent as a hyphen, and white space at its ends goes. Tcl sends a space in the path with `-strict 0`, and ztcl refuses it. The releases v1.0.0-beta.1 to v1.0.0-beta.27 have the fault. With such a release, refuse a URL from another program when `regexp {[\x00-\x20\x7f]} $url` gives 1, and give no such text to the options.
- **`http_get` of the package `http` 1.0 could send header lines that came from a URL** (#2599). A line end in the path went into the request, with no proxy too. The names of `-headers`, and `-accept` and `-useragent` of `http_config`, had the same fault. At the Tcl 8.6 level a character such as U+010A, whose low byte is a line end, did the same. A control character, a space, or a character above U+00FF in the URL is now an error, and so is a control character or a character above U+00FF in a header name. The releases v1.0.0-beta.1 to v1.0.0-beta.27 have the fault. With such a release, refuse a URL from another program when `regexp {[\x00-\x20\x7f]|[^\x00-\xff]} $url` gives 1.
- **`http::geturl` with `-keepalive 1` could send an `https` request with no TLS** (#2599). It used the open socket of an `http` request to the same address, so the request could be read on the network. The address is the host and the port of the URL, or the proxy when `http::config` sets one. With a proxy, each `https` request after an `http` request had the fault. Each protocol now has its own sockets. The releases v1.0.0-beta.1 to v1.0.0-beta.27 have the fault, only with `-keepalive 1`. With such a release, use `-keepalive 0`, the default.
- **A read-only folder on macOS keeps the attributes of its files** (#2599). `file attributes` with `-readonly`, `-creator`, `-type`, `-hidden`, or `-rsrclength` changed a file of a `--read-only` folder, and `-rsrclength 0` deleted its resource fork. Each one now gives `permission denied`. The releases 1.0.0-beta.18 to 1.0.0-beta.27 have the fault. With such a release on macOS, give an untrusted script a copy of the folder.
- **A child of `interp create -capabilities LIST` could load a C package that LIST did not allow** (#2601). It got the `load` of its parent, also with an empty list, and a C package has the full power of the user account. This concerns libztcl and a build with `-Dcext`, when the parent has the capability `cext` and the child has `-capabilities` and no `-safe`, since 1.0.0-beta.26. The `ztcl` program of a release has no loader of C packages. The child now needs `cext` in LIST. Until you update, create such a child with `-safe`.

### Core

- **A value that is too large no longer ends the program** (#2616): the string of a list of `lseq` with more than 16,777,216 items ended the program, also from a child interpreter and inside `catch`. It is an error now, `max length of a Tcl list exceeded`, and a script can catch it. Each other command that finds a value too large gives such an error too, `not enough memory`.
- **`ztcl --tclsh` tells when the memory ran out** (#2616): it wrote nothing and gave the exit code 0. Now it writes `out of memory` and gives 1.
- **A call that finds no memory for its frame leaves the recursion depth as it was** (#2613). In a script at its memory limit, the depth stayed one too high after an unset trace of a local failed in this way, so a later deep recursion ended one level too early. A build with safety checks stopped with an assert at the next `catch`.
- **`Interp.reset` keeps the current folder and frees the templates (#1700).** The reset kept the path of the current folder in memory that it freed, so `interp create` crashed in `ztcl_eval` after a `ztcl_run` in a server with the capabilities `file` and `interp`. The paths of the root and of the read-only folders had the same error. The reset also leaked the templates of `ztcl::template`.
- **`Tcl_TransferResult` in libztcl**: with `TCL_ERROR` it moves the error code and the error info to the other interpreter, as in Tcl (#2407).
- **`sqrt` and the arithmetic of doubles in tier 1** (#2528). Tier 1 of the JIT computes `sqrt`, and `+`, `-`, `*`, and `/` of two values of which one is a double, with no call on x86-64. A loop of 10,000,000 passes of `expr {$result + sqrt($i)}` with tier 2 off goes from 397 ms to 74 ms in a proc, where the interpreter takes 271 ms, and from 515 ms to 383 ms at the top level, where the interpreter takes 399 ms. The other functions of `expr` with one argument read a number with no copy of the whole value, on each platform: a loop of `floor($i)` goes from 343 ms to 189 ms in tier 1.
- **TclOS entropy:** `rng.hostFill` of `src/uk/pi/rng.zig` gives the hardware RNG of the board to `Interp.hosts.random`, for `ztcl::crypto random`. On a board whose RNG gives no word, the command is an error.
- **`interp share` and `interp transfer` pass each kind of channel to a child with a heap of its own.** Before, a child of an embedder that calls `ztcl_set_child_heap` could share no channel. The handler of `chan create` or `chan push` runs in the interpreter that made it.
- **A background `fcopy` goes on after `interp transfer` of one of its channels.** Before, it stopped, and the rest of the data was not copied.
- **A server socket accepts connections after `interp transfer`.** The interpreter that made the server runs the accept script, whichever interpreter holds the channel, as in Tcl. Before, no interpreter accepted after a transfer.
- **A channel has one name in a tree of interpreters.** The interpreters of a tree number their channels with one count, so a child and its parent have no two channels with the name `sock0`. Before, `interp transfer` and `interp share` could replace a channel of the target with no error. A share or a transfer onto the name of another channel is now an error.
- **`ztcl::speech`: the end of an interpreter frees its models and streams** with no `close`. Before, a model that a script did not close kept its memory after `Interp.deinit`. The commands of `ztcl_register` of the C API are freed in the same way (#2583).
- **`floor` and `ceil` of a large integer** round down and up, as in tclsh (#2586). Before, an integer that a double cannot hold gave the nearest double: `floor(10**320)` was `Inf`, and is now `1.7976931348623157e+308`.
- **An `interp create` or a `ztcl::speech` stream that runs out of memory leaves no freed data in use** (#2597).
- **A failed allocation in the table of the commands leaves no empty entry:** when the memory ended while `interp create` or `proc` added a command, the table kept an entry with no command, since 1.0.0-beta.22 (#2597, #2613). No release has a crash from it: the code that read the entry at the end of an interpreter is new in this release.
- **A timer of a command value can delete its interpreter** (#2597): the end of the timer read memory that was free.
- **`tsv::lpop` and `tsv::lpush` run no script for their index** (#2597): a procedure `::lindex` that changed the shared array made them use memory that was free. An index that is not valid is now an error.
- **`ztcl::dns resolve ?-type A|AAAA? ?-timeout MS? ?-command PREFIX? NAME`** (#2598) gives the addresses of a host name with no connection, on Linux, macOS, and Windows. It needs the capability `socket`. The new rules `dns:NAME`, `dns:*.SUFFIX`, and `dns:*` of `--net allow=LIST` allow only the lookup of a name: `socket` refuses the name and its addresses as before.
- **The `array` command runs the array traces of an element with no value** (#2599), as in Tcl. `array set` of a scalar in a proc gives `can't array set "v": variable isn't array`.
- **`array unset a pattern` runs the unset traces of each element that it removes** (#2599), and removes the traces of the element. Before, no trace ran.
- **`binary format` with an integer field, and `lsort -integer` at the level 8.6, read a number of more than 64 bits that is a list of one element or a byte array** (#2599), such as `binary format w [list 18446744073709551610]`. Before, a build with safety checks stopped, and the program of 1.0.0-beta.27 gave an error for this example.
- **`const` of a variable that has a value is an error** (#2599), as in Tcl 9.1. Before, it changed the value and made the variable a constant.
- **The end of a coroutine removes each name of its command** (#2599): an import of the command, and a name from `interp hide`, stayed after the end, and a call of one stopped the program. The call now gives the error `invalid command name "NAME"`, as in Tcl.
- **`info exists v` gives 0 for a link `v` to an element of an array that was unset** (#2599), as in Tcl, also after a new array with this element. Before, it gave 1, and `set v` failed.
- **The `delete` traces of a command run before `rename c {}` deletes it** (#2599), as in Tcl. A trace can call the command, and a command that a trace makes with the same name stays.
- **The script of a delete trace finds only the traces of the command that are older than it** (#2599), as in Tcl.
- **`dict set a(x) k v` and the other `dict` commands that write run no read trace when the array `a` is missing** (#2599), as in Tcl.
- **`upvar 0 a(x) v` makes the array `a`** (#2599), as in Tcl. Before, `set a 3` worked after it, and the link then failed.
- **At the level of Tcl 8.6, a link to an array element runs only the traces of the element** (#2599), as in Tcl 8.6. The traces of the whole array ran too, as they do in Tcl 9.1.
- **A variable trace or a command trace with an empty command runs no script** (#2599), as in Tcl. Before, the words of the trace ran as a command, so `trace add variable v read {}` made each read of `v` fail.
- **More errors have the `-errorcode` of Tcl** (#2599): a write of an array (`TCL WRITE VARNAME`), the nesting limits (`TCL LIMIT STACK`), `namespace import`, `forget`, and `export`, the map of an ensemble, and a `yield` that cannot suspend. They had `NONE`. `namespace import a` gives the message of Tcl for a pattern with no namespace.
- **An execution trace that ends with a code other than ok gives this code to the caller of the command** (#2599), as in Tcl. The codes `break`, `continue`, and `return` were dropped, and an error lost its `-errorcode`. An `enter` trace that deletes the command gives the error of an unknown command. A `leave` trace after another one gets the result of the first script.
- **A read trace that fails gives `incr`, `lappend`, `dict set`, and the other `dict` commands that write no value to start from** (#2599), as in Tcl. Before, the command failed. `lappend a(x) 1` in a proc runs no read trace, as for a scalar.
- **`Tcl_ObjPrintf` and `Tcl_Format` of C packages follow Tcl** (#2599): the Tcl 9 API has `%p`, `%a`, `%A`, and the sizes `z`, `t`, `j`, `q`, `I`, and `L`, so the text of `TCL_SIZE_MODIFIER` works. An integer of more than 64 bits prints with all its digits, and an error sets the error code.
- **A forward of TclOO that reaches itself is an error** (#2599): `forward k my k` used the full native stack and stopped the program. It now gives the error `too many nested evaluations (infinite loop?)`, as in Tcl. A coroutine that waits in a script of `eval` no longer adds a level to the recursion limit of the script that made it.
- **`incr a(x)` of a scalar `a` gives `can't read "a(x)": variable isn't array`** (#2599), as in Tcl. A read trace of `incr a(x)` finds the array `a`.
- **`info exists` runs the read traces of the variable** (#2599), as in Tcl. A read trace can make a variable at its first use, and `info exists` gave 0 for such a variable.
- **`lappend v {*}$items` in a proc runs the read traces of `v`** (#2599), as in Tcl. Before, only the first run of the proc did so.
- **`lappend v x` in the script of a `catch` in a proc runs no read trace at each call** (#2599). Before, it ran one from the second call.
- **No `leavestep` trace runs for a command that its own call deletes** (#2599), as in Tcl.
- **The `-command` of `interp limit` does not run in itself** (#2599). A callback that ran a command in the child over its limit started the callback again, many levels deep. The command now fails with `command count limit exceeded`, as in Tcl.
- **The `array` command with a link to an element runs the array traces of the element** (#2599), as in Tcl.
- **`lsearch` with an empty list for `-index`** (#2599): `lsearch -stride 2 -index {} {a b} a` stopped the program. An empty list is now the same as no `-index`, as in Tcl, so `-subindices` with it is an error.
- **`unset` of a missing element with a trace or a link runs the unset traces of its array** (#2599), as in Tcl.
- **The end of a proc runs each unset trace of its variables** (#2599): also those of an array element, and those of a variable with no value, as in Tcl.
- **`read` with a count ends at a character that the input cuts** (#2599): on a channel with `-blocking 0` and an encoding such as `unicode` or `shiftjis`, `read` ran until the memory limit when the last character had only its first bytes. It now gives the text before the character, and the next `read` continues with it.
- **The class `[[:ascii:]]` is in regular expressions** (#2599). It was an error.
- **A back reference of `regexp -nocase` matches a lowercase form with more bytes in UTF-8** (#2599), as in Tcl: U+2C65 for U+023A and U+2C66 for U+023E.
- **`regexp` with a back reference needs no cubic time** (#2599): `{(\w+)\s+\1}` on 4,000 characters with no match took more than 60 seconds. It now needs less than 10 milliseconds.
- **A back reference in a lookahead, or to a group with the count `{0}`, is an error in `regexp`** (#2599), as in Tcl.
- **`[[:blank:]]` is a space or a tab in `regexp`, and `[[:print:]]` has each space character outside ASCII** (#2599), as in Tcl.
- **The bound `{m,m}` of a regular expression has its own preference** (#2599), as in Tcl: `regexp -inline {(?:a+){1,1}?b+?} abbb` gives `ab`. It gave `abbb`.
- **A bound of a basic regular expression can leave out its first number** (#2599): `{(?b)a\{,2\}}` matches up to two `a`. It was an error.
- **A class such as `\d` or `[:digit:]` in a bracket cannot start a range** (#2599): `{[\d-z]}` is an error, as in Tcl. It matched `-` and `z`.
- **The compile of a large regular expression costs compute units** (#2599): the compute limit now stops a pattern with many large ranges for `-nocase`, or with large bounds in each other. A usual pattern costs what it did.
- **An empty branch or an empty group is valid after `(?e)`** (#2599): `regexp {(?e)a|} x` gives 1. It was an error.
- **A backslash before a letter or a digit that is not ASCII is an error in `regexp`** (#2599), as in Tcl.
- **`regexp` leaves the group of an alternative that did not match empty** (#2599): `regexp -inline {(a|b)*|.*} abc` gives `abc {}`. It gave `abc b`.
- **A group with the count `{0}` is unset in `regexp`** (#2599): `regexp -indices {x(){0}y} xy` gives `-1 -1` for the group. It gave `1 0`.
- **`\x` in a regular expression reads at most two digits at level 9.1 too** (#2599): `{\x61c}` matches `ac`. It read each hex digit.
- **A bracket of `regexp` with many separate characters needs no read of the whole list for each character of the text** (#2599). The engine now has the list in order. A bracket of 20,000 characters above U+00FF on a text of 10,000 characters took 0.8 seconds in a debug build, for a few compute units.
- **A group with a quantifier such as `+` or `{2,}` has the text that Tcl gives it** (#2599): `regexp -inline {(a+)+} aa` gives `aa a`. It gave `aa aa`, and `{(a+)+\1b}` did not find the leftmost match.
- **`[[:upper:]]` and `[[:lower:]]` are `[[:alnum:]]` with `regexp -nocase`** (#2599), as in Tcl. They matched only letters.
- **`regexp -nocase` matches the titlecase form of a character** (#2599), such as U+01C5 for U+01C4, and a form with more bytes in UTF-8, such as U+1E9E for U+00DF.
- **`regexp` and `regsub` need the whole name of an option** (#2599), as in Tcl. Only a prefix of `-nocase` of `regexp`, such as `-noc`, is still valid, because the compiled `regexp` of Tcl accepts it.
- **The body of a quantifier gives the length of each pass in `regexp`** (#2599), as in Tcl: `regexp -inline {^(a+)*?$} aaa` gives `aaa aaa`. It gave `aaa a`, because the passes followed the quantifier.
- **`switch -regexp -indexvar` counts characters** (#2599). It gave the offsets of the UTF-8 bytes, so each index after a character such as `é` was too large.
- **A safe interpreter can have `::` in its name** (#2599), such as `safe::interpCreate foo::bar`. Its state is now in the variable that Tcl uses, `::safe::Sfoo@Nbar`, and not in a namespace that does not exist.
- **`clock` and `timerate` give an error for a number out of range** (#2599). `clock add`, `clock scan`, `clock format`, the rules of a time zone, and `timerate` took some large numbers past the range of 64 bits. The program of a release then gave a wrong result with no error: in 1.0.0-beta.27, `clock add 0 9223372036854775807 days -gmt 1` gives -86400. A build with safety checks stopped. A time past the range now gives `integer value too large to represent`, and `timerate` takes the longest time. At the level 8.6, `clock format` still takes each number of 64 bits. Its date for a time billions of years away is the real one, where Tcl 8.6 gives a smaller year.
- **`interp create` below a child over its memory limit is an error** (#2599). It gives `memory limit exceeded`. Before, it ended the host program.
- **The compute limit stops a channel handler with no command** (#2599). Each run of a `fileevent` handler now uses one compute unit, so a script such as a space on a ready channel no longer runs forever.
- **`interp invokehidden` no longer writes to a freed child** (#2599). A hidden command that deleted its own child left a write into the freed memory of that child.
- **Calls back and forth between a parent and a child count each level once** (#2599). The count doubled at each call back, so 8 levels gave `too many nested evaluations`, and a high recursion limit ended the host program.
- **The compute limit stops `time` and `timerate` with an empty script** (#2599). Each run of the script now uses one compute unit, as each pass of `while` does.
- **The step traces of a command that deletes itself end at the delete** (#2599), as in Tcl, and not at the end of the call.
- **The `enterstep` and `leavestep` traces run for the target of an alias and for the command of a built-in ensemble** (#2599), as in Tcl: `string length abc` also gives a step of `::tcl::string::length abc`.
- **A tail call runs after the `leave` traces of the proc that schedules it** (#2599), as in Tcl. The traces get the code 0 and an empty result, and the step traces of the proc do not watch the new command. Before, the traces ran after the tail call, with its result.
- **A trace of an array that adds a trace of the element runs it for the same event** (#2599), as in Tcl.
- **The error of a trace names the link that the command used** (#2599): `can't set "v": ...` for a link `v` to `a(x)`, as in Tcl.
- **A running trace blocks only itself** (#2599), as in Tcl. While an `enter` or `leave` trace of a command ran, the other traces of the command did not run. A trace that an earlier trace removed still ran when another one had the same words, or when it was a `rename` or `delete` trace.
- **`trace add variable`, `upvar`, and `namespace upvar` fail for a variable of a namespace that does not exist** (#2599), with the error and the `-errorcode` of Tcl. Before, they made a variable that no command could find.
- **A trace that unsets its element and sets it again gives the new value** (#2599), as in Tcl. Before, a read failed and a write gave an empty string.
- **A trace of an element that unsets another element of the array keeps the value** (#2599). Before, the read of `a(x)` failed, and `lappend a(x) 1` gave the empty string.
- **`upvar` to a local name with `::` makes a variable of the namespace** (#2599), as in Tcl. Before, the link was a local with that name, which ended with the proc. A link of such a variable to a local of a proc is an error. The errors of `upvar` have the `-errorcode` of Tcl, and a name with `::` counts from the namespace of the level.
- **A variable trace that ends with a code other than ok fails the read or the write** (#2599), as in Tcl: `break`, `continue`, `return`, and the other codes were ignored. The error has the `-errorcode` of Tcl, `TCL READ VARNAME` or `TCL WRITE VARNAME`, and the error of an `array` trace has the error trace of its script.
- **The result of a write is the value after the write traces** (#2599), as in Tcl. `set`, `incr`, `append`, and `lappend` gave the value from before the traces when a trace removed itself. `lset`, `ledit`, and `dict set`, `unset`, `incr`, `append`, and `lappend` gave it with each write trace.
- **`yield` in the script of a trace fails with `cannot yield: C stack busy`** (#2599), as in Tcl. Before, it stopped the coroutine in the trace, and a later use of the traced variable could read freed memory.
- **A child of `interp create -safe -capabilities LIST` had `clock` with no `clock` in LIST** (#2601), since 1.0.0-beta.26, so an empty list did not keep the time from a sandbox.
- The download page and the docs build name 1.0.0-beta.27.

### Compatibility

- **Terminal options of Tcl 9.1** (#354): at the level 9.1, which is the default, `fconfigure` of a terminal has `-inputmode` (`normal`, `password`, `raw`, or `reset`), `-winsize`, and `-closemode` (`default`, `discard`, or `drain`), as TIP 160 has them. `stdin`, `stdout`, and `stderr` have them when they are a terminal, with the options of a serial port such as `-mode`. The close of the channel, the end of the program, and an error of the script put the first settings of the terminal back, also when more than one channel or a child interpreter changed them. The list of the options of a terminal has `-translation` before them, as in tclsh 9.1.
- **Channels that change under a command** (#2597): a handler of `chan create` or `chan push` can read, write, or close the channel that calls it, and can open channels at the end of its interpreter. Before, such a handler could give wrong bytes, close the file of another channel, or stop the program. A close takes the channel out of the table first, so its handler gets the error `can not find channel named`, as in Tcl. A channel that `thread::transfer` or `thread::detach` moves keeps its encoding after the end of the first thread, and a UDP socket keeps its state. A second `fcopy` of a channel in a background `fcopy` gives the error `channel "NAME" is busy`, and `thread::detach` and `thread::transfer` give `channel is shared`. A read or a write of such a channel gives no error yet (#2606). A `flush` inside the write method of a channel still writes bytes two times; 1.0.0-beta.29 corrects it.
- **`binary encode` and `binary decode` do not cut a character above U+00FF** (#2599): they used its low byte with no error. `binary encode uuencode` gives an error for a `-wrapchar` that a decoder reads as data.
- **`format` gives the values and the errors of Tcl** (#2599): `%e` and `%g` round by the exact value of the double, so `format %.2e 1.125` is `1.12e+00`. A precision above 300 gives all its digits, up to 268,435,456, and uses compute units. The flags of `%+llx` and `%-05s`, `%p` of 0, and the 0 of `%#o` are right, and Tcl 9.1 has `%a`, `%A`, and the sizes `I`, `I32`, and `I64`. A NaN, a second size as in `%hhd`, and a `%c` outside 32 bits are errors, and each error has its error code.
- **A backslash in a bracket of a glob pattern is a plain character** (#2599), as in Tcl. `string match {[a\]]} a` is now 0. It applies to each command with a glob pattern, such as `lsearch -glob` and `switch -glob`. After a member matches, the first `]` closes the bracket.
- **`scan` gives the values and the errors of Tcl** (#2599): `%[...]` matches characters in place of bytes, and white space is the white space of Unicode. In Tcl 9.1 an integer out of the range becomes the largest or the smallest one, with the right sign, and `scan -1 %u` is 18446744073709551615. `scan 0x %x` is 0, `scan -0 %f` is 0.0, and the result of an input that ends too early follows Tcl. A wrong size such as `%hhd` or `%ls` is an error, and each error has its error code.
- **Small faults of `string`** (#2599): `string toupper abc -1` changes the first character, also for `tolower` and `totitle`. `string is -failindex` gives the right index for a dict with a character above U+007F, and for the numbers of Tcl 9.1 such as `1_000x`. `string first`, `string last`, and `string range` give the error of a bad index.

### JIT

- **Double arithmetic in the JIT counts the compute units of the interpreter** (#2528). On x86-64, tier 1 counted some units two times when a command followed `+`, `-`, `*`, or `/` of a double in the same expression.
- **`abs(0)` allocates no memory** (#2599). The interpreter and the first tier made the text of the 0, and the second tier did not, so a memory limit could stop one and not the other.
- **A hot loop can compare a double with a literal integer above 2^53** (#2599), such as `$x < 9007199254740993`. Before, tier 2 of the JIT compiled the loop wrong. The programs of the releases 1.0.0-beta.22 to 1.0.0-beta.27 could give a wrong answer with no error, and a build with safety checks stopped. With such a release, run with `--no-jit-tier2`.
- **`sqrt` of a negative variable in a hot loop fails as in Tcl** (#2599). Before, tier 2 of the JIT could give the root of an old value with no error. The releases 1.0.0-beta.4 to 1.0.0-beta.27 have the fault. With such a release, run with `--no-jit-tier2`.

### Modules

- **Added:** `ztcl::typeset epub` and `ztcl::typeset html` (#1563) write the chapters of `book` as an EPUB 3 archive, with one XHTML file for each chapter, the navigation document, the package file, and the figures, or as one XHTML document. epubcheck 5.1.0 finds no error in the archive. Fonts are not in the archive yet.
- **Added:** `ztcl::typeset` hyphenates Danish, French, Italian, Portuguese, and Spanish (#1565). `-lang` of `hyphenate`, `break`, and `justify` takes `da`, `es`, `fr`, `it`, and `pt` as well as `en-us`. The new option `-patterns` takes the patterns of any other language, and `examples/typeset/hyphenation/` has the files of German, Dutch, and Norwegian. A word may have the letters of U+00C0 to U+017F, such as `ä` and `ø`.
- **Fixed:** the lists `-allow` and `-deny` of a guest of `ztcl::vm` refuse a rule of `in:` (#2542). The list took it as a rule for connections out. The network policy of the interpreter still refused each address that it does not allow.
- **A script of a stream of `ztcl::speech` can close the stream** (#2597): a script of `-partial`, `-final`, or `-end` that closed its own stream read memory that was free.
- **`ztcl::json encode -schema` counts `optional` in its depth limit**: a schema with thousands of nested `optional` schemas crashed the host. It now gives the error `ZT JSON DEPTH` after 512 levels, as `list` and `object` do.
- **`ztcl::pdf open` limits a chain of stream lengths**: a file in which the `/Length` of each stream is the next stream crashed the host. After 8 lengths the reader looks for `endstream`.
- **`ztcl::pdf open` skips a long run of `>` bytes with a loop**: such a run crashed the host.
- **`ztcl::pdf` reads numbers outside their range**: an Indexed color space over a DeviceN space of 5 or more colorants, and very large values of `/N`, `/F`, `/BitsPerComponent`, and `/St`, stopped the host.
- **`ztcl::pdf display` reads a font with an accented glyph that names itself**: the `seac` of a Type 1 or CFF glyph had no depth limit, so such a font crashed the host. The glyph now has no outline.
- **`ztcl::pdf` ends on small files that repeat their parts**: a TrueType glyph of 64 parts in 8 levels, a tint function that names one function 200 times in 8 levels, a number tree or a page tree that names its own nodes, and a file of many strings with no end made `display`, `pageinfo`, `pages`, or `open` run for minutes or without end. Each one has a limit of its total work now, and a function that a file names many times loads once.
- **`zipfs mount` gives an error for a zip64 size that Tcl cannot hold**: a size near 2^64 stopped the host at the mount or at `file stat`.
- **`zlib stream` and `zlib push` keep the dictionary of a decode that runs**: a `-dictionary` that a script gave in the middle of a decompression was used as the size of the first dictionary. A longer one stopped the host, and a shorter one gave wrong bytes.

### Platforms

- **The Linux downloads are a third of their size** (#2585): the `ztcl` program of the Linux archives, the Linux runtimes, and the libraries of the libztcl SDK for Linux have no debug data. The archive for x86-64 is 8.7 MB in place of 25.2 MB, and for arm64 8.0 MB in place of 23.3 MB. The SDK is 6.8 MB in place of 21.8 MB. The debug data is in the `.symbols.tar.gz` archives of the release, and the page Debugging tells how to read a crash report with it.

### Tools

- **A check of the dependencies, the sizes, and the start** (#188): `tools/bloat.tcl` compares the packages and their licenses, the dynamic libraries of each program, the size of each file of a release, and the instructions of the start with the list `ci/bloat.txt`. It fails when one is not in the list or is over its budget.
- **A breakpoint stops one time on a line** (#1246): `ztcl debug --dap` stopped a second time on the line of a command with a nested command, such as `set k [f 1]`, when the outer command ran on the general path. That path runs each command of the top level, and each command when the inline forms are off.
- **The project key `exec_env {PATH HOME}`** lists the variables of the user that a program of `exec` gets in a program of `ztcl build` and in `ztcl run`. A program gets no other variable, as with `--exec-env` of the `ztcl` program. With no key, it gets the array `env`, as before (#1372).
- **Debug builds** (#2599): a Debug build of `ztcl` on a busy Linux or macOS machine no longer stops a script at a few hundred nested calls. The program now sets the size of its stack before the thread of the script starts. Release builds had no such fault.
- **A flag of `ztcl` with a value that is no number says so**: `ztcl --mem 32M app.tcl` ended with the exit code 1 and no output. It now prints `ztcl: --mem needs a whole number: "32M"` and ends with 2, as for an unknown flag.

### Docs

- **`ztcl::pdf` values stay valid after `ztcl::pdf delete`**: the names, the keys, and the typed strings of `get`, `info`, and `status`, and the text of `metadata`, pointed into the memory of the document. A script that used such a value after the delete got other text or a crash. Each value is a copy now.

## v1.0.0-beta.27 (2026-12-22)

Security fixes: a script of an event runs in the interpreter that set it, an alias with a trace goes when its target interpreter goes, and a value of `ztcl.project` cannot add a capability. More of the Tcl C API in libztcl, with its reference; VM guest disks with a GPT; less memory for small child interpreters

### Core

- **A small child interpreter takes pages of 1 KB for blocks of at most 1 KB.** Children share 4 KB blocks of memory cut into four pages, and each page counts for its own child. A child with the Tk library script goes from 293 KB to 188 KB, and an empty safe child that ran a short loop from 100 KB to 52 KB.
- **A child can have a heap of its own.** `ztcl_set_child_heap(h, 1)` (Zig: `Interp.child_own_heap`) gives each later child of `interp create` a heap of its own. Its count of `interp limit memory` then depends only on its own scripts: the garbage of the parent no longer moves the step at which it stops. The parent and its limits still count the bytes of the child. `interp share` and `interp transfer` of a channel between two heaps fail for now.
- **A child with a heap of its own stops at the same step with the JIT and without it.** Its limit of `interp limit memory` counted other memory too, such as the machine code of the JIT and the tables of the compiler, so the JIT could change the step at which the child stopped. The limit now counts the pages of the heap, as it does for a child on the heap of its parent.
- **A `read` of a directory no longer asks for gigabytes of memory.** Some file systems give a directory a length near 2^63, and `read` reserved a buffer for it. With a memory limit, the script got an error of the memory in place of `is a directory`. A length above 1 GiB now reserves nothing, and the buffer grows with the bytes that come (#2570).
- **A channel whose handler is gone fails with "Owner lost".** A script crashed the host when it used a channel of `chan create`, or a channel with a transform of `chan push`, after the interpreter that made it was deleted. Each command that calls the handler now gives the error of Tcl. A transform of `zlib push` works on. An error of a handler that runs in another interpreter now goes to the interpreter that uses the channel.
- **A steadier test of ended coroutines** (#2582): the memory limit of the test leaves room for several strings that old words of the native stack still name, so it no longer fails now and then.
- **An interpreter no longer runs the `fileevent` script of another interpreter.** A channel had one script for each event, which all interpreters that held it shared. A child, also a safe child, could set a script on a channel that its parent shared with it, and the event loop of the parent ran that script in the parent, with the commands of the parent. Each interpreter now has its own scripts on a channel, as in Tcl.
- **A Debug `ztcl` in a small VM guest:** when the thread with the large native stack cannot start, `ztcl` runs on its main thread with the normal native limit, and no longer exits at start.
- **An alias with an execution trace goes when its target interpreter is deleted.** The alias stayed, and the next call of it read freed memory and could crash the host. It is now an invalid command name, as in Tcl. `interp aliases` also lists an alias with a trace.

### Compatibility

- **`Tcl_AllowExceptions` in libztcl**: the next top-level eval gives a break, a continue, or a return as its code, as in Tcl; libztcl gave an error (#2407).
- **Async handlers and `Tcl_InterpActive` in libztcl**: a marked handler of `Tcl_AsyncCreate` runs after an eval of C, as in Tcl, and `Tcl_InterpActive` gives 1 inside a command of a top-level script (#2407).
- **A second `Tcl_CreateChild` of libztcl works**: the collector could free the name of a child while its setup ran, so the call gave NULL (#2407).
- **libztcl has `Tcl_DoWhenIdle` and `Tcl_CancelIdleCall`**: `Tcl_DoOneEvent` with `TCL_IDLE_EVENTS` runs the idle handlers (#2407).
- **libztcl keeps an interpreter that `Tcl_Preserve` holds** until the last `Tcl_Release` after `Tcl_DeleteInterp`, and `Tcl_InterpDeleted` gives 1 in that time, as in Tcl. It freed the interpreter at once (#2407).
- **libztcl appends with `TCL_APPEND_VALUE` and `TCL_LIST_ELEMENT`** in `Tcl_SetVar`, `Tcl_SetVar2`, `Tcl_SetVar2Ex`, and `Tcl_ObjSetVar2`, as Tcl does. It set the variable to the new value (#2407).
- **`Tcl_SetSystemEncoding` in libztcl** sets `encoding system` of the interpreter too, as in Tcl (#2407).
- **libztcl runs more programs of the Tcl 9 headers**: it has `Tcl_CreateChild`, `Tcl_GetChild`, and `Tcl_GetParent`; `Tcl_FindHashEntry` works; and `Tcl_InitStubs` checks the version (#2407).
- **Command tokens and traces in libztcl**: `Tcl_CreateObjTrace` and `Tcl_CreateTrace` with a level of 0 trace each level, as in Tcl, and `Tcl_GetCommandInfoFromToken` gives an `objProc` for a command of the core (#2407).
- At the level 9.1, an error of a directory (EISDIR) says "is a
  directory", in the message and in the error code, as Tcl 9.1 does.
  Tcl 8.6 still says "illegal operation on a directory" (#2570).
- **`file executable` on Windows** (#2575): it gives 1 for a file with the extension `.exe`, `.com`, `.cmd`, or `.bat`, and `file stat` and `glob -types x` agree with it, as in Tcl.
- **`auto_execok` on Windows** (#2576): the path has `/` at the level 8.6 and `\` at the level 9.1, as in Tcl.
- **A `TCL_ARGV_GENFUNC` handler of a C package counts the words it used in the API of Tcl 8.6.** With the API of 8.6, `Tcl_ParseArgsObjv` now takes the return of the handler as the count of the words used, as tclsh 8.6 does. The API of Tcl 9 keeps the count of the words left.

### JIT

- **A stack walk through WebAssembly code on Windows** (#2577): the code of a wasm module has its own unwind info, so a debugger or a Debug build that walks the stack there no longer faults.

### Modules

- **The end of an utterance in a speech stream:** `MODEL stream -end SCRIPT` runs SCRIPT once for each utterance, after its silence, with the text of the whole utterance, and gives no final text before it. An app that talks back starts its answer there (#2566).
- **Byte arrays on the 6502 boards:** `ztcl::board::array NAME SIZE byte` makes an array of 1 byte for each element on the C64, the C128, and the NES, from 0 to 255, so a game can keep the cells of a map or a value for each column of the screen in the 2 KB of NES RAM (#2572).
- **A guest of `ztcl::vm` on macOS finds its root disk at each boot.** ztcl probed the virtio devices of a guest in parallel, so the names `/dev/vda` and `/dev/vdb` could swap, and about one boot in six of `vm-image-v2` stopped with "verity: Hash device is too small". The devices of an image that names its disks `/dev/vdX` now probe in order.
- **The disks of the guest image are GPT disks, named by PARTUUID.** The build of the image (`tools/vm-guest/image.tcl`, `tools-disk.tcl`) puts the squashfs and its dm-verity tree of each disk in one GPT partition with a PARTUUID from its root hash, and the command line names the partition by it, so the guest boots with its disks in any order. The manifest gives the offset of the partition in `partition_offset`. ztcl gives the parallel probe of the virtio devices on macOS only to such an image. `tools/vm-guest/test-disk-order.tcl` boots a release in QEMU with the disks in both orders, in the workflow `VM guest`. The next image is `vm-image-v3`; `vm-image-v1` and `vm-image-v2` stay fetchable.
- **The packages of the guest image (#2574):** BusyBox 1.37.0-r35 in place of r32, which Alpine no longer serves, so the image builds again.

### Docs

- **The Tcl C API reference** (`docs/capi/`): the functions of interpreters, results, values, commands, errors, variables, lists, dicts, channels, the event loop, dynamic strings, hash tables, packages, namespaces, child interpreters, threads, evaluation, expressions, encodings, characters, numbers, formats, the handlers and data of an interpreter, and command tokens and traces, each with an example that runs on Tcl and on libztcl (#2407).
- **The docs build:** when the npm package of the release in `ZTCL_VERSION` is not published yet, the playground takes the latest package on npm, with a warning, and the docs build no longer stops.
- The download page and the docs build name 1.0.0-beta.26.
- The docs build takes ztcl 1.0.0-beta.25 until the npm package of 1.0.0-beta.26 is published.

### Tools

- **`ztcl build --tensor-threads N` and the project key `limits {tensor-threads N}`** set the count of threads of `ztcl::tensor` in a built program, which has 1 by default (#1858).
- `ztcl top` shows the proc of a busy thread in a loop with no call, and
  of an interp that allocates before its next limit check. A request of
  the observe service was lost there (#2578).
- **The plan of a release:** one section says how the owner signs a release on their own machine and what each publish step checks.
- **The docs site:** the pages of the Tcl C API build again: the site shows the marked C examples as they are.
- **The lander commits each change as the owner**: `./dev land` rewrites each commit of a branch in its rebase, also a branch that is already on main, so no commit reaches main with the committer of another machine.
- The lander refuses a commit whose author or committer is not the `identity` of its settings.
- The lander refuses a change that adds a link to an absolute path or out of the tree, such as a link of a cache folder.
- **A value of `ztcl.project` cannot have a line end or a NUL.** Before, a line end in `read_only` or `write` added a line to the manifest of the program, and that line could turn on a capability with no question of `ztcl run`. The writer of the manifest checks for it too. A line end between the elements of a list stays valid.
- **The VM guest workflow:** the step that boots the disks in both orders updates the package index before it installs QEMU, so an old index no longer stops the run.
- **The VM image test:** the test of a changed root disk changes the first byte of the partition, not the protective MBR of the GPT disk of vm-image-v3.
- **Trusted people:** `.github/VOUCHED.td` lists the people whom the owner trusts, in the format of vouch. Work on an issue from a vouched person starts with no approval of the owner. `tools/vouch.tcl` reads and writes the list.

## v1.0.0-beta.26 (2026-12-21)

The proposals of WebAssembly 3.0 in the wasm engine of `ztcl::wasm`, with the spec tests and SIMD in the JIT; `ztcl::csv`; NES cartridges from `ztcl::c64`; smaller child interpreters and one copy of the compiled code for the interps of a process; `clock` and the event loop on by default in the `ztcl` program; `interp limit PATH memory` and `interp create -capabilities`

### Core

- **A steady test of the memory of ended coroutines:** the test of #2412 no longer fails now and then on a loaded host: old words on the native stack can keep one round of coroutines, and the test compares rounds.
- **The channels of ztcl in the WebAssembly library of C packages** (#2445): a build with `-Dcext-wasm=true` now has the channel code of ztcl, the first step to make the channels of a package channels of ztcl there. Behavior does not change: a package still writes to the embedder, and the capability `channels` stays off by default.
- **Faster calls of a command by its words** (#2469): `lsort -command`, `uplevel` and `eval` of a list, and other calls with no call site now find the command in the table of recent names of the interpreter, with the same checks of the epoch and the namespace as a call site. `bench/ideas/calls.tcl` runs 7.6% fewer instructions in the `ztcl` program and 13% fewer in the WebAssembly build.
- **`interp create -capabilities LIST`**: the child gets only the named capabilities of its parent, such as `socket` and `file` but not `exec`. A name that the parent lacks is an error.
- **A child interpreter costs 56 KB less memory outside the heap.** The record of an interpreter shrinks from 64 KB to 9.5 KB: the heap struct of a root is out of the record, and a child, which uses the heap of its root, has none. The caches of fixed size are made at their first use, and the cache of parsed lists apart from the others. A new safe child takes 18 KB in place of 74 KB plus its list cache when it parses a list.
- **One copy of compiled code for the interps of a process:** interps that compile the same proc body keep one copy of its instructions, jump tables, and slot names, freed with its last user. Each interp is still charged for the bytes, so its limits do not depend on other interps. 10 safe children that compile `codetools.tcl` take 10.96 MB in place of 12.21 MB.
- **The rule `in:` of a network policy**: `--net allow=in:192.168.0.0/16:8087` lets the devices of a range connect to a server of the script, with no connection out and no DNS answer in the range, so the guard against DNS rebinding holds.
- **`interp limit PATH memory`**: a parent sets the most bytes of the heap pages that a child and its own children hold, counted for each interpreter, with `-value`, `-command`, and `-granularity` as for the other limits. Past it, the child stops with `memory limit exceeded` and the error code `TCL LIMIT MEMORY`.
- **Exceptions in the wasm engine** (#2547): `ztcl::wasm` reads the exception handling of WebAssembly 3.0: tags (and their imports and exports), the type `exnref`, `try_table` with `catch`, `catch_ref`, `catch_all`, and `catch_all_ref`, `throw`, and `throw_ref`. An exception that no handler catches ends the call with `wasm trap: uncaught exception`. A trap or a Tcl error is never an exception. A module with exceptions runs in the interpreter.
- **Smaller safe children:** the safe children of one interpreter read their common built-in commands from one table, and a change of a command in a child copies it first, so a safe child takes about 16 KB in place of 36 KB.
- **Smaller bytecode**: an instruction takes 12 bytes, down from 16, so a compiled proc takes about 3% less memory. The rare third operand has 16 bits, and a body too long for it compiles with no fused compare.
- **`clock` is on by default**: the `ztcl` program has `clock` and the event loop by default, as tclsh does, and `--deny LIST` turns capabilities off. libztcl, the Zig API, and `ztcl-host.wasm` have `clock` by default, with UTC as the local zone. `Interp.deny`, `ztcl_deny`, and the option `deny` of `web/ztcl.mjs` turn it off, and `ztcl_set_clock_precision` and the option `clockPrecision` round the times to 1 ms for scripts that are not trusted (#2556).
- **`thread::create -caps` is the exact set**: a thread with `-caps {}` has no `clock`, as before `clock` was on by default (#2556).
An embedder can limit the wall time of a wait with `set_wait_limit`: a
`vwait` or `update` past the limit fails with `TCL LIMIT WAIT`.
- **Memory back to the system after interp delete:** the delete of child interpreters starts a collection once they hold a quarter of the heap, and that sweep gives each free page back to the system: a test of 40 safe children goes back to 12.5 MB in place of 16.3 MB.
- The Docs workflow pins Flight Manual to a full commit, as the repo now requires.
- TclOS: after each window of the card, the board checks that the Wi-Fi chip answers; with no answer the board starts again from the card in 15 s, with no hand on it (#2530).
- **No variables left by a deny of clock:** an embedder that turns the capability `clock` off no longer leaves the global variables `c` and `n` in the interpreter.
- **The tests of the audio engine are in their own file**: `src/audio/cmd_test.zig` has the tests of `ztcl::audio` that were at the end of `src/audio/cmd.zig`. Behavior does not change.
- **A run of safe.test no longer crashes in the collector.** A use of the shared code store kept the owner of a deleted child after the heap freed that owner; it now moves to the nearest live owner, as the pages of the child do.
- **Tcl_ParseArgsObjv goes on after a GENFUNC handler:** the parse moves past the words that the handler used, and the handler of `-media` of `testparseargs` gives the count of words left, so indexObj-7.9 to 7.11 of the Tcl 9.1 suite pass again.
- The wasm JIT no longer stops with an integer overflow on a function with loops 3 or more deep, in a Debug or ReleaseSafe build.
- **Tcl_ParseArgv**: a `TCL_ARGV_GENFUNC` handler returns the count of the arguments that are left, as in Tcl, and the parse goes on after the option.
- **The switch tables of the bytecode are in their own file**: `src/vm_switch.zig` has the hash tables of `switch` that were in `src/vm.zig`. Behavior does not change.
- The gate copies the Zig packages of the main checkout into its worktree, so a package with a fetch that differs on the host does not make main red.
- The guard of Claude Code allows a push to main in tile57 and lamplighter, the repos with no lander. Each other rule stays.
- The lander refuses a branch that adds a file with an SPDX line and no copyright line before it, in each repo. Before, only the CI of ztk checked it, after the land.
- The land comment named a release that went out, such as v1.0.0-beta.24 after v1.0.0-beta.25, when a release number had no tag: the next release is now one past the highest tag.
- The lander reads its settings file again when it changes, so a new `next` release name takes effect without a restart.
- **`rand()` is random by default** (#2116): the first `rand()` before any `srand` takes its seed from the entropy of the host in each build, with no capability. The capability `random` stays as a name and does nothing for `rand()`. `ztcl --seed N` fixes the seed, for tests. A recorded run keeps the seed on its tape.
- **A second pin of the WebAssembly spec tests, for the proposals** (#2547): the check `wasm-spec` can run folders of `test/core` of a newer commit of the spec, one for each proposal that the engine has, while the core files stay at their pin. The list is empty for now.
- TclOS: the board has the package `http`, so `http::geturl` fetches an https URL on the board with no files (#2530).
- **Thread values in their own file**: the code that copies values between threads moves from `thread.zig` to `thread_share.zig`, so `thread.zig` stays under 2,000 lines.
The NES has its own module, `ztcl::nes`, with the commands `check`, `build`, `run`, and `boards`. `ztcl::c64` takes only the C64 and C128 boards.
- **A small child interpreter takes pages of 4 KB.** Until a child holds 512 KB, each page of a size class has one 4 KB chunk, or one block above 4 KB, in place of four blocks. An empty safe child goes from 64 KB to 48 KB of heap, and a child with the Tk library script from 313 KB to 289 KB.
- **The children of one interpreter share the procs that they define the same way.** A `proc` in a child that matches a proc of a sibling, byte for byte, points at one shared template; the first call gives the child a private copy. Each child is charged the size of the template, so its memory count does not depend on its siblings. A child that defines the Tk library script and does not call it keeps 93 KB of blocks in place of 136 KB.

### Compatibility

- **`gamma()` gives the correctly rounded result** on each tested input, with the same bits on each platform and in WebAssembly, in place of `std.math.gamma` of Zig, which was off by up to several ulp (#2515).
- libztcl: `Tcl_LimitSetCommands` and `Tcl_LimitSetTime` now stop a long
  eval of the root interp, with the error code `TCL LIMIT COMMANDS` or
  `TCL LIMIT TIME`, and run the limit handlers (#2568).

### JIT

- **Block versions in tier 1 of the JIT** (#2469): on x86-64, tier 1 compiles a loop again for the kinds of the values that its entry proves, and leaves out the tag checks of those values. `bench/sum.tcl` runs 28% fewer instructions in tier 1 (`--no-jit-tier2`). The two tag checks of each pass of `foreach` are gone, because the validator of the bytecode proves the kinds of the state of the loop. The output, the errors, the compute units, and the memory count do not change.
- **The JIT compiles faster on x86-64 (#2469).** The encoder of x86-64 makes each instruction with no call, so a compile of tier 1 code uses about 25 % fewer instructions for Tcl procs and about 33 % fewer for the functions of a wasm module. The machine code does not change.
- **Faster dict get on an owned dict in compiled code:** tier 2 reads a dict that a proc keeps owned with no call to a helper, and a load that turns text to a list is one instruction.
- **A loop of tier 2 with doubles runs in fewer instructions.** In a loop with no call, the step check tests only for a stop of the thread (a zero memory limit). The test of the loop runs at its jump back when doubles are in registers too, and the exit of a NaN check reads each double from the register that holds it, so no copy runs before the check. The loop of `bench/dsum.tcl` goes from 16 to 13 instructions in each pass.
- **Faster lappend in loops of the JIT**: tier 2 appends inline to a list that its variable owns when the result goes nowhere, in place of a call of the interpreter for each item. `bench/nested.tcl` runs in 40% less time.
- **The verifier of the JIT checks five more rules of the bytecode** (#2561). It rejects an `access` of `lrange_assign` with no `lassign_drop` after it, a `str_eq_jump` with a bad form or a bad table of its chain, a `var_exists` in code outside a proc, and a `mathfunc` with a count of arguments that the function does not accept. The compiler makes no such code; the checks keep bad bytecode from another source out of the JIT.
- **No false panic of the JIT stress mode 4**: `--jit-stress 4` after `--deny` sums the functions that `--deny` compiled, in place of a panic "the bytes of a JIT function changed" at the end of the program.

### Modules

- **`ztcl::c64` smaller and faster code (#176):** a list of int constants is a table in the image, and the start of the list copies it. An element of a list or an array and a compare of two ints go through one routine of the runtime each, in place of the same code at each use. A multiply, a divide, or a remainder by a power of two is a shift or a mask. A game of 770 lines went from 87,834 bytes to 34,658 bytes, and the loop of a frame went from 38,000 to 11,000 cycles.
- **`ztcl::c64` compares and adds in place (#176):** a compare in a condition reads its variables in place, and `incr` or `set x [expr {$x + y}]` adds in the memory of the variable. The check run of the C64 Lamplighter needs 10 % fewer cycles.
- **`ztcl::c64` faster calls and loads (#176):** a proc that is not recursive has its frame in the static RAM, and the caller puts the arguments in the frame. The code generator drops a load or a store of a value that A already holds. A multiply by a constant from 3 to 255 goes to a routine of a few steps, and a divide or a shift by 256 or more is a move of a byte. `fill` and `copy` count in the Y register. The globals start at 0. A size error counts the 320 bytes of the stack in the size that the program needs.
- **`ztcl::c64` memory, tables, and the raster interrupt (#176):** `ztcl::board::copy`, `ztcl::board::fill`, and `ztcl::board::data` copy, fill, and load bytes with no loop in the script, `ztcl::board::peekw` reads an int of 2 bytes, and `ztcl::board::raster` runs a table of register writes on the lines of the screen. A C64 program turns the BASIC ROM off while it runs and has 47,103 bytes of RAM, 8 KB more than before. A compare in a condition branches on the flags, and a right shift by a constant is faster. `ztcl::c64::run -profile 1` gives the cycles of each proc. A simple left side of an operator goes after a complex right side, with no push and no pop. A constant operand of `+ - & | ^` and of a compare in a condition is an operand of the instruction, and a proc with no variables has no frame: the code of a large game is 8% smaller and faster. `-profile 1` also gives the bytes of each proc. On the C64 the globals with the most uses go in the zero page. The raster table writes each value in the right border of the line before, so a split on a bad line shows no step.
- **`ztcl::c64` makes NES cartridges (#176):** the boards `nes` (NROM-256), `nes-cnrom` (CNROM), and `nes-uxrom` (UxROM, 128 KB of PRG ROM and CHR RAM) compile the 6502 subset to a `.nes` file with a header of NES 2.0, the reset code, a handler of the NMI with the OAM DMA, an update list of the PPU, the scroll, a split at the hit of sprite 0, and the controllers. `ztcl::board::chr` puts tiles in the CHR ROM, and `ztcl::board::far` and `farpeek` put data in the banks of a UxROM cartridge and read it. `ztcl::c64::run` runs a cartridge in a simulator of the NES with the PPU, and gives the cycles of the worst frame, the late frames, and PNG pictures of frames (`-pads`, `-frames`, `-shots`).
- **`ztcl::c64` peek and poke (#176):** `ztcl::board::peek ADDR` reads a byte of the memory of the C64 or the C128, and `ztcl::board::poke ADDR VALUE` writes one. ADDR is a literal address, 0 to 65535, or an int whose 16 bits are the address. A script reaches the screen, the colors, the sprites of the VIC-II, and the joystick with them. The fake machine has the two commands too.
- **`ztcl::c64` raster interrupt with no wait (#176):** each raster interrupt loads the writes of the next line into the operands of its own code. The next interrupt comes one line early and writes at once, in the right border. An interrupt uses about 165 cycles in place of about 250.
- **`ztcl::c64` smaller code (#176):** a conditional jump to a target in reach is one short branch: the compiler runs two passes, and the second writes a short branch for each jump that the first found in reach. An add, a subtract, or a bit operation reads a global or a variable of a static frame from its place, with no copy to the registers of the code generator. `if {$v}` and `if {!$v}` test the bytes of the variable in place. A `poke` of a sum computes only the low byte, with no overflow stop, as Tcl has no overflow.
- **`ztcl::csv` reads and writes CSV text (RFC 4180)**: `read`, `write`, `gets` for a channel a row at a time, and the tcllib names of `csv`. The index of the field ends is made 64 bytes at a time with vectors (#1593).
- **Quiet unknown ALSA PCM**: `ztcl::audio` on Linux prints nothing to stderr for an unknown PCM name. The error still comes back as `ZTCL AUDIO UNAVAILABLE`.
- **Notes in the future of `ztcl::audio`** (#2517): a note of `play -in` or `play -at` waits in a schedule and takes a voice only when it starts, so the engine no longer steals a note that has yet to sound, and a full schedule (16,384 notes) gives `ZTCL AUDIO FULL` in place of a silent drop. `configure -voices N` sets the voice count, and `info engine` gives the voices, the queued notes, and the limits.
- **GC types in the wasm engine**: `ztcl::wasm` reads the rec groups, sub types, structs, arrays, and i31 of WebAssembly 3.0, with `ref.test`, `ref.cast`, `br_on_cast`, and `ref.eq`, and `ztcl::wasm info` lists `gc` (#2537).
- **Typed function references in the wasm engine**: `ztcl::wasm` reads `(ref $t)`, `call_ref`, `return_call_ref`, `br_on_null`, `br_on_non_null`, and `ref.as_non_null`, and `ztcl::wasm info` lists `typed_refs` (#2537).
- **Audio schedule sized on demand**: the schedule of `ztcl::audio` takes memory at the first play, with the size of the new `configure -schedule` (256 notes by default, 16,384 at most), and counts in the memory limit, in place of a fixed 16,384 notes in each engine.
- **SIMD in the wasm engine**: `ztcl::wasm` reads the fixed-width SIMD of WebAssembly: the type `v128`, its instructions, and its globals, and `ztcl::wasm info` lists `simd` (#2545).
- **Tail calls in the wasm engine**: `ztcl::wasm` reads `return_call` and `return_call_indirect` of WebAssembly 3.0. A tail call takes the frame of its caller, so a chain of tail calls uses no stack, and `ztcl::wasm info` lists `tail_call` (#2546).
- **Multiple memories and memory64 in the wasm engine**: `ztcl::wasm` reads a module with more than one memory and with memories of i64 addresses, and `ztcl::wasm info` lists `multi_memory` and `memory64` (#2548).
- **Relaxed SIMD in the wasm engine**: `ztcl::wasm` reads the relaxed SIMD of WebAssembly 3.0, with a fixed result for each instruction, and `ztcl::wasm info` lists `relaxed_simd` (#2549).
- **Threads in the wasm engine**: `ztcl::wasm` reads shared memories and the atomic instructions of WebAssembly, with `memory.atomic.wait32`, `wait64`, and `notify`. `ztcl::wasm memory INSTANCE share` gives the handle of a shared memory, which an instance in another thread imports with `-imports`, and `ztcl::wasm info` lists `threads` (#2550).
- **Custom page sizes in the wasm engine**: `ztcl::wasm` reads a memory with a page of 1 byte, and `ztcl::wasm info` lists `custom_page_sizes` (#2551).
- **Wide arithmetic in the wasm engine**: `ztcl::wasm` reads `i64.add128`, `i64.sub128`, `i64.mul_wide_s`, and `i64.mul_wide_u` of WebAssembly 3.0, and `ztcl::wasm info` lists `wide_arithmetic` (#2552).
- **Stack switching in the wasm engine**: `ztcl::wasm` reads the continuations of WebAssembly, with `cont.new`, `cont.bind`, `suspend`, `resume`, `resume_throw`, `resume_throw_ref`, and `switch`, and `ztcl::wasm info` lists `stack_switching` (#2553).
- **The spec tests of WebAssembly 3.0**: the wasm engine of `ztcl::wasm` passes each file of the spec tests of WebAssembly 3.0, and reads the tables with i64 addresses of memory64 (#2558).
- **`ztcl::disasm lambda` at the first call**: it no longer fails with `unknown namespace` when no command made `::ztcl::priv` before.
- **A loader of the embedder for the sound libraries:** `tcl.dynlib.setLoader` gives ztcl the `dlopen` of an embedder, so a static program can open `libasound.so.2`, and a static program with no loader names the cause in the error of `ztcl::audio listen` and `inputs`.
- **Collection of wasm GC objects**: the wasm engine frees the structs, arrays, and continuations that a module can no longer reach, so a loop that makes objects runs in a small memory limit. A call from Tcl passes an object as a word `wasmobjN.G`, which gives an error after its instance is deleted (#2565).
- **`ztcl::code script` with no capability `clock`**: the cost of each command needs the clock, and with no `clock` command the script failed with `invalid command name "clock"`. It now notes a cost of 0.
- **Security fixes of `ztcl::websocket`.** The client takes the handshake key and the frame masks from the system entropy with the new command `ztcl::socket::entropy`; `expr rand()` has a fixed seed with no `random` capability. `server` and `accept` take `-origin LIST`: a request with another `Origin` gets `403`. The monitor demo uses it. `connect` refuses a URL or a header with a control character, which could add headers or requests. In the browser, `-maxmessage` closes the connection (state code 1009), and a close from the server releases the handle of the WebSocket.

### Web

- **Guard pages for the memories of WebAssembly**: with guard pages on, a memory is the start of a reservation of 8 GiB, the JIT code has no bounds check on a load (and on x86-64 none on a store), and a fault past the end becomes the same trap as before. `memory.grow` no longer copies the memory. The `ztcl` program turns them on; a library turns them on with `ztcl_wasm_guard_pages()` (`ztcl.wasmGuardPages` in Zig), and installs no signal handler without it. On x86-64 a matrix multiply takes 30% fewer cycles and the SQLite shell 27% less time. Results, traps, and the memory count stay the same.
- **A faster JIT for wasm on arm64**: the arm64 JIT has the design of the x86-64 JIT, with the hot locals and the operands in registers, each compare fused with its branch or select, and a cache for the target of each `call_indirect`. On a Raspberry Pi 5, compute kernels in C run 1.0 to 2.0 times the time of native code (3.5 times for a matrix multiply with no SIMD), and 3 to 23 times faster than before. The SQLite shell now runs in the JIT, 27 times faster than in the interpreter. Both JITs write their code straight into executable memory, with no copy.
- **A faster JIT for wasm on x86-64**: the JIT keeps the hot locals and the operands in registers, fuses each compare with its branch or select, and caches the target of each `call_indirect`. Compute kernels in C run 1.1 to 2.4 times the time of native code (8.4 times for a matrix multiply with no SIMD), and 3 to 6 times faster than before. The SQLite shell runs 12 times faster than in the interpreter.
- **SIMD in the JIT for wasm** (#2469): the JIT compiles the `v128` instructions of WebAssembly inline, with SSE4.2 on x86-64 and NEON on arm64, and keeps the hot `v128` locals in vector registers. A module with SIMD no longer runs in the interpreter, except on an x86-64 CPU without SSE4.2. With guard pages, kernels in C with vector types take 1.1 to 2.6 times the time of native code, and run 108 to 185 times faster than in the interpreter. The results, the NaN bits, the traps, the compute units, and the memory count are the same as in the interpreter.
- `ztcl::wasm`: when the JIT has no memory for the code of a module, as
  on macOS with many modules alive, the interpreter runs the module with
  the same results, in place of the error "the script used too much
  memory".
- **A live monitor as the demo of `ztcl::websocket`.** The playground page `websocket.html` shows the CPU, the memory, the network rate, and the busiest processes of your computer in charts. The new server `examples/websocket/monitor-server.tcl` reads them with `ztcl::sysinfo`, sends one JSON message a second, takes the commands `rate` and `top`, and prints a log line for each event. The page replaces the echo demo.

### Docs

- **The rail of the command reference groups each namespace.** A namespace with two or more commands, such as `ztcl::train` or `web::usb`, is one group that opens and closes, and each command in it shows only its last name.
- **The one-time sort of `sort-inbox.tcl` ends again:** with the event loop on by default, the command of its page watched the folder forever. The page runs a one-time sort with `--deny event`, and the use-case tests give each example 300 s, so a script that waits forever fails the check.

- **jit-diff compares runs with no clock and no event loop:** a script that prints the times of `time`, such as `bench/listops.tcl`, gave a difference on each run.
- The search of the site also searches the ztk site: its results come in a group "In ztk" after the results of ztcl.

### Tools

- **A spec of the bytecode, with a validator and a reference step made from it** (#2557). `spec/vm.zs` has a validation rule and a step rule for each of the 56 instructions, in a small language of our own, and the tools of `tools/spec/` check the spec, make the validator and the reference stepper from it, and compare them with the verifier of the JIT, the interpreter, and the JIT (docs/dev/spec.md). `ztcl::disasm raw` gives the fields of the bytecode as a dict, `ztcl::disasm verify` runs the verifier of the JIT on a raw form, and `ztcl --spec-dump DIR` writes the bytecode of each compiled body.
- `./dev check run` and a land now run each check that a selected check
  names with `-uses`, so `ref-coverage-web` gets the `ztcl-host.wasm` of
  `wasm-build`.
- **The lander stops a branch that makes a failing check worse, also for a check with no `FAIL` line:** a check such as `file-size` prints no `FAIL` line, so main kept no failure lines for it, and a branch that put a file further over its limit landed while main failed `file-size` too. The lines of its log now count as its failure lines.
- **Lander:** a check that fails on main too no longer stops a branch for lines that change from run to run, such as times, sizes of memory, folders named by numbers, and the summary of a test run.
- **The unit tests build on macOS again, and two files fit their size limits:** the assembly of the Pi board (`src/uk/pi/chain.zig`, `src/uk/pi/probe.zig`) builds only for the board, the tests of the heap move to `src/heap_tests.zig`, two tests of the event loop move to `src/event_tests.zig`, and two tests of child interpreters move to `src/child_tests.zig`, and the library path of `--library` moves to `src/cli/libpath.zig`.
- **The thread tests of the web build**: `tests/web/wasm-threads.mjs` skips `tests/thread/ai.tcl`, which needs sockets, as it skips `agent.tcl`.

## v1.0.0-beta.25 (2026-12-19)

The files of `web::` in the ztcl package, for the web build of ztk; the examples of the device APIs for WebAssembly in C, Zig, Go, and Rust.

### Web

- **The device examples for WebAssembly in four languages**: each example of the page of the device APIs is a group of tabs in C, Zig, Go, and Rust, with its host script, and the language switch of the top bar changes it. The check `device-examples` builds and runs each one.
- **The ztcl package has the files of `web::` for an embedder.** The paths of `build.zig.zon` add `web/ztcl-web.mjs` and the generator of the Web IDL table, so a program that builds ztcl into its WebAssembly module, such as `ztk.wasm`, gets `web::` and `ztcl::websocket`.

## v1.0.0-beta.24 (2026-12-19)

`ztcl::websocket` in the browser, through the WebSocket of the page, for `ztcl-host.wasm` and for a WebAssembly module that links ztcl, such as `ztk.wasm`; `tcl_platform` with the real values in the browser and in Node.js; a page Download on the site; a parsed command in 104 bytes, down from 152, and a word in 40 bytes, down from 64; a pop from a list in place; `open` with `NONBLOCK`; Tcl tools for the TclOS board.

### TclOS

- **`tools/pi/bench.tcl`** (#2524) measures the app on a TclOS board for N seconds and prints a before/after table of two labels: the frames a second, the work share of core 0, and the time of each stage for each frame.
- **The TclOS board tools are Tcl** (#2524): `tools/pi/push.tcl` sends a kernel image over Wi-Fi, `tools/pi/ask.tcl` runs a script on the board, and `tools/pi/listen.tcl` logs the stats of the board.

### Core

- **The namespace state of an interpreter is one group.** The fields `namespaces`, `global_ns`, `ns_path_count`, `ns_index`, `ns_gone`, `ns_deletes`, `unknown_global`, `unknown_depth`, `ns_dying`, and `ns_hidden` of `Interp` are now the fields of `it.spaces`, such as `it.spaces.names` and `it.spaces.global`. The group is `spaces` because `it.ns` is the current namespace (#1638).
- **A pop from a list in place (#2486).** `set q [lrange $q first last]` in a proc changes the list of the variable in place, as `lreplace` does. A queue or a stack that pops with `lrange` and pushes with `lappend` no longer copies the list at each pop.
- **A parsed command takes 128 bytes, down from 152.** Its word caches, its continued words, and the name of its dynamic lookup keep an address and a short length. The live bytes of a compiled script drop by about 4% (#2534).
- **A parsed command takes 104 bytes, down from 128.** The cache of a command name that is not a literal, such as `$obj`, is a record of its own, made at the first lookup of such a name. The live bytes of a compiled script drop by about 4% (#2534).
- **A word of a parsed command takes 40 bytes, down from 64.** A variable part keeps the address of its reference, so a part takes 24 bytes. The live bytes of a compiled script drop by about 6%. The report of the error of the memory limit at the top level can now take 64 KiB above the hard cap, so the error reaches the caller in place of an allocation failure (#2534).

### Compatibility

- **`open` with `NONBLOCK` gives O_NONBLOCK to the open** (#2535), as in Tcl: an open of a named pipe with no writer returns at once, where it blocked.

### Modules

- **`ztcl::websocket` runs in the browser.** In `ztcl-host.wasm`, the grant `web:websocket` gives `ztcl::websocket` on the `WebSocket` of the page, with the same `connect`, `send`, `-onmessage`, `close`, and `state`. The new `web::new INTERFACE ?ARG ...?` makes an object of an interface with a constructor, `web::call -bytes` sends a byte array where a method takes text or bytes, and `web::on` has `%binary`. The page `docs/modules/websocket.md` has each difference in the browser (#2538).

### Web

- **A demo of `ztcl::websocket` in the browser.** The playground page `websocket.html` sends messages from a script in `ztcl-host.wasm` to the echo server `examples/websocket/echo-server.tcl` in the `ztcl` program. `tools/docs/playground.tcl` serves the playground on the loopback address, and `tools/docs/web-demos.tcl` runs the demo in a headless Chromium against a server in the same `ztcl` (#2538).
- **`tcl_platform` in the browser and Node.js**: the JS module sets `os web` in a page and the os of the process in Node.js, with `machine wasm32`; `wordSize` and `pointerSize` follow the target in each build.
- **`web::` for embedders**: `ztcl.zig` exports `wasmweb`, so a WebAssembly module that links ztcl, such as `ztk.wasm`, can register the commands `web::` and load the Tcl wrappers of their groups with `loadLib`.
- **A page Download** on the site names the one file of each computer, how to tell which one a computer needs, and the commands to install it. The text of each release starts with a table of these files.

### Tools

- **`ztcl code` notes the cost of each command** (#2521): one line in `ztcl-code/cost.tsv` of the git folder with the command, the bytes of its output, and its run time, and `./dev ledger tools` lists the commands by cost.
- **`ztcl code def` is about twice as fast** (#2521): a file outlines only when a line with the name matches a rule of a definition, so the files that only use the name cost one scan.
- **The ledger scores each review agent** (#2522): a land commit carries `Reviewer: NAME MODEL` and `Review: F1 fixed, F2 false, ...`; the lander counts the marks, `./dev ledger reviews` gives the true rate of each reviewer and model, and `./dev land` warns on a review with no marks.
- **`./dev retro`** (#2523) gives one proposal a day from the numbers of the lander: a red gate, a common reason of a skip, a weak reviewer, or many failed checks before a land, and names the command of `ztcl code` with the most output.
- **`./dev retro -issue`** (#2525) files the command of `ztcl code` with the most output of the day as an issue with the numbers, once, with no milestone.

## v1.0.0-beta.23 (2026-12-18)

TclOS: ztcl runs with no OS on the Raspberry Pi Zero 2 W, with a framebuffer, the GPU, the other cores, `clock`, and the event loop; the module `ztcl::ai`, a client of the Messages API of Claude; `ztcl::crypto random` with entropy from the embedder; Tcl 9.1 compatibility of `catch`, `info frame`, `zipfs mkzip`, namespaces, and the Safe Base; less memory for each word, range, and namespace; a faster interpreter for `end-N` indexes, `lassign`, a long `switch`, and `regexp`.

### TclOS

- **The heap keeps fewer free pages when the host asks** (ztcl#2530). `Heap.keep_min`, 4 MiB by default, is the least that a sweep keeps of free pages. A host on a board with little memory sets a smaller value, and the pages go back to the system after a peak.

### Core

- **The AOT checks build named code with tier 2 on x86-64.** `ztcl --jit-aot-check` and proc-fuzz follow the rule of the JIT, so a named loop no longer counts as a difference.
- **A yield in an event handler of `vwait` or `update` in a coroutine:** it is the error "cannot yield: C stack busy", as in Tcl, where the event loop of these commands runs on the C stack. A `yieldto` there no longer resumes a coroutine that is still running (coroutine-7.13, coroutine-7.14).
- **An imported command has its own rename and delete traces, as in Tcl.** A `trace add command` on an import no longer lands on the command it imports. The delete traces of an import run when the import goes: by `namespace forget`, by the delete of its namespace, or by the delete of the command it imports (namespace-56.6).
- The parser reuses its buffers from word to word and keeps an exact copy of each command. A script of 100,000 short commands now peaks at 57 MB in place of 126 MB, and a body of 1.5 million commands at 1.15 GB in place of 2.18 GB. A loop in `eval` of a pure list now collects in a build with precise roots (#2482).
- **The index words `end` and `end-N` take a short path** (#2487): `lindex`, `lrange`, `lreplace`, and the other list commands read them with no full parse. The forth benchmark with the JIT off runs 12.8% fewer instructions.
- **A call to a proc skips two steps.** The call op uses the cached command of its site directly, and calls a proc with no switch on the kind of the command.
- **`lappend` with more than one value or with `{*}`, and `lappend` in a `switch` arm, keep a list that the variable owns** (#2487): the next `lreplace` or `lset` of the list changes it in place with no copy. The forth benchmark with the JIT off runs 16% fewer instructions.
- **`lassign [lrange LIST A B] NAME ...` with no result makes no list** (#2487): the interpreter writes the items of the range to the names at once. The forth benchmark with the JIT off runs 3.3% fewer instructions.
- **The memory count of a script no longer depends on the stack that the host used before.** The zeros below the base of a script, and below a collection point, cover 64 KiB, the depth of the frames of the interpreter in a Debug build.
- **A long `switch` finds its arm in one probe.** The table of the exact patterns is an open hash with FNV-1a in place of a walk of every hash.
- **`switch` with 4 or more exact patterns finds its arm from a table** (#2487): the interpreter compares the string with only the pattern that can match, not with each pattern in turn. The forth benchmark with the JIT off runs 3.9% fewer instructions.
- **Deleting many objects with variables no longer slows each lookup of a global variable**: the index of the global frame rehashes out the names of deleted variables. havlak (`1 1 30 10`) runs in 11.2 s, down from 20.2 s (#2518).
- **The wasm build compiles again.** The layout numbers of the mark of the heap follow the size of an address, so the 32-bit records of wasm match their asserts.
- **A decompress stream and `zlib push` take time in line with the data.** A get decodes only the new blocks of the input, in place of all of it again.
- **A word of a command keeps its compiled form in 8 bytes.** The script, the expression, or the items of a literal word share one tagged address, where three fields took 32 bytes. The live bytes of a compiled script drop by about 8% (#2534).
- **The parser leaves no holes in the heap.** The lists of the parser that grow free each old buffer at once, so the bytes that a compiled script charges drop by about 30% (#2534).
- **A range of the bytecode takes 16 bytes, not 48.** The fields of a loop body move to a record of their own, so the range of a command holds only its place and its command (#2534).
- **Less memory for a parsed script and a compiled proc.** A parsed script keeps an exact copy of its list of commands, and a compiled proc keeps exact copies of its tables; the compiler builds them in scratch memory. The live bytes of the 61 procs of `ztcl code` go from 1,831,344 to 1,374,064 (#2534).

### Compatibility

- **`gets` and `read` in the mode `auto` read a CR LF that two reads split as one line end** (#2383), as Tcl does: the LF no longer gives an empty line.
- **`binary format` takes a count up to 256 MiB**, the size limit of a value of `string repeat` and `format`, where it stopped at 16 MiB (#2383).
- **`catch` of a computed script in a proc gives the line of the `catch` in the body as `-errorline`**, as Tcl does (#2383).
- **`chan pop` gives the error of the `finalize` of a transform as its result, with no error** (#2383), as Tcl 8.6 and 9.1 do. `close` still gives the error.
- **info cmdcount:** a fresh interpreter gives 1, as tclsh does: the subcommand of `info cmdcount` counts after the read.
- **`Tcl_ExprLong`, `Tcl_ExprDouble`, and `Tcl_ExprString` of an empty expression give 0** (#2383), as in Tcl, where they gave an error.
- **A bad floating-point number that is a list gives "but got a list" in Tcl 9.1** (#2383), as in Tcl, and so does a list of one element with white space in it, such as `{a b}`.
- **Tcl 9.1 refuses a quote, a brace, or a paren in the index of `$name(...)`.** At the level 9.1, an unescaped `"`, `{`, `}`, or `(` in the index of a variable substitution is the error `invalid character in array index`, as in tclsh 9.1, and `info complete` gives 1 for it. A missing `)` alone is an open command again, so `info complete {word $a(}` gives 0 (parse-15.38). Tcl 8.6 takes the four characters as text, as before. The caches of parsed scripts, expressions, and lambdas keep the two levels apart.
- **The backslash-newlines of a literal word of `interp eval` count in the lines of `info frame` in the child**, in a file and in a proc, as in Tcl (#2383).
- **`file link` checks a relative target of a symbolic link from the folder of the link**, as Tcl does, so `file link d1/l2 d2` links to `d1/d2` (#2383).
- **A NaN with a payload shows it in its string form**, as `NaN(123456789abc)`, as in Tcl (#2383).
- **A proc made in a namespace that its own script deleted makes the namespace again**, as in Tcl 9.1, in place of the error "unknown namespace" (#2383).
- `string length`, `string index`, `string range`, `string replace`, and the other commands that count characters count each byte of text that starts no whole UTF-8 sequence as one character, as Tcl does. Such text comes from a C package, such as the bytes of `testbytestring` (#2383).
- **`zipfs mkzip` of the folder `.`:** the names in the archive have no `./` at their start, as in Tcl, so `zipfs mount` and `zipfs mountdata` read the archive (zipfs-2.2, zipfs-2.8). The suite runner copies the encoding files of Tcl for a test file that reads their folder.
- **`**` and `pow()` of doubles give the bits of the libm of glibc and musl** in each build, with an error below 0.54 ulp: the result of `12135435435354435435342423948763867876 ** -1e-18` is below 1, as in Tcl (#2514).

### JIT

- **Faster method calls** (#2469): a method with a compiled body takes the fast path of a proc call and reuses the cells of its frame, and the chain cache picks its set with no hash of the method name. A method call with parameters and locals costs 11 % fewer instructions, and richards runs 16 % faster.

### Performance

- **A deep recursion of procs reaches its old depth again** (#2487): the call of a proc no longer holds the frame of the JIT preparation on the native stack.

### Modules

- **The new module `ztcl::ai` is a client of the Messages API of Claude** (#2531): `ztcl::ai send` gives the text of the reply, and `ztcl::ai stream` calls a command with each piece of text as it comes. `ztcl::ai models` gives the ids of the models of the key. The key goes only into the header of the request.
- **`ztcl::crypto random COUNT` gives bytes of entropy.** It needs the `random` capability. The bytes come from a hook of the embedder (`Interp.hosts.random`); the `ztcl` program and the C API give the entropy of the system, and with no hook the command is an error, never a pseudo-random generator. A tape records the bytes (#2536).

### Platforms

- **The GPU and the cores of the Pi with no OS** (#2440): the board layer of the Pi Zero 2 W gets a driver of the V3D (a clear and fills of rectangles, with a test at the start and a fall back to the CPU), an encoder of QPU instructions, one fixed thread on each core with a pool of jobs, and the top clock of the ARM.
- **`zig build tclos` builds a Tcl OS image for the Raspberry Pi Zero 2 W** (#2440): `kernel8.img` and `config.txt` boot the board with no operating system and run the script of `-Dtclos-script`, with the output of `puts` on the UART of GPIO 14 and 15. This is the first step of the plan in `docs/dev/tclos-plan.md`.
- **The Tcl OS has a framebuffer driver for the Raspberry Pi** (#2440): `src/uk/pi/fb.zig` allocates a framebuffer of 32-bit pixels with the mailbox of the firmware, 800 by 480 by default or the size of the display, and gives its address, pitch, and pixel format to an embedder such as the framebuffer output of ztk.
- **TclOS on the Raspberry Pi Zero 2 W** (#2440): a unikernel image runs ztcl and ztk with no OS. It has drivers for the V3D GPU, the Wi-Fi chip, and the SD card, a job for each of the four cores, a push of a new kernel over the Wi-Fi, and an A/B boot that falls back to the old kernel when a new one fails. Shaders for the QPUs of the GPU are in a subset of Tcl, and one source compiles to GPU code and to the CPU code of the same integer raster spec.
- **The Tcl OS image has `clock` and the event loop** (#2440): `after`, `vwait`, and `update` run on the generic timer of the Cortex-A53, and the heap uses the RAM that the firmware reports. The board has no clock with a battery, so `clock seconds` starts at 0 at the boot.
- `regexp` with no match variables, as in `if {[regexp $re $line]}`, finds only the span of the match and skips the pass of the capture groups. A loop of such calls runs 2.5 times as fast (#2489).

### Web

- **The wasm libraries build again** (#2484): the observe service takes the page allocator for its stack only on the targets that switch stacks.

### Tools

- **aot-check passes again.** It compared the `.at` files of `--jit-dump`, which hold the address of the code and differ in each run, so each script failed. It now compares only the code (#40).
- **`./dev ledger`** (#2520): the lander writes one row of numbers for each land, the wall time from `./dev start`, the model, the tool calls, the tokens, and the failed checks before the green land, and `./dev ledger` prints a summary for each day or week with the rework. A worker gives its numbers with `./dev ledger mark` before it pushes its branch.
- **`tools/fuzz/api-fuzz.tcl` does not compare `info patchlevel` with a tclsh of another patch level** than the release that ztcl follows, such as tclsh 8.6.14 (#2383).
- **`tools/docs/doc-examples.tcl` reads the output of the examples as UTF-8**, as `tools/refdoc.tcl` does, so a host with no UTF-8 locale gives the same results (#2383).

### More

- On x86-64, the JIT compiles a loop at the top level, or in `namespace eval`, to tier 2, as it compiles a loop of a proc. It finds the variables of the loop by name at each entry. A loop of 10 million passes at the top level runs in 68 ms, down from 420 ms (#629).
- **`cd` with no folder goes to the home folder, and `file home` in a root folder reads `$env(HOME)`**, as in Tcl: `cd` went to `/` (#2383).
- **A namespace that a script deletes while it runs keeps its commands until the script leaves it, as in Tcl.** The script can still call them and make procs there, while the full name of the namespace finds nothing. The commands go, with their delete traces, when the last frame in the namespace ends (tailcall-14.1).
- **`interp eval` of a literal word gives `info frame` in the child the file and the line of the word**, and `interp debug -frame 1` gives the place of the literals of `uplevel` and of each level, as in Tcl (#2383).
- **Tcl 9.1 suite, files N to Z:** a `yield` in a property getter or setter of `configure` is the error "cannot yield: C stack busy" (ooProp-5.x). A delete trace of a command of a namespace that is being deleted finds the commands of that namespace through a `namespace path` (namespace-7.9). A method of `oo::define` has the file and the line of its body for `info frame`, as a proc (oo-22.7, oo-22.8).
- **The line of an error after a `catch` at the global level:** an `error msg info` in a later script of the global level, such as an `ifneeded` script, a body of `uplevel #0` or `eval`, or a handler of `after`, has the line of its own error, as in Tcl (package-3.26).
- **A file of the Safe Base that ends with `return -level 2` returns from the caller of `source`**, and in Tcl 9 the error trace of `encoding` in a safe interp has no line for the hidden call, as in Tcl (#2383).
- **`zlib push` on a nonblocking channel:** a read with no data yet gives nothing and is not the end of the data, as in Tcl, in place of the error "zlib push does not read a channel with -blocking 0 yet". A background `fcopy` from a socket with `zlib push gunzip` now copies the data (zlib-8.3).
- **A method call skips the lookup of a private method when the class or the object of the running method has none.** Each object and class now records whether a private method was ever defined on it. In the AWFY benchmarks, `richards` runs 13.5 % fewer instructions, `deltablue` 10.2 %, `json` 9.2 %, `havlak` 4.6 %, and `cd` 1.0 %.
- **observe service and memory counts:** (#2484) a request of the observe service writes the stack of procs on a stack of its own on x86-64 and arm64 Linux and macOS. The words of the native stack stay as with no request, so the collector keeps the same blocks, and the memory count with the service on equals the count with it off.
- `regexp` and `regsub` look for the text that each match needs, such as `ERROR ` in `{ERROR (\w+)}`, before they run the engine. A search of a long text with no such text runs 4 times as fast (#2489).
- **The stack scan on Windows** (#2513): a collection read only 128 bytes above the frame of an embedder that called `enterHost`, so it could free a value that a large frame of the host held. On Windows the scan now reads to the top of the running stack.
- The collector waits for the room of its threshold after each collection. When memory out of the heap, or the free slots of other sizes, held the counter above the threshold, the next collection came after 1 MiB, so a script with many objects ran far more collections: havlak at its full size ran 119 and now runs 9 (#2518).
- `namespace delete` and the delete of TclOO objects take constant time on average again: the tables of namespaces rehash when removed keys fill them. havlak at its full size took 25.2 s and now takes 14.2 s (#2518).
- `lseq` keeps a series of more than 1024 numbers as its start, step, and count, as Tcl 9.1 does. `llength`, `lindex`, `lrange`, and `lreverse` read it with no list, so `llength [lseq 0x7fffffffffffffff]` works. Each other reader makes the list once, and the series keeps it (#2519).
- The JIT and the fast proc call run in a build with precise roots (`-Dgc-precise`). The mark reads only the live words of each value in a list, a dict, a variable cell, and a chunk of the word stack, so stale bytes of an integer no longer keep a block alive, and the JIT and the interpreter keep the same blocks (#2526, #2482).
- A C package in wasm gets `utf-8` from `Tcl_GetEncodingNameFromEnvironment` again, in place of `iso8859-1`: the wasm engine gives the package no environment to read (#2529).
- **TclOS keeps the Wi-Fi network on the card, and scans for networks** (ztcl#2530). The name and the password of the network are in `WIFI.TXT` on the boot card, not in the image of the kernel. The FAT code of the card can now make a small file in the root folder. The Wi-Fi driver scans the 2.4 GHz networks with the escan of the chip, and gives the name, the signal, the channel, and the security of each.
- The `ztcl` program for WASI builds again: the entropy of a thread group comes from the `random_get` call of the WASI host (#2536).
- **suite on Windows:** the copy of the suite named `ztclsh`, with no `.exe`, reads the options of the suite, so a test that runs `[interpreter]` as a child gets them (basic-46.1).
- The wasm libraries build again: the observe service names the page allocator of its stack only on the targets that switch stacks (#2484).
- The lander closes an issue that a commit names as `Closes REPO#N` or `Closes OWNER/REPO#N` of its own repo, as well as `Closes #N` (#2527).

## v1.0.0-beta.22 (2026-12-16)

Speed: each of the 14 programs of Are We Fast Yet now runs in fewer instructions than tclsh 8.6.16, and havlak went from 2.99 times the instructions of tclsh to 0.98; TclOO objects, methods, and namespaces with small records and links in place; tier 2 of the JIT with inline procs, nested loops, and loops at the top level of a script; Tcl 9.1 compatibility of zipfs, zlib, clock, encodings, safe interpreters, and `exec` on Windows; `ztcl::c64` for the 6502 of the C64 and the C128; and the Tcl 9.1 suite on one Debug build of `ztcl`.

### Added

- **Compare the commands with tclsh in a check.** `tools/fuzz/api-fuzz.tcl` runs a fixed set of calls of each command of the reference and random calls in ztcl and in tclsh 8.6 and 9.1. The check `api-fuzz` fails on a new difference (#2433).
- **`ztcl::tls socket` and `ztcl::tls import` take `-timeout MS`:** a handshake with a peer that does not answer stops after MS milliseconds with the error `ZTCL TLS TIMEOUT` (#2458). Before, the handshake waited with no limit, so a STARTTLS client had no way to stop it.
- **`ztcl::websocket accept SOCK HEADERS` takes over a socket that an HTTP server of the script accepted** (#2462): the server reads the request, routes the path, and gives the socket and the headers of a WebSocket request to `accept`, which answers `101` and gives the token. The HTTP server and the WebSocket share one port.
- **The separation of the work in flight** (#2497): `./dev sep` gives the distance of each pair of live branches by the functions that they change, and each pair below the separation minimum. `./dev sep order` gives an order to land them.
- **`ztcl::c64` and `ztcl c64`, 6502 code for the C64 and the C128:** a script in the subset of `ztcl::avr` compiles to 6502 machine code with 16-bit ints, and `ztcl c64 build` writes a `.prg` file that starts with RUN. `ztcl c64 run` runs the code in a simulator of the NMOS 6502 that counts cycles, with the output of `puts` on stdout and, with `-sid`, each write to the SID. `ztcl::board::sid` sets the volume, and the frequency, the pulse width, the waveform, the gate, and the envelope of each voice (#176).
- **`ztcl debug --replay` replays the connections of a server** (#2457): the tape keeps each connection that a server socket accepted, with the address and port of its peer, so a replay runs the accept command and the handlers of the connection with no client, and ends as the recorded run did.
- **`ztcl --test-commands`** (#2507): the option adds the test commands of the Tcl suite (`testregexp`, `testevalex`, `memory`, and others), and in a build with `-Dcext=true` the test commands of the C API. `./dev suite run` runs the Tcl 9.1 suite by default, with the Debug `ztcl` program of `zig build -Dcext=true`. The suite and jit-diff use this one program. `-tag core-8-6-16` runs the suite of Tcl 8.6.
- **A host step for vwait (beetlebugorg/ztk#2412).** `event.Host.step` runs one pass of the loop of the embedder in `vwait` of Tcl 9.1, so an embedder with its own loop keeps the options of TIP 455.
- **A unit test case can name the patch level of tclsh that it needs with `-tclsh PATCHLEVEL`**: `tools/suite/unit-tclsh.tcl` skips the case in an older tclsh, such as a case of a fix of Tcl 8.6.16 in tclsh 8.6.14 (#2383).
- **A project gives its writable folders with the key `write`, and `read_only` and `write` take folders relative to the project** (#2463). `ztcl run` resolves them against the folder of `ztcl.project`, so one project file works where it is cloned, and a write outside the folders fails. A relative path of a script starts at the current folder when that folder holds one of the folders.
- **zlib dictionaries:** `zlib stream`, `$strm put`, and `zlib push` take `-dictionary`. A compressed stream names the dictionary in its zlib header, and a decompress with no dictionary or another one fails with `need dictionary` and the error code `TCL ZLIB NEED_DICT ID`.
- `./dev gate` runs `./dev check run jit-diff` on ztcl main each hour: the JIT and the interpreter give the same results on `tests/jit/`.

### Changed

- **A faster mark (#289).** The collector finds the block of an address with a multiply and a shift in place of a divide.
- **A loop at the top level of a program runs in the JIT** (#629): a script with a `for`, `while`, `foreach`, or `lmap` command compiles at its first run. Before, a script of one run stayed on the general path, so the loop of a program ran each pass there.
- **The caches in an interpreter are one group.** The fields `script_cache`, `expr_cache`, `lambda_cache`, `text_cache`, `list_cache`, `subst_cache`, and `regex_cache` of `Interp` are now the fields of `it.caches`, such as `it.caches.script` and `it.caches.regex` (#1638).
- **The state of the current error in an interpreter is one group.** The fields `error_info`, `error_code`, `error_line`, `error_stack`, `in_error`, `err_data`, `err_data_msg`, and the other fields of the trace and the stack of an error are now the fields of `it.err`, such as `it.err.info`, `it.err.code`, `it.err.line`, `it.err.stack`, and `it.err.active` (#1638).
- **The state of the collector in an interpreter is one group.** The fields `gc_on`, `gc_roots`, `gc_scope`, and the other `gc_*` fields of `Interp`, and `pins`, are now the fields of `it.gc` (#1638).
- **The services of the embedder in an interpreter are one group.** The `*_host` and `*_allow` fields of `Interp`, `net`, the DNS fields, `host_env`, and `dbus_session` are now the fields of `it.hosts`, such as `it.hosts.clock`, `it.hosts.net`, and `it.hosts.env` (#1638).
- **The state of the traces in an interpreter is one group.** The fields `var_traces`, `exec_hooks`, `exec_strict`, `exec_quiet`, `exec_subst`, `hooked`, `trace_info`, `trace_shown`, `write_wiped`, `probes`, and `tape` of `Interp` are now the fields of `it.traces`, such as `it.traces.vars`, `it.traces.hooks`, and `it.traces.tape` (#1638).
- **A collection starts at 4 MiB of heap, not 16 MiB** (#1654). A script with little live data reuses blocks that are still in the cache, so `lreverse`, `lreplace`, and `linsert` of a list of 200 items take about half the time, and the string, list, dict, and recursion benchmarks of `bench/gc` run as fast or faster, with a heap of 4 MB in place of 16 MB.
- **Parse a literal `{*}` word once.** A command keeps the items of a literal word with `{*}` for its next run: a loop of `list {*}{...}` with 52 items runs in 115 ms in place of 244 ms (ztcl#2222).
- **The JIT compiles a loop again after its exits** (#2447): a tier 2 loop that a guard drops after 8 exits, or whose compile fails, compiles again with the kinds of its cells at that time, after a wait of 128 passes that grows 4 times at each try. After 4 more tries it stays in tier 1.
- **Tier 2 runs small procs inline** (#2449): on x86-64, a hot loop that calls a proc whose body is a few integer operations on its arguments runs the body in its own code, with no frame and no call. A changed, renamed, or traced proc, and an overflow, send the call back to the interpreter.
- **Tier 2 of the JIT drops the bounds check of `lindex $l $i` with the counter of a counted loop as the index** (#2450): when the loop bound is at most the length of the list, which the entry of the loop checks one time, and the loop writes neither the list nor the bound, the index is in range.
- **Tier 2 of the JIT drops the overflow check of a loop counter that cannot overflow** (#2450): in a loop such as `for {set i 0} {$i < $n} {incr i}` with integers, where `incr i` is the only write of `i` and the loop calls no helper, the add of the counter has no check.
- **Tier 2 runs `&`, `|`, and `^` inline** (#2452): the bit operators of integers in a hot loop are machine instructions on x86-64 and arm64, not calls.
- **A command lookup hashes the name one time for each place** (#2469): a lookup that a site cache misses, such as the call of an object by a variable, gets the command at each place of the lookup in one probe of the table.
- **`global` with literal names runs inline in a proc** (#2469): each name links its slot to the global variable with no qualified name and no search of the frame. Queens of Are We Fast Yet runs 3.7 times as fast, Storage 2.0 times, Permute 1.9 times, and Towers 1.2 times.
| AWFY, x86 box | main ms | new ms | main instr | new instr | main instr, no JIT | new instr, no JIT |
|---|---|---|---|---|---|---|
| queens 1000 | 5177 | 1414 | 68.9e9 | 19.3e9 | 75.0e9 | 24.8e9 |
| storage 1000 | 3151 | 1593 | 29.3e9 | 14.5e9 | 34.1e9 | 17.7e9 |
| permute 1000 | 3193 | 1715 | 43.2e9 | 22.6e9 | 49.9e9 | 29.4e9 |
| towers 300 | 2810 | 2265 | 31.3e9 | 23.9e9 | 33.5e9 | 25.8e9 |
- **A method links only the declared variables that it reaches** (#2469): a declared variable that the body of a method does not name links at the first lookup by name in the frame of the method, such as `upvar`, `uplevel`, `info vars`, or `set $name`. An accessor of one field of a class with many declared variables makes one link in place of one for each variable.
- **A miss of a variable in a method links no waiting names it does not need** (#2469): a lookup of a name that is not a declared variable of the method linked each declared variable that waits first. Now only a lookup of a waiting name does. Richards of Are We Fast Yet runs 5% fewer instructions, Havlak 4%, and DeltaBlue 4%.
- **A method links its declared variables on the fast path while its caller waits** (#2469): the names of a caller method that wait for a lookup (`flushLazy`) sent each link of each nested method call to the general path. Now only the names of the frame itself matter. JSON of Are We Fast Yet runs 13% fewer instructions, Richards 14%, and DeltaBlue 6%.
- **The full names of commands, variables, and namespaces of objects come from a plain copy** (#2469): the hot paths of objects and namespaces made each name such as `ns::name` with the formatter of the standard library, which costs several times a copy. Havlak of Are We Fast Yet runs 12% fewer instructions, and DeltaBlue 3%.
- **The end of an object takes constant time in the list of all objects** (#2469): the list of all objects and the instances of a class keep the slot of each object, and an end leaves a hole in place of a search and a shift. Havlak of Are We Fast Yet runs 16% fewer instructions (1.42e9 to 1.19e9 on x86-64), and the order of `info class instances` stays the same.
- **Find free pages for a new span faster.** After a collection, an arena of the page pool can have many free pages in short runs, and the pool scanned each such arena for each new span. An arena now keeps the shortest run that it did not find until the next free: with the faster resize, AWFY Havlak runs in 85 s in place of 109 s on x86 (ztcl#2469).
- **A loop over many objects finds each object command in a small table** (#2469): the interpreter keeps the commands of the last 64 dynamic names, such as the names of objects in a list, by the address of the name. A call of `$obj method` in a loop over objects then needs no lookup of the command table.
- **Grow a heap block with no search of the spans.** A resize of a block in the heap found its span with a binary search of all spans, and a formatted string or a growing list asks at each step. A shrink now needs no lookup, and a growth finds the span in a small cache: AWFY Queens runs in 4.09 s in place of 5.18 s, and Towers in 2.54 s in place of 2.87 s on x86 (ztcl#2469).
- **Tier 2 keeps linked integers and doubles in registers (#2469).** A slot that `upvar`, `global`, or `variable` links to a plain cell of an integer or a double now gets a register in a tier 2 loop. Before, such a slot stayed in its cell, and each use called a helper. Two slots that reach one cell stay in their cells.
- **Tier 2 compiles a loop with a `return` in its body (#2469).** A search loop such as `for {...} {...} {if {...} {return $i}}` now runs in tier 2. The `return` exits to tier 1, which returns.
- **The JIT checks a run of commands one time** (#2470): tier 1 on x86-64 tests the epoch, the compute units, and the memory limit one time for each straight run of simple commands, in place of one time for each command. A limit still stops the script at the same command, with the same units and the same memory count.
- **The arithmetic of doubles is faster in the interpreter** (#2471): `+`, `-`, `*`, `/`, and the compares of two doubles, or of a double and an integer, run in the loop of the bytecode with no call to the general operator. With the JIT off, `bench/dsum.tcl` takes about half the time.
- **The interpreter runs `set x [expr {$a op $b}]` in one step** (#2472): when the operator gives an integer, the result goes to the variable with no write to the value stack. With the JIT off, `bench/sum.tcl` takes 18% less time.
- **`interp eval` and the aliases pass strings with no copy** (#2473): an interpreter and its children share one heap, so a word or a result goes to the other interpreter as the same bytes. `bench/interpeval.tcl` sends a page of 44 KB to a child 3,000 times. It takes 4 ms in place of 14 ms, and tclsh 8.6 takes 7 ms.
- **Shorter machine code for the step checks, the integer updates, the compares, and the division of the JIT on x86-64** (#2478): tier 1 checks the compute limit with one `sub` in place of a compare, a jump, and a `dec`, and scales a list index with one `imul`. Tier 2 checks the steps of a part with one `sub` and no `push` and `pop`, adds and subtracts in place in the register of a slot with an undo at the overflow exit, and compares at the jump back to a loop head. A compare and the `if` or `while` after it become one `cmp` and one branch. `/` and `%` of two operands in [0, 2^32) use the 32-bit `div`. Each rule has a proof of equality over all 64-bit inputs (`tools/jit/rules/x64.rules`), and `jit-prove --search` finds new rules. The loop of `bench/sum.tcl` runs 10.9 million instructions in place of 18.9 million.
- **Fewer instructions for the step of `foreach`, the items of `lassign`, and the index of a list in the JIT on x86-64** (#2478): the step check of `foreach` in tier 2 is one `sub` with a cold undo. `lassign` in tier 1 compares the length with the constant index and adds a constant offset in place of a multiply. An index access in tier 1 checks the tag of the item in a register in place of a reload. Each rule has a proof in `tools/jit/rules/x64.rules`. `jit-prove` also has a model of arm64 (`tools/jit/rules/a64.rules`) for the rules of the arm64 back end.
- **Tier 2 of the JIT runs small procs inline in more loops** (#2480): the inline body reads a parameter in the register of its word and its literals as constants, so it fits in the registers of a loop that holds three variables. Before, such a loop called the proc. A loop of 1,000,000 calls of `proc f {x} {expr {$x * $x + 1}}` takes 7 ms in place of 46 ms, and tclsh 8.6 takes 251 ms. arm64 has no inliner yet.
- **Less clearing of new lists (#2486).** A command that fills a new list at once, such as `lreplace`, `linsert`, `lappend` on a full list, and a copy of a list, gets its block with only the unused part cleared. `lrepeat` makes one block in place of two.
- **A list of an object variable changes in place across method calls** (#2486): the link of a declared variable kept the cell owned, so `lset` in the next call writes in place, and `lset` with `end+1` on a path appends to the inner list in place. Havlak of Are We Fast Yet runs 0.58e9 instructions in place of 1.19e9 on x86-64, and its peak memory falls from 202 MB to 27 MB.
- **Faster array element reads**: `$a($k)` in a proc and in `expr` reads the array from its slot, with one lookup of the index (#2487).
- The interpreter dispatches with a pointer to the instructions: 12 to 14% fewer instructions with the JIT off on loops (#2487).
- **Faster `set a($i)` with an integer index**: a write to an array element in a proc makes no text on the heap for an integer index (#2487).
- **Faster `lrange` of a list variable**: `lrange $v first last` in a proc reads the list with no copy, and a list that the variable owns stays owned, so the next `lappend` or `lreplace` of it changes the list in place (#2487).
- **`switch $x` runs as bytecode**: a `switch` with a variable subject, no `--`, and one list of arms compiles in a proc, also for a subject that starts with "-" (#2487).
- `array`, `namespace`, and `string is` find a full subcommand name with one table lookup, in place of a compare with each name. A prefix still works as before. `array exists` runs with 37% fewer instructions, `namespace current` with 50% fewer, and `string is integer` with 29% fewer.
- **Faster `regexp` and `regsub`** (#2489): the pass that finds the capture groups runs as a lazy DFA, and so does the search after the first match and the search of an anchored pattern, when the threads have one start. Each transition keeps the compute units of the step that it replaces, so a script uses the same units as before. A log line with six groups takes about a third of the instructions that it took before.
- **Faster `lsort` of strings** (#2491): `lsort` and `lsort -nocase` of 256 or more strings sort the first 8 bytes of each string with a radix sort, then sort each run of equal prefixes by compare. The order is the same as before.
- **Faster `string tolower` and `string toupper` of ASCII text** (#2492): ASCII text maps one byte at a time, with no decode of the characters.
- **Faster calls from a namespace after many objects** (#2469). The command table now removes its tombstones in place after many removals. Before, a script that made and destroyed objects in a loop filled each free slot of the table with a tombstone, and each lookup of a name that is not in the table read the whole table. AWFY CD runs with far fewer instructions.
- **A namespace is a record (#2469).** Each namespace has a small record with its parent; the rare state (export patterns, `namespace path`, `namespace unknown` handler) hangs off it, in place of three tables by name. The record goes with its namespace. Scripts see no change. It is the first step of the namespace and object records.
- **A method links its declared variables to the cells of its object (#2469).** Each object keeps the cell of each declared variable that a method linked, and counts one link to it, so an unset keeps the cell. `::oo::Link` then makes the local of the method a link to that cell with no hash and no count of its own. Richards and DeltaBlue spend less time in the links of each call. The compute units and the memory count stay the same in the interpreter and the JIT.
- **A plain object keeps fewer bytes (#2469).** The methods, mixins, filters, variables, and properties of an object itself, and its cache of call chains, move to records that the object makes only when it has them. A plain object (`[C new]`) keeps no bytes for them, and its namespace name is one string, also the key of its command.
- **The table of commands:** each name is stored with its leading `::`, the form that `namespace which` and `info commands` give. A lookup takes the name with or without it, at the same cost as before.
- **A destroy of an object makes no garbage for the paths of the other namespaces (#2469).** The delete of a namespace made a new copy of the path of each namespace, also when the path did not change. With Tcl 9.1 each object has a path, so each destroy made one copy for each live object. Now a path gets a new list only when it names a deleted namespace.
- **Read an integer level of `upvar` and `uplevel` with no string.** A level such as the literal `1` of `upvar 1 $name v` is an integer value, and each call made its string form "1" in the heap. Now a level in range needs no string (ztcl#2469).
- **Compile nested loops in tier 2.** An outer loop with inner `for`, `while`, or `foreach` loops compiles as one region, so its passes no longer enter the inner loop from tier 1 (#2448).
- **A method call links the declared variables with no command (#2469).** A method whose declared variables have plain names no longer runs `::oo::Link` at the start of its body: the call links each name in the new frame before the body runs. Each such call counts one command less in the compute units, the same in the interpreter and the JIT. Line numbers and `info vars` stay as before.
- **A new object checks once if its class makes classes (#2469).** Each class keeps the answer for one epoch of the class graph, so a `new` no longer walks the superclasses and mixins of its class each time.
- **Fewer page faults for large lists (#2486).** The heap keeps a dead large block that holds addresses for its next use, as it kept a block of bytes. It does not clear a new mapping of the system, which is already zero. `lsort` of a long list then gets its buffers again with no new mapping.
- **A call that links a variable no longer slows down after many calls** (#2469): the count of links keeps an entry with the count 0, and removes such entries in one pass with a rehash. Before, each end of a call left a deleted entry in the table, and each search for a link probed most of the table. DeltaBlue of Are We Fast Yet runs with 18 percent fewer instructions, and Richards with 8 percent fewer.
- **The destroy of a TclOO object no longer slows down with the count of live objects** (#2469): the delete of the namespace of the object reads only the members of that namespace when the namespace has no child, no ensemble, and no command but `my` and `myclass`. Before, each destroy read every namespace, command, and global variable. The compute units of such a delete are deterministic and the same with and without the JIT: they count the variables and the commands of the namespace, not the entries of the whole tables. The namespace goes from the table with a swap, so `namespace children` can give the other namespaces in a new order.
| Havlak (1 1 0 N), x86 box | main ms | new ms | main instr | new instr | tclsh ms |
|---|---|---|---|---|---|
| 3 trees | 3771 | 1822 | 40.9e9 | 18.0e9 | 56 |
| 10 trees | 86501 | 22909 | | | 195 |
- **The destroy of a TclOO object in Tcl 9 mode no longer reads the namespace path of each live object** (#2469): the namespace index keeps the set of namespaces that a path names, and the delete of a namespace out of that set skips the scan of the paths. Each object of Tcl 9 has a path to `oo::Helpers`, so before, the destroy of an object read the paths of all the other objects.
- **The instances of a class share its call chains** (#2469): an object with no methods, mixins, or filters of its own uses the cached call chains of its class, so the first call of a method on a new object needs no walk of the classes. A new object or the end of an object that is no class no longer empties the chain caches.
- **A new command keeps the command caches** (#2469): a new object of TclOO, a new global proc, and a new coroutine with a global name no longer change the command epoch. Only a new command that a cached lookup can now find changes it. A loop that makes objects keeps the caches of its command sites and its tier 2 code.
- **A command site of a method keeps its command for each object** (#2469): a site with a name that starts with "::" is valid in each namespace, and a site in the namespace of an object is valid in the namespace of each other object while no such namespace has a command other than `my` and `myclass`. A method that runs on many objects then looks up each command one time.
- **A variable trace no longer slows other scripts**: a trace on a variable, or the wait of `vwait`, turned off the compiled code of each script of the interpreter. The code now stays on, and only an access of a traced variable takes the general path. A script that `vwait` runs now runs as fast as at the top level (#2483).

### Fixed

- **The wasm builds with threads and the wasm AOT runtime build again** (#1638): three changes of the core had broken them.
- **A nested `source` of the main script, and loops that catch `break`** (#2222): the `ztcl` program as tclsh takes the name of the main file away on its first `source`, so a nested `source` of the same file passes `break` and `continue` on as Tcl does. A loop that catches `break` or `continue` clears the command of the trace.
- **Fixes from ztcl#2222.** While the traces of a whole array run, an element access inside them skips the traces of the array, as in `TclCallVarTraces`. An alias into another interpreter makes an error of a `return` with levels left at level 0 (`command returned bad code: 2`).
- **`interp create` stops on a memory error while it gives a child its capabilities** (#2222): an allocation error or the end of the memory limit in the scripts that set up the child no longer goes by unseen.
- **after in Tcl 9:** a delay past the end of the monotonic clock in microseconds fails with `time too far away`, as in Tcl 9.1.
- **The unknown handler of a missing alias target runs at the global level.** When an alias names a command that does not exist, `auto_load` now gets the global command, as in Tcl, and not a command of the namespace of the caller.
The message of a background error with no `bgerror` goes to stderr, as in tclsh, not to stdout or nowhere. (#2383)
- `clock` reads a zone `:NAME` that ztcl does not have from the TZif file NAME in a folder of `::tcl::clock::ZoneinfoPaths`, as tclsh does. It reads with `file` and `open`, so an interpreter without them finds no file. The time of a rule of a POSIX zone takes hours up to 167, such as `M3.5.0/100`.
- **`clock` gives the results of Tcl on more inputs** (#2383): a scan with no `-format` follows the default locale of msgcat, so `02/29/1600` is a Julian leap day under `en_US`; the free-form scan takes `+596524 hours`, `1992-10-23T23:59`, and `1992-10-23 Z 23:59:59`, keeps the relative parts wide, and orders an ordinal month and a weekday after the relative days; `-format` scans greedy digits with spaces, a unique start of a month or day name, and `%E%O%` as text as Tcl 9.1 does; `-validate` takes the days of a month in the calendar of the date.
`info cmdcount` of an interpreter no longer goes down after an alias of a child calls back into it: the call keeps the count of the interpreter and adds its own commands. (#2383)
- **exit and exec on Windows:** `exit` gives the 32 bits of its value as the exit status, and `exec` reports another exception code of Windows as `CHILDKILLED pid SIGABRT SIGABRT`, as Tcl on Windows does.
- **auto_execok on Windows:** a built-in command of cmd.exe, such as `dir` or `copy`, gives `COMSPEC /c NAME`, as Tcl on Windows does.
- **A `return` in the body of `foreachLine` returns from the caller** (#2383): as in Tcl 9.1, not from `foreachLine` alone.
- **Tcl 9.1 handling of encoding folders and of `//` paths** (#2383): `encoding dirs` now decides where an encoding comes from: with a list set, only the `.enc` files of its folders are found, and the encodings of the build no longer stand in for a missing file. An encoding that nothing holds is looked up again when `encoding dirs` or `encoding system` changes, a file that is not an encoding file gives `invalid encoding file "NAME"`, and `encoding names` lists only the files of the folders. `encoding user x` gives the usage `encoding user ` of Tcl 9.1. In Tcl 9.1, `file split`, `file join`, and `file normalize` keep a leading `//name` as the root of a path, and `glob` keeps the two slashes of a pattern that starts with them.
- **info cmdcount:** a subcommand of `info` that Tcl runs through its ensemble counts as a second command, as in Tcl, also for `interp limit command`.
- **`info frame` after `append` to a literal script** (#2383): a script that a proc builds with `append` from a braced literal and runs with `uplevel` gives the line of a command after a backslash-newline as Tcl 9.1 does.
- **A time limit of a child ends a wait:** `after MS`, `vwait`, and `update` in a child with `interp limit time` stop at the limit, run its callback, and fail with `time limit exceeded` (`after`) or `limit exceeded` (`vwait`, `update`), as in Tcl. A child that a parent deletes while it runs keeps its own children until it ends.
- **Encoding errors of reads follow Tcl 9** (#2383): with the profile `strict`, a `read` that blocks stops at the invalid byte and gives the text before it as `-data`, and the next read meets the byte again. A channel that does not block returns that text first, and the next `read` gives the error with no `-data`; `gets` gives it with no `-data`. A CR before an invalid byte, with `-translation crlf`, is part of the error. `fcopy -size` counts characters, and the bytes of a binary input go to an output with an encoding as the characters 0 to 255.
- **`lseq Inf Inf` and `lseq -Inf -Inf` give the error `max length of a Tcl list exceeded`**, as in Tcl 9.1, in place of an empty list (#2383).
- **`lsort` follows Tcl 9.1 in three places** (#2383): `-nocase` folds the case of each Unicode letter, not only ASCII; a missing element of `-index end-N` is named as written; and an error of a `-command` proc adds the compare command to `errorInfo`.
- **On macOS, `file normalize` gives the case of the disk, and glob ignores case.** `file normalize` gives each name that exists with its case on the disk, and a glob pattern matches the names with no regard to case, as in tclsh.
- **The `makeFile` of the suite writes UTF-8 in Tcl 9 mode** (#2383): as tcltest of Tcl 9 does, so a test file with a non-ASCII character reads back under `LANG=C`.
In Tcl 9, the wrong # args errors of `msgcat::mcutil` name the command as it was called, as an ensemble does: `mcutil` after `namespace import`. (#2383)
- **Tcl_DStringAppendElement:** an element after text that ends with an escaped space and an opening brace gets its space, as in Tcl.
- **Array searches:** `trace add variable` on a missing element of an array stops the searches of the array, as in Tcl, where the trace makes the element.
- **tcl_wordBreakBefore and the other word commands:** `auto_load` makes a word command again after a script renames it to nothing, as in Tcl.
- **platform::identify on macOS:** gives the version of macOS, such as `macos26-arm`, and `platform::patterns` of such an identifier lists each older version and the `x86_64` identifiers, as in Tcl 9.1.
- **`tcl_platform(user)` is the name of the user ID in `/etc/passwd` on Linux**, as in tclsh, and not the value of `$USER` (#2383).
- **testregexp of the suite runner:** `-xflags` takes its flags from the first word after the options, as in Tcl, and the flag `c` gives the position from which a match could come with more text (reg.test reg-32).
- **The suite runner gives the extent of REG_EXPECT in `testregexp`.** The `t` flag of `-xflags` sets the last variable to the span from the last place where no attempt was live to the end of the text, as the C engine of Tcl does.
- **The encoding of a safe interpreter:** in Tcl 9 its errors name a subcommand, as in Tcl 9, and an alias keeps a `wrong # args` message whose usage has two forms, such as the one of `encoding convertfrom`.
- **In Tcl 9.1, a safe interpreter reads `~` in a path as a plain name**, as `file join`, `file split`, `file pathtype`, and `file tail` do in Tcl 9.1, where it gave the home folder of Tcl 8.6 (#2383).
- **A syntax error in a script:** the commands before the error run, and the trace of the error names the command with the error and its line, such as `("eval" body line 2)`, as in Tcl.
- **An unset of a traced array ends the links to its elements:** after `unset` of an array with a trace, a variable of `upvar` to one of its elements gives "upvar refers to element in deleted array", as in Tcl.
- **A delete trace finds its command during `namespace delete`:** `namespace which` in a delete trace gives the command of a namespace that a script deletes from outside, as in Tcl. A namespace that deletes itself while it runs still hides its commands.
- **zipfs:** `zipfs mkzip` writes an entry for the folder and each folder below it, and `zipfs unmount` fails with `filesystem is busy` while a channel reads a file of the mount, as in Tcl.
- **zipfs:** a file whose local header gives the zip64 size mark fails to open with `file size error (may be zip64)`, as in Tcl.
- **`zipfs mount` reads an archive with bytes after it:** the end record of an archive no longer has to end the file, as in Tcl, so an archive with data appended mounts.
- **zipfs:** `zipfs mount` of an archive that is a file of another mount reads it from that mount, as in Tcl.
- **`zlib deflate`, `zlib compress`, `zlib gzip`, `zlib stream`, and `zlib push` give the bytes of Tcl** (#2383). A new compressor follows zlib at each level 0 to 9, with the flushes of a stream and a preset dictionary. The gzip header has the OS byte and the XFL byte of zlib, and the keys `os`, `type`, and `crc` of `-header`.
- **zlib push:** `fconfigure` of a channel with a zlib transform lists `-checksum`, `-dictionary`, and `-header` after `-translation`, and a channel that writes gzip lists only `-checksum`, as Tcl does.
- **zlib push:** after the end of a stream, `chan pop` gives back the bytes that follow the stream, and a new transform reads the bytes the channel had read, so a second `zlib push` decodes the next stream of a file, as in Tcl.
- **A test of ended coroutines gives the same result on each run** (#2412): it clears the native stack before the collect, so an old word there no longer keeps a coroutine alive.
- **Match two more errors of Tcl.** The excerpt of an `expr` error counts a NUL as two bytes, as Tcl does, and a bad argument of `proc` has the error code `TCL OPERATION PROC FORMALARGUMENTFORMAT` (#2433).
- **Keep an error after a charge that ends at 0 catchable.** A count of 0 no longer makes each error uncatchable: only a limit that failed does. A loop under `interp limit` that catches an error ended with that error in place of the error of the limit (#2454).
- **`lset` stays in place after a link to an array element ends** (#2459): an `upvar` to an array element turned off the writes in place for the rest of the interpreter, so each `lset` after a read of the same list copied the whole list. The writes in place come back when the procedure that made the link returns.
- **A method reads an object variable again after an unset and a set.** The unset removed the global entry of the variable, and the cache of the object kept the old cell, so the method said `can't read "x"` (#2460).
- **An unset global variable frees its name (#2460).** `unset` of a namespace or global variable now removes its entry when no `upvar`, `global`, `variable`, or element link names it, so a script that makes a new name for each request and unsets it keeps no memory for each one. Before, each new name kept about 120 bytes of the live heap for scalars and 80 to 185 bytes for arrays, also after a full collection.
- **`compact` keeps the probes and the records of `ztcl::probe`** (#2461): a compact used to drop every probe and record. Now each probe moves to the new arena with its proc, command, and variable, and the records stay. A probed proc compiles again with its probes.
- **`ztcl::json parse` sizes its work buffers to the text** (#2464, #2465, #2466): a parse made buffers for 64 KB of text at each call, about 284 KB, also for `{}`. A small text now takes a few KB, so the collector runs less often: the parse of a small object is about 10 times faster when the program holds many values, and its pauses no longer grow with the heap.
- **thread::cancel -unwind ends a busy thread again (#2467).** A thread that ran a loop, also in a `catch`, kept running after `thread::cancel -unwind`, and `thread::join` waited forever. The stop, the unwind, and `thread::exit` of a thread now pass through each `catch` again, as before 1.0.0-beta.22 work on the compute limit.
- **`interp alias` over a command keeps its imports, and `rename` to the same name fails** (#2469): as in Tcl, an alias that replaces a command takes the imports of that command, and `rename a a` gives the error "command already exists".
- **A namespace variable made by its full name is in the namespace index** (#2469): `set ::ns::v` in a proc made the entry of the global frame with no note in the index, so the fast delete of the namespace of an object kept the variable, and a Debug build stopped in `oo.test` of Tcl 9.1.
- **Keep the call chain of each method of a class.** The plain instances of a class shared the call chains of their last 8 method names, so a class with more methods, such as the tasks of AWFY Richards, made a chain again at most calls. A hash of the method name now picks a set of 4 places out of 32 (ztcl#2469).
- **An integer past 2^53 compares with a double exactly.** `9007199254740993 > 9007199254740992.0` is 1, as in tclsh. The interpreter and tier 2 of the JIT rounded the integer to a double first, and called the two equal. With the double 9223372036854775808.0 (2^63) and an integer past 2^53, tclsh 8.6.14 gives the wrong order, and ztcl gives the true order: `9007199254740993 < 9223372036854775808.0` is 1 (#2475).
- **The same memory count with and without the observe service (#2484).** The check of a safe point that can collect writes zeros on the native stack below it first, so an old word of an earlier call no longer keeps a dead list alive for the collector.
- **The memory count of a script no longer depends on what the thread ran before.** An outermost script writes zeros on the native stack below its base, so an old word of an earlier script is no longer a pointer for the collector (#2484).
- **`glob` with a folder in its pattern finds the files under `--read-only` and `--write`**: the walk checks a run of names with no wildcard as one path, so a folder above the allowed folders no longer ends it (#2485).
- **`append` with several values runs a write trace once for each value**, as tclsh does, and the trace sees each step (#2490).
- **`lsort` puts a NUL in the order of Tcl** (#2493): `lsort -ascii` now sorts a NUL after each ASCII character and before each other character, as Tcl 8.6 does.
- **The build for macOS works again** (#2494): the swap of a mount folder on its fd number uses `dup2` on macOS, which has no `dup3`.
Folders of `--write` and `--read-only` follow their path: a file system mounted on a folder after the start, or a folder that a rename replaces, is seen as in tclsh.
- **Windows:** three Zig tests that skipped on Windows run there: the root
  folder of a script of the C API, the file capability of
  `ztcl::pty spawn -cwd`, and `file normalize` in host mode (#2496).
- **Windows:** with no `HOME`, `env(HOME)` is set from `HOMEDRIVE` and
  `HOMEPATH`, or else from `USERPROFILE`, as in Tcl (#2500).
- **Windows:** `zipfs mount` and `zipfs mountdata` refuse a mount point
  with a drive letter, `file stat` gives no `blksize` and no `blocks`,
  and a time set on a missing file of a mount says no such file, as in
  Tcl on Windows (#2502).
- **Windows:** `exec` of a program below the root folder gives it the
  name below the root as its first word, as on Linux (#2505).
- **Windows:** `socket -server -reuseport yes` lets more servers open the
  port, and `-backlog` sets the backlog of the server (#2506).
- **`interp recursionlimit` raises the nesting limit too** (#2508): the limit of nested scripts is at least twice the recursion limit, so a command substitution near the recursion limit runs, as in Tcl (stack-3.1). The limit of the native stack stays.
- **encoding:** in Tcl 9.1 mode, `-profile tcl8` keeps each surrogate half of UTF-8 and UTF-32 a character of its own, and `encoding convertto utf-8` gives a bad byte of a string as its character of cp1252, as Tcl 9.1 does (#2510).
- **lists:** in Tcl 9.1 mode, a `\u` escape of a high surrogate and one of a low surrogate after it in a list are two characters, as in a script and as in Tcl 9.1 (#2510).
- **gets:** on a channel that does not block, with `-profile strict`, a partial line with a bad byte gives the encoding error at once, as in Tcl 9.1 (#2511).
- A memory limit stops a large result of `interp eval` again, and a string that an embedder owns gets a copy when it goes to another interpreter (#2473).
- Main compiles again after two changes that landed together: the debug check of a loop reads the probes from the trace group.
- **The comment of a land names the right release:** the lander reads the tags of a release from origin, not from its checkout. A fetch of main does not bring a new tag, so after a release the comment named the release that was already out.
- **`tools/refdoc.tcl` reads the output of the examples as UTF-8**, so a host with no UTF-8 locale gives the same results (#2383).
- **`info frame` after `append`: only a literal with a backslash-newline** (#2383): the line of a script built from a literal counts the backslash-newlines of the literal only when the literal itself has one, so a short word such as `set` at the start of a script moves no line.
- **`info frame` gives the lines of nested procs** (#2383): a proc defined in the body of another proc, and a command of a script that `subst` made from a literal word, have the source line that Tcl gives them, with the backslash-newlines of the outer body counted.
- **package unknown in Tcl 9:** the script gets the requirement `0-` when `package require` gives no version, a code other than ok or error is the error `bad return code: N`, and the trace of an error names the script. The lines of an `ifneeded` script count from its start.
- **Execution traces on ensemble subcommands:** a trace on a command such as `::tcl::string::equal` runs for `string equal` too, and the command runs under its trace.
- **Match the patterns of `case` with Tcl.** A pattern word of less than two items is one pattern as it is: an empty word matches the empty string (#2433).
- **dev tool:** the tests of `./dev queue` and `./dev coord` read real
  issue states with `gh`, with no fake `gh`, so they run on Windows
  (#2434).
- **./dev coord tick:** a line of the events log that ends with CR LF, as a writer on Windows ends it, loses its CR, so the rules match it as on Linux.
- **file normalize:** on Windows the drive letter of a normal path is in
  upper case, as in tclsh: `file normalize c:/x` gives `C:/x` (#2438).
- **A browser of `ztcl::cdp` ends with ztcl (#2456).** When ztcl ends with no `ztcl::cdp close` (by `exit`, an uncaught error, `SIGTERM`, `SIGHUP`, or `SIGKILL`), the browser of `ztcl::cdp launch` and of `ztcl::browser` now ends, and its profile folder goes, on Linux and macOS. A small shell watches ztcl through a pipe that the OS closes when ztcl ends.
- **info hostname:** on Windows, with the capability `env` or `socket`,
  `info hostname` gives the name of the machine in lower case, as
  tclsh does, in place of `localhost` (#2479).
- **Tests:** the test of the `read_only` and `write` folders of a project
  passes on Windows, where a relative folder joins with `\` (#2481).
- **auto_load:** `auto_load`, `auto_import`, and `namespace import` read
  the `tclIndex` files of `auto_path` again, also at the first lookup
  (#2501).
- **lsort:** with Tcl 9, `lsort -ascii` sorts a NUL before each other
  character again; the order of Tcl 8.6 (#2493) stays for Tcl 8.6
  (#2503).
- Remove the token files of the observe tests that a commit added to the root of the repository, and ignore them.
- **The error code of a stream that needs a dictionary.** The number in `TCL ZLIB NEED_DICT` came from memory that was freed, so the error code could hold garbage bytes. It now holds the Adler-32 of the dictionary.

## v1.0.0-beta.21 (2026-12-14)

Tcl 9.1 compatibility of zipfs, the Safe Base, `info frame`, `subst`, and the errors of many commands, found by a fuzz test against tclsh; the channel types of C packages as drivers of the channel layer; grapheme clusters and right-to-left text in the line editor of the shell and in `ztcl::tui`; `append` of long strings with no copy; and a tensor kernel split over the CPUs by default.

### Added

- **`ztcl::avr` and `ztcl avr`, native code for AVR boards:** a script in a subset of Tcl compiles to AVR machine code for the ATmega2560, the ATmega328P, the ATmega1284P, and the board of the Creality CR-10 V3, with no interpreter on the chip. `ztcl avr build` writes an Intel HEX file for avrdude, and `ztcl avr run` runs the code in a simulator of the chip. A command outside the subset is an error at compile time, with its line and a hint. The board `cr10v3` holds its heaters low and its stepper drivers off, and a script that uses one of those pins does not compile; `ztcl::board::claim stepper` frees the stepper pins for a script that drives a motor (#9). The subset has lists: `lappend`, `lindex`, `llength`, `lset`, and `foreach`, with a size that the compiler computes from the loops, and an error at the line of a `lappend` with no bound. The stock display of the CR-10 V3 takes text: `ztcl::board::lcd clear`, `ztcl::board::lcd goto ROW COL`, and `puts lcd TEXT`, and the simulator shows the display with `ztcl avr run -lcd`. It has `switch`, and `scan C %c` gives the code of a character. A project of kind `firmware` names its board, and `ztcl build` writes its HEX file. `ztcl firmware` uploads a HEX file through the STK500v2 bootloader of the board, with no avrdude, and checks it; `ztcl firmware -read FILE` saves the flash. The display draws graphics: `lcd pixel`, `lcd line`, and `lcd fill` change a frame in the SRAM, and `lcd show` sends its changed rows. `ztcl::board::stepper NAME -axis y` makes a command for a motor that runs in the background from a timer interrupt, with a speed-up and a slow-down and a new target at any time (`moveto`, `move`, `position`, `busy`, `stop`, `zero`), and `ztcl::board::encoder NAME -a PIN -b PIN` reads a knob in the background, so no click is lost.

  The display has shapes: `lcd rect` and `lcd circle`, each with `-fill`, `lcd arc` with the angles of Tk, and `lcd invert`. The shapes are procs of the subset in `src/avr/lcd.tcl`, which the compiler links only when a script uses them, and they clip at the edge of the display.

  `lcd text X Y STRING ?-font small|big?` draws text in the graphics, with a 5x7 proportional font in flash and tabular digits. The font goes into a program only when the program draws text.

  `ztcl::board::pwm PIN DUTY` sets the PWM of a timer pin, 0 to 255 at 976 Hz, on timers 2 to 5. On `cr10v3`, `ztcl::board::claim fan` frees the two fan pins.

  `examples/avr/` has five small projects, each with a README and its wiring: a stepper, an endstop that homes an axis, a knob that drives a stepper, the display, and a fan. The page of `ztcl::avr` has a path from a new board to a turning motor, and the boards with their pins.
- **The line editor of the shell moves by grapheme clusters:** a flag, an emoji with VS16, and a conjunct of an Indic script move and delete as one character, and their widths follow the terminal (#2423).
- **`ztcl::tui` with Hebrew and Arabic:** the text of a label or a button goes into the cells in visual order, from the bidirectional algorithm of UAX #9, so a terminal with no bidi of its own shows the words as a reader reads them (#2423).
- **`ztcl::tui` with wide and combined characters:** a cell holds a grapheme cluster, and a wide cluster, such as a Han character or an emoji, fills two columns, so a frame keeps its border in place. A combining mark goes into the cell of its letter. `tui::snapshot` and its picture give each cluster once (#2423).
- **The line editor of the shell writes right-to-left text in visual order:** a Hebrew or Arabic word shows the right way round in a terminal with no bidi of its own, such as the Terminal of macOS, with mirrored brackets, and the cursor stays on its letter. The editor sets the explicit mode of bidi (CSI 8 l) while it runs, so a terminal that reorders text itself does not reverse it a second time (#2426).
- **`tcl::unsupported::representation`** (#2437): gives the kind of a value in the form of Tcl, with a refcount of 1 and pointers of 0x0, so the output is the same on each run. The tests of Tcl 9.1 and Tk 9.1 that check the kind of a value can run.
- **Command reference:** each option that the synopsis of a subcommand names has an `option` entry with a type and a summary. `./dev check` and `tools/refdoc.tcl lint` fail for a synopsis option with no entry (#2441).
- **ztcl::typeset:** A link to a heading by the anchor of the HTML of ztcl::markdown, such as `#one-two` for "One & Two", goes to the heading, as the anchor of GitHub (`#one--two`) does. A site and its PDF from the same files have the same links (#2444).

### Changed

- **`cd` in libztcl moves the folder of the process, as in Tcl** (#1635): `Tcl_FSGetCwd` and the path slots of C with a relative path see the folder of the last `cd`, and `pwd` sees a `Tcl_FSChdir` of C. The `ztcl` program and the default interpreter keep a folder for each interpreter, as before.
- **`append` grows a long string at its address** (#1641): a string of more than 1 MiB that outgrows its block gets more pages after it, with no copy, on a 64-bit host. Five appends of 1 MB to a string of 1 MB take 1.7 ms in place of 4.5 ms on a Raspberry Pi 5.
- **The `ztcl` program and ztk split a `ztcl::tensor` kernel over the CPUs by default** (#2101): `--tensor-threads` is the count of CPUs, at most 8, in place of 1, so `ztcl::speech` gives live text about 2.6 to 3.2 times faster on a Raspberry Pi 5. An embedder keeps 1 thread by default.
- **The channel types of C packages are drivers of the channel layer** (#2307): in the native path, each layer of a channel of a C package has a channel of ztcl whose driver calls its procs, so scripts and C code share one set of buffers. `Tcl_WriteChars` gives the count of bytes after the encoding, `Tcl_Read` gives the bytes with no encoding, and `Tcl_NotifyChannel` runs the handlers of the scripts at once, as in Tcl.
- **Reflected channels use a driver interface of the channel layer** (#2307): `chan create` channels reach the channel commands through one table of methods, which the channel types of C packages will use next. No change of behavior.
- **The docs site builds with Flight Manual 5aad454** (#2410): a training of the model of meaning that ends at its time limit keeps the last model, and the build goes on.
- **A safe interp of the Tcl 9.1 mode hides the commands that tclsh 9.1 hides** (#2427): its own `clock` with `tcl:clock:add`, `tcl:clock:format`, and `tcl:clock:scan`, `tcl:encoding:system`, `tcl:file:home`, `tcl:file:tempdir`, `tcl:file:tildeexpand`, `tcl:info:cmdtype`, `tcl:info:nameofexecutable`, and `tcl:unsupported:corotype`. It has only the alias `clock`, and `info nameofexecutable` is refused, as in tclsh 9.1. The 8.6 mode is as before.
- **`dict` is as fast as before the prefixes of its subcommands** (#2428): an exact subcommand such as `dict set` skips the search of the prefixes.
- **Safe interpreters:** at API 9.1, `safe::interpCreate` keeps `file` hidden and gives the child an alias to it, as Tcl 9 does; at API 8.6 the child still has `file` as a visible command (#2451).

### Fixed

- **WebAssembly builds** (#1635): the wasm library and the WASI program build again. The current folder of the process does not exist on these targets, so `cd` there no longer asks the host for it.
- **A write after a read on a file of `r+` goes to the place of the read:** after `gets`, `puts` wrote at the end of the bytes that the channel had read ahead. It now writes after the line, as in Tcl (#2383).
- **Names of a zip archive with a drive or a slash at the start:** `C:/src/a.txt` and `/src/a.txt` in an archive are `src/a.txt`, as in Tcl 9.1. Before, a mount of such an archive kept `C:` in the path or failed (#2383).
- **`zipfs info` of a mount point:** it gives the archive, two sizes of 0, and the offset of the archive in its file, as in Tcl 9.1 (#2383).
- **zipfs with a mount on the root:** a folder above another mount is a folder, so `zipfs find` and `glob` go into it, as in Tcl 9.1 (#2383).
- **Nested mounts of zipfs:** a file of an earlier mount stays when a later mount goes on a folder below it, and the folder shows the names of both mounts, as in Tcl 9.1 (#2383).
- **zipfs paths as in Tcl 9.1:** `file owned` gives 1 on each path of zipfs, `glob -dir .` in a folder of zipfs keeps the `./` of each name, and `zipfs mount` gives the normal path of an archive mounted by a relative path (#2383).
- **coroutine:** an ended coroutine no longer keeps memory (#2412). The
  scan of a stack kept the next stack, and the free lists of frames and
  cells kept the old locals of ended calls. 200 ended coroutines that
  build a large dict now leave 15 MB live, not 131 MB.
- **info frame:** a command in a proc whose body is a variable gets the line
  that Tcl gives (#2413, #2414, #2415): a command in an arm of `switch` with
  no `--`, in a `switch` inside `catch`, or in a braced `expr` of more than
  one line.
- **info frame:** a command in an arm of `switch` with no `--` gets the
  line it is on, as in Tcl (#2413). An arm with the same text as an arm
  that ran before got the lines of that arm.
- **subst:** a break, a continue, or a return in a command of the index
  of a variable acts on that variable, as in Tcl (#2417).
  `subst {a $v([return x]) b}` is `a x b`, and the script goes on.
- **read:** `read $f N` on a channel with an encoding of a table, such
  as iso2022-jp, gives N characters when the input has CR LF line ends
  (#2418). It gave one character less for each CR LF before the count.
- **C API tests on Windows:** the unit test of `Tcl_GetEncodingNameFromEnvironment` expects `utf-8` on Windows, where the name comes from the code page, as in Tcl (#2419).
- **http (Tcl 8.6 API):** a binary body that goes to `-channel` keeps
  its bytes on Windows (#2421). The channel gets `-translation binary`,
  as in Tcl, so a LF of the body gets no CR.
- **`-errorline` of `catch` and of `return -options` follow Tcl in a proc** (#2424): the line of a `catch` in a proc counts from the first line of the body, and a `return -options` with `-errorline` gives that line to the procedure in the trace, so a caught error that a proc throws again names the line of Tcl.
- **The unit test of file commands with no root folder runs on each platform** (#2425): it checks that the commands do not panic, and checks the answers of Windows only on Windows.
- **Windows:** a file command in an interp with the capability file and
  no root folder gives an error, as on Linux (#2425). It panicked in
  `file exists` and `file stat`.
- **The unit test of `Tcl_WinTCharToUtf` expects the form of the API level of the build** (#2429): at Tcl 9.1, a character above U+FFFF comes back as one character, so `zig build test -Dcext=true` passes again.
- **file, ~:** with a root folder, a `$env(HOME)` that is the host path
  of the root, or of a folder in it, is that folder in the jail, so `~`
  names it, as in tclsh (#2431).
- **SDKs:** the page of the SDKs names the archive of libztcl for Tcl 8.6,
  `libztcl8.6-VERSION-TARGET.tar.gz`, beside the default of Tcl 9.1
  (#2432).
- **Errors of expr, case, throw, upvar, rename, and the option lookups** (#2433): `expr` through a computed command name joins its words as `concat` does; an empty option word of `lsort`, `lsearch`, `subst`, and `lseq` is ambiguous; `case` runs a matching body before it reports a last pattern with no body; `throw` with an empty type has the error code of Tcl; `upvar` at the global level names a level word of digits; and `rename` names the command as given; and `unicode tonfc` and its kin name a bad option word. Each matches tclsh 8.6 and 9.1.
- **interp:** In a safe child with the capability `package`, `package require` of a missing package fails with "can't find package NAME", as in Tcl. Before, it named the handler of the library, which a safe child does not have (#2443).

## v1.0.0-beta.20 (2026-12-14)

Tcl 9.1 compatibility of `clock`, zipfs, the Safe Base, and TclOO; command values that stay through `{*}`, `eval`, `uplevel`, and traces; `thread::create -isolation process` in a guest of `ztcl::vm`, and the guest agent as an asset of the guest image; `ztcl::audio play FILE` and underrun counts; PDF images and documents for hosts in Zig; fixes on Windows for `exec`, `NUL`, and wasm folders; and a C API that keeps the reply of a command in each thread.

### Added

- **`ztcl::audio play FILE` on the audio engine:** a host with no player of its own, such as the `ztcl` program on macOS, Linux, and Windows, plays a file on the engine. `play` starts the device `default` when no device is set, and gives the id of a voice, such as `voice2`, for `stop` and `volume`. `-volume` is the gain of the voice, and `-loop` plays the sound again. The end of the voice unloads the sound (#1140).
- **`{xrun COUNT}` on Android:** the AAudio output of `ztcl::audio` gives its underruns to the `-command` of the engine as `{xrun COUNT}`, from `AAudioStream_getXRunCount` (#1140).
- **`{xrun COUNT}` of `ztcl::audio`:** the `-command` of the audio engine gets `{xrun COUNT}` when the output of the device `default` lost buffers, with the count since the last `xrun`. ALSA and WASAPI count their underruns, and CoreAudio counts a buffer that it could not fill and, on macOS, each overload of the device (#1140).
- **The kernel of the guest of `ztcl::vm` has cgroup v2 and Landlock**, so `thread::create -isolation process` can run in a guest. A KVM test checks the controllers, the limits of a child cgroup, and Landlock. It reaches users with the next guest image release (#1315).
- **`thread::create -isolation process` runs in a guest of `ztcl::vm`** as root with no systemd: the isolation turns on the cpu, memory, and pids controllers of the root cgroup, and root owns the files of the guest archive, with mode 0755 on `/`. Before, the root of a new user namespace could not pass through `/`, and the isolation failed at the id maps. A KVM test runs an isolated thread in the guest (#1315).
- The count of the characters of a C string, as Tcl_NumUtfChars and Tcl_GetCharLength give it, is a function of the core (`stringcmd.charCountTcl`), and valid UTF-8 takes its vector count (#2294).
- **The GPU memory limit of `ztcl::tensor` in a proc:** a loop in a proc that makes a GPU tensor in each pass keeps to the GPU memory limit in each build, the native build with the JIT included. Its test now runs in each build, not only in a build with the precise collector (#2333).
- **Guest image: the agent and more kernel options** (#2341): the release of the guest image has the agent as the asset `ARCH-ztcl-agent`, and the signed manifest lists it in the field `agent`. The guest kernel adds ext4, inotify, `udmabuf`, and `vgem`, for a root disk of a distribution.
- **A training loop of `ztcl::tensor` tapes keeps its memory flat** (#2348): `tape params` and `tape grads` build their dicts with `foreach`. With `dict map`, a loop of tapes kept about 24 MB of each step alive, and the training of the search model of Flight Manual went past the limit of 2 GiB.
- **`ztcl::wasm` folders in a root on Windows (#2357):** a module with the WASI option `dirs {/ .}` opens files in a root folder with the path rules of Windows. Before, each open of a file at the top of the root gave ENOTCAPABLE. `ztcl build` names the files of a finding with `/` on Windows too, such as `rust/src/main.rs`.
- **`exec` redirections to `NUL` and the depth of nested calls on Windows (#2357):** in host mode, `exec ... >NUL` and `2>NUL` write to the null device of Windows. Before, each gave "couldn't write file "NUL": permission denied", so `ztcl::browser` could not start a browser. A script run by `ztcl` on Windows reaches the recursion limit of 1000 in the interpreter and in the JIT. Before, the interpreter stopped at 991 nested calls.
- **A Windows program of ztcl loads user32.dll, gdi32.dll, and shcore.dll only for `ztcl::screen`** (#2378): `ztcl::screen` loads these DLLs from the folder of the system at its first call. Before, they loaded at the start of each program.
- `Tcl_GetEncodingNameFromEnvironment` and `Tcl_GetEncodingNameForUser` read LC_ALL, LC_CTYPE, and LANG, as Tcl does, and no longer always give utf-8.
- **`clock scan` of Tcl 9.1 checks a day of the year:** a format with a month, a day, and `%j` that name two days fails with `ambiguous day`, as `-validate` of Tcl 9.1 does (#2383).
- **`%Es` of Tcl 9.1:** `clock format` and `clock scan` read and write the seconds of the local time of the zone. A `%z` at the end of the text is optional, and `%j` with `%G` checks the day against the ISO year (#2383).
- **`clock scan` free form of Tcl 9.1 checks a skipped time:** with `-validate`, a local time that a change to daylight time skips fails with `invalid time (does not exist in this time-zone)`, as a scan with a format does (#2383).
- **`clock scan` free form of Tcl 9.1:** 12 or 14 digits are `YYYYMMDDhhmm` or `YYYYMMDDhhmmss`, a year of two digits takes the century of `clock configure`, and a scan with no field of a time starts the day of `-base` (#2383).
- **`clock scan` of Tcl 9.1 splits a run of digits:** a numeric field takes fewer digits when the next fields of the format need them, as the look-ahead of Tcl 9.1 does: `clock scan 111 -format %d%m%y` gives January 1, 2001 (#2383).
- **`clock scan` of Tcl 9.1 reads a short month:** `%b` and `%B` take the start of one month name only, such as `Ja` for January, and `%J`, `%EJ`, and `%Ej` take a sign (#2383).
- **`clock` of Tcl 9.1 takes `now` and gives the messages of Tcl 9.1** (#2383): `clock format now` and `clock add now ...` use the current time. A bad clock value gives `bad seconds "foo": must be now or integer`, an option given twice gives `doubly present`, a bad option has the option in its error code, and a time zone name that is a path out of the zone folder is `not valid`.
- **POSIX zones with day-of-year rules:** a zone such as `EST5EDT,J60,J300` or `EST5EDT,59,299` works in `clock`: `Jn` counts from 1 and skips February 29, and `n` counts from 0 (#2383).
- **`clock scan` of Tcl 9.1 ranks the groups of fields:** a Julian day wins over the other fields, a month and a day win over a day of the year, and those win over a weekday, in any order of the format. A day of the week must match the day of `%s` (#2383).
- **`clock` of Tcl 9.1 range errors:** `clock format` of a time past 0x00F0000000000000 seconds, and a value out of 64 bits, fail with the code `CLOCK badOption` and the word. A scan of `%s` out of 64 bits and of a Julian day past `-max-jdn` fail with `CLOCK dateTooLarge`. An error of the free form keeps its columns and has the code `TCL VALUE DATE PARSE` or `TCL VALUE DATE MULTIPLE` (#2383).
- **`clock scan` of `%EJ` and `%Ej`:** Tcl 9.1 reads a Julian day with a fraction of the day, from midnight with `%EJ` and from noon with `%Ej`. The time of the fraction wins over the other fields of a time (#2383).
- **`clock` reads and writes Julian dates and stardates as Tcl 9.1 does** (#2383): `%EJ` and `%Ej` give the Julian day with its fraction, and `%J` gives 7 digits. A scan of `%Q` rounds the day of the year to the nearest day and reads each digit of the fraction of the day.
- **`clock scan` of Tcl 9.1 checks the years:** a year and an ISO year that differ fail with `ambiguous year`, the ISO year is checked first, and `%C` alone is no year. `%EJ` or `%Ej` and `%s` take the last one. The messages of a bad option and of `wrong # args` name `-validate` as Tcl 9.1 does (#2383).
- **`clock scan` of `GMT+1000`:** the free form of Tcl 9.1 reads a zone with an offset right after it, such as `GMT+1000`, `GMT-1`, or `CET+1000` (#2383).
- **`info cmdtype` of a zlib stream:** the command of `zlib stream` gives `zlibStream`, as in Tcl 9.1 (#2383).
- When `bgerror` fails, the hidden `bgerror` of a safe interpreter gets the errorInfo and errorCode of the background error.
- In Tcl 9.1 mode, `info complete` gives 1 for a command whose array index has no close paren, as Tcl 9.1 does.
- **A new interp has no errorInfo and no errorCode** (#2383): the setup of the clock and of TclOO in Tcl 9.1 mode set them with a caught error. init-0.1 of the Tcl 9.1 suite passes again.
- **`oo::object varname` of a link gives the name of its target in Tcl 9, and `info object isa object` gives 1 in the unset traces of a destroy.** Both as in Tcl 9.1 (oo-19.5, oo-11.8).
- **`safe::interpConfigure CHILD -OPTION` gives the errors of Tcl**: an unknown option gives `bad flag "-OPTION", must be one of` and the table of the options, and a get of `-noStatics` or `-nestedLoadOk` is an error, as in Tcl 8.6 and Tcl 9.1. `safe::interpInit` of a child of `interp create` no longer fails with `can't rename to "::tcl::UnknownBuiltin"`.
- A command in the index of a variable of `subst` gets its line from `info frame`, as a command of the text does.
- **The suite runs zipfs.test with its zip files** (#2383): `./dev suite run` copies the folder `zipfiles` of the tests of Tcl into the root of zipfs.test. With Tcl 9.1, the file passes 78 tests, up from 47.
- The 9.1 suite gives a bucket to each test that it skips for a test command, a Windows program, or a constraint that tclsh 9.1 skips too.
- **Tcl 9.1 mode provides the package tcl::oo** (#2383): with Tcl 9.1, ztcl provides TclOO and tcl::oo 1.3.1, and `oo::version` is 1.3, as tclsh 9.1. With Tcl 8.6, TclOO stays 1.1.0. In a definition namespace of `oo::define`, a unique prefix of a command of the namespace names it, as in Tcl.
- **The suite runner keeps the frames of tcltest under the compute guard** (#2383): `testguard -onlimit` calls `RunTest` and adds no command between the body and `uplevel 1 $script`, so `info frame` gives the levels of tcltest again (info-22.8).
- **`file attributes` and `file system` know the paths of zipfs** (#2383): `file attributes` of a path of `//zipfs:/` gives `-archive`, `-compsize`, `-crc`, `-mount`, `-offset`, `-permissions`, and `-uncompsize`, and a set is "unsupported operation". `file system` gives `zipfs zip`. A bad CRC, bad deflate data, and an `open` of no file give the messages of Tcl 9.1.
- **`cd` enters a zipfs mount, and `zipfs list` and `zipfs find` give the paths of Tcl 9** (#2383): after `cd //zipfs:/app`, `pwd` gives that folder and a relative path is a path of the mount. `zipfs list` names each mount point, and `zipfs find` walks the folders above a mount point and the hidden names, on a path of the table or of the host.
- zipfs gives "invalid CRC" when the local header of a file has another CRC than the central folder, as Tcl 9.1 does.
- **`zipfs mount` and `zipfs mountdata` give the mount point** (#2383): as in Tcl 9.1, each gives the canonical mount point, such as `//zipfs:/data`, and `zipfs mount` names the archive of `zipfs mountdata` "Memory Buffer". With Tcl 9.1, `zipfs mount` takes a password as its third argument.
- **A script unmounts its zipfs mountdata, and a UNC path is no mount point** (#2383): `zipfs unmount` of a mount of `zipfs mountdata` works, as in Tcl 9.1. Before, it gave "is a mount of the program". `zipfs mount` and `zipfs mountdata` at a path that starts with `//`, such as `//unc/share/foo`, fail with `Invalid mount path`.
- **`zipfs mount` reads an archive with the traditional encryption of PKWARE** (#2383): the password is the last word of `zipfs mount`. A read of an encrypted file with no password or a bad password fails with the messages of Tcl 9.1.
- **zipfs gives the errors, stat, and access of Tcl 9.1** (#2383): a bad archive gets the message and the error code of tclZipfs.c, such as "wrong header signature" or "short file count". A mount on the root finds its files. In Tcl 9, `file stat` of an entry has its DOS time as local time, the mode 0555, and 0 for the inode, links, device, block size, and blocks. A zipfs path is never executable. A file of a mount is writable. A write that zipfs does not do gives "operation not supported". A delete of a missing path or a mkdir of a folder that exists does nothing. `file dirname` of a name at the root gives `//zipfs:/`. A mount on a busy point names the archive there. zipfs.test of 9.1 goes from 377 to 449 passes.
- **A script writes a file of a zipfs mount in memory** (#2383): `open` of a file of a mount with `w`, `a`, `r+`, `w+`, or `a+` gives a channel, and its close keeps the new data for the reads of the mount until the unmount. The archive does not change. A new file gives "operation not supported", as in Tcl 9.1.
- **The suite tools run their scripts with --scripts** (#2385): the Tcl suite, the tcllib suite, and the JIT scan run tcltest.tcl, the test file, and tcltest-end.tcl in one interpreter with `ztcl --scripts`.
- **`info nameofexecutable` gives the path of a program of `ztcl build`** (#2386): a program of `ztcl build`, and a project under `ztcl run`, got an empty text. Now they get the path of the program, as a script under `ztcl` does.
- **`ztcl::browser` and `ztcl::cdp` start a browser at a path with a space** (#2387): the `-chromium` option of `ztcl::browser configure` and the `-chrome` option of `ztcl::cdp::launch` are one path. Before, ztcl cut the path at the first space, so the usual path of Chrome on macOS failed.
- **`package require tcltest` works in a file of `ztcl test`** (#2388): the tcltest of `ztcl test` provides the package tcltest, version 2.6.0 with Tcl 9 and 2.5.9 with Tcl 8.6, as the tcltest of tclsh. Before, a test file that started with `package require tcltest` failed.
- **`open NUL` on Windows (#2390):** in host mode, `open NUL` opens the null device of Windows for reading and writing, as in tclsh on Windows. The names `nul`, `//./NUL` and `\\.\NUL` open it too. Before, each gave "permission denied". A root has no devices, so `open NUL` there still gives "permission denied".
- **`ztcl help [COMMAND]`, and `--` after the flags of `ztcl run`** (#2391): `ztcl help` prints the usage, and `ztcl help COMMAND` the usage of the command; a file named help in the folder still runs as a script. A `--` after the flags of `ztcl run` ends them and is no word of argv. `ztcl doc --help` exits with 0. A new check, cli-table, runs each subcommand with `--help`, each capability with `--` and words after a script in a folder with a space, and names of `doc` and `help`.
- **A check compares a script under `ztcl run` and as a built program** (#2392): the new check build-same of `./dev check` runs one project with `ztcl run` and as the program of `ztcl build`, and compares argv0, argv, argc, info script, a proc of a file of the project, info nameofexecutable, and the exit code.
- **A command value with no name** (#2395): `Interp.commandValue(text, f, ctx)` gives a string whose text is `text` and that runs the native command `f` with no lookup. `eval`, `uplevel`, `after`, and a list whose first item is the value run `f`. `info commands` does not list it, and the collector keeps the command while the string lives.
- **A command value stays through `{*}` and through `eval` with more words** (#2398): `{*}$cv moveto 0.5` and `eval $cv x` run the command of the value with the other words as its arguments, with no new parse of its text.
- **A command value stays through `uplevel` with more words** (#2398): `uplevel ?level? $cv a b` runs the command of the value with the other words as its arguments, as `eval $cv a b` does.
- **A D-Bus message goes out after a read that used up its deadline** (#2399): a write of the D-Bus client of Linux first tries to send, and waits only when the socket is full. A reply right after a read at the end of its time limit failed with a timeout before.
- **A trace runs a command value as its command** (#2400): `trace add variable`, `command`, and `execution` call a command value, or a list that starts with one, with the trace words as more words. The text of the value is not parsed.
- **The command reference of `clock`, `zipfs`, and `package`:** the errors of the reference follow the messages of Tcl 9.1 that ztcl now gives: `bad seconds "x": must be now or integer` for a clock value, the zipfs errors of a mount, and the error of an `ifneeded` script that fails. `%Q` of `clock format` gives the stardate (#2402).
- **An ended coroutine gives back its memory.** It keeps no stack, frame, or word list, so 200 ended coroutines keep 8 MB in place of 216 MB (#2403).
- **`regexp` on a long text with a character outside ASCII works under a memory limit.** The matcher allocates only the size of the text (#2404).
- **`info coroutine` gives the new name after a rename of the coroutine** (#2405).
- `ztcl_eval` collects after an eval that grew the heap by 4 MiB, so the WebAssembly memory stops growing when a host evaluates a big script again and again.
- **The interactive shell names the flag of a capability that is off.** After `can't find package platform`, or `invalid command name "exec"`, the next line says which `--allow` flag turns it on, as the report of a script of the `ztcl` program does. The `ztk` shell gets the same line.
- `ztcl.pdf.display.imagePixels` gives the RGBA pixels of an image of a PDF page, with the color spaces of the display list, the `Decode` array, image masks, and a soft mask of the same size. A DCT image comes back as its JPEG bytes. The canvas of ztk draws the images of a page with it (ztk#1756).
- A host in Zig gets the document of a handle of `ztcl::pdf` with `ztcl.pdf_cmd.readDocument`, and reads its display list with `ztcl.pdf.display.page`. The canvas of ztk draws a page with it (ztk#1756).
- A target of `macos`, `windows`, or `linux` in a project file takes the key `arch`: the CPUs of a build, `x64` and `arm64`.
- Each thread has its own reply of a C command. Two interps on two threads, each with a command of C, no longer get the result of the command of the other thread (ztk#2383).

### Changed

- **The Safe Base has the sync mode and the library of Tcl 9.1** (#2383): `::safe::setSyncMode`, `-autoPath`, and `::safe::DetokPath`. The sync mode is off by default in 9.1. A safe child gets the library procs of Tcl, so `auto_load`, `package require` of a pkgIndex.tcl file, and Tcl modules work through its aliases. A module path of the parent joins the access path of the child. A safe child gets the full `package`. safe.test of 9.1 goes from 58 to 102 passes, and of 8.6 from 71 to 77.
- **Each word after the script of `ztcl` goes to ::argv, as in tclsh** (#2385): `ztcl script.tcl x --out y` gives the script the argv `x --out y`, and `ztcl a.tcl b.tcl` gives a.tcl the argv `b.tcl`, and a -- stays in argv. Before, a word with -- or a NAME.tcl after the script made ztcl read the words as its own flags and scripts, with an empty argv. The flags of ztcl come before the script. To run more scripts in one interpreter, put `--scripts` before them: `ztcl --scripts a.tcl b.tcl`.
- **The consent of a project names the folder of the project** (#2393): `consent.askProject` takes the folder of the project file. A program that runs a project in another folder, such as `ztk run FOLDER`, names the project file of that folder in the question, and stores the answer for it. Before, the question named and stored the current folder.
- **libztcl targets Tcl 9.1 by default:** the kit of 9.1 has the headers of Tcl 9.1, a stub library, and a `tclConfig.sh`, and a TEA extension builds and loads against it. `-Dtcl-api=8.6` builds the library of Tcl 8.6, and the release ships both (#2401).

### Fixed

- The unit tests of a glob of a case and of file link pass when .zig-cache is a link to a shared cache, also on Windows (#2357).
-  `fileevent readable` fires again after `chan configure -translation` while a partial character waits in the input, and `fcopy` sends its output before each read, as Tcl does (#2383). Before, io-39.17 and io-53.12.1 of the Tcl suite waited for ever.
- `dict` takes a unique prefix of a subcommand, such as `dict getd`, as Tcl does. With `--tcl 9.1`, `chan configure -eofchar` gives the end character of the input only, one value, as Tcl 9 does (#2383).
- With `--tcl 9.1`, `-eofchar` sets the end character of the input only, and the close of a channel writes no end character, as in Tcl 9 (#2383).
- With `--tcl 9.1`, `package require` gives the error of a failed `ifneeded` script as it is, with the script in the trace, finds a circular dependency, and treats `return` in the script as a bad return code, as Tcl 9.1 does (#2383).
- With `--tcl 9.1`, an encoding error of a read with `-profile strict` gives the text that the read decoded before the error as the option `-data` of the error, as Tcl 9 does (#2383).
- With `--tcl 9.1`, a character above U+00FF to a channel in iso8859-1 with `-profile strict` is an error, as in Tcl 9 (#2383).
- With `--tcl 9.1`, a channel in a table encoding, such as ascii, reads with its `-profile`: with strict, a byte with no character is an error of `read`, `gets`, and `fcopy`, with the text before it as `-data`, as in Tcl 9 (#2383).
- With `--tcl 9.1`, a channel in a table encoding, such as ascii, writes with its `-profile`: with strict, a character with no byte is an error of `puts` and `fcopy`, as in Tcl 9 (#2383).
- With `--tcl 9.1`, a character above U+00FF to a channel with `-translation binary` is an error (a channel in iso8859-1 by its encoding writes `?`) of the profile strict, also in `fcopy`, as in Tcl 9 (#2383).
- TclOO of the 9.1 mode follows tclsh 9.1 in more places (#2383). Each object has the command `myclass`, which calls a method of its class. The objects of `oo::singleton` have the mixin `oo::SingletonInstance`. A relative name of `definitionnamespace` is in the namespace of the caller. `self` with no words works only in the frame of the definition script. `classvariable` refuses a name with `::` or an array element. A property name with a parenthesis is an error. In `configure`, a `break` or a `continue` of a getter or a setter is an error, a `return -level 2` leaves `configure` too, and an error of `property` or `configure` shows the words of the call of the script.
- The tcltest of the suite runner gives the errors of tcltest for a bad `-match` mode and a `customMatch` script that is not complete, fails a test whose match command gives no boolean, and writes the report of a failed test in the body of another test to the output of the outer test. The Tcl 9.1 `tcltest.test` goes from 108 to 122 tests (#2383).
- In the tcltest of the suite runner, a test in a test that checks its output writes to the output of the outer test, and the report of a failed test names a wrong return code, as tcltest does. The Tcl 9.1 `tcltest.test` goes from 122 to 125 tests (#2383).
- For the target of an alias with no command, the name of the unknown handler counts from the global namespace, as in Tcl.
- An error in an enter trace of `trace add execution` gives the error trace of the trace script with the line `(enter trace on "CMD")`, and `-errorstack` names the trace script, as in Tcl.
- The error trace of a division by zero and of zero to a negative power starts with "invoked from within", as in Tcl. With `--tcl 9.1`, an error of `interp eval` names the line of the script, as `("interp eval" body line 3)`.

## v1.0.0-beta.19 (2026-12-12)

Commands in Rust and Go in a project, compiled to WebAssembly or linked into the program; ztcl::screen on Linux, Windows, macOS, iOS, and the web; more of Tcl 9.1 (TclOO, vwait, unicode, clock, cookiejar, and the registry and dde on Windows); UDP sockets and mDNS; the D-Bus services of the Linux desktop; and more of the C API for C packages.

### Added

- **`ztcl::notify` on Linux** (#108): a notification goes to `org.freedesktop.Notifications` on the D-Bus session bus, with the subtitle as the first line of the body. A desktop with no notification service gives `ZTCL NOTIFY UNAVAILABLE`.
- **`ztcl::open` on Linux** (#109): a URL goes to the OpenURI portal of the desktop, and a file goes to it as an open descriptor, so the app gets the file that the checks saw. With no portal, `/usr/bin/xdg-open` opens the target. A `.desktop` file, a shell script, and a file with an execute bit are refused.
- **`ztcl::linux::dbus call` calls the services of the D-Bus buses on Linux** (#110): a method call on the session bus of the user or on the system bus (`-system`), behind the new capability `linux` (`--allow linux`). The client speaks the wire format of the D-Bus specification with no library of the host. The values of the reply come back as Tcl values, an error reply gives the code `DBUS NAME`, and a call waits at most `-timeout` ms.
- **`ztcl::linux::settings read` and `ztcl::linux::screenshot`** (#110): the Settings portal and the Screenshot portal of the desktop over D-Bus, behind the capability `linux`. A screenshot waits for the `Response` signal of its request object.
- **`ztcl::vm program fetch` and `path`** (#312): download the build of musl of a vendor program, such as Claude Code, into the store of images for a guest. The signed manifest of the vendor is checked with its OpenPGP key, built into ztcl, and the file must have the SHA-256 and the size of its entry before it moves into the store.
- **Socket options:** in Tcl 9.1, `fconfigure` of a socket has `-keepalive` and `-nodelay` (TIP 344), in the list of each option and in its error messages. `-peername` of a server gives the error `can't get peername` with the code `POSIX ENOTCONN`, as Tcl does, and the list of the options of a socket keeps the order of Tcl in 8.6 and 9.1.
- **UTF-8 input under a profile, and `zipfs list -regexp`** (#978): in Tcl 9.1, a character that the end of a file cuts is an error with `-profile strict` and U+FFFD with `replace`, as in Tcl. A surrogate half and the bytes C0 80 are one character each, and `tcl8` reads the bytes 0x80 to 0x9F as cp1252. `read N` counts each invalid byte as one character. `zipfs list` takes `-regexp` and a prefix of an option.
- **mDNS:** on Linux, `socket` resolves a name below `local`, such as `printer.local`, with a one-shot mDNS query (RFC 6762) to the group 224.0.0.251, under the network policy: the policy must allow the lookup of the name and the address of the answer. Windows, macOS, and iOS keep the resolver of the system for these names.
- **ztcl::socket udp:** UDP channels under the capability `socket`: datagrams to and from an address, with the sender of each datagram in `fconfigure -peer`, broadcast, and multicast (`-mcastadd`, `-mcastdrop`, `-mcastloop`, `-mcastif`, `-ttl`), on IPv4 and IPv6. The network policy holds for each datagram, and a join of a group needs a policy that allows the group. `package require udp` gives `udp_open` and `udp_conf` of tcludp. `socket` stays the command of Tcl for TCP.
- **tools/bench/tclbench.tcl** (#1631). It runs tclbench, the benchmark suite of the Tcl core, on ztcl and on tclsh, compares the result of each benchmark with the reference tclsh, and gives a time only to the benchmarks with the same result. `build` makes tclsh 8.6.16, 9.0.5, and 9.1.0 from their core- tags, the same on each machine.
- **A `.local` name connects at once on macOS** (#1903): the lookup asks for IPv4 alone next to the lookup of both families, and takes the first answer with an address. Before, the system waited 5 seconds for an IPv6 answer, and `socket NAME.local PORT` timed out.
- **The release has a speech SDK** (#2107): the library `libztcl-speech`, its C header, the Go package, the Rust crate, and `ztcl-speech.pc`, for Linux, macOS, and Windows. `ztcl sdk install speech` gets it, and `ztcl sdk env speech` prints the paths for the build tools.
- **`interp eval` of a pure list into a child runs its items as words** (#2114): with no string form of the list and no parse, as `eval` runs a list in one interpreter, so a long word costs as much as an alias call. `bench/interpeval.tcl` measures it, and `tools/bench/bench.tcl` gives ztcl the capabilities of the lines `#: allow` of a script.
- **More of the follow-ups of the suite review** (part of #2222): `state(connection)` of `http::geturl` starts at `keep-alive` and holds the tokens of the header `Connection` as a list, in the way of each release: Tcl 8.6 adds them to `keep-alive`, and Tcl 9.1 puts them in its place. `--library DIR` adds DIR and its parent to `auto_path` and keeps its earlier names. A `source` of the main script from a proc passes `break` and `continue` on. A new child interp passes on the end of the memory or of the compute limit of its parent while it copies `tcl_platform`.
- **Codes that leave a proc, an alias, or the prompt** (part of #2222): a `break` or a `continue` outside of a loop in a proc has the error code `TCL RESULT UNEXPECTED`. The target of an alias at level 0 makes a `break`, a `continue`, or another code an error with the code `TCL UNEXPECTED_RESULT_CODE`, as in Tcl. The prompt of `ztcl --tclsh` reports `return -code` and each code above 4 as tclsh does. `interp create` with no name skips a name of a command of the current namespace.
- **`ztcl::device services` on Linux** (#2224): `browse` and `resolve` use the Avahi daemon over D-Bus on the system bus. A host with no Avahi daemon gives the script `{error {the Avahi daemon is not running}}`.
- TclOO follows Tcl 9.1 in the 9.1 mode of the interpreter. `oo::define C classmethod`, `initialise`, and `initialize` work. The helpers `callback`, `mymethod`, `classvariable`, and `link` work in a method. The classes `oo::singleton` and `oo::abstract` exist. A slot has `-prepend`, `-remove`, and `-appendifnew`, and calls `Resolve` for each element. `method` takes the option `-export`, `-private`, or `-unexport`. `oo::objdefine self` gives the name of the object. A mixin list with the same class two times is an error. The 8.6 mode keeps its old behavior.
- **C API case maps above U+FFFF (#2294):** at the C API levels 9.0 and 9.1, `Tcl_UniCharToLower`, `Tcl_UniCharToUpper`, and `Tcl_UniCharToTitle` give the whole code point of a character above U+FFFF, as Tcl 9 does. Before, they gave only its low 16 bits. The character slots and `Tcl_StringMatch` now come from the core functions of `string is` and `string match` through the adapter `tclSlot`.
- **C command and execution traces with no hidden command** (#2298): a command trace (`Tcl_TraceCommand`) and an execution trace (`Tcl_CreateObjTrace`, `Tcl_CreateTrace`) of a C package call their C proc with no hidden command `::tcl::cext::ctraceN` or `etraceN`. `trace info command` does not list a command trace of C, as in Tcl.
- **C variable traces with no hidden command** (#2298): a variable trace of a C package (`Tcl_TraceVar2`) calls its C proc with no script and no hidden command `::tcl::cext::traceN`. `trace info variable` does not list it, as in Tcl.
- **A backslash-newline after `{*}` makes the word `*` (#2305):** `list {*}\` with a newline and `a` gives `* a`, as in Tcl, and not `a`. `Tcl_ParseCommand` of the C API makes its tokens from the same scanner as the interpreter, and gives the same comments, words, and tokens as Tcl 8.6.
- **A backslash and a newline inside a list element keep the element whole** (#2306): `llength "a\\\n   b"` is now 1, as in Tcl, and not 2. The list split of the core is now one scanner, `nextElement` of `src/value.zig`, and the `{*}` words of `Tcl_ParseCommand` of the C API use it in place of their own copy of `TclFindElement`.
- **`Tcl_CreateEventSource`, `Tcl_DeleteEventSource`, and `Tcl_SetMaxBlockTime`** work for C packages: the timers, file handlers, and event sources of a thread move to `src/event.zig`, where the notifier of libztcl and the loop of ztk share them (#2308).
- **Writable folders beside `--read-only`** (ztcl#2314): `--write A,B` gives `file` and the channels host folders for reading and writing, beside the folders of `--read-only`. A writable folder can be inside a read-only folder, and a path below it has the rules of `--root`. The current folder starts as the current folder of the process when a folder of the list holds it. An embedder calls `fsroot.setFolders`.
- **`zig build vm-agent` builds the guest agent of `ztcl::vm`** (#2341): static programs for x86-64 and arm64 Linux, and the artifacts `ztcl-agent-x86_64` and `ztcl-agent-aarch64` of the Zig package, which now has `tools/vm-guest/agent.zig`. A project that boots its own root disk builds the agent from its dependency on ztcl.
- **Fast captures after a starred group** (#2343): `regexp` finds the capture groups after a starred group, as in `git\s+(\S+\s+)*push\y(.*)`, in time linear in the text. Such a call on a text of 4000 characters took minutes.
- **`ztcl::search`, a full-text index in one byte string** (#2366): `index` builds a segment from a list of titles and texts, `query` gives the documents of the words of a text, ranked by BM25, and `info` gives the counts. The same documents give the same bytes on each host, and each read of a segment is checked.
- **`Tcl_Main` of libztcl runs the main loop of `Tcl_SetMainLoop`** (#2368): after the startup script or the standard input, as in Tcl. A line that ends in a backslash continues the command, `-encoding` reads the startup script in that encoding, a startup script can set `tcl_interactive` to any value, a closed standard input ends the loop with no prompt, and an error of a prompt script adds its line to `errorInfo`. The `main.test` file of the Tcl 9.1 suite goes from 2 passes to 31.
- **`tcl::unsupported::clock::configure` and `::tcl::clock::DataDir` of Tcl 9.1** (#2370): the settings of `clock scan` (the default of `-validate`, the range of a valid year, and the century of a year of two digits), so clock.test of Tcl 9.1 runs.
- **The docs site works better with a screen reader, the keyboard, and forced colors** (#2372). The examples of a reference page show only the language of the menu "Programming language", and each group has a name such as "Examples: string, in Go". A block of code that scrolls is in the tab order with a name, and a block that fits is not. Each focus ring is an outline, so it shows in forced colors. No name gets its capitals from CSS. The project menu has no menu role, and a row of the search results has a name with commas. With `prefers-contrast: more`, the faint text is darker and the links in the text have an underline.
- **`tools/site-a11y.tcl` checks each class of defect that a review found**: the tab order, the focus rings, a name more than 3 times in a page, a tab list of code, a group of code with no name, the capitals of CSS, the skip link, the landmarks, the roles, the text of the links, and the motion. `docs/dev/accessibility.md` has the promises and the tests.
- **A package of `ztcl::wasm package` runs in a `ztcl` program built with `-Dcext=true`** (#2377): a list, a byte array, or a text with an object crossed as an address of the host, and the package trapped with an access out of bounds. It now gets a copy, as in a build with no `cext`.
- **ztcl::screen -command:** `ztcl::screen capture -command SCRIPT` gives at once and runs SCRIPT with the result later. On the web, `ztcl-host.wasm` with `allow: ["screen"]` takes one frame of `getDisplayMedia`, and a host gives its own pictures through the entry `screenshot` of `Interp.device_host`.
- **ztcl::screen on macOS:** `capture` and `displays` work on macOS with ScreenCaptureKit, and with CoreGraphics before macOS 14. A process with no Screen Recording permission gets `ZTCL SCREEN DENIED`.
- **ztcl::screen:** the capability `screen` gives `ztcl::screen capture`, which takes a picture of the screen, of one display, or of one window as a PNG file or bytes, and `ztcl::screen displays`. On Linux the picture comes from the Screenshot portal, or from an X11 server through a client of the protocol with no library. On Windows it comes from GDI. `ztcl::linux::screenshot` gives the code `DBUS NOSERVICE` on a desktop with no portal.
- **Files in the commands in Rust and Go** (#2379): with the capability `file`, a module of a project has the current folder of the program as its folder `/` of WASI, so `std::fs` and `os.ReadFile` read and write the files of the project. With no `file` it has no folder, as before.
- **The modules of a project next to their loader** (#2379): `ext/load.tcl` loads each module from its own folder, so a bundle that puts the files of the payload in a folder, such as an app of ztk, loads them too.
- **Commands in Rust linked into the program** (#2379): with `mode native` in the key `extensions`, `ztcl build` links a crate into the program in place of a module of wasm, for Linux and macOS. The project must have `native` in `allow`, as the code of the crate runs with no sandbox. Cargo links the crate with `libztcl-runtime.a`, the runtime as a library (`zig build runtime-lib`), and a panic in a command is an error of Tcl. Go has only the mode wasm.
- **Commands in Rust in a project** (#2379): `ztcl run` and `ztcl build` compile each crate of a project to WebAssembly with cargo, put the module in the program, and load its commands into `::rust` before `main`. The SDK is the crate `ztcl-ext` of `sdk/rust/ztcl`, the key `extensions` of `ztcl.project` sets the namespace and the names, and a crate that cannot give a command stops the build with a finding and its fix; `ztcl build -json` writes the findings as JSON.
- **`vwait -extended` gives the events in the order that they came (#2380):** two variables set in one pass of the event loop came in the order of the arguments. With no `-all`, the result has each variable of the pass that ends the wait, as in Tcl 9.1.
- **`ztcl::browser expect text -in TARGET`:** waits until the text of one element matches, where TARGET is a CSS selector or visible text.
- `tcl::build-info` of Tcl 9, in Tcl 9.1 mode. It gives the patch level, the commit, and the tags of the build, or one field, and 0 for each field that does not apply, as Tcl does.
- The suite runner built with `-Dcext=true -Dtcl-api=9.1` has a stand-in of `testdcall`, over `Tcl_CallWhenDeleted` and `Tcl_DontCallWhenDeleted` of libztcl.
- **C packages:** the namespace and ensemble calls of the Tcl C API, such as `Tcl_CreateNamespace`, `Tcl_Export`, `Tcl_Import`, and `Tcl_CreateEnsemble`, call the namespace functions of ztcl directly. They evaluate no script.
- **`clock add` units of Tcl 9 and 8.6** (#343): in Tcl 9.1, `clock add` takes the unit `weekdays`, which skips Saturday and Sunday, and a unique prefix of a unit, with the errors `bad unit` and `ambiguous unit` of Tcl 9.1. In Tcl 8.6 it takes the exact unit, in the singular or the plural, with the error of Tcl 8.6.
- **`oo::configurable` of Tcl 9.1** (TIP 558, part of #356): in the 9.1 mode a class made with `oo::configurable` has the definition words `property` and `properties`, and its instances have the method `configure`, which reads and writes the properties by name. `info class properties` and `info object properties` give the names, and `info object creationid` gives the number of an object. `oo::singleton` and `oo::abstract` now work before the first other use of TclOO.
- **The package `cookiejar` of Tcl 9.1** In Tcl 9.1 mode, a build with the module `sqlite` has the package `cookiejar` 0.2.0: the class `http::cookiejar`, which keeps the cookies of the package `http` in an SQLite database. httpcookie.test of Tcl 9.1 passes, 60 of 60.
- **`oo::define definitionnamespace` of Tcl 9.1** (TIP 524, part of #356): in the 9.1 mode a class names the namespace whose commands are the definition words of its instances, for `oo::define` (`-class`) and for `oo::objdefine` (`-instance`). `info class definitionnamespace` gives it. An unknown subcommand of `info class` or `info object`, and an unknown definition word, have the word in the error code, as in Tcl.
- **http -channel keeps the bytes of a binary body:** `http::geturl -channel` sets the channel to `-translation binary` for a binary body, so a file on Windows gets the bytes as they came, as in Tcl.
- **`package files` of Tcl 9** (#351): in Tcl 9.1, `package files NAME` gives the file of the `package ifneeded` script of the last load of a package and the files that the load read with `source`, as in TIP 459.
- **`private` of TclOO in Tcl 9.1** (TIP 500, part of #356): in the 9.1 mode `oo::define` and `oo::objdefine` have the word `private`, and `method NAME -private` makes a private method. Only the methods of the class or the object that defines a private method see it, and a private variable NAME is the variable `ID : NAME` of the object. `info class methods -scope`, `info object methods -scope`, and `info class variables -private` give them. `info class methods -all` gives the names sorted, as Tcl does.
- **Project documents:** the project file of an app has the key `documents`, a list of document types, each a dict of keys such as `name`, `ext`, `mime`, `uti`, `icon`, and `role`. The key `documents` of each target, on every platform, takes the place of that list.
- **`ztcl::typeset` fills four gaps for a book of the website** (#1597 to #1600): a list keeps its third level, a heading never ends a page, inline HTML such as `<kbd>`, `<sup>`, and `<br>` is set, and a link to another chapter or to a heading of it goes to its place with its page.
- **The command `unicode` of Tcl 9.1** (#344): in Tcl 9.1, `unicode tonfc`, `tonfd`, `tonfkc`, and `tonfkd` give the normal forms of Unicode of a string, from the Unicode Character Database 18.0.0, as in TIP 726.
- **The options of `vwait` in Tcl 9.1** (#355): in Tcl 9.1, `vwait` takes the options of TIP 455: `-all`, `-extended`, `-timeout`, `-readable`, `-writable`, `-variable`, the four `-no...events` options, and any count of variable names.
- on Windows, the capability `dde` (`--allow dde`, off by default) gives the `dde` command of Tcl (1.5.0, or 1.4.4 with `--tcl 8.6`) through `package require dde` and `load {} Dde`. The client reaches the services of `--dde-allow`, and `--dde-strict` makes `-handler` a need of `dde servername`. A dde server lets other desktop programs run scripts in the interp, so give it a `-handler`. The tclsh names turn it on, as tclsh has it.
- **Windows path rules in a root:** a name loses the dots and spaces at its end, as Win32 does, so `open {a. } w` opens `a`; a path with `//?/` keeps them and gets an error, as before. `file normalize` of a drive other than the drive of the root gives text from the top of that drive (`A:foo` is `A:/foo`), as tclsh.
- **Windows names keep their case on disk:** `glob` matches names of a Windows file system with no regard to case under each path rule, and `file normalize` gives each existing name with its case on the disk (`a.TXT` is `A.txt`), as tclsh on Windows.
- **`tcl::process` on Windows:** Tcl 9.1 has `tcl::process` on Windows too, for the processes of `exec ... &` and `open |`: `list`, `status`, `purge`, and `autopurge`. An exit code with the high bit, such as the one of `exit -1`, is `child killed: unknown signal`, as in Tcl.
- **Tcl 9.1 registry:** on Windows with the capability `registry`, Tcl 9.1 has the command `tcl::registry` with no package, `package require tcl::registry` gives 9.1.0 and the command `registry`, and `package require registry` gives 1.4. Tcl 8.6 keeps `registry` 1.3.5. A usage error names the command as the call named it.
- **Commands in Go in a project** (#2379): a folder of a project with a `go.mod` gives commands in `::go`: `ztcl run` and `ztcl build` compile the package with `go build -buildmode=c-shared` for `wasip1` and load the module before `main`. The SDK is the Go module `github.com/beetlebugorg/ztcl/sdk/go` (`ztcl.Command`, `ztcl.Eval`). A Go package that cannot give a command, such as a program with code in `func main` or a package with no import of the SDK, stops the build with a finding and its fix. A package of `ztcl::wasm package` with no capability `clock` reads a steady clock, so the runtime of Go can start.
- **`ztcl::sysinfo sample` gives the state of each systemd unit on Linux** (#1417): `os_extra linux units` has `load`, `active`, and `sub` for each unit, from `ListUnits` of systemd on the D-Bus system bus, also for a failed unit with no process. The call only reads.
- **C API of ztcl::speech:** `ztcl_speech_transcribe`, `ztcl_speech_segments`, and `ztcl_speech_words` give `ZTCL_SPEECH_BAD_ARGUMENT` for null samples with a count above 0. A model (`src/api/speech.zig`) now makes each export, and `zig build api-dump` lists the exports of `ztcl::speech`, the typed slots of the Tcl C API, and the typed Tcl commands. The header and the ABI have no change.

### Changed

- **C packages call variables and the interp tree through one typed call** (ztcl#2296). `Tcl_UnsetVar2` and `Tcl_UpVar2` call the core functions of `unset` and `upvar`, and no longer evaluate a script. The bridge of a C package has one call, `host.call`, for the variables and the interp tree. A package for WebAssembly imports `call` of the module `ztcl` in place of `var_get`, `var_set`, and `interp_op`, so rebuild it with the new `libztclstubs.a`.
- **C API of ztcl from typed functions** (#2302): the adapter `cApi` makes each export of `include/ztcl.h` from a typed Zig function and the entry of the model, and checks the two against each other. `zig build api-dump` writes `zig-out/api/ztcl-capi.tsv`, with the C signature and the core function of each export. `zig build test-capi` runs the tests of the C API. The header and the exports stay the same.
- **A release of a held value takes constant time** (ztcl#2373). `Interp.hold` keeps each value one time with a count, in a table. Before, `Interp.release` searched the list of holds in a line, so a C package that kept many objects was slow.
- The live text of `ztcl::speech` comes sooner after the end of the speech (#2012). The stream decodes the utterance after 200 ms of silence, and the endpoint uses that text when no voice came after it. No partial pass starts after the voice stops. The default `-silence` is 300 ms, from 400 ms.
- **Generated files are out of git** (#2365): the build makes the command table of the shell and the WASI 0.3 bindings, `zig build embed` makes `include/ztcl.h`, the docs build makes `docs/cli.md`, `docs/modules/wasm-device.md`, and the command tables of the module pages, and the tag of a release has the Go and Rust bindings. `docs/dev/generated.md` lists each one.
- **The performance page is tclbench only** (#1628). docs/performance.md has the results of tools/bench/tclbench.tcl for each machine, with a time only for each benchmark that gives the result of tclsh 9.1.0. The sections and the charts of bench/compare, the JIT, threads, JSON, text, point procs, `ztcl::tensor`, and size are gone from the page and from the front page of the site.
- **One number scan for string is, expr, and the C API** (#2306): `string is integer` and `string is double` with `-failindex` give the index of Tcl 8.6, such as 8 for `infinityinf` and 1 for `08)nano`. The errors of `expr` for a bad number and `Tcl_ParseExpr` use the same scan of `TclParseNumber`.
- **The encoding slots of the C API of Tcl 8.6 use the encodings of ztcl** (#2303): a C package at 8.6 now converts with the same code as the levels of Tcl 9, with the rules of Tcl 8.6.16. In the native path it gets the tables of the `.enc` files, such as `cp1252` and `shiftjis`. A character above U+FFFF becomes its two surrogate halves, as in Tcl 8.6, and a bad byte of UTF-8 is the character of the byte. `encoding names` lists the encodings that a package makes with `Tcl_CreateEncoding`.
- **exec on Windows follows the other platforms:** in Tcl 9.1 mode the text of `<<` goes out in the system encoding and the output comes back in it; with no input redirection the first program reads the standard input of the application; and a pipeline of `&` keeps running when `ztcl` acts as tclsh and ends.

### Fixed

- **`fcopy` with no `-command` blocks until the copy ends** (part of #73): on an input that is nonblocking, a short read no longer ends the copy early, as the manual page of `fcopy` says. A child process that copied a nonblocking stdin could exit before its input came (io-53.12).
- **`interp cancel` of an idle child, and the errors of `oo::define`** (#980): a cancel of an interpreter that runs no script stops only its next eval, as in Tcl, where each later eval failed with a memory error. `export` and `unexport` with no name give the wrong-args error of Tcl, and an unknown word of `oo::define` has its name in the error code. docs/threads.md now gives the handle `wid0` of a read-write mutex, says that the workers of a pool are not in `thread::names`, and says that `thread::cancel -unwind` ends an idle thread.
- **`info` follows Tcl in more cases** (#982): `info cmdcount` counts from zero also under a compute limit, where it gave a negative number. `info errorstack` and `info loaded` take a child interpreter. The command substitutions of `subst` are levels of `info frame` with the type `eval`, and in a proc the `subst` of a braced word has the line of its command, as in Tcl. A word of `{*}` no longer gives `info frame` the place of a file.
- **GPU memory in a precise build** (ztcl#2287): when `ztcl::tensor` reaches the GPU memory limit inside a command, a build with the precise collector (`-Dgc-precise`) now frees the GPU buffers of the tensors that no script can reach, and collects at the next safe point. Before, a loop that made a GPU tensor in each pass failed after 3 passes under a limit of 4 MB.
- **`timerate -calibrate`** measures the overhead of a run as Tcl does, and the next `timerate` with no `-overhead` takes it from each run; `timerate` no longer stops before MAXCOUNT after one slow run (#2358).
- **A build of a Rust extension runs cargo on macOS** (#2379): `ztcl build`, and a project that ztk runs, stopped with "programmer bug caused syscall error: BADF" in a project of the current folder. The cargo process now inherits the current folder.
- **The fix of `no-target` on macOS names the rustup of Homebrew** (#2382): Homebrew installs rustup keg-only, so the cargo of the formula `rust` comes first on PATH, and `rustup target add` does not change that cargo. When `/opt/homebrew/opt/rustup/bin/cargo` or `/usr/local/opt/rustup/bin/cargo` is present, the fix puts its folder first on PATH, then adds the target.
- **C packages:** a channel of ztcl that a C package reads, writes, or configures, and the channels of `Tcl_OpenFileChannel`, `Tcl_OpenTcpClient`, `Tcl_CreatePipe`, and `Tcl_GetChannelNamesEx`, now call the channel functions of ztcl directly. They evaluate no script, so a script that renames `read` or `puts` does not change them.
- **Suite runs on Windows:** `./dev suite run` starts timeout(1) of Git for Windows again. The full path of `auto_execok` named timeout.exe of the system, and each file gave no result.
- **`vwait` in Tcl 9.1 on a host that runs the events** names the variable in its error again, as in 8.6: `can't wait for variable "y": the host runs the events` (#2358).

## v1.0.0-beta.18 (2026-12-11)

Tcl 9.1 compatibility across the core, the C API, and the packages; upstream fixes for the virtual machine guest and the system info; the C API reads numbers, booleans, and indexes by the rules of the core.

### Added

- **Format and binary of Tcl 9.1** (ztcl#2265): `format` has `%p`, the prefix `0d` for `%#d`, a positive bignum for `%llu`, and an error for a huge width. In an integer field, the flag `0` wins over `-`. `binary format` rounds a float to Inf as Tcl 9.1 does. `binary scan` and `binary encode` refuse a character above U+00FF.
- **File errors and permissions in Tcl 9.1** (ztcl#2282): In Tcl 9.1 mode, an error for a path that exists says `file exists` and sets the code `POSIX EEXIST {file exists}`. `file attributes -permissions` gives `0o472`. `file tildeexpand` names its argument `path` in the usage text. Tcl 8.6 mode stays as before.
- **`http` 2.10.2 and `tcl::idna` 1.0.1** (#2285) `package require http 2.10` now works. The package has the options `-cookiejar`, `-proxyauth`, `-proxynot`, `-threadlevel`, and `-guesstype`. It sends the proxy credentials, and it keeps the response headers in lower case. It adds `http::metaValue`, `http::responseHeaders`, `http::requestHeaders`, and the related commands. A failed connect with `-command` reports the error through the callback. `package require tcl::idna` gives the Punycode and IDNA host name commands of Tcl 9.1.
- **`timer` and `tcl::process` of Tcl 9.1** (#2286): `timer at`, `timer in`, `timer sleep`, `timer idle`, `timer cancel`, and `timer info` run with a unit of time. `tcl::process autopurge`, `list`, `purge`, and `status` report the processes that `exec ... &` starts. Both follow the Tcl 9.1 tests. Tcl 8.6 has neither command.
- **The C API reads numbers, booleans, and indexes by the rules of the core** (#2294): `Tcl_GetIntFromObj`, `Tcl_GetWideIntFromObj`, `Tcl_GetDoubleFromObj`, `Tcl_GetBooleanFromObj`, and `Tcl_GetIntForIndex` come from the functions of `src/scalar.zig`, which the commands also use. `Tcl_GetBooleanFromObj` now refuses a word with spaces, such as " true", gives the error of Tcl for a NaN, and reads an integer beyond 64 bits as true, as Tcl does.
- **`ztcl::sysinfo` rss on 16 KB pages** (#2313) The `rss` of a process uses the page size of the kernel, not 4096. On a kernel with 16 KB pages, such as the one of the Raspberry Pi 5, the value was 4 times too low.
- **Shell links, time zones, jq, and process isolation in the `ztcl::vm` guest image** (ztcl#2315, ztcl#1315): the root disk of the guest image has the links of the BusyBox applets, such as `/bin/sh`, and the time zone data in `/usr/share/zoneinfo`. The tools disk has jq. The agent mounts cgroup2 and securityfs, and the guest kernel options turn on cgroup v2, the namespaces, seccomp, and Landlock, for `thread::create -isolation process`. The image needs a new release.
- **A map of `info` that keeps `exists` keeps the inline forms** (ztcl#2316): a script that changes the map of the ensemble `info`, such as the `info loaded` of ztk, turned off each inline form of the bytecode. A loop in a WebAssembly build then reached no collection, and the memory grew to the memory limit. The guard now keeps the inline forms while `info exists` runs the original command.
- **`socket -async` with more than one address:** when the connect to one address of a host failed and the connect to the next one started, the `writable` handler ran at once, with no error and the connect still pending. It runs now at the end of the last connect, as in Tcl. On macOS `localhost` has `::1` and `127.0.0.1`, so a refused connection there could show no error (socket.test 14.2).
- The suite runner built with `-Dcext=true -Dtcl-api=9.1` has stand-ins of `testasync` and `testfindexecutable`.
- The suite runner built with `-Dcext=true -Dtcl-api=9.1` has a stand-in of `testencoding`, so `utfext.test` of Tcl 9.1 runs.
- `Tcl_DeleteEvents` in libztcl. The suite runner built with `-Dcext=true -Dtcl-api=9.1` has a stand-in of `testevent`.
- The suite runner has a stand-in of `testhashsystemhash`, over the hash tables of libztcl with a custom key type.
- `Tcl_GetIntForIndex` of Tcl 9 in libztcl, with the rules of Tcl 9.1 for an index before the first one or after the last one. The suite runner built with `-Dcext=true -Dtcl-api=9.1` has a stand-in of `testgetintforindex`.
- `Tcl_LinkArray` of Tcl 9, with the types TCL_LINK_CHARS and TCL_LINK_BINARY. The suite runner built with `-Dcext=true -Dtcl-api=9.1` has stand-ins of `testlink` and `testlinkarray`.
- The suite runner built with `-Dcext=true -Dtcl-api=9.1` has stand-ins of `testsetassocdata`, `testgetassocdata`, `testdelassocdata`, `testcmdinfo`, `testcmdtoken`, `testset2`, and `testisempty`.
- **The check `device-examples` on macOS (dev tool):** Homebrew's Rust has no standard library of `wasm32-unknown-unknown`, so the check could not build the Rust examples. It uses the Rust of rustup now when the one on PATH has no such library, and fails with the commands to install it when neither has one.
- **Channel names**: on Linux and macOS a file channel has the name `file` and its descriptor, as in Tcl, so a closed file gives its name to the next open of the same descriptor (`ioCmd.test` 12.4). A background `fcopy` ends at the close of one of its channels, and no longer goes on with a new channel of the same name.
- **The file attributes of macOS:** on macOS `file attributes` has the options of tclsh there: `-readonly`, `-creator`, `-type`, `-hidden`, and `-rsrclength`. `file copy` keeps the type, the creator, `-hidden`, and the resource fork. `glob -types` matches a Mac type or creator, and `hidden` matches a file with the hidden flag. The root folder opens the resource fork of a file as `NAME/..namedfork/rsrc`. macOSXFCmd.test passes as in tclsh 9.1.0.
- **The pass rate of the Tcl 9.1.0 suite beside the rate of Tcl 8.6.16 (docs):** the compatibility page, the home page, the README, the FAQ, and the page of the language give both rates. The rate of each suite is the tests that pass divided by the tests that apply. `./dev suite pages -run` runs both suites with and without the JIT and writes `docs/dev/suite9-tests.tsv` and `docs/dev/suite-counts-9.tsv`. Its new option `-j` runs more files at one time.
- The suite runner built with `-Dcext=true -Dtcl-api=9.1` has stand-ins of the test commands of Tcl over the C API of ztcl (`testbytestring`, `testutfnext`, `testutfprev`, `testnumutfchars`, `testfindfirst`, `testfindlast`, `testgetunichar`, `testindexobj`, `testwrongnumargs`, `testgetindexfromobjstruct`, `testparseargs`, and `testdstring`). `./dev suite run` takes it for the tests of Tcl 9 from `zig-out/suite-9.1`.
- **The checks `suite-8.6` and `suite-9.1` on macOS (dev tool):** Tcl skips 13 tests of socket.test on macOS by design (the constraint `notOSX`), so socket.test failed its count, which comes from Linux. A check now lowers the count of a file by the tests that a constraint of its platform skips.
- **macOSXLoad.test in `./dev suite run` (dev tool):** the file gave no result on macOS: the stand-in of tcltest had no `testSingleFile`, and the root of the run had no load.test and unload.test, which the file sources. Both are there now.
- **`./dev suite run` on macOS (dev tool):** each file of the suite gave no result, with status 127, when `timeout` came from Homebrew. The run starts `timeout` by its full path now, as the run has `PATH=/usr/bin:/bin`.
- **Tcl 9.1 expression, list, and regexp messages:** in Tcl 9.1 mode, the commands of `tcl::mathop` give the side of an operand in an error as the compiled form of Tcl does, and a math function names a bad argument as before ("expected number but got a list"). A comment is allowed between a function name and its paren. `lseq` has the form `n by step`, the error for a bad operation, and checks for integer overflow, a count that is no integer, and NaN. An index word does not abbreviate `end` and takes no space around the sign. `lindex`, `lset`, and `lpop` report a bad index word, and `lsearch -subindices` gives the resolved index. The regexp escape `\z` and the text "invalid quantifier operand" follow Tcl 9.1, `lappend` reads with no read trace, and `switch` sets `-indexvar` before `-matchvar`.
- **Tcl 9.1 interp, load, opt, msgcat, and safe** (Tcl 9.1 suite): `interp set` and `child set` read and write a variable. The messages of `load`, `unload`, `interp limit`, and `interp` use the words of Tcl 9.1. The package `opt` has the version 0.4.10 in Tcl 9.x, and 0.4.9 in Tcl 8.6. In Tcl 9.x only, the commands `msgcat::mcn`, `msgcat::mcutil`, and `msgcat::mcpackagenamespaceget` exist, and `mcpreferences` and `mcpackagelocale preferences` take a list, and `mcexists` takes `-namespace`. `::tcl::InitAutoPath` and `auto_mkindex_parser::childhook` exist. The safe base names the child, not the slave, in Tcl 9.1.
- **More of `zipfs` and `http` of Tcl 9.1:** In Tcl 9.1 mode, `zipfs canonical` resolves `.` and `..`, `zipfs mkkey` makes the key of a password, `zipfs mkzip` names each file by its path with STRIP removed, as tclsh does, and `zipfs lmkzip` writes an archive from a list of pairs. A bad subcommand of `zipfs` names the word in its error code. `http::config -threadlevel` takes only 0, 1, or 2, and `http::geturl -guesstype` takes only a boolean. In Tcl 8.6 mode, `msgcat::mcexists` with extra words and `msgcat::mcpreferences` with words give the errors of tclsh 8.6.
- **The check `unit-tclsh` with a tclsh 8.6 of another patch level (dev tool):** the check failed 5 cases with Homebrew's tclsh 8.6.18 on macOS, where the cases expect the patch level 8.6.16 of ztcl. The tool compares those cases with the patch level of the tclsh that runs them now.
- **Threads in a WebAssembly module of another program:** the module `ztcl` exports `webasync`, the thread commands of the `async` mode, and the build gives `ztcl-async.wasm` to a dependent build as the named path `ztcl-async.wasm`. The `async` mode also provides the package `Thread` 2.8.11. The web build of ztk uses both (ztk#2262).
- **`thread::create -isolation` in the `async` mode of the web:** `-isolation interp` starts a worker, and `-isolation process` or `vm` gives an error that names the level interp of the WebAssembly build. Before, each one gave the error `wrong # args`.
- **The package of ztcl has the files of the threads of the web build** (ztk#2262). `build.zig.zon` lists `web/ztcl-thread-worker.mjs` and `tools/wasm/wasm-pack.zig`, so `zig build wasm` of ztk finds them in the package of ztcl.

### Changed

- A mutex of the C API can be locked again by the thread that holds it, as at Tcl 9 (TIP 509). The suite runner has a stand-in of `testmutex`.

### Fixed

- **Encoding command of Tcl 9.1** (ztcl#2265): `encoding convertfrom` and `encoding convertto` check their options as Tcl 9.1 does, and the profiles `strict`, `replace`, and `tcl8` work for the table and escape encodings, for `ascii`, and for `utf-8`. `binary` is no encoding name for the `encoding` command. `encoding user` keeps its value when `encoding system` changes.
- **`info vars` in `namespace eval` follows Tcl 9.1** (ztcl#2271): in Tcl 9.1 mode the list has only the variables of the namespace, as in tclsh 9.1. Tcl 8.6 mode keeps the global variables.
- **Tcl 9.1 core compatibility** (#2283): With `--tcl 9.1`, `uplevel` and `upvar` read level words as Tcl 9.1 does, `array for` reads the live array and stops with "array changed during iteration" when a key is added or removed, `return -options` expands a nested `-options` in place and checks `-errorcode` and `-errorstack`, `try` accepts a variable list of more than two names, traces on an `upvar` link to an array element report the element, `info vars` in a namespace hides the global variables, `info cmdtype` is hidden in a safe interp, and `timerate` stops when the next iteration is longer than the time that is left.
- **Channel and socket behavior of Tcl 9.1** (#2286): the messages of a wrong count of arguments name the argument `channel`. `open` refuses a repeated access mode and a mix of RDONLY, RDWR, and WRONLY. `-encoding binary` gives the error of Tcl 9.1, and `-translation binary` reports `iso8859-1`. `-eofchar` takes one ASCII character. `socket -server` takes `-reuseaddr`, `-reuseport`, and `-backlog`. `zlib` takes a unique prefix of a subcommand, and the channel of `zlib push` gives the message of zlib. `exec` decodes its output with the system encoding.
- Libztcl runs the async handlers that `Tcl_AsyncMark` marks when a C command returns, as Tcl does after a command. They run in the order of their creation.
- A C command or a script under the C API that returns a code of its own, such as 7, keeps that code and its result, and a break or a continue keeps its result. Before, the code was an error.
- `Tcl_FindExecutable` takes an empty element of `PATH` as the current folder, skips a folder, and leaves no name when it finds none, as in Tcl.
- At the Tcl 9 levels of libztcl, Tcl_ExternalToUtf and Tcl_UtfToExternal follow the rules of Tcl 9: the profiles `strict` (the default), `replace`, and `tcl8`, TCL_ENCODING_CHAR_LIMIT, the statuses of a cut character and of too little space, and the state of an escape-driven encoding. Tcl_GetEncoding finds the forms of Unicode (UTF-16, UCS-2, UTF-32, CESU-8) and the encodings of the `.enc` tables. Tcl_GetEncodingNameForUser is new.
- An event that a C package puts in the queue with `Tcl_QueueEvent` now runs in the event loop of ztcl, as in `vwait` and `update`, and not only in `Tcl_DoOneEvent`.
- A linked variable of libztcl keeps the text that a script writes, such as `0o0721`, until the C value changes, as in Tcl. It takes a number that a script is still typing, such as `+` or `5000e`. Its traces work through `upvar`. A link to an array variable fails with the error of Tcl.
- In libztcl, a command of C that replaces another command runs the delete proc of the old one, as in Tcl. Tcl_GetCommandName and Tcl_GetCommandFullName follow `rename`. Tcl_GetCommandInfo gives the namespace of the command, and at the Tcl 9 levels the kind of Tcl 9 for a command of Tcl_CreateCommand. Tcl_ObjGetVar2 and Tcl_ObjSetVar2 give the error of Tcl for an element name with a second index. Tcl_IsEmpty is new.
- **`file attributes -owner` and `-group` on macOS:** they give the name of each user and group, and take a name, as tclsh does. They read `/etc/passwd` and `/etc/group`, which on macOS do not list the users of the Mac, so the owner showed as a number and a name such as the name of the user was refused. On macOS they ask Directory Services now.
- Libztcl follows Tcl in more functions of the C API. At the Tcl 9 levels, Tcl_UtfNext and Tcl_UtfPrev follow the rules of Tcl 9 for bytes that are not valid UTF-8, Tcl_GetUniChar gives -1 for an index outside the text, and Tcl_GetIndexFromObjStruct takes TCL_NULL_OK. At each level, Tcl_DStringAppendElement and Tcl_DStringStartSublist put a space and quote a leading `#` as Tcl does, Tcl_WrongNumArgs puts no space before an empty message, and an empty key with more than one name is ambiguous in Tcl_GetIndexFromObj. Tcl_DStringToObj is new.
- **Tcl 9.1 errors of zlib, lseq, max, min, and more:** `zlib inflate`, `zlib decompress`, and `zlib gunzip` give "data error" for bad data and "stream error" for cut data, as tclsh does; a channel of `zlib push` keeps the message of zlib. `lseq` reads its words as Tcl 9.1 does: an operation can be a unique prefix, five numbers are wrong args, and a number where an operation must come gives "bad operation" with its error code. In Tcl 9.1 mode, `max` and `min` give "expected number" with the code `TCL VALUE NUMBER`, and a NaN gives `TCL VALUE DOUBLE NAN`. `timer` names the bad unit in its error code, `tcl::process status` names its switches as Tcl 9.1 does, `load -global` gives `WHATLIBRARY`, and `msgcat::mcexists` and `msgcat::mcpackagelocale` name the command as the caller wrote it. `safe::interpCreate` and `safe::interpInit` have the option `-autoPath` of Tcl 9.1. The command reference follows tclsh 9.1 for the messages of the channel commands, `open`, `socket`, `file`, `zipfs`, `after`, `clock`, `interp`, `load`, `unload`, `msgcat`, and `pid`, and has entries for `clock monotonic` and each subcommand of `tcl::process`.
- **tclsh mode**: with `env`, the system encoding comes from the locale of the host (`LC_ALL`, `LC_CTYPE`, or `LANG`), with the table of Tcl, as tclsh gives it on Linux and macOS. `LANG=C` gives `iso8859-1`. Other modes keep `utf-8`.

## v1.0.0-beta.17 (2026-12-11)

The Tcl test suite in tclsh mode, a shared env array in an interp family, the C API with Go and Rust bindings, PDF paths and gradients, iOS audio sessions, and DNS-SD services.

### Added

- `ztcl::audio load` decodes MP3, AAC, CAF, and the other formats of Audio File Services on macOS and iOS, with the device `default`. A file that is no WAV goes to the new decoder of the host table, `device.Host.audio_decode`; `coreaudio.HostOutput` fills it with AudioToolbox, which resamples the sound to the rate of the engine. The device `offline` still decodes only WAV.
- **ztcl::audio on iOS posts the events of the audio session** (#1141): a call or an alarm (`{interruption began}` and `{interruption ended resume 0|1}`), a change of output (`{route headphones reason old lead 12}`), and the buttons of the lock screen and of headphones (`{remote toggle}`) come to the `-command` of the engine, and `-nowplaying` fills the lock screen. After an interruption the output makes the session active again before it starts.
- `ztcl::pdf path` draws SVG path data with fills, strokes, dashes, opacity, and blend modes, and `save`, `restore`, `transform`, and `clip` change the graphics state of a page (#1568). `ztcl::typeset svg` reads each command of SVG path data, with quadratic curves and arcs.
- `ztcl::pdf shading` makes linear and radial gradients for `path -paint`, `ztcl::pdf group` draws a part of a page as one picture with an opacity and a blend mode, and `ztcl::pdf mask` makes a soft mask from a drawing (#1568).
- **bindgen writes the C header and the Go and Rust bindings** (#1924). `src/api/ztcl.zig` is the model of the C API: each function, its parameters, its errors, and its doc text. `zig build bindgen` renders `include/ztcl.h`, `bindings/go/ztcl/ztcl.go`, and `bindings/rust/ztcl/src/lib.rs` from it with the Handlebars templates of `tools/bindgen/templates/`, and writes the model as `zig-out/api/ztcl.json`. `zig build bindgen-check` fails when a file differs, and the C library fails to build when an export differs from the model. Go and Rust get `ComputeLeft` and `HasJit` (`compute_left` and `has_jit`), and Rust exports the type `Sink`.
- **The C API, Go, and Rust get commands of the host, variables, and errorInfo** (#1924). `ztcl_register` makes a command that calls a function of the app, with `ztcl_set_result` for its result. `ztcl_set_var`, `ztcl_get_var`, and `ztcl_error_info` set and read a variable and give the trace of the last error. Go has `Register`, `SetVar`, `GetVar`, and `ErrorInfo`, and Rust has `register`, `set_var`, `get_var`, and `error_info`, all from the model of bindgen. A parameter of text in `include/ztcl.h` now has its length as `NAME_len`. `./dev check run bindings` runs the new tests of the C API and of both bindings.
- `ztcl::pdf` edits and saves a file of `open` (#1992). `set` changes a value by its path and `new` adds an object, with `-data` for a stream. `insert` copies pages from another file (a merge), and `remove`, `move`, and `pageset` change the pages. `info` and `metadata` write the document information and the XMP. `bytes` writes the file in full, with only the objects that it reaches, or as an incremental update that keeps the bytes of the file, with `-objectstreams` for object streams and a cross-reference stream. An encrypted file stays encrypted with its keys.
- `ztcl::pdf display` gives the display list of a page of a file: each fill, stroke, image, and glyph that a viewer draws, in order, with its paths, its colors as RGB, its opacity and blend mode, and the tree of the clips (#1993).
- `ztcl::pdf display` gives the outline of each glyph as SVG path data on the page, from the TrueType, CFF, or Type 1 program of its font (#1993).
- `ztcl::pdf display` gives the transparency groups, the soft masks, and the cells of tiling patterns of a page as a tree of groups, and each item names its group and its soft mask (#1993).
- `ztcl::pdf display` leaves out the optional content that is off in the default configuration of the file: marked content, forms, images, and annotations of an optional content group or membership dictionary that is off (#1993).
- `ztcl::pdf display` gives the shadings of a page, of types 1 to 7 with their colors, for `sh` and for a fill with a shading pattern, and the colors of Separation and DeviceN through their tint transforms (#1993).
- `ztcl::pdf annotations`, `annotate`, `annotset`, and `annotdelete` read, add, change, and remove the annotations of a page of a file of `open`, with an appearance stream for each type that they make: notes, text boxes, the marks of text, lines, shapes, ink, and links (#1994).
- `ztcl::pdf` draws on a file of `open`: `text`, `rect`, `line`, `place`, `link -uri`, and `page` work on its pages (#2022). A document of `create` takes `set`, `insert`, `extract`, and the other commands of `open`, and `bytes -objectstreams`.
- **A menu of the programming language on the site** (#2045): Tcl, C, Zig, Go, Rust, or JavaScript. On each page of the command reference, the section Examples has a tab for each language: the examples in Tcl, and the program of `tools/docs/ports.tcl` that runs them with the API of the language. The menu in the top bar opens the same language on each page, and keeps it from page to page. A page with no program in the chosen language says so.
- The page of each release of the changelog has its parts as h2 headings.
- **Ports of the reference** (#2047): `tools/docs/ports.tcl` writes the examples of each page of the command reference as programs in C, Zig, Go, and Rust, and `tools/docs/ports-check.tcl` checks that each one prints the results of the page. The new Go binding `bindings/go/ztcl` and Rust crate `bindings/rust/ztcl` wrap `include/ztcl.h`. `libztcl-embed.a` now brings the compiler runtime of Zig, so a C program links it with its own linker.
- **Capabilities in the C API** (#2048): `ztcl_allow` turns on capabilities by name, such as `"event,package"`, as the flag `--allow` of the `ztcl` program does: `clock` and `event` get the clock of the host, `channels` makes `stdin`, `stdout`, and `stderr` channels, `file` and `channels` give the files of the host when there is no root, and `exec` and `env` get the environment of the process. The Go binding has `Interp.Allow` and `Interp.SetErrorOutput`, and the Rust crate `Interp::allow` and `Interp::set_error_output`. The ports of the command reference now cover 190 of 195 entries, each in its own folder. Two fixes came with them: `thread::create -stack` no longer stops a program that links libc, where the static TLS of the process takes room from the stack of the thread, and `ztcl::websocket` no longer gives a background error when a frame over `-maxframe` closes the connection.
- **The search of the site shows the code of the menu Language** (#2050). The pane of a command and "Run it here" of the search page show its examples in C, Zig, Go, Rust, or JavaScript, and a note when a command has no port in that language.
- **Programs, SDKs, and runtimes** (#2062): the page `docs/sdks.md` tells which form of ztcl a reader needs, with the files of each release, and a check keeps it in line with the release.
- **`ztcl runtime` and `ztcl sdk`** (#2066): `ztcl runtime install TARGET` downloads the runtime of another platform for `ztcl build --target`. `ztcl sdk install` and `ztcl sdk env` give a C, Go, or Rust program the embed SDK. Both check the signed list of the release, as `ztk runtime` and `ztk sdk` do. The release has the runtimes, the SDKs, and the list.
- **A new variable with a relative namespace name follows Tcl 8.6** (#2072). `set`, `lappend`, `append`, `array set`, and `variable` in a proc or a namespace body make the variable below the current namespace only, and give the error "parent namespace doesn't exist" when that namespace is missing. Before, they used a namespace of the same name from the global namespace, or made a nested namespace. `global` takes a qualified name from the global namespace, and does nothing outside a proc. `incr` and `array set` give the words and the error code of Tcl.
- **ztcl for ARM64 Windows has its files, channels, `exec`, `ztcl::pty`, `ztcl::watch`, and serial ports** (ztcl#2093): the Windows system layer, which was on for x86-64 only, now builds for `aarch64-windows` too, and a program that links ztcl, such as ztk, compiles for ARM64 Windows. It has no JIT and no coroutines.
- **`http::geturl` of an `https` URL works with `-timeout` and `-command`** (#2105). A TLS channel reads in non-blocking mode, and `fileevent readable` sees the records that the TLS layer holds. Before, `fconfigure -blocking 0` on a TLS channel gave an error.
- `src/bytescan.zig`, one vector scan of bytes for the parsers of ztcl: the first byte of a set, the first byte out of it, and the count, with sets made at compile time or at run time. The HTML tokenizer scans its runs of text with it, also over the characters past ASCII, at 1.5 times the speed of its first form on the pages of the site, and 1.9 times on text in other scripts. The parser of Tcl scripts, `split`, `string map`, JSON, Markdown, `ztcl::template`, `regexp`, and the sentences of `ztcl::text` use it in place of their own loops.
- `ztcl::text find ?-not? ?-start INDEX? CHARS STRING` and `ztcl::text count ?-not? CHARS STRING`: the first character of a string in a set of characters, and the count of them, with the same vector scan.
- `zig build html-fuzz`, the fuzzer of the HTML tokenizer, and `zig build html-bench`, its benchmark.
- The module `ztcl::html` (#2112), with the commands `tree`, `html`, `text`, `find`, `errors`, and `dump` on the HTML parser of `src/html/`. Each command parses its HTML and gives a plain value, with no handle. `html` writes the tree by the serialization algorithm of 13.3 of the HTML Living Standard, `text` gives the text with a separator between blocks, and `find` gives the elements of some names as nodes, HTML, or text. A parse counts in the memory limit and the compute limit, no walk of the tree recurses, and each result is linear in the size of the tree.
- The tree builder of the HTML parser in `src/html/` (#2112): the insertion modes, foreign content, templates, the adoption agency, the fragment parsing algorithm, and the `selectedcontent` of a `select`. `zig build html-test` runs the 1,967 tree-construction tests of WPT (with no script), as documents and as fragments, and all their trees match.
- A parse of the HTML parser needs time and memory in proportion to its input. The stack of open elements keeps an index, so a check of scope reads two entries; no walk of the tree recurses; and a document stops with `error.DocumentTooLarge` past a budget of 256 bytes of nodes for each byte of input, which a document of clones of formatting elements reaches.
- The tokenizer of a new HTML parser in `src/html/`, written from the HTML Standard (#2112): its 84 states, the character references, and the parse errors with their positions. It is a Zig module of its own, and `zig build html-test` builds it alone and runs all the tokenizer tests of html5lib-tests, which pass. The tree builder and the module `ztcl::html` follow.
- **A method in a coroutine keeps its context after a resume:** each coroutine has its own calls of methods. Before, the return of the method that made a coroutine removed the call of the method that the coroutine ran, so after a resume `self`, `my`, and `next` failed with "self may only be called from inside a method", or the interpreter read a freed record. Tests oo-22.3 to oo-22.6 and oo-35.7.1 of Tcl pass (ztcl#2119).
- **The radio buttons of the tabs have no place in the accessibility tree when the menu Language chooses the tab** (#2124). They had no name there. The check of the accessibility of the site in CI is again under its time limit.
- `ztcl::pdf font` takes a variable TrueType font, such as Inter, and `-axes {wght 700}` picks the instance (#2131). The PDF gets a static font with the outlines and the advances of that instance, from the deltas of `gvar` and the map of `avar`. Without `-axes` the font gives its default instance; before, a variable font gave `ZTCL PDF UNSUPPORTED`. In Zig, `Doc.addFontInstance` takes the axes, and `Doc.addFont` takes a variable font too.
- **A renamed import runs in the namespace of its origin:** `rename` of an imported proc changed the namespace of the origin proc, so `namespace code` in it gave the namespace of the import. The `Export` helper of the Tk tests (`constraints.tcl`) needs the namespace of the origin.
- **The reference marks each extension of ztcl inside a standard command** (#2149): the word `ztcl VERSION` on a command, subcommand, or option gives the label "ztcl only, since VERSION" on its page, in the shell help, and in `ztcl doc`. The new page [ztcl extensions](docs/extensions.md) lists them. The `-grapheme` forms of `string` and `split` and `interp create -meter` have the mark. `file sync CHANNEL` and `file sync -dir PATH` are the same command as `ztcl::file sync`, and the error "bad subcommand" of `file` does not list them.
- `ztcl::crypto` signs and checks ML-DSA signatures, and the TLS client offers X25519MLKEM768 first (#2171). `sign`, `pubkey`, and `verify` take `ml-dsa-44`, `ml-dsa-65`, and `ml-dsa-87` (FIPS 204), the post-quantum choice. Ed25519 stays the default choice. `ecdsa-p256-sha256` is for compatibility only: `verify` keeps it. The client of `ztcl::tls` offers the hybrid group X25519MLKEM768 first, with a key share for it and one for X25519, then X25519, P-384, and P-256 last.
- **ztcl::audio gives the reason of an interruption** (#2180): on iOS 17 and later, the event `{interruption began}` has the key `reason` when iOS gives one: `route` for a lost output, such as headphones out, `suspended`, or `mic`. A script can tell such an interruption from a call.
- **ztcl::device services browses and resolves DNS-SD services** (#2183): `ztcl::device services browse TYPE -command SCRIPT` finds the services of the local network, such as `_http._tcp`, and `resolve` gives the host, the port, and the TXT record of one. The embedder lists the types that a script may use (`Interp.services_allow`, `--services-allow` of the `ztcl` program); the list is empty by default. macOS and iOS use `dns_sd` of the system; Linux, Windows, and Android come later.
- **Capabilities past 32** (#2186): `interp.Capability` is an `enum(u64)`, and `Interp.allow`, `Interp.capabilities`, and `Capability.parse` take and give 64 bits, so a new capability has a bit past 31. Each capability keeps its bit. An embedder that keeps the bits in a `u32` changes the type to `u64`. `ztcl_allow` of libztcl turns capabilities on by name and keeps its form, and the calls of the web build keep their 32 bits.
- **Background errors with no `event` capability:** a callback of another capability, such as the accept command of `socket -server`, that fails now reports its error through `bgerror` or to the error output. Before, the only output was `invalid command name "::tcl::Bgerror"` (ztk#1545).
- **A replaced command of a built-in ensemble runs.** A proc, an alias, a rename, or a coroutine that replaces a command of a map, such as `::tcl::info::loaded` or `::tcl::string::length`, is what `info loaded` or `string length` then calls, as in Tcl. Before, the native command ran and the new one was not called. `rename` to a name that exists reports the name as the script gave it.
- **The page learn/, which sends a click on Learn to the first lesson, has the background of the site, so the click shows no white page.**
- **The changelog of the site has a page for each release**, a row of tabs of the newest releases, and a list of all the releases, as on the site of ztk. Under Unreleased it shows only the entries that no release has: the files of a release folder of `changes/` are in `CHANGELOG.md` already. The entry of the suite counts of 2026-12-09 moves to the release v1.0.0-beta.16, and the site builds with Flight Manual v1.0.0-alpha.7, whose search panel shows the whole preview of a command.
- **A child interpreter has the `exit` and the `load` of its parent**, as each child of Tcl has both. A parent with neither, such as the default interpreter, gives none. A safe child keeps them hidden, as before.
- **The Zig module exports `ucd`**: `ztcl.ucd.isWordChar` is the word rule of `string wordend` and `tcl_wordchars`.
- **Hooks of Claude Code:** `tools/claude/guard` enforces the rules of commits, pushes, and merges for each Claude Code session in this repo. The agents `scout` and `drafter` do searches and first drafts with cheaper models.
- **Copyright lines:** each source file of ztcl now has the line `Copyright (c) 2026 Jeremy Collins` before its SPDX line, and so do the files that the generators write. The new check `copyright` finds a header without the line.
- **`exec` follows tclsh in two more cases**: a pipeline with no input redirection reads the standard input of the application when the `stdin` channel is a file of the host, and a pipeline of `&` keeps running after the `ztcl` program that acts as tclsh ends. An embedder still gets an empty input and the kill of each `&` pipeline at the end of the interpreter.
- **`binary format` clamps a double beyond the float range, and NaN keeps its sign** (fx-binary): `f`, `r`, and `R` give the largest finite float. `-NaN` and `NaN(hex)` read as numbers.
- **dict** (fx): `dict merge` keeps the first dict as is when no other dict has a key, and `dict with` ignores a path that the script removed.
- **Suite stand-ins:** `testexprlongobj` and `testexprdoubleobj` give the formatted result, and the double stand-ins accept big integer text (expr.test 39.x).
- **Suite shim** (fx/fileName): the stand-in for `tcltest` removes the folder that the blocked link tests of `fileName.test` leave in `globTest`, so the glob tests 11.18 to 14.15 run on a clean tree.
- **Clamped normalize and empty glob part** (fx): `file normalize` keeps `..` above the root at the root, and `glob -dir DIR {{}}` gives DIR with no trailing slash.
- **Namespace import and forget** (fx-namespace): `namespace import -force` finds a loop through a shared command, and `namespace forget` matches the origin name of a renamed import.
- **Tcl suite:** `subst` reports a syntax error in a bracket after `continue`, (parse.test).
- **Interpreter:** an alias call passes the looked-up name through `trace.callNamed`, so no stale name stays between traced commands.
- **Suite shim and regex:** `testregexp` rejects conflicting `-xflags` and handles the flag `s`, and `\U` reads up to eight hex digits (reg.test).
- **Traces:** `array get` runs read traces, array traces fire only on an array or an undefined variable, and late leave traces run.
- **Octal and `\U` escapes follow Tcl**: `\741` is `\74` then `1`, and a `\U` escape stops reading digits once its value passes 0x10FFF, and the later digits stay as text.
- **Util conformance** (fx/util): list quoting of a leading `#`, `concat` of a backslash-space, `string match` ranges ending in `]`, `-NaN`, a shared `tcl_precision`, and `end` index with spaces now follow Tcl.
- **Variables** (fx-var): `info vars` lists a variable that `variable` declared with no value, `namespace delete` runs the unset traces of its variables, and `global :v` links the variable `:v`.
- **zlib** Add `zlib::pkgconfig`, the package `zlib`, and the short option `-header` of `zlib gunzip`.
- **The search field of the top bar of the site is wider on a laptop**: 360 to 640 px, in one row with the brand and the buttons from 1024 px, and in a row of its own from 721 to 1023 px, as on the site of ztk. The deploy checks the top bar in Chromium and in Firefox (`tests/web/site-header.mjs`).
- **Embedding:** `Interp.on_deinit` is called first when an interpreter is deleted, while it still works, so an embedder can free the data of a child interpreter, such as the Tk app of ztk.
- `load` with no loader of C packages, in an interpreter with the capability `package` (as the `tclsh` names have): it checks its words and gives the errors of Tcl, and a load by name gives "isn't loaded statically". The options of `load` come only before the last word, as in Tcl.
- **`ztcl::tensor` runs on the GPU of a Mac**: each macOS build has a Metal backend with the commands of the CUDA backend, with `--allow gpu`. The element ops, the matmuls in fp32, the reductions, and the index ops give the bits of the CPU. `ztcl::train` trains a model of 4.9M params about 3 times faster than the CPU of an M1. Metal has no f64, so f64 tensors stay on the CPU.
- **Fewer waits for the GPU in training**: `clip` and `trainer step` read their sums and losses from the GPU in one read each, and `expr {$t eq ""}` makes no text of a tensor, so it copies no tensor from the GPU.
- **`namespace delete` runs the unset traces of its variables:** as in Tcl 8.6, each unset trace on a variable of a deleted namespace runs with the full name of the variable, after the namespace is gone and before its variables and commands go. They did not run. ttk/entry.test of Tk needs it for a `-textvariable` of a deleted namespace.
- An embedder can ask its user when the network policy refuses a connection (beetlebugorg/ztk#1937): `Interp.net_ask` gets the host and the port of each refused connection, and of each refused DNS lookup, of the root interpreter. When it returns true, it has changed `Interp.net`, and the check runs once again with the new policy.
- **Reference**: each option of `ztcl::pdf annotate` has a description.
- **Projects:** The key `allow` of `ztcl.project` takes the grants of ztk, `webview`, `chromium`, and `hotkey`, next to the capabilities of ztcl. `ztcl run` and `ztcl build` leave them out.
- The release code (`src/cli/release.zig`) takes the largest size of a download (`Config.max_size`, 256 MiB by default), for a large package of `ztk get` such as Chromium (beetlebugorg/ztk#1871).
- The release code of `ztcl runtime` and `ztk runtime` (`src/cli/release.zig`) takes a folder of the cache and a start of the names of its environment variables, and gives the newest release of any version (`latestRelease`), for the packages of `ztk get` (beetlebugorg/ztk#1871).
- The property test `captree` (`src/captree_tests.zig`) builds random trees of interpreters with random capabilities and random `interp create`, `expose`, `hide`, `invokehidden`, `alias`, and `delete` steps, and checks after each step that no child reaches a capability that its parent lacks. `zig build test` runs fixed seeds; `zig build captree -Dcaptree-seeds=N` runs N seeds.
- **Closer to Tcl in child and safe interpreters.** A `puts` to a standard channel that the child closed fails with `can not find channel named "stdout"`. An error of `interp invokehidden` has the hidden command in its trace. The `encoding` of a safe child takes a prefix of `convertfrom`, `convertto`, `names`, or `system`, and runs the hidden `encoding` of the child. A safe child that has `file` hidden by the rule of Tcl keeps the commands of the subcommands that read no file, such as `::tcl::file::split`.
- `interp create -safe -strict`, and `Interp.safe_strict` for an embedder: the rule of 1.0.0-beta.16, where a safe child has each command of each capability of its parent hidden. The property test `captree` checks both rules.
- **The search field of the top bar is 300 to 440 px wide**, in one row with the brand and the buttons from 721 px: wider than before #2078 and not stretched across the bar.
- **Sockets follow Tcl in more of socket.test**: `socket -server` with `-myaddr NAME` listens on each address of the name, and its `-sockname` lists each one; `socket -async` tries each address of the host in turn, with no handler of the script; a non-blocking read or write sees the end of a connect with no turn of the event loop; a read after a failed connect gives "socket is not connected", and `close` reports the error of a write of the event loop; `-sockname` and `-peername` are empty while the socket connects.
- **`tape causal` keeps the masks of the last 4 sizes only:** it kept an n by n mask for each size it saw, so a training run over sequences of many lengths, or a generation that grows one token at a time, held gigabytes of GPU memory in masks. And a GPU allocation that the driver refuses for lack of memory now runs a collection and tries again, as an allocation above the GPU memory limit does.
- **`ztcl::tensor causal` and `causalgrad`: causal self-attention with no table of n by n:** one command gives softmax(Q K^T / sqrt(d) + M) V and one its gradients, with `-spans` for a batch of examples stacked. The bits are those of the steps of the tape method `causal`. On the CPU the tape method is now one node of these commands, and it takes `-spans` on each device. The backward of `$t rows` no longer builds a tensor of the full size for each slice, so a batch in one tape is faster than a tape for each example.
- **Fused attention kernels on CUDA:** on a CUDA GPU, `causal` and `causalgrad` run fused kernels for f32 and a head width of 32, 64, or 128, within 2e-6 of the CPU, with no table of n by n, and the tape uses them. `causal -stats` gives the statistics of each row that `causalgrad -out O -stats L` needs on a GPU. A `sumto` of the rows of a matrix, the gradient of a bias, runs a kernel about 20 times faster with the same bits. A batch of 4 examples of 900 tokens trains in 170 ms per step on an A10G, from 460 ms.
- **A new channel takes a free standard slot** The first channel that `open` makes after `chan close stdout` is named `stdout`, as in Tcl. The same holds for `stdin` and `stderr`. `open "|cmd &"` is no longer an error. The `&` goes to the command as an argument, as in Tcl. These changes pass 4 more tests of `chanio.test`.
Fix three tests of clock.test: `clock format -locale current` follows the msgcat locale, and `%Ey` pads the year of an era to two digits when the locale has no numerals.
- `interp share` and `interp transfer` give a channel to a child interp. A safe interp has no standard channels until one is shared. `file owned` is false for the root of a sandbox.
Add the command `::tcl::pkgconfig` (`list` and `get`). It makes the 9 open tests of config.test pass.
- **http11 suite file** (ts-http11): `http11.test` passes 42 tests, up from 37. The HTTP client ends a chunked reply at the empty line after the last chunk. An HTTP/1.1 reply with no `Connection` header keeps the connection open.
- **`info frame` places the words of `{*}`.** The test file `info.test` passes 13 more tests. A quoted word after `{*}` that has no escape keeps its place in the source, as a braced word does. A literal word after `{*}` is parsed on each call, so its items keep that place. A command with two such scripts, such as `for`, finds the place of each.
Fix `chan copy` and `open |cmd &`.
- A `-map` of an ensemble with a repeated key keeps the last value.
- A name in `namespace eval` finds the global variable after `unset` of the namespace variable.
- A running proc keeps the value of a variable that `namespace delete` removes.
- `info commands` with a plain pattern lists the namespaces of the path, and a delete trace of a command runs while the command exists.
- A hidden command of a built-in ensemble runs with `interp invokehidden`.
**Fix the error trace of break and continue outside a loop in a proc.** The trace now has the line of the proc, as in Tcl. The suite tcltest gets normalizeMsg.
Make 45 more tests of reg.test pass in ztcl: the info flags of `regexp -about` for ranges, locale names, classes, `\a`, comments, and `\U` past U+FFFF.
`tailcall` now stores its command in the frame and runs it after the proc ends with no error, as Tcl does. A `catch` around `tailcall` no longer drops the call. `tailcall` with no words clears a scheduled call. The command name resolves in the namespace of the proc. Four more tests of `tailcall.test` pass.
- **Compatibility: tcltest.test** The test file `tcltest.test` passes 42 tests, from 2. `interp create` with a qualified name, such as `::a::i`, makes the command in that namespace. A trace on one element of an array runs while a trace of another element of the same array runs, as in Tcl. `--library` puts the folder in `auto_path`. The suite gives the real `tcltest` package to a file that runs it in a child.
- **Variable traces and links of array elements follow Tcl.** A write trace that unsets a variable makes `set`, `append`, `lappend`, and `incr` return the empty string. A write trace that changes the value makes these commands return the changed value. A link to a missing element names the local variable in the error. More tests of `trace.test` pass.
- `zlib stream` and `zlib push`. A stream has the subcommands add, checksum, close, eof, finalize, flush, fullflush, get, header, put, and reset. A compress stream writes its blocks at `flush` and `finalize`. A decompress stream decodes the input when the data is whole. `zlib push` puts a native transform on a channel: a write compresses and a read decompresses. The channel has the options `-checksum`, `-dictionary`, `-header`, and `-flush`. Dictionaries are not supported yet, and a `zlib gzip -header` value with a text of 256 bytes or more, or with a character above 0xFF, is an error as in Tcl.
- **`unknown` follows Tcl for an autoloaded command**: a code other than ok and error, such as `return -code error -level 2`, goes to the caller with its options, the command runs under the name as it was typed, a caught `return -code error` has `-errorcode NONE`, and `tcl::HistAdd` of the Tcl library loads through `auto_index`.
- **No `env` from `--allow exec` in a build with no `exec`**: `exec` turns on `env` only in a build that has `exec`. The WASI build has no `exec`, so `--allow exec` there keeps the array `env` absent, as the default is.
- **New:** on Windows, `package require registry` gives the `registry` command of Tcl (1.3.5) with the capability `registry`, on the keys of its allow list: a key outside the list is `unable to open key: Access is denied.`, and `registry broadcast` is an error.
- `fsroot.setWindowsPaths` for an embedder on Windows: the paths of the root folder follow the rules of Windows, with the root as the drive of the real root folder (`C:/a` is `/a`, `c:a` counts from the current folder, `\` is a separator), and another drive, a share, or a device path stays outside the root. The paths of the commands that show a path come in a later change.
- **The Zig module exports the PDF reader and writer:** `@import("ztcl").pdf` is the reader of `ztcl::pdf`, and `@import("ztcl").pdf_writer` is its writer: pages of vectors, embedded subsets of TrueType fonts, and images. ztk uses the writer for the PDF export of a canvas (ztk#1228).
- `ztcl lsp` is a language server for Tcl on standard input and output (#1165). It gives diagnostics for a missing brace, bracket, or quote, document symbols for procs, namespaces, and classes, go to definition, find references, go to implementation, and call hierarchy (incoming and outgoing) for procs and methods, hover with the synopsis of a built-in command or the comment of a proc, and workspace symbols. The server reads a workspace file again when its mtime changes, and handles `didSave` and `didChangeWatchedFiles`. A request stops its scan after 2 seconds and returns a partial result. It never runs the code of a file, and a limit on the size of a message, the count of open files, and the files scanned keeps a broken message from stopping it. The repo has a Claude Code plugin (`tools/claude/plugins/ztcl-lsp`) and a marketplace file (`.claude-plugin/marketplace.json`). The page `docs/lsp.md` has the setup for Claude Code, VS Code, Neovim, and Helix.

### Changed

- The HTML tokenizer reads tag names, attribute names, and unquoted attribute values a run at a time, checks the UTF-8 of its input a vector at a time, and finds a character reference with its `;` in one search. It reads the 1,204 pages of the site at 365 MB/s, and text in Japanese, Russian, and Greek at 1.2 to 1.5 GB/s.
- `string first` and `string last` find a needle of up to 64 bytes a vector at a time, with the first and the last byte of the needle as the filter.
- The default recursion limit is 1000, as in Tcl, and `interp recursionlimit` takes any limit above 0. The levels count as Tcl counts them: each proc call, and each script of a command that the compiler of Tcl does not put inline. A new child gets the limit of its parent. A limit below the level of `interp recursionlimit` fails that command with `falling back due to new recursion limit`. The native stack guard and the limit of nested scripts stay as a second limit with the same error.
- A safe child (`interp create -safe`) has the commands of the capabilities of its parent as hidden commands, as Tcl hides `exec`, `open`, `file`, and `socket` in a safe interpreter. `interp invokehidden` runs one with its capability, and `interp expose` gives the capability to the child. A capability that the parent lacks gives no command, not even a hidden one, so a child never has more than its parent.
- A safe child (`interp create -safe`) has the commands of the safe interpreter of Tcl, each one only when its parent has the capability of the command. The safe ones are visible (`chan`, `read`, `gets`, `close`, `clock`, `time`, `pid`, `interp`, and the others), and the others are hidden, with the names of Tcl (`exec`, `open`, `file`, `socket`, `source`, `tcl:file:exists`, `tcl:encoding:dirs`, and `exit` and `load` of the parent). In a safe child, `file` refuses the subcommands that Tcl hides. The commands of ztcl that the safe interpreter of Tcl lacks are absent.
- On Windows a root folder follows the path rules of Windows by default, as in tclsh: `pwd` gives `C:/` at the root, `C:/a`, `c:a`, `\a`, and `//?/C:/a` name files of the root, and another drive, a share, or a device path is outside it. `--root-paths posix` of the `ztcl` program, or `fsroot.setWindowsPaths(it, false)` of an embedder, gives the paths of POSIX. A thread gets the rule of its creator.

### Fixed

- **Build fixes for wasm and wasi** (main) `zlib push` needs channels, and the build of the targets without channels no longer fails. The parent pointer of a level has the right alignment.
- `glob -types l` matched no symbolic link, also inside a list such as `-types {d l}` (#1708). As in tclsh, `l` now matches a link itself, also a link that names no file, and each other type matches the file that a link names. In 8.6 mode `glob ~nouser/*` gives the error "user "nouser" doesn't exist" again.
- `ztcl::pdf bytes -encrypt` encrypts the palette of an image with the other strings of the file, so a reader shows its colors (#1992). The writer of `create` now writes through the writer of `open`.
- **A page of prose no longer says that it is in Tcl only when it has the code of the menu Language** (#2052). A page with no tabs, such as Embedding, shows the note only when it has no code block in that language. A new check, `./dev check run site-lang`, tests the menu Language on the reference, the prose, and the search at a width of 1280 and 390 pixels.
- On iOS the output of `ztcl::audio` plays in the category `playback` of the audio session, so Silent mode does not mute it and it plays with the screen locked (#2096). The new option `ztcl::audio configure -category playback|ambient|playandrecord` sets it; while `listen` has an input open, the session stays PlayAndRecord with the output on the speaker.
- A tag with many attributes took time in the square of their count in the HTML tokenizer: 2.7 seconds for 50,000 attributes. A tag of 16 attributes or more checks for a duplicate name with a hash set.
- With `--allow random`, `rand()` gave the same numbers in each run (#2116). The first `rand()` before any `srand` now takes its seed from the entropy of the system, as tclsh takes one from the clock. Without the capability the seed stays 1, so a sandboxed script stays deterministic. A `ztcl` program with the name `tclsh` turns `random` on.
- In a release build, the memory limit stopped the same script in one run and let it finish in the next (#2132). A heap block kept the words of its last use, so an old pointer in it kept dead blocks alive, and the peak of the memory count changed with the addresses of each run. A block that holds pointers now starts with zero words. The peak of the script of the issue is now the same in each run, and about a quarter of the peak before.
- **Compact with an ensemble with -unknown:** a compact of an interpreter with an ensemble that has `-unknown` read freed stack memory, which could crash it or make the compact fail. It now copies the handler in place.
- The Changelog page of the site shows the time of each entry: the build of the site in CI writes the times too (`tools/docs/change-times.tcl`). The areas are finer: Text Processing, Machine Learning, Audio and Speech, Bindings, and Performance, and Docs has only the entries about the docs.
- A child interpreter gets the `load` of its parent when the parent has a `load` of an embedder, such as the `load {} Tk` of ztk. Before, the `load` of the capability `package` took its place, and `load {} Tk` in a child failed with "isn't loaded statically".
- Literal bodies of `if`, `while`, `try`, `catch`, and the like that nest past 5/4 of the recursion limit fail with "too many nested compilations (infinite loop?)", as in Tcl. A deep nest of `try` uses less native stack, so 1500 levels of it run.
- **`dict get $d a b` reads a dict in text one time**: each level of a path of keys keeps its dict form, as in Tcl. Before, a large inner dict was parsed again at each `dict get`, and `ztcl::train::checkpoint load` of a model of 5M params took 42 s.
- **`file copy` copies a named pipe** (FIFO) as a new named pipe on Linux, as tclsh does, where it gave "permission denied".
- **`file attributes -owner` and `-group` in a root folder** give the names of the host, as in tclsh and in host mode, in place of numbers. A user or a group with no name stays a number.
- `clock` gives the day of the year of a Gregorian date after the change, reads military zone letters and `+02` zones, has `::tcl::clock::ClearCaches`, and knows the locales de and ja (tests clock-32.1, 58.1, 59.1, 59.2, 62.1, 66.1, 67.4, 67.5).
- `env.test` cases: the interps of one family share the array `env`, as in Tcl, so a write or an unset of an element in a child reaches its parent and the other way, and `unset env` removes an interp from the family. The runs of the Tcl suite start the runner with a fixed environment in place of `--exec-env`, so each program of `exec` gets the array `env` as the test leaves it.
- On Windows a program of `exec` that is a link gets the path of the link as the first word of its command line, as in Tcl: a link `tclsh8.6` to the `ztcl` program acts as tclsh 8.6. The final path of the link stays the one that runs and that the checks see.
- On Windows `exec` puts an argument in quotes only when it is empty or has a space or a tab, as in Tcl: `a="b"` reaches the program as `a=\"b\"` on its command line.
- `io.test` cases of channels: a new `-eofchar` reads again the bytes that the old one cut off, `iso8859-1` writes `?` for a character above U+00FF, `fcopy` flushes its output and copies between binary and encoded channels as UTF-8, a blocked read of a reflected channel does not end `fcopy`, and a child interp has the defaults and the close state of the standard channels.
- On Windows `ztcl lsp` gives a file URI such as `file:///C:/w/x.tcl` for a path, and reads one with the colon as `%3A` or a server host (`file://srv/share/x.tcl`) as its path. A file that the editor reports by `workspace/didChangeWatchedFiles` under a root with `\` joins the index.
- `main.test` cases of the `ztcl` program as tclsh: `-encoding NAME FILE` reads the script in that encoding, a first word that starts with `-` is an argument, a script error prints its trace, and from stdin `tcl_interactive` holds a boolean, prints the result of each command and the prompts of `tcl_prompt1` and `tcl_prompt2`, and a stdin that a script makes nonblocking still gives each command. At the top level of an interactive tclsh, `unknown` runs a program of the name or the command of a unique abbreviation. On Windows, a program of `exec` with stderr on stdout (`>&`, `2>@1`) gets a handle of its own for each, so it can close one and keep the other.
- A closed standard channel: the next new channel (a file, a pipe, a socket, or `chan create`) is that standard channel too, in the order stdin, stdout, stderr, as in Tcl, and `chan names` lists no closed one. On Windows a program of `exec` with no redirection writes to the `stdout` and `stderr` channels of the interp.
- A channel that fills the place of a closed standard channel has its name, as in Tcl: after `close stdout`, the next `open` gives `stdout`.
- On Windows, as in tclsh: a device name (`com1`, `NUL:`) is an absolute path, and `file normalize` gives it in capitals; `file normalize` keeps a `//?/` or `//./` prefix; `///a` is `/a`; `file attributes` reads the root folder itself; `-longname` gives `/` separators; and `glob -nocomplain` on a folder outside the root gives no match.
- On Windows `glob` matches names with no regard to case, as in tclsh: `glob globc*` finds `GlobCapS`.
- `info exists` in a proc runs a renamed or replaced `::tcl::info::exists`, as Tcl does: the inline form of the bytecode checks the `info` command too.
- **Two fixes of channels from ioCmd.test**: `open` with `a+` starts at the end of the file with no O_APPEND, so a `seek` places the next write, and a `write` of a `chan create` handler that fails with `EAGAIN` keeps the bytes in the buffer of the channel and asks for write events through `watch`, as in Tcl.
- **`/dev/null` in a root folder**: on Linux and macOS, `open /dev/null` and `file type /dev/null` work below a root folder as in tclsh, on the null device of the host. No other name of `/dev` is there.
- A safe child has the aliases of Tcl: `clock`, `::tcl::mathfunc::min`, and `::tcl::mathfunc::max` run in the parent, and a child of `safe::interpCreate` has the procs `min` and `max` of init.tcl in their place. A child in Tcl 8.6 mode has its own `tcl_precision`, which shows in `info globals` only after its first read or write, with the value of its parent.
- **A standard channel on a socket is a socket channel**: when the `ztcl` program starts with a socket as its standard input, `chan configure stdin -peername` gives the peer, as in tclsh.
- **tclsh mode**: as tclsh, a new child interp sources `init.tcl` of the folder of `TCL_LIBRARY` when the variable is set and the file is there, with `env` and `file`. The new flag `--tclsh-mode` gives the rules of tclsh mode to the scripts of `ztcl`; the runner of the Tcl test suite uses it.
- **`ztcl::tensor graph`: a step on the GPU with no Tcl for each kernel:** on a CUDA GPU, the command captures the kernels of a step of training one time, and runs them again for each later step with the new tensors, with the same bits. A step of 4 by 900 tokens on an A10G goes from 186 ms to 140 ms. `adam` and `update` take the step and the learning rate as tensors of the GPU, `clip` keeps its sums on the GPU during a capture, and `cast` has GPU kernels from a float to a float and from i32 to a float. `ztcl::tensor gpu graph` has the steps of the capture.
- **Level 0 break, continue, and return codes.** A script file that ends with `break`, `continue`, or `return -code return` now gives an error with a trace and the file line, as tclsh does. An alias to a command of a child that runs `return` gives the result of the command. A proc that a delete trace of its own command replaces keeps its namespace.
- `chan copy` reports a script error of a reflected channel as `error reading "NAME": invalid argument` or `error writing "NAME": invalid argument`, as Tcl does.
- `open "|cmd &"` passes the `&` to the command as an argument, as Tcl does.
A new interpreter has its command in the namespace of its name, as in Tcl 8.6: a name with `::`, such as `[namespace current]::i`, is relative to the current namespace, and a plain name goes in the global namespace. The Tcl suite file `msgcat.test` passes 109 of 109 tests.
Pass 7 more tests of `namespace.test`.
- A write through `upvar` to a variable of a deleted namespace, or to an element of a deleted array, fails with the error of Tcl. A namespace that `namespace delete` ends while it runs keeps its variables until the script leaves it. `upvar` to an element of a missing array makes the array, `info vars` lists each link, and `upvar` in a `namespace eval` cannot link to a variable of a procedure. A body of `::tcl::dict::for` and of the other commands of the ensemble has the line of its word in `info frame`, and a newline in a `${...}` name counts for the lines of the words after it.
- `file pathtype c:a` on Windows is `volumerelative`, as in Tcl: a drive with no separator after it counts from the current folder of that drive. With the path rules of Windows in a root (`fsroot.setWindowsPaths`), `pwd`, `file normalize`, `file home`, `file volumes`, `file nativename`, `file separator`, and `file pathtype` show the root as the drive of the real root folder (`C:/`).

### Docs

- The section Unreleased of the page Changelog of the website groups the entries of `changes/` by area, newest first, with the time of each entry. A line with the comment `area: NAME` in a change file sets its area.
- The entries of a group on the page Changelog keep their indent under the title of the group.
- The command reference has entries for `interp share` and `interp transfer`.

## v1.0.0-beta.16 (2026-12-09)

The text of PDF pages, speech to text in one line, and one table of commands on each module page.

### Added

- `ztcl::pdf extract` gives the text of a page of a file of `open`, as one string or as its lines, words, or characters, each with its box, font, size, and color (#1991). It reads simple, Type 0, and Type 3 fonts with their encodings, `/Differences`, `/ToUnicode` maps, and CMaps, the widths of the 14 standard fonts, forms, `/ActualText`, and the appearances of annotations. `ztcl::pdf search` finds a text or a regular expression on the pages and gives the boxes of each match.
- One-line calls of `ztcl::speech` (#2012). `ztcl::speech transcribe FILE` gives the text with the default model, which downloads into the cache at the first call and loads once. `ztcl::speech listen -command puts` gives the live text of the microphone. `-model NAME` picks another model of the catalog or of the cache.
- `ztcl::speech` downloads its models (#2012). `models` lists a catalog of Cohere Transcribe 2 nano and Whisper tiny, base, and small, each pinned to one commit on Hugging Face with the size and the SHA-256 of each file. `fetch ?NAME? ?-progress CMD?` downloads a model into the cache folder over `ztcl::tls`, goes on after a stop, and checks each file. `import PATH` copies a folder into the cache for a machine with no network. `cache ?DIR?` gives or sets the cache folder. `load NAME` loads a model of the catalog or of the cache, and downloads a model of the catalog first.
- `tools/bench/speech-wer.tcl` gives the word error rate and the speed of `ztcl::speech` on a test set such as LibriSpeech test-clean, and scores the output of another tool with the same rules (#2012). `docs/dev/speech-plan.md` compares `ztcl::speech` with other local speech-to-text tools and lists the work that closes each gap.
- The bidirectional algorithm of UAX #9 in the Zig API of `ztcl::text`, as `text.bidi` (src/text/bidi.zig). `resolve` gives the embedding level of each code point of a text: the paragraph level by the first strong letter or by the caller, the explicit embeddings, overrides, and isolates, the weak and neutral types, the paired brackets, and the reset of separators and of the white space at the end of a line. `reorder` gives the visual order of a line, `mirror` the mirrored glyph of a code point, and `classOf` its Bidi_Class. The tables come from the Unicode Character Database 18.0.0 (tools/gen/bidi-gen.tcl), and the tests run all of BidiTest.txt and BidiCharacterTest.txt of the same version. ztk orders the text of Arabic and Hebrew with it.

### Fixed

- **The site builds again**: the pages of the modules mark their command tables with lines that Markdown shows as nothing, `[//]: # (commands NAME)`, in place of HTML comments, which Flight Manual reads as directives of a code block.
- **The search pane of the site shows the pictures in the dark scheme**: Flight Manual at a commit that gives each URL of srcset its path from the root.
- **The command reference on the site groups its commands by area again** in the left rail: Strings, Lists, and the other areas, each a group that opens and closes, with the group of the page open.

### Docs

- **The site, the README, and the compatibility page give the suite counts of main on 2026-12-09**: 39,628 of the 40,422 tests of the Tcl 8.6.16 suite that apply pass (98.0 %), up from 38,813 of 40,458 (95.9 %), with the same count with the JIT.
- **Each page of a module has one table of its commands**, made from the command reference by `tools/refdoc.tcl tables` (`docs/dev/pages.md`). Each row links to the page of the command. The check `module-tables` fails when a page and the reference differ, or when a module with commands in the reference has no table. The own lists of the same commands are gone from 40 pages, and the rest of their text has sections of its own: the events and hooks of `ztcl::markdown`, the `-grapheme` forms of `ztcl::text`, the rules of `ztcl::code`, and the end of a program at `close` of `ztcl::pty`.

## v1.0.0-beta.15 (2026-12-08)

Speech to text, sound input on each platform, and PDF files.

- **Added:** `ztcl::pdf` reads PDF files (#1989). `open` reads a PDF file of each version from 1.0 to 2.0, with cross-reference streams, object streams, and updates, and repairs a file with a damaged table of cross references. `status` gives the version, the counts of pages and objects, and how the file was read; `pageinfo` gives the size, the rotation, the boxes, and the label of a page; `get` gives any object as a typed list or as plain values, by its path; `stream` gives the data of a stream through the Flate, LZW, ASCII85, ASCIIHex, and RunLength filters and the predictors. `info` and `pages` read an open file too. The reader is a module of its own with the runtime safety checks in each build, and `zig build pdf-fuzz` fuzzes it.
- **Added:** `ztcl::pdf` reads and writes encrypted PDF files (#1990). `open -password` opens a file of the standard security handler with its user or owner password: RC4 of 40 to 128 bits, AES-128, and AES-256 of revisions 2 to 6, with the crypt filters of PDF 1.5, files that encrypt only their attached files, and SASLprep of an AES-256 password. `status` gives the security and the permissions of the file. `bytes -encrypt aes256|aes128 -password -ownerpassword -permissions` writes an encrypted file, with keys from the system (the capability `random`).
- **Sound input on macOS and iOS**: `ztcl::audio listen` and `ztcl::audio inputs` work with CoreAudio: the HAL on macOS, with `-device` for the name of an input device, and RemoteIO on iOS, in an audio session of the category PlayAndRecord. The samples come at the rate of `-rate`. A microphone that the user denied gives `ZTCL AUDIO INPUT`. An iOS app needs `NSMicrophoneUsageDescription` in its `Info.plist`.
- **Sound input for `ztcl::audio`**: `ztcl::audio listen ?-rate HZ? ?-device NAME? ?-block MS? -command SCRIPT` gives blocks of mono samples of a microphone to the event loop, `ztcl::audio inputs` lists the inputs, and `ztcl::audio stop micN` closes it. The new capability `mic` is off by default. Linux uses ALSA (and so PipeWire or PulseAudio), and Android uses AAudio.
- **Fixed:** `auto_execok` searches the `PATH` that `exec` gives its program: the array `env` as it is at the call. After `set env(PATH) ...`, `auto_execok` still found the programs of the old `PATH`, while `exec` searched the new one.
- `ztcl build` reads a runtime of up to 1 GiB. A Debug runtime with the AOT region was past the old limit of 256 MiB, and the build failed with `StreamTooLong`.
- **Fixed:** `ztcl script.tcl a b` gives the script `::argv` `{a b}`, `::argc`, `::argv0`, and `::tcl_interactive`, as tclsh does. Before, the script had no `::argv`, and `a` and `b` ran as more scripts. The words after the script are still more scripts when one of them is a flag of ztcl or a file `NAME.tcl` (ztcl#1862).
- **The C ABI of ztcl::speech** (`libztcl-speech`), with Go and Rust bindings: load a model, give it samples, and get the text and the word times.
- **int8 weights for `ztcl::speech`**: `ztcl::speech load PATH -weights int8` turns the big weight matrices into int8 with one scale for each output channel, and the matmul reads them directly. `MODEL info` has the new key `weights`.
- **Live text from `ztcl::speech`**: `MODEL stream` gives a stream command with `feed`, `flush`, `info`, and `close`. A worker thread decodes the audio again after each step, local agreement over two passes makes words final, and a voice detector ends an utterance after a silence. The event loop runs `-partial` and `-final` with the text. The C ABI has `ztcl_speech_stream_*`, and the Go and Rust packages have `Stream`. `tests/speech/stream.tcl` measures the latency.
- **Added:** the module `ztcl::speech` loads a speech-to-text model and gives the text of a WAV file or of samples. The first family is Cohere Transcribe 2 (`cohere_asr_v2`, Apache 2.0). The weights loader, the features, the kernels, and the tokenizer are native code, and the weights stay in a read-only map of the file. `load` needs the capability `file` (docs/modules/speech.md).
- **Added:** `ztcl::speech` runs OpenAI Whisper models (`model_type` `whisper`) in the safetensors layout of `transformers`, with the language detected from the first token when `-language` is `auto`. The tokenizer decodes the byte-level BPE of GPT-2 (docs/modules/speech.md).
- `ztcl::speech`: `MODEL transcribe -words 1` gives the time of each word for Cohere Transcribe 2, from its CTC head and alignment tokenizer. The C ABI has `ztcl_speech_words`, and the Go and Rust packages have `Words`. `tools/bench/speech.tcl` measures the real-time factor.
- **Fixed:** libztcl at the C API level 8.6 sets `tcl_platform(threaded)` to 1, as a Tcl 8.6 with threads. `_tkinter` of Python sends a call from another thread to the thread of the interp only when this element exists, so the call ran on the wrong thread before (ztk#1699).
- **Sound input on Windows**: `ztcl::audio listen` reads the default capture endpoint of WASAPI in shared mode, or the endpoint of `-device` by its name or id, as mono samples at `-rate` (Windows converts the rate and the channels). `ztcl::audio inputs` lists the names of the active capture endpoints, the default first.
- **Sound input on the web**: `ztcl::audio listen` works in `ztcl-host.wasm`. With `allow: ["mic"]`, `web/ztcl.mjs` asks the page for the microphone, and an AudioWorklet sends blocks of 20 ms at the rate of `-rate`. `mic` stays off by default. The playground has a new demo page with a level meter.

## v1.0.0-beta.14 (2026-12-08)

- **Fixed: a package built with the stub libraries of Tcl 9 loads into libztcl at 9.0 and 9.1** (#1363). The package `Tcl` has the version of the level, the package `tcl` exists at 9, and `tcl::tommath` gives the table of the bignum functions, so `Tcl_InitStubs` and `Tcl_TomMath_InitStubs` work.
- **libztcl at Tcl 9 has the bignum functions** (#1363). The 9.0 and 9.1 libraries export the `mp_` functions of `tclTomMath.h` as `TclBN_mp_*` and as `mp_*`, and `Tcl_NewBignumObj`, `Tcl_GetBignumFromObj`, and the other slots that take an `mp_int`. On Windows the build also makes `libtommath.dll`. A `_tkinter` built for Tcl 9 with `TCL_WITH_EXTERNAL_TOMMATH` needs them.
- **A test of the C API that Python's `_tkinter` imports** (#1365): `tools/libztcl/api.sh LEVEL [TCLSRC]` builds `tests/libztcl/tkapi.c` against the headers of the Tcl release of the level, checks its imports against the table of the level, and runs it on libztcl and, at 8.6, on the libtcl of the host. CI runs it at 8.6, 9.0, and 9.1 on Linux.
- **Event sources for embedders of libztcl** (ztk#1680): `notify.addSource` adds a loop of an embedder, such as the windows of libztk, to `Tcl_DoOneEvent`, so libztk needs no notifier of its own.
- **libztcl at 8.6 has the bignum functions of `_tkinter`** (#1968). The 8.6 library exports `TclBN_mp_init`, `TclBN_mp_clear`, `TclBN_mp_read_radix`, `TclBN_mp_to_unsigned_bin_n`, and `TclBN_mp_unsigned_bin_size` with the `mp_int` of the Tcl 8.6 headers, and `Tcl_NewBignumObj` and `Tcl_GetBignumFromObj` work there.
- **libztcl has the event functions of the C API** (#1969): `Tcl_DoOneEvent`, `Tcl_CreateTimerHandler`, `Tcl_DeleteTimerHandler`, `Tcl_QueueEvent`, `Tcl_ThreadQueueEvent`, `Tcl_ThreadAlert`, and on Unix the file handlers. `Tcl_DoOneEvent` also runs the `after` timers, `fileevent` handlers, and idle scripts of the interps of its thread.
- **`Tcl_EvalObjv` keeps the values of its words, and C gets bignums** (#1974): a word that is a double, an int, or a list reaches the command with that value, also with `TCL_EVAL_GLOBAL` in a callback, so `tkinter` gets a float back from `call("set", "y", 2.5)`. An integer outside 64 bits reaches C as an object of the type `bignum`, so `tkinter` gets an int from `call("expr", "2**70")`.
- **`aaudio.HostOutput`, the sound output of Android for `ztcl::audio`** (ztcl#1140). An AAudio stream of low latency, stereo f32 at the rate of the engine, with a data callback in Zig and the host time of each buffer from `AAudioStream_getTimestamp`. `libaaudio.so` loads with `dlopen`. A disconnect posts `{route other reason old lead 0}`, and `configure -device default` plays again on the new output. ztk fills it on Android.
- **`ztcl::audio configure -device default` plays on macOS** (ztcl#1140). `coreaudio.HostOutput` puts the default output of CoreAudio in the host table of an interpreter, with `audio_open`, `audio_close`, `audio_pause`, and `audio_resume`, as `wasapi.HostOutput` and `alsa.HostOutput` do. The `ztcl` program fills it on macOS, and an embedder such as ztk fills it on macOS and iOS.
- **`ztcl::audio load -layers` makes a sound of velocity layers.** `-layers {0.5 {soft1.wav soft2.wav} 1.0 {hard1.wav hard2.wav}}` gives each layer its highest gain and its recordings of one hit. A hit plays the layer of its gain: the gain of the step of a pattern, or the `-gain` of `play`. The recordings of a layer play in turn (round-robin), so a fast roll does not repeat one recording. The `-gain` of a track scales the sound and does not pick the layer.
- **`ztcl::audio cget -lead` gives the render lead.** The render lead is the time in ms from a frame in `render` to the ear. The device `offline` gives 0. A live output gives the lead of the last event `route`, else the latency that the host gave when it opened. `position -heard` now subtracts the lead from the clock, so a beat on the screen lines up with the sound. `configure` cannot set `-lead`.
- `ztcl::cdp launch` waits 60 seconds for the browser to start by default, up from 20: a shared CI host can be slow to start Chrome.
- **Fixed:** the Windows jobs of CI fetch the packages again: they skip the lazy package ghostty-themes, whose archive does not unpack on Windows.
- **Changed:** the docs deploy builds the site with the release programs only: ztcl of the release, the WebAssembly files of the npm package, and the Flight Manual action at its release. It compiles nothing.
- **Fixed: the Io of iOS ends the app on `isTty`.** `procio.libc_io` now has `fileIsTty`, `fileSupportsAnsiEscapeCodes`, `fileEnableAnsiEscapeCodes`, and `dirClose`. Before, it took the defaults of `Io.failing`, which are `unreachable`, so an embedder that asked whether stderr is a terminal stopped at launch (ztk#1571).
- **The key `background` of an iOS or Android target in `ztcl.project`** (ztcl#1141): `targets {ios {background audio}}` asks for the sound of `ztcl::audio` to go on with the app in the background. Each other value is an error. `ztk bundle` writes `UIBackgroundModes` `audio` from it.
- **Fixed:** the rail of the command reference gives each heading of an area more space above and below.
- **Fixed:** the rail of the command reference puts the commands of an area one step in below the heading of the area, in the mono font, with less space between them.
- **Changed:** the rail of the docs grows with the window, from 250 px to 340 px. A drag of its right edge, or the arrow keys on that edge, sets its width, and the browser keeps it; a double-click gives the default back. A name that is too long wraps.
- The docs site has the look of Ember: warm paper, ink text, the ember accent, and a green main action, in light and dark. `docs/site/ember.css` comes from the style guide of ztk and loads after `site.css`.
- **Changed:** `ztcl::template compile` and `render` compile a template one time to native ops, and a native renderer runs them. A render of the benchmark page takes 89 µs, against 177 µs for the Tcl procs of before, with the same output. The parser finds the delimiters in one pass of an Aho-Corasick automaton with a vector skip. `build` still writes Tcl procs.
- Fix a wrong result of tier 2 of the JIT for `sqrt`, `double`, `abs`, and a list index at the end of a branch of `?:`, `&&`, or `||` in a loop. The code used the kind at the join, not the kind that the instruction makes. A Debug build panicked there.
- **Changed:** each Zig cache of CI has a hash of the CPU of the runner in its key. A cache from a runner with other CPU features made the build runner of zig stop with a general protection fault (#1119).
- **Fixed:** CI fetches the packages of `build.zig.zon` before the first build, and keeps the global Zig cache in its own folder. Zig 0.17.0 stopped with a general protection fault when its build runner fetched a package in the middle of a build, so each job with an empty cache crashed.

## v1.0.0-beta.13 (2026-12-07)

The `zlib` command and the command `sqlite3`, `clock scan`, `expr`, and regular expressions that follow more of Tcl 8.6, `ztcl::template` in Zig with a faster compile and render, the host library and the shell in the npm package, and a docs site that keeps its configuration in this repository

- **`clock scan` follows Tcl 8.6** (#244).
  - The free form, a text with no `-format`, reads the grammar of `clock scan` of Tcl 8.6 (tclGetDate.y): zones such as `CEST` and `-0800`, weekdays such as `2 monday`, `next june`, ISO forms such as `19921023T235959`, a bare number as a time, stardates, and comments in parentheses. A text with two dates, two times, two zones, or two weekdays is an error, and a syntax error names its columns, as in Tcl 8.6.
  - With a `-format` in Tcl 8.6, the date comes from one group of fields, chosen as clock.tcl chooses it: `%J` before a year, month, and day, and a year alone does not change the date.
  - Tcl 8.6 checks the ranges of `%s`, `%J`, and `%u`, and of the seconds of `clock format`, and reads the era names `B.C.E.`, `C.E.`, `B.C.`, and `A.D.`.
  - A POSIX zone with no rules, such as `MET-1METDST`, changes to daylight time by the rules of the EU when it is east of UTC, as in Tcl.
  - The errors of an unknown option of Tcl 8.6 have the words of clock.tcl, and their error codes name the option.
  - In the suite, `clock.test` goes from 111 failures to 13.
- **`expr` follows Tcl 8.6 in more places** (#244).
  - A word operator such as `eq` is no operator when a letter follows it, so `false eqfalse` is an invalid bareword, and `0b11eq3` reads as `0b11 eq 3`.
  - A string operator, and `<`, `>`, `<=`, and `>=`, see the text of a number literal: `01 eq 1` is 0.
  - `abs`, `entier`, and `round` give back their argument itself when it needs no change, as Tcl does.
  - `sqrt` of an integer too big for a double takes the integer square root: `sqrt(10**400)` is `1e+200`.
  - In Tcl 8.6, a function whose argument is no number gives `expected number but got "x"` or `expected floating-point number but got "x"`, and a bad octal number adds `(looks like invalid octal number)`.
- **The parser of regular expressions follows Tcl 8.6 in more places** (#244).
  - An ARE skips a comment `(?#...)`, and in expanded mode a bound can have blanks: `{ 1 , 2 }`.
  - A bracket knows each collating name of Tcl, such as `[[.zero.]]`, and a range that ends in a class, as in `[0-[:digit:]]`, or a range after a range, as in `[a-b-c]`, is an error.
  - The director `***:` works in each syntax, `***?` is the error `invalid regexp (reg version 0.8)`, and another `***x` is a quantifier error.
  - An octal escape past 0377 gives back its last digit (`\701` is `8` and `1`), `\U` stops after 0x10FFF, and in Tcl 8.6 `\x` reads at most two digits.
  - In a BRE, `^*` and `^^` match a `*` and a `^`.
  - `regsub -all ""` puts the substitution before each character, and not at the end, as Tcl does.
  - In the suite, `reg.test` and `regexpComp.test` gain 31 tests that pass.
- **Fixed:** `regexp` gives the text of a group that holds a quantified `(?:...)` when a later part of the pattern has the same quantified group (#1856). `{^((?:=)+)\s*(.+?)\s*(?:=)+$}` on `== AB ==` gives `==` for the first group, as in tclsh 8.6.
- **Fixed:** `string is` and the classes of `regexp` take the class of a character from its Unicode category, as Tcl does (#1879). A symbol outside the BMP, such as U+1F510, is no longer alpha, a word character, or `[[:alpha:]]`. Each digit of category Nd is a digit, a format character such as U+00AD is control, and the ASCII symbols `$`, `+`, `<`, `=`, `>`, `^`, `` ` ``, `|`, and `~` are not punct. In the BMP, each class gives the result of tclsh 8.6.16 for each character of Unicode 16. Above the BMP, the classes follow Tcl 9: U+1D400 is alpha, and tclsh 8.6 gives no class there.
- **Fixed:** `ztcl bench` collects the garbage of its loop. A proc that allocated, such as one with `lsort`, stopped with "the script used too much memory" in a long run, and each call was slower.
- **A C command with a name such as `::a::b` works.** `Tcl_CreateObjCommand` drops the leading `::` and makes the namespace `a` when it is new, as Tcl does. Before, the command was there but no call found it: `invalid command name`.
- **Changed:** CI runs only on request. A release agent starts a full run of main each hour and turns each failure into a fix or a ticket.
- **A runner with a tclsh name runs `exec ./configure`** (#1636). A relative program path runs from the current folder, as in tclsh, when the runner has the name `tclsh`, `tclsh8.6`, or `tclsh9.1`, on Linux and macOS. With a root folder or a list of allowed programs, it is still an error, and the `ztcl` name still refuses it. The path becomes one full path, so the check and the program use the same file.
- **`vwait` returns after each event that sets its variable, as in Tcl** (#244). The loop queued the ready channels and the due timers, and ran all of them in one pass, so two handlers that set the variable of `vwait` in one pass ended only one `vwait`, and the next one waited for its timeout. The loop now runs one queued event for each pass, as Tcl_DoOneEvent does. socket_inet-3.2, socket_inet6-3.2, socket_inet-4.1, and socket_inet6-4.1 pass each time, where 4.1 failed in some runs.
- A test of the JIT region no longer prints to the standard error, which made `zig build test` print `failed command` for a shard that passed.
- **Fixed:** the search page of the site has the links of the sub-bar in the order of `links.tsv`: Flight Manual 1.0.0-alpha.5 gives the search page to the hook of the plugin.
- **Fixed:** the search panel of the site closes when the field loses the focus, or on a click outside it (Flight Manual e4ff7313).
- **Fixed:** the reference of `http` says that a request asks for gzip, deflate, and compress, now that ztcl has the `zlib` command.
- **Added:** the npm package `@beetlebug/ztcl` has `ztcl-host.wasm` with the module `web` (the `web::` commands), and `ztcl-shell.wasm` with the module `shell`. A site loads them from npm and keeps no copy.
- **Added:** the key `limits` of `ztcl.project` sets the limits of the threads of a built program, such as `thread-mem`. A program takes no `ztcl` flags, so before this only its author could raise the memory limit of a thread.
- **Changed:** a `regexp` or `regsub` pattern anchored with `\A`, or with `^` with no `-line`, tries only the start position. With `-start` on a long text, a call took time in proportion to the rest of the text.
- **`Interp.register` takes a name with a leading `::`.** The name of a native command is from the global namespace: `::app::cmd` and `app::cmd` give the same command. Before, a name with the leading `::` went into the table under a key that no lookup found.
- **Changed:** the list of pages, the style, and the plugin of the docs site are in `docs/site/fm/` of this repository, not in Flight Manual. A new page now needs no change of Flight Manual. The page of `sqlite3` is in the list.
- **Fixed:** the build with `-Dmod-sqlite=true` compiles on aarch64 macOS again: the destructor argument of a bind is an integer, not a function pointer with an unaligned address.
- **The command `sqlite3`.** In a build with `-Dmod-sqlite=true`, the capability `sqlite` turns on `sqlite3`, with the methods of the Tcl binding of SQLite: `eval`, `onecolumn`, `exists`, `transaction`, `function`, and others. Variables bind as values, the work of SQLite counts in the compute limit, and a file of a database needs the capability `file` (ztcl#1218).
- **The links of the sub-bar line up on the ztcl and ztk sites.** Both sites show the same seven links in the same order, in the center of the sub-bar. A link that only one site has goes to that site.
- **Website:** the sub-bar is aligned to the right. The links of one site come first, and the links of both sites come last, so Performance, Reference, Docs, and Playground have the same place on the ztcl and ztk sites.
- **Fixed:** the link of the sub-bar of the section of a page stays lit on each page of the section: Learn on a lesson, Performance, Playground, Reference, and Docs.
- **Changed:** a compiled template escapes each value with the native command `ztcl::template::esc`, which tests 16 bytes at a time. A render of the 15 KB page of the bench takes 177 us in place of 222 us.
- **Changed:** `ztcl::template` parses a template and writes its Tcl code in Zig. A compile is 6 to 11 times faster, and the code is the same. The package is a built-in module that needs no capability, and a file of `build` still runs in tclsh 8.6 and 9.
- **Changed:** a render of `ztcl::template` is about 40% faster: a compiled template calls the commands of its helpers and the procs of its partials directly, and the comparisons `eq`, `ne`, `lt`, `gt`, `le`, and `ge` are one `expr`. A change of a helper or of a partial compiles the cached templates again.
- **Added:** the `zlib` command of Tcl 8.6: `compress`, `decompress`, `deflate`, `inflate`, `gzip`, `gunzip`, `crc32`, and `adler32`. It needs no capability. `zlib push` and `zlib stream` give an error for now.

## v1.0.0-beta.12 (2026-12-06)

`file`, `glob`, `interp`, namespaces, TclOO with slots, packages, and the encodings that follow more of Tcl 8.6, lists that change in place in more loops, `ztcl::tensor` with autograd, optimizers, and a GPU backend, the module `ztcl::train`, `ztcl::template`, browser automation in Tcl, and a docs site that Flight Manual builds, with a search in Tcl

- **Four real-world tasks in `bench/real/`** (#242): a Forth interpreter, a shortest-path search on a graph with a heap, markdown to HTML, and SHA-256 with a URI parser, in pure Tcl with no input file. `tools/bench.tcl` runs them on ztcl and on each tclsh, and gives a time only when the outputs are the same.
- **The empty path and the overwrite errors of `file` follow Tcl** (#244).
  - In the root folder the empty path names no file, as in Tcl and as in host mode: `file exists ""` is 0, and `open ""`, `file size ""`, and the other commands give `no such file or directory`.
  - `file rename -force` and `file copy -force` do not put a folder over a file or a file over a folder: the error is `can't overwrite file "T" with directory "S"`, or `can't overwrite directory "T" with file "S"`.
  - A copy or rename to the empty path gives `error copying "S" to "": no such file or directory`.
  - In the suite, `fileSystem.test` goes from 42 to 63 tests that pass, `fCmd.test` from 155 to 163, and `cmdAH.test` from 118 to 120.
- **The `~` paths and `file tempfile` follow Tcl 8.6** (#244).
  - In 8.6 mode, `~` and `~/x` are the folder of `$env(HOME)` in the root folder too, as in host mode: `cd ~`, `open ~/x`, and `glob ~/*` work there, and the path stays inside the root.
  - `glob` expands `~` in a pattern. A path `~user` gives the error `user "user" doesn't exist` in `glob` (also with `-nocomplain`), `cd`, `open`, `source`, and the subcommands of `file`, as in tclsh for a user that does not exist: ztcl has no lookup of users.
  - `file split` gives a name that starts with `~` after the first part as `./~name`, and `file tail` the same. `file join` drops that `./` after another part, and a part `~` or `~user` starts the path again. `file tail` and `file dirname` of `~` alone are those of the home folder.
  - `file tempfile` takes its template: the file goes in the folder of the template, else in the temp folder, with the name `base_XXXXXX` and the extension of the template. Before, the file was `tcl_tmpN` in the working folder.
  - `~` with the name of `$tcl_platform(user)` is the home folder as well, from `$env(HOME)`.
  - In the suite, `fileName.test` goes from 93 to 103 tests that pass, `cmdAH.test` from 120 to 127, `fCmd.test` from 163 to 168, and `fileSystem.test` from 63 to 66.
  - 9.1 mode has no tilde expansion and does not change.
- **`file link`, `file copy`, `file delete`, and `~` follow more of Tcl 8.6** (#244).
  - `file link` gives the errors of tclsh for its paths first: `that path already exists`, `no such file or directory` for a link in a folder that does not exist, and `target "T" doesn't exist`. In the root folder the refusal of the link comes after these checks.
  - `file copy` of a folder onto a folder that exists gives `file already exists`, also with `-force` and an empty folder, as tclsh does. `file rename -force` still replaces an empty folder.
  - `file delete` removes an empty folder with `rmdir` alone, so an empty folder with no permissions goes too. With `-force`, it gives the owner read, write, and search on the folder first, as Tcl does. An error in a folder of the tree names that folder.
  - In 8.6 mode, a path `~` with no `$env(HOME)` gives `couldn't find HOME environment variable to expand path`. Before, `file mkdir ~/a` made a folder named `~`.
  - `file channels` in a child lists the standard channels, as `chan names` does.
  - In the suite, `fCmd.test` goes from 168 to 179 tests that pass, `cmdAH.test` from 127 to 128, and `io.test` and `chanio.test` gain one each.
- **More of `file`, `glob`, `open`, `encoding`, and array errors follow Tcl 8.6** (#244).
  - Setting an element of a scalar gives the error code `TCL LOOKUP VARNAME name`, as tclsh does. Before, it was `NONE`.
  - `encoding` with no argument says `wrong # args: should be "encoding subcommand ?arg ...?"`. The `encoding` alias of `safe::interpCreate` keeps its own usage text, as in Tcl.
  - `file owned` compares the owner of the file with the effective user. Before, it gave 1 for each file that exists.
  - `open` of a name with a NUL gives `filename is invalid on this platform`.
  - In 8.6 mode, `file exists ~name` is 0, as in tclsh, also when the folder holds a file `~name`: the path names the home of a user.
  - `file rename /` gives tclsh's errors: `file already exists`, or `trying to rename a volume or move a directory into itself`.
  - `file copy` to a path in a folder that does not exist gives `no such file or directory`. Before, a copy of a folder made the missing folders.
  - `glob -directory DIR {{}}` gives `DIR/`, and `.` with `-tails`.
  - `file separator ""` and `file system ""` give `unrecognised path`.
  - In the suite, `fileSystem.test` goes from 66 to 71 tests that pass, `fCmd.test` from 179 to 182, and `cmdAH.test` from 128 to 130.
- **`source`, `file attributes`, `file copy`, and `glob ~` follow more of Tcl 8.6** (#244).
  - A `return` in a file of `source` applies its `-code` and `-level` as at the end of a proc: `return -code break` in the file is a break of the `source` command, and a given `-errorinfo` gets the line `invoked from within`. Before, the file gave the code of a return.
  - `file attributes NAME -option VALUE` checks the value before the file, as in Tcl: a group or a user that does not exist is the error, else the change gives `no such file or directory`.
  - `file copy` gives the copy the permission bits of its source, for files and folders.
  - `file attributes -permissions` of a folder keeps its type bit, as in Tcl: `040755`.
  - `glob ~` treats the home folder as a name: a home with `*` or `[` in its name matches only itself. `glob ~\/x` is `glob ~/x`, and `glob ~/` gives the home with no slash.
  - In the suite, `source.test` goes from 19 to 23 tests that pass, `unixFCmd.test` from 19 to 23, `fileName.test` from 103 to 105, and `fCmd.test` from 182 to 183.
- **`file` follows Tcl more closely** (#244).
  - `file attributes -permissions` takes an integer as Tcl does: `493`, `0o755`, `0x1ed`, and `0b111101101` are the mode 0755, and a leading 0 is octal.
  - `file rename` gives the path in the target folder in its errors, and `trying to rename a volume or move a directory into itself` for a folder moved into itself.
  - `file mkdir ""` gives `no such file or directory`.
  - In the suite, `fCmd.test` goes from 143 to 155 tests that pass, `unixFCmd.test` from 15 to 19, `cmdAH.test` from 116 to 118, and `fileSystem.test` from 41 to 42.
- **`glob` follows Tcl more closely** (#244).
  - A backslash quotes the next character of a pattern, so `\*`, `\{`, and `\,` match themselves, and `a\/b` is `a/b`.
  - An unbalanced brace gives `unmatched open-brace in file name` or `unmatched close-brace in file name`.
  - A pattern that ends in `/` matches folders, and each match keeps the `/`. An empty pattern gives `.`, and `.*` matches `.` and `..`.
  - The text of `-path` is plain text, not a pattern. `-join` joins the patterns into one path.
  - `-types` takes each type and property of Tcl (`b c d f l p s r w x readonly hidden`) and gives `bad argument to "-types"` for another word. `hidden` matches the names that start with a dot.
  - `-directory` and `-path` each may be used once and not together, and `-tails` needs one of them. A unique start of an option names it, and a start of more than one gives `ambiguous option`.
  - With no match, the error names each pattern: `no files matched glob patterns "a* b*"`. With no pattern, Tcl 8.6 mode gives that error, and Tcl 9.1 mode an empty list.
  - The errors have the error codes of Tcl.
  - In the suite, `fileName.test` goes from 58 to 93 tests that pass, and `fCmd.test` from 142 to 143.
- **More of `interp` follows Tcl 8.6** (#244).
  - `interp target` gives the path of the target from the current interpreter, such as `y1 y2`, in place of an empty string.
  - The delete of the command of a child deletes the child: `rename a {}`, a `proc` of the same name, and an alias over it. An alias whose target was in that child gives `interpreter deleted`.
  - A hidden alias is still an alias: `interp aliases` lists it, and `interp alias PATH NAME {}` deletes it.
  - The trace of a `wrong # args` error of an alias into another interpreter starts with the usage of the alias.
  - `interp recursionlimit` checks its word count first, and gives `integer value too large to represent` for a limit past 32 bits. Its errors and `interp limit` on the current interpreter have the error codes of Tcl.
  - A child has `tcl_interactive`, and a safe child has no `machine`, `os`, `osVersion`, or `user` in `tcl_platform`, as in Tcl.
  - An embedder that gives a safe interpreter `interp` gets the refusals of Tcl: it cannot hide, expose, or run hidden commands, mark an interpreter trusted, or change a recursion limit.
  - A return code below -2147483648 wraps in Tcl 8.6 mode, as in tclsh 8.6: `return -code -4294967295` gives 1. Tcl 9.1 mode refuses it with `bad completion code`, as in tclsh 9.1. In 9.1 mode `interp recursionlimit` takes a limit past 32 bits, and in 8.6 mode a limit up to 4294967295 wraps to 32 bits, as in tclsh 8.6. `bad completion code` has the error code `TCL RESULT ILLEGAL_CODE`.
- **`interp` follows Tcl 8.6 more closely** (#244, part of #980).
  - `interp invokehidden` takes the options `-global`, `-namespace NS`, and `--`; the later of `-global` and `-namespace` wins, and the command runs at level 1. It gives `invalid hidden command name` for a name that is not hidden.
  - `interp debug PATH ?-frame ?BOOL??` exists, with a flag that only turns on, and `TCL_INTERP_DEBUG_FRAME` turns it on in a new interpreter. `interp bgerror`, `interp debug`, and the other subcommands that need a path give the usage of Tcl without one, and `interp` gives `ambiguous option` for a prefix of more than one subcommand.
  - `interp eval` passes `break`, `continue`, `return`, and other codes of the child on to the caller, as in Tcl.
  - A return code is a signed 32-bit int, as in Tcl: `return -code -1` works, and `catch` gives -1 for the code 4294967295.
  - An alias that would call itself gives `would create a loop`, also after a `rename`.
  - An alias keeps the name it was made with after a `rename`: `interp aliases` gives that name, and `interp alias PATH NAME {}` deletes the alias by it. An unknown name gives `alias "NAME" not found`.
  - A `wrong # args` error of the target of an alias gives the name of the alias in its usage, as in Tcl.
  - `interp hide` refuses a hidden name with `::` and a command that is not in the global namespace. `interp expose` refuses a name with `::`.
  - A script in an interpreter that is deleted while it runs stops at its next command with `attempt to call eval in deleted interpreter`.
  - The command of a child gives its own usage texts, such as `wrong # args: should be "a aliases"`, and `aliases`, `issafe`, `hidden`, and `marktrusted` check their word count.
  - In the suite, `interp.test` goes from 229 to 271 tests that pass, `safe.test` from 59 to 60, `proc.test` from 28 to 29, and `proc-old.test` from 67 to 68.
- **Namespaces follow more of Tcl 8.6** (#244).
  - A run of two or more colons in a namespace name is one separator: `namespace eval a:::::b` is `::a::b`.
  - `namespace delete` takes the ensembles of the namespace, wherever their commands are, and its exports, its path, and its unknown handler. The paths of other namespaces drop it.
  - `namespace delete ::` deletes each command, child, and variable of an interpreter, but keeps `errorInfo` and `errorCode`.
  - `namespace eval {}` in a namespace other than the global one is an error, as in Tcl.
  - A namespace with no unknown handler uses the handler of the global namespace.
  - An ensemble unknown handler can change the ensemble, such as its `-parameters`, and the call starts again. Its errors get the lines of Tcl in `errorInfo`.
  - `namespace ensemble configure` of a name with no command gives `unknown command "NAME"`.
  - In the suite, `namespace.test` goes from 267 to 300 tests that pass.
- **TclOO follows more of Tcl 8.6** (#244).
  - A usage error of the target of a `forward` names the object and the method: `wrong # args: should be "foo test a b c"`.
  - A method of a class has its own default export: a method `unknown` defined in a class is public, and the list of an unknown method names it.
  - `rename` of an object or a class gives it its new name: `info object class`, `self`, and the traces use it.
  - The traces of `oo::define` follow Tcl: a definition with words starts the trace at the call, a `self` script has its own line, a long name ends with `...` after 30 characters, and a definition command of an object that ended gives the error of Tcl.
  - `oo::copy SRC NAME NS` uses NAME. Before, it took the name of the namespace.
  - The end of a class ends the classes that mix it in, as in Tcl.
  - `self` works in the script of the `eval` method. `my variable a(b)` gives the error of Tcl. `varname` makes its variable, so `namespace which -variable` finds it.
  - `info commands PATTERN` in a namespace gives plain names when the pattern has no `::`, as in Tcl.
  - In the suite, `oo.test` goes from 226 to 260 tests that pass.
- **TclOO has slots (TIP 380)** (#244).
  - The class `oo::Slot` and its seven objects: `oo::define::filter`, `mixin`, `superclass`, and `variable`, and `oo::objdefine::filter`, `mixin`, and `variable`. A definition such as `superclass -append B` is a call of the slot, and a script can make its own class of slots with `Get` and `Set`.
  - As in Tcl, `filter` and `variable` in a definition script append by default, and `mixin` and `superclass` replace.
  - A class name in a definition resolves outside the definition, as in Tcl: `mixin mixin` in a namespace with a class `mixin` names that class.
  - A missing class gives `NAME does not refer to an object`, and `oo::define` of an object that is no class gives `NAME does not refer to a class`, as in Tcl.
  - A usage error of a method that `next` or `nextto` reached names that call: `wrong # args: should be "next y"`.
  - `info class` gives the usage of each subcommand, `self call` names the class of a constructor or a destructor, and `oo::object` and `oo::class` are instances of `oo::class`.
  - In the suite, `oo.test` goes from 260 to 281 tests that pass, and `ooNext2.test` from 50 to 57.
- **More of TclOO and error traces follow Tcl 8.6** (#244).
  - The trace of an error shows a command with the blanks before its end, as Tcl does: `"error x   "`, not `"error x"`.
  - An error in `OBJECT eval` names the object in full: `(in "::obj eval" script line 1)`. `my eval` keeps its word.
  - An empty superclass list of a metaclass gives `oo::class`, not `oo::object`.
  - The command of an object stays while its destructor runs, so `rename [self] {}` there does nothing. After the object ends, `next` gives `no next method implementation`.
  - `oo::define C filter f` and the other slot words in the form with no script append or replace as they do in a script.
  - `package versions TclOO` gives `1.1.0`.
  - In the suite, `oo.test` goes from 281 to 286 tests that pass.
- **Coroutines and the end of an object follow Tcl 8.6** (#244).
  - A coroutine that returns runs the delete traces of its command, as a coroutine that a `rename` deletes does.
  - The command of an object stays while its namespace goes away. An object of that namespace that calls it in its destructor gets `impossible to invoke method "NAME": no defined method or unknown method`, as in Tcl.
  - In the suite, `oo.test` passes each test that it runs: 289.
- **Packages and loading follow Tcl 8.6 more closely** (#244). `package vsatisfies` and `package require` add `a0` to a stable bound, as Tcl does, so `5.0a0` fits `5.0` and `8.5b1` fits `8.5-`, and a requirement `MIN-MAX` with the same MIN and MAX fits only that version. `package prefer stable` after `latest` keeps `latest` with no error, and an environment variable `TCL_PKG_PREFER_LATEST` makes `latest` the first preference. A command name with a run of more than two colons, such as `a:::b`, names `a::b`. `auto_load` also takes a key of `auto_index` as given, and `namespace import` loads the commands of `auto_index` that its pattern names (`auto_import`). A new interpreter has no `errorInfo` and no `errorCode` until the first error, `tcl_platform` has `pathSeparator`, a tclsh gives `Tcl` as its `engine`, and a child interp has the `tcl_platform` of its parent. In the suite: `package.test` 391 → 400 tests that pass, `init.test` 31 → 33, `platform.test` 3 → 4, `autoMkindex.test` 9 → 10.
- **A probe counts a hit that the memory limit stops** (#244). A hit whose condition or capture runs out of memory made no record and counted nowhere, so the hits of a probe were more than its records and drops. It now counts in `dropped`. The pages of `ztcl debug` give the compute units of the examples after the start of an interpreter lost its `set errorInfo {}` and `set errorCode NONE`.
- **`unload` exists with the capability `package`** (#244). It checks its words as Tcl 8.6 does and gives the errors of Tcl, such as `file "lib.so" has never been loaded`, or an empty string with `-nocomplain`. ztcl has no library to unload, so it unloads nothing. The `auto_load` page now says that `namespace import` loads the commands of `auto_index` that its pattern names. In the suite, `unload.test` goes from 0 to 7 tests that pass.
- **A list read of text keeps the list** (#284). In a proc, when `llength`, `lindex`, `dict get`, `dict exists`, or `dict size` reads a variable that holds text, such as a literal `{a 1 b 2}`, the variable gets the list, and the list keeps the text as its string form, as a Tcl object keeps both forms. The next read needs no parse, and `puts $l` still gives the exact text. `lindex` with an index such as `end` or `end-1` no longer runs the general command. A list of a script still runs as a script in `eval` and `uplevel`.
- **A second loop over a list of number text parses no number** (#287): when an operator reads the variable of a `foreach` with one variable as a number, the list item gets the number too, with the same string form. A second `foreach` over 300,000 integers with `expr` goes from 227 ms to 84 ms in the interpreter on a Raspberry Pi 5.
- **Another WebAssembly module can have the command `dom`** (ztk#1404). `ztcl.wasmdom` is public: `allow` adds the command, and `runPacked` runs the script of an event. `web/ztcl.mjs` exports `DomHost`, the table of handles, the checks, and the queue of events, so the page of such a module gives the import `ztcl_host.dom` with the same checks as `ztcl-host.wasm`.
- **A loop of a proc stays in tier 2 of the JIT after its 8th call** (#1596). A guard of the loop fails one time in each call, and the count of failed checks dropped the loop to tier 1 after 8 calls. A loop that runs to its end in tier 2 now sets the count back to 0. The read of the issue keeps the speed of its first calls, about 3 times faster than before.
- **`expr`, `incr`, `format`, `string range`, and `lsort` give the results of tclsh 8.6 in more cases** (#1605, #1606, #1607, #1608, #1609, #1610). `exp` uses the algorithm of glibc, so `exp(1)` is 2.718281828459045. `format %e`, `%g`, and `%f` of a subnormal double give its exact digits. The errors of a bignum divided by 0, `isqrt` of a negative number, `entier` of an infinity, and 0 to a negative bignum power have `ARITH` codes. `sqrt` of a negative number gives NaN to the next operator, and NaN as a condition is an error with the code `TCL VALUE DOUBLE NAN`. `incr` and `dict incr` check the value before the increment, with the code `TCL VALUE INTEGER` in Tcl 8.6. In Tcl 8.6, `string is wideinteger` and `lsort -integer` take an integer with a magnitude up to 2^64 - 1. `string range` with a first index of `end+1` or more gives an empty string and reads no last index.
- **`tools/bench.tcl` checks the output of each benchmark** (#1631). It replaces `tools/bench.py`. A time counts only when the stdout of ztcl equals the stdout of the tclsh, byte for byte: a tclsh with another output gets `differs` in place of its time, a script that fails gets `failed`, and the exit code is 1. Each time is the best wall time of N runs. `--ztcl-arg ARG` passes a word to ztcl, such as `--jit`.
- **A `ztcl` program with a name of tclsh gives `exec` the array `env`** (#1633). A program of `exec` gets the array as it is at the `exec`, as in tclsh: a new element reaches it, and an unset element does not.
- **The encodings of tclsh with no file** (#1640). The runner and libztcl have the tables of the 83 encoding files of Tcl 9.1.0, such as `shiftjis`, `cp1252`, and `koi8-r`, as tclsh has them in its library. A file `NAME.enc` in a folder of `encoding dirs` still comes first. `encoding names` lists the tables. The wasm libraries leave them out by default, as they add about 416 KB that a web page loads each time; `-Denc-tables=true` puts them in, and `-Denc-tables=false` leaves them out of the runner and libztcl. `zig build encpack` makes the tables from `library/encoding` of a Tcl source.
- **UTF-16, UTF-32, UCS-2, and CESU-8** (#1640). In Tcl 9.1, `encoding` has `utf-16`, `utf-16le`, `utf-16be`, `utf-32`, `utf-32le`, `utf-32be`, `ucs-2`, `ucs-2le`, `ucs-2be`, and `cesu-8`, with the rules of Tcl 9.1 for each profile. Tcl 8.6 has none of them, nor the table `cp165`, and Tcl 9.1 has no `identity`, as in each tclsh, so `encoding names` gives the 85 names of tclsh 8.6 or the 95 of tclsh 9.1. `unicode` now follows the same rules as `utf-16`: a surrogate half with no pair is an error with `strict` and U+FFFD with `replace`.
- **The fail index of `encoding convertto`** is the index of the first byte of the character in the UTF-8 text, in the error code and in `-failindex`, as in Tcl 9.1. The message still has the index of the character.
- **`fcopy` and `chan copy` take a unique start of an option** (#1645). `-s` is `-size` and `-c` is `-command`, as in tclsh. A bad or ambiguous option has the error code `TCL LOOKUP INDEX option`.
- **A long `lrange` is a view of its list** (#1654). A range of 101 items or more that covers at least half of the list uses the buffer of the list with no copy, as a span of Tcl 9.1 does. A shorter range is still a copy, so that it keeps no large buffer alive.
- **`set x [lreplace $x ...]` and `set x [linsert $x ...]` change the list in place** (#1657). In a proc, the bytecode changes the list of the variable in its buffer, as Tcl does for a list with no other holder, also with the idiom `[K $x [set x {}]]`. A loop that replaces or inserts one item of a list of n items is no longer O(n) at each step.
- **CI runs the checks of `./dev check` in place of 14 shell scripts.** The steps of the names of tclsh, the standard error, a project, ztinit, the boot image writers, the typesetter, the WASI 0.3 component, the device examples, the spec tests of WebAssembly, the size scripts, the page of the targets, and the speed of a Debug runner with the JIT call `./dev check run -strict NAME`. With `-strict`, a check that skips for a missing tool fails the run. The scripts in `tests/` and `tools/size-gate.sh` are deleted.
- **`rand()` gives the numbers of tclsh** (#1673). `rand()` uses the generator of Tcl, the minimal standard generator of Park and Miller, so `srand(N)` and the values after it are those of tclsh 8.6 and 9.1. `srand` takes the low 31 bits of an integer of any size, as Tcl does, and a seed that is no integer, such as `1.5`, is an error with the message and code of each Tcl version. A new interpreter still has a fixed seed, now the one of `srand(1)`.
- **`tools/pe-imports.tcl` checks the DLLs of a Windows program**, in place of `tools/pe-imports.py`. ztcl and ztk share the file. It runs in tclsh 8.6 and in ztcl, and the release job, CI, and the checks `build-native` and `windows` use it.
- **`./dev suite pages` writes the pages of the suite results** (no issue). It replaces `tools/suite-run.sh`, `tools/suite-md.py`, `tools/compat-md.py`, `tools/compat-chart.py`, and `tools/suite-table.py`. The pages have the same bytes as before. `./dev suite pages -run` runs the suite with and without the JIT and then writes the pages. `./dev suite table` writes `docs/dev/compatibility.md`.
- **`zig build test` runs the unit tests in shards at the same time** (#1679). The tests of the interpreter run in one process for each core but one (at most 8), so the run takes under a minute in place of about 3.5 minutes. `-Dtest-shards=N` sets the count. The tests of OpenPGP and of verity have their own test binaries, so a change of the interpreter does not run them again.
- **`ztcl::template`** fills text templates in the style of Handlebars with Tcl values: escaped and raw values, `#if` with `else if`, `#unless`, `#each` on lists and on dicts, `#with`, partials, helpers, comments, and the white-space rules of Handlebars (#1688).
- **Tools in Tcl** (#848): The top-level shell tools of `tools/` are Tcl scripts. They run with `zig-out/bin/ztcl --allow ... --tclsh tools/NAME.tcl`, and they give the same output and exit codes as before.
- **WebSocket and Chrome DevTools packages** (#1676): `ztcl::websocket` is a WebSocket client and server (RFC 6455) with text and binary messages, ping, fragments, and limits. `ztcl::cdp` drives a headless Chrome or Chromium with the Chrome DevTools Protocol. `ztcl::crypto hash` and `hmac` give MD5 and SHA-1, which the handshake of a WebSocket needs.
- **format and the host info of the runner** (#1691, #1692): `format %llu` is an error in the 8.6 mode, as in Tcl 8.6. The runner in host mode (`--allow file` or `channels`, and `--tclsh`) gives the real path in `info nameofexecutable` and the real `tcl_platform` values. The sandbox keeps the fixed values.
- **Browser automation package** (#1698): `ztcl::browser` drives web pages in the style of Expect on `ztcl::cdp`. A pool keeps headless Chromium browsers ready, and each `open` gives a page in a new browser context. The commands `click`, `type`, and `key` send real input events, and `expect` waits for text, a title, a URL, an element, or a console message, with a time limit and a screenshot on failure. `parallel` runs several pages at the same time in one interp.
- **Templates compile ahead of time to Tcl files** (#1711): `ztcl::template build` writes a Tcl file with one plain proc for each template, and `-standalone` puts a copy of the small runtime `ztcl::template::rt` in the file, so it runs with no `ztcl::template`, also in tclsh 8.6. `compile` and `render` use the same code generator: a path is a `dict get` of a local variable, not a walk of a stack at run time, so a render of a page is about 3 times as fast.
- **`lset` changes the list in place in more loops.** A loop that reads a list and then sets one item copied the whole list at each pass in three cases: at the top level of a script, where `lindex $l $i` gave up the ownership of the list; when the index was an expression, as in `lindex $l [expr {$i + 1}]`; and when the `lset` was the last command of the body of an `if` in the loop. A grid graph of 40,000 nodes took 54 s to build, against 1.2 s in tclsh 8.6. It now takes 2.5 s.
- **The browser tools are Tcl** (ztcl#848): `tools/site-shell.tcl`, `site-helper.tcl`, `site-course.tcl`, `site-rail.tcl`, `site-a11y.tcl`, `docs-live.tcl`, and `web-demos.tcl` drive Chromium with `ztcl::cdp` in place of Node.js, with the same arguments, checks, output lines, and exit codes. `ztcl::cdp` has the new subcommands `key`, `mouse`, `viewport`, `sleep`, and `waitfor`, and `screenshot` has the option `-clip`. The Node.js tests of the JS and wasm API moved from `tools/` to `tests/web/`.
- **Test blocks for ztcl::browser** (#1736): the new subcommands `test`, `page`, `suite`, and `report`, and a test form of `parallel`, make a block language for browser tests. In the body of `page`, the page commands have no page argument, and the page closes at the end, also after an error. `test` prints `ok NAME (N ms)` or `FAIL NAME: message` and keeps a screenshot and the console lines of a failed page. `report` and `suite` print the counts, write JSON with `-json`, and exit with code 1 on a fail.
- **`lset` after `lindex` of the same list in a proc writes in place again**: the list read of text (#284) ended the ownership of an owned list in each read, so the next `lset` copied the whole list. `bench/real/graph.tcl` (#242) goes from 36 s back to 2.4 s on a Raspberry Pi 5.
- **A browser pool that grows under parallel tests no longer hangs** (#1751). The readable handler of the websocket handshake removes itself, and `ztcl::browser` takes page events with no `update`. A test `-timeout` also cuts a slow `Page.navigate` short and stops the load.
- **`lset` through `upvar` or `global` writes in place**: the link kept the list of the caller owned no more, so each `lset` in a proc that took a list by name copied the whole list. `bench/real/graph.tcl` goes from 2.06 s to 1.70 s on a Raspberry Pi 5.
- **An `lset` at the end of a proc writes in place when the caller drops the result**: the proc returned the list, so the cell shared it, and the next `lset` copied the whole list. A heap push through `upvar` no longer copies the heap. `bench/real/graph.tcl` goes from 1.75 s to 1.5 s on a Raspberry Pi 5.
- **`lappend` then `lset` of the same list writes in place**: `lappend` left the list shared, so the next `lset` copied the whole list. A loop that adds an item and then changes one, as a heap push does, ran in quadratic time. `bench/real/graph.tcl` goes from 1.5 s to 0.51 s on a Raspberry Pi 5; tclsh 9.1 takes 1.0 s.
- **A command with the name of a core command slows only its namespace** (#1785). A command such as `::foo::string` turns off the inline forms only for code that resolves names in `::foo`, or in a namespace with `::foo` in its path. Before, it turned them off in each namespace, and each compiled loop became about 45 times slower. `package require ztcl::json` defines such a command, so each loop of a script that loads it was slow.
- **`lappend` in a proc runs no read trace, as in Tcl**: Tcl compiles `lappend name value` in a proc, and the compiled form reads the variable with no read trace. ztcl ran the read trace each time. At the top level, and with more than one value, both run it.
- **`set x [lreplace $x ...]` or `linsert` at the end of a proc writes in place when the caller drops the result**, as `lset` does since #1778: the list stays owned, and the next write needs no copy.
- **`ztcl::tensor` runs in the WebAssembly builds** (#1807). `ztcl.wasm`, `ztcl-host.wasm`, and `ztcl-shell.wasm` have the module, with the bits of the native program. The new subcommands `dequant`, `layernorm`, `l2norm`, and `topk` do the steps of a small search model: an int8 table with one scale for each row, the norm of a layer, the cosine, and the 10 best rows. `argsort` uses a smaller merge sort with the same order.
- **The threads of the WebAssembly build no longer trap with "memory access out of bounds" in Node.js 24** (#1811). A thread that gets a block on a page that another thread added now updates the memory size of its instance first. Node.js 24 checked `memory.copy` and `memory.fill` against the old size.
- **A live gauge of compute units** on the pages Limits and Metering (#1817): a loop runs in the page, and a gauge shows its compute units as they count, up to the compute limit. The reader changes the limit and the example runs again. A Tcl execution trace in ztcl-host.wasm counts the units. The `onOutput` of a `WorkerInterp` now gets the text of each `puts` as a message from the worker, so a page shows the output of a long script in a worker as it runs.
- **`tools/docs/mark-run.tcl`** marks the `tcl` blocks of the docs that a reader can run in the page (#1818): it runs each block with no mark two times in the runner with no capability, and marks each block with the same output both times and no error. Five more examples of the docs are live: `fib` on the page Build, and the first examples of `ztcl::json`, `ztcl::tensor`, `ztcl::text`, and the AI use case.
- **A tape of reverse-mode autograd in `ztcl::tensor`** (#1828): `ztcl::tensor tape` records the ops of a forward pass, and `$t backward LOSS` gives the gradient of each parameter, so a model needs no backward pass by hand. The tape has the arithmetic with broadcast, `matmul`, `linear`, `relu`, `tanh`, `gelu`, `softmax`, `layernorm`, `l2norm`, `gather`, `window`, and the ops of shape. The new kernels `tmatmul`, `ungather`, `scatter`, `window`, and `unwindow` compute the gradients of a weight, of the rows of an embedding, and of a convolution. A gradient check in f64 tests each op, and the bits of each gradient are the same in each build.
- **Optimizers and losses in `ztcl::tensor`** (#1829): `optimizer` and `update` step a dict of parameters with SGD with momentum, Adam, or AdamW, on the native kernels `adam` and `sgd`. `clip` scales the gradients to a largest norm, and `init` makes He, Glorot, or normal start values from a seed. The tape has the losses `xent` (with weights for each row), `infonce` (in-batch negatives), `mse`, and `cosine`.
- **More threads in `ztcl::tensor`** (#1830): `matmul`, `tmatmul`, and the element ops of one shape split their work between at most `--tensor-threads` threads, as `linear` does. Each output element is computed on one thread, so the bits and the compute units do not depend on the count of threads.
- **`ztcl::typeset` takes the look of a page from more style keys** (#1832). The colors (`text`, `gray`, `link`, `code_bg`, `aside_bg`, `aside_bar`, `rule`, and `accent`) are `#rrggbb`. The flags `head_upper`, `head_bold`, `number_inline`, and `head_rule` set the form of a heading. `table_grid` and `table_label` rule a table as a form and give it the label "Table N.M". `code_frame` draws a frame around a code block. `folio_word` and `folio_chapter` give folios such as "Page 3-2". Flight Manual uses these keys to give the PDF of a site the look of its style.
- **The titles of the chapters and the parts follow `head_upper` and `head_bold`, and `opener_lines` sets the height of the opening of a chapter** (#1834). The style `manual` of Flight Manual sets its chapter titles in bold capitals, as its sections, with less space before the text.
- **A loop that makes and deletes namespaces keeps its speed** (#1840). `namespace delete` takes the variables of the namespace out of the table of global variables, so the table and the time of each delete do not grow with each namespace that a script made before.
- **The threads of the parallel mark wait with no spin on a busy host** (#1852). A mark thread with no work waits on a futex after a short spin, and the lock of the shared queue yields after a short spin. On a host with more runnable threads than processors, the threads no longer use CPU time in a loop of yields while one thread with work waits for a processor.
- **A `regexp` with a capture group over a long match no longer slows the next ones** (#1859). Each search cleared the whole memo of the interpreter, which kept the size of the largest match before. A new search now frees a large memo and skips the clear of an empty one.
- **A GPU backend for `ztcl::tensor`** (#1860): a build with `-Dgpu=true` loads `libcuda.so.1` at run time and runs the element ops, `matmul`, `linear`, and `tmatmul` on an NVIDIA GPU, with kernels in PTX from the source of ztcl. The capability `gpu` turns it on, and `ztcl::tensor to`, `device`, and `gpu` place the tensors and give the facts. In the precision `fp32` the results have the bits of the CPU, and `bf16` and `fp16` use the tensor cores. The default runner stays static and has no GPU code.
- **Training on the GPU** (#1864): the commands of the rules of the tape have GPU kernels: `exp`, `log`, `tanh`, `sigmoid`, the reductions, `sumto`, `expand`, `transpose`, `rows`, `concat`, `gather`, `ungather`, `pick`, `unpick`, `onehot`, `softmax`, `logsoftmax`, `layernorm`, `adam`, and `sgd`. The new commands `gelu` and `gelugrad` run on each device, and the tape op `causal` gives the causal self-attention of one head. A tape with its params on the GPU trains there, and `update` keeps the moments on the GPU.
- **Batches of matrices and more GPU kernels in `ztcl::tensor`**: `matmul`, `linear`, and `tmatmul` take a batch of matrices (rank 3), also on the tape, and `softmax` and `logsoftmax` take a tensor of rank 2 or more. `window`, `unwindow`, and `scatter` run on the GPU.
- **The module `ztcl::train`**: trains a decoder-only transformer (GPT style) on the CPU or the GPU, with a byte-level BPE tokenizer, AdamW with a warmup and a cosine schedule, the clip of the gradient, the accumulation of gradients over a batch, bf16 matmuls on the GPU, the eval loss, checkpoints, losses of a script (such as a contrastive loss), distillation, and int8 export.
- **CI: the runner of the job Build and unit tests has a fixed CPU** (`x86_64_v3`), so Docs check can run it on a runner with an older CPU. A Docs check failed with "Illegal instruction" before.
- **Flight Manual builds the docs site** (flight-manual#19). `tools/site.tcl` gets Flight Manual at a fixed commit, writes the JSON files of the command reference, builds the site, and sets the book `ztcl.pdf`. CI and the Pages workflow run it with the runner of `zig-out/bin`, with no Python and no Node. `tools/build-docs.py`, `tools/reference.py`, and `tools/docs-requirements.txt` are gone. The pages, their text, their links, and `ztcl.pdf` are the same as before. A bare URL in the text is now a link, `api.json` gives the result of an example with more than one line, and the sitemap has no line for the start page, the playground, and the shell.
- **Docs site fonts:** the kit loads one woff2 file for each Inter and IBM Plex Mono weight. The site style sheet no longer declares fonts, so each font file loads once and no TTF loads. The preload links point to `assets/kit/fonts/`. A page saves about 760 KB of fonts.
- **The menu of the beetlebug projects comes from the site kit at run time.** Each page loads `menu.js` from beetlebug.org/kit/, which puts the one menu of the kit in the header. The header keeps a short menu, the home link and the link of ztcl, for a page with no script. Flight Manual is pinned at the commit that does this, which also has the search drop-down of the site.
- **The reference of `tcl::mathfunc` gives the results of tclsh**: `cosh(1)`, `exp(1)`, and the error codes of `entier`, `int`, `round`, `isqrt`, `min`, and `sqrt`.
- **One Playground page on the website**: the shell page (`try/`) and the playground are one page, Playground. It has the editor with Run and Stop, the shell with completion, history, vim keys, the inspector, and the compute meter, and the links to the demos of the Web APIs. A link to `try/` goes to the shell of the playground, with its query and its fragment. The sub-bar of the website has the links Playground, Reference, and Docs, in the order of `docs/site/kit/links.tsv`. ztk has the same file, so the links of both sites have the same order, and `tests/site.tcl` checks the sub-bar of each page.
- **Command reference index**: the field "Find a command" is now a search field of the site, with the filter `command:` as a pill: the same engine, completion, and panel as the field of the top bar. While the reader types, it hides the rows of the list that are not results. The site moves to Flight Manual 2fdec929.
- **Docs site:** the home page, the shell, and the playground have the search field of the docs pages in the header, in the same place and size. `tests/site-field.tcl` checks that each built page has the field, in the job Site and before each deploy.
- **Search filters**: the search field takes filters such as `command:lsort`, `opt:-nocase`, and `in:reference`. A filter becomes a pill in the field, and the field completes the text from the filter. The site moves to Flight Manual 8bfb47bd.
- **Docs site:** the search page is the search panel as a full page: all the results in their groups with counts, "Did you mean" for a typo, the pane of the selected result as a column at the right on a wide screen, the keys of the panel, and the query in the URL while you type. The pane of each command shows the part of its page again (flight-manual#129).
- **The pane of the search panel shows a part of the page.** The docs site takes Flight Manual at its newest commit. The pane shows the description, the usage, the arguments, the options, and the examples of a command as its page shows them, and the section of a match in a guide. The text of the panel is larger and has more contrast. `tests/ref-panes.tcl` checks in CI that each command page has a description and examples.
- **The search panel of the docs site runs a ztcl from main.** Its ranking by meaning uses the tensor commands of the WebAssembly build. A command that matches by the text of its page shows the text of the match.
- **A rare word of a page also gets its typo matches in the search.** The docs site takes Flight Manual at its newest commit, with the ranking by meaning as a JSON retriever.
- **Search page**: the pane of a command has the box "Run it here", with the first example of the command to change and run in the page. A query that reads as a question has an answer card with the best section by meaning. The site moves to Flight Manual 5ab612fc.
- **The search finds short forms and typos of name parts.** The docs site takes Flight Manual at its newest commit: `lsrch` finds `lsearch`.
- **The 404 page paints dark from the first frame.** The stub page of each project site uses the colors of the real 404 page, and loads its style sheets before it shows the page, so no white flash shows.
- **The website has the search field in the center of the top bar, and the GitHub mark.** The links of the site are in a sub-bar under the top bar. The GitHub mark is a link to the repository, between the ztk link and the theme button. Flight Manual is at f2f164fc.
- **The search of the docs site runs in Tcl, with a pane and the keyboard.** The search field of each page uses the search engine of Flight Manual in ztcl in the browser: it finds a prefix, a typo, a stem, and a part of a command name. The pane at the right of the results shows the usage line of the selected command and its example with the result. Each step works with the keyboard. `tools/docs/site-search.tcl` tests each key, the pane, and the field of a phone.
- **The website uses the shared sizes of the beetlebug sites.** The style sheet takes the sizes from the site kit at beetlebug.org/kit/: the side margin, the width of the text, the body text, and the sizes of the headings. A click from beetlebug.org or another beetlebug site to this site moves no header, no left edge, and no text size. The colors, the fonts, and the parts of the site do not change.
- **The search field of the website is in the center of the top bar, and the links are in a sub-bar.** The top bar has the brand at the left, the search field at the center of the page, and the ztk link and the theme button at the right. The links of the site are in a sub-bar under it, in a smaller font, in the center. Flight Manual is at a new pin, so the field has the same place on each site that it builds.
- **`ztcl-host.wasm` and `ztcl.wasm` can have child interpreters.** `Interp.create` of `web/ztcl.mjs` takes `allow: ["interp"]`, which adds the command `interp`. It is off by default. A child has no `dom` and never has more capabilities than its parent, so a safe child with `interp limit` can run an example of a docs page. The module is 59 bytes larger. An empty result of a child interpreter no longer stops `eval` with a RangeError.
- **A search field in the top bar of the website** (beetlebugorg/ztk#816): each page has a wide search field at the center of the top bar. The results drop down while you type, in groups: Commands, Guides, Options, Sections, then Text. An exact command name is the first result. `/`, Ctrl+K, and Cmd+K put the focus in the field, and Up, Down, Enter, and Escape move, open, and close. On a phone, a button opens the field. `tools/docs/site-search.tcl` tests it in a headless Chromium.

## v1.0.0-beta.11 (2026-12-06)

libztcl on x86-64 Windows, Linux sound through ALSA, the docs as one PDF with tables, figures, and a table of contents, channels and transforms that follow Tcl 8.6 more closely, a guard for a run of checks that makes loops up to 8% faster, and a differential fuzzer of random procs

- **`history` and execution traces follow Tcl 8.6** (#244). `history` keeps its events by number, checks its arguments and the `keep` count, takes a prefix of a subcommand and of `exec`, and lists events as Tcl does. `enterstep` and `leavestep` traces now run for each command inside a call of the traced command. A trace that a trace removes does not run, the leave traces run oldest first, and a command that an enter trace deletes fails as "invalid command name". On a variable, the traces of the whole array run before those of an element, and an error of an unset trace does not stop the others. In the suite: `history.test` 17 → 60 tests that pass, `trace.test` 214 → 244.
- **The kit of libztcl works on Windows** (#1626). `lib/tclConfig.sh` and the `.pc` files name `tcl86t.lib`, `tcl86t.dll`, and the stub library `tclstub86.lib`, as Tcl does on Windows, so an extension built with them loads in a program on libztcl, in the `ztcl` runner, and in Tcl 8.6. `tools/libztcl/kit.sh` runs on Windows.
- **The documentation, the book, and the website use CC BY-NC-SA 4.0** (`LICENSE-docs`): no commercial use, such as a printed copy for sale. The code, and each code example of the documentation, stay BSD-2-Clause.
- **`ztcl::typeset` sets Markdown tables** (ztcl#1562): pipe tables with the alignment of each column, a column width from the widest cell, narrower columns when the table does not fit, a page break between rows but not after the header row, and rules above and below the header row and below the last row.
- **`ztcl::typeset book` makes a table of contents** (ztcl#1562): the style key `toc` gives its depth, and `toc_title` its title. Each entry has the number, the folio, and a link to its place, and the pages of the contents have roman folios.
- **Transforms call their methods as Tcl does** (#244). A read below a transform takes the buffer size of the channel, or less when `limit?` gives a smaller count. A write calls `clear` first, a seek calls `flush` and `clear`, and a close calls `drain` before `flush`. A transform that pops itself in one of its methods runs only `finalize`, and a read goes on through the new top of the stack. The end of the data under a transform can go away, as with a reflected channel that gets more data. A new file channel takes the system encoding, and a seek on a pipe fails with "invalid argument". In the suite: `ioTrans.test` 51 → 68 tests that pass, `io.test` 420 → 422, `chanio.test` 372 → 374.
- **Channels follow Tcl 8.6 more closely** (#244). A handler of `chan create` or `chan push` that returns `break`, `continue`, or another code fails with "chan handler returned bad code", and a `read` that fails with `EAGAIN` gives no data and no end. Closing a reflected channel removes its event handlers first, with a `watch` call for each, and `chan postevent` runs the handlers at once. An error of `finalize` in a transform is the error of `close`. Output goes out each time a buffer of `-buffersize` bytes is full, as in Tcl. In the modes `cr` and `crlf`, `gets` keeps a lone line feed as data. `fcopy` checks its arguments first, says when a channel is busy with a background copy, and checks that the input reads and the output writes. A file opened in append mode starts at its end, `seek` takes a prefix of its origin, a socket writes `crlf` for `auto`, and the messages of `fconfigure`, `flush`, `open`, and `exec` match Tcl. In the suite: `ioCmd.test` 180 → 242 tests that pass, `ioTrans.test` 31 → 51, `io.test` 388 → 420, `chanio.test` 340 → 372.
- **file link works on Windows** (#1104). In host mode it makes what tclsh makes there: a junction to a folder, a hard link to a file, and with `-symbolic` a symbolic link to a file. `file readlink` reads the junction and the symbolic link.
- **libztcl builds and runs on x86-64 Windows** (#1367, #1368). `zig build libztcl` gives `tcl86t.dll`, with its own variadic entry points for the Win64 ABI, threads, mutexes, and conditions of Windows, and `load` of C packages through LoadLibraryW. `tools/libztcl/check.sh` gives the output of Tcl 8.6 there.
- **A background write to a pipe of more than 4 KiB goes on Windows** (#1501). A parent that wrote much to a child in the background with `fcopy` or `puts` no longer waits for good. The pipes of `exec` and `chan pipe` hold 64 KiB, as on Linux.
- **The docs as one PDF** (#1577). The site has a link PDF in the header of each page: the pages of the menu as one book of 650 pages, set with `ztcl::typeset` at each build of the site, with the figures and the SVG pictures as vectors. `tools/site-pdf.tcl` makes it, and the build stops when a line or a table is wider than the text, or when a page ends short inside a chapter.
- **The typesetter sets figures** (#1577). A chapter of `ztcl::typeset book` takes a dict of its figure files: PNG and JPEG go in as images, and SVG is drawn as vectors (`rect`, `line`, `circle`, `path`, `text`, and `g`). Each figure has the caption "Figure N.M" and its text. The 44 figures of the website are in its PDF.
- **The typesetter wraps code and balances tables** (#1577). `ztcl::typeset book` wraps a code line wider than the text at a good point, with a hook arrow and a hanging indent; a shell command ends with ` \`, and a comment after code wraps in its own column. A table that does not fit gets the column widths that make it shortest, smaller type down to 76 % when its words do not fit, a thin rule between rows of several lines, and its header row again on the next page. Code blocks, code with output, table rows, and asides split across pages, so a page ends short only at the end of a chapter. A unit stays with its number, URLs and words of code break at more points, and a line that would stretch too far is set ragged. The new counts `short_pages` and `ragged` report the rest. Over the 116 pages of the website: code lines past the margin 488 → 0, tables wider than the text 140 → 0, pages that end short inside a chapter 15 → 0.
- **A book of the typesetter has parts and front matter** (#1591). A chapter of `ztcl::typeset book` can be a part, with a page of its own and a level in the contents. `-front` adds the half title, the title page, and the copyright page. The style key `recto 1` starts each part and chapter on a right-hand page.
- **The header of the site matches the one of ztk** (owner request). The shared links keep one place, the switch of the two sites opens the same part of the other site, and the font of the header loads before the first paint.
- **A run of checks costs one test in the interpreter** (#1602). The compiler joins each run of two or more adjacent checks into one `guard_n`, which tests the epoch, the memory trip point, and the compute limit one time and uses the units of each check. The compute count, the command where a limit stops, and the error traces stay the same. The interpreter runs up to 15 % fewer instructions on the benchmarks.
- **A differential fuzzer of random procs** (#1603). `zig build proc-fuzz -- --seconds N --seed S` makes small Tcl procs that always end, and runs each one in the interpreter, in the JIT at threshold 0 with tier 1 and with tier 2, and in tclsh 9.1 when it is on the PATH. It compares the result, the error message, and the `-errorcode`, and between the ztcl runs also the compute units and the memory count. It compares the AOT code of each compiled function with the code of the JIT. It shrinks each difference to the smallest proc and prints it as a test script. CI runs it for 60 seconds with a seed of the day.
- **The audio engine plays on ALSA on Linux** (#1612). The device `default` of `ztcl::audio` opens the PCM `default` of ALSA, and `-device NAME` opens another PCM, such as `hdmi:CARD=vc4hdmi0` on a Raspberry Pi 5. ALSA loads with `dlopen` in a program with libc, such as ztk; the static `ztcl` release for Linux still gives `ZTCL AUDIO UNAVAILABLE`.
- **stdout and stderr write CR LF on Windows** (#1625). The standard channels of a runner and of libztcl write the line end of the platform, as Tcl does: `crlf` on Windows, `lf` elsewhere.
- **The path slots of libztcl know the paths of Windows, and an interp of libztcl has the `tcl_platform` of the host** (#1626). `Tcl_FSSplitPath` and `Tcl_FSJoinPath` take drive letters and "\" as `file split` and `file join` of Tcl do there, `Tcl_FSGetCwd` gives `C:/...` in UTF-8, and `tcl_platform` gives `windows`, `Windows NT`, and the machine of the host, as in the runner.
- **libztcl on Windows has the platform stubs tables of Windows, and each interp of libztcl has the array `env`** (#1626). `Tcl_WinUtfToTChar` and `Tcl_WinTCharToUtf` work from a package built with stubs, `Tcl_ObjPrintf` and `Tcl_AppendPrintfToObj` with arguments no longer crash on Windows, and `env` holds the environment of the process on each system, as in tclsh, with `exec` passing it on.
- **append to an unset variable makes no copy** (#1641). `append var value` with one value to an unset or empty variable gives the variable the value, as in Tcl. A string of 1 MB took 544 µs to copy, and now takes 0.8 µs on a Raspberry Pi 5.
- **A large string block of the page pool comes again** (#1641). The heap keeps a dead large block with no address in it for the next block of the same size also when the block is pages of the page pool, as it did for a block of the backing allocator. A loop that makes a string of 1 MB in each pass gets the same pages again, with no new mapping and no page fault. A kept block has no charge, so the memory limit sees the same bytes as before.
- **lsearch -sorted and -bisect search by halves** (#1642). With no `-all` and no `-not`, they compare O(log n) items, as in Tcl, and give the index of tclsh also on a list out of order. `lsearch -sorted` of 100 in the integers 0 to 199, which are out of order as strings, gives -1 as in tclsh, and gave 100.
- **AGENTS.md: code can follow the C source of Tcl** under its license, in the structure of ztcl, with a credit in docs/references/tcl.md.
- **A list keeps its string** (#1656). The string of a list stays on the list after the first read, as in Tcl, so `string length` of a list of 1,000 items no longer makes the string again at each call. A write to the list in place ends the string.
- **The wasm size gate is gone.** The size of each wasm library is a measure for a graph, not a check that can fail. CI prints the sizes, and `tools/wasm-budget.py` with its table is deleted.
- **Each check of `./dev check` records what it found.** A check is a Tcl body with cases, metrics, pictures, and artifacts. The run adds the time, the peak memory, and a signature of each failure. A measure, such as the size of the wasm libraries, records numbers for a graph and never fails. The dev panel shows the log, the cases, a graph of each metric over the last 30 runs, and the pictures of a check. `./dev report` draws a card of each check and writes a summary for CI, and `./dev ci` publishes the runs to the branch `dev-runs`.
- **The `history` reference page and the last details of `history` match tclsh 8.6** (#244). The examples of the page show the rules of #1643, each checked in tclsh 8.6. `history` now says "hasn't occurred yet" for an event after the newest, looks for a pattern from the event before the newest, refuses to redo the newest event and puts the command that it runs in its place, gives the new text from `history change`, checks the COUNT of `history info`, and gives the error codes of tclsh.
- **Traces on array elements follow Tcl 8.6** (#244). A trace on an element makes the variable an array, and fails on a scalar with "variable isn't array". An unset of a missing element with a trace runs its unset traces, and an unset of an array runs the traces of the array, then the unset traces of each traced element, with the name of the element. An error of a trace keeps the error trace of its script, with a line such as `(write trace on "x")`, and the interpreter names `::errorInfo` in full in its traces. An alias finds its target in the global namespace, and an enter trace that puts a new command in place of its command runs the new one. A rename trace runs while the command has both names, and a trace that deletes or renames the command ends the rename. The unset traces of the locals of a proc run in the frame of its caller when the proc returns. In the suite: `trace.test` 244 → 258 tests that pass.
- **Levels, `return` options, and variable errors follow Tcl 8.6** (#244). `uplevel` and `upvar` read a level as Tcl reads an int, so `-0` and `-0xffffffff` are levels, and a word that starts with a digit but is no level fails with "bad level". `uplevel` with no level fails in the global scope. `return -options` takes the `-options` key inside its dict, and only the last `-code` counts. `upvar` refuses a link of a variable to itself, a local variable with traces, and a name in a namespace that does not exist. `unset` takes one `--` after `-nocomplain`, as Tcl does. `array set` on a scalar or on an element name gives the messages of Tcl, and `array next` names the variable of a search id that is not its own. A double takes one sign only, so `++1.0` is no number, and a code of a `try` handler is a 32-bit integer. In the suite: `uplevel.test` 51 → 56 tests that pass, `cmdMZ.test` 84 → 90, `upvar.test` 51 → 54, `set-old.test` 144 → 151, `var.test` 79 → 83, `error.test` 305 → 306, `get.test` 5 → 6.

## v1.0.0-beta.10 (2026-12-05)

`interp.call` from JavaScript, `ztcl::appdata`, `ztcl::file sync`, `ztcl::sysinfo`, read-only host folders, `package require tls`, a DNS cache and the resolv.conf options, and the results of tclsh for `binary`, `file`, and integer errors

- **The benchmark tools compare more than one release of Tcl** (ztcl#1546): `tools/bench-site.py`, `tools/bench.py`, `bench/compare/run.py`, and `bench/compare/quiet-run.sh` take `--tclsh NAME=PATH` more than once, and `tools/kostya.sh` takes `-t NAME=PATH` more than once. Each tclsh gets a column, and in `bench/compare` a bar in each chart and the language `tclshNAME`. The newest tclsh is the baseline of the summary. `--tcl-deps NAME=DIR` gives each release its own tcllib and tcltls. The workflow `bench.yml` builds tclsh 8.6.16, 9.0.5, and 9.1.0 with their Thread package and measures each one. `tools/kostya.sh` lets the `package require Tcl 8.6` of the programs pass in Tcl 9, and `tools/bench.py` leaves out the thread scripts, which need capabilities.
- **`interp.call` and `interp.tcl` call a Tcl command from JavaScript with each argument as one word** (ztcl#1516): no script text to quote, so a value with spaces, braces, `[`, or `$` reaches the command as data. `interp.tcl.NAME.SUB(...)` calls a subcommand, a worker has `worker.call` and `worker.tcl`, and an error is a `TclError` with the error code.
- **`ztcl::appdata NAME`** gives the data folder of an app (ztcl#1384), behind the capability `file`: `$XDG_DATA_HOME/NAME` or `~/.local/share/NAME` on Linux, `~/Library/Application Support/NAME` on macOS, and `%APPDATA%\NAME` on Windows. In a root folder it gives `/.local/share/NAME`. It makes no folder.
- **`ztcl::file sync`** writes a file channel to the disk (ztcl#1313): fsync on Linux, `F_FULLFSYNC` on macOS, `FlushFileBuffers` on Windows, and `fd_sync` on WASI preview 1. `ztcl::file sync -dir PATH` syncs a folder after a rename. It is part of the capability `file`.
- **`file tail`, `dirname`, and `split` read the paths of Windows on a Windows host** (ztcl#1439): `\` is a separator and a drive is a volume, as in tclsh, so `C:\a` splits as `C:/ a`. Other systems keep their behavior.
- **Procs, namespaces, and variables act as in tclsh 8.6 and 9.1** (ztcl#977):
  - `proc` and `coroutine` give the error `can't create procedure "NAME": unknown namespace` for a name in a namespace that does not exist, and a proc that `rename` moves runs in its new namespace.
  - `return` keeps an option of its own, such as `-foo`, in the options of `catch`, also with `-level 0` and at the end of a proc. `-options` with a value that is not a dictionary is an error.
  - `namespace delete` checks each name before it deletes a namespace. `namespace upvar` and `namespace children` give an error for a namespace that does not exist.
  - The ensemble option `-namespace` is read-only, and `create` does not take it. A target of `-map` with no `::` gets the namespace of the call of `create` or `configure`.
  - `global`, `variable`, `upvar`, and `namespace upvar` give an error for a local name of the form `name(key)`, and `global` for a namespace that does not exist. `variable` with no argument does nothing.
  - `trace vinfo` lists the traces of `trace add variable` too, and `trace vdelete` removes them. `tcl::unsupported::inject` gives the result of the injected command to `yield`, as in Tcl 8.6.
  - `namespace import ::NAME` imports from the global namespace.
  - The errors of `unset`, `upvar`, `rename`, `namespace`, and the ensemble options have the codes of Tcl, such as `TCL LOOKUP VARNAME`, `TCL LOOKUP LEVEL`, and `TCL OPERATION RENAME TARGET_EXISTS`. `unset` of a missing element gives `no such element in array`.
- **`file normalize` resolves the symbolic links in the middle of a path,** as tclsh does (ztcl#1322): with `link` a link to `real`, `file normalize link/sub` gives `.../real/sub`. A link at the last name stays, a `..` after a link goes up from its target, and a missing name or a loop of links keeps the rest as text. In the root folder no link is followed, as before.
- **`binary` and the word commands give the results of tclsh 8.6 and 9.1** (ztcl#979): `binary decode uuencode` reads its text as Tcl does, also text that is not whole lines, with the errors `invalid uuencode character` and `short uuencode data`. `wu`, `Wu`, and `mu` read an unsigned value. `binary format w` of a value above 64 bits gives an overflow error in Tcl 8.6 and keeps the low bits in Tcl 9.1. `x*` in `binary format` is an error. The errors of `binary` have the codes of Tcl (`TCL BINARY DECODE INVALID`, `TCL WRONGARGS`, `TCL BINARY ENCODE LINE_LENGTH`), and in Tcl 9.1 a bad character shows its number, such as `(U+00007A)`. `expected floating-point number` has the code `TCL VALUE NUMBER`. `tcl_endOfWord` and the other word commands read `tcl_wordchars` and `tcl_nonwordchars`, and give -1 for a word with no separator after it, as tclsh does.
- **Fixes:** a new thread gets the zip mounts of its creator, so a thread of a bundled app reads the files of the app (`//zipfs:/app/`). A mount of the embedder shares its bytes, and a mount of a file of `zipfs mount` gives the thread a copy (#1480).
- **`package require tls`:** the commands of the C extension tcltls (`tls::socket`, `tls::import`, `tls::status`, `tls::init`, and the others) over `ztcl::tls`, for scripts such as tkchat and the users of tcllib (ztcl#1491). `ztcl::tls import` starts TLS on an open socket (STARTTLS), and `ztcl::tls status` gives the suite and the certificate of the server. The package checks the certificate by default; an option that needs TLS 1.2 or older, an OpenSSL cipher list, a client certificate, or a server is an error.
- **`Interp.cInt` for embedders:** the integer of an argument as `Tcl_GetIntFromObj` gives it, with the error codes of the Tcl release in use: `TCL VALUE INTEGER` for each value that is no integer in Tcl 8.6, the codes of `Interp.int` in Tcl 9.1, and `ARITH IOVERFLOW` outside 32 bits. ztk can read the integer options of a widget with it in place of its own fix.
- **The commands of Tcl with subcommands are ensembles** (ztcl#1492): `dict`, `string`, `info`, `array`, `binary`, `chan`, `clock`, `encoding`, `file`, `namespace`, `tcl::prefix`, and in Tcl 9.1 `zipfs`. `namespace ensemble exists` gives 1 for them, `namespace ensemble configure` gives the map of tclsh 8.6.16 or 9.1 (such as `get ::tcl::dict::get`), and each target, such as `::tcl::dict::get` or `::tcl::binary::encode::base64`, is a command. A script can change the map: tkchat adds `dict getwithdefault`. A run that does not use them makes none of the target commands, and the bytecode inlines `dict get` and the others as before. After a change of one of these ensembles, the bytecode takes the slow path. A bad option of `namespace ensemble configure` has the option in its error code, as in Tcl.
- **`ztcl run` applies the key `net` of a project** (ztcl#1495): the program gets the network policy of `net`. A policy other than `loopback` gets a line in the question of the run, and "always" stores it for the folder and the code of the project. `ztcl run --net POLICY` gives the same policy in advance; with no terminal, a run without it stops with status 2. The question and its store are in the new module `consent` of the library, so `ztk run` asks the same question and offers "always".
- **The error codes of Tcl 8.6 for integer arguments:** in Tcl 8.6 mode, the commands that Tcl reads with `Tcl_GetIntFromObj` give `TCL VALUE INTEGER` for an argument that is no integer, and `ARITH IOVERFLOW` for a big integer, as Tcl 8.6 does: `string repeat`, `lrepeat`, `lsort -stride`, `string compare -length`, `string equal -length`, `binary` counts, `info level`, `info frame`, the widths of `format`, `time`, `open` permissions, `interp recursionlimit`, and `interp limit`. `read` with a bad count gives `TCL VALUE NUMBER`, as Tcl does in each release.
- **`fileevent` and `chan event` take a unique prefix of the event name,** as in Tcl: `fileevent $f read` was an error (io-53.4).
- **`exec` on Windows gives a program the standard handles and sockets of `>@`, `2>@`, and `<@`.** `>@stdout` and `2>@stderr` gave "invalid argument", since the descriptors 1 and 2 of the standard channels went to `CreateProcessW` as handles, and `<@$sock` gave the descriptor in place of the SOCKET.
- **`exec` on Windows adds `SYSTEMROOT` to the environment of a program when the list of `--exec-env` has none,** as Go does: without it Winsock of the program can not open a socket.
- **tools/suite.sh runs the child `tclsh` of the tests on Windows:** `/ztclsh` is a copy of the runner with its options in a file (`ZTCL_SUITE_ARGS`), and `exec` gets a folder for its temporary files. Git Bash no longer turns `/ztclsh` into a path below its own folder. Of the tests that pass on Linux, 20 fail on Windows, down from 82.
- **The error codes of the getters of the C API:** `Tcl_GetIntFromObj` gives `TCL VALUE INTEGER` for a value that is no integer, `Tcl_GetWideIntFromObj` and `Tcl_GetLongFromObj` give `TCL VALUE NUMBER` for text and `TCL VALUE INTEGER` for a double, and each gives `ARITH IOVERFLOW` for an integer too large for its type, as Tcl 8.6 does. `Tcl_GetDoubleFromObj` and `Tcl_GetBooleanFromObj` give `TCL VALUE NUMBER`. Before, a C package saw no error code.
- **`ztcl::sysinfo signal` and `nice`** send a signal to a process and change its priority, behind the new capability `signal`, off by default and apart from `sysinfo` (ztcl#1418). They use kill(2) and setpriority(2) on Linux and macOS, and TerminateProcess and SetPriorityClass on Windows. A script no longer needs `exec kill` to end a process.
- **Read-only folders for `file` and the channels:** `--read-only /proc,/sys` gives a script those host folders for reading only, at their host paths. A write, a delete, a path outside the list, and a link out of a folder give "permission denied". On Linux the kernel checks each open beneath its folder, so `/proc/self/root` cannot reach the rest of the host (ztcl#1419). An embedder calls `fsroot.setReadOnly`.
- **Less native stack for each Tcl level in the bytecode loop:** 18 rare operations (such as `lset`, `lassign`, `dict exists`, and `string index`) and the slow paths of the common ones run out of line, so their temporaries no longer take room in the frame of the loop. On Linux x86_64 with no JIT, the frame goes from 4.6 KB to 3.2 KB, and a recursion through `catch` reaches depth 501 in place of 394 before the limit of the native stack (ztcl#1276).
- **The DNS client keeps its answers** for the TTL of their records, at most 1 hour, and a missing name for 10 s: at most 64 names for each root interpreter (ztcl#1279). The policy check runs on each use.
- **`socket -async` no longer blocks during the DNS lookup** on Linux, macOS, and iOS: the lookup runs on a helper thread, the call returns the channel at once, and a failed lookup is the error of the channel (ztcl#1279). The checks of the network policy stay in the call.
- **The DNS client of Linux reads the search list and the options of resolv.conf:** `search`, `domain`, `ndots`, `timeout`, `attempts`, `rotate`, and `edns0`, as glibc does (ztcl#1279). Under the `allow` policy only a name of a host rule goes out in a query, also with a search name.
- **msgcat runs its script at its first use.** The capability `clock` no longer runs the script of msgcat in each interpreter and thread at the start: the first call of a command of msgcat runs it. A thread with `clock` now uses 0.34 MB less memory on Linux (ztcl#1276).
- **A `proc` over an imported command reaches its imports.** As in Tcl, each import of the command now runs the new proc, and a delete of the proc deletes the imports. Before, an import kept the old command.
- **C packages on macOS** (#1445): a failed `load` gives the text of dyld alone and opens with `RTLD_LOCAL`, as tclsh does on macOS. The checks of the C packages run on macOS, and CI has a macOS job for them.
- **A thread uses 250 KB less memory in a fast build.** The fast build (ReleaseFast) has no segfault handler, so it no longer gives each thread the 256 KiB alternate signal stack of the Zig standard library. On Linux an idle thread at the level `interp` now adds 0.58 MB in place of 0.83 MB, and 4,096 threads use 2.4 GB in place of 3.4 GB (ztcl#1276).
- **`ztcl::sysinfo`** reads the numbers of the host behind the new capability `sysinfo`: one `sample` gives the processors, the memory, the processes as one table, the disks, the volumes, the network, the GPUs, the battery, and the thermal pressure, as raw counters (#1414). macOS and Linux have a backend (#1413); Windows follows (#1415).
- **Fixes a run that never ends when a script ends with an idle thread:** `thread::wait` and `vwait` of the main thread waited while any other thread lived, also a thread that waited for a message with nothing to do, so `set t [thread::create]` alone kept the run alive. The main thread now waits only for a thread with work: a message in its queue, a script that runs, a timer, or a channel with a handler (ztcl#1254). With only idle threads, `vwait` gives `would wait forever`.
- **Fixes `clock` with an old zone name such as `:US/Eastern` on Linux and macOS:** a system with no such name in its zoneinfo (Ubuntu 24.04 with no `tzdata-legacy`) gave "time zone not found", where tclsh finds the name in its own data. The runner and libztcl now look up a name that the system lacks in the IANA data of the build (ztcl#1177).
- **The same math on each host** (#1444): `exp`, `log`, `log10`, `sin`, `cos`, `tan`, `cosh`, `sinh`, and `pow` of `expr` and of the point procs use a port of the functions of musl in ztcl, in place of the libm of the host. On macOS a result could differ by one ulp from Linux and from a point proc compiled to WebAssembly.
- **An import of an import follows the import in the middle.** `namespace forget` of the middle import, its delete, and the delete of its namespace now remove the imports made from it, as in Tcl (namespace-old-9.14, 9.18, and 9.19; ztcl#1471).
- **A new x86 or Arm CPU no longer fails a native build in `src/tls/aead.zig`:** a feature of the AES module with no check at run time, such as `amx_fp16` of a graniterapids CPU, turned the build into an error. Now the module is off for that build, and AES-GCM uses `std.crypto` (ztcl#1457).
- **No huge page for a small heap on Linux:** the first 16 MiB of arenas of the heap get `MADV_NOHUGEPAGE`, so with transparent huge pages set to `always` a `puts hi` no longer takes a page of 2 MiB for its first arena. A larger heap gets its next arenas with the default of the system (ztcl#1401).
- **A root folder in memory for an embedder (`ztcl.memfs`).** A build for a web page has no file system, so `memfs.mount` gives the interpreter a root folder in memory: `open`, `file`, `glob`, and `cd` work in it with the capabilities `channels` and `file`, as in a root folder of the host. The bytes count in the memory limit, the time of a change comes from the embedder or is 0, and the embedder loads the files and gets the path of each change to save them. On wasm32-freestanding the file and channel commands need `-Dmemfs=true`, so the other wasm files keep their size (ztcl#1475).
- **Smaller programs of `ztcl build` on Linux:** the copy of an ELF runtime drops its DWARF sections. A program built from the `ztcl` of a release, which has 44 MB of them, goes from 56 MB to 11 MB (ztcl#1456).
- **`ztcl code claude` records each session, and the guest uses a copy of the login:** at the end of a session the harness writes a zip to `~/.local/share/ztcl/sessions/REPO/issue-N/`, with the output of the terminal (asciicast 2), the transcript, and a manifest with the SHA-256 of each file and an Ed25519 signature in the format of `ztcl::meter` records. The issue is the number of `-issue` or of the git branch, and `-upload 1` attaches the zip to that issue with `gh issue comment --attach`. The record stays local by default, and `-record ""` turns it off. With `-isolation vm`, the guest gets a new copy of the login and the settings in place of the state folder of the host, so it needs no `/login`, and the harness deletes the copy at the end.
- **Fixes the time of `dict get` on a list that another value also holds:** each call made the pairs of the list again, so 2,000 lookups in a list of 2,000 pairs took O(n²) time (130 ms in a release build, where tclsh takes 1.5 ms). A list with unique keys now gets the mark of a dict at the first read, and the next reads use its hash table (ztcl#1448).
- **A test for `exec` with a relative or missing entry of `PATH`:** with `--exec-env PATH=relative-dir:/usr/bin:/bin`, `exec sh -c true` finds `sh` in a later full entry. The test also puts a `sh` in the relative folder to check that the search skips it, and covers a full entry that does not exist (ztcl#1227).
- **The usage lines of `ztcl`:** the runner, `build`, `compile`, and `top` write each optional part as `?...?`, as the other usage lines do (ztcl#1379).
- **Suites:** 38,897 tests of the Tcl 8.6.16 suite pass.

## v1.0.0-beta.9 (2026-12-04)

Host names in `socket`, `interp limit`, a crypto module, the first parts of a cloud client, `thread::create -stack`, three fixes of `lsort`, and smaller WebAssembly libraries.

- **`socket` resolves host names.** On Linux a DNS client of ztcl does the lookup: it reads the servers of the system, retries a truncated answer over TCP, and checks the question of each answer. On macOS, iOS, and Windows the resolver of the system does it. The network policy still checks each resolved address. A fuzz test covers the reader of DNS answers.
- **`interp limit`** sets the command limit and the time limit of a child interp.
- **`ztcl::crypto`:** `hash` and `hmac` on bytes with SHA-256, SHA-384, and SHA-512, verify of Ed25519 and ECDSA P-256 signatures, and sign with Ed25519. The module is not in the wasm builds.
- **Parts for `ztcl::cloud`:** an AWS Signature Version 4 signer, the load of AWS credentials for the `ztcl` program, a small XML reader for the answers of a provider, and a tar reader and writer. No cloud command is in this release yet.
- **Threads:** `thread::create -stack` sets the stack of a thread, and the default is 8 MiB. Windows reserves the stack and commits it on use. A program of `ztcl build` keeps the limit flags of threads in its manifest. A thread on Windows gets the root folder.
- **Fixes of `lsort`:** `-indices` with `-stride` gives the right indexes, `-real` rejects NaN, and `-nocase` stays in effect before a later `-ascii`.
- **Fixes `puts stderr` with the capability `thread`:** the line went to the standard output of the runner, as `ztcl --allow thread` and `ztk --allow thread` showed. The threads wrap the output of the host under one lock, and the wrapper now keeps its error output (ztk#868). `tests/stderr.sh` checks both streams with each single capability of `--allow`.
- **A process thread with no `socket` capability** gets a loopback of its own, and the UNIX sockets of the host are closed to it.
- **Fixes the depth check of `catch` in a coroutine:** the check counts from the base of the coroutine.
- **A hint for a built-in package:** `package require` of a built-in module names the capability when `package` is off.
- **Memory:** the word stack of an interpreter starts small and doubles each chunk, so a new interp and a new thread use less memory.
- **WebAssembly:** the libraries link with LTO, and a gate checks their sizes. The wasm build with no SIMD has only the scalar JSON reader. The garbage collector also runs in the bodies of loops. The node mode of the threads build takes file URLs.
- **Embedders:** a message hook for an embedder with its own event loop.
- **Terminal:** the termios of a terminal on Linux is read and set with ioctls.
- **The gate** runs each step of CI that can run on Linux.
- **Suites:** 38,863 tests of the Tcl 8.6.16 suite pass.

Known limits: on Windows, `info nameofexecutable` gives backslashes, and a runner with the name `tclsh` is not found by its name in each case (issue 1439); the sound devices of Linux, Android, and the web are not in this release; a boot image cannot be built yet.

## v1.0.0-beta.8 (2026-12-03)

Fixes for wrong results with no error, tests that find such faults, SQLite in the build, a Markdown reader, limits of threads for each isolation level, and `exec` with the environment of the user.

- **Fixes a wrong result of `lassign`, `foreach`, and `lmap`:** after a nested loop in a proc, the compiled form wrote to the wrong variable. A `foreach` lost its loop variable when its list came from `lmap`.
- **Fixes `string replace`** with a first index past the end of the string: it now gives the empty string where Tcl does.
- **Fixes the lookups of Tcl 8.6 in a namespace:** a `set` in `namespace eval` wrote to a global that was unset, and a link of a namespace was skipped.
- **A differential test against tclsh:** generated scripts of the core commands run in tclsh and in ztcl, in four modes and with threads, and the gate fails on a difference. It tests the laws of the manual pages and the plain path of each compiled command.
- **A check of each cache hit:** a build with `-Dcheck-caches` does the full lookup again at each hit of a call-site cache and stops on a difference. All 152 files of the Tcl suite pass with it, with the interpreter and with the JIT.
- **Threads:** each isolation level has its own count limit (256 for interp, 32 for process, 4 for vm), with a flag for each. `thread::create -memory BYTES` sets the memory limit of one thread. The limit flags have one parser that each program can use.
- **SQLite** builds from source with no C library, with its VFS and allocator in Zig. The capability `sqlite` turns on no command yet.
- **`ztcl::markdown`:** a Markdown reader with `html`, `events`, and `tree`, positions as character indexes, and limits.
- **`exec`** gives a program the environment of the user and the array `env`, as tclsh does, skips an empty or relative entry of `PATH`, and passes the error output to `puts stderr` with `-ignorestderr`. `puts stderr` goes to the standard error of the runner.
- **`file copy`** copies a link as a link, and copies a file or a folder of a zip mount to the disk.
- **`clock`** has the IANA zone data of tzdata 2026f in the build and reads the zone setting of Windows.
- **A project run** asks for the capabilities of a project at its first run and stores the answer.
- **The shell:** Tab puts the entries of the reference before the files, and an embedder can add a completion provider.
- **`dom`** in the wasm build: `-prevent`, `%mods`, `go`, `location`, and `scroll`. A key that the reader types in a text field stays in the field.
- **Audio engine:** the CoreAudio device of macOS and iOS, the default device of WASAPI, and the events of the audio session.
- **`thread::send`:** the docs say what a script that ends with `return` gives.
- **Tools:** `tools/wasm-size.py` measures the size of each part of `ztcl-host.wasm`.
- **Suites:** 38,827 tests of the Tcl 8.6.16 suite pass.

Known limits: `socket` resolves no host name, only a literal address, `localhost`, and the names of the hosts file (issue 1279); `interp limit` is absent (issue 1234); the sound devices of Linux, Android, and the web are not in this release; a boot image cannot be built yet.

## v1.0.0-beta.7 (2026-12-02)

A new shell, a script that asks for its capabilities, the sequencer of the audio engine, the first parts of boot images, and fixes for Windows and for `ztcl top`.

- **The shell:** the prompt keeps a fixed region under it, so the screen does not move. Tab opens a menu at the word, with the kind of each entry and one line of its reference. A usage line shows the synopsis with the argument at the cursor. F1, Alt-H, or `?NAME` opens the help of a command with its examples. In the place of a subcommand, Tab gives only subcommands.
- **A script asks for its capabilities:** lines `#: allow NAME ...` and `#: root DIR` before the first command name what a script needs. `ztcl` asks on the terminal before any code runs: yes, always for this file, or no. With no terminal it stops and names the flags. See [Limits](docs/limits.md).
- **A hint for a capability that is off:** `invalid command name "thread::create"` now has a second line in the report of the runner: the capability and the flag that turns it on.
- **`ztcl build` in a project folder** builds the project of `ztcl.project` with no arguments.
- **Audio engine:** `ztcl::audio pattern` and `ztcl::audio tempo`: steps, accents, swing, gaps, a count-in, tracks with a choke group, and tempo changes at a bar or a frame, with events of beats. Timing is exact in frames. All of it runs with the device `offline`; Windows has its sound device (WASAPI). The devices of the other systems follow.
- **`read N` counts characters:** a read of a count of characters from a file with CR LF line ends or UTF-8 text gave the wrong count. It now counts characters after translation, as tclsh does.
- **Windows:** `file mtime` and `file atime` with a time, `file attributes` with the Windows options, and `file readlink` of a junction. Guests of the Windows Hypervisor Platform have `-net nat` and one CPU for each count of `-cpus`.
- **Fixes `file delete -force` with a junction on Windows:** a delete of a folder went into a junction or a symbolic link inside it and removed files of its target. It now removes the link itself, as tclsh does. Update from an earlier beta.
- **`lsort`** accepts a unique prefix of an option, as Tcl does.
- **`ztcl top` and the observe service:** the client checks each field of a reply, cleans control characters from each text before it prints it, checks the owner of the socket or the pipe before it sends its token, and has a size limit for a reply. Update from an earlier beta if you use `ztcl top`.
- **`ztcl code claude`** takes more MCP servers with `-mcp-server`.
- **Boot images, first parts:** writers for the MBR, FAT32, squashfs, and the dm-verity tree with the same bytes for the same inputs, the first process `ztinit`, and the display and input devices of a VM. A full image comes in a later release.
- **Guest images:** from release 2 the images are signed with the runtime key, and each image release has the sources and the license texts of its parts.
- **Releases** build their targets in parallel, and each tag is a full release, marked as the latest.
- **Tools:** `tools/gate.tcl` runs each check of a merge with one line for each result.
- **Suites:** 38,813 tests of the Tcl 8.6.16 suite pass, and 12,712 of the Tcl 9.1.0 core files.

Known limits: the sound devices of Linux, macOS, iOS, Android, and the web are not in this release; a boot image cannot be built yet; `ztcl run` gives a project the capabilities of its project file with no question; named time zones on Windows are not in this release.

## v1.0.0-beta.6 (2026-12-01)

A fix for the Windows programs and for a speed fault of beta.5, the tool `ztcl top`, a faster `lsort`, and the first device APIs.

- **Fixes the start of the Windows programs:** `ztcl.exe` loaded the libraries of the Windows Hypervisor Platform at its start. On a PC without that feature, the program did not start, and Windows searched other folders for the library. The libraries now load at the first use of `ztcl::vm`, and only from the system folder. Each release from beta.1 to beta.5 has this fault. A check in CI reads the libraries that a Windows program loads at its start.
- **Fixes a speed fault of beta.5 with long strings:** an `append` to a string of some megabytes copied the string after each collection. 200,000 lines of `format` and `append` took 42 s in beta.5 and take 0.06 s now. A test and a CI job grow a string, a list, a dict, and a byte array to many megabytes.
- **Adds `ztcl top` and the observe service:** `ztcl --observe script.tcl` opens a local socket for the same user, with a token, and `ztcl top` shows the interpreters, the threads, the memory, the call stacks, and the WebAssembly instances of the program in the terminal, with the keys of vim and the mouse. A program with the service on gives the same output, compute units, and memory counts as with it off.
- **A faster `lsort`:** numbers sort with a radix sort, and strings with runs and merges. A list of 1,000,000 integers sorts about three times faster, and a list that is in order about five times faster. `-command` keeps its order of calls.
- **Device APIs, a first step:** `ztcl::device`, `ztcl::location`, `ztcl::motion`, and `ztcl::audio` with its audio engine, each behind its own capability, and the WIT package `ztcl:device` for WebAssembly apps. A fake host runs the examples in the tests.
- **The WebAssembly engine compiles on arm64:** the JIT of the engine runs on arm64 macOS and Linux, for the integer instructions. All 27,412 tests of the specification pass with it and without it.
- **Projects:** `ztcl test` runs the tests of the project of the folder.
- **`ztcl::tui`, a first part:** frames, labels, and buttons of Tk in a grid of cells, with `pack`, `bind`, and a test backend, behind the capability `tui`. It is a start, not a complete toolkit.
- **`ztcl::vm`:** a terminal program runs in a guest on Windows (`ztcl::pty spawn -isolation vm`). An isolated thread of the level vm starts again on Linux: the runner had 256 MB of fixed memory that a guest could not hold. The error of such a thread now says why the guest did not start. The guest image has a tools disk in the build, and the released image has its source code and license texts on its release page.
- **Compatibility:** `info cmdtype`, `string is integer` and the index arithmetic of Tcl 9 with large integers, the cursor of `binary format`, each count of `binary scan`, unique prefixes of the subcommands of `binary`, `max` and `min` with any count of arguments, `msgcat` with the locale of the environment, and the error texts of an ensemble. The Tcl suite passes 38,801 tests of 8.6.16 in all 152 files, and 12,712 tests of the 37 core files of 9.1.0.
- **Each night:** a job runs the benchmarks and opens an issue when a task is slower two nights in a row, and a job runs the Tcl suites of 8.6, 9.0, and 9.1 and keeps the counts.
- **Docs:** a new first screen of the site, a page for each debugging tool, the guide Translations, and one form for command text on each page.

Known limits:

- `ztcl build` with no arguments does not read the project file yet: give it the script and `--embed` for each folder of the project. The README of a new project says otherwise.
- `ztcl build --aot` needs a runner from `zig build -Daot-region`, and `ztcl::vm image fetch` needs a runner from `zig build -Dvm-fetch`. The released programs have neither.
- `lsort -indices` with `-stride` gives one index for each group, where Tcl gives each index of the group.
- The guest network of `ztcl::vm` on Windows and the shell with the new completion menu are not in this release.

## v1.0.0-beta.5 (2026-11-30)

Binary data with no string copy, projects with `ztcl init` and `ztcl run`, `clock` as in tclsh, and the first steps of code compiled ahead of time.

- **Binary data is much faster:** a value has a byte array form. A binary `read`, `binary encode`, `binary decode`, `binary scan`, and a binary `puts` use the bytes with no conversion to a string. A base64 round trip of 16 MiB went from 137 ms to 17 ms on the test machine, and a binary copy of 64 MiB from 478 ms to 52 ms. The compute units of a script do not change.
- **Projects:** `ztcl init` writes a tool or a library project from a template, and `ztcl run` runs the project of the folder with only the capabilities of its project file. The parser reads `ztcl.project` and runs no command from it. The design of packages has the sandbox rules of a fetch.
- **`ztcl::tensor` for language models:** `tensor read` puts the bytes of a channel straight into a tensor, and `linear`, `attention`, `rmsnorm`, `rope`, `argsort`, `cumsum`, and `reserve` cover the decode loop. `--tensor-threads` sets the threads of `linear`, and the result does not depend on the count. A small language model in Tcl now runs faster than its C reference built with fast-math on the test machine, with the same output.
- **`clock` as in tclsh:** the local time zone comes from `TCL_TZ`, `TZ`, or the system, also in the browser. In Tcl 9.1, `clock scan` checks the date and the time and gives the errors of tclsh.
- **Compatibility:** `info frame`, `chan configure -stat`, the key order of `file stat`, and `exec -encoding` of Tcl 9.1. The Tcl suite passes 38,743 tests of 8.6.16 in all 152 files, and 12,538 tests in the core files of 9.1.
- **Ahead of time, first steps:** `ztcl build --aot` puts the compiled code of each proc into the program on arm64 macOS, so the program needs no executable memory at run time. Other targets follow.
- **Docs:** each command of the reference has its own page, with groups for I/O, files, time, and introspection, and each example runs in the tests. The menu follows the order that a new user needs. New pages: use cases, projects, and performance numbers for v1.0.0-beta.4.
- **Fixes:** the error of a bad option of `exec` has the text of tclsh. A process thread on macOS with a write list opens a PTY.
- **Project:** PROCESS.md has the work model, and DISCUSSIONS.md says how to report a bug or propose an idea.

Not in this release: the package fetch, `ztcl test`, AOT on Linux and Windows, and a GPU path for `ztcl::tensor`.

## v1.0.0-beta.4 (2026-11-29)

The first builds for Android and iOS, a tensor value, faster list loops, and a VM interface for WebAssembly modules.

- **Android and iOS, a first step:** the runner and libztcl build for Android (arm64 and x86_64) with the NDK, and `zig build ios` builds a static library with a C API for iOS devices and the Simulator. An iOS build has no JIT. The suite passes in the Android emulator with the same counts as on Linux. No Android device with arm64 ran the tests yet. The page is `docs/android.md`.
- **Adds `ztcl::tensor` and a tensor value:** typed arrays (f32, f64, i32) with shape, slices, arithmetic with broadcasting, matmul, reductions, and `tensor map` with one expression for each element. A tensor counts against the memory limit, and each operation charges compute units from the shapes.
- **Faster list loops:** `foreach` and `lmap` over two or more lists are compiled, as are `lindex` and `lset` with several indexes. A loop over two lists of 1,000,000 doubles went from 138 ms to 28 ms on the test machine. In 9.1, a variable or a literal word with the canonical text of a double keeps the double.
- **Adds `ztcl::wasm::host`:** a WebAssembly module in the engine of ztcl gets the import family `vm` and starts microVMs, when the host has the capability `vm` and grants it. The examples are in Rust and Go.
- **Fixes `ztcl compile --wasm` in a release:** each archive and the Homebrew formula now have the runtime `ztcl-aot.wasm`.
- **Security fixes:** an entry of the `exec` allowlist with a full path no longer allows each command of a multi-call program such as busybox. The console and the agent of a microVM no longer hold a stop with no end. Limits for the values of a guest in the file share, the virtio queues, the NAT stack, and the snapshot restore. `ztcl::vt` pays compute units and counts its pages toward the memory limit.
- **Compatibility:** `gets` and `read` clear the end of input, so a script reads lines that arrive later in a file. A variable link in `namespace eval` makes a variable of the namespace. `lindex` checks each later index. A compiled `foreach`, `lmap`, and `dict for` give the errorInfo lines of tclsh.
- **Faster:** `dict update`, `dict with`, and `dict unset` write in place (20,000 updates: 880 ms to 14 ms). `string index` on a long string with a character above ASCII, an ensemble with no map, `string compare` of two strings with a common start, and the string form of a nested list.
- **Fixes:** a thread at the isolation level `process` starts when its creator has `file` and `clock`. On arm64, `string length` is correct in a build for a CPU with SVE. `ztcl build` works with a Debug runtime.
- **Metering:** the setup of a capability uses no compute units, so the units of a script do not depend on the capability set.
- **The `ztcl` program:** it acts as tclsh under the names `tclsh`, `tclsh9.1`, and `tclsh8.6`. Adds `ztcl doc`, `ztcl code` with `ztcl code claude`, `--help` for each subcommand, and one page for the program (`docs/cli.md`).
- **Packaging:** Scoop and winget manifests for each release.
- **Docs:** a new security page with the trust boundary, a capability table from the code, and the known limits.

Not in this release: the native APIs for a phone (`ztcl::android`, `ztcl::ios`), a GPU path for `ztcl::tensor`, and code compiled ahead of time in `ztcl build`.

## v1.0.0-beta.3 (2026-11-28)

A fix of a fault of v1.0.0-beta.2 that deletes files, and the first tools of the `ztcl` command.

- **Fixes a loss of files:** in host mode, `file delete -force DIR` went into a folder behind a symbolic link in DIR and deleted the files of the target. It now removes only the link, as tclsh does. The root folder mode (`--root DIR`) did not have the fault.
- Fixes on macOS: the `stat` of host mode follows a symbolic link, so `file mkdir` under `/tmp` works.
- Adds `ztcl env` (the settings of the host and the build, also as JSON), `ztcl bug` (a new issue with the output of `ztcl env`), and `ztcl bench` (a runner for the procs of `*_bench.tcl` files, with the time and the compute units of one call, and a comparison with an older run).
- Adds `readFile`, `writeFile`, and `foreachLine` to the 9.1 mode (TIP 670).
- A script that needs the package Tk gets a hint that names ztk.
- The tree has `.mcp.json`, which starts `ztcl debug --mcp` for an agent.

## v1.0.0-beta.2 (2026-11-28)

The second beta of ztcl 1.0: more of Tcl 9.1 in the 9.1 mode, the tools of `ztcl code`, and fixes of differences from tclsh. A tclsh 8.6.16 and a tclsh 9.1.0 gave the expected results of the fixes.

- Adds the module `ztcl::code` and the program `ztcl code`: tools to search, read, edit, and run a source tree with short output, for a coding agent. See [ztcl::code](docs/modules/code.md).
- Adds to the 9.1 mode: `const`, `info constant`, and `info consts` (TIP 677); `subst -backslashes`, `-commands`, and `-variables`, and `regsub -command` (TIP 463, 712); the sizes of `format` and `scan` and the field `C` of `binary scan` (TIP 586, 697); `int()` with each digit (TIP 514); indexes of 64 bits (TIP 616, 626); the `auto_execok` and `exec` changes for Windows (TIP 753). `trace variable`, `trace vdelete`, and `trace vinfo` are absent in the 9.1 mode, as in Tcl 9 (TIP 673).
- Fixes `regexp` and `regsub`: a lookahead added its text to the match, a group inside a lookahead added a capture, and an empty match at the end of the text or a `-start` index at or after the end differed from tclsh.
- Fixes `binary decode base64` and `binary decode hex` for text with characters outside the alphabet, padding in the middle, and a last hex digit with no pair.
- Fixes `format`: a precision above 17 digits for a double gives the exact digits, `%llo` gives the correct digits for an integer above 64 bits, and the alternate form of such an integer has its prefix.
- Fixes `try`: a `catch` in the `finally` script no longer drops the error code of a `return -code error` in a handler.
- Fixes `thread::create -isolation process`: the unused compute units of the thread go back to the group. On Windows, the thread starts when the environment has no user folders.
- Fixes on Windows: a large output to a pipe of MSYS2, a blocking read of a `ztcl::pty` channel, and three cases of `ztcl::watch`.
- Fixes on macOS: with a root folder, `file attributes -permissions` on a symbolic link is an error, as on Linux.
- `ztcl::typeset` and `ztcl::pdf` check more of their arguments and give error codes for them.
- An error at the top of a file shows the lines of `for`, `while`, and `if` in its trace.

## v1.0.0-beta.1 (2026-11-28)

The first beta of ztcl 1.0. ztcl follows Tcl 9.1 by default (the breaking change below), and adds `ztcl::vm` (Linux guests on Virtualization.framework, KVM, and the Windows Hypervisor Platform), isolated threads, `ztcl::meter`, `ztcl::agent`, `ztcl::tls`, `ztcl::pdf` and `ztcl::typeset`, libztcl with the C API of Tcl 8.6, `ztcl debug` with a DAP server, the JIT on by default, and native Windows builds with `exec`, pipelines, ConPTY, and the sandbox of isolated threads.

- **Breaking:** ztcl follows Tcl 9.1 by default: the `ztcl` runner, the programs of `ztcl build` (also with `--wasm` and `--strip`), the WebAssembly builds, and the hosts of `ztcl::wasm package`. A child interpreter and a thread, also an isolated one, start with the release of their parent. A script of 8.6 can break on these differences: an integer with a leading zero is decimal (`010` is 10, and only `0o10` is octal), a bad byte in an encoding is an error (the profile `strict`), a relative variable name in `namespace eval` does not find a global variable, `glob` with no match gives an empty list, a path that starts with `~` is not in `$env(HOME)`, and `tcl_precision` and `string bytelength` are absent. Run such a script with `ztcl --tcl 8.6`, `ZTCL_TCL=8.6`, or `ztcl build --tcl 8.6`. The compute units of a script can differ between the releases, so a `--compute` limit can need a change. libztcl, the drop-in libtcl8.6, stays at 8.6: `Tcl_CreateInterp` gives an interpreter of 8.6. See [Tcl 9.1 and Tcl 8.6](docs/tcl91.md).
- `ztcl-shell.wasm`, the build of the shell and the live examples of the site, has `ztcl::typeset` and `ztcl::pdf` (255,185 bytes more; `ztcl.wasm` grows by 749 bytes and has neither). The JS module has the option `files` of `Interp.create` and `WorkerInterp`, `setFiles`, `fileNames`, and `readFile`, and the wasm channels of `open name rb` give a character for each byte, so a script in the page reads a font and writes a PDF that the page reads back. See [WebAssembly](docs/webassembly.md).
- Adds the modules `ztcl::pdf` and `ztcl::typeset`. `ztcl::pdf` writes PDF files with embedded subsets of TrueType fonts, kerning and ligatures, PNG and JPEG images, links, and an outline. `ztcl::typeset` breaks paragraphs with the total-fit algorithm of Knuth and Plass, hyphenates with the patterns of Liang, and lays out Markdown into PDF pages. See [Typesetting in Tcl](docs/typesetting.md) and [PDF documents](docs/pdf.md).
- Adds `book/` and `zig build book`: the sample chapter of the ztcl book, typeset by `ztcl::typeset`, with each example run and checked at build time.
- Adds the module `ztcl::vm`: a small Linux guest on Virtualization.framework (macOS), a KVM monitor of ztcl (x86-64 Linux), or the Windows Hypervisor Platform (x86-64 Windows), with no QEMU. A script runs programs in the guest with `exec` (`-binary` for binary input and output), gives it folders with `-share`, and talks to it over vsock. `listen` takes the connections of a guest to the host. `-net nat` gives the guest a virtio-net device on a user-mode NAT of ztcl (KVM and macOS), and the network policy of the interpreter checks each host address and the DNS. On Windows a share is virtio-fs with a DAX window. `image fetch` and `image update` get a signed guest image over HTTPS (the highest release when no version is given), the store checks its signature and its dm-verity root, and `create -image` boots it from a pool of booted guests. `snapshot` writes a KVM guest to a file, and `create -snapshot F -count N` restores it as N clones. See [the guide](docs/vm.md) and [the page of `ztcl::vm`](docs/modules/vm.md).
- Adds isolation levels for threads: `thread::create -isolation process` runs a thread in a child process in the sandbox of Linux, macOS, or Windows, and `-isolation vm` runs it in a guest of `ztcl::vm` on KVM. `thread::transfer` gives an isolated thread a file or a socket. `thread::create -caps LIST` gives a thread a subset of the capabilities of its creator. See [Isolated threads](docs/isolation.md).
- Adds the module `ztcl::meter`: the compute units, wall time, CPU time, memory, and I/O of each thread and child interpreter, and signed records of them. `thread::create -meter NAME` counts a thread in a meter. See [Metering](docs/metering.md).
- Adds the module `ztcl::agent`: an LLM agent loop in an isolated thread with no capability. The loop has only the data and the tools that the host gives it. See [Sandboxed agents](docs/agents.md).
- Adds the module `ztcl::tls`: `ztcl::tls socket` opens a TLS 1.3 client channel on the TLS code of ztcl, with X.509 chain checks, the trust store of the system, SNI, and ALPN. The TLS 1.3 server handshake is in `src/tls/` with the RFC 8448 traces, and no command uses it yet. See [TLS 1.3](docs/tls.md) and [the page of `ztcl::tls`](docs/modules/tls.md).
- Adds the module `ztcl::disasm`: the bytecode of a proc, a lambda, or a script under the source line of each command, and with `machine` the machine code of the JIT for each range. See [the page of `ztcl::disasm`](docs/modules/disasm.md).
- Adds `ztcl debug --dap`, a debugger for editors on the Debug Adapter Protocol: breakpoints, steps, the stack, hot reload, pause, error breakpoints with the filters `error` and `uncaught`, and a stop for each thread. See [Debugging](docs/debugging.md).
- Adds a Tcl release switch: Tcl 9.1 by default, and Tcl 8.6 with `ztcl --tcl 8.6`, `ZTCL_TCL=8.6`, `ztcl build --tcl 8.6`, `interp create -tcl 8.6`, or `Interp.create({tcl: "8.6"})`. The 9.1 release has the new list commands, the math functions, `lsearch -stride`, `switch -integer`, the new `expr` operators and number forms, and the `-profile` option of channels. See [Tcl 9.1 and Tcl 8.6](docs/tcl91.md).
- Adds libztcl, a shared library with the C API of Tcl 8.6: the stubs tables, `load` of C packages, and the slots of objects, interps, commands, channels, namespaces, hash tables, and parse. A program that links libtcl8.6 runs on it with no new build. `zig build libztcl --prefix PREFIX` installs a development kit with the headers, the stub library, `tclConfig.sh`, and the `pkg-config` files. See [libztcl](docs/libztcl.md).
- Opens serial ports as channels on Linux, macOS, and Windows, with the `fconfigure` options `-mode`, `-handshake`, `-xchar`, `-ttycontrol`, `-ttystatus`, and `-queue` of Tcl. In the browser, `ztcl-host.wasm` gives the ports of Web Serial as channels.
- Adds the commands `dom` and `web::` to `ztcl-host.wasm`. A script in a web page reads and changes the elements below one root element, runs a script for an event, and calls the Web APIs of the page through a table of their Web IDL. See [Tcl in a web page](docs/dom.md) and [the page of `web::`](docs/modules/web.md).
- Adds `ztcl::notify` (the notifications of the system), `ztcl::mac::keychain` and `ztcl::mac::defaults` on macOS, and `ztcl::win::credential` and `ztcl::win::folder` on Windows. Each command has its own capability.
- Adds `interp cancel` and the C functions `Tcl_CancelEval` and `Tcl_Canceled`.
- Keeps the surrogate halves of a string, and adds the `unicode` encoding of channels and `source -encoding`.
- Adds an asynchronous I/O loop for the HTTP server of issue [#27](https://github.com/beetlebugorg/ztcl/issues/27): io_uring with an epoll fallback on Linux, and kqueue on macOS. Adds the server side of HTTP/2 with HPACK (RFC 7541), checked with h2spec and the HPACK corpus. No Tcl command uses them yet.
- Adds a PKGBUILD for Arch Linux in `packaging/arch/ztcl-git`. It builds `main` with the `zig` package of Arch. See [Install](docs/install.md#arch-linux).
- Changes `errorInfo` to the form of tclsh 8.6: one command for each evaluation, with the context lines of `eval`, `uplevel`, loop bodies that Tcl does not compile, `switch` arms, and `try` handlers, and the line of the failed command in the proc body. Adds `-errorstack`, `info errorstack`, and `info hostname`. The list of `info` subcommands is the list of Tcl 8.6. `set` of a variable in a namespace that does not exist is an error.
- Adds `coroutine` on arm64 Linux, with the stack switch of arm64 macOS. The arm64 Linux JIT job compares the output of `coroutine.tcl` and `owned_lists.tcl` with `tclsh` again.
- Fixes the memory limit check of a growth in place: it uses the full new length, as a copy to a new block does. Before, a script stopped at a different point with the JIT on and off when the system allocator grew a block in place in one mode only. The JIT fuzzer found it on arm64 Linux (seed 662). `jit-fuzz --replay FILE` runs a found file again, `--mem-runs N` gives each program N random memory limits, and `tests/jit/replay/` has the program.
- Adds the JIT on arm64 Linux, with tier 1 and tier 2. The region flushes the caches over the written pages with the line sizes of `CTR_EL0`. CI runs the unit tests, `tools/jit-diff.sh`, and the JIT fuzzer on an arm64 Linux runner for each pull request. `tools/jit-diff.sh` reads `JIT_DIFF_NO_OUT`.
- `thread::transfer` moves a file or a socket to and from an isolated thread on Linux, with `SCM_RIGHTS` as on macOS.
- Turns the JIT on by default, with tier 1 and tier 2, where the build and the system have it: in the runner, in `Interp.init`, in programs of `ztcl build`, and in threads of a creator with the JIT. A system that refuses executable memory runs the interpreter with no error. `--no-jit`, `--no-jit-tier2`, `ZTCL_JIT=off`, `Interp.disableJit`, and `ztcl build --no-jit` turn it off. `Interp.jitState` and the `state` field of `--jit-stats` give the reason. Removes the runner flags `--jit` and `--jit-tier2` and the flag `ztcl build --jit`.
- Adds record and replay to `ztcl debug`: `--record FILE` writes the inputs of the host (the clock, the clock of the event loop, the ready channels of a poll, and the bytes of each channel read) to a tape, and `--replay FILE` runs the script again with them, also with new probes. A replay that leaves the tape stops with the error code `ZTCL TAPE DIVERGED`. `--who-set VAR` and `--when VAR VALUE` answer questions over a run, and the report gives the first error ([Debugging](docs/debug/replay.md)).
- Adds `ztcl debug`: it runs a script with probes (`--probe`) and writes a short report with the error, the stack with the locals of each frame, the probes, and the last records, within a byte budget (`--budget`). `--explain` runs the script again after an error with a probe on each line of the proc of the error, and gives the last changes of its variables. `--json` writes the report as JSON. `ztcl debug --mcp` serves the tools `ztcl_run`, `ztcl_explain`, `ztcl_records`, and `ztcl_eval` over MCP. `ztcl::probe add` gets `-locals` ([Debugging](docs/debugging.md)).
- Adds the module `ztcl::probe`: probes on a proc, a line of a proc body, a command, a variable, or each error, with `-if`, `-capture`, `-stack`, and the limits `-count`, `-every`, and `-rate`. The records go in a ring buffer outside the memory limit, and `ztcl::probe records` gives them as dicts or JSON lines, with `-where`, `-since`, `-first`, and `-last`. A probe uses no compute units of the script. A body with probes runs in the interpreter, and the other procs keep their machine code ([module page](docs/modules/probe.md)).
- Adds the module `ztcl::vt`: the state of a terminal on libghostty-vt 1.0.2, which the build compiles from source with `-Dsimd=false` and links statically. A script feeds it bytes and reads back the rows, the cells, the cursor, the modes, and the dirty rows. It needs no capability. `-Dmod-vt=false` leaves it out. See `docs/modules/vt.md`.
- Adds `ztcl::pty` on Windows with a pseudo console (ConPTY): `spawn`, `resize`, `size`, `status`, `kill`, and `close`, with the program in the Job Object of `exec`. `kill` with `INT` writes Ctrl-C, and each other signal ends the job.

- Adds `exec`, `pid`, and command pipelines (`open "|cmd"`) on Windows. A bare name goes through the `PATH` and `PATHEXT` of `exec_host.env`, each program gets one full path before it starts, and the allowlist compares that path. A `.bat` or `.cmd` file is an error, because `cmd.exe` reads its arguments with other rules. Each pipeline is a Job Object, so a kill or the time limit ends each process that a program started. See `docs/dev/exec-windows.md`.

- Adds `ztcl::open` behind the new capability `launch` (`--allow launch`): a URL with the scheme `http`, `https`, or `mailto`, or a file, in the default app of the host. A file also needs `file`, and its path goes through the jail or host mode. On Windows it uses `ShellExecuteExW` on the final path of the file, and a file of a type that runs as code is an error. `Interp.launch_host` lets an embedder open the target itself. Linux and macOS give `ZTCL OPEN UNAVAILABLE` until their backends land.
- Adds `ztcl::win::registry` on Windows behind the new capability `registry`: `get`, `set`, `type`, `delete`, `keys`, and `values`, with the value types of the `registry` package of Tcl. It reaches only the keys of `Interp.registry_allow` (runner flag `--registry-allow`) and the keys below them.

- Renames the step limit to the compute limit, counted in compute units. The error is `compute limit reached`. The runner flags are `--compute`, `--thread-compute`, and `--threads-compute`. The Zig field is `Interp.compute_limit`, the thread limits are `compute_limit` and `total_compute`, the wasm exports are `ztcl_set_compute_limit` and `ztcl_compute_left`, and the JS option is `computeLimit`. The `--report` line gives `compute=`. The old names are gone. See `docs/limits.md#the-compute-limit`.
- Adds a host mode for the file commands: `file`, `open`, `glob`, `cd`, `pwd`, and `source` use the real paths of the host and follow symlinks, as tclsh does. The runner turns it on when `--allow` gives `file` or `channels` and no `--root DIR` came before it. `--root` turns the root folder jail on. An embedder gets the jail unless it calls `fsroot.setHost`. A child interp of a host-mode parent is in host mode too. Windows has drive letters and UNC paths.

- Renames the namespace of the built-in modules from `zt` to `ztcl`: `ztcl::json`, `ztcl::hello`, and `ztcl::hellonet`. The old names `zt::json`, `zt::hello`, and `zt::hellonet` are gone.
- Adds `ztcl build --wasm`: a copy of `ztcl.wasm` with Tcl scripts and read-only files in it, made with no Zig toolchain. `run()` and `Interp.run()` of `ztcl.mjs` run the scripts, and `allow: ["file"]` turns on `source` and `open` for the files under `//zipfs:/app/`. See `docs/webassembly.md`.
- Adds an interactive shell to the runner, with a line editor of its own: Emacs and vim keys, multi-line input, history in `~/.ztcl_history` with prefix and fuzzy search, completion, colors as you type, hints, bracketed paste, results in color, and `~/.ztclrc`. See `docs/shell.md`.
- Fixes the `exec` allowlist. A script could write a file at the path of an allowed program, and `exec` ran that file. `exec` now resolves each program to one full host path, checks the allowlist on that path, and runs only that path. A file below the root folder runs only from the new list `Interp.exec_host.allow_root` (runner flag `--exec-allow-root`). A relative `PATH` entry is an error.
- Fixes a crash of `file delete -force` and `file copy` on a deep tree in a coroutine. Both commands now walk the tree with a list on the heap, pay steps for each entry, and stop at 2048 levels. `file copy` of a folder into itself is now an error before the copy.
- Adds the module `ztcl::json`: a parser on the simdjson algorithm, `get` and `exists` on a path, `encode` with a schema, the builders, `pretty`, and the tcllib names `json` and `json::write`. See `docs/modules/json.md`.
- Adds tier 1 and tier 2 of the JIT on arm64 macOS.
- Runs threads in WebAssembly with Web Workers: `web/ztcl-threads.mjs` and the modules `ztcl-threads.wasm` and `ztcl-async.wasm`.
- Adds channels, sockets, the event loop, `exec`, and the root folder jail on arm64 macOS, and the jail on x86-64 Windows.
- Makes `thread::send` and `tpool::post` faster: an event wakes its futex only when a thread waits, and the job table of a pool has no tombstones.

## v0.2.0-beta (2026-11-25) and earlier

- Adds the capability `thread`: `thread::*`, `tsv::*`, `tpool::*`, and the mutexes and conditions of the Thread package, with limits for each thread. See `docs/threads.md`.
- Adds tier 2 of the JIT on x86-64 Linux, off by default: `--jit-tier2` and `--jit-tier2-count`.
- Adds the WebAssembly guide, the JS module, and the playground.
- Adds the module table and `package require` of built-in modules.
- Kills the whole process tree of a pipeline at the time limit: a cgroup on Linux, or a scan of /proc when the embedder cannot make a cgroup. A process that calls `setsid` no longer stays.
- Adds the `ztcl` package, the runner, the WebAssembly library, and the release workflows.
- Licensed under BSD-2-Clause.
- Adds the npm package `@beetlebug/ztcl`, with types, and a workflow that publishes it on a version tag. `Interp.create` and `WorkerInterp` load the `ztcl.wasm` file next to `ztcl.mjs` when no source is given. See `docs/dev/npm.md`.
- Names the instruction budget the step limit: the runner flag `--max-steps`, the `Interp` field `step_limit`, and the WebAssembly export `ztcl_set_step_limit`. This replaces the flag of v0.1.0-alpha. The error text is now `step limit reached`.
- Adds a hash table for dicts with 16 or more keys. A new key is amortized O(1).
- Adds `Interp.compact`, a reset that keeps the commands, procs, namespaces, and point programs.
- Adds big integers up to 2^20 bits. An integer that overflows 64 bits no longer wraps.
- Adds `bench/dictgrow.tcl` and the Tcl 9.1.0 baseline in `docs/dev/tcl9.md`.
- Adds inline bytecode for `llength`, `lindex`, `string length`, and `string index`.
- Dispatches bytecode from the end of each handler. The script benchmarks use 4% to 27% less CPU time from this change.
- Caches the list parse of a string for `llength` and `lindex`, and adds `bench/readloop.tcl`. That benchmark goes from 571 ms to 17.7 ms.
- Runs the noise of the point proc fast path on 8 lanes, keeps the corner hashes within a cell, and reads the input columns with no copy. The fuzzy skin proc goes from 23.5 to 14.8 ns for each point.
- Writes and parses the decimal text of big integers in steps of 19 digits. The Tcl 8.6.16 suite goes from 26 s to 4 s.
- Fixes the arena growth of `lindex` with an integer index.
- Replaces the arena with a heap and a conservative mark-and-sweep collector. A long loop holds a flat memory size. A value from `eval` is valid until the next call into the interpreter. Adds `Interp.hold`, `release`, `addRoot`, `removeRoot`, `collect`, the field `gc_on`, and the runner flags `--gc`, `--gc-stress`, and `--report`.
- Starts a collection only at a safe point, and makes a host call with no `enterHost` run with no collection.
- Reclaims memory in the WebAssembly build with precise roots at bytecode safe points. Adds `ztcl_set_gc_stress`, `tools/wasm-mem.mjs`, and `tools/gc-fuzz.py`.
- Adds tier 1 of a JIT compiler on x86-64 Linux, off by default: the build option `-Djit`, `Interp.enableJit`, and the runner flags `--jit`, `--jit-threshold`, and `--jit-stats`. Adds `tools/jit-diff.sh`, `tools/jit-perf.sh`, `tools/jit-asm-golden.sh`, the scripts of `tests/jit/`, and `suite.sh -j`.
- Moves each bytecode handler to a function that the interpreter and the JIT share.
- Fixes a use after free in `compact` for a string in `tcl_precision`. `compact` now returns `error.InterpBusy` for an interpreter with TclOO objects and ends each `hold`.
- Fixes variable traces and `vwait` on an `upvar` link to an array element.
- Fixes an overflow of `%` on the smallest integer and an underflow in the regexp match of a sequence.
- Adds `tools/suite.sh -a`, a scope for each of the 152 test files of Tcl 8.6.16, and `docs/dev/compatibility.md`. A test that did not run counts as blocked.
- Adds `tcl::mathop`, `tcl::mathfunc`, `tcl::prefix`, `trace`, `case`, `unknown`, `namespace path`, `namespace unknown`, `namespace forget`, ensemble options, array searches, `upvar` to an array element, `tcl_precision`, `binary` uuencode, the `subst` options, and the `-during` option of `try`.
- Makes the `string` commands and glob patterns work on characters.
- Adds `coroutine`, `yield`, `yieldto`, and `tailcall`. The stack switch exists for x86-64 Linux, arm64 macOS, and x86-64 Windows.
- Replaces the regular expression engine: ARE, ERE, BRE, and literal syntax, lookahead, and the leftmost-longest match in linear time.
- Adds the `%n$` forms of `scan` and `format`.
- Adds the optional capabilities `package` and `interp`, off by default.
- Adds the optional capabilities `clock`, `channels`, and `file`. `clock` uses a host callback. `file` and channels stay inside one root folder.
- Adds the optional event loop: `after`, `vwait`, `update`, `fileevent`, `interp bgerror`, and non-blocking channels. The time comes from a host callback.
- Adds the optional capability `socket` with a network policy from the embedder: `loopback` (the default), an allowlist of hosts, address ranges, and ports, or `any`.
- Adds TclOO: `oo::class`, `oo::object`, `oo::define`, `oo::objdefine`, `oo::copy`, `my`, `self`, `next`, `nextto`, mixins, filters, forwards, and `info object` and `info class`.
- Adds `encoding` to the channel capability, for the encodings with no table.
- Adds the optional capability `exec`: `exec`, `pid`, and command pipelines, with a program list, a time limit, and a fixed environment from the embedder. `exec` is not sandboxed.
- Adds `timerate` to the `clock` capability.
- Fixes `format`: the `h` size, `%#x` and `%#b` of zero, `%#e`, `%#f`, and `%#g`, a `*` width with `%n$`, zero padding of strings, and widths in characters.
- Accepts the options of `interp create` in any place.
- Adds `time` to the `clock` capability, and the runner option `--tclsh` for the child processes of the Tcl tests.
- Adds a test-only suite runner with commands that call real ztcl code.
- Sets the error codes of Tcl for arithmetic, argument counts, list syntax, and lookups.
- Fixes the eval after a memory error. A top-level eval that starts above the memory limit runs a collection first, and runs with only the hard cap while the live data stays above the limit.
- Adds channels, the event loop on sockets, and `socket` for x86-64 Windows. A file open gives an error there until the root folder jail is ported.
- Adds channels, the event loop on sockets, and `socket` for x86-64 Windows.
- Adds `file` and file channels for x86-64 Windows, with a root folder jail that walks each path and gives an error for each reparse point.
