# Module `ztcl::nes`

`ztcl::nes` makes cartridges for the NES with the 6502 compiler of [`ztcl::c64`](c64.md). The boards `nes`, `nes-cnrom`, and `nes-uxrom` compile a script of the 6502 subset to the PRG ROM of a cartridge, and `ztcl::nes::build` gives the bytes of a `.nes` file. The code runs on the 2A03 of the NES with no interpreter. `ztcl::nes::run` runs the code in a simulator of the NES: the CPU, the PPU, the controllers, and the writes to the APU.

```tcl
package require ztcl::nes
set rom [ztcl::nes::build $script -board nes]
set r [ztcl::nes::run $script -board nes -frames 120 -shots {60 119}]
dict get $r work_max
```

```sh
ztcl nes build game.tcl -board nes -o game.nes
ztcl nes run game.tcl -board nes -max-cycles 3000000
```

| Board | Cartridge |
|---|---|
| `nes` | NROM-256 (mapper 0): 32 KB of PRG ROM at $8000 and 8 KB of CHR ROM. |
| `nes-cnrom` | CNROM (mapper 3): 32 KB of PRG ROM and 32 KB of CHR ROM in 4 banks of 8 KB. A write of N to the ROM selects bank N. The byte at that address must be N, because the ROM and the CPU both drive the bus. |
| `nes-uxrom` | UxROM (mapper 2): 128 KB of PRG ROM in 8 banks of 16 KB, and 8 KB of CHR RAM. The code and the data of `ztcl::board::data` are in bank 0 and in the fixed bank 7, from $8000 to $FEFF. Banks 1 to 6 hold the data of `ztcl::board::far`. |

The `.nes` file has a header of NES 2.0, the PRG ROM, and the CHR ROM. The nametables have vertical mirroring, so the two nametables are side by side for a scroll from side to side. The timing is NTSC, and the input is the standard controller.

## The memory

| Address | Use |
|---|---|
| $00 to $0F | The bytes of the handler of the NMI (below). |
| $10 to $25 | The bytes of the code generator: ACC, B, SP, FP, and scratch. |
| $26 to $FD | The globals with the most uses. |
| $0100 to $01FF | The stack of the 6502. |
| $0200 to $02FF | The shadow OAM: 64 sprites of 4 bytes. |
| $0300 to $037F | The update list of the PPU. |
| $0380 to $07FF | The static RAM: the globals, the arrays, and the frames of the procs, then the software stack from $07FF down. |
| $8000 to $FFD1 | The code, then the data of `ztcl::board::data`. |
| $FFD2 to $FFD5 | `STA $401F; RTS`, in place of CHROUT. |
| $FFFA to $FFFF | The vectors of the NMI, the reset, and the IRQ. |

On `nes-uxrom` the code and the data end at $FEFF, and the fixed area from $FF00 to $FFD1 holds the routines that change the bank (below).

The build fails when the code, the static RAM, or the software stack does not fit. The static RAM and the stack get 1,152 bytes; the stack needs at least 128 bytes and a margin of 64. An array takes 2 bytes for each element, and an array of `ztcl::board::array NAME SIZE byte` takes 1: a map of 32 by 30 cells fits as bytes, and a value for each of 256 columns takes 256 bytes. `ztcl::board::data` puts bytes in the PRG ROM, at $8000 to $FFD1, above the code. `ztcl::board::chr ADDR BYTES` puts bytes in the CHR ROM: ADDR is from 0 to the size of the CHR ROM. A tile is 16 bytes: 8 bytes of the low plane, then 8 bytes of the high plane.

## The banks of `nes-uxrom`

The code of the script and its near data are at $8000 to $FEFF: bank 0 is at $8000 to $BFFF, and the fixed bank 7 is at $C000 to $FFFF. These commands put data in the other banks and read it:

| Command | Description |
|---|---|
| `ztcl::board::far BANK ADDR BYTES` | Puts BYTES in bank BANK (1 to 6) at ADDR, from $8000 to $BFFF. BANK and ADDR are literals. |
| `ztcl::board::farpeek BANK ADDR` | Gives the byte at ADDR of bank BANK. |
| `ztcl::board::farpeekw BANK ADDR` | Gives the int of the 2 bytes at ADDR of bank BANK, low byte first. |

A read of a far byte calls a routine of the fixed area, which selects the bank, reads 2 bytes, and selects bank 0 again: about 70 cycles. The code that runs is in bank 0 or in the fixed bank, so the bank of the data is in place only while the routine of the fixed area runs. The NMI enters through the fixed area, which selects bank 0 for the handler, and the handler ends there with the bank of before, from the byte `bank` ($09).

The tiles of `ztcl::board::chr` go in bank 6, from $8000 to $9FFF, and the start copies them to the CHR RAM while the PPU is off. Far data in bank 6 starts at $A000.

A write to the ROM selects a bank, and the ROM and the CPU both drive the bus, so the byte at the address of the write must be the number of the bank. The routines write to the table of the bank numbers at $FF00.

## The start and the frame

The reset code turns off the PPU, the interrupt of the frame counter of the APU, and the IRQ of the DMC. It sets the stack, waits for two vblanks while it clears the RAM, puts each sprite of the shadow OAM below the screen ($FF), and turns on the pulse, triangle, and noise channels. Then the start code of the compiler runs the script. At the end of the script the code loops.

The NMI comes at the start of each vblank when bit 7 of $2000 is on. The handler keeps A, X, and Y, and does these steps:

