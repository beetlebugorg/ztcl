# HVS research

This note collects the facts that a bare-metal OS needs to add its own plane (a cursor overlay) to the HVS display list.
The plane goes next to the frame buffer plane of the firmware.
The target is the BCM2837 of the Pi 3 and the Pi Zero 2 W (VideoCore IV, the same HVS as the BCM2835).

Rule for this note: we read no code or text under a copyleft license (GPL, LGPL, AGPL, MPL, CC BY-SA).
We did not read Linux (`drivers/gpu/drm/vc4`, its docs pages, or its patches), U-Boot, Circle, or a copy of them.
We checked the license of each source before we read it.

Each fact has a mark:

- **C** (Confirmed): a source below states the fact.
- **O** (Open): no source that we may read states the fact. A test on the board must settle it.

## Sources

| Id | Source | License |
|---|---|---|
| B1 | Broadcom register header `common/broadcom/bcm2708_chip/hvs.h`, librerpi/rpi-open-firmware commit 2725d9447c. https://github.com/librerpi/rpi-open-firmware/blob/master/common/broadcom/bcm2708_chip/hvs.h | BSD-3-Clause (Broadcom part of the repo `LICENSE`). The file is the output of the Broadcom `create_regs` script (`bcm2708_chip/README.txt`); it has no notice of its own. |
| B2 | Broadcom header `common/broadcom/hardware_vc4.h`, same commit | BSD-3-Clause, "Copyright (c) 2006 Broadcom Europe Limited" |
| B3 | Broadcom headers `bcm2708_chip/pixel_valve0.h`, `pixel_valve1.h`, `pixel_valve2.h`, same commit | BSD-3-Clause, as B1 |
| A1 | Amol Surati, "HVS and PV Settings", 2021-10-07. https://asurati.github.io/wip/post/2021/10/07/hvs-and-pv-settings/ | CC BY 4.0 |
| X | Amol Surati, x03, `dev/disp.c` and `inc/dev/hvs.h`, commit 48a60b5e49. https://github.com/asurati/x03 | BSD-2-Clause (`COPYING`, SPDX headers) |
| W | Raspberry Pi firmware wiki, "Mailbox property interface". https://github.com/raspberrypi/firmware/wiki/Mailbox-property-interface | Vendor docs; no license on the page. Facts only. |
| G | Broadcom "VideoCore IV 3D Architecture Reference Guide", VideoCoreIV-AG100-R, 2013-09-16. https://docs.broadcom.com/doc/12358545 | Vendor docs |

Notes on the sources:

- The other parts of rpi-open-firmware (its `docs/hvs.md` too) are GPLv2+. We read only the Broadcom headers.
- librerpi/lk-overlay has the HVS code of cleverca22. It is GPL-2.0. We did not read it.
- The gist of cleverca22 on the display list has no license, and it uses the Linux names. We did not read it.
- The post "Driving the HDMI Display Pipeline" of the author of A1 and X says that the author read the Linux vc4 driver to find the steps. The code of X is the author's own code under BSD-2-Clause, and it copies no Linux code. The field names of A1 and X can come from that reading. The caller must decide if this is acceptable. Each fact from A1 and X is also a value in a register dump or a working demo, so a test on the board can confirm it.
- G has no mention of the HVS, the scaler, the display list, or the pixel valve. A text search of the PDF found 0 matches.
- We rejected these sources for their license or for a copy of Linux facts: hoglet67/RGBtoHDMI (GPL-3.0), randyrossi/bmc64 (GPL-3.0), michalsc/Emu68 (MPL-2.0), rusty-pi/pimu (MIT, but its HVS page cites `vc4_regs.h` for each field), modus-lisp/modus (MIT, but its HVS notes cite `vc4_plane.c`), msperl/rpi-registers (no license), hermanhermitage/videocoreiv (no license), raspberrypi/documentation (CC BY-SA 4.0).
- FreeBSD, NetBSD, Plan 9, and Haiku use the mailbox frame buffer. A code search found no HVS code in them.

## 1. Addresses

