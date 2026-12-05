#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-2-Clause
"""Selects the jobs of ci.yml from the changed files of a pull request or a push.

Usage:
  tools/ci-paths.py select [--full] [--pr] [--github FILE] < files
  tools/ci-paths.py graph
  tools/ci-paths.py reach ROOT.zig

Each job of the table JOBS lists its Zig roots and its globs. The paths of
a job are the globs and each file that a root reaches through @import and
@embedFile. The tool reads these lines from the source: it needs no build.
A named import (@import("ztcl")) resolves through the table NAMED.

The rules, in this order:
1. A deep file selects each job: a file of DEEP, or a Zig file that more
   than DEEP_SHARE of the roots reach (the core of the interpreter).
2. A file in the paths of a job selects that job.
3. A file outside each job and outside QUIET selects each job, so that
   a missing path makes CI run more, never less.

The output has one line for each job: "run" with the file that selected
it, or "skip". With --github, the tool also writes NAME=true or
NAME=false for each job to FILE, in the format of $GITHUB_OUTPUT.
With --full, each job runs (the schedule and a full run by hand).
With --pr, only the quick gates of a pull request can run. Without
--pr, a gate with "pr_only" skips.
"""

import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

# The named modules of build.zig.
NAMED = {
    "ztcl": "src/ztcl.zig",
    "runner": "src/cli/main.zig",
    "h2": "src/h2/conn.zig",
    "tls_h2": "src/tls/h2.zig",
    "aio": "src/aio/aio.zig",
    "async": "src/wasi/async.zig",
    "p3": "src/wasi/p3.zig",
    "macho": "src/cli/macho.zig",
    "json_index": "src/json/index.zig",
    "json_x86": "src/crypto/x86_json.zig",
    "b64_simd": "src/crypto/b64_simd.zig",
    "bootconf": "src/image/bootconf.zig",
    "cmdline": "src/image/cmdline.zig",
}

# The files that select each job.
DEEP = [
    "build.zig",
    "build.zig.zon",
    ".github/workflows/**",
    ".github/actions/**",
    "tools/ci-paths.py",
]
# A Zig file that more than this share of the roots reach is deep.
DEEP_SHARE = 0.6

# Files that select no job: text for people, and files of other workflows.
QUIET = [
    "LICENSE",
    "licenses/**",
    ".github/ISSUE_TEMPLATE/**",
    ".github/DISCUSSION_TEMPLATE/**",
    "docs/dev/**",
    "specs/**",
    "ci/runner/**",
    "bench/**",
    "tools/bench*",
    "tools/vm-guest/**",
    "tools/vm-image-verify/**",
    ".gitignore",
    ".gitattributes",
    ".mcp.json",
    "AGENTS.md",
    "CLAUDE.md",
    "PROCESS.md",
    "WRITING.md",
    "DISCUSSIONS.md",
]

# The site and the pages of the commands.
DOCS = [
    "docs/**",
    "*.md",
    "changes/**",
    "tools/changelog.py",
    "examples/**",
    "tools/build-docs.py",
    "tools/compat-md.py",
    "tools/compat-chart.py",
    "tools/suite-md.py",
    "tools/suite-table.py",
    "tools/docs-requirements.txt",
    "tools/doc-*",
    "tools/ref*",
    "tools/cli-doc.tcl",
    "tools/wit-doc.tcl",
    "tools/observe-tui.tcl",
    "tools/docs-live.mjs",
    "tools/site-*",
    "tests/site.sh",
    "tests/targets.sh",
    "src/shell/reference.txt",
]
WEB = [
    "web/**",
    "npm/**",
    "wit/**",
    "enclave/**",
    "examples/web/**",
    "tests/web/**",
    "tools/wasm*",
    "tools/web*",
]
NATIVE_TESTS = [
    "tests/**",
    "tools/*.sh",
    "tools/*.tcl",
    "tools/*.py",
    "src/**/*.tcl",
    "packaging/**",
]

RUNNER = "src/cli/main.zig"

