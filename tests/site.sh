#!/bin/sh
# SPDX-License-Identifier: BSD-2-Clause
# Checks the built docs site for text that leaked from the Markdown: a
# comment line such as `<!-- run -->` that shows as text on a page has
# the escaped form `&lt;!--` in the HTML. The check reads each page
# except llms-full.txt, which has the Markdown on purpose.
#
# Then it checks the color theme in a headless browser (tests/theme.mjs),
# the contrast of the text of a table head (tests/contrast.mjs),
# and the fonts of each page (tests/pages.mjs): each page uses Inter as
# the font of the body, and no request to the site fails.
#
# Use: tests/site.sh [site folder]    (default: build the site into a temp folder)
# Exit status: 0 pass, 1 fail.
set -eu
root="$(cd "$(dirname "$0")/.." && pwd)"
site="${1:-}"
if [ -z "$site" ]; then
    site="$(mktemp -d)"
    trap 'rm -rf "$site"' EXIT
    "$root/zig-out/bin/ztcl" --allow file,channels,exec --tclsh "$root/tools/site.tcl" "$site" >/dev/null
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
# The end must not change the exit status: the browser can still write
# its profile when the first rm runs, so a second try follows, and a
# folder that stays is no failure of the test.
trap 'kill $server 2>/dev/null; rm -rf "$work" 2>/dev/null || { sleep 1; rm -rf "$work" 2>/dev/null; } || true; if [ -z "${1:-}" ]; then rm -rf "$site"; fi' EXIT
sleep 1
timeout 90 node "$root/tests/theme.mjs" "$browser" "$work/profile" "http://127.0.0.1:$port/"
# The contrast of a code word, a link, and bold text in the head of a
# table (tests/contrast.mjs), in the theme light and the theme dark, on a
# page with the layout of the docs.
timeout 90 node "$root/tests/contrast.mjs" "$browser" "$work/profile-contrast" "http://127.0.0.1:$port/quickstart/"
# The fonts: each page uses Inter, and no request to the site fails. A
# redirect page has no body.
pages="$(cd "$site" && find . -name '*.html' | sed 's|^\./||' | sort | while read -r p; do grep -q 'http-equiv="refresh"' "$p" || echo "$p"; done)"
# shellcheck disable=SC2086
if ! timeout 3000 node "$root/tests/pages.mjs" "$browser" "$work/profile-fonts" "http://127.0.0.1:$port/" fonts $pages > "$work/fonts.txt"; then
    grep -v '^ok' "$work/fonts.txt"
    exit 1
fi
echo "ok: $(grep -c '^ok' "$work/fonts.txt") pages use Inter and have no failed request"
