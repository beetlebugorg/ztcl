/*
 * A program on libztcl at one level of the Tcl C API, for
 * tools/libztcl/levels.tcl (ztcl#1904). It evaluates a script, prints
 * the patch level, and calls two functions with a Tcl_Size: an `int` at
 * 8.6 and a `ptrdiff_t` at 9.
 *
 * Copyright (c) 2026 Jeremy Collins
 * SPDX-License-Identifier: BSD-2-Clause
 */
#include <stddef.h>
#include <stdio.h>
#include <string.h>
#include <tcl.h>

/* The headers of 8.6 have no Tcl_Size: a length is an int there. */
#if TCL_MAJOR_VERSION < 9
typedef int Tcl_Size;
#endif

int
main(int argc, char **argv)
{
    /* The compiler checks the type of the length. */
    Tcl_Obj *(*newString)(const char *, Tcl_Size) = Tcl_NewStringObj;
    Tcl_Interp *interp;
    const char **words;
    Tcl_Size n;

    (void) argc;
    Tcl_FindExecutable(argv[0]);
    interp = Tcl_CreateInterp();
    if (Tcl_Init(interp) != TCL_OK
	    || Tcl_EvalEx(interp, "expr {6 * 7}", -1, 0) != TCL_OK) {
	printf("error: %s\n", Tcl_GetStringResult(interp));
	return 1;
    }
    printf("eval %s\n", Tcl_GetStringResult(interp));
    if (Tcl_EvalEx(interp, "info patchlevel", -1, 0) != TCL_OK) {
	return 1;
    }
    printf("header %s\n", TCL_PATCH_LEVEL);
    printf("library %s\n", Tcl_GetStringResult(interp));

    /* Each byte of n is set first, so a write of 4 bytes into the 8 of
     * Tcl 9 gives a wrong count. */
    memset(&n, 0x55, sizeof n);
    Tcl_SetObjResult(interp, newString("a {b c} d xxx", 9));
    if (Tcl_SplitList(interp, Tcl_GetStringResult(interp), &n, &words) != TCL_OK) {
	return 1;
    }
    printf("size %d count %ld last %s\n", (int) sizeof n, (long) n, words[n - 1]);
    Tcl_Free((char *) words);
    Tcl_DeleteInterp(interp);
    return 0;
}
