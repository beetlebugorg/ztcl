#!/bin/sh
# Makes the zone data of the build (src/tzdata/zones.bin and
# src/tzdata/VERSION) from a signed release of tzdata:
#
#   tools/tzdata-update.sh VERSION      for example 2026f
#
# It fetches tzcode and tzdata of VERSION and their signatures from IANA,
# checks each signature with the key of the tz project, builds zic with
# the C compiler of Zig, runs `zic -b slim` on the data files of a
# standard install, and packs the result with tools/tzpack.zig. It needs
# curl, gpg, tar, and zig, on Linux or macOS. The data of tzdata and the
# files of zic are in the public domain.
set -eu
[ $# -eq 1 ] || { echo "usage: tools/tzdata-update.sh VERSION" >&2; exit 2; }
v=$1
case $v in [0-9][0-9][0-9][0-9][a-z]) ;; *) echo "tzdata-update: a version is a year and a letter, such as 2026f" >&2; exit 2 ;; esac
root=$(cd "$(dirname "$0")/.." && pwd)
# The key of the tz project (Paul Eggert), by its full fingerprint.
key=7E3792A9D8ACF7D633BC1588ED97E90E62AA7E34
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
for f in "tzcode$v.tar.gz" "tzdata$v.tar.gz"; do
    curl -sSfL --retry 3 -O "https://data.iana.org/time-zones/releases/$f"
    curl -sSfL --retry 3 -O "https://data.iana.org/time-zones/releases/$f.asc"
done
export GNUPGHOME="$work/gnupg"
mkdir -m 700 "$GNUPGHOME"
curl -sSfL --retry 3 "https://keys.openpgp.org/vks/v1/by-fingerprint/$key" > key.asc
gpg --batch --quiet --import key.asc
for f in "tzcode$v.tar.gz" "tzdata$v.tar.gz"; do
    # VALIDSIG names the fingerprint of the key of a good signature.
    gpg --batch --status-fd 1 --verify "$f.asc" "$f" 2>/dev/null | grep -q "VALIDSIG $key" ||
        { echo "tzdata-update: $f has no good signature of the key $key" >&2; exit 1; }
done
mkdir src
tar -xzf "tzcode$v.tar.gz" -C src
tar -xzf "tzdata$v.tar.gz" -C src
# The two headers that the Makefile of tzcode writes.
printf 'static char const PKGVERSION[]="(tzcode) ";\nstatic char const TZVERSION[]="%s";\nstatic char const REPORT_BUGS_TO[]="tz@iana.org";\n' "$v" > src/version.h
printf '#ifndef TZDEFAULT\n# define TZDEFAULT "/etc/localtime"\n#endif\n#ifndef TZDIR\n# define TZDIR "/usr/share/zoneinfo"\n#endif\n' > src/tzdir.h
zig cc -O2 -o src/zic src/zic.c -DHAVE_GETTEXT=0
# The data files of `make install`: TDATA of the Makefile of tzcode.
(cd src && ./zic -b slim -d "$work/out" africa antarctica asia australasia europe northamerica southamerica etcetera factory backward)
cd "$root"
zig build tzpack -- "$work/out" "$v" src/tzdata/zones.bin
printf '%s\n' "$v" > src/tzdata/VERSION
echo "tzdata-update: src/tzdata/zones.bin is tzdata $v"
