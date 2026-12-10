/*
 * A test program that embeds Tcl, for tools/libztcl/check.tcl. It links
 * libtcl8.6 or libztcl and uses only the public API of tcl.h.
 *
 *   embed ?script? ?arg ...?   Tcl_Main with an init function
 *   embed -eval SCRIPT         an interp with no Tcl_Main
 *
 * Copyright (c) 2026 Jeremy Collins
 * SPDX-License-Identifier: BSD-2-Clause
 */
#include <stdio.h>
#include <string.h>
#include <tcl.h>

/* sum ?int ...?: the sum of the arguments. */
static int
SumCmd(ClientData cd, Tcl_Interp *interp, int objc, Tcl_Obj *const objv[])
{
    Tcl_WideInt total = 0;
    int i;
    (void)cd;
    for (i = 1; i < objc; i++) {
	Tcl_WideInt v;
	if (Tcl_GetWideIntFromObj(interp, objv[i], &v) != TCL_OK) {
	    return TCL_ERROR;
	}
	total += v;
    }
    Tcl_SetObjResult(interp, Tcl_NewWideIntObj(total));
    return TCL_OK;
}

/* rev list: the elements of the list in reverse order. */
static int
RevCmd(ClientData cd, Tcl_Interp *interp, int objc, Tcl_Obj *const objv[])
{
    Tcl_Obj **elems, *out;
    int n, i;
    (void)cd;
    if (objc != 2) {
	Tcl_WrongNumArgs(interp, 1, objv, "list");
	return TCL_ERROR;
    }
    if (Tcl_ListObjGetElements(interp, objv[1], &n, &elems) != TCL_OK) {
	return TCL_ERROR;
    }
    out = Tcl_NewListObj(0, NULL);
    for (i = n - 1; i >= 0; i--) {
	Tcl_ListObjAppendElement(interp, out, elems[i]);
    }
    Tcl_SetObjResult(interp, out);
    return TCL_OK;
}

/* fsplit path: Tcl_FSSplitPath. fjoin list: Tcl_FSJoinPath. fcwd: the
 * folder of Tcl_FSGetCwd is the folder of pwd. */
static int
PathCmd(ClientData cd, Tcl_Interp *interp, int objc, Tcl_Obj *const objv[])
{
    const char *op = (const char *)cd;
    Tcl_Obj *r;
    if (op[0] == 'c') {
	r = Tcl_FSGetCwd(interp);
	if (r == NULL) {
	    return TCL_ERROR;
	}
	Tcl_SetObjResult(interp, r);
	Tcl_DecrRefCount(r);
	return TCL_OK;
    }
    if (objc != 2) {
	Tcl_WrongNumArgs(interp, 1, objv, "arg");
	return TCL_ERROR;
    }
    r = op[0] == 's' ? Tcl_FSSplitPath(objv[1], NULL) : Tcl_FSJoinPath(objv[1], -1);
    if (r == NULL) {
	return TCL_ERROR;
    }
    Tcl_SetObjResult(interp, r);
    return TCL_OK;
}

/*
 * vargs: the variadic functions of tcl.h, called from C with an int, a
 * long, a wide int, a double, and strings. The result is a list of their
 * results.
 */
static int
VargsCmd(ClientData cd, Tcl_Interp *interp, int objc, Tcl_Obj *const objv[])
{
    Tcl_Obj *out = Tcl_NewListObj(0, NULL), *o, *code_obj = NULL;
    int code;
    (void)cd;
    (void)objc;
    (void)objv;
    Tcl_ListObjAppendElement(interp, out, Tcl_ObjPrintf("%d %ld %lld %.2f %s %c %%", -7, 40L, (Tcl_WideInt)-5, 2.5, "str", 'A'));
    o = Tcl_NewStringObj("p", -1);
    Tcl_AppendPrintfToObj(o, "%s=%d", "x", 9);
    Tcl_AppendStringsToObj(o, " a", " b", " c", " d", " e", NULL);
    Tcl_ListObjAppendElement(interp, out, o);
    Tcl_SetErrorCode(interp, "ONE", "TWO", "THREE", "FOUR", "FIVE", NULL);
    o = Tcl_GetReturnOptions(interp, TCL_ERROR);
    Tcl_IncrRefCount(o);
    Tcl_DictObjGet(NULL, o, Tcl_NewStringObj("-errorcode", -1), &code_obj);
    Tcl_ListObjAppendElement(interp, out, code_obj);
    Tcl_DecrRefCount(o);
    code = Tcl_VarEval(interp, "set", " vv", " {1 2}", NULL);
    Tcl_ListObjAppendElement(interp, out, Tcl_ObjPrintf("%d %s", code, Tcl_GetStringResult(interp)));
    Tcl_ResetResult(interp);
    Tcl_AppendResult(interp, "r1", "r2", "r3", "r4", "r5", "r6", NULL);
    Tcl_ListObjAppendElement(interp, out, Tcl_NewStringObj(Tcl_GetStringResult(interp), -1));
    Tcl_SetObjResult(interp, out);
    return TCL_OK;
}

