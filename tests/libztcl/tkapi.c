/* Copyright (c) 2026 Jeremy Collins
 * SPDX-License-Identifier: BSD-2-Clause
 * The Tcl functions that Python's _tkinter imports (the import table of
 * the spec on beetlebugorg/ztk#880), each called once with the variable
 * types of _tkinter.c, built against the real headers of a Tcl release
 * (ztcl#1365). tools/libztcl/api.sh builds it at a level, compares the
 * Tcl names that the object imports with the table, and runs it on
 * libztcl and, at 8.6, on the libtcl of the host. Each check prints one
 * line; tests/libztcl/tkapi.want has the output. It calls no Tk
 * function: Tk is in ztk. Our own code. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
/* As _tkinter.c does: without it the 8.6 header makes the mutex and
 * condition calls empty macros. */
#define TCL_THREADS
#include <tcl.h>
#define TCL_NO_TOMMATH_H
#include <tclTomMath.h>
#ifdef _WIN32
#include <windows.h>
#else
#include <pthread.h>
#include <unistd.h>
#endif

/* As _tkinter.c does for the headers of 8.6 before 8.6.13. */
#ifndef TCL_SIZE_MAX
typedef int Tcl_Size;
#define TCL_SIZE_MAX INT_MAX
#endif

static int failed;

static void check(const char *name, int ok) {
    printf("%s %s\n", ok ? "ok" : "FAIL", name);
    if (!ok) failed++;
}

static Tcl_Interp *in;

/* ---- An object command, as _tkinter's PythonCmd ---- */

static int sumCmd(ClientData cd, Tcl_Interp *ip, int objc, Tcl_Obj *const objv[]) {
    Tcl_WideInt sum = 0, w;
    (void)cd;
    for (int i = 1; i < objc; i++) {
        if (Tcl_GetWideIntFromObj(ip, objv[i], &w) != TCL_OK) {
            Tcl_AddErrorInfo(ip, "\n    (in sum)");
            return TCL_ERROR;
        }
        sum += w;
    }
    Tcl_ResetResult(ip);
    Tcl_SetObjResult(ip, Tcl_NewWideIntObj(sum));
    return TCL_OK;
}

/* As a callback of _tkinter that calls Tcl: a global Tcl_EvalObjv with
 * a double word, inside a running script (ztcl#1974). */
static int globalDouble;
static int dblCmd(ClientData cd, Tcl_Interp *ip, int objc, Tcl_Obj *const objv[]) {
    (void)cd;
    (void)objc;
    (void)objv;
    Tcl_Obj *w[3] = {Tcl_NewStringObj("set", -1), Tcl_NewStringObj("y", -1), Tcl_NewDoubleObj(0.25)};
    for (int i = 0; i < 3; i++) Tcl_IncrRefCount(w[i]);
    int code = Tcl_EvalObjv(ip, 3, w, TCL_EVAL_DIRECT | TCL_EVAL_GLOBAL);
    globalDouble = code == TCL_OK && Tcl_GetObjResult(ip)->typePtr == Tcl_GetObjType("double");
    for (int i = 0; i < 3; i++) Tcl_DecrRefCount(w[i]);
    return code;
}

static int Mypkg_Init(Tcl_Interp *ip) {
    return Tcl_EvalObjEx(ip, Tcl_NewStringObj("set ::mypkg 1", -1), TCL_EVAL_DIRECT);
}

/* ---- Events, as _tkinter's Tkapp_ThreadSend ---- */

typedef struct {
    Tcl_Event ev;
    int value;
} CallEvent;

static Tcl_ThreadId mainThread;
static Tcl_Mutex lock;
static Tcl_Condition cond;
static int got, started;

static int callProc(Tcl_Event *ev, int flags) {
    (void)flags;
    Tcl_MutexLock(&lock);
    got = ((CallEvent *)ev)->value;
    Tcl_ConditionNotify(&cond);
    Tcl_MutexUnlock(&lock);
    return 1;
}

#ifdef _WIN32
static DWORD WINAPI sender(LPVOID arg)
#else
static void *sender(void *arg)
#endif
{
    (void)arg;
    Tcl_MutexLock(&lock);
    started = 1;
    Tcl_ConditionNotify(&cond);
    Tcl_MutexUnlock(&lock);
    CallEvent *e = (CallEvent *)attemptckalloc(sizeof(CallEvent));
    e->ev.proc = callProc;
    e->value = 42;
    Tcl_ThreadQueueEvent(mainThread, &e->ev, TCL_QUEUE_TAIL);
    Tcl_ThreadAlert(mainThread);
    return 0;
}

