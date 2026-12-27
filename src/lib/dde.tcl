# The package dde of Tcl: the static package Dde of src/dde.zig, on
# Windows with the capability `dde`. Without it the package is absent,
# as on a host with no DDE.
#
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

# A `return` in the script of `package ifneeded` is a bad return code
# (package-3.37), so the script ends with `error`.
if {[catch {load {} Dde}]} {
    error "can't find package dde" {} {TCL PACKAGE UNFOUND}
}
