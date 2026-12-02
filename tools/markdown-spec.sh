#!/bin/sh
# Runs the examples of the CommonMark spec and of the GFM spec on the
# Markdown reader (src/markdown/).
#
#   tools/markdown-spec.sh [-v]
#
# The spec files are not in the repository (their license is CC BY-SA,
# docs/references/markdown.md). The tool fetches each one at a pinned
# version into a cache folder, checks its SHA-256, and runs
# `zig build markdown-spec` on it:
#
#   - the CommonMark spec 0.31.2: each example, GFM off, raw HTML kept;
#   - the GFM spec of cmark-gfm 0.29.0.gfm.14: each example that names an
#     extension, GFM on.
#
# The cache is $ZTCL_MARKDOWN_SPEC_CACHE, else $XDG_CACHE_HOME/ztcl, else
# ~/.cache/ztcl. A file of the cache with a wrong hash is fetched again.
# -v prints the Markdown, the HTML that the spec wants, and the HTML of
# the reader for each failure.
set -eu

cache=${ZTCL_MARKDOWN_SPEC_CACHE:-${XDG_CACHE_HOME:-$HOME/.cache}/ztcl}/markdown-spec
mkdir -p "$cache"

sha256() {
	if command -v sha256sum >/dev/null 2>&1; then
		sha256sum "$1" | cut -d' ' -f1
	else
		shasum -a 256 "$1" | cut -d' ' -f1
	fi
}

# fetch NAME URL SHA256
fetch() {
	file=$cache/$1
	if [ -f "$file" ] && [ "$(sha256 "$file")" = "$3" ]; then
		return
	fi
	curl -fsSL --retry 3 -o "$file.part" "$2"
	got=$(sha256 "$file.part")
	if [ "$got" != "$3" ]; then
		rm -f "$file.part"
		echo "markdown-spec: $1 has SHA-256 $got, not $3" >&2
		exit 1
	fi
	mv "$file.part" "$file"
}

fetch commonmark-0.31.2.txt \
	https://raw.githubusercontent.com/commonmark/commonmark-spec/0.31.2/spec.txt \
	257c41ad946f7a1414a499aca402a1aa8fdac3678532266611348c1cf54f4b80
fetch gfm-0.29.0.gfm.14.txt \
	https://raw.githubusercontent.com/github/cmark-gfm/0.29.0.gfm.14/test/spec.txt \
	7d8e5814befec287ac116786d81ff14e0adc9b13295b4494649e995408fd871c

status=0
echo "CommonMark 0.31.2:"
zig build markdown-spec -- "$cache/commonmark-0.31.2.txt" commonmark "$@" || status=1
echo "GFM 0.29.0.gfm.14:"
zig build markdown-spec -- "$cache/gfm-0.29.0.gfm.14.txt" gfm "$@" || status=1
exit $status
