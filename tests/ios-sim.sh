#!/bin/sh
# Builds tests/ios/smoke.c against zig-out/lib/ios/SIM/libztcl-embed.a
# and runs it in an iOS Simulator: zig build ios first. It needs Xcode.
# Usage: tests/ios-sim.sh [simulator name, default: the first iPhone]
# SPDX-License-Identifier: BSD-2-Clause
set -eu
: "${DEVELOPER_DIR:=/Applications/Xcode.app/Contents/Developer}"
export DEVELOPER_DIR
case "$(uname -m)" in
arm64) arch=arm64 lib=aarch64-ios-simulator ;;
*) arch=x86_64 lib=x86_64-ios-simulator ;;
esac
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
xcrun --sdk iphonesimulator clang -target "$arch-apple-ios18.0-simulator" -O1 \
    -Izig-out/include tests/ios/smoke.c "zig-out/lib/ios/$lib/libztcl-embed.a" -o "$out/smoke"
name=${1:-$(xcrun simctl list devices available | sed -n 's/^ *\(iPhone[^(]*\) (.*/\1/p' | head -1 | sed 's/ *$//')}
udid=$(xcrun simctl list devices available | grep -F "$name (" | head -1 | sed 's/.*(\([0-9A-F-]*\)).*/\1/')
[ -n "$udid" ] || { echo "ios-sim.sh: no simulator \"$name\"" >&2; exit 1; }
booted=0
if ! xcrun simctl list devices booted | grep -q "$udid"; then
    xcrun simctl boot "$udid"
    booted=1
fi
echo "simulator: $name ($udid)"
status=0
xcrun simctl spawn "$udid" "$out/smoke" || status=$?
[ "$booted" = 1 ] && xcrun simctl shutdown "$udid"
exit "$status"
