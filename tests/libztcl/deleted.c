/* Copyright (c) 2026 Jeremy Collins
 * SPDX-License-Identifier: BSD-2-Clause
 * The delete procs of the commands of an interp (ztcl#2602):
 * Tcl_DeleteInterp runs each one time, before the procs of
 * Tcl_CallWhenDeleted, and the interp counts as deleted then. Each case
 * writes its steps to a log and compares it with the log of Tcl 9.1.0.
 * The prototypes are our own, the same at 8.6, 9.0, and 9.1; TCL86
 * selects the 8.6 name of Tcl_GetChild. ZTCL adds the cases that differ
 * from Tcl on purpose. tools/libztcl/size9.sh builds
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

#ifdef ZTCL
typedef struct Tcl_Channel_ *Tcl_Channel;
extern Tcl_Channel Tcl_OpenTcpServer(Tcl_Interp *interp, int port, const char *host, void (*proc)(void *cd, Tcl_Channel c, char *addr, int port), void *cd);
#ifdef TCL86
/* Tcl 9 does not have it. */
typedef struct { int type, i; double d; long long w; } Tcl_Value;
extern void Tcl_CreateMathFunc(Tcl_Interp *interp, const char *name, int n, int *types, int (*proc)(void *cd, Tcl_Interp *interp, Tcl_Value *args, Tcl_Value *res), void *cd);
#endif
extern void Tcl_Finalize(void);
extern void Tcl_SetAssocData(Tcl_Interp *interp, const char *name, InterpDeleteProc *proc, void *cd);
#endif

/* A command: its name, a command that its delete proc deletes, and a
 * script that its delete proc runs two times. A Rec with zeros in the
 * other fields has none of them. */
typedef struct {
    const char *name, *victim, *script;
    Tcl_Interp *in;
    /* The interp of the script, when it is not `in`. */
    Tcl_Interp *other;
    /* The delete proc makes the command again, or deletes the interp. */
    int again, kill;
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
    Tcl_Interp *at = r->other ? r->other : r->in;
    char buf[256];
    snprintf(buf, sizeof buf, "del %s %d", r->name, Tcl_InterpDeleted(r->in));
    note(buf);
    if (r->victim) {
        int code = Tcl_DeleteCommand(r->in, r->victim);
        snprintf(buf, sizeof buf, "%s deletes %s %d", r->name, r->victim, code);
        note(buf);
    }
    for (int i = 0; r->script && i < 2; i++) {
        int code = eval(at, r->script);
        snprintf(buf, sizeof buf, "eval %d %s", code, Tcl_GetStringFromObj(Tcl_GetObjResult(at), NULL));
        note(buf);
    }
    if (r->again) note(Tcl_CreateObjCommand(r->in, r->name, run, r, gone) ? "made" : "not made");
    if (r->kill) {
        Tcl_DeleteInterp(r->in);
        note("killed");
    }
}

/* A command that writes its name to the log, so that a call of a command
 * after its delete proc shows. */
static int call(void *cd, Tcl_Interp *in, int objc, Tcl_Obj *const objv[]) {
    char buf[64];
    (void)in; (void)objc; (void)objv;
    snprintf(buf, sizeof buf, "call %s", ((Rec *)cd)->name);
    note(buf);
    return 0;
}

