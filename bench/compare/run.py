#!/usr/bin/env python3
"""Runs the comparison benchmarks: the same tasks in ztcl, one or more
tclsh releases, Python, Go, and Zig.

Run from the root of the repository, after `zig build -Doptimize=ReleaseFast`:

    python3 -I bench/compare/run.py            # the full run, about 15 minutes
    python3 -I bench/compare/run.py --check    # small inputs, output check only

`--tclsh [NAME=]PATH` names a tclsh, and more than one can be given, such
as `--tclsh 8.6=/opt/tcl8.6/bin/tclsh8.6 --tclsh 9.1=/opt/tcl9.1/bin/tclsh9.1`.
Each one is a language of its own, `tclshNAME`. With no NAME, the name is
the version that the tclsh gives, such as 9.1. The newest tclsh is the
baseline of the charts: the `baseline` line of the results names it.

Before the first round, a pre-flight check stops the run when the load
average is over 1.0 or another process uses more than 10 % of a CPU. It
waits up to --wait-quiet seconds for the load to fall, and --force skips
the stop. A warm-up round (--warmup) runs each program once and checks the
outputs. Its times are not kept.

The runner makes the inputs (gen.py), builds the Go and Zig programs,
and runs
each program in rounds. A round runs each task once in each language, in
a new order, so the load of the machine falls on all languages alike.
After 5 rounds, it goes on until the interquartile range of each time is
at most 5 % of its median, or until 15 rounds.

Each time is the wall clock of the whole process in milliseconds, from
the start of the process to its exit, so it includes the start of the
runtime. The http task gives requests for each second. Each task must
give the same output in each language; the runner stops if it does not.

The results go to bench/compare/results.tsv, with the CPU, the OS, the
versions, and the load average in its comment lines. chart.py makes the
charts from that file. It uses only the standard library of Python.
"""
import argparse
import hashlib
import os
import platform
import random
import re
import shutil
import socket
import statistics
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
WORK = os.path.join(HERE, ".work")

# The languages, in the order of the charts. "tclsh" stands for each
# tclsh of --tclsh, as tclshNAME.
LANGS = ["ztcl", "ztcl-nojit", "tclsh", "python", "go", "zig"]

# task: (family, unit, argument at scale 1, argument for --check).
# An argument of None means the data folder.
TASKS = {
    "base64": ("data", "ms", None, None),
    "json": ("data", "ms", None, None),
    "csv": ("data", "ms", None, None),
    "weblog": ("text", "ms", None, None),
    "wordfreq": ("text", "ms", None, None),
    "strfmt": ("text", "ms", "1000000", "10000"),
    "template": ("text", "ms", "100000", "1000"),
    "sort_int": ("sort", "ms", None, None),
    "sort_str": ("sort", "ms", None, None),
    "http": ("net", "req/s", "3", "0.5"),
    "tls": ("net", "ms", "20", "2"),
    "hello": ("start", "ms", None, None),
    "fib": ("micro", "ms", "30", "20"),
    "nbody": ("micro", "ms", "50000", "1000"),
}

# Tasks that a language has no program for, with the reason for the notes.
# main() adds the tasks of tclsh that need a package of --tcl-deps.
MISSING = {}

# The tasks of tclsh that need a package outside the core of Tcl.
TCL_DEPS = {
    "json": ("json", "the core of Tcl has no JSON parser; give tcllib with --tcl-deps"),
    "tls": ("tls", "the core of Tcl has no TLS; give tcltls with --tcl-deps"),
}

# The pre-flight check: the largest 1-minute load average, and the
# largest CPU share of one other process over the sample.
MAX_LOAD = 1.0
MAX_PROC_CPU = 0.10

# The prefix of each measured program and of each helper process (the
# load client and the TLS server): nice, and taskset with --taskset.
PIN = ["nice", "-n", "10"]
AUX = ["nice", "-n", "10"]

ZTCL_ALLOW = "channels,file,package"
ZTCL_ALLOW_NET = "channels,file,package,socket,event"


def sh(cmd, **kw):
    return subprocess.run(cmd, check=True, **kw)