# The gates of ci.yml: each gate has its jobs, its Zig roots, and its globs.
# "pr" marks the quick gates that a pull request runs. A pull request
# skips the other gates: they run on a push to main and on the schedule.
# "pr_only" marks a gate that a push to main skips, because a bigger job
# of main tests the same.
JOBS = {
    "quick": {
        "jobs": "Quick check (format, build, unit tests)",
        "pr": True,
        "pr_only": True,
        "roots": [RUNNER, "src/ztcl.zig", "src/shell_tests.zig", "src/capi.zig"],
        "globs": ["src/**/*.zig", "tools/**/*.zig", "tests/**"],
    },
    "docs": {
        "jobs": "docs (the site, the reference checks)",
        "pr": True,
        "roots": [RUNNER, "src/wasm.zig", "src/wasm_shell.zig"],
        "globs": DOCS + WEB + ["tools/*.tcl"],
    },
    "code": {
        "jobs": "Check targets, iOS library",
        "roots": [RUNNER, "src/ztcl.zig", "src/capi.zig", "src/libztcl.zig"],
        "globs": ["src/**/*.zig", "packaging/**", "tests/targets.sh"],
    },
    "test": {
        "jobs": "Test, ztcl build, Android, Size cliffs",
        "roots": [RUNNER, "src/ztcl.zig", "src/shell_tests.zig", "src/capi.zig", "tools/boot/ztinit.zig"],
        "globs": ["src/**/*.zig"] + NATIVE_TESTS + ["tools/size-*", "tools/sqlite-*", "tools/tls-*", "tools/fetch-*"],
    },
    "doc_examples": {
        "jobs": "Doc examples",
        "roots": [RUNNER],
        "globs": DOCS + ["tools/*.tcl", "tools/*.py"],
    },
    "native": {
        "jobs": "JIT (ubuntu-24.04-arm), unit tests",
        "roots": [RUNNER, "src/ztcl.zig", "src/shell_tests.zig"],
        "globs": ["tests/jit/**", "tools/jit-*"],
    },
    "jit": {
        "jobs": "JIT (ubuntu-24.04-arm), differential test and fuzzer",
        "roots": ["src/jit.zig", "tools/jit-fuzz.zig"],
        "globs": ["src/jit/**", "src/vm.zig", "tests/jit/**", "tools/jit-*"],
    },
    "suite": {
        "jobs": "Tcl 8.6.16 suite",
        "roots": [RUNNER, "tools/suite_cmds.zig"],
        "globs": ["tools/suite*", "tests/tcl/**"],
    },
    "cext": {
        "jobs": "C packages (Linux, macOS)",
        "roots": ["src/libztcl.zig", "src/tclstub.zig", "src/cext_stubs.zig"],
        "globs": ["src/cext/**", "tests/cext/**", "tests/libztcl/**", "tools/cext/**", "tools/libztcl/**", "packaging/libztcl/**"],
    },
    "cext_wasm": {
        "jobs": "C packages (WebAssembly)",
        "roots": ["src/cext_stubs.zig", "src/wasm.zig"],
        "globs": ["src/cext/**", "tests/cext/**", "tools/cext/**"],
    },
    "wasm": {
        "jobs": "WebAssembly",
        "roots": ["src/wasm.zig", "src/wasm_shell.zig", "src/enclave_core.zig"],
        "globs": WEB,
    },
    "wasm_compile": {
        "jobs": "WebAssembly, compiled procs and point procs",
        "roots": ["src/wasm.zig", "src/point_rt.zig", "tools/point-wasm-ref.zig", "tools/point-rt-ref.zig"],
        "globs": ["src/wasm_aot/**", "tests/point/**", "tools/point*", "tools/wasm-aot*"],
    },
    "wasi": {
        "jobs": "WASI, Device examples",
        "roots": [RUNNER, "src/cli/wasi_run.zig", "src/wasi/p3.zig"],
        "globs": ["src/wasi/**", "wit/**", "tests/wasi*", "tools/wasi*", "tools/witgen/**", "examples/wasm/**", "tests/device-examples.sh"],
    },
    "wasm_engine": {
        "jobs": "wasm engine",
        "roots": [RUNNER, "src/wasm_spec.zig", "src/wasm_fuzz.zig"],
        "globs": ["src/wasmrt/**", "tests/wasm/**", "tests/wasm-spec.sh", "tools/cext/**"],
    },
}

IMPORT_RE = re.compile(r'@(?:import|embedFile)\("([^"]+)"\)')


