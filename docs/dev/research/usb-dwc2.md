# USB host on the Pi Zero 2 W: research for a bare-metal DWC2 driver

This note collects the facts that a bare-metal driver needs to find one USB HID boot keyboard on the Pi Zero 2 W.
The driver uses polling and no OS.
The keyboard is low speed or full speed.
It connects to the OTG port directly or through a hub.

Each fact has a mark:

- **C** (Confirmed): a source in the table below states the fact. The tag `[Sn §x p.y]` names the source, the section, and the page.
- **O** (Open): no source that we may read states the fact. A test on the board or more reading must settle it.

Rule for this note: we read no code or text under a copyleft license (GPL, LGPL, AGPL, MPL, CC BY-SA).
We did not read Linux, U-Boot, Circle, USPi, or the Raspberry Pi documentation site (CC BY-SA).
We checked the license of each source before we read it.

## Sources

| Id | Source | License | URL |
|---|---|---|---|
| S1 | TinyUSB, `src/portable/synopsys/dwc2/` (`dwc2_type.h`, `dwc2_common.c`, `hcd_dwc2.c`, `dwc2_bcm.h`), commit b6c2d865 | MIT (`dwc2_type.h` also has an ST notice, BSD-3-Clause) | https://github.com/hathach/tinyusb/tree/master/src/portable/synopsys/dwc2 |
| S2 | TinyUSB, `dwc2_info.md`: register dump of a BCM2711 (Pi 4) DWC2 core | MIT | https://github.com/hathach/tinyusb/blob/master/src/portable/synopsys/dwc2/dwc2_info.md |
| S3 | TinyUSB, `hw/bsp/broadcom_32bit/family.c` and `src/common/tusb_mcu.h` | MIT | https://github.com/hathach/tinyusb/blob/master/hw/bsp/broadcom_32bit/family.c |
| S4 | Adafruit broadcom-peripherals: `gen_svd.py`, `svd/chips/bcm2837.svd.jinja`, `svd/peripherals/synopsis_usb_dwc2.svd.jinja`, `broadcom/vcmailbox.c`, `broadcom/caches.c` | MIT | https://github.com/adafruit/broadcom-peripherals |
| S5 | Broadcom, BCM2835 ARM Peripherals, 06 Feb 2012 | Broadcom copyright (not copyleft) | https://datasheets.raspberrypi.com/bcm2835/bcm2835-peripherals.pdf |
| S6 | Raspberry Pi firmware wiki, Mailbox property interface | No license given (not copyleft) | https://github.com/raspberrypi/firmware/wiki/Mailbox-property-interface |
| S7 | ST RM0090 Rev 23, STM32F405/415/407/417/427/437/429/439 reference manual, chapter 35 (OTG_HS) | ST copyright (not copyleft) | https://www.st.com/resource/en/reference_manual/rm0090-stm32f405415-stm32f407417-stm32f427437-and-stm32f429439-advanced-armbased-32bit-mcus-stmicroelectronics.pdf |
| S8 | USB 2.0 Specification (usb_20.pdf in usb_20_20250603.zip) | USB-IF copyright (not copyleft) | https://www.usb.org/document-library/usb-20-specification |
| S9 | Device Class Definition for HID 1.11 | USB-IF copyright (not copyleft) | https://www.usb.org/sites/default/files/hid1_11.pdf |
| S10 | Raspberry Pi Zero 2 W product brief | Raspberry Pi Ltd copyright (not copyleft) | https://datasheets.raspberrypi.com/rpizero2/raspberry-pi-zero-2-w-product-brief.pdf |

Page numbers for S8 are the printed page numbers. Page numbers for S7 are the PDF page numbers (they are the same as the printed numbers).

## 1. The hardware

- **C** The Pi Zero 2 W has an RP3A0 package with a BCM2710A1 die and 512 MB of LPDDR2 [S10 p.1].
- **C** The board has one USB 2.0 interface with OTG, on a micro USB socket [S10 p.1, "Specification"].
- **C** The USB core is Synopsys DWC OTG IP. Broadcom refers to the Synopsys databook `DWC_otg_databook.pdf` for details [S5 §15 p.200].
- **C** The bus address of the USB block is 0x7E98_0000 [S5 §15.2 p.202].
- **C** On the BCM2837 the ARM physical base of the peripherals is 0x3F000000 [S4 `gen_svd.py`, bcm2837 entry]. The USB block is at peripheral base + 0x980000 [S4 `bcm2837.svd.jinja`]. So the ARM physical address is 0x3F980000.
- **O** The BCM2710A1 is the same design as the BCM2837 for the USB block and the peripheral base. No permissive source names the BCM2710A1 in this context. Read GSNPSID and GUID at 0x3F980040 and 0x3F98003C on the board to check.
- **C** The VideoCore mailbox is at peripheral base + 0xB880 (ARM physical 0x3F00B880 on the BCM2837) [S4 `bcm2837.svd.jinja`].

### 1.1 Build options of the Broadcom core

Broadcom lists the build options of the core [S5 §15.1 pp.200-202]. All are **C** from that table:

| Option | Value |
|---|---|
| Mode of operation | 0: HNP- and SRP-capable OTG (device and host) |
| Architecture | 2: Internal DMA |
| Point-to-point application only | 0: No (hubs and split transactions are possible) |
| High-speed PHY interface | 1: UTMI+ |
| USB 1.1 full-speed serial transceiver | 1: Dedicated FS |
| Data width of the UTMI+ interface | 0: 8 bits |
| Descriptor-based scatter/gather DMA | 0: No |
| Number of host mode channels | 8 |
| Periodic OUT channel support in host mode | 1: Yes |
| Total data FIFO RAM depth | 4096 (32-bit words) |
| Dynamic FIFO sizing | 1: Yes |
| Largest Rx data FIFO depth | 4096 |
| Largest non-periodic host Tx data FIFO depth | 1024 |
| Largest host mode Tx periodic data FIFO depth | 4096 |
| Non-periodic request queue depth | 8 |
| Host periodic request queue depth | 8 |
| Width of transfer size counters | 19 bits |
| Width of packet counters | 10 bits |
| Power-on value of the user ID register (GUID) | 0x2708A000 |
| Minimum AHB frequency less than 60 MHz | 1: Yes |

- **C** A register dump of the Pi 4 (BCM2711) core agrees with this table: GUID 0x2708A000, GSNPSID 0x4F54280A (core release 2.80a), GHWCFG2 0x228DDD50 (arch = internal DMA, num_host_ch field = 7, so 8 channels), GHWCFG3 0x0FF000E8 (dfifo_depth = 4080 words), GHWCFG4 0x1FF00020 (PHY data width 8 bits) [S2, column "BCM2711 (Pi4)"].
- **O** The GSNPSID and GHWCFG values of the Pi Zero 2 W. The Pi 4 values are a strong guide. Dump the registers on the board to confirm.
- **C** TinyUSB uses a total FIFO depth of 4096 words for all Broadcom chips [S1 `dwc2_bcm.h`]. It computes the depth as `ghwcfg3.dfifo_depth + EP_LOC_CNT` [S1 `dwc2_type.h`, `dwc2_controller_t`].

So the internal DMA question has an answer: **C** the Broadcom build has internal DMA (Architecture = 2) [S5 §15.1 p.200; S2].

### 1.2 Broadcom changes to the core

- **C** Broadcom added three registers at offsets 0x080 (USB_MDIO_CNTL), 0x084 (USB_MDIO_GEN), and 0x088 (USB_VBUS_DRV). They control the analog USB PHY and the connection to the VideoCore bus [S5 §15.2 pp.202-204].
- **C** USB_VBUS_DRV (0x088) holds the AXI priority (bits 19:16), a VBUS change IRQ (bits 9:8), `afe_non_driving` (bit 7), and the session signals: bit 3 A-session valid, bit 2 B-session valid, bit 1 VBUS valid, bit 0 session end [S5 Table 15-3 p.204]. Software must pass VBUS information between the controller and the external VBUS hardware [S5 p.204].
- **C** Broadcom changed GAHBCFG bits [4:1] [S5 §15.2 p.204]:
  - Bit 4 = 1: wait for all outstanding AXI writes before the core signals that DMA is done.
  - Bit 3: not used.
  - Bits [2:1]: the maximum AXI burst length, inverted: 00 = 4, 01 = 3, 10 = 2, 11 = 1.
  - In the generic core these bits are HBSTLEN (burst length/type) [S1 `dwc2_gahbcfg_t`]. See trap T4.
- **C** The MDIO interface needs a write of 0xFFFFFFFF before each access (no automatic preamble). A PHY bug needs a write of 0x00000000 after the access [S5 §15.2 p.203].

## 2. Register map (host mode)

Offsets are from the core base (0x3F980000). Offsets and bit positions are **C** from [S1 `dwc2_type.h`] unless a row names another source. Field meanings follow [S7 §35.12].

