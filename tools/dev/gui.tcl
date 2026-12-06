# SPDX-License-Identifier: BSD-2-Clause
#
# ./dev gui: the dev panel in a window (tools/dev/panel/).
#
#   ./dev gui                  with ztk, else with the wish of Tk 8.6
#   ./dev gui -ztk PATH        with this ztk
#
# The panel shows the checks with their last results, runs them, and
# shows a run live. docs/dev/dev-tool.md has the views and the keys.

dev::command gui "Open the panel of the checks and the runs in a window."

dev::sub gui "" {
    Open the panel in a window: ztk on the PATH, ztk of ../ztk, or the
    wish of Tk 8.6.
} {
    -ztk "" "the ztk program"
} {
    set main [dev::path tools dev panel main.tcl]
    set candidates [list $ztk [lindex [auto_execok ztk] 0] [dev::path .. ztk zig-out bin ztk]]
    foreach z $candidates {
        if {$z ne "" && [file executable $z]} {
            exec $z --allow exec,env,event $main 2>@stderr &
            return
        }
    }
    if {[auto_execok wish] ne ""} {
        exec wish $main 2>@stderr &
        return
    }
    dev::fail "no ztk and no wish: install ztk (https://beetlebug.org/ztk/install/)"
}