- **C** The HVS (`SCALER_BASE`) is at bus address `0x7e400000` [B1]. The ID register at `+0x08` reads `0x64647276` ("vrdd") [B1, A1].
- **C** The ARM sees the bus range `0x7exxxxxx` at `0x3fxxxxxx` on the BCM2837, as for the other peripherals. So the HVS is at ARM address `0x3f400000`.
- **C** The display list memory ("context memory") starts at `SCALER_BASE + 0x2000`, and its size is 16 KiB [B2]. That is 4096 words, at word offset `0x800` from the base [A1].
- **C** A value in `DISPLISTn` is a word index into the display list memory, not a byte address [A1, X]. Index `0x664` is at bus address `0x7e402000 + 0x664*4`.
- **C** X maps `0x6000` bytes from the base for the registers and the display list memory [X].
- **C** The pixel valves: PV0 at `0x7e206000`, PV1 at `0x7e207000`, PV2 at `0x7e807000` [B3].
- **C** The HVS interrupt is VideoCore interrupt 33 (`INTERRUPT_VIDEOSCALER`) [B2]. On the ARM this is bit 1 of the "IRQ pending 2" register. `INTERRUPT_PIXELVALVE1` is 42, and `INTERRUPT_HDMI0` and `INTERRUPT_HDMI1` are 40 and 41 [B2].

## 2. Registers

Offsets from `0x7e400000` [B1]:

| Offset | Name | Use |
|---|---|---|
| `0x00` | `DISPCTRL` | Global control |
| `0x04` | `DISPSTAT` | Global status and interrupt flags |
| `0x08` | `DISPID` | ID, `0x64647276` |
| `0x0c` | `DISPECTRL` | Panic and bus control |
| `0x10` | `DISPPROF` | Profile |
| `0x14` | `DISPDITHER` | Dither |
| `0x18` | `DISPEOLN` | End of line |
| `0x20`, `0x24`, `0x28` | `DISPLIST0`, `DISPLIST1`, `DISPLIST2` | Start index of the display list of channel 0, 1, 2 |
| `0x2c` | `DISPLSTAT` | Display list status |
| `0x30`, `0x34`, `0x38` | `DISPLACT0`, `DISPLACT1`, `DISPLACT2` | Active display list of channel 0, 1, 2 [A1] |
| `0x40`, `0x50`, `0x60` | `DISPCTRL0`, `DISPCTRL1`, `DISPCTRL2` | Channel control |
| `0x44`, `0x54`, `0x64` | `DISPBKGND0`, `DISPBKGND1`, `DISPBKGND2` | Channel background |
| `0x48`, `0x58`, `0x68` | `DISPSTAT0`, `DISPSTAT1`, `DISPSTAT2` | Channel status |
| `0x4c`, `0x5c`, `0x6c` | `DISPBASE0`, `DISPBASE1`, `DISPBASE2` | Channel base |
| `0x70` | `DISPALPHA2` | Alpha of channel 2 |
| `0x78` | `DISPGAMADR` | Gamma address |
| `0x80` to `0x8c` | `OLEDOFFS`, `OLEDCOEF0..2` | Color matrix |
| `0xc0`, `0xc8`, `0xd0` | `DISPSLAVE0..2` | Slave ports |
| `0xe0` | `DISPGAMDAT` | Gamma data |

### 2.1 DISPCTRL fields [B1]

The B1 generator writes a one-bit field as `31:N`. The `_SET` mask gives the true bit.

- **C** Bit 31: `HVS_EN`.
- **C** `VSCL_DIS`: `_SET` mask `0xc0000000`. The true bit is not clear (**O**, probably bit 30).
- **C** Bits 29:28, 27:26, 25:24: `DSP2_PANIC`, `DSP1_PANIC`, `DSP0_PANIC`.
- **C** Bits 19:18: `DSP3_MUX`. Bits 17:16: `TILE_WID`.
- **C** Bits 12:11, 10:9: `DSP2_IRQ_CTRL`, `DSP1_IRQ_CTRL`.
- **C** `IRQ_EN`: B1 gives bits 6:0. The firmware value has `0xfff` in the low bits [A1], so the true width is **O**.
- **C** The firmware writes `0x9a0c0fff` [A1]. `DSP3_MUX` = 3. A1 says that this value disconnects channel 2 from PV1.

### 2.2 DISPSTAT fields [B1]

- **C** One-bit flags at bits 0 to 7: `PROF_IRQ`, `DSP0_IRQ`, `DSP1_IRQ`, `DSP2_IRQ`, `DMA_IRQ`, `WR_IRQ`, `RD_IRQ`, `DMA_ERR_BIT2`.
- **C** Bits 13:8 `DSP0_STATUS`, bits 21:16 `DSP1_STATUS`, bits 29:24 `DSP2_STATUS`.
- **C** Bits 14, 15: `DMA_ERR_BIT0`, `DMA_ERR_BIT1`.
- **O** The meaning of the values of `DSPn_STATUS` (for example a frame count or a line state).

### 2.3 DISPCTRLn fields (channel control) [X]

