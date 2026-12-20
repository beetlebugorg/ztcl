// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause
// A kernel of the speed bench of the wasm engine (docs/dev/speed-wasm-engine.md).
// Recursive calls: fib(35).
#include <stdio.h>
static int fib(int n){ return n<2?n:fib(n-1)+fib(n-2); }
int main(void){ printf("%d\n",fib(35)); return 0; }
