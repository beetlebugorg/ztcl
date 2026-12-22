/* Copyright (c) 2026 Jeremy Collins
 * SPDX-License-Identifier: BSD-2-Clause
 * The Tcl_Size slots of a Tcl 9 level of libztcl (ztcl#1361), with our
 * own prototypes and no Tcl header: at 9 a length or a count is a
 * ptrdiff_t. Each Size output starts with all bits 1, so a slot that
 * writes only 32 bits shows as a wrong value. tools/libztcl/size9.tcl
 * builds it against the 9.0 and 9.1 libraries and runs it. Each check
 * prints one line; the exit status is the count of failed checks. */
#include <stdio.h>
#include <stddef.h>
#include <string.h>

typedef ptrdiff_t Size;
typedef struct Tcl_Interp Tcl_Interp;
typedef struct Tcl_Obj {
    Size refCount;
    char *bytes;
    Size length;
    const void *typePtr;
    void *rep[2];
} Tcl_Obj;
typedef void *Tcl_ThreadDataKey;

extern void Tcl_FindExecutable(const char *argv0);
extern Tcl_Interp *Tcl_CreateInterp(void);
extern Tcl_Obj *Tcl_NewStringObj(const char *bytes, Size length);
extern char *Tcl_GetStringFromObj(Tcl_Obj *obj, Size *lengthPtr);
extern Tcl_Obj *Tcl_NewListObj(Size objc, Tcl_Obj *const objv[]);
extern int Tcl_ListObjLength(Tcl_Interp *interp, Tcl_Obj *list, Size *lengthPtr);
extern int Tcl_ListObjIndex(Tcl_Interp *interp, Tcl_Obj *list, Size index, Tcl_Obj **objPtrPtr);
extern int Tcl_ListObjGetElements(Tcl_Interp *interp, Tcl_Obj *list, Size *objcPtr, Tcl_Obj ***objvPtr);
extern int Tcl_SplitList(Tcl_Interp *interp, const char *list, Size *argcPtr, const char ***argvPtr);
extern int Tcl_EvalObjv(Tcl_Interp *interp, Size objc, Tcl_Obj *const objv[], int flags);
extern int Tcl_EvalEx(Tcl_Interp *interp, const char *script, Size numBytes, int flags);
extern Tcl_Obj *Tcl_GetObjResult(Tcl_Interp *interp);
extern void *Tcl_GetThreadData(Tcl_ThreadDataKey *keyPtr, Size size);
extern const void *Tcl_GetObjType(const char *name);

static int failed;

static void check(const char *name, int ok) {
    printf("%s %s\n", ok ? "ok" : "FAIL", name);
    if (!ok) failed++;
}

static const char *result(Tcl_Interp *in) {
    return Tcl_GetStringFromObj(Tcl_GetObjResult(in), NULL);
}

int main(int argc, char **argv) {
    (void)argc;
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *in = Tcl_CreateInterp();

    Size n = -1;
    char *s = Tcl_GetStringFromObj(Tcl_NewStringObj("abc", -1), &n);
    check("Tcl_NewStringObj and Tcl_GetStringFromObj", strcmp(s, "abc") == 0 && n == 3);
    n = -1;
    Tcl_GetStringFromObj(Tcl_NewStringObj("abcdef", -5), &n);
    check("a negative length is the length up to the NUL", n == 6);

    Tcl_Obj *objv[3] = {Tcl_NewStringObj("x", -1), Tcl_NewStringObj("y", -1), Tcl_NewStringObj("z", -1)};
    Tcl_Obj *list = Tcl_NewListObj(3, objv);
    n = -1;
    check("Tcl_ListObjLength", Tcl_ListObjLength(in, list, &n) == 0 && n == 3);
    Tcl_Obj *third = NULL;
    check("Tcl_ListObjIndex", Tcl_ListObjIndex(in, list, 2, &third) == 0 && third && strcmp(Tcl_GetStringFromObj(third, NULL), "z") == 0);
    Tcl_Obj **elems = NULL;
    n = -1;
    check("Tcl_ListObjGetElements", Tcl_ListObjGetElements(in, list, &n, &elems) == 0 && n == 3 && elems);

    const char **argvp = NULL;
    n = -1;
    check("Tcl_SplitList", Tcl_SplitList(in, "a {b c} d", &n, &argvp) == 0 && n == 3 && strcmp(argvp[1], "b c") == 0);

    Tcl_Obj *cmd[3] = {Tcl_NewStringObj("set", -1), Tcl_NewStringObj("x", -1), Tcl_NewStringObj("5", -1)};
    check("Tcl_EvalObjv", Tcl_EvalObjv(in, 3, cmd, 0) == 0 && strcmp(result(in), "5") == 0);
    check("Tcl_EvalEx", Tcl_EvalEx(in, "set y 6", -1, 0) == 0 && strcmp(result(in), "6") == 0);

    static Tcl_ThreadDataKey key;
    unsigned char *d1 = Tcl_GetThreadData(&key, 64);
    int zero = d1 != NULL;
    for (int i = 0; zero && i < 64; i++) zero = d1[i] == 0;
    check("Tcl_GetThreadData", zero && Tcl_GetThreadData(&key, 64) == d1);

    check("Tcl_GetObjType of int, bytearray, and booleanString is null",
          !Tcl_GetObjType("int") && !Tcl_GetObjType("bytearray") && !Tcl_GetObjType("booleanString"));
    Tcl_EvalEx(in, "expr {1 << 40}", -1, 0);
    check("an int of 64 bits has the type wideInt", Tcl_GetObjResult(in)->typePtr == Tcl_GetObjType("wideInt") && Tcl_GetObjType("wideInt"));
    return failed;
}