- **C** Bit 31: enable. Bit 30: reset. Bit 29: one-shot.
- **C** Bits 23:12: width in pixels. Bits 11:0: height in lines.
- **C** X starts a channel with this order: write `DISPLISTn`; write `DISPCTRLn` = 0, then the reset bit, then 0; then write enable, width, and height.

## 3. Channels and the firmware

- **C** Channel 0 goes to PV0. Channel 1 goes to PV2. Channel 2 goes to PV1, or to the transposer (TXP) [A1].
- **C** PV2 drives HDMI. So on a Pi 3 or a Pi Zero 2 W with HDMI, channel 1 feeds the display, and `DISPLIST1` holds the list of the firmware [A1].
- **C** After a mailbox frame buffer request, the firmware programs the HVS and the pixel valve [A1].
- **C** A register dump on a Pi with a 1920x1080 display shows `DISPLIST0` = 0, `DISPLIST1` = `0x664`, `DISPLIST2` = 0, and `DISPLACT1` = `0x994` [A1]. The list at index 0 is only an end word (`0x80000000`).
- **C** The firmware lists in A1 scale the frame buffer to the display with the PPF scaler. They have 14 words and an end word. The firmware keeps its filter kernel at index `0xff4` (words `0x17f4` to `0x17fe` from the base).
- **O** Which ranges of the display list memory the firmware uses, and which ranges are free. The dump shows lists at `0x664` and `0x994` and a kernel at `0xff4`. X uses index `0x400` for its own list.
- **O** When the firmware writes the list again: a mode change, a mailbox call (cursor, overscan, gamma), or a timer.

## 4. Display list format

A display list is a series of planes. An end word follows the last plane [A1, X].

### 4.1 Control word 0 (CTL0) [A1, X]

| Bits | Field |
|---|---|
| 31 | END. The end word is `0x80000000` alone. |
| 30 | VALID |
| 29:24 | Number of words of the plane, with CTL0 and without the end word |
| 21:20 | Tiling. 0 = linear [A1] |
| 16 | Horizontal flip |
| 15 | Vertical flip |
| 14:13 | Pixel order |
| 12:11 | RGBA expand. 3 = round [A1] |
| 10:8 | SCL1 mode |
| 7:5 | SCL0 mode |
| 4 | UNITY (no scaling) |
| 3:0 | Pixel format. 7 = RGBA8888 (32 bits a pixel) |

- **C** X shows a frame buffer of 32-bit words `0xAARRGGBB` (bytes B, G, R, A in memory) with format 7 and pixel order 3 [X].
- **C** A1 decodes order 3 as "ABGR". X and A1 agree on the value 3 for this buffer.
- **O** The other values of the pixel order field, and the other pixel formats (for example RGB565).

### 4.2 Unscaled RGBA plane (UNITY = 1): 7 words [X]

| Word | Name | Content |
|---|---|---|
| 0 | CTL0 | VALID, size 7, UNITY, format 7, order 3, expand 3 |
| 1 | POS0 | Bits 31:24 fixed alpha. Bits 23:12 Y start. Bits 11:0 X start [A1] |
| 2 | POS2 | Bits 31:30 alpha mode. Bits 27:16 source height. Bits 11:0 source width |
| 3 | POS3 | Context. The HVS writes it. Write 0 |
| 4 | PTR0 | Bus address of the pixels |
| 5 | PTR0 context | The HVS writes it. Write 0 |
| 6 | PITCH0 | Bytes from one line to the next |

- **C** X writes CTL0 with size 7 and puts the end word at word 7.
- **C** A unity plane has no POS1 word. A scaled plane has POS1 after POS0: bits 27:16 output height, bits 11:0 output width [A1].
- **C** A scaled plane of the firmware has: CTL0, POS0, POS1, POS2, POS3, PTR0, PTR0 context, PITCH0, LBM, H-PPF, V-PPF, PPF context, H kernel index, V kernel index (14 words) [A1].
- **C** The PPF word: bits 6:0 initial phase, bits 24:8 scale, bit 30 AGC [X].
- **O** The alignment rules for PTR0 and PITCH0.
- **O** Whether X start and Y start can be negative, or how a plane is clipped at the right and bottom edges. A cursor at an edge needs this.

### 4.3 Alpha

- **C** POS2 bits 31:30 = 1 is "fixed alpha": the plane uses the alpha of POS0 bits 31:24 [A1, X]. The firmware frame buffer plane uses mode 1 with alpha `0xff`.
- **O** The values 0, 2, and 3 of the alpha mode. A cursor needs the per-pixel alpha of the pixels.
- **O** Whether the HVS expects premultiplied alpha, and the bit that selects it.
- **O** The order of the planes: we expect that a later plane in the list is drawn above an earlier plane. A test must confirm it.
- **O** The role of `DISPBKGNDn` when the lowest plane has alpha below `0xff`.