| Offset | Register | Use in host mode |
|---|---|---|
| 0x000 | GOTGCTL | OTG control and status. Bit 16 CIDSTS (connector ID), bit 18 ASVLD, bit 19 BSVLD. Bits 2..7 override VBUS valid, A-valid, B-valid. |
| 0x004 | GOTGINT | OTG interrupt (write 1 to clear). |
| 0x008 | GAHBCFG | Bit 0 GINT (global interrupt mask), bits 4:1 HBSTLEN (Broadcom: see §1.2), bit 5 DMAEN, bit 7 NPTXFELVL, bit 8 PTXFELVL. |
| 0x00C | GUSBCFG | Bits 2:0 TOCAL, bit 3 PHYIF16, bit 4 ULPI_UTMI_SEL, bit 6 PHYSEL (1 = FS serial transceiver), bits 13:10 TRDT, bit 15 PHYLPCS, bit 29 FHMOD (force host), bit 30 FDMOD (force device). |
| 0x010 | GRSTCTL | Bit 0 CSRST (core soft reset), bit 2 FCRST (frame counter reset), bit 4 RXFFLSH, bit 5 TXFFLSH, bits 10:6 TXFNUM (0x10 = all), bit 29 CSRST_DONE (core 4.20a and later), bit 30 DMAREQ, bit 31 AHBIDL. |
| 0x014 | GINTSTS | Bit 0 CMOD (1 = host), bit 1 MMIS, bit 2 OTGINT, bit 3 SOF, bit 4 RXFLVL, bit 5 NPTXFE, bit 24 HPRTINT, bit 25 HCINT, bit 26 PTXFE, bit 28 CIDSCHG, bit 29 DISCINT. |
| 0x018 | GINTMSK | Same bit layout as GINTSTS. |
| 0x020 | GRXSTSP | Read and pop (slave mode). Bits 3:0 channel number, bits 14:4 byte count, bits 16:15 DPID, bits 20:17 PKTSTS. Host PKTSTS: 2 = IN data packet, 3 = IN transfer done, 5 = data toggle error, 7 = channel halted. |
| 0x024 | GRXFSIZ | Bits 15:0 RxFIFO depth in words. |
| 0x028 | GNPTXFSIZ | Bits 15:0 start address, bits 31:16 depth (non-periodic Tx FIFO). |
| 0x02C | GNPTXSTS | Bits 15:0 free words in the NP Tx FIFO, bits 23:16 free request queue entries. |
| 0x03C | GUID | User ID. Broadcom power-on value 0x2708A000 [S5 p.202]. |
| 0x040 | GSNPSID | Synopsys ID and release. Upper 16 bits = 0x4F54 for an OTG core. |
| 0x044..0x050 | GHWCFG1..4 | Build options (read only). See §1.1. |
| 0x05C | GDFIFOCFG | Bits 15:0 GDFIFOCFG, bits 31:16 EPINFOBASE. TinyUSB sets both to the top of the FIFO RAM it uses. |
| 0x100 | HPTXFSIZ | Bits 15:0 start address, bits 31:16 depth (periodic Tx FIFO). |
| 0x400 | HCFG | Bits 1:0 FSLSPCS: 0 = 30/60 MHz, 1 = 48 MHz, 2 = 6 MHz. Bit 2 FSLSS (FS/LS only). |
| 0x404 | HFIR | Bits 15:0 FRIVL (PHY clocks per frame). Bit 16 RLDCTRL (core 2.92a and later). |
| 0x408 | HFNUM | Bits 15:0 frame number, bits 31:16 time left in the frame. |
| 0x410 | HPTXSTS | Periodic Tx FIFO and queue status. |
| 0x414 | HAINT | One bit for each channel with a pending interrupt. |
| 0x418 | HAINTMSK | Mask for HAINT. |
| 0x440 | HPRT | Root port. See §2.1. |
| 0x500 + 0x20·n | HCCHARn | See §2.2. |
| 0x504 + 0x20·n | HCSPLTn | See §2.2. |
| 0x508 + 0x20·n | HCINTn | See §2.2. Write 1 to clear. |
| 0x50C + 0x20·n | HCINTMSKn | Same layout as HCINTn. |
| 0x510 + 0x20·n | HCTSIZn | See §2.2. |
| 0x514 + 0x20·n | HCDMAn | DMA address of the channel buffer. The core increments it on each AHB transaction [S7 p.1431]. |
| 0xE00 | PCGCCTL | Bit 0 STPPCLK (stop PHY clock), bit 1 GATEHCLK, bit 2 PWRCLMP, bit 3 RSTPDWNMODULE, bit 4 PHYSUSP. Write 0 to bits 0..3 to run. |
| 0x1000 + 0x1000·n | FIFO n | Data FIFO window of channel n (slave mode). |

- **C** The channel stride is 0x20 bytes. There are 16 slots from 0x500 to 0x6FF [S1 `dwc2_regs_t`, `channel[16]`]. The Broadcom core has 8 channels [S5 p.201].

### 2.1 HPRT (0x440)

**C** [S1 `dwc2_hprt_t`; S7 §35.12.3 pp.1423-1424]:

| Bit | Name | Kind | Meaning |
|---|---|---|---|
| 0 | PCSTS | RO | A device is on the port. |
| 1 | PCDET | W1C | Connect detected. Sets HPRTINT. |
| 2 | PENA | W1C | Port enabled. Only the core sets it, after a reset. A write of 1 disables the port. |
| 3 | PENCHNG | W1C | Port enable changed. |
| 4 | POCA | RO | Over-current active. |
| 5 | POCCHNG | W1C | Over-current changed. |
| 6 | PRES | RW | Resume. |
| 7 | PSUSP | RW | Suspend. |
| 8 | PRST | RW | Port reset. |
| 11:10 | PLSTS | RO | Line status. |
| 12 | PPWR | RW | Port power. The core clears it on over-current. |
| 16:13 | PTCTL | RW | Test control. |
| 18:17 | PSPD | RO | Speed: 0 = high, 1 = full, 2 = low. |

- **C** To change one RW bit, read HPRT, clear the W1C bits (PCDET, PENA, PENCHNG, POCCHNG; TinyUSB also masks PSUSP), set the RW bit, and write [S1 `hcd_dwc2.c`, `HPRT_W1_MASK`, `hcd_port_reset`]. If PENA stays in the value, the write disables the port [S7 p.1424, PENA].

### 2.2 Channel registers

HCCHARn **C** [S1 `dwc2_channel_char_t`; S7 p.1425]:

| Bits | Name | Meaning |
|---|---|---|
| 10:0 | MPSIZ | Maximum packet size. |
| 14:11 | EPNUM | Endpoint number. |
| 15 | EPDIR | 1 = IN. |
| 17 | LSDEV | 1 = low-speed device. |
| 19:18 | EPTYP | 0 control, 1 isochronous, 2 bulk, 3 interrupt. |
| 21:20 | MC/EC | Transactions per (micro)frame, or error count for a split. TinyUSB writes 1; 0 is reserved [S1 `hcd_edpt_open` comment]. |
| 28:22 | DAD | Device address. |
| 29 | ODDFRM | 1 = do the periodic transfer in an odd (micro)frame [S7 p.1425]. |
| 30 | CHDIS | Channel disable. |
| 31 | CHENA | Channel enable. |

HCSPLTn **C** [S1 `dwc2_channel_split_t`]:

