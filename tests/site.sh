#!/bin/sh
# SPDX-License-Identifier: BSD-2-Clause
# Checks the built docs site for text that leaked from the Markdown: a
# comment line such as `<!-- run -->` that shows as text on a page has
# the escaped form `&lt;!--` in the HTML. The check reads each page
# except llms-full.txt, which has the Markdown on purpose.
#
# Then it checks the color theme in a headless browser (tests/theme.mjs).
#
# Use: tests/site.sh [site folder]    (default: build the site into a temp folder)
# Exit status: 0 pass, 1 fail.
set -eu
root="$(cd "$(dirname "$0")/.." && pwd)"
site="${1:-}"
if [ -z "$site" ]; then
    site="$(mktemp -d)"
    trap 'rm -rf "$site"' EXIT
    python3 "$root/tools/build-docs.py" "$site" >/dev/null
fi
hits="$(grep -rl --include=index.html '&lt;!--' "$site" || true)"
if [ -n "$hits" ]; then
    echo "FAIL: a comment of the Markdown shows as text on these pages:"
    echo "$hits" | sed "s|^$site/||"
    exit 1
fi
echo "ok: no page shows a comment of the Markdown as text ($(find "$site" -name index.html | wc -l) pages)"

# The color theme (tests/theme.mjs): the forced theme Dark on a light
# system gives a dark page and the dark pictures. It needs node and a
# headless Chromium, and is skipped without them.
browser=""
for b in chromium chromium-browser google-chrome; do
    command -v "$b" >/dev/null 2>&1 && { browser="$b"; break; }
done
if [ -z "$browser" ] || ! command -v node >/dev/null 2>&1; then
    echo "skip: the theme check needs node and chromium"
    exit 0
fi
work="$(mktemp -d)"
port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
python3 -m http.server "$port" --bind 127.0.0.1 --directory "$site" >/dev/null 2>&1 &
server=$!
trap 'kill $server 2>/dev/null; rm -rf "$work"; [ -z "${1:-}" ] && rm -rf "$site"' EXIT
sleep 1
timeout 90 node "$root/tests/theme.mjs" "$browser" "$work/profile" "http://127.0.0.1:$port/"