## 5. Change of a display list

- **C** X writes all words of a new list in the display list memory first. Then it writes the start index to `DISPLISTn` [X].
- **C** `DISPLACTn` and `DISPLISTn` are separate registers, and their values can differ (`0x994` and `0x664` in A1).
- **O** When the HVS reads a new `DISPLISTn`: at the next start of frame, or at once. The A1 dump suggests a latch, with `DISPLACTn` as the list in use. A test must confirm it.
- **O** Whether the HVS reads the plane words again in each frame. If it does, a change to POS0 (the cursor position) in the live list takes effect at the next frame with no change of `DISPLISTn`. The risk is a torn frame if the write comes during the scan of the plane.
- **O** Which interrupt marks the start of a frame (the `DSPn_IRQ` bits of `DISPSTAT`, or the pixel valve `INTSTAT` at `0x7e807028`), and the bits of `PIXELVALVE2_INTEN` and `INTSTAT`.

A safe plan for a cursor (to test):

1. Read `DISPLIST1`. Copy the words of the firmware list up to its end word.
2. Write the copy, then the cursor plane (7 words), then an end word, in a free range of the display list memory.
3. Write the start index of the new list to `DISPLIST1`.
4. To move the cursor, use two lists. Write the new list in the list that is not in use, then write `DISPLIST1`.
5. Read `DISPLACT1` to see when the HVS uses the new list.

## 6. The firmware cursor

- **C** The mailbox has a cursor of the firmware [W]:
  - Tag `0x00008010` (set cursor info): width, height, unused, pointer to the pixels, hotspot X, hotspot Y. The response is 0 (valid) or 1 (invalid).
  - Tag `0x00008011` (set cursor state): enable, X, Y, flags. Flags bit 0 clear = display coordinates, set = frame buffer coordinates.
  - The pixels are 32-bit ARGB. With no set cursor info, the firmware uses a default cursor of 64x64 with the hotspot at 0,0.
- **C** W gives a limit on the size: the width and the height should be at least 16. The text of the upper limit was not clear in our read (**O**, probably 64x64).
- **O** Whether the firmware cursor is a plane in the list of channel 1. If it is, the firmware writes the list again on each call, and a list of our own must not be in use at that time.
- **O** Whether the firmware cursor works when the VPU firmware is idle and the ARM owns the display.

## 7. Open items in short

1. The latch time of `DISPLISTn`, and the meaning of `DISPLACTn`.
2. The alpha modes 0, 2, 3 and the premultiplied bit.
3. The free ranges of the display list memory, and when the firmware writes its list again.
4. The plane order, and the clip of a plane at the edges of the display.
5. The start of frame interrupt and its bits.
6. The pixel order values other than 3, and the other formats.
7. The upper size limit of the firmware cursor, and whether the firmware cursor is an HVS plane.

## Decision (2026-12-18)

- Use the BSD-3 Broadcom headers of rpi-open-firmware as the source of the register names and offsets.
- Use no code of x03, and no field name that only x03 or the asurati post gives. Their author read the Linux vc4 driver.
- Each fact that only the asurati post gives is a hypothesis. It enters the driver only after a board test confirms it, with `tclos::hvs` (a register dump, or one register changed at a time). The driver then cites the board test, not the post.

## Facts from the DeepWiki page "Display Subsystem" (W)

Source W: https://deepwiki.com/librerpi/rpi-open-firmware/8-display-subsystem, a prose summary of docs/*.txt of rpi-open-firmware (GPLv2+ outside the Broadcom code). The owner approved the use of the wiki prose on 2026-12-18; the code of the repo stays unread. Each fact is a hypothesis until a board test confirms it.

- **H** VC4 routing is fixed: HVS0 to PV0, HVS1 to PV2, HVS2 to PV1 or the transposer. PV2 (0x7e807000) drives HDMI.
- **H** PV registers: 0x00 C, 0x04 VC, 0x0c HORZA, 0x10 HORZB, 0x14 VERTA, 0x18 VERTB, 0x24 INTEN, 0x28 INTSTAT.
- **H** PV interrupt bits: 0 H-sync start, 1 H-back porch, 2 H-active, 3 H-front porch, 4 V-sync start, 5 V-back porch, 6 V-active, 7 V-front porch start (the point for a page flip), 8 V-front porch end, 9 video idle.
- **H** TPZ scale: 5.16 fixed point, scale = (dst << 16) / src; the word is (scale << 8) | iphase (8 bits), then the reciprocal ~0 / scale.
- **H** HVS rate: 4 pixels a cycle unscaled, 2 scaled, 1 palettized.
- **O** Context memory: W says 48 KB; the Broadcom header says 16 KiB at +0x2000. Test on the board.
- Board test 2026-12-18: a list written at index 0xd00 with the firmware plane and a second unity plane went live. `DISPLACT1` changed from 0x994 to 0xd00 at the next frame, and the context words of the new plane changed (the HVS reads it).

