/* Copyright (c) 2026 Jeremy Collins
 * SPDX-License-Identifier: BSD-2-Clause
 * A C package of Tcl 9 built with the stub libraries of Tcl 9.0.5
 * (tclStubLib.c and tclTomMathStubLib.c) and its headers, with
 * USE_TCL_STUBS (ztcl#1363). Its init function calls Tcl_InitStubs for
 * "9.0" and Tcl_TomMath_InitStubs, and its command `bigsq N` gives the
 * square of N through the bignum functions of the table of tcl::tommath.
 * tools/libztcl/size9.tcl builds it and runs tests/libztcl/stubhost9.c,
 * which loads it. */
#include <tcl.h>
#include <tclTomMath.h>

static int BigSq(void *cd, Tcl_Interp *ip, int objc, Tcl_Obj *const objv[]) {
    mp_int a, b;
    (void)cd;
    if (objc != 2) {
        Tcl_WrongNumArgs(ip, 1, objv, "n");
        return TCL_ERROR;
    }
    if (Tcl_GetBignumFromObj(ip, objv[1], &a) != TCL_OK) return TCL_ERROR;
    if (mp_init(&b) != MP_OKAY || mp_mul(&a, &a, &b) != MP_OKAY) {
        mp_clear(&a);
        Tcl_SetObjResult(ip, Tcl_NewStringObj("mp_mul failed", -1));
        return TCL_ERROR;
    }
    mp_clear(&a);
    Tcl_SetObjResult(ip, Tcl_NewBignumObj(&b));
    return TCL_OK;
}

DLLEXPORT int Stubsnine_Init(Tcl_Interp *ip) {
    if (Tcl_InitStubs(ip, "9.0", 0) == NULL) return TCL_ERROR;
    if (Tcl_TomMath_InitStubs(ip, "9.0") == NULL) return TCL_ERROR;
    Tcl_CreateObjCommand(ip, "bigsq", BigSq, NULL, NULL);
    return Tcl_PkgProvide(ip, "stubsnine", "1.0");
}
