/* Copyright (c) 2026 Jeremy Collins
 * SPDX-License-Identifier: BSD-2-Clause
 * The entry points that only Tcl 9 has, on a 9 level of libztcl
 * (ztcl#1362), with our own prototypes and no Tcl header.
 * tools/libztcl/size9.tcl builds it against the 9.0 and 9.1 libraries and
 * runs it. Each check prints one line; the exit status is the count of
 * failed checks. */
#include <stdio.h>
#include <stddef.h>
#include <string.h>

typedef ptrdiff_t Size;
typedef struct Tcl_Interp Tcl_Interp;
typedef struct Tcl_Obj Tcl_Obj;
typedef int Tcl_UniChar;
typedef struct Tcl_DString {
    char *string;
    Size length;
    Size spaceAvl;
    char staticSpace[200];
} Tcl_DString;
typedef int (InitProc)(Tcl_Interp *interp);

#define TCL_OK 0
#define TCL_ERROR 1
#define TCL_NULL_OK 32

extern const char *Tcl_FindExecutable(const char *argv0);
extern Tcl_Interp *Tcl_CreateInterp(void);
extern Tcl_Obj *Tcl_NewStringObj(const char *bytes, Size length);
extern char *Tcl_GetStringFromObj(Tcl_Obj *obj, Size *lengthPtr);
extern Tcl_Obj *Tcl_GetObjResult(Tcl_Interp *interp);
extern int Tcl_EvalEx(Tcl_Interp *interp, const char *script, Size numBytes, int flags);
extern Tcl_Obj *Tcl_NewByteArrayObj(const unsigned char *bytes, Size numBytes);
extern Tcl_Obj *Tcl_GetReturnOptions(Tcl_Interp *interp, int result);
extern void Tcl_DStringInit(Tcl_DString *dsPtr);
extern void Tcl_DStringFree(Tcl_DString *dsPtr);

extern int Tcl_GetBoolFromObj(Tcl_Interp *interp, Tcl_Obj *objPtr, int flags, char *charPtr);
extern int Tcl_GetBool(Tcl_Interp *interp, const char *src, int flags, char *charPtr);
extern unsigned char *Tcl_GetBytesFromObj(Tcl_Interp *interp, Tcl_Obj *objPtr, Size *numBytesPtr);
extern void Tcl_StaticLibrary(Tcl_Interp *interp, const char *prefix, InitProc *initProc, InitProc *safeInitProc);
extern int TclZipfs_Mount(Tcl_Interp *interp, const char *zipname, const char *mountPoint, const char *passwd);
extern char *Tcl_Char16ToUtfDString(const unsigned short *uniStr, Size uniLength, Tcl_DString *dsPtr);
extern Tcl_Obj *Tcl_NewUnicodeObj(const Tcl_UniChar *unicode, Size numChars);
extern Tcl_UniChar *Tcl_GetUnicodeFromObj(Tcl_Obj *objPtr, Size *lengthPtr);

static int failed;

static void check(const char *name, int ok) {
    printf("%s %s\n", ok ? "ok" : "FAIL", name);
    if (!ok) failed++;
}

static const char *result(Tcl_Interp *in) {
    return Tcl_GetStringFromObj(Tcl_GetObjResult(in), NULL);
}

/* The value v in the first n bytes of buf, and 0xAA in the rest. */
static int holds(const unsigned char *buf, int n, int v) {
    long long got = 0;
    memcpy(&got, buf, (size_t)n);
    if (n == 1) got = (signed char)got;
    if (n == 2) got = (short)got;
    if (n == 4) got = (int)got;
    for (int i = n; i < 8; i++)
        if (buf[i] != 0xAA) return 0;
    return got == v;
}

static int foo_calls;
static int Foo_Init(Tcl_Interp *interp) {
    (void)interp;
    foo_calls++;
    return TCL_OK;
}

