# The package dde of Tcl: the static package Dde of src/dde.zig, on
# Windows with the capability `dde`. Without it the package is absent,
# as on a host with no DDE.
#
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

if {[catch {load {} Dde}]} {
    return -code error "can't find package dde"
}
