# Signed guest images of `ztcl::vm`

A guest image release (ztcl#312) is a set of files and a manifest that lists them, with an SSH signature of the manifest. ztcl checks the signature with a key that it has built in, then checks each file by its SHA-256 before a guest uses it. A read-only disk also has a `dm-verity` root hash in the manifest, which goes on the command line of the kernel, so a disk that changes after the check fails on read in the guest. Each host (Virtualization.framework, KVM, HCS) reads the same manifest. The code is `src/vmimage.zig`.

## The files of a release

```
manifest.json        the manifest below
manifest.json.sig    its SSH signature (ssh-keygen -Y sign -n ztcl-vm-image)
<arch>-Image ...     the kernel, the initramfs, and the disks of each architecture,
                     with flat names, as the assets of a GitHub release
```

## The manifest

JSON, with these fields. Hashes are lowercase hex.

```json
{
  "format": 1,
  "name": "ztcl-guest",
  "version": "0.1.0",
  "counter": 3,
  "min_ztcl": "0.1.0",
  "archs": {
    "arm64": {
      "kernel": {"file": "arm64-Image", "sha256": "…"},
      "initrd": {"file": "arm64-agent.cpio.gz", "sha256": "…"},
      "agent": {"file": "arm64-ztcl-agent", "sha256": "…"},
      "cmdline": "rdinit=/sbin/agent quiet",
      "disks": [
        {"name": "root", "file": "arm64-root.img", "sha256": "…", "size": 67108864, "read_only": true,
         "verity": {"root_hash": "…", "salt": "…", "data_block": 4096, "hash_block": 4096, "hash_offset": 67108864}}
      ]
    },
    "x86_64": {"kernel": {"file": "x86_64-bzImage", "sha256": "…"}, "cmdline": "…", "disks": []}
  }
}
```

| Field | Meaning |
|---|---|
| `format` | 1. Another value is refused. |
| `name`, `version` | The name and the version of the image, for people. |
| `counter` | A number that grows with each release. ztcl keeps the highest counter that it accepted and refuses a lower one (a rollback to an older image with a known flaw), unless the user forces it. |
| `min_ztcl` | The oldest ztcl that can run the image. |
| `archs` | `arm64` and `x86_64`: the kernel, the initramfs, the agent, the command line, and the disks of each. |
| `archs.*.agent` | The guest agent as a file of its own (`ARCH-ztcl-agent`, a static program with no libc, the same file as `/sbin/agent` in the root disk). A project that boots its own root disk, such as a root of a distribution, copies it to `/sbin/ztcl-agent` and starts it with `init=/sbin/ztcl-agent` (ztcl#2341). The field is optional, and the signature covers its hash. |
| `disks[].read_only` | A read-only disk has `verity`. A writable disk is a disk of one guest and is not in a release. |
| `disks[].verity` | The `dm-verity` parameters: the root hash, the salt, the block sizes, and the offset of the hash tree in the file. The host puts them on the command line of the kernel (`dm-mod.create=`). |

## The signature

From release 2 (counter 2 and up), `manifest.json.sig` has the Ed25519 signature of the bytes of `manifest.json` as 128 hex digits and a newline, signed with the runtime key of ztk: the form of the runtimes of `ztk runtime`. ztcl tells the forms apart by the text: 128 hex digits with white space around them only are this form; else the SSH form below. Anyone can check it with the public key `16324a5faddaffa1f7d857d826dbe737f439ccd3ae22ac27688cd0c5a8628f9e` and an Ed25519 library, such as PyNaCl:

```sh
python3 -c 'import nacl.signing as s; s.VerifyKey(bytes.fromhex("16324a5faddaffa1f7d857d826dbe737f439ccd3ae22ac27688cd0c5a8628f9e")).verify(open("manifest.json","rb").read(), bytes.fromhex(open("manifest.json.sig").read().strip())); print("good")'
```

The SSH form signs release 1 (`vm-image-v1`) and the test releases: `manifest.json.sig` is the SSHSIG form of OpenSSH (`PROTOCOL.sshsig`), armored between `-----BEGIN SSH SIGNATURE-----` and `-----END SSH SIGNATURE-----`. ztcl accepts only an Ed25519 key, the hash `sha512`, and the namespace `ztcl-vm-image`. A signature with another namespace, another key, or a change of one byte of the manifest is refused. Anyone can check a release with OpenSSH alone:

```sh
echo "ztcl-vm-image ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOXmjXPwM3MICS/d9Zh3EkyW8hvvXWXkpcudKf4W0lYE" > allowed
ssh-keygen -Y verify -f allowed -I ztcl-vm-image -n ztcl-vm-image -s manifest.json.sig < manifest.json
```

## The keys

| Key | Fingerprint | Where its private half is |
|---|---|---|
| runtime | Ed25519 `16324a5faddaffa1f7d857d826dbe737f439ccd3ae22ac27688cd0c5a8628f9e`, the key of `src/bundle/runtime-key.txt` of ztk | The secret `ZTK_RUNTIME_SIGNING_KEY` of ztk and of ztcl (the seed in hex). It signs counter 2 and up. |
| current | `SHA256:UiBcvO9PN2dsGQx6x+Ua0+mvp1Y9EFJ/orEdoQ80OFE` | The secret `VM_IMAGE_SIGNING_KEY` (with `VM_IMAGE_SIGNING_PASSPHRASE`) of the GitHub environment `vm-release`. |
| next | `SHA256:xAXpwepaYOIzgKdeDV37kkLIHXoiq1UcU6Va6MRIHVI` | Offline, with the owner of the repository. It signs nothing until a rotation. |
| test | `SHA256:0i6ppbGLTgfdCV7fHFHBcnyT2S3mnECDbJ3BMwSUJO4` | `tools/vm-guest/testkey`, in the repository. Only a test build, or a build with `-Dvm-test-key`, trusts it. |

ztcl trusts each key for a range of counters (`min_counter` and `max_counter` of `vmimage.Key`): current and next sign only counter 1, the counter of `vm-image-v1`, and the runtime key signs counter 2 and up. A manifest with a counter outside the range of its key is untrusted, so a leak of the old SSH key cannot sign a new release. The owner chose one signing key for the runtimes and the images. A test of the fingerprints in `src/vmimage.zig` checks that the SSH keys in the code are these, and a test checks the ranges.

The private half of the test key is in the repository, so anyone can sign with it. The guards:

- Only a test build (`zig build test`) or a Debug build with `-Dvm-test-key` trusts it. `build.zig` refuses `-Dvm-test-key` with each Release mode, so a release build or a package of the release and npm workflows cannot trust it.
- The test key signs only a manifest whose `name` ends in `-test`. A manifest with the name of a release image, such as `ztcl-guest`, signed by the test key is refused as untrusted. An SSH signature names one key, so a manifest is either signed by a release key or by the test key, never both.
- A build that trusts the test key prints a warning on stderr when `ztcl::vm` starts, and `ztcl::vm image verify` (step 3) will name the key of each check.

## The keys of an embedder

A program that embeds ztcl can sign images of its own, such as a guest with its own tools disk. It gives its public keys in `Interp.hosts.vm.image_keys`, and ztcl trusts them with its own keys:

```zig
const vmimage = ztcl.vmimage;
it.hosts.vm.image_keys = &.{
    .{ .name = "myapp-test", .test_only = true, .key = comptime vmimage.sshKey("AAAAC3NzaC1lZDI1NTE5AAAA...") },
};
```

A key with `test_only` signs only a manifest whose `name` ends in `-test`, as the test key of ztcl does. The embedder keeps its test key out of a release build. A key of an embedder still signs in the namespace `ztcl-vm-image`.

## Signing in CI

The workflow of the image (`.github/workflows/vm-guest.yml`) builds each architecture on a runner of its own (`build.tcl`, `pack.tcl`, `image.tcl`), then signs the manifest of both (`manifest.tcl`) with the test key, under the name `ztcl-guest-test`, on each pull request that changes the guest. On a tag `vm-image-vVERSION`, or a run by hand from `main` of the workflow `VM image release` (`vm-image-release.yml`, which calls the workflow of the guest), the job `manifest-release` in the environment `vm-release` signs the manifest under the name `ztcl-guest` with the runtime key: `tools/vm-guest/sign.zig` reads the seed from the secret `ZTK_RUNTIME_SIGNING_KEY` in its environment only, checks that its public key is the runtime key of `src/vmimage.zig`, writes the signature in hex, and never prints the seed; with no secret, or another key, it writes no file and the job fails. (Release 1 was signed with the SSH key current, through an `ssh-agent`.) The job checks the signature with ztcl itself before it uploads `manifest.json.sig`. The first run waits on the owner. For a tag, the job `publish` of `vm-image-release.yml` then checks the release with ztcl once more and makes the GitHub release `vm-image-vVERSION`, a pre-release, with the manifest, its signature, and the kernel, the agent, the root disk, and the tools disk of each architecture as assets, which `ztcl::vm image fetch -version VERSION` reads. `release-sources.tcl` adds the sources and the license texts of the parts ([vm-image-sources.md](vm-image-sources.md)). The notes give the counter, the kernel version, the SHA-256 of each file, the root hash of each disk, the signing key, and the section "Source code and licenses of the parts". The job `sources` of `vm-guest.yml` runs `release-sources.tcl` on each pull request that changes the guest, so a broken pin shows before a tag. Only this job may write to the repository (`contents: write`).

The options of `kernel.fragment` for a root of a distribution (ext4, inotify, `udmabuf`, and `vgem`; ztcl#2341) are in the kernel of `build.tcl`. The kernel of the image, below, needs the same options before the release has them.

The kernel of the image is the kernel of beetlebugorg/ztcl-guest-kernel (Linux 7.3.6, its run 49159444446 of main, with `CONFIG_SQUASHFS_XZ`, `CONFIG_ADVISE_SYSCALLS`, the syscalls of common workloads, and cgroup v2 and Landlock for `-isolation process`; io_uring is off), which the job of each architecture takes in the place of the kernel of `build.tcl`, checked by the SHA-256 of the artifact and its `SHA256SUMS`. The boot tests on KVM and the release use it.

## The test release

Each build of the workflow `VM guest` on a push to main (and on each pull request that changes the guest) keeps the artifact `vm-image-test`: a release signed with the test key under the name `ztcl-guest-test`, with `arm64-Image`, `arm64-root.img`, `x86_64-bzImage`, and `x86_64-root.img`. A test of a backend (Virtualization.framework, KVM, WHP) gets it with:

```sh
zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/vm-guest/fetch-test-image.tcl DIR     # the latest build of main; BRANCH=... for another
```

which downloads it with `gh` and checks it with `zig build vm-image-verify -Dvm-test-key`. A build with `-Dvm-test-key` installs it with `ztcl::vm image install DIR` and boots it with `ztcl::vm create -image ztcl-guest-test`.

## The build

`image.tcl` makes the read-only root disk of each architecture: a squashfs of BusyBox with a link for each applet (`/bin/sh`, `/bin/ls`, ...), the time zone data in `/usr/share/zoneinfo`, and the agent, padded to whole 4 KiB blocks, then the `dm-verity` hash tree after the data (`veritysetup format --no-superblock`, with a salt that comes from the name of the architecture). The command line of the manifest boots it with no initramfs:

```
init=/sbin/agent root=/dev/dm-0 rootfstype=squashfs ro dm-mod.waitfor=PARTUUID=UUID
dm-mod.create="root,,,ro,0 SECTORS verity 1 PARTUUID=UUID PARTUUID=UUID 4096 4096 BLOCKS BLOCKS sha256 ROOT_HASH SALT"
```

The disk is a GPT disk with one partition at LBA 40 that holds the squashfs and its tree (`vmg::gpt` of `tools/lib/vmg.tcl`, after section 5.3 of the UEFI 2.10 specification), read-only. UUID is the PARTUUID of the partition, made from the root hash. The guest on macOS probes its virtio disks in parallel, so the names `/dev/vda` and `/dev/vdb` can swap from boot to boot; the kernel finds the partition by its PARTUUID in each order. The manifest gives the offset of the partition in `partition_offset`, and `hash_offset` counts from the start of the partition. The images `vm-image-v1` and `vm-image-v2` have no partition table and name `/dev/vda` and `/dev/vdb`: ztcl probes their disks in order (ztcl#2574). `tools/vm-guest/test-disk-order.tcl` boots a release in QEMU with the disks in both orders. A block that does not match the tree gives an error of read in the guest. The build is reproducible: the kernel and BusyBox get a fixed time, user, and host (`SOURCE_DATE_EPOCH`, `KBUILD_BUILD_*`), and squashfs gets fixed times and owners. The log of `image.tcl` prints the SHA-256 of the kernel and of the disk, and the root hash, of each architecture.

### The tools disk

A guest on a host that is not Linux cannot use the programs of the host, so the image has a second read-only disk, `tools`: the C library musl, bash, git, jq, the root certificates, and their libraries, from the packages of Alpine Linux. A program of musl, such as the build `linux-arm64-musl` of Claude Code, runs on it in a `chroot`. `tools-disk.tcl` makes it for each architecture:

1. `tools.lock` pins each package: the architecture, the name, the version, the license, the origin and the commit of aports that built it, and the SHA-256 of the package file. `tools-lock.tcl` makes the lock. It checks the chain of Alpine first: the signature of `APKINDEX.tar.gz` with a key of `alpine-keys/` (each key file pinned by its SHA-256), the SHA-1 of the control part of each package against the index, and the SHA-256 of its data against `datahash`. The build checks only the SHA-256 of the lock.
2. The disk has the files of the packages, the license files of each origin in `/usr/share/licenses/ORIGIN/`, and the list of the packages in `/usr/share/ztcl-tools/PACKAGES`. The packages of Alpine have no license files (its packages `NAME-doc` have none either), so `tools-sources.tcl --licenses` takes them from the upstream archive of each origin: each `COPYING`, `LICENSE`, `COPYRIGHT`, or `NOTICE` at most two folders deep, and for `ca-certificates`, which has none, the text of MPL-2.0 from mozilla.org, pinned by its SHA-256. An origin with no license file stops the build.
3. The same steps as the root: a squashfs with gzip (the guest kernel has only `CONFIG_SQUASHFS_ZLIB`), whole blocks, and a `dm-verity` tree after the data. The disk is `/dev/vdb`, and the command line gets a second device: `dm-mod.waitfor=/dev/vda,/dev/vdb` and `dm-mod.create="root,,,ro,TABLE;tools,,,ro,TABLE"`. The guest mounts `/dev/dm-1`.

BusyBox of the root comes from the package `busybox-static` of the same lock: a static program of musl. The root is read-only, so the guest cannot make the links of the applets at boot: `image.tcl` runs `busybox --list-full` on the runner of the architecture and makes each link. The time zone data comes from the package `tzdata` of the lock (ztcl#2315).

The agent mounts cgroup2 at `/sys/fs/cgroup` and securityfs at `/sys/kernel/security`. With the options of the guest kernel for cgroup v2, the namespaces, seccomp, and Landlock (`kernel.fragment`, ztcl#1315), `thread::create -isolation process` runs in the guest. Before, `build.tcl` built BusyBox with the C library of the runner, so the root of `vm-image-v1` has a static glibc. The download from busybox.net also failed in CI. The archives of the guest (`vmg::cpio`) give each entry to root and mode 0755 to `/`: the root of a new user namespace has no capability over the files of the namespace of the guest, so with the folder of `mktemp -d` (mode 0700, the user of the build) as `/`, it could not open `/proc/self/uid_map`. `test-kvm-isoproc.tcl` runs an isolated thread in the guest.

`tools-sources.tcl OUT` collects the source of each package for the release page: the `APKBUILD` of each origin at its commit of aports, and each file of its block `sha512sums`, from the distfiles mirror of Alpine or from aports, checked by its SHA-512. [vm-image-sources.md](vm-image-sources.md) has the rule of the sources and the licenses of a release.

## The store

`src/vmstore.zig` keeps the images of a user: `objects/SHA256` for each file, `releases/NAME/COUNTER/` with the manifest and its signature, and `releases/NAME/current` and `highest`. A file comes in under `tmp/`, is checked against the manifest, and moves to `objects/` with a rename; the release folder and then `current` change with a rename too, so an update is atomic and a running guest keeps its files. Each step works through a descriptor: the release through the descriptor of its folder that the file jail opened, and the store through the descriptor of its own folder, each name opened with `O_NOFOLLOW`. On Windows `NtCreateFile` opens each name relative to the handle of its folder with FILE_OPEN_REPARSE_POINT (`fsroot_windows.openAt`), and a symlink, a junction, or a mount point is an error, as is a name with a stream or a separator. A rename is `FileRenameInformationEx` relative to the handle of the new folder. A symlink in the release or in the store is an error, so a path that changes after a check cannot lead outside. `ztcl::vm image install|list|verify|remove` and `ztcl::vm create -image` use it (`docs/modules/vm.md`).

## A release on GitHub

The publisher puts the files of a signed image on the GitHub release `vm-image-vVERSION` of ztcl, with flat names (`manifest.json`, `manifest.json.sig`, `arm64-Image`, `arm64-root.img`, `x86_64-bzImage`, `x86_64-root.img`), and moves the release `vm-image-latest` to the same files. `ztcl::vm image fetch` reads `.../releases/download/vm-image-latest/` by default. The download goes through a hook of the embedder (`Interp.hosts.vm.fetch`); the runner gives one on `std.http.Client`, which moves to the TLS 1.3 of `src/tls` when that lands. A file of a download counts only after the checks of the signed manifest, so neither the hook nor the server needs trust.

## A rotation

When the current key may be known to someone else (a leak of the secret, or a compromise of a workflow or of the repository):

1. A ztcl release drops current from `release_keys` and trusts only next. The users update ztcl.
2. The owner makes a new key pair for the place of next, and puts the old next key (the new current) in the secret of `vm-release`.
3. The next ztcl release has the new current and the new next. Each image after it is signed with the new current, with a higher counter.

A planned rotation, with no compromise, is the same with step 1 and step 3 in one release.
