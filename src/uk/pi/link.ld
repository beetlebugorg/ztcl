/* The layout of the Tcl OS image for the Raspberry Pi (ztcl#2440). The
   firmware loads kernel8.img at 0x80000 (config.txt sets
   kernel_address) and starts the cores at the first byte, so the start
   code of boot.zig is first. The stack is after the BSS and outside it,
   so the start code clears only the BSS.
   Copyright (c) 2026 Jeremy Collins
   SPDX-License-Identifier: BSD-2-Clause */
ENTRY(_start)
SECTIONS
{
    . = 0x80000;
    __image_start = .;
    .text : { KEEP(*(.text.boot)) . = ALIGN(2048); KEEP(*(.text.vectors)) *(.text .text.*) }
    . = ALIGN(4096);
    .rodata : { *(.rodata .rodata.*) }
    . = ALIGN(4096);
    .data : { *(.data .data.*) }
    .bss (NOLOAD) : { . = ALIGN(16); __bss_start = .; *(.bss .bss.*) *(COMMON) . = ALIGN(16); __bss_end = .; }
    .stack (NOLOAD) : { . = ALIGN(4096); . += 0x800000; }
    __stack_top = .;
    . = ALIGN(4096);
    __image_end = .;
    /DISCARD/ : { *(.eh_frame*) *(.comment) }
}
