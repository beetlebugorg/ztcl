// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause
// A kernel of the speed bench of the wasm engine (docs/dev/speed-wasm-engine.md).
// A small stack bytecode machine with a switch loop.
#include <stdio.h>
#include <stdint.h>
enum { PUSH, LOAD, STORE, ADD, SUB, MUL, MOD, JNZ, JMP, LT, HALT, DUP, POP };
/* sum over i<N of (i*i % 7) via a tiny stack VM */
static const int32_t prog[] = {
 PUSH,0, STORE,0,   /* i=0 */
 PUSH,0, STORE,1,   /* s=0 */
 /* 8: */ LOAD,0, PUSH,5000000, LT, JNZ,17, HALT,
 /* 16 pad */ 0,
 /* 17: */ LOAD,1, LOAD,0, LOAD,0, MUL, PUSH,7, MOD, ADD, STORE,1,
 LOAD,0, PUSH,1, ADD, STORE,0, JMP,8 };
int main(void){ int32_t st[64]; int sp=0; int64_t vars[4]={0}; int pc=0;
 for(;;){ int32_t o=prog[pc++]; switch(o){
  case PUSH: st[sp++]=prog[pc++]; break;
  case LOAD: st[sp++]=(int32_t)vars[prog[pc++]]; break;
  case STORE: vars[prog[pc++]]=st[--sp]; break;
  case ADD: sp--; st[sp-1]+=st[sp]; break;
  case SUB: sp--; st[sp-1]-=st[sp]; break;
  case MUL: sp--; st[sp-1]*=st[sp]; break;
  case MOD: sp--; st[sp-1]%=st[sp]; break;
  case LT: sp--; st[sp-1]=st[sp-1]<st[sp]; break;
  case JNZ: { int32_t t=prog[pc++]; if(st[--sp]) pc=t; break; }
  case JMP: pc=prog[pc]; break;
  case DUP: st[sp]=st[sp-1]; sp++; break;
  case POP: sp--; break;
  case HALT: printf("%lld\n",(long long)vars[1]); return 0;
 } } }