## Facts from the DeepWiki pages "Hardware Video Scaler (HVS)" and "Pixel Valves and Display Outputs" (W)

- **H** Context memory is 16 KB (lists, palettes, kernels); the FIFO RAM (16K pixels, 48 KB) is separate. This settles the conflict above.
- **H** Scale word (HVS page): scale = (source << 16) / dest, 5.16; word = (scale << 8) | iphase, then the reciprocal. The "Display Subsystem" page gives dest/source: a board test decides.
- **H** The up-scale kernel is cached: a change takes effect only when the kernel index in the list changes.
- **H** HVS channel 2 can feed the transposer: a write-back to memory, with an optional 90 degree turn, up to 1920 pixels a side.
- **H** PV2 (0x7e807000) registers: 0x00 C (bit 0 enable, 1 FIFO clear, 3:2 clock select, 20:15 FIFO full level), 0x04 VC (bit 0 video enable, 1 continuous, 4 interlace), 0x0c HORZA (15:0 hsync, 31:16 hbp), 0x10 HORZB (15:0 h active, 31:16 hfp), 0x14 VERTA, 0x18 VERTB (same layout, in lines), 0x24 INTEN, 0x28 INTSTAT (write 1 to clear), 0x2c STAT.
- **H** A vsync wait: clear INTSTAT bit 7, then poll until bit 7 is set (the start of the vertical front porch, the point for a flip).

## The plan for the HVS in TclOS (2026-12-18)

1. The smoke plane: an ARGB plane at a quarter of the size of the screen, scaled up by the HVS, over the app. The touch smoke and the rings draw only into it: no save of the pixels of the app, no repair after a frame.
2. Flips with no copy: the V3D renders to a linear buffer that the HVS scans (W, "V3D Graphics and Texture Formatting"). The app plane flips between two buffers at the vsync point (PV2 INTSTAT bit 7). This takes the copy of each frame away.
3. A smaller render: the app renders at a smaller size, and the HVS scales it to the screen, where the look stays good.

Each step needs the board tests of the open items above first: the alpha mode of a pixel, the scale words, and the vsync bit.

## Board tests of PV2, 2026-12-18 (pipe86, `tclos::pv`)

- Confirmed: PV2 at 0x7e807000 drives the HDMI panel. C = 0x00177005, VC = 0x00000003. HORZA 0x00600048 (hsync 72, hbp 96), HORZB 0x00180320 (active 800, hfp 24), VERTA 0x000a0007 (vsync 7, vbp 10), VERTB 0x000301e0 (active 480, vfp 3). The layout of the wiki holds: 992 x 500 clocks a frame.
- Confirmed: INTSTAT bit 7 latches only while INTEN bit 7 is set (with INTEN = 0 it stayed 0 for 2 s). A write of 1 clears it.
- Measured: with INTEN = 0x80, bit 7 comes each 16.81 ms (59.5 Hz; pixel clock 29.5 MHz). The firmware leaves INTEN at 0.
- Not yet known: whether the firmware's VPU takes the PV2 interrupt when INTEN is set; the test held it 2 s and reset INTEN to 0 with no fault.

## Board test of a plane of our own, 2026-12-19 (`tclos::plane`, ztk)

- Confirmed: a plane of 800x480 ARGB in a buffer of the ARM heap, at the bus address of `v3d.busOf` (the C alias, 0xc5322000), after a clean of the cache. The list was the 7 words of the firmware, our 7 words, and the end word, at index 0xe00. DISPLACT1 took 0xe00 at the next frame, and the context words of our plane changed: the pointer context went to 0xc5451e80, about 400 lines into the buffer. The HVS reads the buffer.
- Confirmed: the firmware list moves from boot to boot (0x994, then 0x664). Read DISPLIST1 (0x24) for its index each time; never write a fixed index back.
- Open: the look of each alpha mode. `tclos::plane test MODE` shows a red plane with an alpha from 0 at the left to 255 at the right; `tclos::plane off` ends it. The mode that fades from the left reads the alpha of each pixel.
