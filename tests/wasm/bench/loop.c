// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause
// A kernel of the speed bench of the wasm engine (docs/dev/speed-wasm-engine.md).
// Integer loops: the Collatz steps of 1 to 1,000,000.
#include <stdio.h>
#include <stdint.h>
int main(void){ uint64_t total=0; for(uint32_t n=1;n<1000000;n++){ uint32_t x=n; uint32_t steps=0; while(x!=1){ x = (x&1)? 3*x+1 : x>>1; steps++; } total+=steps; } printf("%llu\n",(unsigned long long)total); return 0; }
