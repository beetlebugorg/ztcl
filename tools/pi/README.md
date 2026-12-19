# The tools of a TclOS board

These tools talk to a Raspberry Pi Zero 2 W that runs TclOS, over Wi-Fi (ztcl#2524). Each one is a Tcl script for the `ztcl` program. The board must be on the same network as the host.

| Tool | What it does |
|---|---|
| `push.tcl BOARD_IP IMAGE` | Sends a kernel image. The board starts it as a trial, with no SD card swap: a reset goes back to the kept image. |
| `ask.tcl BOARD_IP < SCRIPT` | Runs a script on the board and prints its result. The exit code is 1 for an error of the script. `-where ?CORE?` prints the last samples of a core, also when the core hangs. |
| `bench.tcl BOARD_IP LABEL ?-seconds N?` | Measures the app on the board for N seconds: the frames a second, the share of core 0 in the work, and the microseconds of each stage for each frame. The row goes to `pi-bench.tsv` with LABEL. `-compare BEFORE AFTER` prints the before/after table for the issue of a speed change. It needs `exec` in `--allow`. |
| `listen.tcl ?LOG?` | Prints the stats line of the board each second (UDP port 5140) and appends it to LOG. |

```sh
Z="zig-out/bin/ztcl --net any --allow socket,channels,file,clock,event --tclsh"
$Z tools/pi/push.tcl 192.168.1.20 kernel8.img
echo 'puts [tclos::stats]' | $Z tools/pi/ask.tcl 192.168.1.20
$Z tools/pi/listen.tcl pi-stats.log
```

The protocols are in the header of each tool. The board side is `src/uk/pi/`.
