// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause
// A SIMD kernel of the speed bench of the wasm engine (docs/dev/speed-wasm-engine.md).
// The dot product of two arrays of 65,536 floats with two f32x4 sums, 3,000 times.
#include "common.h"
#define N (1 << 16)
static float a[N], b[N];
int main(void) {
  for (int i = 0; i < N; i++) { a[i] = (float)(next() % 1000) / 500.0f; b[i] = (float)(next() % 1000) / 500.0f; }
  double total = 0;
  for (int r = 0; r < 3000; r++) {
    f32x4 s0 = {0}, s1 = {0};
    for (int i = 0; i < N; i += 8) { s0 += ld4(a + i) * ld4(b + i); s1 += ld4(a + i + 4) * ld4(b + i + 4); }
    s0 += s1;
    total += s0[0] + s0[1] + s0[2] + s0[3];
    a[r % N] += 0.25f;
  }
  printf("%.3f\n", total);
  return 0;
}