| Bits | Name | Meaning |
|---|---|---|
| 6:0 | PRTADDR | Port number on the hub that has the transaction translator (TT). |
| 13:7 | HUBADDR | USB address of that hub. |
| 15:14 | XACTPOS | Position for isochronous OUT splits. 3 = all. |
| 16 | COMPLSPLT | 1 = send a complete-split. 0 = send a start-split. |
| 31 | SPLITEN | 1 = split transactions on. |

HCTSIZn **C** [S1 `dwc2_channel_tsize_t`]:

| Bits | Name | Meaning |
|---|---|---|
| 18:0 | XFRSIZ | Transfer size in bytes. The core counts it down. |
| 28:19 | PKTCNT | Packet count. A zero-length packet counts as 1. |
| 30:29 | DPID | 0 DATA0, 1 DATA2, 2 DATA1, 3 SETUP (MDATA for OUT). |
| 31 | DOPNG | Do PING (high-speed OUT only). |

HCINTn **C** [S1 `HCINT_*` defines]: bit 0 XFRC (transfer complete), 1 CHH (channel halted), 2 AHBERR, 3 STALL, 4 NAK, 5 ACK, 6 NYET, 7 TXERR (transaction error), 8 BBERR (babble), 9 FRMOR (frame overrun), 10 DTERR (data toggle error).

## 3. Power-on through the firmware

- **C** Power on the USB block with the mailbox property tag "Set power state" (0x00028001). The request has two words: device ID, then state [S6, "Set power state"].
- **C** State bit 0 = on. State bit 1 = wait for stable power. Bits 2..31 = 0 [S6].
- **C** The response state bit 0 = on. Response bit 1 = 1 means "device does not exist" [S6].
- **C** The device ID of the USB HCD is 0x00000003 [S6, "Power" device IDs].
- **C** TinyUSB on Broadcom calls `vcmailbox_set_power_state(VCMAILBOX_DEVICE_USB_HCD, true)` before it starts the stack [S3 `family.c`]. That call sends state 0x3 (on and wait) [S4 `vcmailbox.c`].
- **C** The buffer starts with the total size and the code 0x00000000 (process request). A good response code is 0x80000000. 0x80000001 is a parse error [S6, "Buffer contents"].
- **C** The buffer must be 16-byte aligned. The mailbox carries only the upper 28 bits of the address [S6].
- **C** Channel 8 carries requests from the ARM to the VideoCore [S6].
- **C** "Get timing" (0x00020002) gives the wait time in microseconds after power on [S6].
- **O** The address form of the mailbox buffer (ARM physical or bus address with the 0xC0000000 alias). S6 does not say. See trap T1.
- **C** A good check after power-on: the upper 16 bits of GSNPSID read 0x4F54 [S1 `check_dwc2`, `DWC2_OTG_ID`]. TinyUSB treats another value as "clock or power is off".

## 4. Core reset and init

This is the order that TinyUSB uses [S1 `dwc2_common.c` `dwc2_core_init`, `hcd_dwc2.c` `hcd_init`]. Each step is **C** from S1 unless marked.

1. Check GSNPSID (see §3).
2. Clear GAHBCFG.GINT.
3. PHY select. For the UTMI+ high-speed PHY: clear GUSBCFG.PHYSEL, clear ULPI_UTMI_SEL, set PHYIF16 only if GHWCFG4 says 16 bits. On the Broadcom core the width is 8 bits [S2], so PHYIF16 = 0.
4. Core reset:
   1. Wait for GRSTCTL.AHBIDL = 1.
   2. Read GSNPSID first. The register is not readable during reset.
   3. Set GRSTCTL.CSRST.
   4. Before core 4.20a, wait for CSRST to clear. (The Broadcom core is 2.80a [S2], so this branch applies.)
   5. Wait for AHBIDL = 1 again.
   - S7 confirms: CSRST clears all CSR bits except some PCGCCTL bits, HCFG.FSLSPCS, and DCFG.DSPD [S7 GRSTCTL, p.1405].
   - S1 says (from the databook) to wait at least 3 PHY clocks after CSRST clears before a PHY-domain access.
5. Set GUSBCFG.TRDT to 9 for an 8-bit UTMI+ interface, or 5 for 16 bits. Do this after the reset, because the reset clears it.
6. Set GUSBCFG.TOCAL to 7.
7. Clear PCGCCTL bits STPPCLK, GATEHCLK, PWRCLMP, RSTPDWNMODULE.
8. Flush all Tx FIFOs (GRSTCTL.TXFNUM = 0x10, TXFFLSH = 1, wait for clear). Flush the RxFIFO (RXFFLSH = 1, wait for clear). S7 says that RXFFLSH takes 8 clocks to clear [S7 p.1405].
9. Write 0xFFFFFFFF to GINTSTS and GOTGINT. Write 0 to GINTMSK.
10. DMA mode: set GAHBCFG.DMAEN. TinyUSB notes that DMA "seems to be only settable after a core reset". Slave mode: unmask GINTSTS.RXFLVL.
11. If GSNPSID ≥ 2.92a, set HFIR.RLDCTRL. (Not on the 2.80a core.)
12. Force host mode: clear GUSBCFG.FDMOD, set GUSBCFG.FHMOD. Wait for GINTSTS.CMOD = 1.
    - **C** S7 says: wait at least 25 ms after FHMOD before the change takes effect [S7 GUSBCFG bit 29, p.1400].
    - **C** FHMOD forces host mode "irrespective of the ID input pin" [S7 p.1400].
13. HCFG.FSLSS: clear it for high speed, set it for FS/LS only.
14. Set the FIFO sizes (§5).
15. Write HPRT with the W1C bits, then write HPRT = PPWR (VBUS on).
16. Unmask OTGINT, HPRTINT, HCINT, DISCINT in GINTMSK. Set GINT. (With polling, read GINTSTS and leave GINT clear. GINTSTS shows status bits with masks off: **O**, check on the board.)