def glob_re(pattern):
    out = ""
    i = 0
    while i < len(pattern):
        c = pattern[i]
        if pattern.startswith("**/", i):
            out += "(?:.*/)?"
            i += 3
            continue
        if pattern.startswith("**", i):
            out += ".*"
            i += 2
            continue
        out += "[^/]*" if c == "*" else "[^/]" if c == "?" else re.escape(c)
        i += 1
    return re.compile(out + "$")


def matcher(patterns):
    regs = [glob_re(p) for p in patterns]
    return lambda f: any(r.match(f) for r in regs)


_deps = {}


def deps(path):
    """The files that one file names in @import and @embedFile."""
    if path in _deps:
        return _deps[path]
    out = []
    try:
        with open(os.path.join(ROOT, path), encoding="utf-8", errors="replace") as fh:
            text = fh.read()
    except OSError:
        _deps[path] = out
        return out
    base = os.path.dirname(path)
    for name in IMPORT_RE.findall(text):
        if name in NAMED:
            out.append(NAMED[name])
        elif "/" in name or "." in name:
            p = os.path.normpath(os.path.join(base, name))
            if os.path.isfile(os.path.join(ROOT, p)):
                out.append(p)
    _deps[path] = out
    return out


_reach = {}


def reach(root):
    if root in _reach:
        return _reach[root]
    seen = set()
    todo = [root]
    while todo:
        f = todo.pop()
        if f in seen:
            continue
        seen.add(f)
        if f.endswith(".zig"):
            todo.extend(deps(f))
    _reach[root] = seen
    return seen


def all_roots():
    roots = []
    for job in JOBS.values():
        for r in job["roots"]:
            if r not in roots:
                roots.append(r)
    return roots


def deep_files():
    roots = all_roots()
    count = {}
    for r in roots:
        for f in reach(r):
            count[f] = count.get(f, 0) + 1
    return {f for f, n in count.items() if n > DEEP_SHARE * len(roots)}


def select(files, full):
    if full:
        return {name: "full run" for name in JOBS}
    deep = deep_files()
    is_deep = matcher(DEEP)
    is_quiet = matcher(QUIET)
    paths = {}
    for name, job in JOBS.items():
        files_of = set()
        for r in job["roots"]:
            files_of |= reach(r)
        paths[name] = (files_of, matcher(job["globs"]))
    why = {}
    for f in files:
        if is_deep(f) or f in deep:
            for name in JOBS:
                why.setdefault(name, f + " (deep)")
            continue
        hit = False
        for name, (files_of, glob) in paths.items():
            if f in files_of or glob(f):
                why.setdefault(name, f)
                hit = True
        if not hit and not is_quiet(f):
            for name in JOBS:
                why.setdefault(name, f + " (in no map)")
    return why


def main(argv):
    if len(argv) >= 2 and argv[1] == "graph":
        roots = all_roots()
        for r in roots:
            print(f"{len(reach(r)):5d} {r}")
        deep = sorted(deep_files())
        print(f"deep: {len(deep)} files reached by more than {DEEP_SHARE:.0%} of {len(roots)} roots")
        for f in deep:
            print("  " + f)
        return 0
    if len(argv) == 3 and argv[1] == "reach":
        for f in sorted(reach(argv[2])):
            print(f)
        return 0
    if len(argv) < 2 or argv[1] != "select":
        print(__doc__.strip(), file=sys.stderr)
        return 2
    full = "--full" in argv
    pr = "--pr" in argv
    out = None
    if "--github" in argv:
        out = argv[argv.index("--github") + 1]
    files = [] if full else [l.strip() for l in sys.stdin if l.strip()]
    why = select(files, full)
    lines = []
    for name, job in JOBS.items():
        run = name in why
        if not run:
            state = "skip  (no change in its paths)"
        elif pr and not job.get("pr"):
            run = False
            state = f"skip  (main and the schedule only; {why[name]})"
        elif not pr and not full and job.get("pr_only"):
            run = False
            state = "skip  (pull requests only)"
        else:
            state = f"run   {why[name]}"
        print(f"{name:13s} {state}   [{job['jobs']}]")
        lines.append(f"{name}={'true' if run else 'false'}")
    if out:
        with open(out, "a", encoding="utf-8") as fh:
            fh.write("\n".join(lines) + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
