# The sources and the licenses of a guest image

A release of the guest image of `ztcl::vm` (`vm-image-vN`) is a set of programs of other projects: the Linux kernel, BusyBox, and, from v2, the packages of the tools disk. Some of them have the GPL. The image is a separate aggregate: ztcl, under BSD-2-Clause, runs the image as data in a virtual machine and links none of its code. Rule 7 of AGENTS.md (no copyleft code in the source of ztcl) is about the repository; this page is about what a release distributes.

## The rule for each release

The release page of each image has, next to the files of the image:

1. The source of each program in the image, exactly as it was built: the archives of the kernel and of BusyBox, the patches and the configuration, and for the tools disk the `APKBUILD` and the source files of each package (`tools-sources.tcl`). Each file is checked against the hash that the build pinned.
2. The license texts: the `COPYING` and `LICENSES/` of the kernel, the `LICENSE` of BusyBox, and the license files of the packages, which are also on the tools disk in `/usr/share/licenses`.
3. A section "Source code and licenses of the parts" with the version, the URL, and the hash of each source, and the commit of ztcl that built the image.

`tools/vm-guest/release-sources.tcl` does these steps for each image, in the job `publish` of `vm-image-release.yml`; each download must match its pin, or the release stops. A release without them is not complete.

## vm-image-v1

From the build files of the commit that built it:

| Part | Version and source | SHA-256 of the source |
|---|---|---|
| Build | Run [46039118456](https://github.com/beetlebugorg/ztcl/actions/runs/46039118456) of `vm-image-release.yml` (tag push), commit `3a4bdd1d6b748e2ccea09accf6b8f2bdb12549cf`, `ubuntu-24.04` runners. It calls `vm-guest.yml`: `build.tcl`, `pack.tcl`, `image.tcl`, and `manifest.tcl` of that commit. | |
| Kernel (both architectures) | Linux 7.3.6 of `beetlebugorg/ztcl-guest-kernel`, commit `fc4ec87`, run 46020516028 of its main: `linux-7.3.6.tar.xz` with 5 patches and the configuration fragments of that repository. `vm-guest.yml` puts it in the place of the kernel of `build.tcl` (step "Take the kernel of ztcl-guest-kernel"). | `8183d475…5723` (its `build.tcl`) |
| BusyBox | 1.37.0, `https://busybox.net/downloads/busybox-1.37.0.tar.bz2`. `make defconfig`, then `TC` off, `STATIC` on, `SHA1_HWACCEL` and `SHA256_HWACCEL` off. Static, with the C library of the `ztcl` program (glibc, LGPL-2.1-or-later). | `3311dff32e746499f4df0d5df04d7eb396382d7e108bb9250e7b519b837043a4` |
| Agent | `tools/vm-guest/agent.zig` of that commit, BSD-2-Clause. | |

| File of the release | SHA-256 |
|---|---|
| `arm64-Image` | `4d1aa5c16fdd83d3dc0e220ee925fd3787e25ca544e9d648feb09d04446c5bd7` |
| `arm64-root.img` | `dac0fd01eb21478e6bbeeef8f5ad955b79314d13c8b68ce964d027d605b74f8b` |
| `x86_64-bzImage` | `25287d390b6e5c693295187970c0fe279646bd102c973ebdb1aa13130016d725` |
| `x86_64-root.img` | `70efb772bad861a7cbca24d01b49eb9818e280cbf51050dfd368be0daca0ab2d` |

The release page of v1 has the archives of the kernel and of BusyBox, the source of `ztcl-guest-kernel` at `fc4ec87`, the license texts, and the section of the parts, with the note on the static glibc.

## From v2

- BusyBox is the package `busybox-static` of Alpine: musl (MIT), so the root has no glibc.
- The tools disk adds the packages of `tools.lock`. Their licenses: musl MIT; bash and readline GPL-3.0-or-later; git and BusyBox GPL-2.0-only; libidn2 and libunistring GPL-2.0-or-later or LGPL-3.0-or-later; zstd BSD-3-Clause or GPL-2.0-or-later; curl, OpenSSL (Apache-2.0), zlib, expat, PCRE2, c-ares, nghttp2, brotli, libpsl, and ncurses with permissive licenses; the root certificates MPL-2.0 and MIT.
- The program that a guest runs for a harness, such as Claude Code, is not in the image. The host downloads it from its vendor and checks it (`src/vm/pgp.zig`).
