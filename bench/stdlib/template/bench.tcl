# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# The benchmark of ztcl::template: one page of HTML with #each, #if,
# partials, and helpers, from a list of 50 products.
#
#   ztcl --allow file,channels,package,clock --tclsh bench.tcl ?TEMPLATE.TCL?
#   ztcl --no-jit --allow file,channels,package,clock --tclsh bench.tcl
#
# With a file argument, the benchmark sources that file in place of the
# package, for example the Tcl form of an older release. It prints the time of one render of the page in microseconds
# for each way: "render" (ztcl::template render), "compile" (the command
# of ztcl::template compile), and "build" (the proc of a file of
# ztcl::template build). A package with no build gives "skip" for build.
# Each way must give the same page.

if {[llength $argv]} {source [lindex $argv 0]} else {package require ztcl::template}

set layout {<!DOCTYPE html>
<html>
<head><title>{{title}}</title></head>
<body>
{{> header}}
<main>
  <h1>{{title}}</h1>
  {{#if products}}
  <table>
    {{#each products as |p i|}}
    <tr class="{{#if (eq (mod i 2) 0)}}even{{else}}odd{{/if}}">
      <td>{{@index}}</td>
      <td><a href="/p/{{p.id}}">{{p.name}}</a></td>
      <td>{{price p.cents}}</td>
      <td>{{#each p.tags}}<span>{{up this}}</span>{{#unless @last}}, {{/unless}}{{/each}}</td>
      <td>{{#if p.stock}}{{p.stock}} left{{else}}<em>sold out</em>{{/if}}</td>
      <td>{{> badge p}}</td>
      <td>{{../shop.name}}</td>
    </tr>
    {{/each}}
  </table>
  {{else}}
  <p>No products.</p>
  {{/if}}
</main>
<footer>{{{shop.footer}}} &copy; {{@root.year}}</footer>
</body>
</html>
}
set header {<header><a href="/">{{shop.name}}</a> {{#each nav}}<a href="{{url}}">{{label}}</a> {{/each}}</header>}
set badge {{{#if sale}}<b class="sale">{{default label "Sale"}}</b>{{/if}}}

proc mod {a b} {expr {$a % $b}}
proc price {c} {format "%d.%02d USD" [expr {$c / 100}] [expr {$c % 100}]}
ztcl::template helper mod mod
ztcl::template helper price price
ztcl::template helper up {string toupper}
ztcl::template partial header $header
ztcl::template partial badge $badge

set products {}
for {set i 0} {$i < 50} {incr i} {
    set p [dict create id $i name "Product <$i> & co" cents [expr {$i * 137 + 99}] \
        tags [lrange {red green blue small large} 0 [expr {$i % 5}]] stock [expr {$i % 4 * 3}]]
    if {$i % 3 == 0} {dict set p sale 1}
    if {$i % 6 == 0} {dict set p label "Deal $i"}
    lappend products $p
}
set data [dict create title "Shop \"Ann\"" year 2026 products $products \
    shop {name {Ann's Shop} footer {<i>Made with care</i>}} \
    nav {{url /a label A} {url /b label B} {url /c label C}}]

# The best time of one call of the script, in microseconds.
proc best {script} {
    set best 1e9; set total 0; set n 0
    while {$n < 20 || $total < 500000} {
        set t [clock microseconds]
        uplevel 1 $script
        set d [expr {[clock microseconds] - $t}]
        if {$d < $best} {set best $d}
        incr total $d
        incr n
    }
    return $best
}

set want [ztcl::template render $layout $data]
set cmd [ztcl::template compile $layout]
set r(render) [best {ztcl::template render $layout $data}]
set r(compile) [best {$cmd $data}]
set r(build) skip
if {"build" in [namespace ensemble configure ztcl::template -subcommands]} {
    eval [ztcl::template build -namespace ::page page $layout header $header badge $badge]
    if {[::page::page $data] ne $want} {puts stderr "build: other text"; exit 1}
    set r(build) [best {::page::page $data}]
}
if {[$cmd $data] ne $want} {puts stderr "compile: other text"; exit 1}
puts "bytes [string length $want] render $r(render) compile $r(compile) build $r(build)"