1. It copies the shadow OAM at $0200 to the PPU with a DMA (513 cycles).
2. When the byte `ready` ($01) is not 0, it copies the update list at $0300 to the PPU and sets `ready` to 0.
3. It writes the shadows of $2000 (`ctrl`, $04) and $2001 (`mask`, $05), and the scroll: `sx` ($06) and `sy` ($07).
4. It reads the two controllers into `pad` ($02) and `pad2` ($03).
5. It adds 1 to `frame` ($00).
6. When `split` ($08) is not 0, the top of the screen shows nametable 0 at scroll 0. The handler waits for the end of the vblank and for the hit of sprite 0, then writes the scroll and the nametable of `ctrl`. A bar at the top of the screen stays still while the rest scrolls. Put sprite 0 on an opaque pixel of the bar, at its last line.

An entry of the update list is the high byte and the low byte of a PPU address, a count N, and N bytes. With bit 7 of the count on, the address goes up by 32 after each byte: a column of a nametable. A high byte of $80 or more ends the list. Keep bit 2 of `ctrl` at 0: the handler sets it for each entry. The vblank has about 2,270 cycles: the DMA, the steps above, and about 100 bytes of the list fit.

| Byte | Name | Use |
|---|---|---|
| $00 | `frame` | The count of the vblanks. A frame waits until it changes. |
| $01 | `ready` | Set it to 1 after the update list is complete. |
| $02 | `pad` | The buttons of controller 1: bit 7 A, then B, Select, Start, Up, Down, Left, and bit 0 Right. |
| $03 | `pad2` | The buttons of controller 2. |
| $04 | `ctrl` | The value of $2000. |
| $05 | `mask` | The value of $2001. |
| $06, $07 | `sx`, `sy` | The scroll. |
| $08 | `split` | Not 0: a still bar at the top, to the hit of sprite 0. |
| $09 | `bank` | `nes-uxrom`: the bank at $8000. |

```tcl
namespace import ztcl::board::*
# One tile: a block of color 3.
chr 16 {255 255 255 255 255 255 255 255 255 255 255 255 255 255 255 255}
proc waitFrame {} {
    set f [peek 0]
    while {[peek 0] == $f} {}
}
# The palette and a tile at row 8, column 8, through the update list.
set i 0
foreach b {0x3f 0x00 4 0x0f 0x16 0x2a 0x30 0x21 0x08 1 1 0xff} {
    poke [expr {0x300 + $i}] $b
    incr i
}
poke 1 1
poke 4 0x80
poke 0x2000 0x80
waitFrame
poke 5 0x0a
waitFrame
```

## The differences from the C64

- The 2A03 has no decimal mode: `SED` changes no add.
- The text of `puts` goes to the port $401F, which the simulator reads. The hardware has no text output.
- `ztcl::board::sid` and `ztcl::board::raster` are errors of the build. Poke the APU at $4000 to $4017.
- `after MS` counts the cycles of the NTSC clock, 1,789,773 Hz.
- The start stores the values of the globals with code: the image is in ROM.
- The code generator keeps no value of a byte from $2000 up, because the PPU, the APU, and the mapper change their bytes with no store.

## The simulator

`ztcl::nes::run SCRIPT -board nes` runs the cartridge in a simulator of the NES. The PPU runs 3 dots for each cycle of the CPU, 262 lines of 341 dots in a frame, and a frame of 29,780.5 cycles. The PPU draws each line at dot 256 with the registers of that moment, so a write in the middle of a line shows from the next line. It draws the background with the scroll of `v` and the fine x, the attributes, and the first 8 sprites of each line in 8x8 or 8x16, with the priority and the flips. It sets the hit of sprite 0, the overflow, and the vblank flag, and sends the NMI. The OAM DMA takes 513 or 514 cycles. A write to the ROM of `nes-cnrom` selects a bank of the CHR ROM, and a write to the ROM of `nes-uxrom` selects the bank of PRG ROM at $8000.

The simulator has these extra ports, which the hardware ignores:

| Port | Use |
|---|---|
| $401F | A byte of the output of `puts`. |
| $401E | The end of the run: `status` is `done`. |
| $401D | 1 starts the work of a frame, 0 ends it. |

The options of `ztcl::nes::run` for the NES:

| Option | Description |
|---|---|
| `-pads LIST` | The byte of controller 1 in each frame, in the order of the frames. The last byte holds. |
| `-frames N` | Stops the run after N frames: `status` is `limit`. |
| `-shots LIST` | The frames to keep as PNG files of 256 by 240 pixels. |

The dict of the result has these keys for the NES, with `out`, `status`, `cycles`, and `apu` (each write to $4000 to $4017 as `{cycle register value}`, the register from 0 to 23):

| Key | Value |
|---|---|
| `frames` | The vblanks of the run. |
| `work_max` | The most cycles from the start of a vblank to a write of 0 to $401D, for the frames that wrote 1 to $401D after that vblank: the work of the worst frame, with the handler of the NMI. A frame has 29,780 cycles. |
| `works` | The frames with a write of 0 to $401D. |
| `late` | The vblanks that came between a write of 1 and a write of 0 to $401D: the late frames. |
| `vblank_max` | The most cycles from the start of a vblank to a write to the PPU in that vblank, while the background or the sprites are on. The vblank has 2,273 cycles. |
| `bad_writes` | The accesses to $2004, $2006, or $2007 while the PPU draws. |
| `shots` | `{frame png ...}`: the PNG of each frame of `-shots`. |

The colors of a PNG come from the levels of the NTSC signal of the 2C02, so they are near the colors of a TV, not exact. The rules of the simulator and of the start code come from the prose pages of the NESdev wiki: the PPU registers, scrolling, rendering, sprite evaluation, OAM DMA, the standard controller, NTSC video, the APU, CNROM, UxROM, and the iNES and NES 2.0 formats.

The [README of the module](c64.md) has the subset and the other commands.
