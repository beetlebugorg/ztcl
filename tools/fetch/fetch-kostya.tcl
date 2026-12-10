# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Downloads the benchmark files of kostya/benchmarks into .kostya/ and
# prints the path.
#
#   zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/fetch/fetch-kostya.tcl
#
# The commit is pinned. The folder is ignored by git. The files are MIT
# licensed and stay outside the repository.

source [file join [file dirname [file dirname [file normalize [info script]]]] lib fetch.tcl]
puts [fetch::kostya [fetch::root [info script]]]
