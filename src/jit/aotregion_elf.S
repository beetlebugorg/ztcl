// The ELF form of the code region of the AOT runtime (aotregion.zig).
//
// The symbol ztcl_aot_region: 1 MiB in the section .text.ztcl_aot, with
// the flags of code ("ax"), so the loader maps it read and execute. The
// region starts with a header of 64 bytes: the marker "ztcl.aot.code.v1",
// the size of the region as a 32-bit word in little endian, and zeros.
// Trap instructions fill the rest: int3 on x86-64, brk #0 on arm64.
//
// This file is assembly and not global assembly in Zig, because the x86
// backend of Zig, which builds Debug code for x86-64, does not emit the
// global assembly of a module. build.zig adds the file to the module of a
// build with -Daot-region on ELF. The sizes are those of aotregion.zig,
// and its test checks them.
//
// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause

#define ZTCL_AOT_SIZE 1048576
#define ZTCL_AOT_HEADER 64

    .section .text.ztcl_aot,"ax",@progbits
    .p2align 16
    .globl ztcl_aot_region
    .type ztcl_aot_region,@object
ztcl_aot_region:
    .ascii "ztcl.aot.code.v1"
    .long ZTCL_AOT_SIZE
    .fill (ZTCL_AOT_HEADER - 20) / 4, 4, 0
#if defined(__x86_64__)
    .fill ZTCL_AOT_SIZE - ZTCL_AOT_HEADER, 1, 0xcc
#elif defined(__aarch64__)
    .fill (ZTCL_AOT_SIZE - ZTCL_AOT_HEADER) / 4, 4, 0xd4200000
#else
#error "the code region of the AOT runtime has no form for this CPU"
#endif
    .size ztcl_aot_region, ZTCL_AOT_SIZE
    .section .note.GNU-stack,"",@progbits
