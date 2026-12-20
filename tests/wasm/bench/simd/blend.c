// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause
// A SIMD kernel of the speed bench of the wasm engine (docs/dev/speed-wasm-engine.md).
// An alpha blend of two images of 1 MiB of bytes, widened to u16x8, 100 times.
#include "common.h"
#define N (1 << 20)
static uint8_t fg[N], bg[N], out[N];
static u16x8 widen(u8x16 v, int hi) {
  u8x8 h = hi ? __builtin_shufflevector(v, v, 8, 9, 10, 11, 12, 13, 14, 15) : __builtin_shufflevector(v, v, 0, 1, 2, 3, 4, 5, 6, 7);
  return __builtin_convertvector(h, u16x8);
}
int main(void) {
  for (int i = 0; i < N; i++) { fg[i] = (uint8_t)next(); bg[i] = (uint8_t)next(); }
  long s = 0;
  for (int r = 0; r < 100; r++) {
    uint16_t al = (uint16_t)(r * 7 % 256);
    u16x8 a = (u16x8){0} + al, na = (u16x8){0} + (uint16_t)(255 - al);
    for (int i = 0; i < N; i += 16) {
      u8x16 f, b;
      memcpy(&f, fg + i, 16); memcpy(&b, bg + i, 16);
      u16x8 lo = (widen(f, 0) * a + widen(b, 0) * na + 128) >> 8;
      u16x8 hi = (widen(f, 1) * a + widen(b, 1) * na + 128) >> 8;
      u8x8 l8 = __builtin_convertvector(lo, u8x8), h8 = __builtin_convertvector(hi, u8x8);
      u8x16 o = __builtin_shufflevector(l8, h8, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15);
      memcpy(out + i, &o, 16);
    }
    s += out[(r * 7919) % N];
  }
  printf("%ld\n", s);
  return 0;
}
