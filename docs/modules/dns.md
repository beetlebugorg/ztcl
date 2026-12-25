# Module `ztcl::dns`

`ztcl::dns resolve` gives the addresses of a host name and opens no connection. A server program can check that a name points at its own machine, or show the address of a name, with no program of the system.

```tcl
package require ztcl::dns

proc found {name result} {
    lassign $result state value
    puts "$name: $state $value"
    set ::done 1
}
ztcl::dns resolve -type A -timeout 3000 -command found wall.example.net
vwait ::done
```

Load the module with `package require ztcl::dns`. It needs the capability `socket`, and the policy must allow the lookup of the name:

```sh
ztcl --allow socket,event --net allow=dns:wall.example.net script.tcl
```

A child interp can load the module only when it has the capability, and it has the policy of its parent.

## `ztcl::dns resolve ?-type A|AAAA? ?-timeout MS? ?-command PREFIX? NAME`

| Option | Description |
|---|---|
| `-type A\|AAAA` | Gives only the IPv4 addresses (`A`) or only the IPv6 addresses (`AAAA`). With no `-type`, the result has both. |
| `-timeout MS` | The longest time of the lookup in milliseconds, 1 or more. The time of the embedder is the default and the maximum: 5,000 in the `ztcl` program. |
| `-command PREFIX` | Returns an empty string at once. The event loop then runs PREFIX with two more words, NAME and RESULT. |

With `-command`, RESULT is the list `ok LIST` with the addresses, or `error TEXT`. The script always runs from the event loop, never inside the call. It needs the capability `event`. An error of the script is a background error. When the interpreter ends first, the script does not run.

With no `-command`, the command gives the list of the addresses, or an error. In a coroutine it yields until the result is there. Outside a coroutine it runs the event loop, as `vwait` does, so other events run while it waits. With no event loop it blocks.

A bad argument and a name that the policy does not allow are errors of the call in both forms.

## The lookup

NAME can be an address or `localhost`. Both need no rule and no query. For another name the hosts file comes first, then the resolver of `socket`: the DNS client of ztcl on Linux, and the resolver of the system on macOS and Windows. The section on `socket` in [Language](../language.md) has the search list, `ndots`, and the names below `.local`. A name with a dot at its end gets no search name.

A lookup does not use the cache of `socket`, and it puts no answer there.

At most 16 lookups run at once on helper threads, and those of `socket -async` count too. The next ones wait in a queue, and no call blocks. The time of `-timeout` begins when the lookup runs.

A child interpreter has 16 of its own, together with all of its children. So a child with many slow names holds up no other interpreter. All interpreters of a process have 128 at once. When these are in use, a free thread goes to the interpreter with the fewest running lookups.

At most 64 lookups of an interpreter wait at once, with `-command`, in a coroutine, or in the event loop of a call with neither. One more is an error at once.

## The network policy

| Policy | Lookup |
|---|---|
| `loopback` | Only an address and `localhost`. |
| `allow=LIST` | A name that a host rule of the list matches, whatever the port of the rule, and a name that a rule of `dns:` matches. |
| `any` | Each name. |

The rules `dns:NAME`, `dns:*.SUFFIX`, and `dns:*` allow the lookup and no connection. `dns:53` and `dns:80-90` are the host `dns` with a port, so a rule of `dns:` cannot name a host that has only digits and hyphens. The check runs before a query goes out, and it runs on each name that the search list makes. So `wall` works on Linux with the rule `dns:wall.example.net` and the search name `example.net`. The resolvers of macOS and Windows add search names that ztcl does not see. Under `allow` they get NAME with a dot at its end, so they add none: use the full name there.

The result can have an address of the local network. `socket` does not trust it: a connection needs a rule of its own.

> [!WARNING]
> Each lookup sends its name to a name server. With `dns:*`, `dns:*.SUFFIX`, or `any`, a script can send data out in the names that it asks for.
>
> A name below `.local` goes to the local network with mDNS. So `dns:*` and `dns:*.local` let a script ask the devices of that network for their names and addresses.

## Errors

| `-errorcode` | Description |
|---|---|
| `ZTCL NET DENIED` | No rule of the policy matches the name. No query went out. |
| `ZTCL LIMIT LOOKUPS` | The interpreter has 64 lookups that wait. |
| `POSIX EINVAL {invalid argument}` | The name has a byte other than a letter, a digit, a hyphen, an underscore, or a dot. |
| `POSIX ENOENT {host is unknown}` | The name does not exist. |
| `ZTCL DNS NODATA` | The name has no address, or none of the type. |
| `POSIX ETIMEDOUT {connection timed out}` | No answer came in the time. |
| `POSIX EHOSTUNREACH {host is unreachable}` | No name server gave an answer. |

## Platforms

Linux, macOS, and x86-64 Windows. The WebAssembly builds do not have the module. The records TXT, MX, and SRV are not in this version.

## Commands

Each command links to its page in the command reference, with each option, the errors, and the examples.

[//]: # (commands ztcl::dns)

[//]: # (end commands)
