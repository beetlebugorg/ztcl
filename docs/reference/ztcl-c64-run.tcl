# The command reference: ztcl::c64::run. The format is in
# docs/dev/reference-format.md.

command ztcl::c64::run {
    area ztcl
    since 1.0.0-beta.21
    setup {package require ztcl::c64}
    synopsis {ztcl::c64::run SCRIPT ?-board NAME? ?-max-cycles N? ?-profile BOOL? ?-pads LIST? ?-frames N? ?-shots LIST?}
    summary {Compiles a script of the 6502 subset and runs the code in a simulator of the 6502.}
    description {The simulator counts the cycles of the NMOS 6502. The output of CHROUT is the text of `puts`, and each write to the SID is kept with its cycle. `-max-cycles` stops a run that does not end. With an NES board the simulator also runs the PPU and the controllers: `-pads` gives the byte of controller 1 in each frame, `-frames` stops the run after N frames, and `-shots` keeps the frames of the list as PNG files.}
    returns {A dict: `out`, the text of `puts`; `status`, one of `done`, `error`, `limit`, or `fault`; `cycles`; and `sid`, a list of the writes to the SID, each a list of the cycle, the register (0 to 28), and the value. With an NES board, `apu` in place of `sid`, and `frames`, `work_max`, `works`, `late`, `vblank_max`, `bad_writes`, and `shots` (docs/modules/nes.md).}
    page modules/c64/
    example {dict get [ztcl::c64::run {puts [expr {-7 / 2}]}] out} "-4\n"
    error {ztcl::c64::run {puts hi} -board nope} {no board "nope": see ztcl::c64::boards} {ZTCL C64 BOARD}
}
