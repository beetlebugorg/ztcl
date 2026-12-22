/* Copyright (c) 2026 Jeremy Collins
 * SPDX-License-Identifier: BSD-2-Clause
 * The event functions of the C API in libztcl (ztcl#1969), as Python's
 * _tkinter calls them: timers, events of another thread, a wait with
 * TCL_DONT_WAIT, the `after` of an interp, and on Unix a file handler.
 * The prototypes are our own, the same at 8.6, 9.0, and 9.1.
 * tools/libztcl/size9.tcl builds and runs it at each level. Each check
 * prints one line; the exit status is the count of failed checks. */
#include <stdio.h>
#include <string.h>
#ifndef _WIN32
#include <unistd.h>
#endif

typedef struct Tcl_Interp Tcl_Interp;
typedef struct Tcl_Obj Tcl_Obj;
typedef struct Tcl_Event Tcl_Event;
typedef int (Tcl_EventProc)(Tcl_Event *ev, int flags);
struct Tcl_Event {
    Tcl_EventProc *proc;
    Tcl_Event *nextPtr;
};
typedef void *Tcl_ThreadId;
typedef void *Tcl_TimerToken;
typedef void (Tcl_TimerProc)(void *cd);
typedef void (Tcl_FileProc)(void *cd, int mask);
typedef void (Tcl_ThreadCreateProc)(void *cd);

#define TCL_DONT_WAIT (1 << 1)
#define TCL_ALL_EVENTS (~TCL_DONT_WAIT)
#define TCL_READABLE (1 << 1)
#define TCL_QUEUE_TAIL 0
#define TCL_QUEUE_HEAD 1

extern void Tcl_FindExecutable(const char *argv0);
extern Tcl_Interp *Tcl_CreateInterp(void);
extern void Tcl_DeleteInterp(Tcl_Interp *interp);
extern int Tcl_EvalEx(Tcl_Interp *interp, const char *script, long long length, int flags);
extern const char *Tcl_GetVar2(Tcl_Interp *interp, const char *name1, const char *name2, int flags);
extern int Tcl_DoOneEvent(int flags);
extern Tcl_TimerToken Tcl_CreateTimerHandler(int ms, Tcl_TimerProc *proc, void *cd);
extern void Tcl_DeleteTimerHandler(Tcl_TimerToken token);
extern void Tcl_QueueEvent(Tcl_Event *ev, int position);
extern void Tcl_ThreadQueueEvent(Tcl_ThreadId id, Tcl_Event *ev, int position);
extern void Tcl_ThreadAlert(Tcl_ThreadId id);
extern Tcl_ThreadId Tcl_GetCurrentThread(void);
extern int Tcl_CreateThread(Tcl_ThreadId *id, Tcl_ThreadCreateProc *proc, void *cd, int stack, int flags);
extern int Tcl_JoinThread(Tcl_ThreadId id, int *result);
extern char *Tcl_AttemptAlloc(unsigned int size);
extern void Tcl_Sleep(int ms);
#ifndef _WIN32
extern void Tcl_CreateFileHandler(int fd, int mask, Tcl_FileProc *proc, void *cd);
extern void Tcl_DeleteFileHandler(int fd);
#endif

static int failed;

static void check(const char *name, int ok) {
    printf("%s %s\n", ok ? "ok" : "FAIL", name);
    if (!ok) failed++;
}

static void setFlag(void *cd) { *(int *)cd += 1; }

/* A guard timer ends each wait loop after 5 s, so a broken loop fails
 * and does not hang. */
static int timedOut;
static void guard(void *cd) { (void)cd; timedOut = 1; }

static void runUntil(int *flag) {
    timedOut = 0;
    Tcl_TimerToken g = Tcl_CreateTimerHandler(5000, guard, NULL);
    while (!*flag && !timedOut) Tcl_DoOneEvent(0);
    Tcl_DeleteTimerHandler(g);
}

typedef struct {
    Tcl_Event header;
    int *ran;
    int value;
    int tries;
} MyEvent;

static int order[4];
static int nOrder;

static int myProc(Tcl_Event *ev, int flags) {
    MyEvent *m = (MyEvent *)ev;
    (void)flags;
    /* An event whose proc gives 0 stays in the queue. */
    if (m->tries-- > 0) return 0;
    if (nOrder < 4) order[nOrder++] = m->value;
    *m->ran += 1;
    return 1;
}