def version(cmd):
    try:
        out = subprocess.run(cmd, capture_output=True, text=True, input="", timeout=30)
        return (out.stdout + out.stderr).strip().splitlines()[0]
    except Exception as e:  # The tool is missing.
        return "missing (%s)" % e


def cpu_model():
    try:
        with open("/proc/cpuinfo") as f:
            for line in f:
                if line.startswith("model name"):
                    return line.split(":", 1)[1].strip()
    except OSError:
        pass
    return platform.processor() or platform.machine()


def loadavg():
    try:
        return "%.1f %.1f %.1f" % os.getloadavg()
    except OSError:
        return "unknown"


def governors():
    """Gives the set of cpufreq governors of the CPUs, or "unknown"."""
    base = "/sys/devices/system/cpu"
    found = set()
    try:
        for name in os.listdir(base):
            p = os.path.join(base, name, "cpufreq", "scaling_governor")
            if os.path.exists(p):
                with open(p) as f:
                    found.add(f.read().strip())
    except OSError:
        pass
    return ",".join(sorted(found)) or "unknown"


def cpu_times():
    """Gives {pid: (user and system ticks, uid, command)} for each process."""
    out = {}
    for pid in os.listdir("/proc"):
        if not pid.isdigit():
            continue
        try:
            with open("/proc/%s/stat" % pid) as f:
                st = f.read()
            uid = os.stat("/proc/" + pid).st_uid
        except OSError:
            continue
        comm = st[st.index("(") + 1:st.rindex(")")]
        rest = st[st.rindex(")") + 2:].split()
        out[int(pid)] = (int(rest[11]) + int(rest[12]), uid, comm)
    return out


def busy_processes(seconds=2.0):
    """Gives the processes other than this one that used more than
    MAX_PROC_CPU of one CPU over a sample of SECONDS."""
    if not os.path.isdir("/proc"):
        return []
    hz = os.sysconf("SC_CLK_TCK")
    a = cpu_times()
    time.sleep(seconds)
    b = cpu_times()
    me = os.getpid()
    busy = []
    for pid, (ticks, uid, comm) in b.items():
        if pid == me or pid not in a:
            continue
        share = (ticks - a[pid][0]) / hz / seconds
        if share > MAX_PROC_CPU:
            busy.append((share, pid, uid, comm))
    return sorted(busy, reverse=True)


def preflight(force, wait):
    """Stops the run when the machine is not quiet, unless FORCE. It
    checks again each 15 seconds for at most WAIT seconds, so that the
    load of the input files and of the builds can fall."""
    end = time.monotonic() + wait
    while True:
        problems = quiet_problems()
        if not problems or force or time.monotonic() >= end:
            break
        print("pre-flight: %s; checking again in 15 s" % problems[0])
        time.sleep(15)
    gov = governors()
    if gov not in ("performance", "unknown"):
        print("note: the CPU governor is %s; 'performance' gives steadier times" % gov)
    for p in problems:
        print("pre-flight: " + p)
    if problems and not force:
        sys.exit("pre-flight: the machine is not quiet. Stop the processes above, or give --force.")
    return problems


def quiet_problems():
    """Gives the reasons that the machine is not quiet."""
    problems = []
    try:
        load1 = os.getloadavg()[0]
        if load1 > MAX_LOAD:
            problems.append("the 1-minute load average is %.2f, over %.1f" % (load1, MAX_LOAD))
    except OSError:
        pass
    for share, pid, uid, comm in busy_processes():
        problems.append("process %d (%s, uid %d) uses %.0f %% of a CPU" % (pid, comm, uid, share * 100))
    return problems


def tcl_deps_path(folder):
    """Gives the TCLLIBPATH for a folder of Tcl packages: the folder and
    each folder in it, so that a package with no pkgIndex.tcl at its top,
    such as the modules of tcllib, is found."""
    folder = os.path.abspath(folder)
    dirs = [folder] + sorted(os.path.join(folder, n) for n in os.listdir(folder)
                             if os.path.isdir(os.path.join(folder, n)))
    return " ".join("{%s}" % d for d in dirs)


