/* Copyright (c) 2026 Jeremy Collins
 * SPDX-License-Identifier: BSD-2-Clause
 * The delete procs of the commands of an interp (ztcl#2602):
 * Tcl_DeleteInterp runs each one time, before the procs of
 * Tcl_CallWhenDeleted, and the interp counts as deleted then. Each case
 * writes its steps to a log and compares it with the log of Tcl 9.1.0.
 * The prototypes are our own, the same at 8.6, 9.0, and 9.1; TCL86
 * selects the 8.6 name of Tcl_GetChild. tools/libztcl/size9.sh builds
 * and runs it at each level. Each check prints one line; the exit status
 * is the count of failed checks. */
#include <stdio.h>
#include <string.h>

typedef struct Tcl_Interp Tcl_Interp;
typedef struct Tcl_Obj Tcl_Obj;
typedef int (CmdProc)(void *cd, Tcl_Interp *interp, int objc, Tcl_Obj *const objv[]);
typedef void (DeleteProc)(void *cd);
typedef void (InterpDeleteProc)(void *cd, Tcl_Interp *interp);

extern void Tcl_FindExecutable(const char *argv0);
extern Tcl_Interp *Tcl_CreateInterp(void);
extern void Tcl_DeleteInterp(Tcl_Interp *interp);
extern int Tcl_InterpDeleted(Tcl_Interp *interp);
extern void *Tcl_CreateObjCommand(Tcl_Interp *interp, const char *name, CmdProc *proc, void *cd, DeleteProc *del);
extern int Tcl_DeleteCommand(Tcl_Interp *interp, const char *name);
extern int Tcl_HideCommand(Tcl_Interp *interp, const char *name, const char *hidden);
extern void Tcl_CallWhenDeleted(Tcl_Interp *interp, InterpDeleteProc *proc, void *cd);
extern int Tcl_EvalEx(Tcl_Interp *interp, const char *script, long long n, int flags);
extern Tcl_Obj *Tcl_GetObjResult(Tcl_Interp *interp);
extern char *Tcl_GetStringFromObj(Tcl_Obj *obj, void *len);
extern void Tcl_Preserve(void *data);
extern void Tcl_Release(void *data);
#ifdef TCL86
extern Tcl_Interp *Tcl_GetSlave(Tcl_Interp *interp, const char *name);
#define Tcl_GetChild Tcl_GetSlave
#else
extern Tcl_Interp *Tcl_GetChild(Tcl_Interp *interp, const char *name);
#endif

/* A command: its name, a command that its delete proc deletes, and a
 * script that its delete proc runs two times. */
typedef struct {
    const char *name, *victim, *script;
    Tcl_Interp *in;
} Rec;

static char log_text[2048];
static int failed;

static void note(const char *text) {
    if (log_text[0]) strncat(log_text, "; ", sizeof log_text - strlen(log_text) - 1);
    strncat(log_text, text, sizeof log_text - strlen(log_text) - 1);
}

static int eval(Tcl_Interp *in, const char *script) {
    return Tcl_EvalEx(in, script, (long long)strlen(script), 0);
}

static int run(void *cd, Tcl_Interp *in, int objc, Tcl_Obj *const objv[]) {
    (void)cd; (void)in; (void)objc; (void)objv;
    return 0;
}

static void gone(void *cd) {
    Rec *r = cd;
    char buf[256];
    snprintf(buf, sizeof buf, "del %s %d", r->name, Tcl_InterpDeleted(r->in));
    note(buf);
    if (r->victim) {
        int code = Tcl_DeleteCommand(r->in, r->victim);
        snprintf(buf, sizeof buf, "%s deletes %s %d", r->name, r->victim, code);
        note(buf);
    }
    for (int i = 0; r->script && i < 2; i++) {
        int code = eval(r->in, r->script);
        snprintf(buf, sizeof buf, "eval %d %s", code, Tcl_GetStringFromObj(Tcl_GetObjResult(r->in), NULL));
        note(buf);
    }
}

