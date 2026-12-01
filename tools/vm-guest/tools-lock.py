"""Makes tools.lock, the pinned packages of the tools disk of the guest
image (docs/dev/vm-image.md): Alpine packages of the musl C library, bash,
git, and the root certificates, with their dependencies, for arm64 and
x86_64.

    python3 -I tools/vm-guest/tools-lock.py > tools/vm-guest/tools.lock

It needs openssl and the network. For each architecture it checks the
chain of Alpine:

1. The signature of APKINDEX.tar.gz with the key of alpine-keys/ that
   it names (RSA with SHA-1 over the gzip streams after the first), and
   the SHA-256 of that key file against KEYS below.
2. For each package, the SHA-1 of its control stream against the field
   C: of the index.
3. The SHA-256 of its data stream against `datahash` of its .PKGINFO.

The lock then has the SHA-256 of each package file, and tools-disk.sh
checks only that. A package of the license files (NAME-doc of the origin)
goes with each origin that has one; the disk keeps only its
usr/share/licenses.

SPDX-License-Identifier: BSD-2-Clause
"""
import base64, gzip, hashlib, io, os, subprocess, sys, tarfile, tempfile, urllib.request, zlib

BRANCH = "v3.24"
MIRROR = "https://dl-cdn.alpinelinux.org/alpine"
WANT = ["musl", "bash", "git", "ca-certificates-bundle"]
# The packages of the root disk: BusyBox, static with musl.
ROOT = ["busybox-static"]
ARCHS = {"arm64": "aarch64", "x86_64": "x86_64"}
HERE = os.path.dirname(os.path.abspath(__file__))
# The keys of alpine-keys in aports (main/alpine-keys), by file name.
KEYS = {
    "alpine-devel@lists.alpinelinux.org-616ae350.rsa.pub": "d11f6b21c61b4274e182eb888883a8ba8acdbf820dcc7a6d82a7d9fc2fd2836d",
    "alpine-devel@lists.alpinelinux.org-6165ee59.rsa.pub": "207e4696d3c05f7cb05966aee557307151f1f00217af4143c1bcaf33b8df733f",
}


def get(url):
    with urllib.request.urlopen(url, timeout=120) as r:
        return r.read()


def streams(data, n):
    """The first n gzip streams of data, as raw compressed bytes."""
    out, rest = [], data
    for _ in range(n - 1):
        d = zlib.decompressobj(16 + zlib.MAX_WBITS)
        d.decompress(rest)
        used = len(rest) - len(d.unused_data)
        out.append(rest[:used])
        rest = d.unused_data
    out.append(rest)
    return out


def untar(gz):
    return tarfile.open(fileobj=io.BytesIO(gzip.decompress(gz)), mode="r:", ignore_zeros=True)


def check_sig(sig_stream, signed, what):
    t = untar(sig_stream)
    m = t.getmembers()[0]
    name = m.name.removeprefix(".SIGN.RSA.")
    if name not in KEYS:
        sys.exit(f"{what}: signed with an unknown key {name}")
    key = os.path.join(HERE, "alpine-keys", name)
    if hashlib.sha256(open(key, "rb").read()).hexdigest() != KEYS[name]:
        sys.exit(f"{what}: the key file {name} changed")
    with tempfile.TemporaryDirectory() as d:
        open(f"{d}/sig", "wb").write(t.extractfile(m).read())
        open(f"{d}/data", "wb").write(signed)
        r = subprocess.run(["openssl", "dgst", "-sha1", "-verify", key, "-signature", f"{d}/sig", f"{d}/data"], capture_output=True)
        if r.returncode != 0:
            sys.exit(f"{what}: bad signature")


def index(arch):
    raw = get(f"{MIRROR}/{BRANCH}/main/{arch}/APKINDEX.tar.gz")
    sig, signed = streams(raw, 2)
    check_sig(sig, signed, f"APKINDEX {arch}")
    text = untar(signed).extractfile("APKINDEX").read().decode()
    pkgs, provides = {}, {}
    for block in text.strip().split("\n\n"):
        d = {}
        for line in block.splitlines():
            k, _, v = line.partition(":")
            d[k] = v
        pkgs[d["P"]] = d
        provides.setdefault(d["P"], d["P"])
        for p in d.get("p", "").split():
            provides.setdefault(p.split("=")[0], d["P"])
    return pkgs, provides


def resolve(pkgs, provides, want):
    seen, order = set(), []

    def visit(n):
        if n.startswith("!"):
            return
        for op in "<>=~":
            n = n.split(op)[0]
        n = provides.get(n)
        if n is None or n in seen:
            return
        seen.add(n)
        for d in pkgs[n].get("D", "").split():
            visit(d)
        order.append(n)

    for w in want:
        visit(w)
    return order


def fetch(arch, d):
    name = f"{d['P']}-{d['V']}.apk"
    data = get(f"{MIRROR}/{BRANCH}/main/{arch}/{name}")
    _, control, payload = streams(data, 3)
    c = "Q1" + base64.b64encode(hashlib.sha1(control).digest()).decode()
    if c != d["C"]:
        sys.exit(f"{name}: the control stream does not match the index")
    info = untar(control).extractfile(".PKGINFO").read().decode()
    want = [l.split(" = ", 1)[1] for l in info.splitlines() if l.startswith("datahash = ")]
    if want != [hashlib.sha256(payload).hexdigest()]:
        sys.exit(f"{name}: the data stream does not match its datahash")
    commit = [l.split(" = ", 1)[1] for l in info.splitlines() if l.startswith("commit = ")]
    if len(commit) != 1:
        sys.exit(f"{name}: no aports commit in .PKGINFO")
    return commit[0], hashlib.sha256(data).hexdigest()


def main():
    print(f"# The packages of the tools disk (tools/vm-guest/tools-lock.py made it).")
    print(f"# pkg ARCH NAME VERSION LICENSE ORIGIN APORTS-COMMIT SHA256, and doc for")
    print(f"# the package of the license files of an origin; root for a package of")
    print(f"# the root disk.")
    print(f"branch {BRANCH}")
    for arch, a in ARCHS.items():
        pkgs, provides = index(a)
        origins = []
        for n in resolve(pkgs, provides, ROOT):
            d = pkgs[n]
            commit, sha = fetch(a, d)
            print(f"root {arch} {n} {d['V']} {d.get('L', '').replace(' ', '_')} {d['o']} {commit} {sha}")
            if d["o"] not in origins:
                origins.append(d["o"])
        for n in resolve(pkgs, provides, WANT):
            d = pkgs[n]
            commit, sha = fetch(a, d)
            print(f"pkg {arch} {n} {d['V']} {d.get('L', '').replace(' ', '_')} {d['o']} {commit} {sha}")
            if d["o"] not in origins:
                origins.append(d["o"])
        for o in origins:
            doc = pkgs.get(o + "-doc")
            if doc:
                commit, sha = fetch(a, doc)
                print(f"doc {arch} {doc['P']} {doc['V']} - {o} {commit} {sha}")


main()