def tcl_package_versions(tclsh, env):
    """Gives the versions of the packages of TCL_DEPS that tclsh loads,
    or the error of each one."""
    out = []
    for task, (pkg, _) in sorted(TCL_DEPS.items()):
        r = subprocess.run([tclsh], input="puts [package require %s]" % pkg,
                           capture_output=True, text=True, env=env)
        v = r.stdout.strip() if r.returncode == 0 and r.stdout.strip() else None
        out.append((task, pkg, v, (r.stderr.strip().splitlines() or ["no output"])[0]))
    return out


def tclsh_list(words):
    """Gives the tclsh of each --tclsh word, as (language, path, patch level),
    the oldest first. A word is NAME=PATH or PATH."""
    out = []
    for w in words:
        name, _, path = w.rpartition("=") if "=" in w and not os.path.exists(w) else ("", "", w)
        r = subprocess.run([path], input="puts [info patchlevel]", capture_output=True, text=True)
        level = r.stdout.strip()
        if r.returncode != 0 or not level:
            sys.exit("%s gives no version: %s" % (path, r.stderr.strip()[:200]))
        name = name or ".".join(level.split(".")[:2])
        out.append(("tclsh" + name, path, level))
    if len({l for l, _, _ in out}) != len(out):
        sys.exit("two --tclsh have the same name: %s" % ", ".join(l for l, _, _ in out))
    return sorted(out, key=lambda t: [int(x) for x in re.findall(r"[0-9]+", t[2])])


def stale(binary, src):
    return not os.path.exists(binary) or os.path.getmtime(binary) < os.path.getmtime(src)


def build(tools):
    out = os.path.join(WORK, "bin")
    os.makedirs(out, exist_ok=True)
    env = dict(os.environ, GOFLAGS="-trimpath")
    for name in sorted(os.listdir(os.path.join(HERE, "go"))):
        if name.endswith(".go") and stale(os.path.join(out, "go-" + name[:-3]), os.path.join(HERE, "go", name)):
            sh(["nice", "-n", "19", tools["go"], "build", "-o", os.path.join(out, "go-" + name[:-3]), name],
               cwd=os.path.join(HERE, "go"), env=env)
    zsrc = [os.path.join(HERE, "zig", n) for n in sorted(os.listdir(os.path.join(HERE, "zig"))) if n.endswith(".zig")]
    zsrc.append(os.path.join(HERE, "load", "load.zig"))
    for src in zsrc:
        name = os.path.basename(src)[:-4]
        if stale(os.path.join(out, "zig-" + name), src):
            sh(["nice", "-n", "19", tools["zig"], "build-exe", "-OReleaseFast", "-femit-bin=" + os.path.join(out, "zig-" + name), src])
    return out


def script(lang, task):
    if lang.startswith("ztcl"):
        p = os.path.join(HERE, "ztcl", task + ".tcl")
        if os.path.exists(p):
            return p
    return os.path.join(HERE, "tcl", task + ".tcl")


def command(lang, task, arg, tools, bindir):
    """Gives the command of one run, or None when the language has no program for the task."""
    if (task, lang) in MISSING:
        return None
    allow = ZTCL_ALLOW_NET if task in ("http", "tls") else ZTCL_ALLOW
    if lang == "ztcl":
        # --tclsh: the words after the script are its argv, as in tclsh.
        return [tools["ztcl"], "--allow", allow, "--tclsh", script(lang, task)] + arg
    if lang == "ztcl-nojit":
        return [tools["ztcl"], "--no-jit", "--allow", allow, "--tclsh", script(lang, task)] + arg
    if lang.startswith("tclsh"):
        return [tools[lang], script(lang, task)] + arg
    if lang == "python":
        return [tools["python"], "-I", os.path.join(HERE, "py", task + ".py")] + arg
    if lang in ("go", "zig"):
        return [os.path.join(bindir, lang + "-" + task)] + arg
    raise ValueError(lang)


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def start_server(cmd, env, prefix):
    p = subprocess.Popen(prefix + cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=env)
    line = p.stdout.readline()
    if line.strip() != "ready":
        p.kill()
        raise RuntimeError("server did not start: %s %s" % (cmd, p.stderr.read()[:400]))
    return p


