// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause
// A kernel of the speed bench of the wasm engine (docs/dev/speed-wasm-engine.md).
// A naive search of 6 patterns in 1 MiB of text, 4 times.
#include <stdio.h>
#include <stdint.h>
#include <string.h>
#define N (1<<20)
static char text[N+1];
static int count(const char *t, int n, const char *p, int m){ int c=0; for(int i=0;i+m<=n;i++){ int j=0; while(j<m && t[i+j]==p[j]) j++; if(j==m) c++; } return c; }
int main(void){ uint32_t s=7; for(int i=0;i<N;i++){ s=s*1664525u+1013904223u; text[i]="abcab"[(s>>24)%5]; }
 const char *pats[]={"abcab","aab","cabca","bbbb","abcabcab","ca"}; long tot=0;
 for(int r=0;r<4;r++) for(int k=0;k<6;k++) tot+=count(text,N,pats[k],(int)strlen(pats[k]))*(k+1+r);
 printf("%ld\n",tot); return 0; }
