# The hardware rules of TclOS on the Pi

Each rule of the hardware that the code of TclOS (`src/uk/pi/`) must keep, with its source and the place in the code that keeps it. Read the source before a change to the hardware code, and cite it in the comment of the code.

## The sources

| Short name | Document |
|---|---|
| **3D guide** | Broadcom, *VideoCore IV 3D Architecture Reference Guide* (VideoCoreIV-AG100-R), https://docs.broadcom.com/doc/12358545 |
| **Peripherals** | Broadcom, *BCM2835 ARM Peripherals*, https://datasheets.raspberrypi.com/bcm2835/bcm2835-peripherals.pdf. The BCM2710A1 of the Pi Zero 2 W has the same peripherals at the base 0x3F00_0000. |
| **Arm ref** | The registers and the instructions of Armv8-A, from Arm DDI0601: https://arm.jonpalmisc.com/ (a register: `latest_sysreg/AArch64-<name>.html`). |
| **Board** | A test on the board, by the name of its build (`pipeNN`), for the parts with no public document. |
| **Permissive code** | Code under MIT, BSD, ISC, Apache-2.0, or public domain, with its license. No copyleft code is a source, not even for facts (PROCESS.md). |

## The V3D

| Rule | Source | Code |
|---|---|---|
| The V3D turns on and off only through the firmware, mailbox tag 0x00030012 (1 on, 0 off). TclOS writes no register of the power manager. | `qpu_enable` of hello_fft, raspberrypi/userland (BSD-3-Clause) | `v3d.init`, `v3d.deinit` |
| IDENT0 reads 0x0244_3356 on a V3D that runs. | 3D guide, Table 79 | `v3d.init` |
| A power off during a job that hangs makes the firmware refuse the next power on. Turn the power off only when the V3D is idle. | Board: the bisect after pipe35 | `v3d.deinit` |
| The V3D is idle when V3D_PCS bits 0 to 3 (BMACTIVE, BMBUSY, RMACTIVE, RMBUSY) are clear. | 3D guide, Table 55 | `v3d.deinit` |
| A write of 1 to CTnCS bit 15 (CTRSTA) stops the control thread and resets its register. | 3D guide, Table 49 | `v3d.init`, `v3d.snapshot` |
| No core may send a job while the V3D stops: stop it after the other cores park. | Board: pipe45, pipe46 | `chain.boot`, `chain.parkOthers` |
| A read of a register with the domain off, or during the reset pulse, hangs the bus. | Board: pipe36, pipe38 | `v3d.init` |
| A shader read of memory must not go below the start of its buffer: lanes of a 2×2 quad left of x0 or above y0 give a negative offset, and the unsigned multiply makes it a wild address. Clamp the offsets at 0. | Board: pipe39; 3D guide, the QPU and the TMU | shaders `prim_{mask,lcd,erase,texmask}.tcl` |

## The SD host

| Rule | Source | Code |
|---|---|---|
| The card and the Wi-Fi chip share the one Arasan EMMC host by the function of GPIO 48 to 53 (ALT3 for the card). Only one may use it at a time. | Peripherals, GPIO alternate functions; Board | `sdcard.attach`, `wifi.withCard` |
| Set GPIO 48 to 53 to input before ALT3 when they come from ALT0. In QEMU raspi3b, the card goes to the SDHOST when the six pins are ALT0, and it goes back to the EMMC host only when the six pins are inputs. ALT3 alone leaves the EMMC host with no card, and CMD8 gets no answer. | QEMU 11.1.3 as a black box: writes to GPFSEL4 and GPFSEL5 through `-qtest`, with the trace `sdhci_set_inserted`; Peripherals, section 6.1 (all pins reset to input) | `sdcard.attach`; the check `tclos-sd` |
| After a window of the card, the host needs its bus power, a bus of 4 bits, and its clock again before the Wi-Fi chip. | Board | `sdio.resumeHost` |

