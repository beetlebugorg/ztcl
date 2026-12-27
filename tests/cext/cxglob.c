/* The test package of TCL_GLOBAL_ONLY for a variable. The commands run
 * from cxglob.tcl.
 * Copyright (c) 2026 Jeremy Collins
 * SPDX-License-Identifier: BSD-2-Clause */
#include <string.h>
#include <tcl.h>

/* cxglob op flags name ?index? ?value? : the flags have g for the global
 * level and a for an append. */
static int GlobCmd(ClientData cd, Tcl_Interp *interp, int objc, Tcl_Obj *const objv[]) {
    const char *op, *f, *name, *index;
    int flags = TCL_LEAVE_ERR_MSG;
    Tcl_Obj *o = NULL;
    (void)cd;
    if (objc < 5) return TCL_ERROR;
    op = Tcl_GetString(objv[1]);
    f = Tcl_GetString(objv[2]);
    name = Tcl_GetString(objv[3]);
    index = Tcl_GetString(objv[4]);
    if (!*index) index = NULL;
    if (strchr(f, 'g')) flags |= TCL_GLOBAL_ONLY;
    if (strchr(f, 'a')) flags |= TCL_APPEND_VALUE;
    if (!strcmp(op, "unset")) return Tcl_UnsetVar2(interp, name, index, flags);
    if (!strcmp(op, "get")) o = Tcl_GetVar2Ex(interp, name, index, flags);
    else if (!strcmp(op, "set") && objc > 5) o = Tcl_SetVar2Ex(interp, name, index, objv[5], flags);
    if (!o) return TCL_ERROR;
    Tcl_SetObjResult(interp, o);
    return TCL_OK;
}

extern DLLEXPORT int Cxglob_Init(Tcl_Interp *interp) {
    if (Tcl_InitStubs(interp, "8.5", 0) == NULL) return TCL_ERROR;
    Tcl_CreateObjCommand(interp, "cxglob", GlobCmd, NULL, NULL);
    return TCL_OK;
}
