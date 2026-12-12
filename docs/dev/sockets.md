# The socket types (#1298)

This note sets the API of the socket types other than TCP: UDP, Unix
domain, ICMP, raw IP, and packet sockets. Each stage of #1298 follows it.

## One command for each type

`socket` stays the command of Tcl, for TCP only, with no new option. A
script for tclsh gets the same `socket`, and an error of `socket` stays
the error of Tcl.

The other types come from one new command, `ztcl::socket TYPE ?options?
?host port?`. TYPE is `udp` first, then `unix`, `icmp`, `raw`, and
`packet` in their stages. The result is a channel, so `read`, `puts`,
`fileevent`, `fconfigure`, and `close` work on it as on each channel.

`socket -type udp` was the other choice. It is not taken: an option of
`socket` that tclsh does not have would make `socket` a command of ztcl
in place of the command of Tcl, and its usage message and its option
errors would differ from Tcl.

## A datagram channel

- One read of the system takes one datagram. The buffer of the channel
  can hold more than one datagram, as in the `udp` package of Tcl, so a
  script that wants each datagram alone reads it in a `fileevent`
  handler with `read`.
- `fconfigure $s -peer` gives `{address port}` of the sender of the last
  datagram that the channel took.
- One `flush` sends one datagram: the bytes of the buffer, to the
  address of `-remote`. With `-buffering none`, each `puts` is one
  datagram. A channel of `ztcl::socket udp HOST PORT` is connected: it
  sends to HOST and PORT, and the system drops datagrams from each other
  address.
- A datagram of more than 65,507 bytes is an error (`EMSGSIZE`), and a
  received datagram is at most 65,535 bytes.

## Options

The names are those of the `udp` package of Tcl (tcludp), so that the
package of ztcl is a thin layer.

| Option | Meaning |
|---|---|
| `-remote {host port}` | The address of the next send. The host goes through the network policy. |
| `-peer` | Read only: the sender of the last datagram. |
| `-myport` | Read only: the local port. |
| `-broadcast 0\|1` | Allows a send to a broadcast address. |
| `-ttl N` | The TTL (hop limit) of unicast and multicast sends. |
| `-mcastadd group` or `{group interface}` | Joins a multicast group. |
| `-mcastdrop group` or `{group interface}` | Leaves a group. |
| `-mcastgroups` | Read only: the joined groups. |
| `-mcastloop 0\|1` | Whether the sends to a group come back to this host. |
| `-mcastif address` | The interface of the multicast sends. |

## The sandbox

- The command needs the `socket` capability; with it off,
  `ztcl::socket` does not exist. A child never has it unless its parent
  has it.
- The network policy of `socket` holds for each datagram: the address of
  `-remote` and of the connect, the address of `-myaddr`, and the sender
  of each received datagram. A datagram from an address that the policy
  refuses is dropped, and `fconfigure -dropped` counts it.
- A join needs a group that the policy allows by address: the default
  policy (`loopback`) allows no group, and `allow=239.0.0.0/8` allows
  the groups of the local scope.
- Fixed limits: 64 datagram sockets in an interpreter, 20 groups for a
  socket.
- Raw and packet sockets get their own capability, `rawsocket`, in
  their stages: the address policy cannot hold a socket that forges its
  source address.

## The `udp` package

`package require udp` gives the commands of tcludp on top of
`ztcl::socket udp`: `udp_open ?port? ?reuse? ?ipv6?`, `udp_conf sock
host port` and `udp_conf sock option ?value?`, and `udp_peek sock
?size?`. It needs the `socket` capability.
