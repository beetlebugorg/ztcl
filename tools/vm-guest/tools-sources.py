"""Collects the source of each package of the tools disk, for the release
page of a guest image (docs/dev/vm-image-sources.md):

    python3 -I tools/vm-guest/tools-sources.py OUT

For each origin and aports commit of tools.lock, it reads the APKBUILD of
main/ORIGIN at that commit of aports, reads its sha512sums block (the
name and the SHA-512 of each source file), and downloads each file: from
the distfiles mirror of the branch of Alpine for an upstream file, or
from aports at that commit for a file of the package folder. Each file
must match its SHA-512. OUT gets one folder ORIGIN-COMMIT for each, and
SOURCES.txt with the list. The script runs no code of an APKBUILD: it
only reads the block of hashes.

SPDX-License-Identifier: BSD-2-Clause
"""
import hashlib, os, re, sys, urllib.error, urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
APORTS = "https://gitlab.alpinelinux.org/alpine/aports/-/raw"
DISTFILES = "https://distfiles.alpinelinux.org/distfiles"


def get(url):
    with urllib.request.urlopen(url, timeout=300) as r:
        return r.read()


def main(out):
    branch, pairs = None, []
    for line in open(os.path.join(HERE, "tools.lock")):
        f = line.split()
        if not f or f[0].startswith("#"):
            continue
        if f[0] == "branch":
            branch = f[1]
        elif f[0] in ("pkg", "doc", "root") and (f[5], f[6]) not in pairs:
            pairs.append((f[5], f[6]))
    os.makedirs(out, exist_ok=True)
    listing = [f"# The sources of the tools disk: Alpine {branch}, aports at the commit of each package.", ""]
    for origin, commit in sorted(pairs):
        if not re.fullmatch(r"[a-z0-9+._-]+", origin) or not re.fullmatch(r"[0-9a-f]{40}", commit):
            sys.exit(f"bad origin or commit: {origin} {commit}")
        folder = os.path.join(out, f"{origin}-{commit[:12]}")
        os.makedirs(folder, exist_ok=True)
        base = f"{APORTS}/{commit}/main/{origin}"
        apkbuild = get(f"{base}/APKBUILD")
        open(os.path.join(folder, "APKBUILD"), "wb").write(apkbuild)
        m = re.search(r'^sha512sums="(.*?)"', apkbuild.decode(), re.S | re.M)
        if not m:
            sys.exit(f"{origin}: no sha512sums in APKBUILD")
        listing.append(f"{origin} {commit} {base}/APKBUILD")
        for entry in m.group(1).strip().splitlines():
            want, name = entry.split()
            if "/" in name or name.startswith("."):
                sys.exit(f"{origin}: bad file name {name}")
            try:
                data = get(f"{DISTFILES}/{branch}/{name}")
                where = f"{DISTFILES}/{branch}/{name}"
            except urllib.error.HTTPError:
                data = get(f"{base}/{name}")
                where = f"{base}/{name}"
            if hashlib.sha512(data).hexdigest() != want:
                sys.exit(f"{origin}: {name} does not match its SHA-512")
            open(os.path.join(folder, name), "wb").write(data)
            listing.append(f"  {name} sha512:{want} {where}")
    open(os.path.join(out, "SOURCES.txt"), "w").write("\n".join(listing) + "\n")


if len(sys.argv) != 2:
    sys.exit("usage: tools-sources.py OUT")
main(sys.argv[1])
