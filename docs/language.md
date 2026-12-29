# Coming from tclsh

This page is for a reader who knows Tcl: what ztcl has, what it does not have, and how it differs from tclsh. To learn Tcl from the start, read [Learn Tcl](learn/01-read-a-command.md).

ztcl follows the 12 language rules of Tcl and the core commands of Tcl 8.6: lists, strings, dicts, arrays, `expr`, `format`, `scan`, `binary`, `regexp`, namespaces, `try`, `apply`, `lmap`, `upvar`, `uplevel`, coroutines, and TclOO. It passes 41,052 of the 41,328 tests of the Tcl 8.6.16 suite that apply to it (99.3 %), and 47,737 of the 48,314 tests of the Tcl 9.1.0 suite that apply to it (98.8 %). The status of each command below comes from its test file. [Compatibility](compatibility.md) has the counts of all 152 files.

## Commands

The counts are pass / fail / skip for the test file of the command.

| Command | Tests | Notes |
|---|---|---|
| `append` | 42 / 3 / 0 |  |
| `apply` | 33 / 5 / 4 |  |
| `array` | no own test file |  |
| `binary` | 602 / 36 / 79 |  |
| `break` | no own test file |  |
| `catch` | no own test file |  |
| `concat` | 9 / 0 / 0 |  |
| `continue` | no own test file |  |
| `dict` | 311 / 29 / 2 | Has a hash table from 16 keys. |
| `error` | 300 / 9 / 8 |  |
| `eval` | 11 / 1 / 0 |  |
| `expr` | 14122 / 14 / 49 | Big integers up to 2^20 bits. Adds `clamp`, `lerp`, `noise2`, and `noise3`. |
| `for` | 60 / 4 / 24 |  |
| `foreach` | 41 / 2 / 0 |  |
| `format` | 255 / 2 / 9 |  |
| `global` | no own test file |  |
| `if` | 73 / 0 / 0 |  |
| `incr` | 62 / 4 / 0 |  |
| `info` | 97 / 161 / 5 | No `info class` or `info object`. |
| `join` | 10 / 0 / 0 |  |
| `lappend` | no own test file |  |
| `lassign` | no own test file |  |
| `lindex` | 44 / 2 / 37 |  |
| `linsert` | 28 / 0 / 0 |  |
| `list` | 77 / 1 / 0 |  |
| `llength` | 6 / 0 / 0 |  |
| `lmap` | 62 / 4 / 0 |  |
| `lrange` | 32 / 0 / 2 |  |
| `lrepeat` | no own test file |  |
| `lreplace` | 1787 / 0 / 0 |  |
| `lreverse` | no own test file |  |
| `lsearch` | 111 / 7 / 0 |  |
| `lset` | 0 / 0 / 89 | These tests need `testevalex`. The suite runner has a stand-in. |
| `lsort` | no own test file |  |
| `namespace` | 233 / 77 / 3 | Has `path`, `unknown`, `forget`, and `ensemble configure`. |
| `noise3` | no own test file | A ztcl addition. |
| `proc` | 26 / 3 / 9 |  |
| `puts` | no own test file | Writes to the embedder callback. |
| `regexp` | 239 / 1 / 4 | Longest match, lookahead, and the ARE, ERE, and BRE syntaxes. |
| `regsub` | no own test file | Uses the matcher of `regexp`. |
| `rename` | 10 / 1 / 8 |  |
| `return` | no own test file |  |
| `scan` | 162 / 18 / 1 |  |
| `set` | 61 / 2 / 1 |  |
| `split` | 16 / 1 / 0 |  |
| `string` | 618 / 6 / 10 | Works on characters. Unicode classes and case maps are a small model. |
| `subst` | no own test file |  |
| `switch` | 106 / 7 / 0 |  |
| `throw` | no own test file |  |
| `tcl::mathop`, `tcl::mathfunc` | see `mathop` in Compatibility | Each operator and math function is a command. |
| `tcl::prefix` | see `string` | |
| `trace` | see `trace` in Compatibility | Variable, command, and execution traces. |
| `case` | see `case` in Compatibility | |
| `oo::class`, `oo::object`, `oo::define`, `oo::objdefine`, `oo::copy` | 214 / 74 / 17 (`oo.test`), 50 / 7 / 5 (`ooNext2.test`) | TclOO: methods, constructors, destructors, `my`, `self`, `next`, `nextto`, mixins, filters, forwards, `info object`, and `info class`. No slot objects (`oo::Slot`). |
| `try` | no own test file |  |
| `unset` | no own test file |  |
| `uplevel` | 49 / 8 / 0 |  |
| `upvar` | 43 / 14 / 8 |  |
| `variable` | no own test file |  |
| `while` | 45 / 1 / 0 |  |

