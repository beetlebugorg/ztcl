# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Runs the examples of the CommonMark spec and of the GFM spec on the
# Markdown reader (src/markdown/).
#
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/test/markdown-spec.tcl [-v]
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

source [file join [file dirname [file dirname [file normalize [info script]]]] lib fetch.tcl]
source [file join [file dirname [file dirname [file normalize [info script]]]] lib run.tcl]
cd [file dirname [file dirname [file dirname [file normalize [info script]]]]]
proc env {name} {expr {[info exists ::env($name)] && $::env($name) ne "" ? $::env($name) : ""}}
if {[env ZTCL_MARKDOWN_SPEC_CACHE] ne ""} {
    set base [env ZTCL_MARKDOWN_SPEC_CACHE]
} elseif {[env XDG_CACHE_HOME] ne ""} {
    set base [file join [env XDG_CACHE_HOME] ztcl]
} else {
    set base [file join [env HOME] .cache ztcl]
}
set cache [file join $base markdown-spec]
file mkdir $cache

# fetch NAME URL SHA256
proc fetchSpec {name url sum} {
    set file [file join $::cache $name]
    if {[fetch::sumok $file $sum]} return
    if {[catch {fetch::download $url $file.part}]} {exit 1}
    set got [fetch::sha256 $file.part]
    if {$got ne $sum} {
        file delete $file.part
        puts stderr "markdown-spec: $name has SHA-256 $got, not $sum"
        exit 1
    }
    file rename -force $file.part $file
}
fetchSpec commonmark-0.31.2.txt \
    https://raw.githubusercontent.com/commonmark/commonmark-spec/0.31.2/spec.txt \
    257c41ad946f7a1414a499aca402a1aa8fdac3678532266611348c1cf54f4b80
fetchSpec gfm-0.29.0.gfm.14.txt \
    https://raw.githubusercontent.com/github/cmark-gfm/0.29.0.gfm.14/test/spec.txt \
    7d8e5814befec287ac116786d81ff14e0adc9b13295b4494649e995408fd871c
set status 0
puts "CommonMark 0.31.2:"
if {[run::inherit zig build markdown-spec -- [file join $cache commonmark-0.31.2.txt] commonmark {*}$argv]} {set status 1}
puts "GFM 0.29.0.gfm.14:"
if {[run::inherit zig build markdown-spec -- [file join $cache gfm-0.29.0.gfm.14.txt] gfm {*}$argv]} {set status 1}
exit $status