int main(int argc, char **argv) {
    (void)argc;
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *in = Tcl_CreateInterp();

    /* 1: the size bits of the flags: 0 is 1 byte, 2 is 2, and 4 is 4. */
    static const int sizes[][2] = {{0, 1}, {2, 2}, {4, 4}};
    for (int i = 0; i < 3; i++) {
        unsigned char buf[8];
        memset(buf, 0xAA, sizeof buf);
        char name[64];
        snprintf(name, sizeof name, "Tcl_GetBoolFromObj of yes in %d bytes", sizes[i][1]);
        check(name, Tcl_GetBoolFromObj(in, Tcl_NewStringObj("yes", -1), sizes[i][0], (char *)buf) == TCL_OK && holds(buf, sizes[i][1], 1));
    }
    unsigned char b[8];
    memset(b, 0xAA, sizeof b);
    check("Tcl_GetBool of off in 4 bytes", Tcl_GetBool(in, "off", 4, (char *)b) == TCL_OK && holds(b, 4, 0));

    /* 2 */
    check("Tcl_GetBoolFromObj of maybe",
          Tcl_GetBoolFromObj(in, Tcl_NewStringObj("maybe", -1), 0, (char *)b) == TCL_ERROR &&
              strcmp(result(in), "expected boolean value but got \"maybe\"") == 0);

    /* 3 */
    memset(b, 0xAA, sizeof b);
    check("Tcl_GetBoolFromObj of an empty string with TCL_NULL_OK",
          Tcl_GetBoolFromObj(in, Tcl_NewStringObj("", 0), TCL_NULL_OK | 4, (char *)b) == TCL_OK && holds(b, 4, -1));
    memset(b, 0xAA, sizeof b);
    check("Tcl_GetBool of NULL with TCL_NULL_OK", Tcl_GetBool(in, NULL, TCL_NULL_OK, (char *)b) == TCL_OK && holds(b, 1, -1));

    /* 4 */
    static const unsigned char two[] = {0x00, 0xFF};
    Size n = -1;
    unsigned char *p = Tcl_GetBytesFromObj(in, Tcl_NewByteArrayObj(two, 2), &n);
    check("Tcl_GetBytesFromObj of a byte array", p && n == 2 && p[0] == 0 && p[1] == 0xFF);
    n = 77;
    p = Tcl_GetBytesFromObj(in, Tcl_NewStringObj("\xE2\x82\xAC", -1), &n);
    check("Tcl_GetBytesFromObj of a character above U+00FF",
          p == NULL && n == 77 && strcmp(result(in), "expected code point values below 0xff but value at byte offset 0 was 0x20ac") == 0);

    /* 5 */
    Tcl_UniChar smile = 0x1F600;
    Tcl_Obj *u = Tcl_NewUnicodeObj(&smile, 1);
    Size bytes = 0;
    Tcl_GetStringFromObj(u, &bytes);
    n = -1;
    Tcl_UniChar *back = Tcl_GetUnicodeFromObj(u, &n);
    check("Tcl_NewUnicodeObj and Tcl_GetUnicodeFromObj of U+1F600", bytes == 4 && n == 1 && back[0] == 0x1F600);

    /* 6 */
    Tcl_StaticLibrary(NULL, "Foo", Foo_Init, NULL);
    check("Tcl_StaticLibrary, then load {} Foo", Tcl_EvalEx(in, "load {} Foo", -1, 0) == TCL_OK && foo_calls == 1);

    /* 7 */
    check("TclZipfs_Mount",
          TclZipfs_Mount(in, "x.zip", "//zipfs:/lib/tk", NULL) == TCL_ERROR &&
              strcmp(result(in), "zipfs is not available in libztcl") == 0 &&
              strstr(Tcl_GetStringFromObj(Tcl_GetReturnOptions(in, TCL_ERROR), NULL), "-errorcode {ZTCL ZIPFS}") != NULL);

    /* 8 */
    static const unsigned short w[] = {0xD83D, 0xDE00, 0x0041, 0};
    Tcl_DString ds;
    Tcl_DStringInit(&ds);
    char *s = Tcl_Char16ToUtfDString(w, -1, &ds);
    check("Tcl_Char16ToUtfDString of D83D DE00 0041",
          s == ds.string && ds.length == 5 && memcmp(s, "\xF0\x9F\x98\x80" "A", 6) == 0);
    Tcl_DStringFree(&ds);
    return failed;
}