- **C** S7 gives the general core init order: GAHBCFG (DMA bit, burst length, GINT, RXFLVL, PTXFELVL), then GUSBCFG (HNP, SRP, TOCAL, TRDT), then unmask OTGINT and MMIS [S7 §35.13.1 p.1478].
- **O** The meaning of the Broadcom AXI bits for a good DMA setup. See trap T4.

## 5. FIFO sizing

- **C** The FIFO RAM is 4096 words on the Broadcom core, with dynamic sizing [S5 p.201]. GHWCFG3 reports 4080 words for the Pi 4 [S2].
- **C** In DMA mode TinyUSB keeps one word for each channel at the top of the RAM: `dfifo_top = depth − channel_count` [S1 `dfifo_host_init`].
- **C** TinyUSB layout for a high-speed PHY [S1 `dfifo_host_init`]:
  - NP Tx FIFO = 2 × (512 / 4) = 256 words.
  - RxFIFO = 2 × (ptx_largest + 2) + channel_count, with ptx_largest = 1024 / 4 = 256 words. So 2 × 258 + 8 = 524 words.
  - Periodic Tx FIFO = the rest.
  - GRXFSIZ = rx size (start address 0).
  - GNPTXFSIZ = (np size << 16) | (top − np size).
  - HPTXFSIZ = (p size << 16) | (top − np size − p size).
  - GDFIFOCFG = (top << 16) | top.
- **C** S7 lists the host init steps: program GRXFSIZ, GNPTXFSIZ, HPTXFSIZ after the port is up [S7 §35.13.2 steps 12-14, p.1478].
- For one keyboard, small FIFOs are enough: 8-byte packets, 64-byte control packets. The TinyUSB numbers fit well inside 4096 words.

## 6. Port power, reset, enable, speed

**C** S7 gives the host port sequence [S7 §35.13.2 p.1478]:

1. Unmask HPRTINT.
2. Program HCFG.
3. Set HPRT.PPWR. This drives VBUS.
4. Wait for HPRT.PCDET (connect).
5. Set HPRT.PRST.
6. Wait at least 10 ms.
7. Clear HPRT.PRST.
8. Wait for HPRT.PENCHNG.
9. Read HPRT.PSPD.
10. Program HFIR for the PHY clock.
11. Program HCFG.FSLSPCS for the speed. If FSLSPCS changed, reset the port again.
12. Program the FIFO sizes.

USB 2.0 timing **C**:

- The attach debounce interval (TATTDB) is at least 100 ms [S8 §7.1.7.3; Table 7-14 p.188].
- A hub drives reset for 10 to 20 ms (TDRST) [S8 Table 7-13 p.186].
- A reset from a root port must last at least 50 ms (TDRSTR), and may be a series of TDRST pulses [S8 §7.1.7.5 p.153; Table 7-13 p.186].
- Reset recovery (TRSTRCY) is at least 10 ms [S8 §7.1.7.5 p.153; Table 7-14 p.188].
- After the Status stage of SET_ADDRESS, the device has 2 ms of recovery [S8 §9.2.6.3 p.246].

TinyUSB speed and frame setup **C** [S1 `port0_enable`, `hprt_speed_get`]:

- PSPD 0 = high, 1 = full, 2 = low.
- With the UTMI+ PHY (PHYSEL = 0): FSLSPCS = 0 (30/60 MHz). The PHY clock is 60 MHz for 8 bits, 30 MHz for 16 bits.
- With the UTMI+ PHY and a speed that is not high: TinyUSB sets GUSBCFG.PHYLPCS (48 MHz low-power clock).
- With the FS serial PHY (PHYSEL = 1): FSLSPCS = 1 (48 MHz) for full speed, 2 (6 MHz) for low speed.
- HFIR = 125 × clock_MHz − 1 for high speed. HFIR = 1000 × clock_MHz − 1 for full and low speed. S1 says "the −1 is correct; the databook was corrected in 3.30a".
- **C** S7 says HFIR may be written only after HPRT.PENA is set. If it is not written, the core computes it from FSLSPCS [S7 HFIR, p.1420].
- **O** The correct HFIR and FSLSPCS for a low-speed keyboard on the root port of the Broadcom UTMI+ PHY. TinyUSB uses 60 MHz in the HFIR math but also sets PHYLPCS. Test on the board: watch HFNUM for a 1 ms frame.
- **O** Whether a low-speed device works on the root port with the HS PHY selected, or needs HCFG.FSLSS = 1 and a port reset. Test on the board.

## 7. Channels and transfers

### 7.1 Channel init

**C** [S7 §35.13.5 "Channel initialization" p.1480]:

1. Unmask the channel interrupt (GINTMSK.HCINT), HAINTMSK for the channel, and the HCINTMSK bits of interest.
2. Write HCTSIZn: total bytes, packet count (with short packets), initial PID.
3. Write HCSPLTn for split transactions only.
4. Write HCDMAn with the buffer start address (DMA mode).
5. Write HCCHARn: type, speed, direction, address, and so on. Set CHENA only when you are ready.

### 7.2 Halt a channel

