// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause
// A kernel of the speed bench of the wasm engine (docs/dev/speed-wasm-engine.md).
// A 256 x 256 matrix multiply of doubles, 30 times.
#include <stdio.h>
#define N 256
static double a[N][N], b[N][N], c[N][N];
int main(void){ for(int i=0;i<N;i++) for(int j=0;j<N;j++){ a[i][j]=(i*7+j*3)%17*0.5; b[i][j]=(i*5+j*11)%13*0.25; }
 for(int r=0;r<30;r++) for(int i=0;i<N;i++) for(int k=0;k<N;k++){ double t=a[i][k]; for(int j=0;j<N;j++) c[i][j]+=t*b[k][j]; }
 double s=0; for(int i=0;i<N;i++) for(int j=0;j<N;j++) s+=c[i][j]*(1+((i^j)&3)); printf("%.3f\n",s); return 0; }
