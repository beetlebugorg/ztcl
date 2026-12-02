# Builds the runner with -Dcheck-caches and runs the differential test
# with it (method 2 of docs/dev/fast-path-proofs.md). A cache hit that
# differs from a fresh computation stops the runner, and the test
# reports the case.
#
#   sh tools/check-caches.sh [tclsh]
set -eu
zig=${ZIG:-zig}
tclsh=${1:-tclsh8.6}
$zig build -Dcheck-caches=true --prefix zig-out-caches --summary line
python3 -I tools/diff-tclsh.py -r "$PWD/zig-out-caches/bin/ztcl" -t "$tclsh" -n 100 -s 1