static void interpGone(void *cd, Tcl_Interp *in) {
    char buf[64];
    snprintf(buf, sizeof buf, "gone %s %d", (const char *)cd, Tcl_InterpDeleted(in));
    note(buf);
}

static void add(Tcl_Interp *in, Rec *r) {
    r->in = in;
    Tcl_CreateObjCommand(in, r->name, run, r, gone);
}

static Tcl_Interp *make(void) {
    Tcl_Interp *in = Tcl_CreateInterp();
    log_text[0] = 0;
    Tcl_CallWhenDeleted(in, interpGone, "in");
    return in;
}

static void check(const char *name, const char *want) {
    if (strcmp(log_text, want) == 0) {
        printf("ok %s\n", name);
        return;
    }
    printf("FAIL %s\n  want %s\n  got  %s\n", name, want, log_text);
    failed++;
}

#define DEAD "eval 1 attempt to call eval in deleted interpreter"

int main(int argc, char **argv) {
    Tcl_Interp *in, *kid;
    (void)argc;
    Tcl_FindExecutable(argv[0]);

    Rec one = {"a", 0, 0, 0};
    in = make();
    add(in, &one);
    Tcl_DeleteInterp(in);
    check("a command goes before the interp", "del a 1; gone in 1");

    Rec inns = {"n1::n2::a", 0, 0, 0};
    in = make();
    add(in, &inns);
    Tcl_DeleteInterp(in);
    check("a command in a namespace", "del n1::n2::a 1; gone in 1");

    in = make();
    add(in, &one);
    Tcl_HideCommand(in, "a", "a");
    Tcl_DeleteInterp(in);
    check("a hidden command", "del a 1; gone in 1");

    Rec two = {"b", 0, 0, 0};
    in = make();
    add(in, &one);
    add(in, &two);
    eval(in, "rename a c; rename b {}");
    Tcl_DeleteInterp(in);
    check("each delete proc runs one time", "del b 0; del a 1; gone in 1");

    Rec v1 = {"a", "b", 0, 0}, v2 = {"b", "a", 0, 0};
    in = make();
    add(in, &v1);
    add(in, &v2);
    Tcl_DeleteInterp(in);
    check("a delete proc that deletes another command", "del a 1; del b 1; b deletes a 0; a deletes b 0; gone in 1");

    Rec ev = {"a", 0, "set x 1", 0};
    in = make();
    add(in, &ev);
    Tcl_DeleteInterp(in);
    check("each eval in the deleted interp fails", "del a 1; " DEAD "; " DEAD "; gone in 1");

    in = make();
    eval(in, "interp create k");
    kid = Tcl_GetChild(in, "k");
    add(kid, &one);
    Tcl_CallWhenDeleted(kid, interpGone, "k");
    eval(in, "interp delete k");
    note("after");
    Tcl_DeleteInterp(in);
    check("interp delete of a child", "del a 1; gone k 1; after; gone in 1");

    in = make();
    eval(in, "interp create k");
    kid = Tcl_GetChild(in, "k");
    add(kid, &one);
    add(in, &two);
    Tcl_CallWhenDeleted(kid, interpGone, "k");
    Tcl_DeleteInterp(in);
    check("the commands of the parent go before the child", "del b 1; del a 1; gone k 1; gone in 1");

    in = make();
    add(in, &v1);
    add(in, &v2);
    Tcl_Preserve(in);
    Tcl_DeleteInterp(in);
    note(Tcl_InterpDeleted(in) ? "held" : "not deleted");
    Tcl_Release(in);
    check("an interp held by Tcl_Preserve", "held; del a 1; del b 1; b deletes a 0; a deletes b 0; gone in 1");

    in = make();
    add(in, &one);
    Tcl_DeleteInterp(in);
    in = Tcl_CreateInterp();
    note(Tcl_DeleteCommand(in, "a") == -1 ? "none" : "found");
    Tcl_DeleteInterp(in);
    check("a new interp has no command of the old one", "del a 1; gone in 1; none");

    return failed;
}
