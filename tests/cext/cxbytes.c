/* A package that sees the type of a value, as _tkinter of Python does
 * (ztk#2515). cxbytes type VALUE gives the name of the type and the count of
 * the bytes, make BYTES... gives a new byte array, back VALUE gives VALUE
 * itself, read VALUE reads its bytes and gives VALUE itself, and add VALUE
 * BYTE writes one byte more into a copy. call WORD... runs the words as one
 * command, each as a new text, and callint WORD... does it with an int as
 * the last word.
 *
 * Copyright (c) 2026 Jeremy Collins
 * SPDX-License-Identifier: BSD-2-Clause
 */
#include <string.h>
#include <tcl.h>

static Tcl_Obj *kept;

static int Cmd(void *cd, Tcl_Interp *interp, int objc, Tcl_Obj *const objv[]) {
    const char *op = Tcl_GetString(objv[1]);
    int n = 0, i, v;
    unsigned char *p;
    Tcl_Obj *o;
    (void)cd;
    if (!strcmp(op, "type")) {
        const char *t = objv[2]->typePtr ? objv[2]->typePtr->name : "none";
        if (strcmp(t, "bytearray")) {
            Tcl_SetObjResult(interp, Tcl_NewStringObj(strcmp(t, "int") ? "text" : "int", -1));
            return TCL_OK;
        }
        p = Tcl_GetByteArrayFromObj(objv[2], &n);
        Tcl_SetObjResult(interp, Tcl_ObjPrintf("bytes %d %d", n, n ? p[n - 1] : -1));
    } else if (!strcmp(op, "make")) {
        o = Tcl_NewByteArrayObj(NULL, 0);
        p = Tcl_SetByteArrayLength(o, objc - 2);
        for (i = 2; i < objc; i++) {
            if (Tcl_GetIntFromObj(interp, objv[i], &v) != TCL_OK) return TCL_ERROR;
            p[i - 2] = (unsigned char)v;
        }
        Tcl_SetObjResult(interp, o);
    } else if (!strcmp(op, "back")) {
        Tcl_SetObjResult(interp, objv[2]);
    } else if (!strcmp(op, "read")) {
        Tcl_GetByteArrayFromObj(objv[2], &n);
        Tcl_SetObjResult(interp, objv[2]);
    } else if (!strcmp(op, "copy")) {
        Tcl_GetByteArrayFromObj(objv[2], &n);
        Tcl_SetObjResult(interp, Tcl_DuplicateObj(objv[2]));
    } else if (!strcmp(op, "addread")) {
        /* The text of the new bytes, before the array goes back. */
        Tcl_GetIntFromObj(interp, objv[3], &v);
        o = Tcl_DuplicateObj(objv[2]);
        Tcl_GetByteArrayFromObj(o, &n);
        p = Tcl_SetByteArrayLength(o, n + 1);
        p[n] = (unsigned char)v;
        Tcl_InvalidateStringRep(o);
        Tcl_GetString(o);
        Tcl_SetObjResult(interp, o);
    } else if (!strcmp(op, "add")) {
        Tcl_GetIntFromObj(interp, objv[3], &v);
        o = Tcl_DuplicateObj(objv[2]);
        Tcl_GetByteArrayFromObj(o, &n);
        p = Tcl_SetByteArrayLength(o, n + 1);
        p[n] = (unsigned char)v;
        Tcl_SetObjResult(interp, o);
    } else if (!strcmp(op, "call") || !strcmp(op, "callint")) {
        Tcl_Obj *w[8];
        int rc;
        n = objc - 2;
        for (i = 0; i < n; i++) {
            w[i] = Tcl_NewStringObj(Tcl_GetString(objv[i + 2]), -1);
            if (op[4] && i == n - 1) {
                Tcl_GetIntFromObj(interp, objv[i + 2], &v);
                w[i] = Tcl_NewIntObj(v);
            }
            Tcl_IncrRefCount(w[i]);
        }
        rc = Tcl_EvalObjv(interp, n, w, 0);
        for (i = 0; i < n; i++) Tcl_DecrRefCount(w[i]);
        return rc;
    } else if (!strcmp(op, "keep")) {
        if (kept) Tcl_DecrRefCount(kept);
        kept = objv[2];
        Tcl_IncrRefCount(kept);
    } else {
        Tcl_SetObjResult(interp, kept);
    }
    return TCL_OK;
}

int Cxbytes_Init(Tcl_Interp *interp) {
    if (Tcl_InitStubs(interp, "8.6", 0) == NULL) return TCL_ERROR;
    Tcl_CreateObjCommand(interp, "cxbytes", Cmd, NULL, NULL);
    return TCL_OK;
}

int Cxbytes_SafeInit(Tcl_Interp *interp) { return Cxbytes_Init(interp); }