#ifdef _WIN32
/*
 * wide string ?bytes?: the length in bytes of the string as TCHAR, and the
 * text it gives back, from Tcl_WinUtfToTChar and Tcl_WinTCharToUtf of
 * Windows. With bytes, only that many bytes of the TCHAR text go back.
 */
static int
WideCmd(ClientData cd, Tcl_Interp *interp, int objc, Tcl_Obj *const objv[])
{
    Tcl_DString w, u;
    TCHAR *t;
    int len = -1;
    (void)cd;
    if (objc != 2 && objc != 3) {
	Tcl_WrongNumArgs(interp, 1, objv, "string ?bytes?");
	return TCL_ERROR;
    }
    if (objc == 3 && Tcl_GetIntFromObj(interp, objv[2], &len) != TCL_OK) {
	return TCL_ERROR;
    }
    t = Tcl_WinUtfToTChar(Tcl_GetString(objv[1]), -1, &w);
    Tcl_WinTCharToUtf(t, len, &u);
    Tcl_SetObjResult(interp, Tcl_ObjPrintf("%d {%s}", Tcl_DStringLength(&w), Tcl_DStringValue(&u)));
    Tcl_DStringFree(&w);
    Tcl_DStringFree(&u);
    return TCL_OK;
}
#endif

static int
AppInit(Tcl_Interp *interp)
{
    if (Tcl_Init(interp) == TCL_ERROR) {
	return TCL_ERROR;
    }
    Tcl_CreateObjCommand(interp, "sum", SumCmd, NULL, NULL);
    Tcl_CreateObjCommand(interp, "rev", RevCmd, NULL, NULL);
    Tcl_CreateObjCommand(interp, "vargs", VargsCmd, NULL, NULL);
    Tcl_CreateObjCommand(interp, "fsplit", PathCmd, (ClientData)"s", NULL);
    Tcl_CreateObjCommand(interp, "fjoin", PathCmd, (ClientData)"j", NULL);
    Tcl_CreateObjCommand(interp, "fcwd", PathCmd, (ClientData)"c", NULL);
    /* A name from the global namespace, in a namespace that is new. */
    Tcl_CreateObjCommand(interp, "::embed::ns::sum", SumCmd, NULL, NULL);
#ifdef _WIN32
    Tcl_CreateObjCommand(interp, "wide", WideCmd, NULL, NULL);
#endif
    Tcl_SetVar(interp, "embed", "main", TCL_GLOBAL_ONLY);
    return TCL_OK;
}

static int
EvalOnly(const char *script)
{
    Tcl_Interp *interp = Tcl_CreateInterp();
    Tcl_Obj *v;
    int code;

    AppInit(interp);
    Tcl_SetVar(interp, "embed", "eval", TCL_GLOBAL_ONLY);
    code = Tcl_Eval(interp, script);
    printf("code %d result {%s}\n", code, Tcl_GetStringResult(interp));
    if (code == TCL_ERROR) {
	printf("errorInfo {%s}\n", Tcl_GetVar(interp, "errorInfo", TCL_GLOBAL_ONLY));
    }
    v = Tcl_GetVar2Ex(interp, "out", NULL, TCL_GLOBAL_ONLY);
    if (v != NULL) {
	printf("out {%s}\n", Tcl_GetString(v));
    }
    Tcl_DeleteInterp(interp);
    return code;
}

int
main(int argc, char **argv)
{
    Tcl_FindExecutable(argv[0]);
    if (argc == 3 && strcmp(argv[1], "-eval") == 0) {
	return EvalOnly(argv[2]);
    }
    Tcl_Main(argc, argv, AppInit);
    return 0;
}
