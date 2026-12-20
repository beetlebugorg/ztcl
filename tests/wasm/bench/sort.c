// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause
// A kernel of the speed bench of the wasm engine (docs/dev/speed-wasm-engine.md).
// Quicksort of 2,000,000 int32 values.
#include <stdio.h>
#include <stdint.h>
#define N 2000000
static int32_t v[N];
static void qs(int32_t *a, int lo, int hi){ while(lo<hi){ int32_t p=a[(lo+hi)>>1]; int i=lo,j=hi; while(i<=j){ while(a[i]<p)i++; while(a[j]>p)j--; if(i<=j){int32_t t=a[i];a[i]=a[j];a[j]=t;i++;j--;} } if(j-lo<hi-i){ qs(a,lo,j); lo=i;} else { qs(a,i,hi); hi=j; } } }
int main(void){ uint32_t s=12345; for(int i=0;i<N;i++){ s=s*1103515245u+12345u; v[i]=(int32_t)(s>>1); } qs(v,0,N-1);
 uint64_t c=0; for(int i=0;i<N;i+=97) c=c*31+(uint32_t)v[i]; for(int i=1;i<N;i++) if(v[i-1]>v[i]){ printf("bad\n"); return 1; } printf("%llu\n",(unsigned long long)c); return 0; }
