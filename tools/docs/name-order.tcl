# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The order of each list of commands of the docs site (ztcl#1383).
#
# The names compare with no case, character by character. A name comes
# before a longer name that starts with it: `ztcl::wasm` before
# `ztcl::wasm::host`. Two names that differ only in case are in the order
# of their characters.
#
# tools/refdoc.tcl sources this file. The plugin of the site
# (docs/site/fm/ztcl.tcl) reads and evaluates it in its safe interpreter,
# so the file uses no command that reaches the host.

# The items of PAIRS, a list NAME ITEM NAME ITEM ..., in the order of
# their names.
proc nameorder {pairs} {
    set rows {}
    foreach {name item} $pairs { lappend rows [list [string tolower $name] $name $item] }
    return [lmap row [lsort -index 0 [lsort -index 1 $rows]] { lindex $row 2 }]
}
