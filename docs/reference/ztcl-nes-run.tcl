# The command reference: ztcl::nes::run. The format is in
# docs/dev/reference-format.md.

command ztcl::nes::run {
    area ztcl
    since 1.0.0-beta.22
    setup {package require ztcl::nes}
    synopsis {ztcl::nes::run SCRIPT ?-board NAME? ?-max-cycles N? ?-profile BOOL? ?-pads LIST? ?-frames N? ?-shots LIST?}
    summary {Compiles a script of the 6502 subset and runs the cartridge in a simulator of the NES.}
    description {The simulator counts the cycles of the 2A03 and runs the PPU and the controllers. The output of the code is the text of `puts`. `-max-cycles` stops a run that does not end. `-pads` gives the byte of controller 1 in each frame, `-frames` stops the run after N frames, and `-shots` keeps the frames of the list as PNG files.}
    returns {A dict: `out`, the text of `puts`; `status`, one of `done`, `error`, `limit`, or `fault`; `cycles`; `apu`, a list of the writes to the APU, each a list of the cycle, the register, and the value; and `frames`, `work_max`, `works`, `late`, `vblank_max`, `bad_writes`, and `shots` (docs/modules/nes.md).}
    page modules/nes/
    example {dict get [ztcl::nes::run {puts [expr {-7 / 2}]}] out} "-4\n"
    error {ztcl::nes::run {puts hi} -board c64} {no board "c64": see ztcl::nes::boards} {ZTCL NES BOARD}
}
