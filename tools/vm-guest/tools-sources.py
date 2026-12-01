"""Collects the source of each package of the tools disk, for the release
page of a guest image (docs/dev/vm-image-sources.md):

    python3 -I tools/vm-guest/tools-sources.py OUT
    python3 -I tools/vm-guest/tools-sources.py --licenses DIR OUT

For each origin and aports commit of tools.lock, it reads the APKBUILD of
main/ORIGIN at that commit of aports, reads its sha512sums block (the
name and the SHA-512 of each source file), and downloads each file: from
the distfiles mirror of the branch of Alpine for an upstream file, or
from aports at that commit for a file of the package folder. Each file
must match its SHA-512. OUT gets one folder ORIGIN-COMMIT for each, and
SOURCES.txt with the list. The script runs no code of an APKBUILD: it
only reads the block of hashes.

The packages of Alpine have no license files, so with --licenses the
script also copies the license files of each upstream archive (COPYING,
LICENSE, COPYRIGHT, NOTICE, and their forms, at most two folders deep)
into DIR/ORIGIN/, and the pinned text of LICENSE_TEXTS for an origin with
none. tools-disk.sh puts DIR on the tools disk in /usr/share/licenses.

SPDX-License-Identifier: BSD-2-Clause
"""
import hashlib, os, re, sys, tarfile, urllib.error, urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
# aports: the mirror of Alpine on GitHub first, then its GitLab, which
# refuses some automated downloads (HTTP 418 on the runners of CI). Each
# file is checked by its hash, so the mirror needs no trust.
APORTS = ["https://raw.githubusercontent.com/alpinelinux/aports", "https://gitlab.alpinelinux.org/alpine/aports/-/raw"]
DISTFILES = "https://distfiles.alpinelinux.org/distfiles"
LICENSE_NAME = re.compile(r"^(copying|license|licence|copyright|notice|unlicense)([._-].*)?$", re.I)
ARCHIVE = re.compile(r"\.(tar\.(gz|xz|bz2)|tgz)$")
# The license text of an origin whose source has no license file.
LICENSE_TEXTS = {
    "ca-certificates": [("MPL-2.0.txt", "https://www.mozilla.org/media/MPL/2.0/index.txt", "3f3d9e0024b1921b067d6f7f88deb4a60cbe7a78e76c64e3f1d7fc3b779b9d04")],
}


def licenses(origin, folder, out):
    """The license files of the archives of `folder`, into out/origin."""
    dest = os.path.join(out, origin)
    n = 0
    for name in sorted(os.listdir(folder)):
        if not ARCHIVE.search(name):
            continue
        with tarfile.open(os.path.join(folder, name)) as t:
            for m in t.getmembers():
                parts = m.name.split("/")
                if not m.isfile() or len(parts) > 3 or ".." in parts or not LICENSE_NAME.match(parts[-1]):
                    continue
                target = os.path.join(dest, *parts[1:])
                os.makedirs(os.path.dirname(target), exist_ok=True)
                with t.extractfile(m) as src, open(target, "wb") as f:
                    f.write(src.read())
                n += 1
    for fname, url, want in LICENSE_TEXTS.get(origin, []):
        data = get(url)
        if hashlib.sha256(data).hexdigest() != want:
            sys.exit(f"{origin}: {fname} does not match its SHA-256")
        os.makedirs(dest, exist_ok=True)
        open(os.path.join(dest, fname), "wb").write(data)
        n += 1
    if n == 0:
        sys.exit(f"{origin}: no license file in its source")


def get(url):
    req = urllib.request.Request(url, headers={"User-Agent": "ztcl-tools-sources"})
    with urllib.request.urlopen(req, timeout=300) as r:
        return r.read()


def aports(commit, path):
    """A file of aports at a commit, and its URL."""
    last = None
    for base in APORTS:
        url = f"{base}/{commit}/{path}"
        try:
            return get(url), url
        except urllib.error.HTTPError as e:
            last = e
    raise last


def main(out, lic):
    branch, pairs = None, []
    for line in open(os.path.join(HERE, "tools.lock")):
        f = line.split()
        if not f or f[0].startswith("#"):
            continue
        if f[0] == "branch":
            branch = f[1]
        elif f[0] in ("pkg", "root") and (f[5], f[6]) not in pairs:
            pairs.append((f[5], f[6]))
    os.makedirs(out, exist_ok=True)
    listing = [f"# The sources of the tools disk: Alpine {branch}, aports at the commit of each package.", ""]
    for origin, commit in sorted(pairs):
        if not re.fullmatch(r"[a-z0-9+._-]+", origin) or not re.fullmatch(r"[0-9a-f]{40}", commit):
            sys.exit(f"bad origin or commit: {origin} {commit}")
        folder = os.path.join(out, f"{origin}-{commit[:12]}")
        os.makedirs(folder, exist_ok=True)
        apkbuild, apkbuild_url = aports(commit, f"main/{origin}/APKBUILD")
        open(os.path.join(folder, "APKBUILD"), "wb").write(apkbuild)
        m = re.search(r'^sha512sums="(.*?)"', apkbuild.decode(), re.S | re.M)
        if not m:
            sys.exit(f"{origin}: no sha512sums in APKBUILD")
        listing.append(f"{origin} {commit} {apkbuild_url}")
        for entry in m.group(1).strip().splitlines():
            want, name = entry.split()
            if "/" in name or name.startswith("."):
                sys.exit(f"{origin}: bad file name {name}")
            try:
                data = get(f"{DISTFILES}/{branch}/{name}")
                where = f"{DISTFILES}/{branch}/{name}"
            except urllib.error.HTTPError:
                data, where = aports(commit, f"main/{origin}/{name}")
            if hashlib.sha512(data).hexdigest() != want:
                sys.exit(f"{origin}: {name} does not match its SHA-512")
            open(os.path.join(folder, name), "wb").write(data)
            listing.append(f"  {name} sha512:{want} {where}")
        if lic:
            licenses(origin, folder, lic)
    open(os.path.join(out, "SOURCES.txt"), "w").write("\n".join(listing) + "\n")


args = sys.argv[1:]
lic = None
if len(args) == 3 and args[0] == "--licenses":
    lic, args = args[1], args[2:]
if len(args) != 1:
    sys.exit("usage: tools-sources.py ?--licenses DIR? OUT")
main(args[0], lic)
