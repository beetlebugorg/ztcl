/*
 * A small extension for tools/libztcl/kit.tcl. It is built with
 * -DUSE_TCL_STUBS and the stub library of the kit of libztcl, as a TEA
 * extension is, and it loads in Tcl, in libztcl, and in the `ztcl` program.
 *
 * Copyright (c) 2026 Jeremy Collins
 * SPDX-License-Identifier: BSD-2-Clause
 */
#include <tcl.h>

static int
SumCmd(ClientData cd, Tcl_Interp *interp, int objc, Tcl_Obj *const objv[])
{
    Tcl_WideInt sum = 0, v;
    int i;

    (void) cd;
    for (i = 1; i < objc; i++) {
        if (Tcl_GetWideIntFromObj(interp, objv[i], &v) != TCL_OK) {
            return TCL_ERROR;
        }
        sum += v;
    }
    Tcl_SetObjResult(interp, Tcl_NewWideIntObj(sum));
    return TCL_OK;
}

static int
JoinCmd(ClientData cd, Tcl_Interp *interp, int objc, Tcl_Obj *const objv[])
{
    Tcl_DString ds;
    int i;

    (void) cd;
    Tcl_DStringInit(&ds);
    for (i = 1; i < objc; i++) {
        Tcl_DStringAppendElement(&ds, Tcl_GetString(objv[i]));
    }
    Tcl_DStringResult(interp, &ds);
    return TCL_OK;
}

#ifdef _WIN32
/* kitext_wide string: the string through Tcl_WinUtfToTChar and
 * Tcl_WinTCharToUtf, from the platform stubs table on Windows. */
static int
WideCmd(ClientData cd, Tcl_Interp *interp, int objc, Tcl_Obj *const objv[])
{
    Tcl_DString w, u;
    (void)cd;
    if (objc != 2) {
        Tcl_WrongNumArgs(interp, 1, objv, "string");
        return TCL_ERROR;
    }
    Tcl_WinTCharToUtf(Tcl_WinUtfToTChar(Tcl_GetString(objv[1]), -1, &w), -1, &u);
    Tcl_SetObjResult(interp, Tcl_ObjPrintf("%d {%s}", Tcl_DStringLength(&w), Tcl_DStringValue(&u)));
    Tcl_DStringFree(&w);
    Tcl_DStringFree(&u);
    return TCL_OK;
}
#endif

DLLEXPORT int
Kitext_Init(Tcl_Interp *interp)
{
    const char *v = Tcl_InitStubs(interp, "8.6-", 0);

    if (v == NULL) {
        return TCL_ERROR;
    }
    if (Tcl_SetVar(interp, "kitext_stubs", v, TCL_GLOBAL_ONLY|TCL_LEAVE_ERR_MSG) == NULL) {
        return TCL_ERROR;
    }
    Tcl_CreateObjCommand(interp, "kitext_sum", SumCmd, NULL, NULL);
    Tcl_CreateObjCommand(interp, "kitext_join", JoinCmd, NULL, NULL);
#ifdef _WIN32
    Tcl_CreateObjCommand(interp, "kitext_wide", WideCmd, NULL, NULL);
#endif
    return Tcl_PkgProvide(interp, "kitext", "1.0");
}
