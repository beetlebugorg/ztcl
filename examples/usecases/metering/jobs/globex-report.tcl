# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# Tenant globex: build a JSON report of 2,000 orders.
package require ztcl::json
set orders {}
for {set i 0} {$i < 2000} {incr i} {
    lappend orders [dict create id $i region [lindex {north south east west} [expr {$i % 4}]] total [expr {($i * 37) % 500}]]
}
set by {}
foreach o $orders { dict incr by [dict get $o region] [dict get $o total] }
ztcl::json encode -schema {object {north int south int east int west int}} $by
