# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The files that `zig build bindgen` makes and that the commit of a release
# tag adds on top of main (ztcl#2365): tools/release/tag.tcl puts them into
# that commit, and tools/release/check-tag.tcl checks that the commit adds
# them and nothing else.

proc releaseBindings {} {
    return {include/ztcl.h bindings/go/ztcl/ztcl.go bindings/rust/ztcl/src/lib.rs}
}