- **C** Set CHDIS and CHENA in HCCHARn. Wait for HCINTn.CHH before you use the channel again [S7 "Halting a channel" p.1480].
- **C** In slave mode, the application must disable the channel after XFRC (non-periodic IN), STALL, TXERR, BBERR, DTERR, or a disconnect [S7 p.1480].
- **C** In DMA mode, do not set CHDIS on a non-split periodic channel. The core halts it at the end of the next (micro)frame and gives CHH [S1 `channel_disable` comment, from the databook]. For split channels, CHDIS is allowed only in some cases, such as NAK and frame overrun [S1 same comment].

### 7.3 Control transfers

- **C** A control transfer is three stages on one channel: SETUP (8 bytes, PID = SETUP), optional DATA, STATUS. The data and status stages start with DATA1 [S1 `channel_xfer_start`: "control data and status stage always start with DATA1"].
- **C** The control max packet size is 8 bytes for low speed; 8, 16, 32, or 64 for full speed; 64 for high speed [S8 §5.5.3 p.39].
- **C** Standard request codes: GET_STATUS 0, CLEAR_FEATURE 1, SET_FEATURE 3, SET_ADDRESS 5, GET_DESCRIPTOR 6, GET_CONFIGURATION 8, SET_CONFIGURATION 9 [S8 Table 9-4 p.251].
- **C** Descriptor types: DEVICE 1, CONFIGURATION 2, STRING 3, INTERFACE 4, ENDPOINT 5 [S8 Table 9-5 p.251]. HID 0x21, REPORT 0x22 [S9 §7.1 p.49]. HUB 0x29 [S8 §11.23.2.1 p.417].
- **C** DMA mode control OUT/SETUP: enable the channel; the core fetches the data from HCDMA; it gives CHH after the last packet [S7 "Bulk and control OUT/SETUP transactions in DMA mode" p.1501].
- **C** DMA mode control IN: enable the channel; the core writes the data to memory; it gives CHH when the disable request reaches the top of the queue [S7 "Bulk and control IN transactions in DMA mode" p.1501].
- **C** In DMA mode the core handles NAK and NYET on OUT itself and rewinds the buffer [S7 "NAK and NYET handling with internal DMA" p.1501].
- **C** TinyUSB in DMA mode unmasks only HCINT.CHH, then reads HCINT on CHH to find the cause (XFRC, STALL, NAK, ACK, NYET, TXERR, ...) [S1 `channel_xfer_start`, `handle_channel_in_dma`].

### 7.4 Interrupt IN (the keyboard report)

- **C** DMA mode interrupt IN: enable the channel. The core sends the IN token at the start of the next (odd) (micro)frame. When the packet is in memory, the core gives CHH. Then set up the channel again for the next transfer [S7 "Interrupt IN transactions in DMA mode" p.1502].
- **C** TinyUSB sets ODDFRM for a periodic channel to the parity of the next frame: `ODDFRM = (HFNUM & 1) ^ 1` [S1 `channel_enable`].
- **C** A low-speed interrupt endpoint has a period of 10 to 255 ms. A full-speed one has 1 to 255 ms [S8 §5.7.4 p.51].
- **C** The maximum data payload of a low-speed device is 8 bytes [S8 §8.4.4 p.206].
- A NAK on an interrupt IN means "no new data". With polling: on CHH with NAK, enable the channel again in a later frame. With the keyboard idle rate (§9), NAK is the normal answer.
- The data toggle alternates DATA0/DATA1 for each good packet. **C** TinyUSB saves the PID from HCTSIZ after XFRC for the next transfer [S1 `handle_channel_in_dma`: `edpt->next_pid = hctsiz.pid`].

### 7.5 DMA mode or slave mode

- **C** DMA mode: one CHH for each transfer; data goes to memory at HCDMA [S7 §35.13.4, p.1501-1502].
- **C** Slave mode: the CPU must pop GRXSTSP, read the data from the FIFO window, and for OUT write the FIFO. For IN, each NAK needs a new channel enable from software [S1 `channel_xfer_start` slave branch comment].
- **C** TinyUSB uses DMA only when GHWCFG2.ARCH = 2 (internal DMA) and the build option is on [S1 `dma_host_enabled`].
- Assessment (not a fact): DMA mode is simpler for a polled keyboard driver. It has fewer status paths and no FIFO reads. The cost is two traps: the bus address (T1) and the data cache (T2). Slave mode avoids both traps, but needs the RxFIFO and request queue logic.
- **O** Whether slave mode works on the Broadcom core. S5 shows that the core has internal DMA; S7 shows that DMAEN = 0 selects slave mode on a core with DMA. No source tests the Broadcom core in slave mode.

## 8. Hubs and split transactions

### 8.1 Hub class requests

**C** [S8 §11.24.2, Tables 11-15, 11-16, 11-17 pp.420-421]:

- GetHubDescriptor: bmRequestType 0xA0, GET_DESCRIPTOR (6), wValue = 0x29 << 8.
- GetPortStatus: 0xA3, GET_STATUS (0), wIndex = port, wLength = 4.
- SetPortFeature: 0x23, SET_FEATURE (3), wValue = feature, wIndex = port.
- ClearPortFeature: 0x23, CLEAR_FEATURE (1).
- Port features: PORT_CONNECTION 0, PORT_ENABLE 1, PORT_SUSPEND 2, PORT_OVER_CURRENT 3, PORT_RESET 4, PORT_POWER 8, PORT_LOW_SPEED 9, C_PORT_CONNECTION 16, C_PORT_ENABLE 17, C_PORT_SUSPEND 18, C_PORT_OVER_CURRENT 19, C_PORT_RESET 20.
- **C** wPortStatus bits: 0 connection, 1 enable, 2 suspend, 3 over-current, 4 reset, 8 power, 9 low speed, 10 high speed [S8 Table 11-21 p.427].
- **C** wPortChange bits: 0 C_PORT_CONNECTION, 1 C_PORT_ENABLE, 2 C_PORT_SUSPEND, 3 C_PORT_OVER_CURRENT, 4 C_PORT_RESET [S8 Table 11-22 p.431].
- **C** The hub class code is 0x09 [S8 §11.23.1 p.408].
- **C** The hub descriptor field bPwrOn2PwrGood gives the time from port power-on to good power [S8 §11.23.2.1]. Wait that long after SetPortFeature(PORT_POWER).

