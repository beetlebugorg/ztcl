// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause
// A SIMD kernel of the speed bench of the wasm engine (docs/dev/speed-wasm-engine.md).
// y = a x + c y over 65,536 floats in f32x4, 3,000 times.
#include "common.h"
#define N (1 << 16)
static float x[N], y[N];
int main(void) {
  for (int i = 0; i < N; i++) { x[i] = (float)(next() % 1000) / 1000.0f; y[i] = (float)(next() % 1000) / 1000.0f; }
  for (int r = 0; r < 3000; r++) {
    f32x4 a = {0.999f, 0.999f, 0.999f, 0.999f}, c = {0.001f, 0.001f, 0.001f, 0.001f};
    for (int i = 0; i < N; i += 4) st4(y + i, a * ld4(x + i) + ld4(y + i) * c);
  }
  double s = 0;
  for (int i = 0; i < N; i++) s += y[i];
  printf("%.4f\n", s);
  return 0;
}
