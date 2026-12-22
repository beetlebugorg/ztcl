# `src/vm`: the parts of a virtual machine

This folder has the devices, the network, and the boot code for `ztcl::vm`, the command that starts small Linux guests. The hypervisor of the system runs the CPU of the guest. The code here is what the guest sees around the CPU: a console, disks, a network card, and shared folders.

The bytecode of Tcl is not here. It is in `../vm.zig`.

The command and the monitors are one level up:

| File | What it does |
|---|---|
| `../microvm.zig` | The command `ztcl::vm`, with one part for each system |
| `../kvm.zig` | The monitor on Linux |
| `../whp.zig` | The monitor on Windows |
| `../vz.zig` | The calls of the framework of macOS, which has its own devices |
| `../vmagent.zig` | `exec` and `mount`, through a small agent in the guest |
| `../vmimage.zig`, `../vmstore.zig` | The signed images and their store |

## How it works

The path of a web request from a guest on Linux with `-net nat`:

1. The guest puts an Ethernet frame in a ring in its memory and writes to a register of its network card. The write wakes the thread of the network engine.
2. `Net.tx` in `virtio/net.zig` reads the ring through `virtio/queue.zig`, which checks each address that the guest gave.
3. `fromGuest` in `nat/engine.zig` gets the frame. The first frame of a TCP connection goes to `input` in `nat/tcp.zig`.
4. `allowed` in `nat/engine.zig` asks the network policy of the interpreter and the lists `-allow` and `-deny` (`nat/policy.zig`). A refused connection gets a reset.
5. The engine opens a normal socket of the host. The answer goes back through `Net.deliver` into the memory of the guest, with an interrupt.

A simple device, such as a disk, is shorter: the write to the register stops the guest CPU, and its thread calls `Device.write` in `virtio/mmio.zig`, which does the request before the guest goes on.

## Where to look

| To change | Open |
|---|---|
| An option or a subcommand of `ztcl::vm` | `../microvm.zig` |
| The registers of all devices, and the console, disk, and entropy devices | `virtio/mmio.zig` |
| The network card | `virtio/net.zig` |
| Streams between host and guest on Windows | `virtio/vsock.zig` |
| A shared folder | `virtio/ninep.zig` or `virtio/fuse.zig` for the protocol, `share_linux.zig` or `share_windows.zig` for the files |
| DHCP, ARP, and UDP of the guest network | `nat/nat.zig` |
| TCP of the guest network | `nat/tcp.zig` |
| How a Linux kernel starts | `boot.zig` |
| Snapshots | `kvm_snapshot.zig` |
| `ztcl::vm program`, such as Claude Code in a guest | `program.zig`, and `pgp.zig` for the signature |
| The screen, keyboard, and mouse of a guest | `virtio/gpu.zig` and `virtio/input.zig` |

## What to watch out for

- The guest is an attacker. It controls each address, length, and index in a ring. Go through `Mem.slice` and `Chain.read`, and never trust a number of the guest.
- Another CPU of the guest can change the memory while you read it. Copy the data first, then check the copy, then use the copy.
- A path of a shared folder must not leave the folder, also through a symbolic link. Only `share_linux.zig` and `share_windows.zig` open the files of a share.
- The calls into a `Device` need its lock. The network engine has its own thread, and a script never runs on it.
- A guest that sends requests with no end must not stop `stop`. The device loops ask `stopWanted`.
- On macOS, the framework gives the guest its devices. The network engine of `nat/` is in use there, and the devices of `virtio/` are not.

## How to test it

```sh
zig build test                              # the unit tests of the devices, and ../vm_tests.zig
zig build virtio-fuzz -- --seconds 30       # a hostile guest with random requests
```

A test with a real guest needs a hypervisor and a guest kernel. [tools/vm-guest](../../tools/vm-guest/README.md) has the scripts. CI does not start a guest on Windows, so test a change there by hand.

## More

- [vm.md](../../docs/vm.md): guests for a user, with the security model. [modules/vm.md](../../docs/modules/vm.md) has the commands.
- [dev/vm.md](../../docs/dev/vm.md): the design and the interface of a monitor.
- [vm-net.md](../../docs/dev/vm-net.md), [virtiofs.md](../../docs/dev/virtiofs.md), and [vm-image.md](../../docs/dev/vm-image.md): the network, the shared folders, and the images.
