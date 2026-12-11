# The package registry of Tcl: the command `registry` of the capability
# `registry` (src/winreg.zig), on Windows. Without the capability the
# package is absent.
#
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

if {[info commands ::registry] eq ""} {
    rename ::ztcl::win::tclregistry ::registry
}
# Tcl 8.6 has the version 1.3.5, and Tcl 9.1 the version 1.4.
package provide registry [expr {[package vsatisfies [package provide Tcl] 9-] ? "1.4" : "1.3.5"}]