static int fired;
static void onTimer(ClientData cd) { *(int *)cd += 1; }

#ifndef _WIN32
static int fileMask;
static void onFile(ClientData cd, int mask) {
    char b[4];
    (void)!read(*(int *)cd, b, sizeof b);
    fileMask = mask;
}
#endif

static Tcl_ThreadDataKey dataKey;

int main(int argc, char **argv) {
    (void)argc;
    Tcl_FindExecutable(argv[0]);
    in = Tcl_CreateInterp();
    /* Tcl_Init reads init.tcl of the installation: its result differs
     * from one installation to the next, so the test prints no line. */
    (void)Tcl_Init(in);

    /* A string of 3 characters. */
    Tcl_Obj *s = Tcl_NewStringObj("a\xc3\xa9z", -1);
    Tcl_IncrRefCount(s);
    Tcl_Size n = -1;
    const char *t = Tcl_GetStringFromObj(s, &n);
    Tcl_Size un = -1;
    Tcl_UniChar *u = Tcl_GetUnicodeFromObj(s, &un);
    Tcl_Obj *s2 = Tcl_NewUnicodeObj(u, un);
    check("a string of 3 characters", n == 4 && strcmp(t, "a\xc3\xa9z") == 0 && un == 3 &&
                                          strcmp(Tcl_GetString(s2), "a\xc3\xa9z") == 0);
    Tcl_DecrRefCount(s);

    /* A list of 3. */
    Tcl_Obj *items[3] = {Tcl_NewStringObj("x", -1), Tcl_NewStringObj("y z", -1), Tcl_NewWideIntObj(3)};
    Tcl_Obj *l = Tcl_NewListObj(3, items);
    Tcl_Size ln = 0;
    Tcl_Obj *e1 = NULL, **ev = NULL;
    Tcl_Size en = 0;
    check("a list of 3", Tcl_ListObjLength(in, l, &ln) == TCL_OK && ln == 3 &&
                             Tcl_ListObjIndex(in, l, 1, &e1) == TCL_OK && strcmp(Tcl_GetString(e1), "y z") == 0 &&
                             Tcl_ListObjGetElements(in, l, &en, &ev) == TCL_OK && en == 3 &&
                             strcmp(Tcl_GetString(l), "x {y z} 3") == 0);
    Tcl_Size argc2 = 0;
    const char **argv2 = NULL;
    check("Tcl_SplitList", Tcl_SplitList(in, "a {b c} d", &argc2, &argv2) == TCL_OK && argc2 == 3 &&
                               strcmp(argv2[1], "b c") == 0);
    ckfree((char *)argv2);

    /* A dict as a list. */
    check("a dict as a list",
          Tcl_EvalObjEx(in, Tcl_NewStringObj("dict create a 1 b 2", -1), 0) == TCL_OK &&
              Tcl_ListObjGetElements(in, Tcl_GetObjResult(in), &en, &ev) == TCL_OK && en == 4 &&
              strcmp(Tcl_GetString(ev[2]), "b") == 0);

    /* A bignum of 2^70, as _tkinter's fromBignumObj. */
    mp_int big;
    unsigned char bytes[16];
    int bigOk = Tcl_EvalObjEx(in, Tcl_NewStringObj("expr {2**70}", -1), 0) == TCL_OK &&
                Tcl_GetBignumFromObj(in, Tcl_GetObjResult(in), &big) == TCL_OK;
    if (bigOk) {
#if TCL_MAJOR_VERSION >= 9
        size_t size = mp_ubin_size(&big);
        bigOk = size == 9 && mp_to_ubin(&big, bytes, size, NULL) == MP_OKAY;
#else
        unsigned long size = (unsigned long)mp_unsigned_bin_size(&big);
        bigOk = size == 9 && mp_to_unsigned_bin_n(&big, bytes, &size) == MP_OKAY;
#endif
        bigOk = bigOk && bytes[0] == 0x40 && bytes[8] == 0 && big.sign == MP_ZPOS;
        mp_clear(&big);
    }
    check("a bignum of 2**70 through mp_to_ubin", bigOk);
    /* As _tkinter's asBignumObj. */
    mp_int b2;
    int b2Ok = mp_init(&b2) == MP_OKAY && mp_read_radix(&b2, "-1180591620717411303424", 10) == MP_OKAY;
    Tcl_Obj *bo = b2Ok ? Tcl_NewBignumObj(&b2) : NULL;
    check("Tcl_NewBignumObj of mp_read_radix", bo && strcmp(Tcl_GetString(bo), "-1180591620717411303424") == 0);
    /* _tkinter makes a Python int of an object whose type has the name
     * "bignum": Tcl does not register that type (ztcl#1974). */
    check("Tcl_NewBignumObj gives the type bignum",
          bo && bo->typePtr && strcmp(bo->typePtr->name, "bignum") == 0 && Tcl_GetObjType("bignum") == NULL);
    check("expr {2**70} gives the type bignum",
          Tcl_EvalObjEx(in, Tcl_NewStringObj("expr {2**70}", -1), 0) == TCL_OK && Tcl_GetObjResult(in)->typePtr &&
              strcmp(Tcl_GetObjResult(in)->typePtr->name, "bignum") == 0);

    /* A double, and the other numbers. */
    double d = 0;
    Tcl_Obj *dobj = Tcl_NewDoubleObj(2.5);
    check("a double", Tcl_GetDoubleFromObj(in, dobj, &d) == TCL_OK && d == 2.5 &&
                          Tcl_GetDouble(in, "1e3", &d) == TCL_OK && d == 1000.0 &&
                          Tcl_ExprDouble(in, "1.5*2", &d) == TCL_OK && d == 3.0);
    long lv = 0;
    int iv = 0;
    Tcl_WideInt wv = 0;
    check("Tcl_ExprLong, Tcl_GetInt, and wide ints",
          Tcl_ExprLong(in, "6*7", &lv) == TCL_OK && lv == 42 && Tcl_GetInt(in, "-9", &iv) == TCL_OK && iv == -9 &&
              Tcl_GetWideIntFromObj(in, Tcl_NewIntObj(7), &wv) == TCL_OK && wv == 7 &&
              Tcl_GetWideIntFromObj(in, Tcl_NewLongObj(8), &wv) == TCL_OK && wv == 8);
    check("Tcl_ExprString", Tcl_ExprString(in, "1+1") == TCL_OK && strcmp(Tcl_GetStringResult(in), "2") == 0);
    check("an empty expression is 0",
          Tcl_ExprLong(in, "", &lv) == TCL_OK && lv == 0 && Tcl_ExprDouble(in, "", &d) == TCL_OK && d == 0.0 &&
              Tcl_ExprString(in, "") == TCL_OK && strcmp(Tcl_GetStringResult(in), "0") == 0);
    /* _tkinter sends the calls of other threads to the thread of the
     * interp only when Tcl has threads: tcl_platform(threaded) at 8.6.
     * Tcl 9 always has threads and has no such element. */
    Tcl_Obj *thr = Tcl_GetVar2Ex(in, "tcl_platform", "threaded", TCL_GLOBAL_ONLY);
#if TCL_MAJOR_VERSION < 9
    check("tcl_platform(threaded) as _tkinter reads it", thr && strcmp(Tcl_GetString(thr), "1") == 0);
#else
    check("tcl_platform(threaded) as _tkinter reads it", thr == NULL);
#endif
    iv = 0;
    check("Tcl_ExprBoolean of 1 < 2", Tcl_ExprBoolean(in, "1 < 2", &iv) == TCL_OK && iv == 1);
    int bv = -1, bv2 = -1;
    check("Tcl_GetBoolean and Tcl_GetBooleanFromObj",
          Tcl_GetBoolean(in, "yes", &bv) == TCL_OK && bv == 1 &&
              Tcl_GetBooleanFromObj(in, Tcl_NewStringObj("off", -1), &bv2) == TCL_OK && bv2 == 0);
    Tcl_Obj *ba = Tcl_NewByteArrayObj((const unsigned char *)"\x01\x02\x03", 3);
    Tcl_Size bn = 0;
    unsigned char *bp = Tcl_GetByteArrayFromObj(ba, &bn);
    check("a byte array", bn == 3 && bp[2] == 3);
    /* Tkapp_New of _tkinter gets its object types from these. */
    const Tcl_ObjType *lt = Tcl_GetObjType("list");
    check("Tcl_GetObjType of list and double", lt && strcmp(lt->name, "list") == 0 && Tcl_GetObjType("double") != NULL);

    /* A variable set and read. */
    Tcl_Obj *vv = NULL;
    check("a variable set and read",
          Tcl_SetVar2(in, "v", NULL, "one", TCL_GLOBAL_ONLY) != NULL &&
              strcmp(Tcl_GetVar2(in, "v", NULL, TCL_GLOBAL_ONLY), "one") == 0 &&
              Tcl_SetVar2Ex(in, "a", "k", Tcl_NewWideIntObj(5), TCL_LEAVE_ERR_MSG) != NULL &&
              (vv = Tcl_GetVar2Ex(in, "a", "k", 0)) != NULL && strcmp(Tcl_GetString(vv), "5") == 0 &&
              Tcl_UnsetVar2(in, "a", "k", 0) == TCL_OK && Tcl_GetVar2Ex(in, "a", "k", 0) == NULL);

    /* An object command called from a script. */
    Tcl_CreateObjCommand(in, "sum", sumCmd, NULL, NULL);
    check("an object command called from a script",
          Tcl_Eval(in, "sum 1 2 3") == TCL_OK && strcmp(Tcl_GetStringResult(in), "6") == 0);
    Tcl_Obj *cv[3] = {Tcl_NewStringObj("sum", -1), Tcl_NewWideIntObj(4), Tcl_NewStringObj("x", -1)};
    for (int i = 0; i < 3; i++) Tcl_IncrRefCount(cv[i]);
    int code = Tcl_EvalObjv(in, 3, cv, 0);
    Tcl_Obj *info = Tcl_GetVar2Ex(in, "errorInfo", NULL, TCL_GLOBAL_ONLY);
    check("Tcl_EvalObjv with an error and Tcl_AddErrorInfo",
          code == TCL_ERROR && info && strstr(Tcl_GetString(info), "(in sum)") != NULL);
    for (int i = 0; i < 3; i++) Tcl_DecrRefCount(cv[i]);
    /* As _tkinter's call: a double word stays a double (ztcl#1974). */
    Tcl_Obj *sv[3] = {Tcl_NewStringObj("set", -1), Tcl_NewStringObj("y", -1), Tcl_NewDoubleObj(2.5)};
    for (int i = 0; i < 3; i++) Tcl_IncrRefCount(sv[i]);
    check("Tcl_EvalObjv of set with a double word gives a double",
          Tcl_EvalObjv(in, 3, sv, 0) == TCL_OK && Tcl_GetObjResult(in)->typePtr == Tcl_GetObjType("double") &&
              Tcl_GetDoubleFromObj(in, Tcl_GetObjResult(in), &d) == TCL_OK && d == 2.5);
    for (int i = 0; i < 3; i++) Tcl_DecrRefCount(sv[i]);
    /* A string with the text of a number stays a string (ztk#2515). */
    static const char *const texts[] = {"3", "-4", "2.5", "0x10", "+1", ".5"};
    int strings = 1;
    for (int t = 0; t < 6; t++) {
        Tcl_Obj *tv[3] = {Tcl_NewStringObj("set", -1), Tcl_NewStringObj("y", -1), Tcl_NewStringObj(texts[t], -1)};
        for (int i = 0; i < 3; i++) Tcl_IncrRefCount(tv[i]);
        if (Tcl_EvalObjv(in, 3, tv, 0) != TCL_OK || Tcl_GetObjResult(in)->typePtr ||
            strcmp(Tcl_GetStringResult(in), texts[t]) != 0) strings = 0;
        for (int i = 0; i < 3; i++) Tcl_DecrRefCount(tv[i]);
    }
    check("Tcl_EvalObjv keeps a string word with the text of a number", strings);
    Tcl_CreateObjCommand(in, "dbl", dblCmd, NULL, NULL);
    check("a global Tcl_EvalObjv in a proc keeps a double word",
          Tcl_Eval(in, "proc p {} {dbl; info exists y}; p") == TCL_OK && strcmp(Tcl_GetStringResult(in), "0") == 0 &&
              globalDouble && strcmp(Tcl_GetVar2(in, "y", NULL, TCL_GLOBAL_ONLY), "0.25") == 0);
    check("Tcl_DeleteCommand", Tcl_DeleteCommand(in, "sum") == 0 && Tcl_Eval(in, "sum") == TCL_ERROR);
    check("Tcl_RecordAndEval", Tcl_RecordAndEval(in, "set r 5", 0) == TCL_OK &&
                                   strcmp(Tcl_GetVar2(in, "r", NULL, 0), "5") == 0);

    /* Tcl_EvalFile, and a static package. */
    char path[] = "tkapi-file.tcl";
    FILE *f = fopen(path, "w");
    if (f) {
        fputs("set fromfile ok\n", f);
        fclose(f);
    }
    check("Tcl_EvalFile", f && Tcl_EvalFile(in, path) == TCL_OK && strcmp(Tcl_GetStringResult(in), "ok") == 0);
    remove(path);
    Tcl_StaticPackage(NULL, "Mypkg", Mypkg_Init, NULL);
    check("Tcl_StaticPackage and load", Tcl_Eval(in, "load {} Mypkg") == TCL_OK &&
                                            strcmp(Tcl_GetVar2(in, "mypkg", NULL, TCL_GLOBAL_ONLY), "1") == 0);

    /* Thread data. */
    int *td = (int *)Tcl_GetThreadData(&dataKey, (Tcl_Size)sizeof(int));
    check("Tcl_GetThreadData gives a zeroed block", td && *td == 0 && Tcl_GetThreadData(&dataKey, (Tcl_Size)sizeof(int)) == td);
#if defined(_WIN32) && TCL_MAJOR_VERSION >= 9
    /* As Tkinter_TkInit of _tkinter 3.14 on Windows, the one user of
     * a DString: the path of the zip archive of the Tk DLL. No line when
     * it passes, so the output is the same on each platform and level. */
    Tcl_DString ds;
    Tcl_DStringInit(&ds);
    Tcl_WCharToUtfDString(L"ab", -1, &ds);
    if (strcmp(Tcl_DStringValue(&ds), "ab") != 0) check("Tcl_WCharToUtfDString", 0);
    (void)TclZipfs_Mount(NULL, Tcl_DStringValue(&ds), "//zipfs:/lib/tk", NULL);
    Tcl_DStringFree(&ds);
#endif

    /* A timer that fires in Tcl_DoOneEvent. */
    Tcl_TimerToken gone = Tcl_CreateTimerHandler(5, onTimer, &fired);
    Tcl_DeleteTimerHandler(gone);
    int tick = 0;
    Tcl_CreateTimerHandler(10, onTimer, &tick);
    for (int i = 0; i < 1000 && !tick; i++) Tcl_DoOneEvent(0);
    check("a timer that fires in Tcl_DoOneEvent", tick == 1 && fired == 0);

    /* An event queued with Tcl_ThreadQueueEvent from a second thread. */
    mainThread = Tcl_GetCurrentThread();
#ifdef _WIN32
    HANDLE th = CreateThread(NULL, 0, sender, NULL, 0, NULL);
    int thOk = th != NULL;
#else
    pthread_t th;
    int thOk = pthread_create(&th, NULL, sender, NULL) == 0;
#endif
    Tcl_MutexLock(&lock);
    while (thOk && !started) Tcl_ConditionWait(&cond, &lock, NULL);
    Tcl_MutexUnlock(&lock);
    for (int i = 0; i < 1000 && thOk && !got; i++) Tcl_DoOneEvent(0);
#ifdef _WIN32
    if (thOk) WaitForSingleObject(th, INFINITE);
#else
    if (thOk) pthread_join(th, NULL);
#endif
    check("an event queued with Tcl_ThreadQueueEvent from a second thread", got == 42);
    Tcl_ConditionFinalize(&cond);

#ifndef _WIN32
    int fds[2];
    if (pipe(fds) == 0) {
        Tcl_CreateFileHandler(fds[0], TCL_READABLE, onFile, &fds[0]);
        (void)!write(fds[1], "x", 1);
        for (int i = 0; i < 100 && !fileMask; i++) Tcl_DoOneEvent(TCL_DONT_WAIT);
        Tcl_DeleteFileHandler(fds[0]);
        close(fds[0]);
        close(fds[1]);
    }
    /* No line: Windows has no file handlers, and the output is the same
     * on each platform. */
    if (fileMask != TCL_READABLE) check("a file handler on a pipe", 0);
#endif

    Tcl_DeleteInterp(in);
    Tcl_FinalizeThread();
    return failed;
}