### 8.2 Split transactions

- **C** A split transaction is used only between the host and a high-speed hub that has a full- or low-speed device below it [S8 §8.4.2.1 p.199].
- **C** A split has two parts: a start-split (SSPLIT) and a complete-split (CSPLIT) [S8 §8.4.2.1].
- **C** The SPLIT token has: hub address (7 bits), SC (0 = start, 1 = complete), port (7 bits), S (speed: 0 full, 1 low), E, ET (endpoint type) [S8 §8.4.2.2 Figure 8-10 p.202].
- **C** On the core, the driver writes the hub address and port to HCSPLTn and sets SPLITEN. COMPLSPLT selects start or complete [S1 `dwc2_channel_split_t`; S7 §35.13.5 step 6].
- **C** The hub address and port are those of the hub with the transaction translator. For a single-TT hub the port field may be ignored [S8 §8.4.2.2 p.202]. TinyUSB uses the nearest high-speed hub [S1 `hcd_dwc2.c` header comment].
- **C** For a low-speed device behind a high-speed hub, set HCCHAR.LSDEV = 1 and the split fields [S1 `hcd_edpt_open`].
- **C** TinyUSB split flow in DMA mode [S1 `handle_channel_in_dma`]:
  1. Start-split with COMPLSPLT = 0.
  2. On CHH with ACK: set COMPLSPLT = 1 and enable the channel again (complete-split).
  3. On CHH with NYET: the hub has no result yet. Keep COMPLSPLT = 1 and send the complete-split again.
  4. On CHH with NAK or DTERR: set COMPLSPLT = 0 and start again with a start-split.
  5. On CHH with XFRC: done. One split moves one packet at most.
- **C** Interrupt split scheduling rules [S8 §11.18.4 pp.374-375]:
  - Never schedule a start-split in microframe Y6.
  - Schedule one start-split in the microframe before the transaction is budgeted on the FS/LS bus.
  - Schedule a complete-split in each of the two microframes after the first budgeted microframe, and one more in the third unless the transaction started in Y6.
  - Never more than one complete-split for the same transaction in one microframe.
- **C** The TT does not retry an interrupt transaction on the FS/LS bus after an error [S8 §11.20 p.383].
- **C** TinyUSB notes: a NYET on the last complete-split is an error by §11.18.8 case 4, but late service or a busy TT also gives NYET, so TinyUSB does not count it [S1 `hcd_dwc2.c` header comment].
- **O** The exact HFNUM microframe arithmetic for the Broadcom core in split mode. TinyUSB has a full scheduler. A simple polled driver can use one start-split, then complete-splits in the next microframes until a result or a timeout. Test it.

### 8.3 Low speed behind a full-speed hub

- **C** On a full-speed bus, the host sends a full-speed PRE (preamble) before a low-speed packet [S8 §8.6.5 p.235].
- **C** A low-speed device on the root port uses no preamble [S1 ESP32 note above `DWC2_LS_ONE_XACT_PER_FRAME`].
- **O** Whether the Broadcom core sends PRE by itself when LSDEV = 1 and the root port runs at full speed. TinyUSB has a work-around for a preamble hang on the ESP32 FS core only [S1].

## 9. HID boot keyboard

- **C** Interface class 0x03 (HID) [S9 Appendix E p.67]. Subclass 1 = boot interface [S9 §4.2 p.8]. Protocol 1 = keyboard, 2 = mouse [S9 §4.3 p.9].
- **C** HID request codes: GET_REPORT 0x01, GET_IDLE 0x02, GET_PROTOCOL 0x03, SET_REPORT 0x09, SET_IDLE 0x0A, SET_PROTOCOL 0x0B [S9 §7.2 p.51].
- **C** SET_PROTOCOL: bmRequestType 0x21, bRequest 0x0B, wValue 0 = boot protocol (1 = report protocol), wIndex = interface, wLength 0 [S9 §7.2.6 p.54].
- **C** Devices start in report protocol. The host must set the protocol it wants [S9 §7.2.6 p.54; Appendix F.5 p.75].
- **C** SET_IDLE: bmRequestType 0x21, bRequest 0x0A, wValue high byte = duration in 4 ms units (0 = forever), low byte = report ID, wIndex = interface, wLength 0 [S9 §7.2.4 p.52-53].
- **C** With idle duration 0, the endpoint NAKs polls until the report changes [S9 §7.2.4 p.53].
- **C** The recommended default idle rate for keyboards is 500 ms [S9 §7.2.4 p.53].
- **C** The boot keyboard input report is 8 bytes: byte 0 modifier bits, byte 1 reserved, bytes 2..7 key codes 1..6 [S9 Appendix B.1 p.60].
- **C** The output report is 1 byte of LEDs: bit 0 Num Lock, 1 Caps Lock, 2 Scroll Lock, 3 Compose, 4 Kana [S9 Appendix B.1 p.60].
- **C** When too many keys are down, the keyboard reports the phantom state with ErrorRollOver in all array bytes [S9 Appendix C p.62].