/* Deletes its interp, then the command `victim`. */
static int kill(void *cd, Tcl_Interp *in, int objc, Tcl_Obj *const objv[]) {
    Rec *r = cd;
    char buf[64];
    (void)objc; (void)objv;
    Tcl_DeleteInterp(in);
    snprintf(buf, sizeof buf, "kill %d", Tcl_InterpDeleted(in));
    note(buf);
    if (r->victim) {
        snprintf(buf, sizeof buf, "delete %d", Tcl_DeleteCommand(in, r->victim));
        note(buf);
    }
    return 0;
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

#ifdef ZTCL
static void accept1(void *cd, Tcl_Channel c, char *addr, int port) {
    (void)cd; (void)c; (void)addr; (void)port;
}

#ifdef TCL86
static int one1(void *cd, Tcl_Interp *in, Tcl_Value *args, Tcl_Value *res) {
    (void)cd; (void)in; (void)args; (void)res;
    return 1;
}
#endif

/* Deletes its interp and takes away the last hold of it. */
static int killRelease(void *cd, Tcl_Interp *in, int objc, Tcl_Obj *const objv[]) {
    (void)cd; (void)objc; (void)objv;
    Tcl_DeleteInterp(in);
    Tcl_Release(in);
    note("released");
    return 0;
}

static void assocGone(void *cd, Tcl_Interp *in) {
    (void)cd;
    (void)in;
    note("assoc gone");
}

static void own(void) {
    char buf[256], line[32] = "";
    Tcl_Interp *in = make();
    /* A server of Tcl needs no command, and one of ztcl does. */
    Tcl_Preserve(in);
    Tcl_DeleteInterp(in);
    note(Tcl_OpenTcpServer(in, 0, "127.0.0.1", accept1, 0) ? "server" : "no server");
#ifdef TCL86
    Tcl_CreateMathFunc(in, "one1", 0, 0, one1, 0);
#endif
    Tcl_Release(in);
    check("a server and a math function in a deleted interp", "no server; gone in 1");

    /* Tcl ends the process here. ztcl keeps the interp to the end of the
     * process, and its channels flush then. */
    const char *file = "deleted-test.txt";
    /* An interp that is alive at the end of the process: none of its
     * delete procs runs, as in Tcl (ztcl#2605). */
    Tcl_Interp *live = make();
    Tcl_SetAssocData(live, "x", assocGone, 0);
    in = make();
    Tcl_CreateObjCommand(in, "kill", killRelease, 0, 0);
    Tcl_Preserve(in);
    snprintf(buf, sizeof buf, "set f [open %s w]; puts -nonewline $f kept; kill; set x 1", file);
    snprintf(buf, sizeof buf, "code %d", eval(in, buf));
    note(buf);
    Tcl_Finalize();
    FILE *f = fopen(file, "r");
    if (f) {
        if (!fgets(line, sizeof line, f)) line[0] = 0;
        fclose(f);
        remove(file);
    }
    note(line);
    check("a release in a script of the interp", "released; code 1; gone in 1; kept");
}
#endif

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

    in = make();
    add(in, &inns);
    eval(in, "namespace delete n1");
    note("after");
    Tcl_DeleteInterp(in);
    check("namespace delete", "del n1::n2::a 0; after; gone in 1");

    Rec a2 = {"a", 0, 0, 0};
    in = make();
    add(in, &one);
    add(in, &a2);
    note("replaced");
    Tcl_DeleteInterp(in);
    check("a replaced command", "del a 0; replaced; del a 1; gone in 1");

    in = make();
    add(in, &inns);
    eval(in, "namespace eval n1::n2 {namespace export a}; namespace import ::n1::n2::a");
    Tcl_DeleteInterp(in);
    check("an imported command", "del n1::n2::a 1; gone in 1");

    Rec ag = {"a", 0, 0, 0, 0, 1};
    in = make();
    add(in, &ag);
    Tcl_DeleteInterp(in);
    check("a delete proc that makes its command again", "del a 1; not made; gone in 1");

    Rec ki = {"a", 0, 0, 0, 0, 0, 1};
    in = make();
    add(in, &ki);
    Tcl_DeleteInterp(in);
    check("Tcl_DeleteInterp in a delete proc", "del a 1; killed; gone in 1");

    /* Tcl ends the process when a script deletes its interp and nothing
     * holds the interp, so each of these cases holds it. */
    Rec kr = {"kill", 0, 0, 0}, kv = {"kill", "a", 0, 0};
    char buf[256];
    int code;
    in = make();
    add(in, &one);
    kr.in = in;
    Tcl_CreateObjCommand(in, "kill", kill, &kr, 0);
    Tcl_CreateObjCommand(in, "say", call, &two, 0);
    Tcl_Preserve(in);
    code = eval(in, "say; catch {kill; say}; say");
    snprintf(buf, sizeof buf, "code %d %s", code, Tcl_GetStringFromObj(Tcl_GetObjResult(in), NULL));
    note(buf);
    Tcl_Release(in);
    check("a delete during an eval, with Tcl_Preserve", "call b; kill 1; code 1 attempt to call eval in deleted interpreter; del a 1; gone in 1");

    in = make();
    add(in, &one);
    Tcl_CreateObjCommand(in, "kill", kill, &kv, 0);
    Tcl_CreateObjCommand(in, "say", call, &two, 0);
    Tcl_Preserve(in);
    code = eval(in, "kill; say");
    snprintf(buf, sizeof buf, "code %d %s", code, Tcl_GetStringFromObj(Tcl_GetObjResult(in), NULL));
    note(buf);
    Tcl_Release(in);
    check("a delete of the interp, then of a command, during an eval", "kill 1; del a 1; delete 0; code 1 attempt to call eval in deleted interpreter; gone in 1");

    /* The delete proc of a command of the parent evals in the child, and
     * the child calls an alias of the parent. */
    Rec pa = {"a", 0, "catch {back} m; set m", 0};
    in = make();
    eval(in, "interp create k; interp alias k back {} a");
    pa.in = in;
    pa.other = Tcl_GetChild(in, "k");
    Tcl_CreateObjCommand(in, "a", call, &pa, gone);
    Tcl_DeleteInterp(in);
    check("an alias from a child to a command that goes", "del a 1; eval 0 attempt to call eval in deleted interpreter; eval 0 attempt to call eval in deleted interpreter; gone in 1");

    in = make();
    eval(in, "interp create k; interp alias k back {} b");
    pa.in = in;
    pa.other = Tcl_GetChild(in, "k");
    Tcl_CreateObjCommand(in, "a", call, &pa, gone);
    Tcl_CreateObjCommand(in, "b", call, &two, 0);
    Tcl_DeleteInterp(in);
    check("an alias from a child to another command", "del a 1; eval 0 attempt to call eval in deleted interpreter; eval 0 attempt to call eval in deleted interpreter; gone in 1");

    /* The end of a channel of the child runs its handler, which calls an
     * alias of the parent that goes. */
    in = make();
    Tcl_CreateObjCommand(in, "b", call, &two, 0);
    add(in, &one);
    code = eval(in,
        "interp create k; interp alias k back {} b\n"
        "k eval {\n"
        "  namespace eval h {\n"
        "    proc initialize {c m} {return {initialize finalize watch write}}\n"
        "    proc finalize c {catch {back x}}\n"
        "    proc watch args {}\n"
        "    proc write {c d} {catch {back x}; string length $d}\n"
        "    namespace export *; namespace ensemble create\n"
        "  }\n"
        "  puts [chan create w h] hi\n"
        "}");
    note(code ? "no channel" : "channel");
    Tcl_DeleteInterp(in);
    check("a channel handler of a child calls an alias of the parent", "channel; del a 1; gone in 1");
#ifdef ZTCL
    own();
#endif

    return failed;
}
