# Module `ztcl::socket`

`ztcl::socket` opens the socket types that `socket` of Tcl does not have. `socket` stays the command of Tcl, for TCP. This release has UDP: datagrams to and from an address, broadcast, and multicast, on IPv4 and IPv6. The plan of the other types is below.

```tcl
# A receiver on a free port of the loopback address.
set rx [ztcl::socket udp]
fconfigure $rx -translation binary
set port [fconfigure $rx -myport]

# A sender connected to it. Each flush is one datagram.
set tx [ztcl::socket udp 127.0.0.1 $port]
fconfigure $tx -translation binary -buffering none
puts -nonewline $tx hello

puts [read $rx 5]                ;# hello
puts [fconfigure $rx -peer]      ;# 127.0.0.1 and the port of tx
```

The command exists with the capability `socket`, the capability of `socket` (`--allow socket` of the `ztcl` program). A child interp has it only when its parent has it. The WebAssembly builds have none of it.

## A datagram channel

- One read of the system takes one datagram. The buffer of the channel can hold more than one datagram, so a script that wants each datagram alone reads it in a `fileevent` handler with `read`.
- `fconfigure CHAN -peer` gives the address and the port of the sender of the last datagram.
- One `flush` sends the output buffer as one datagram, to the address of `-remote`. With `-buffering none`, each `puts` is one datagram. With `-buffering full` the buffer waits for `flush` or `close`, so a datagram is never cut at `-buffersize`.
- `ztcl::socket udp HOST PORT` gives a connected socket: it sends to HOST and PORT, and the system drops each datagram from another address.
- A datagram of no bytes is not the end of the data: a read waits for the next datagram.

## Options

The options of a UDP channel have the names of the `udp` package of Tcl (tcludp). An option of UDP is not abbreviated.

| Option | Description |
|---|---|
| `-remote {host port}` | The address of the next send. The host goes through the network policy. |
| `-peer` | Read only: the sender of the last datagram, as `{address port}`. |
| `-myport` | Read only: the local port. |
| `-family` | Read only: `inet` or `inet6`. |
| `-dropped` | Read only: the count of datagrams that the policy refused. |
| `-broadcast 0\|1` | Allows a send to a broadcast address. |
| `-ttl N` | The TTL (hop limit) of unicast and multicast sends, 0 to 255. |
| `-mcastadd GROUP` or `{GROUP IFACE}` | Joins a multicast group: on the interface of the IPv4 address IFACE, or of the index IFACE for IPv6. |
| `-mcastdrop GROUP` or `{GROUP IFACE}` | Leaves a group. |
| `-mcastgroups` | Read only: the joined groups. |
| `-mcastloop 0\|1` | Whether the sends to a group come back to this host. |
| `-mcastif IFACE` | The interface of the multicast sends. |

## The sandbox

The network policy of `socket` holds for each datagram: the local address of `-myaddr`, HOST, each address of `-remote`, and the sender of each datagram that the channel reads. A read drops a datagram from an address that the policy refuses, and `-dropped` counts it. A join of a multicast group needs a group that the policy allows by address. The default policy, `loopback`, allows no group; `--net allow=239.255.0.0/16,127.0.0.1` allows the groups of the local scope and the loopback address.

With no `-myaddr`, the socket binds the loopback address under the `loopback` policy, and each address under another policy, where the check of each sender holds.

The limits are fixed: 64 UDP sockets in an interpreter, 20 groups for a socket, and 65,507 bytes in a datagram that a script sends (`POSIX EMSGSIZE`). A read takes at most 65,535 bytes.

## The package `udp`

`package require udp` gives the commands of tcludp, so a script for tclsh with tcludp runs:

| Command | Description |
|---|---|
| `udp_open ?PORT? ?reuse? ?ipv6?` | `ztcl::socket udp -myport PORT`, with `-reuseaddr 1` and `-family inet6` for the words `reuse` and `ipv6`. |
| `udp_conf CHAN HOST PORT` | Sets `-remote`. |
| `udp_conf CHAN OPTION` | Gives an option. |
| `udp_conf CHAN OPTION VALUE ...` | Sets options. After `-mcastadd` or `-mcastdrop` it gives the joined groups. |

`udp_peek` is not offered. The package needs the capability `socket`.

## Platforms

UDP works on Linux, macOS, and Windows. On Windows, a reset of an earlier send to a closed port is no datagram, and a datagram larger than the room of the read is cut.

## The plan of the other types (ztcl#1298)

| Stage | Type | Capability |
|---|---|---|
| 1 | UDP, with broadcast and multicast | `socket` |
| 2 | Unix domain sockets: stream, datagram, and seqpacket | `socket`, under the root folder as files are |
| 3 | ICMP with no privilege (the ping sockets of Linux and macOS) | `socket` |
| 4 | Raw IP sockets | `rawsocket`, off by default |
| 5 | Packet sockets of the link layer | `rawsocket` |

A raw or packet socket can forge a source address and read the traffic of other programs, so the address policy cannot hold it: it gets its own capability, which is not sandboxed.

## Commands

Each command links to its page in the command reference, with each option, the errors, and the examples.

[//]: # (commands ztcl::socket)
[//]: # (end commands)
