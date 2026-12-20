// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause
// A SIMD kernel of the speed bench of the wasm engine (docs/dev/speed-wasm-engine.md).
// A count of one byte in 1 MiB with i8x16 compares, 300 times.
#include "common.h"
#define N (1 << 20)
static uint8_t buf[N];
int main(void) {
  for (int i = 0; i < N; i++) buf[i] = (uint8_t)(next() % 64);
  long total = 0;
  for (int r = 0; r < 300; r++) {
    uint8_t c = (uint8_t)(r % 64);
    i8x16 key = (i8x16){0} + (int8_t)c;
    for (int i = 0; i < N; i += 255 * 16) {
      i8x16 acc = {0};
      int end = i + 255 * 16 < N ? i + 255 * 16 : N;
      for (int j = i; j < end; j += 16) { i8x16 v; memcpy(&v, buf + j, 16); acc -= (i8x16)(v == key); }
      for (int l = 0; l < 16; l++) total += (uint8_t)acc[l];
    }
  }
  printf("%ld\n", total);
  return 0;
}