def run_once(lang, task, arg, tools, bindir, env, outpath, tls_ctx):
    """Runs one program once. Gives the measured value, or None."""
    if task == "http":
        port = str(free_port())
        cmd = command(lang, task, [port], tools, bindir)
        if cmd is None:
            return None
        senv = dict(env, GOMAXPROCS="1") if lang == "go" else env
        srv = start_server(cmd, senv, PIN)
        try:
            out = subprocess.run(AUX + [os.path.join(bindir, "zig-load"), port, arg[0]],
                                 capture_output=True, text=True, check=True, timeout=float(arg[0]) + 60)
            with open(outpath, "w") as f:
                f.write("ok\n")
            return float(out.stdout.strip())
        finally:
            srv.kill()
            srv.wait()
    if task == "tls":
        arg = [tls_ctx["port"], tls_ctx["ca"]] + arg
    cmd = command(lang, task, arg, tools, bindir)
    if cmd is None:
        return None
    with open(outpath, "wb") as out:
        t0 = time.perf_counter_ns()
        r = subprocess.run(PIN + cmd, stdout=out, stderr=subprocess.PIPE, env=env)
        t1 = time.perf_counter_ns()
    if r.returncode != 0:
        raise RuntimeError("%s %s failed: %s" % (lang, task, r.stderr.decode(errors="replace")[:600]))
    return (t1 - t0) / 1e6


