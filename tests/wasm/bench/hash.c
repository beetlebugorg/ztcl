// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause
// A kernel of the speed bench of the wasm engine (docs/dev/speed-wasm-engine.md).
// FNV-1a over a 64 KiB buffer of xorshift bytes, 1,500 times.
#include <stdio.h>
#include <stdint.h>
static uint8_t buf[1<<16];
int main(void){ uint64_t x=88172645463325252ull; for(int i=0;i<(1<<16);i++){ x^=x<<13; x^=x>>7; x^=x<<17; buf[i]=(uint8_t)x; }
 uint64_t acc=0; for(int r=0;r<1500;r++){ uint64_t h=1469598103934665603ull^r; for(int i=0;i<(1<<16);i++){ h^=buf[i]; h*=1099511628211ull; } acc+=h; }
 printf("%llu\n",(unsigned long long)acc); return 0; }