Enumeration order for one keyboard (from S8 chapter 9 and S9; the order is the usual one, **C** for each request, not for the order):

1. Port reset, speed detect (§6).
2. GET_DESCRIPTOR(DEVICE), first 8 bytes, at address 0, to learn bMaxPacketSize0.
3. SET_ADDRESS(n). Wait 2 ms.
4. GET_DESCRIPTOR(DEVICE) full, then GET_DESCRIPTOR(CONFIGURATION) (9 bytes, then wTotalLength).
5. Find the interface with class 3, subclass 1, protocol 1, and its interrupt IN endpoint.
6. SET_CONFIGURATION(bConfigurationValue).
7. SET_PROTOCOL(0) on the interface.
8. SET_IDLE(0) (optional).
9. Poll the interrupt IN endpoint with an 8-byte buffer, at the bInterval period.

If the device is a hub (class 9), run §8.1 on each port first, and then run this list for the keyboard with the split fields set.

## 10. Known traps on the Pi

- **T1 (O) DMA address form.** S5 says that DMA engines must use bus addresses, and that RAM has the bus address 0xC0000000 + physical (the "uncached" alias for the VideoCore L2) [S5 §1.2.3-1.2.4 p.6]. This is **C** for the BCM2835 DMA engines. It is **O** whether the USB core's AHB/AXI master needs the same alias on the BCM2710A1. TinyUSB writes the plain pointer to HCDMA [S1 `channel_xfer_start`: `channel->hcdma = (uintptr_t) dma_buf`], but no source shows TinyUSB host mode tested on a Pi. Test both forms on the board.
- **T2 (C/O) Data cache.** **C** TinyUSB on Broadcom has hooks to clean and invalidate the data cache for DMA buffers [S1 `dwc2_bcm.h`: `dcache_clean`, `dcache_invalidate`]. The Adafruit code uses `dc cvac` on AArch64 and reads the line size from CTR_EL0 [S4 `caches.c`]. **C** TinyUSB cleans the buffer before an OUT and invalidates it after an IN [S1 `channel_xfer_start`, `handle_channel_in_dma`]. **O** The cache line size on the Cortex-A53 of this board (read CTR_EL0). Keep DMA buffers aligned to the line size, or map them as non-cacheable.
- **T3 (C) Firmware power-on.** The USB block needs the mailbox "Set power state" call for device 3 before register access [S3, S6]. Without it, GSNPSID does not read 0x4F54xxxx [S1 `check_dwc2`].
- **T4 (C/O) GAHBCFG bits [4:1].** **C** On Broadcom these are AXI controls, with an inverted burst field [S5 §15.2 p.204]. **C** TinyUSB writes HBSTLEN_2 = 0b11 at bits [2:1] in DMA mode [S1 `dwc2_core_init`, `GAHBCFG_HBSTLEN_2`]. On Broadcom that value means "maximum AXI burst length 1", and bit 4 (wait for AXI writes) stays 0. **O** The best value. Bit 4 = 1 looks right for an IN buffer that the CPU reads at once after CHH. Test it.
- **T5 (C) Memory barriers.** The BCM2835 AXI bus can return reads out of order between peripherals. Put a write barrier before the first write to a peripheral and a read barrier after the last read [S5 §1.3 p.7]. The USB driver also talks to the mailbox and the timer, so this applies.
- **T6 (C) HPRT W1C bits.** A read-modify-write of HPRT that keeps PENA = 1 disables the port [S7 p.1424; S1 `HPRT_W1_MASK`].
- **T7 (C) FHMOD delay.** Wait at least 25 ms after GUSBCFG.FHMOD [S7 p.1400].
- **T8 (O) VBUS on the OTG port.** S5 says software must pass VBUS state between the controller and the VBUS hardware through USB_VBUS_DRV [S5 p.204]. It is **O** how the Pi Zero 2 W wires VBUS of the OTG socket. It is **O** whether software must write USB_VBUS_DRV bits 1..3 (VBUS valid, A-valid, B-valid) for host mode, or whether the GOTGCTL override bits are needed. Test: read HPRT.PCSTS with a keyboard on an OTG adapter.
- **T9 (O) Low-speed on the root port with the UTMI+ PHY.** See §6. TinyUSB sets PHYLPCS for FS/LS. The effect on the Broadcom PHY is not documented in a source we may read.
- **T10 (C) Core release 2.80a.** CSRST self-clears on this release (no CSRST_DONE) [S1 `reset_core`; S2 GSNPSID]. HFIR.RLDCTRL is not present (2.92a and later) [S1 `hcd_init`].

## 11. Open items, in order of risk

1. T1: the DMA address form (plain physical or 0xC0000000 alias) for HCDMA on the BCM2710A1.
2. T8: VBUS and session signals on the Pi Zero 2 W OTG socket for forced host mode (USB_VBUS_DRV, GOTGCTL overrides).
3. T9 and §6: HFIR, FSLSPCS, and PHYLPCS for a low-speed keyboard on the root port.
4. §8.2: split timing for a low-speed keyboard behind a high-speed hub, with polling.
5. T4: the right Broadcom AXI bits in GAHBCFG.
6. §1: a register dump (GSNPSID, GHWCFG1..4) on the Pi Zero 2 W.
7. §7.5: slave mode on the Broadcom core, as a fallback if DMA fails.

The first board test answers items 1, 2, and 6: power on, dump the ID registers, force host mode, power the port, and read HPRT with a keyboard on the OTG adapter.
