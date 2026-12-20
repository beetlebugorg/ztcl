// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause
// A SIMD kernel of the speed bench of the wasm engine (docs/dev/speed-wasm-engine.md).
// A 128 x 128 matrix multiply of floats, 4 columns in each f32x4, 60 times.
#include "common.h"
#define N 128
static float A[N * N], B[N * N], C[N * N];
int main(void) {
  for (int i = 0; i < N * N; i++) { A[i] = (float)(next() % 100) / 100.0f; B[i] = (float)(next() % 100) / 100.0f; }
  double s = 0;
  for (int r = 0; r < 60; r++) {
    for (int i = 0; i < N; i++) {
      for (int j = 0; j < N; j += 4) st4(C + i * N + j, (f32x4){0});
      for (int k = 0; k < N; k++) {
        float av = A[i * N + k];
        f32x4 a4 = {av, av, av, av};
        for (int j = 0; j < N; j += 4) st4(C + i * N + j, ld4(C + i * N + j) + a4 * ld4(B + k * N + j));
      }
    }
    s += C[(r * 37) % (N * N)];
    A[r] += 0.5f;
  }
  printf("%.4f\n", s);
  return 0;
}
