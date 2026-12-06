# Claude Code in a guest of ztcl::vm

This page has the setup and the results of a run of Claude Code (the `claude` program, a full-screen terminal app) on a PTY of a guest of `ztcl::vm`, with `ztcl::pty spawn -isolation vm` ([pty.md](../modules/pty.md#a-program-in-a-guest)). A harness such as `ztcl code claude` uses it for its level `vm`.

## The userland

`claude` is a dynamic ELF of glibc: it needs `/lib64/ld-linux-x86-64.so.2` and `/usr/lib/libc.so.6`. Its tools need `bash`, `git`, and `rg`. The guest image `ztcl-guest` has only BusyBox, so the guest uses the programs of the host:

1. A read-only `-share` of the host `/usr` goes at `/mnt/root/usr`. On the image, `/mnt` is a tmpfs, so the agent can make that folder.
2. A shell script of BusyBox makes the rest of a root at `/mnt/root`: the links `bin`, `sbin`, `lib`, and `lib64` to `usr/bin` and `usr/lib` (the layout of Arch Linux; a host with a separate `/lib64` needs a share of it), `proc`, a recursive bind mount of `/dev`, a tmpfs at `/tmp`, and small files in `etc`: `passwd`, `group`, `hosts`, `nsswitch.conf`, and a copy of `/run/resolv.conf` of the agent.
3. `chroot` of BusyBox runs the program in that root, and `env -C` of the host sets the working folder.

The host gives no file of its `/etc`. Claude Code has its own root certificates, and its HTTPS to `api.anthropic.com` worked with no `/etc/ssl`. `curl` of the host needs `/etc/ssl` for a check of the certificate; a read-only share of `/etc/ca-certificates` and a link from `/etc/ssl` give it.

## The Tcl call

The harness gives the folder of the project, the folder of the state of Claude Code, and the folder of the `claude` program as shares. The guest has at most 5 shares and disks with `-net nat`.

```tcl
set R /mnt/root
set setup {
set -e
b=/bin/busybox
R=/mnt/root
for d in proc dev tmp etc root run var/tmp; do $b mkdir -p $R/$d; done
for l in lib lib64; do [ -e $R/$l ] || $b ln -s usr/lib $R/$l; done
for l in bin sbin; do [ -e $R/$l ] || $b ln -s usr/bin $R/$l; done
$b mount -t proc proc $R/proc
$b mount -o rbind /dev $R/dev
$b mount -t tmpfs tmp $R/tmp
[ -f /run/resolv.conf ] && $b cp /run/resolv.conf $R/etc/resolv.conf
echo 'root:x:0:0:root:/root:/usr/bin/bash' > $R/etc/passwd
echo 'root:x:0:' > $R/etc/group
echo 'hosts: files dns' > $R/etc/nsswitch.conf
echo '127.0.0.1 localhost' > $R/etc/hosts
cd /
exec $b chroot $R /usr/bin/env -C /work "$@"
}
set t [ztcl::pty spawn -isolation vm -memory 2048 -cpus 2 -size {120 40} \
    -share [list /usr $R/usr] \
    -share [list $project $R/work rw] \
    -share [list $state $R/root/.claude rw] \
    -share [list [file dirname $claude] $R/opt/claude] \
    -net nat -allow {api.anthropic.com:443 *.anthropic.com:443} \
    -env {HOME /root PATH /usr/local/bin:/usr/bin USER root SHELL /usr/bin/bash
          CLAUDE_CONFIG_DIR /root/.claude LANG C.UTF-8} \
    /bin/busybox sh -c $setup sh /opt/claude/[file tail $claude]]
```

`$claude` is the real path of the program (for a program of mise, `mise which claude`, then `file normalize` or `readlink -f`, because a share follows no link). The script needs the capabilities `vm`, `exec`, `channels`, and `socket`, and a network policy that allows the hosts of `-allow`.

## The state of Claude Code

Claude Code keeps its state in `~/.claude` and in the file `~/.claude.json`. A share is a folder, so the file `~/.claude.json` of the host cannot be a share of its own. With `CLAUDE_CONFIG_DIR=/root/.claude`, Claude Code keeps that file in the folder, as `/root/.claude/.claude.json`, so one share has all the state. The file of the host `~/.claude.json` is not in the guest. The harness can share a folder of its own as the state, or the host folder `~/.claude`; with the host folder, the file `.claude.json` of the guest is a second file next to the host file, with its own settings.

The credentials are `.credentials.json` in that folder. A guest with a share of the host `~/.claude` uses the same login as the host. A refresh of the token in the guest writes the new token to the same file of the host.

## Results

Measured on x86-64 Linux 7.3.6 with KVM, Claude Code 2.1.332, the kernel `bzImage` of the artifact `vm-guest-x86_64` of the workflow VM guest, and the initramfs of `pack.tcl` with the agent of this branch. A Debug build of `ztcl`.

| Check | Result |
|---|---|
| `ztcl::pty spawn` to the channel (the boot of the guest and `STARTED`) | 40 to 90 ms |
| `claude --version` in the guest, from `spawn` to the exit | 198 ms |
| `bash --version`, `git --version`, `rg --version` | each works |
| The first screen of the interactive `claude` (the theme picker of a new state) | 908 ms after `spawn` |
| The RSS of the idle `claude` | 131 MB (peak 144 MB); it ran in a guest of 512 MB |
| DNS and HTTPS to `api.anthropic.com` through `-net nat` | HTTP 405 for a GET of `/v1/messages`, as from the host |
| `-allow {api.anthropic.com:443 *.anthropic.com:443}` | `example.com` gets no DNS answer, and `curl` gives code 6 |
| `echo a > f.tmp && mv f.tmp f.json` on the 9p share | works |
| The state file of Claude Code on the 9p share | Claude Code wrote `.claude.json`, `backups/`, `cache/`, and `sessions/`, with no file `.claude.json.tmp.*` left |

The 9p server of the KVM monitor (`src/vm/share_linux.zig`) has `rename`, so the atomic rename of a `.tmp` file to `.claude.json` is a `renameat` in the shared folder of the host. A file that the guest makes has the owner of the host process, because the server makes files as that user.

The run did not log in: the folder of the state was empty, so Claude Code showed its first-run screens. A login and a full session were not checked, so that the test changed no token of the host.

## Limits

- The signed image `ztcl-guest` has the agent of its release. An agent with no feature `pty` gives `ZTCL VM AGENT`, so the level `vm` needs an image release with this agent, or `-kernel` and `-initrd` of `pack.tcl`.
- The guest reads `/usr` and the program of 402 MB through 9p with no cache, page by page. A start of `claude` is under 1 s.
- The program runs as root of the guest. The files that it writes on a share have the owner of the host user.
- The kernel of the guest has no namespaces and no overlay file system, so the root is a `chroot` and the shares give the only files of the host.
