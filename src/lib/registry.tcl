# The package registry of Tcl: the command `registry` of the capability
# `registry` (src/winreg.zig), on Windows. Without the capability the
# package is absent.
#
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

if {[info commands ::registry] eq ""} {
    rename ::ztcl::win::tclregistry ::registry
}
package provide registry 1.3.5