static MyEvent *newEvent(int *ran, int value, int tries) {
    /* As _tkinter does: Tcl frees the event with Tcl_Free. */
    MyEvent *m = (MyEvent *)Tcl_AttemptAlloc(sizeof(MyEvent));
    m->header.proc = myProc;
    m->header.nextPtr = NULL;
    m->ran = ran;
    m->value = value;
    m->tries = tries;
    return m;
}

static Tcl_ThreadId mainThread;
static int fromThread;

static void sender(void *cd) {
    (void)cd;
    Tcl_Sleep(50);
    Tcl_ThreadQueueEvent(mainThread, &newEvent(&fromThread, 7, 0)->header, TCL_QUEUE_TAIL);
    Tcl_ThreadAlert(mainThread);
}

#ifndef _WIN32
static int fileMask;
static void onFile(void *cd, int mask) {
    char b[8];
    (void)!read(*(int *)cd, b, sizeof b);
    fileMask = mask;
}
#endif

int main(int argc, char **argv) {
    (void)argc;
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *in = Tcl_CreateInterp();

    check("Tcl_DoOneEvent with TCL_DONT_WAIT and no event gives 0", Tcl_DoOneEvent(TCL_DONT_WAIT) == 0);

    int fired = 0, deleted = 0;
    Tcl_TimerToken gone = Tcl_CreateTimerHandler(5, setFlag, &deleted);
    Tcl_CreateTimerHandler(10, setFlag, &fired);
    Tcl_DeleteTimerHandler(gone);
    runUntil(&fired);
    check("a timer of 10 ms fires in Tcl_DoOneEvent", fired == 1 && !timedOut);
    check("a deleted timer does not fire", deleted == 0);

    int ran = 0;
    nOrder = 0;
    Tcl_QueueEvent(&newEvent(&ran, 1, 0)->header, TCL_QUEUE_TAIL);
    Tcl_QueueEvent(&newEvent(&ran, 2, 0)->header, TCL_QUEUE_HEAD);
    Tcl_QueueEvent(&newEvent(&ran, 3, 2)->header, TCL_QUEUE_TAIL);
    while (Tcl_DoOneEvent(TCL_DONT_WAIT)) {}
    check("queued events run, the head first",
          ran == 2 && nOrder == 2 && order[0] == 2 && order[1] == 1);
    Tcl_DoOneEvent(TCL_DONT_WAIT);
    Tcl_DoOneEvent(TCL_DONT_WAIT);
    check("an event whose proc gives 0 stays queued and runs later", ran == 3 && order[2] == 3);

    mainThread = Tcl_GetCurrentThread();
    Tcl_ThreadId other;
    check("Tcl_CreateThread", Tcl_CreateThread(&other, sender, NULL, 0, 1) == 0);
    runUntil(&fromThread);
    check("an event of another thread with Tcl_ThreadAlert runs in a waiting Tcl_DoOneEvent",
          fromThread == 1 && order[3] == 7 && !timedOut);
    Tcl_JoinThread(other, NULL);

    Tcl_EvalEx(in, "after 20 {set done 1}", -1, 0);
    int done = 0;
    timedOut = 0;
    Tcl_TimerToken g = Tcl_CreateTimerHandler(5000, guard, NULL);
    while (!timedOut) {
        Tcl_DoOneEvent(0);
        const char *v = Tcl_GetVar2(in, "done", NULL, 1);
        if (v && strcmp(v, "1") == 0) {
            done = 1;
            break;
        }
    }
    Tcl_DeleteTimerHandler(g);
    check("the after of an interp runs in Tcl_DoOneEvent", done && !timedOut);

#ifndef _WIN32
    int fds[2];
    if (pipe(fds) == 0) {
        Tcl_CreateFileHandler(fds[0], TCL_READABLE, onFile, &fds[0]);
        int none = Tcl_DoOneEvent(TCL_DONT_WAIT);
        (void)!write(fds[1], "x", 1);
        int hit = 0;
        for (int i = 0; i < 100 && !fileMask; i++) hit |= Tcl_DoOneEvent(TCL_DONT_WAIT);
        Tcl_DeleteFileHandler(fds[0]);
        check("a file handler runs after a write to its pipe", none == 0 && hit && fileMask == TCL_READABLE);
        close(fds[0]);
        close(fds[1]);
    }
#endif

    Tcl_DeleteInterp(in);
    return failed;
}
