# The guest of ztcl::vm

The guest of `ztcl::vm`, `exec -vm`, and `thread::create -isolation vm`: the kernel, the initramfs, the agent, the signed image, and the boot tests. [docs/dev/vm-image.md](../../docs/dev/vm-image.md) describes the image. The tools use `tools/lib/vmg.tcl`. Most of them run in ztcl and in tclsh 8.6.

Not run here: each tool builds a Linux kernel or a guest image, or boots a guest. The boot tests need KVM (`/dev/kvm`, `/dev/vhost-vsock`), the macOS hypervisor, or the Windows Hypervisor Platform. A KVM test with no access exits with 0 and prints the reason.

## Build the guest

| File | What it does |
|---|---|
| `build.tcl` | Builds the kernel of the guest for the architecture of the host (`tclsh tools/vm-guest/build.tcl`). |
| `kernel.fragment`, `kernel-x86_64.fragment` | The kernel options of the guest. |
| `pack.tcl` | Makes the initramfs files from BusyBox, the agent, and `init`. |
| `pack-iso.tcl` | Makes `iso.cpio`, the initramfs of the guest of `thread::create -isolation vm`. |
| `init` | The init script of the guest (a BusyBox `sh` script). |
| `agent.zig` | The guest agent of `ztcl::vm`: the protocol between the host and the guest. |
| `netbench.zig` | A TCP bench for `-net nat`. |

## The signed image

| File | What it does |
|---|---|
| `image.tcl` | Makes the files of the signed image of one architecture (`ARCH=arm64 tclsh tools/vm-guest/image.tcl`). |
| `tools-disk.tcl` | Makes the tools disk of the image and the BusyBox of its root. |
| `tools-lock.tcl` | Makes `tools.lock`, the pinned packages of the tools disk. |
| `tools-sources.tcl`, `release-sources.tcl` | Collect the sources and the license texts of the parts of an image. |
| `manifest.tcl` | Joins the entries of `image.tcl` into a manifest. |
| `sign.zig` | Signs the manifest of an image with the runtime key. |
| `keys/`, `testkey/`, `alpine-keys/` | The public keys of the release, the files of the test key, and the keys of the Alpine packages. |
| `tools.lock` | The pinned packages of the tools disk. |
| `fetch-test-image.tcl` | Downloads the test-signed image of the latest build (`... --tclsh tools/vm-guest/fetch-test-image.tcl DIR`). |

## The boot tests

| File | What it tests |
|---|---|
| `run-kvm.tcl`, `test-kvm.tcl` | The boot of `ztcl::vm` on Linux with KVM: `zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/vm-guest/run-kvm.tcl GUESTDIR`. |
| `test-kvm-snapshot.tcl`, `test-kvm-exec.tcl`, `test-kvm-pty.tcl`, `test-kvm-iso.tcl` | Snapshots, `exec -vm`, `ztcl::pty spawn -isolation vm`, and `thread::create -isolation vm` on KVM. |
| `run-kvm-image.tcl`, `test-kvm-image.tcl` | The boot of `ztcl::vm create -image` with a test release: `... --tclsh tools/vm-guest/run-kvm-image.tcl RELDIR`. |
| `test-vm-safety.tcl` | The checks of the boundary of a program on a PTY of a guest. |
| `run-test.tcl`, `test.tcl` | The boot test on a Mac with the hypervisor: `... --tclsh tools/vm-guest/run-test.tcl GUESTDIR`. |
| `test-whp-net.tcl` | `ztcl::vm -net nat` on the Windows Hypervisor Platform. |
| `spike.tcl`, `spike.zig`, `whp-spike.zig` | The first spikes of `ztcl::vm` on macOS and on the Windows Hypervisor Platform. |
| `bench-iso.tcl` | The same scripts on the host, in a thread of each isolation level. |
| `vz.entitlements` | The entitlements of the spike on macOS. |