## CPU

| Rule | Source |
|---|---|
| The cores have no Cryptographic Extension: no AES, SHA1, or SHA2 instructions. Build with `aes`, `sha2`, `sha3`, `sm4`, and `crypto` taken out of the `cortex_a53` model. An AES instruction stops the core with an undefined instruction. | Board: `tclos::cpu isar0` reads `0x10000` (AES 7:4, SHA1 11:8, SHA2 15:12 are 0; CRC32 19:16 is 1). Field layout: Arm ref, https://arm.jonpalmisc.com/latest_sysreg/AArch64-id_aa64isar0_el1.html. |

## The hardware cursor

- Two tags of the mailbox property interface: 0x00008010 (set cursor info: width, height, a word that is not used, the bus address of the pixels, hot spot x, hot spot y) and 0x00008011 (set cursor state: enable, x, y, flags). Source: the wiki of the firmware, "Mailbox property interface".
- The pixels are 32-bit ARGB, at most 64 by 64. The firmware reads them from the RAM: clean their lines before the info call.
- Flags bit 0 = 1 gives the position in the coordinates of the frame buffer. Measure on the board that the hot spot is under the finger.

## The map of the peripherals (bus addresses; ARM = bus - 0x7e000000 + 0x3f000000)

Source: the DeepWiki page "Peripheral Register Map" of rpi-open-firmware (prose; the owner approved the wiki 2026-12-18), from the Broadcom headers (BSD-3). Confirm each block on the board before a driver uses it.

- 0x7e004000 TXP (transposer), 0x7e007000 DMA 0-14 (0x100 apart), 0x7ee05000 DMA 15
- 0x7e00b000 ARM control: IRQ 0x200-0x224, SP804 timer 0x400, mailboxes 0x800
- 0x7e100000 PM and watchdog, 0x7e101000 CM, 0x7e102000 A2W (PLLs)
- 0x7e200000 GPIO, 0x7e201000 PL011, 0x7e202000 SDHOST, 0x7e203000 PCM/I2S, 0x7e204000 SPI0, 0x7e205000 I2C0, 0x7e20c000 PWM0, 0x7e215040 mini UART
- 0x7e300000 EMMC, 0x7e400000 HVS, 0x7e807000 PV2 (HDMI), 0x7e808000 HD, 0x7e902000 HDMI, 0x7ec00000 V3D, 0x7f000000 H.264

## Power domains (PM)

Source: the DeepWiki page "Power Management Domains" of rpi-open-firmware (prose; owner approved 2026-12-18). It replaces the facts of the PM_GRAFX step in `v3d.zig` that came from a GPL driver (audit item).

- The order of a power-up: clear the reset bits (RSTN); wait 15 us; set POWUP; poll POWOK (on a timeout, try CFG 1 to 3); set ISPOW (isolation power); set MEMREP; poll MRDONE; set ISFUNC (functional isolation).
- Each write to a PM register carries the PM password.
- Timeouts: POWOK 20 polls for each of 4 CFG values; MRDONE 20 polls. Each poll waits a few ticks of the oscillator (CM_OSCCOUNT), so the time does not depend on the CPU clock.
- The image domain powers up twice: CFG 1, then CFG 3.

## H.264 (later)

Source: the DeepWiki page "H.264 Video Codec" of rpi-open-firmware (prose; owner approved 2026-12-18).

- Decode and encode up to 1080p30, Level 4.0, no B-frames (IPPP), widths up to 2032 pixels.
- The block works on SAND: columns of 128 pixels, Y with NV12 UV. The ISP of the firmware converts each frame for an encode.
- The HVS can scan SAND as a plane (zero copy of decoded video).
- An encode writes its reference frames in 16-byte pieces: about 16 times the bytes of the frame.
- On bare metal the path is the firmware, through VCHIQ (the BSD userland of Raspberry Pi documents it).
