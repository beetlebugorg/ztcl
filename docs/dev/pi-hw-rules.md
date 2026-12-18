# The hardware rules of TclOS on the Pi

Each rule of the hardware that the code of TclOS (`src/uk/pi/`) must keep, with its source and the place in the code that keeps it. Read the source before a change to the hardware code, and cite it in the comment of the code.

## The sources

| Short name | Document |
|---|---|
| **3D guide** | Broadcom, *VideoCore IV 3D Architecture Reference Guide* (VideoCoreIV-AG100-R), https://docs.broadcom.com/doc/12358545 |
| **Peripherals** | Broadcom, *BCM2835 ARM Peripherals*, https://datasheets.raspberrypi.com/bcm2835/bcm2835-peripherals.pdf. The BCM2710A1 of the Pi Zero 2 W has the same peripherals at the base 0x3F00_0000. |
| **Board** | A test on the board, by the name of its build (`pipeNN`). For the parts with no public document: the power manager (PM), the bridges of the bus (ASB), the firmware, and the Wi-Fi chip. |

## The V3D

| Rule | Source | Code |
|---|---|---|
| The V3D is idle when V3D_PCS bits 0 to 3 (BMACTIVE, BMBUSY, RMACTIVE, RMBUSY) are clear. | 3D guide, Table 55 | `v3d.deinit` |
| A write of 1 to CTnCS bit 15 (CTRSTA) stops the control thread and resets its register. | 3D guide, Table 49 | `v3d.init`, `v3d.snapshot` |
| A pulse of the reset line (PM_GRAFX V3DRSTN) during a job that uses the bus hangs the bus, and the watchdog resets the board. Pulse only an idle V3D. | Board: pipe36, pipe45, pipe46 | `v3d.deinit` |
| No core may send a job while the V3D stops: stop it after the other cores park. | Board: pipe45, pipe46 | `chain.boot`, `chain.parkOthers` |
| A read of a register with the domain off, or during the reset pulse, hangs the bus. | Board: pipe36, pipe38 | `v3d.init` |
| A cold V3D needs its power domain off and on (mailbox 0x38030) before the first read of a register. With the toggle, IDENT0 reads 0xdeadbeef until a later call of mailbox 0x30012. | Board: pipe38, pipe41 | `v3d.init` |
| A shader read of memory must not go below the start of its buffer: lanes of a 2×2 quad left of x0 or above y0 give a negative offset, and the unsigned multiply makes it a wild address. Clamp the offsets at 0. | Board: pipe39; 3D guide, the QPU and the TMU | shaders `prim_{mask,lcd,erase,texmask}.tcl` |

## The SD host

| Rule | Source | Code |
|---|---|---|
| The card and the Wi-Fi chip share the one Arasan EMMC host by the function of GPIO 48 to 53 (ALT3 for the card). Only one may use it at a time. | Peripherals, GPIO alternate functions; Board | `sdcard.attach`, `wifi.withCard` |
| After a window of the card, the host needs its bus power, a bus of 4 bits, and its clock again before the Wi-Fi chip. | Board | `sdio.resumeHost` |