def digest(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for b in iter(lambda: f.read(1 << 20), b""):
            h.update(b)
    return h.hexdigest()


def check_outputs(task, outs):
    """Stops the run when two languages give different output for a task."""
    ds = {lang: digest(p) for lang, p in outs.items()}
    if len(set(ds.values())) > 1:
        lines = []
        for lang, p in outs.items():
            with open(p, "rb") as f:
                lines.append("  %-11s %s %r" % (lang, ds[lang][:12], f.read(160)))
        sys.exit("different output for %s:\n%s" % (task, "\n".join(lines)))


def quartiles(xs):
    if len(xs) < 4:
        return min(xs), max(xs)
    q = statistics.quantiles(xs, n=4, method="inclusive")
    return q[0], q[2]


def spread(xs):
    """Gives the interquartile range of XS as a share of its median."""
    q1, q3 = quartiles(xs)
    m = statistics.median(xs)
    return (q3 - q1) / m if m else 0.0


def main():
    global PIN, AUX
    ap = argparse.ArgumentParser()
    ap.add_argument("--check", action="store_true", help="small inputs, one round, output check only")
    ap.add_argument("--only", help="a comma-separated list of tasks")
    ap.add_argument("--langs", default=",".join(LANGS))
    ap.add_argument("--min-rounds", type=int, default=5)
    ap.add_argument("--max-rounds", type=int, default=15)
    ap.add_argument("--rounds", type=int, help="run exactly this count of rounds (sets --min-rounds and --max-rounds)")
    ap.add_argument("--warmup", type=int, default=1, help="rounds before the measured rounds, with no kept times (default 1)")
    ap.add_argument("--target", type=float, default=0.05, help="the largest IQR / median to stop at")
    ap.add_argument("--force", action="store_true", help="run when the pre-flight check finds load")
    ap.add_argument("--wait-quiet", type=int, default=300, metavar="SECONDS",
                    help="how long the pre-flight check waits for the load to fall (default 300)")
    ap.add_argument("--taskset", metavar="CPUS", help="pin each measured program to these CPUs with taskset -c, such as 2")
    ap.add_argument("--taskset-aux", metavar="CPUS", help="pin the load client and the TLS server to these CPUs, such as 3")
    ap.add_argument("--ztcl", default=os.path.join(ROOT, "zig-out", "bin", "ztcl"))
    ap.add_argument("--tclsh", action="append", metavar="[NAME=]PATH",
                    help="a tclsh to compare, more than once for more releases (default: tclsh on the PATH)")
    ap.add_argument("--python", default=sys.executable)
    ap.add_argument("--go", default=shutil.which("go") or "go")
    ap.add_argument("--zig", default=shutil.which("zig") or "zig")
    ap.add_argument("--tcl-deps", action="append", metavar="[NAME=]DIR",
                    help="a folder of Tcl packages (tcllib, tcltls) for the json and tls tasks of tclsh;"
                         " NAME= gives it to the tclsh of that name only, since a tcltls binary loads in one release")
    ap.add_argument("--tcllib", help="the old form of --tcl-deps: a folder for TCLLIBPATH")
    ap.add_argument("--out", default=os.path.join(HERE, "results.tsv"))
    a = ap.parse_args()
    if a.rounds:
        a.min_rounds = a.max_rounds = a.rounds
    tools = {"ztcl": a.ztcl, "python": a.python, "go": a.go, "zig": a.zig}
    tclshs = tclsh_list(a.tclsh or [shutil.which("tclsh") or "tclsh"]) if "tclsh" in a.langs.split(",") else []
    for lang, path, _ in tclshs:
        tools[lang] = path
    langs = []
    for l in a.langs.split(","):
        langs += [t[0] for t in tclshs] if l == "tclsh" else [l]
    tasks = a.only.split(",") if a.only else list(TASKS)
    scale = 0.01 if a.check else 1.0
    if a.taskset:
        PIN = ["taskset", "-c", a.taskset] + PIN
    if a.taskset_aux:
        AUX = ["taskset", "-c", a.taskset_aux] + AUX

    data = os.path.join(WORK, "data-%g" % scale)
    if not os.path.exists(os.path.join(data, "done")):
        sh(["nice", "-n", "19", sys.executable, "-I", os.path.join(HERE, "gen.py"), data, str(scale)])
        open(os.path.join(data, "done"), "w").close()
    bindir = build(tools)
    # After the input files and the builds, so that their load is not in the rounds.
    problems = [] if a.check else preflight(a.force, a.wait_quiet)
    env = dict(os.environ)
    env.pop("TCLLIBPATH", None)
    # The folder of packages of each tclsh: NAME=DIR for the tclsh of that
    # name, and a DIR with no name for each other tclsh.
    deps = {}
    for w in a.tcl_deps or []:
        name, _, folder = w.rpartition("=") if "=" in w and not os.path.isdir(w) else ("", "", w)
        if name and "tclsh" + name not in tools:
            sys.exit("--tcl-deps %s: no --tclsh has the name %s" % (w, name))
        deps["tclsh" + name if name else ""] = tcl_deps_path(folder)
    lang_env = {}
    tclsh_lines = []
    for lang, path, level in tclshs:
        e = dict(env)
        if lang in deps or "" in deps:
            e["TCLLIBPATH"] = deps.get(lang, deps.get(""))
        elif a.tcllib:
            e["TCLLIBPATH"] = a.tcllib
        lang_env[lang] = e
        line = level
        for task, pkg, v, err in tcl_package_versions(path, e):
            if v is None:
                MISSING[(task, lang)] = TCL_DEPS[task][1]
                if "TCLLIBPATH" in e:
                    sys.exit("%s cannot load the package %s from %s: %s" % (path, pkg, e["TCLLIBPATH"], err))
            else:
                line += ", %s %s" % (pkg, v)
        tclsh_lines.append("%s\t%s" % (lang, line))
    outdir = os.path.join(WORK, "out")
    os.makedirs(outdir, exist_ok=True)

    tls_ctx = None
    tls_srv = None
    if "tls" in tasks:
        tls_ctx = {"port": str(free_port()), "ca": os.path.join(WORK, "ca.pem")}
        tls_srv = start_server([os.path.join(bindir, "go-tlsserver"), tls_ctx["port"], WORK], env, AUX)

    try:
        affinity = len(os.sched_getaffinity(0))
    except AttributeError:
        affinity = os.cpu_count()
    env_lines = [
        "date\t%s" % time.strftime("%Y-%m-%d %H:%M %Z"),
        "cpu\t%s, %d logical CPUs" % (cpu_model(), os.cpu_count()),
        "nproc\t%d" % affinity,
        "os\t%s %s" % (platform.system(), platform.release()),
        "kernel\t%s" % " ".join(platform.uname()[2:4]),
        "governor\t%s" % governors(),
        "load_start\t%s" % loadavg(),
        "preflight\t%s" % ("; ".join(problems) if problems else "quiet"),
        "ztcl\t" + subprocess.run([a.ztcl, "--allow", "channels", "--tclsh"], input="puts [info patchlevel]", capture_output=True, text=True).stdout.strip()
        + ", commit " + subprocess.run(["git", "-C", ROOT, "rev-parse", "--short", "HEAD"], capture_output=True, text=True).stdout.strip(),
    ] + tclsh_lines + ([
        "baseline\t%s" % tclshs[-1][0]] if tclshs else []) + [
        "python\t%s" % version([a.python, "-V"]),
        "go\t%s" % version([a.go, "version"]),
        "zig\t%s" % version([a.zig, "version"]),
        "nice\t10 for each run, 19 for the builds",
        "taskset\t%s" % ("programs on CPU %s, helpers on CPU %s" % (a.taskset or "any", a.taskset_aux or "any")),
        "warmup\t%d rounds, not kept" % (0 if a.check else a.warmup),
    ]

    samples = {(t, l): [] for t in tasks for l in langs if command(l, t, [], tools, bindir) is not None}
    rng = random.Random(7)
    warm = 0 if a.check else a.warmup
    rounds = 1 if a.check else a.max_rounds
    try:
        for rnd in range(-warm, rounds):
            order = list(samples)
            rng.shuffle(order)
            outs = {}
            for task, lang in order:
                arg = TASKS[task][3] if a.check else TASKS[task][2]
                arg = [data] if arg is None and task not in ("hello",) else ([] if arg is None else [arg])
                outpath = os.path.join(outdir, "%s.%s.out" % (task, lang))
                v = run_once(lang, task, arg, tools, bindir, lang_env.get(lang, env), outpath, tls_ctx)
                if rnd >= 0:
                    samples[(task, lang)].append(v)
                outs.setdefault(task, {})[lang] = outpath
            if rnd == -warm:
                for task, o in outs.items():
                    check_outputs(task, o)
                print("round %s: the outputs agree for each task" % ("1" if warm == 0 else "warm-up 1"))
            if rnd < 0:
                print("warm-up round %d, load %s" % (rnd + warm + 1, loadavg()))
                continue
            env_lines.append("load_round_%d\t%s" % (rnd + 1, loadavg()))
            if rnd + 1 >= a.min_rounds:
                worst = max(spread(xs) for xs in samples.values())
                print("round %d: largest IQR / median %.1f %%, load %s" % (rnd + 1, worst * 100, loadavg()))
                if worst <= a.target:
                    break
            else:
                print("round %d, load %s" % (rnd + 1, loadavg()))
    finally:
        if tls_srv:
            tls_srv.kill()
    if a.check:
        for (task, lang), xs in sorted(samples.items()):
            print("%-9s %-11s %10.1f %s" % (task, lang, xs[0], TASKS[task][1]))
        return
    env_lines.append("load_end\t%s" % loadavg())
    with open(a.out, "w") as f:
        f.write("# The results of bench/compare/run.py. One row for each task and language.\n")
        for line in env_lines:
            f.write("# %s\n" % line)
        for (t, l), why in MISSING.items():
            f.write("# missing\t%s\t%s\t%s\n" % (t, l, why))
        f.write("task\tfamily\tlang\tunit\tmedian\tq1\tq3\tmin\tmax\truns\n")
        for (task, lang), xs in samples.items():
            q1, q3 = quartiles(xs)
            f.write("%s\t%s\t%s\t%s\t%.3f\t%.3f\t%.3f\t%.3f\t%.3f\t%d\n" % (
                task, TASKS[task][0], lang, TASKS[task][1], statistics.median(xs), q1, q3, min(xs), max(xs), len(xs)))
    print("%-9s %-11s %12s %7s %12s %12s %4s" % ("task", "lang", "median", "IQR %", "min", "max", "runs"))
    for (task, lang), xs in samples.items():
        print("%-9s %-11s %12.1f %7.1f %12.1f %12.1f %4d" % (
            task, lang, statistics.median(xs), spread(xs) * 100, min(xs), max(xs), len(xs)))
    print(a.out)


if __name__ == "__main__":
    main()
