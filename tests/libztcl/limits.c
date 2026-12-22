/* Copyright (c) 2026 Jeremy Collins
 * SPDX-License-Identifier: BSD-2-Clause
 * The limits of the C API on an interp of libztcl itself (ztcl#2568):
 * Tcl_LimitSetCommands and Tcl_LimitSetTime stop an eval with the
 * error and the code of Tcl, a handler of Tcl_LimitAddHandler runs at
 * the limit and can raise it, and Tcl_LimitTypeReset takes the limit
 * away. Over the limit, an eval fails with no message, as in Tcl.
 * The prototypes are our own, the same at 8.6, 9.0, and 9.1.
 * tools/libztcl/size9.tcl builds and runs it at each level. Each check
 * prints one line; the exit status is the count of failed checks. */
#include <stdio.h>
#include <string.h>

typedef struct Tcl_Interp Tcl_Interp;
typedef void (Tcl_LimitHandlerProc)(void *cd, Tcl_Interp *interp);
typedef void (Tcl_LimitHandlerDeleteProc)(void *cd);
/* Tcl_Time on Unix: two longs. */
typedef struct { long sec; long usec; } Time;

#define TCL_LIMIT_COMMANDS 1
#define TCL_LIMIT_TIME 2

extern void Tcl_FindExecutable(const char *argv0);
extern Tcl_Interp *Tcl_CreateInterp(void);
extern void Tcl_DeleteInterp(Tcl_Interp *interp);
extern int Tcl_EvalEx(Tcl_Interp *interp, const char *script, long long length, int flags);
typedef struct Tcl_Obj Tcl_Obj;
extern Tcl_Obj *Tcl_GetObjResult(Tcl_Interp *interp);
extern char *Tcl_GetStringFromObj(Tcl_Obj *obj, void *len);
extern const char *Tcl_GetVar2(Tcl_Interp *interp, const char *name1, const char *name2, int flags);
extern void Tcl_LimitSetCommands(Tcl_Interp *interp, long long n);
extern long long Tcl_LimitGetCommands(Tcl_Interp *interp);
extern void Tcl_LimitSetTime(Tcl_Interp *interp, Time *t);
extern void Tcl_LimitTypeSet(Tcl_Interp *interp, int type);
extern void Tcl_LimitTypeReset(Tcl_Interp *interp, int type);
extern int Tcl_LimitTypeExceeded(Tcl_Interp *interp, int type);
extern void Tcl_LimitAddHandler(Tcl_Interp *interp, int type, Tcl_LimitHandlerProc *proc, void *cd, Tcl_LimitHandlerDeleteProc *del);
extern void Tcl_GetTime(Time *t);

static int failed;

static void check(const char *name, int ok) {
    printf("%s %s\n", ok ? "ok" : "FAIL", name);
    if (!ok) failed++;
}

static int raised;

static void more(void *cd, Tcl_Interp *interp) {
    (void)cd;
    if (++raised <= 2) Tcl_LimitSetCommands(interp, (int)Tcl_LimitGetCommands(interp) + 500);
}

int main(int argc, char **argv) {
    (void)argc;
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    const char *loop = "proc p {} {}; while 1 {p}";

    Tcl_LimitSetCommands(it, 1000);
    Tcl_LimitTypeSet(it, TCL_LIMIT_COMMANDS);
    int code = Tcl_EvalEx(it, loop, -1, 0);
    check("a command limit stops a loop", code == 1 && strcmp(Tcl_GetStringFromObj(Tcl_GetObjResult(it), NULL), "command count limit exceeded") == 0);
    check("the command limit is exceeded", Tcl_LimitTypeExceeded(it, TCL_LIMIT_COMMANDS));
    const char *ec = Tcl_GetVar2(it, "errorCode", NULL, 1);
    check("the error code is TCL LIMIT COMMANDS", ec != NULL && strcmp(ec, "TCL LIMIT COMMANDS") == 0);
    code = Tcl_EvalEx(it, "set x 1", -1, 0);
    check("an eval over the limit fails with no message", code == 1 && Tcl_GetStringFromObj(Tcl_GetObjResult(it), NULL)[0] == 0);
    Tcl_LimitTypeReset(it, TCL_LIMIT_COMMANDS);
    check("a reset takes the limit away", Tcl_EvalEx(it, "set x 1", -1, 0) == 0);

    Tcl_DeleteInterp(it);
    it = Tcl_CreateInterp();
    Tcl_EvalEx(it, "set n 0", -1, 0);
    Tcl_LimitSetCommands(it, 500);
    Tcl_LimitTypeSet(it, TCL_LIMIT_COMMANDS);
    Tcl_LimitAddHandler(it, TCL_LIMIT_COMMANDS, more, NULL, NULL);
    code = Tcl_EvalEx(it, loop, -1, 0);
    check("a handler runs at the limit and raises it two times", code == 1 && raised == 3);
    Tcl_DeleteInterp(it);

#ifndef _WIN32
    it = Tcl_CreateInterp();
    Time t;
    Tcl_GetTime(&t);
    t.usec += 50000;
    if (t.usec >= 1000000) { t.sec++; t.usec -= 1000000; }
    Tcl_LimitSetTime(it, &t);
    Tcl_LimitTypeSet(it, TCL_LIMIT_TIME);
    code = Tcl_EvalEx(it, loop, -1, 0);
    check("a time limit stops a loop", code == 1 && strcmp(Tcl_GetStringFromObj(Tcl_GetObjResult(it), NULL), "time limit exceeded") == 0);
    Tcl_DeleteInterp(it);
#endif
    return failed;
}