`parse.test` measures the parser: 84 / 6 / 181.

## Embedder commands

`point proc` exists only after `point.install`. See [Embed in Zig](embedding.md#point-procs).

## Intentionally absent

In the default interpreter, `open`, `socket`, `exec`, `file`, `source`, `cd`, `glob`, `after`, `vwait`, and `update` do not exist. `clock` exists unless the embedder turns it off. `load` and `exit` do not exist in the library. C extensions and Tk are out of scope.

## Optional commands

`package`, `interp`, `clock`, `channels`, `file`, `event`, `socket`, and `exec` are capabilities. The default interpreter has only `clock`. An embedder turns the others on with `Interp.allow`, and the `ztcl` program with `--allow package,interp,channels,file,event,socket,exec --root DIR`. `Interp.deny` and `ztcl --deny clock` turn `clock` off. A child interpreter has at most the capabilities of its parent. A safe child has the event loop of its parent, and the commands of the safe interpreter of Tcl, visible and hidden (`interp invokehidden`, `interp expose`), each one only when its parent has the capability of the command. With `interp create -safe -strict`, or `Interp.safe_strict` from the embedder, each command of a capability is hidden. With `--allow channels`, the `ztcl` program makes `stdin`, `stdout`, and `stderr` channels on the descriptors 0, 1, and 2, as tclsh does. Without that capability, `puts` writes to the output callback of the embedder.

`clock` reads the time and the zone data only through `Interp.hosts.clock`, a callback of the embedder. Named zones are TZif data from that callback. On Windows the `ztcl` program and libztcl give the IANA data of the build (tzdata 2026f in `src/tzdata/`), after a file of the folder of `TZDIR`. `-Dtzdata=false` leaves it out. A time more than 2^62 seconds from 1970 has no date: `clock` gives an error for it. Tcl 8.6 gives a date for most of these times.

The local zone follows tclsh:

- With no `-timezone`, the zone is the one of `env(TCL_TZ)`, then of `env(TZ)`, and else the zone of the system. The embedder gives the zone of the system; the `ztcl` program reads `/etc/localtime` on Linux and macOS, and on Windows the zone of its zone setting (the IANA name of the key from the ICU of Windows, or the rule of the setting), and `ztcl-host.wasm` gets the zone of its browser from the page ([WebAssembly](webassembly.md)). With no zone of the system, the local zone is UTC.
- `-timezone :localtime` is the zone of `env(TZ)`, or the zone of the system with no `TZ`. `%Z` gives its offset, such as `-0500`, as tclsh gives through the C library.
- A value of `TCL_TZ` or `TZ` that names no zone gives `:localtime`.
- A zone name with no colon, such as `Europe/Paris`, names a zone when it is no POSIX rule.

`file` and the channel commands exist on Linux, arm64 macOS, and x86-64 Windows and stay inside one root folder from the embedder. On macOS, a process outside the sandbox with write access to the root can move a folder out of the root after an open has walked into it, and the next name of that open then resolves in the moved folder. A script sees that folder as `/`. On Linux and macOS, `/dev/null` in the root folder is the null device of the host, as in Tcl: it reads nothing and keeps nothing. No other name of `/dev` is there. Each open uses `openat2` with `RESOLVE_BENEATH` and `RESOLVE_NO_SYMLINKS`, so `..` and symlinks cannot leave it. On Windows, each open walks the path one name at a time with `NtCreateFile`. A reparse point, a stream name, a device name, an NTFS metafile name, or an 8.3 alias is an error, and the final path of each open must be below the root. A file that a cloud service keeps as a placeholder is a reparse point, so it is an error too. A process outside the sandbox with write access to the root can move a folder out of the root right after `file mkdir`, `file delete`, or `file rename` has checked its parent, and that operation then acts in the moved folder. In the root folder `file link` is an error. In host mode on Windows, `file link` makes a junction to a folder and a hard link or a symbolic link to a file, `file readlink` gives the target of a junction, and `file attributes` gives the flags of Windows, as tclsh does there.

`event` is the event loop: `after`, `vwait`, `update`, `fileevent`, `interp bgerror`, and the default handler `::tcl::Bgerror`. The time comes only from `Interp.hosts.event`, a callback of the embedder. One loop serves an interpreter and its children. `clock` also adds the command `time`.

`socket` makes TCP channels on Linux and x86-64 Windows. It needs the channel capability. The embedder sets a network policy in `Interp.hosts.net`, and the `ztcl` program with `--net`:

| Policy | What it allows |
|---|---|
| `loopback` | 127.0.0.0/8 and ::1. This is the default. |
| `allow=LIST` | The rules of the list. A rule is a host name, an address, or an address range such as `10.0.0.0/8` or `[2001:db8::]/32`, with an optional `:port` or `:port-port`. An address rule that starts with `in:`, such as `in:192.168.0.0/16:8087`, only takes connections to a server of the script, and a rule `dns:NAME` only allows a lookup of the name: see below. |
| `any` | Each address. |

The command has the options of Tcl: `-server`, `-myaddr`, `-myport`, `-async`, and `fconfigure` with `-sockname`, `-peername`, and `-error`. The policy check runs on each address that a name gives, on the address of the connection after the connect, and on each peer that a server accepts. A server closes a peer that fails the check.

A rule of `in:` lets the devices of a range connect to a server of the script, and allows nothing else: a server may listen on an address of the range and its port, and may take a peer of the range. The script cannot connect to an address of the range, and a DNS answer in the range is refused as before, so the rule does not turn off the guard against DNS rebinding. `allow=api.example.com,in:192.168.0.0/16:8087` serves a page on port 8087 to the phones of a home network, and the HTTP client of the script reaches only `api.example.com`. A rule of `in:` names an address or a range, not a host. It allows less than the same rule without the prefix.

A rule of `dns:` lets [`ztcl::dns resolve`](modules/dns.md) ask for the addresses of a name. It allows no connection, no server, no datagram, and no lookup of `socket`. The forms are `dns:NAME`, `dns:*.SUFFIX` for each name below SUFFIX, and `dns:*` for each name. A rule of `dns:` has no port and names no address. Case and a dot at the end of a name do not count. An address that a lookup gives does not go into the policy, so the script connects to it only when another rule allows that. A script can send data out in the names of its lookups, so `dns:*` and `dns:*.SUFFIX` give a script with secrets a way out: name each host where you can. `dns:53` and `dns:80-90` are the host `dns` with a port, so a rule of `dns:` cannot name a host that has only digits and hyphens.

With no `-myaddr`, a server with the `loopback` policy listens on both loopback addresses. A child interpreter has the policy of its parent.

A host name resolves in two steps. First come an address literal, the name `localhost`, and the hosts file of the system. Another name goes to the resolver: on Windows the resolver of the system (`GetAddrInfoExW`, with the servers and suffixes of each adapter, the rules of a VPN, LLMNR, and mDNS); on macOS and iOS the resolver of the system (`getaddrinfo` of libSystem on a helper thread, with the split DNS of a VPN, mDNS for `.local`, and the cache of mDNSResponder); on Linux the DNS client of ztcl (`src/dns.zig`): an A and an AAAA query over UDP, with a CNAME chain of at most 8 steps and at most 32 addresses. A system resolver gives what it gives each program of the machine: on a Mac with no IPv6 address of its own, `getaddrinfo` gives no IPv6 address, and `dscacheutil -q host` still lists the AAAA records. For a `.local` name on macOS and iOS a second lookup asks for IPv4 alone, and the first answer with an address wins: the system answers the IPv4 address of a host of the local network at once, and waits 5 seconds for an IPv6 answer that a host with no IPv6 never sends. The policy first sets whether the name may leave the machine:

| Policy | DNS query |
|---|---|
| `loopback` | None. Another name gives `couldn't open socket: the network policy loopback allows no DNS lookup of "NAME"` (`ZTCL NET DENIED`). |
| `allow=LIST` | Only for a name that matches a host rule of the list with its port, so a script cannot send data out in the names of its queries. An answer for such a name cannot point at a local address (loopback, private, link-local with 169.254.169.254, unspecified, or multicast) unless an address rule of the list names it. This stops DNS rebinding. |
| `any` | Each name. |

The servers of the client are the `nameserver` lines of `/etc/resolv.conf` (the first 3). The client also takes these lines of the file as glibc does: `search` (or `domain`, the last of the two) gives at most 6 names that the client adds to a name; `options ndots:N` (default 1) sets how many dots a name needs to be tried by itself first, and a name with fewer dots gets the search names first and is tried by itself last; a name that ends with a dot gets no search name; `options timeout:N` and `options attempts:N` set the wait for one answer (default 2 s here, at most 30) and the tries of each server (default 2, at most 5); `options rotate` starts each lookup at the next server; and `options edns0` adds an OPT record (RFC 6891) to each query over UDP, which lets a server answer up to 1232 bytes, and a server that answers FORMERR to the record gets the query again with none. A missing name, a name with no address, and failed servers go to the next candidate, and a time out ends the lookup. Under `allow`, only a candidate that matches a host rule goes out in a query, and the addresses pass the policy with the name of their answer. The variables `LOCALDOMAIN` and `RES_OPTIONS` and the domain of the host name do not count. The embedder can set its own list in `Interp.hosts.dns_servers` (then Windows, macOS, and iOS use the client too, with no search names), and the longest time of a lookup in `Interp.hosts.dns_timeout_ms` (5 s). A name with no record on the servers gives `host is unreachable (Name or service not known)`, and no answer in the time gives `the DNS lookup of "NAME" timed out` (`POSIX ETIMEDOUT`). A truncated answer (the TC bit) goes again over TCP, and an answer of SERVFAIL or REFUSED passes the query to the next server at once. A name with a byte other than an ASCII letter, a digit, a hyphen, an underscore, or a dot gives `couldn't open socket: bad host name "NAME": a name has letters, digits, hyphens, underscores, and dots` and goes to no resolver; an international name needs its ASCII form (`xn--`). The client keeps its answers in a cache of the root interpreter: at most 64 names, each for the least TTL of its records (at most 1 hour), and a missing name or a name with no address for 10 s. A time out is not kept. Each use of a cached answer goes through the policy check again, and a policy that allows other search names has its own entries. Each interpreter of a thread has its own cache. The resolvers of the systems of Windows, macOS, and iOS have caches of their own. `socket -async` makes the checks of the policy in the call, and the lookup runs on a helper thread on Linux, macOS, and iOS: the call returns the channel at once, `fconfigure -connecting` gives 1 until the connect ends, and a failed lookup is the error of the channel (`fconfigure -error` gives `connection timed out`, `host is unreachable`, or `permission denied` for an answer that the policy refuses), after which the channel is writable. At most 16 lookups run at once; past that, and on Windows, `-async` waits for the lookup in the call. A name below `local`, such as `printer.local`, goes to mDNS (RFC 6762) and gets no search name: the client sends a one-shot A and AAAA query from a port other than 5353 to the group 224.0.0.251, port 5353, with a hop limit of 255, and takes the answer of each responder of the link to the port of the query, with the id and the question of the query. The query goes again after 1 s. With no answer in 2 s the name has no responder, and the error is the one of a missing name. mDNS has no server to trust, and any machine of the link can answer, so the policy check of each address after the lookup is the guard: the policy must allow the lookup of the name (a host rule such as `allow=printer.local`) and the address of the answer. Windows, macOS, and iOS give `.local` to the resolver of the system, which has its own mDNS. Not yet: the order of `nsswitch.conf` and `gai.conf`. On Linux the client does not use the resolver of the system, so the NSS modules of Linux do not apply; a name in the hosts file works.

`exec` adds `exec`, `pid`, and command pipelines (`open "|cmd"`) on Linux, arm64 macOS, and Windows: see [Run programs](processes.md). **`exec` is not sandboxed.** A process is outside the root folder and outside the compute, memory, and nesting limits, so a script with `exec` has the full power of the user that runs the embedder. `file` does not turn it on. Each program runs directly from its argument list, with no shell. The embedder sets `Interp.hosts.exec`: a list of allowed programs, a time limit after which the process group is killed, and the whole environment of each program. A background process ends when the interpreter ends. A program name with a `/` names a file below the root folder first. On Windows, a bare name goes through the `PATH` and `PATHEXT` of the environment of `hosts.exec`, a `.bat` or `.cmd` file is an error (run `cmd.exe /c` and list `cmd.exe`), each pipeline is a Job Object, and a program often needs `SystemRoot` in that environment.

`linux` adds `ztcl::linux::dbus call`, `ztcl::linux::settings read`, and `ztcl::linux::screenshot` on Linux: calls on the D-Bus session bus and the system bus, and the Settings and Screenshot portals of the desktop, with no library of the host. A call reaches each service of the bus, so an embedder gives `linux` only to a script that it trusts with them. See [`ztcl::linux`](modules/linux.md).

`service` adds `ztcl::service notify` and `ztcl::service watchdog`: messages of a service to systemd, such as `READY=1`, on the one socket that systemd gave to the process. See [`ztcl::service`](modules/service.md).

`coroutine`, `yield`, `yieldto`, and `tailcall` are core commands. `coroutine` needs a stack switch, which exists for Linux and macOS on x86-64 and arm64, and for x86-64 Windows. On other targets, including WebAssembly, it gives an error.

## Differences from Tcl

- A big integer has at most 2^20 bits.
- A double prints with the shortest digits that read back to the same double, also a power of 2. tclsh 8.6.16 prints other digits for 516 of the 2,098 powers of 2, and more than 200 of these texts read back to another double: `2.0**-1019` gives `1.780059086805761e-307` there and `1.7800590868057611e-307` in ztcl.
- The last digit of a trigonometric function can differ from tclsh, which takes these functions from the math library of the system. The error is below one unit of the last place.
- `rand()` takes its seed from the entropy of the host, as tclsh takes one from the clock. `ztcl --seed N` fixes the seed, for tests.
- `tcl_platform` has the same fixed values on all platforms.
- `info commands` and `array names` have a fixed order.
- Some errors of core commands still have the error code `NONE`. Arithmetic errors, wrong argument counts, list syntax, and lookups have the codes of Tcl.
- Unicode classes and case maps use a small model of the Unicode tables.
- `Interp.compact` drops traces.
- With a root folder (`--root DIR`), `open` drops the mode bits above 0777: set-user-ID, set-group-ID, and sticky. In host mode it keeps them, as in Tcl.
- At level 8.6, `lappend v x` in a script that `eval`, `uplevel`, or a variable gives to a proc runs no read trace of `v`. tclsh 8.6 runs the trace there, and tclsh 9.1 does not.
- `clock scan` with no format, at 9.1: a number of hours, minutes, or seconds moves the time after the weekday, also into another day. So `{Mon -1 min}` is the Sunday before, at 23:59. tclsh 9.1 gives an error there, and with `-gmt 1` it looks for the weekday a second time. A date too large for a wide integer is an error, where tclsh gives a wrong date.
- `clock` keeps the summer time of a zone in all years to come. tclsh 9.1 drops it in years far away, such as 4000.
- A call of an alias with a wrong number of arguments names the alias in its error, because the script called that name. After `interp alias {} p1 {} set v0`, the error of `p1 a b` starts with `wrong # args: should be "p1`. tclsh names the target `set` there.
- An unknown command in a child interpreter whose `set` is hidden gives `invalid command name "nope"`. In tclsh, the script of `unknown` needs `set` itself, so it calls itself until the error `too many nested evaluations (infinite loop?)`.
- `-errorstack` names the command that failed with its words, such as `INNER {error x}`. tclsh names an instruction of its bytecode there, such as `INNER {returnImm x {}}`. A script that `eval` or `uplevel` runs inside a `catch` adds one "CALL" or "UP", where tclsh can add two.
- `catch {error x INFO}` gives an empty `-errorstack` when the error leaves no frame. tclsh gives the stack of an older error there.
- `return -level 0 -zz 1 a; break` gives the options of `break` alone. In tclsh, `-zz 1` of the older command stays.
- `lsearch -subindices` with `end` in `-index` gives the position in the inner list. With `-bisect`, tclsh counts `end` from the length of the outer list there.
- `dict update` in a proc keeps the text of a dict that it does not change. tclsh writes the dict anew there, so a key that comes twice goes.
- A value from `eval` in Zig is valid until the next call into the interpreter. `Interp.hold` keeps it longer.

## Tcl 9

ztcl follows Tcl 9.1 by default, for the parts that [Tcl 9.1 and Tcl 8.6](tcl91.md) lists: the new list commands, strict encodings, decimal numbers with a leading zero, and variable lookup in namespaces. With `--tcl 8.6` it follows Tcl 8.6. That page also lists the parts of 9.1 that are not done. [The Tcl 9 notes](dev/tcl9.md) have the method and the probes.
