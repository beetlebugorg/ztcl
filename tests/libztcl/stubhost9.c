/* Copyright (c) 2026 Jeremy Collins
 * SPDX-License-Identifier: BSD-2-Clause
 * Loads tests/libztcl/stubs9ext.c, a package built with the stub
 * libraries of Tcl 9, into an interp of a 9 level of libztcl
 * (ztcl#1363), and checks its command. argv[1] is the path of the
 * package. Each check prints one line; the exit status is the count of
 * failed checks. */
#include <stdio.h>
#include <stddef.h>
#include <string.h>

typedef ptrdiff_t Size;
typedef struct Tcl_Interp Tcl_Interp;
typedef struct Tcl_Obj Tcl_Obj;

extern const char *Tcl_FindExecutable(const char *argv0);
extern Tcl_Interp *Tcl_CreateInterp(void);
extern int Tcl_EvalEx(Tcl_Interp *interp, const char *script, Size length, int flags);
extern Tcl_Obj *Tcl_GetObjResult(Tcl_Interp *interp);
extern char *Tcl_GetStringFromObj(Tcl_Obj *obj, Size *lengthPtr);

static int failed;

static void expect(Tcl_Interp *in, const char *name, const char *script, int code, const char *want) {
    int got = Tcl_EvalEx(in, script, -1, 0);
    const char *r = Tcl_GetStringFromObj(Tcl_GetObjResult(in), NULL);
    int ok = got == code && strcmp(r, want) == 0;
    printf("%s %s\n", ok ? "ok" : "FAIL", name);
    if (!ok) {
        printf("  got %d {%s}, want %d {%s}\n", got, r, code, want);
        failed++;
    }
}

int main(int argc, char **argv) {
    if (argc != 2) return 99;
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *in = Tcl_CreateInterp();
    char script[4096];
    snprintf(script, sizeof script, "load {%s} Stubsnine", argv[1]);
    expect(in, "load of a package with Tcl_InitStubs 9.0 and Tcl_TomMath_InitStubs", script, 0, "");
    expect(in, "package Tcl 9.0", "package vsatisfies [package require Tcl 9.0] 9.0", 0, "1");
    expect(in, "bigsq of a big value", "bigsq 123456789012345678901234567890", 0,
           "15241578753238836750495351562536198787501905199875019052100");
    expect(in, "bigsq of a negative hex value", "bigsq -0x1_0000_0000", 0, "18446744073709551616");
    expect(in, "bigsq of a small value", "bigsq 7", 0, "49");
    expect(in, "bigsq of a word", "bigsq abc", 1, "expected integer but got \"abc\"");
    return failed;
}
