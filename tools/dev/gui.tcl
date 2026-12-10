# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# ./dev gui: the dev panel in a window (tools/dev/panel/).
#
#   ./dev gui                  with ztk on the PATH, or ../ztk
#   ./dev gui -ztk PATH        with this ztk
#
# The panel shows the checks with their last results, runs them, and
# shows a run live. docs/dev/dev-tool.md has the views and the keys.

dev::command gui "Open the panel of the checks and the runs in a window."

dev::sub gui "" {
    Open the panel in a window: ztk on the PATH, or ztk of ../ztk.
} {
    -ztk "" "the ztk program"
} {
    exec [dev::ztk $ztk] --allow exec,env,event [dev::path tools dev panel main.tcl] 2>@stderr &
}

# The ztk program: the given path, ztk on the PATH, or ../ztk.
proc dev::ztk {given} {
    foreach z [list $given [lindex [auto_execok ztk] 0] [dev::path .. ztk zig-out bin ztk]] {
        if {$z ne "" && [file executable $z]} {return $z}
    }
    dev::fail "no ztk: install it (https://beetlebug.org/ztk/install/), or give -ztk PATH"
}
