# The package tcl::registry of Tcl 9.1: the command `tcl::registry` of
# the capability `registry` (src/winreg.zig), on Windows, with the
# version of `info patchlevel` of Tcl 9.1. Without the capability the
# package is absent.
#
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

if {[info commands ::tcl::registry] eq ""} {
    error "the command tcl::registry needs the capability registry"
}
# As in Tcl 9.1, the package gives `registry` too (registry-13.1).
if {[info commands ::registry] eq ""} {
    rename ::ztcl::win::tclregistry ::registry
}
package provide tcl::registry 9.1.0
