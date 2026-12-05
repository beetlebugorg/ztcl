#!/bin/sh
# Checks `ztcl build --aot` (docs/dev/aot-tasks/ task 06) on each script
# of tests/jit/. The runner must be a build of `zig build -Daot-region`.
# For each script:
#
# 1. `ztcl build --aot` gives a program with the tier 1 code of its procs
#    in the code region, and `ztcl build --no-jit` gives the same program
#    with no AOT code. The two programs must give the same stdout, stderr,
#    and exit code. ZTCL_JIT_STATS=1 gives the count of the AOT
#    functions that the program used (`aot=N`).
# 2. A build with a changed layout record (`--aot-layout`) must give the
#    same output with zero AOT functions.
# 3. The program with no AOT code must give the output of `ztcl` on the
#    script. A difference here is in the form of a program (such as the
#    path of `info script`), so it counts apart from the failures.
#
# Then a program of --aot that loops runs for half a second, and the map
# of its process must show no page that is writable and executable:
# vmmap on macOS, /proc/PID/maps on Linux.
#
# The programs go in a temp folder of about 1 GB. The script removes it
# when it ends, also after a failure or a signal. With --keep, it keeps
# the folder for a debug session and prints its path.
#
# AOT_FLAG=--aot-llvm checks the LLVM path of a runner of -Dllvm-aot
# (src/jit/llvm_ir.zig) in place of --aot.
#
# Usage: tools/aot-build.sh [--keep] [runner] [script ...]
# SPDX-License-Identifier: BSD-2-Clause
set -u
keep=
[ "${1:-}" = --keep ] && { keep=1; shift; }
here=$(cd "$(dirname "$0")" && pwd)
runner=${1:-$here/../zig-out/bin/ztcl}
[ $# -gt 0 ] && shift
cd "$here/.." || exit 1
[ $# -gt 0 ] || set -- tests/jit/*.tcl
# A runner with no code region (a plain build, or a target with no
# region form yet) has no marker, and the check skips it.
if ! LC_ALL=C grep -q "ztcl.aot.code.v1" "$runner"; then
    echo "aot-build.sh: skipped: $runner has no code region (zig build -Daot-region, on arm64 macOS, x86-64 Linux, or arm64 Linux)"
    exit 0
fi
tmp=$(mktemp -d "${TMPDIR:-/tmp}/ztcl-aot-build.XXXXXXXX") || exit 1
if [ -n "$keep" ]; then
    trap 'echo "aot-build.sh: the temp folder is $tmp"' EXIT
else
    trap 'rm -rf -- "$tmp"' EXIT
fi
trap 'exit 130' INT
trap 'exit 143' TERM
python3 -I - "$tmp" "$runner" "$@" <<'PY'
import os, re, subprocess, sys, time
tmp = sys.argv[1]
aot_flag = os.environ.get("AOT_FLAG", "--aot")
runner = os.path.abspath(sys.argv[2])
paths = sys.argv[3:]

def flags_of(path):
    flags = []
    for line in open(path):
        m = re.match(r"# jit-diff-flags: (.*)", line)
        if m:
            flags = m.group(1).split()
            break
    return flags if "--tcl" in flags else ["--tcl", "8.6"] + flags

def run(argv, env=None):
    e = dict(os.environ)
    e.update(env or {})
    p = subprocess.run(argv, capture_output=True, timeout=300, env=e)
    err = p.stderr.decode(errors="replace").splitlines()
    stats = [l for l in err if l.startswith(("jit ", "aot table="))]
    rest = [l for l in err if not l.startswith(("jit ", "aot table="))]
    aot = None
    for l in stats:
        m = re.search(r"\baot=(\d+)", l)
        if m:
            aot = int(m.group(1))
    return {"stdout": p.stdout, "stderr": rest, "code": p.returncode}, aot, stats

def build(path, out, extra):
    p = subprocess.run([runner, "build"] + extra + ["-o", out, path], capture_output=True)
    return p.returncode == 0, p.stdout.decode(errors="replace")

# The layout record of the runner with its last byte changed.
rec = subprocess.run([runner, "--jit-layout"], capture_output=True).stdout.decode().strip()
skew = os.path.join(tmp, "skew.hex")
with open(skew, "w") as f:
    f.write(rec[:-2] + "%02x" % ((int(rec[-2:], 16) + 1) & 0xff) + "\n")

bad = form = files = used = 0
region = most = 0
for path in paths:
    files += 1
    flags = flags_of(path)
    allow = []
    if "--allow" in flags:
        allow = ["--allow", flags[flags.index("--allow") + 1]]
    tcl = ["--tcl", flags[flags.index("--tcl") + 1]]
    a, b, c = (os.path.join(tmp, n) for n in ("aot", "plain", "skew"))
    ok, msg = build(path, a, [aot_flag] + tcl + allow)
    if not ok:
        print("%s: the build with --aot failed: %s" % (path, msg.strip()))
        bad += 1
        continue
    m = re.search(r"aot: \d+ of \d+ procs, (\d+) of", msg)
    n_code = int(m.group(1)) if m else 0
    region += n_code
    most = max(most, n_code)
    build(path, b, ["--no-jit"] + tcl + allow)
    build(path, c, [aot_flag, "--aot-layout", skew] + tcl + allow)
    st = {"ZTCL_JIT_STATS": "1"}
    got, n, stats = run([a], st)
    want, _, _ = run([b])
    sk, nk, sk_stats = run([c], st)
    ref, _, _ = run([runner] + flags + [path])
    if got != want:
        print("%s: the program with AOT code differs from the program without it" % path)
        bad += 1
    if sk != want or nk:
        print("%s: the build with a changed layout record gave other output or %s AOT functions" % (path, nk))
        bad += 1
    if not any(l == "aot table=other_layout" for l in sk_stats):
        print("%s: the changed layout record was not refused: %s" % (path, sk_stats))
        bad += 1
    used += n or 0
    if want != ref:
        print("%s: the program gives other output than ztcl on the script" % path)
        form += 1
wx = "not checked"
if sys.platform == "darwin" or sys.platform.startswith("linux"):
    spin = os.path.join(tmp, "spin.tcl")
    with open(spin, "w") as f:
        f.write("proc spin {n} { set s 0; for {set i 0} {$i < $n} {incr i} { incr s }; return $s }\nwhile 1 { spin 1000 }\n")
    prog = os.path.join(tmp, "spin")
    build(spin, prog, [aot_flag])
    p = subprocess.Popen([prog], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    time.sleep(0.5)
    if sys.platform == "darwin":
        tool = "vmmap"
        v = subprocess.run(["vmmap", str(p.pid)], capture_output=True).stdout.decode(errors="replace")
        mapped = "__TEXT" in v
        has_wx = re.search(r"\] (rwx|-wx)/", v) is not None
    else:
        # Each line of /proc/PID/maps has the protection of a mapping in
        # its second field, such as r-xp.
        tool = "/proc/PID/maps"
        try:
            with open("/proc/%d/maps" % p.pid) as f:
                v = f.read()
        except OSError:
            v = ""
        perms = [line.split()[1] for line in v.splitlines() if len(line.split()) > 1]
        mapped = any("x" in q for q in perms)
        has_wx = any("w" in q and "x" in q for q in perms)
    p.kill()
    p.wait()
    if not mapped:
        wx = "%s gave no map" % tool
    elif has_wx:
        print("the program has a page that is writable and executable")
        wx = "a writable and executable page"
        bad += 1
    else:
        wx = "no writable and executable page"
    wx = "%s: %s" % (tool, wx)
print("aot-build.sh: %s" % wx)
print("aot-build.sh: %d scripts, %d AOT functions used, %d bytes of code, at most %d in one program, %d failures, %d scripts where a program differs from ztcl" % (files, used, region, most, bad, form))
sys.exit(1 if bad else 0)
PY
