# References for the Tcl OS

`src/tclos.zig`, `src/uk/a64/`, and `src/uk/pi/`, the Tcl OS for the Raspberry Pi (ztcl#2440), use these sources. ztcl has no code of any of them, and no code of another operating system or boot loader.

## The peripherals of the BCM2835

Broadcom, "BCM2835 ARM Peripherals" (2012), with the errata of the Raspberry Pi documentation. https://datasheets.raspberrypi.com/bcm2835/bcm2835-peripherals.pdf

**License:** the text of the document. ztcl copies no text from it.

**How ztcl uses it:** the address map of section 1.2 (the bus addresses 0x7Exxxxxx), the GPIO function select and the pull sequence of chapter 6 (GPFSEL1, GPFSEL3 to GPFSEL5, GPPUD, GPPUDCLK0, GPPUDCLK1), the EMMC host of chapter 5, and the PL011 UART of chapter 13 (DR, FR, IBRD, FBRD, LCRH, CR, IMSC, ICR, and the divisor of the baud rate). The ARM address of the peripherals of the BCM2710 is 0x3F000000, from the Raspberry Pi documentation of the BCM2836 and later.

## The Raspberry Pi documentation

Raspberry Pi Ltd, "config.txt" and "The boot folder". https://www.raspberrypi.com/documentation/computers/config_txt.html

**License:** CC BY-SA 4.0. ztcl copies no text from it.

**How ztcl uses it:** the settings of `src/uk/pi/config.txt`: `arm_64bit`, `kernel`, `kernel_address`, `init_uart_clock`, `enable_uart`, and `gpu_mem`.

## The Arm architecture

Arm, "Arm Architecture Reference Manual for A-profile architecture" (DDI 0487). https://developer.arm.com/documentation/ddi0487/latest

**License:** the text of the document. ztcl copies no text from it.

**How ztcl uses it:** the exception levels and ERET, the registers SCR_EL3, HCR_EL2, CPTR_EL2, CNTHCTL_EL2, SCTLR_EL1, CPACR_EL1, VBAR_EL1, ESR_EL1, ELR_EL1, and FAR_EL1, the layout of the vector table, the generic timer (CNTFRQ_EL0, CNTVCT_EL0, CNTV_CVAL_EL0, CNTV_CTL_EL0) and the wake-up events of WFI, and the VMSAv8-64 translation: MAIR_EL1, TCR_EL1, TTBR0_EL1, and the formats of the block and table descriptors with a 4 KB granule.

Arm, "Arm Cortex-A53 MPCore Processor Technical Reference Manual" (DDI 0500). https://developer.arm.com/documentation/ddi0500/latest

**How ztcl uses it:** the core of the BCM2710: ARMv8.0-A with no LSE atomics, and the MPIDR_EL1 value of each core.

## Semihosting

Arm, "Semihosting for AArch32 and AArch64" (version 2.0). https://github.com/ARM-software/abi-aa/blob/main/semihosting/semihosting.rst

**License:** the text of the specification (CC BY-SA 4.0). ztcl copies no text from it.

**How ztcl uses it:** the test build ends QEMU with `HLT #0xF000`, the operation SYS_EXIT (0x18), and the reason ADP_Stopped_ApplicationExit (0x20026).

## QEMU

The QEMU documentation, "Raspberry Pi boards (raspi0, raspi1ap, raspi2b, raspi3ap, raspi3b, raspi4b)". https://www.qemu.org/docs/master/system/arm/raspi.html

**How ztcl uses it:** the test machine `raspi3b`, and the `-qtest` protocol for tests of its registers. ztcl reads no source code of QEMU.

## The mailbox of the firmware

The wiki of the firmware of the Raspberry Pi: "Mailboxes", "Accessing mailboxes", and "Mailbox property interface". https://github.com/raspberrypi/firmware/wiki/Mailbox-property-interface

**License:** the text of the wiki. ztcl copies no text and no code from it.

**How ztcl uses it:** the registers of mailbox 0 and 1, the property channel 8, the layout of a property buffer and its tags, the tag "Get ARM memory" (0x00010005), the framebuffer tags (0x00040001, 0x00040003, 0x00040008, 0x00048003 to 0x00048006), and the uncached bus alias 0xC0000000 of the RAM.

## The local peripherals of the BCM2836

Broadcom, "BCM2836 ARM-local peripherals" (QA7, revision 3.4). https://datasheets.raspberrypi.com/bcm2836/bcm2836-peripherals.pdf

**License:** the text of the document. ztcl copies no text from it.

**How ztcl uses it:** the timer interrupt control of core 0 (0x40000040), which sends the virtual timer to the IRQ line of the core. The BCM2710 has the same block.
