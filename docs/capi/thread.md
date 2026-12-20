# The Tcl C API: threads

An interpreter belongs to the thread that made it: only that thread calls it. Build the program with `-DTCL_THREADS=1`: without it, `tcl.h` makes the mutex and condition functions macros that do nothing. These functions start and join threads, lock data that threads share, and send an event to the queue of another thread. Each example is a whole program, checked on Tcl and on [libztcl](../libztcl.md) as [the index](README.md) tells.

## `Tcl_CreateThread`

```c
int Tcl_CreateThread(Tcl_ThreadId *idPtr, Tcl_ThreadCreateProc *proc, ClientData clientData, int stackSize, int flags);
```

Starts a thread that runs PROC with CLIENTDATA. STACKSIZE is `TCL_THREAD_STACK_DEFAULT` or a size in bytes. With `TCL_THREAD_JOINABLE` in FLAGS, `Tcl_JoinThread` waits for it and gets its exit code from `Tcl_ExitThread`.

**Memory.** None.

**Errors.** `TCL_ERROR` when the thread cannot start.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

static Tcl_ThreadCreateType Work(ClientData cd) {
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Eval(it, "expr {6 * 7}");
    printf("thread: %s\n", Tcl_GetStringResult(it));
    Tcl_DeleteInterp(it);
    Tcl_ExitThread(7);
    TCL_THREAD_CREATE_RETURN;
}

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_ThreadId id;
    int code;
    Tcl_CreateThread(&id, Work, NULL, TCL_THREAD_STACK_DEFAULT, TCL_THREAD_JOINABLE);
    Tcl_JoinThread(id, &code);
    printf("joined: %d\n", code);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
thread: 42
joined: 7
```

## `Tcl_MutexLock`

```c
void Tcl_MutexLock(Tcl_Mutex *mutexPtr);
```

Locks a mutex, and waits while another thread holds it. A `Tcl_Mutex` that is 0 is set up at its first lock. `Tcl_MutexUnlock` unlocks it, and `Tcl_MutexFinalize` frees it.

**Memory.** `Tcl_MutexFinalize` frees a mutex.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

static Tcl_Mutex lock;
static long total = 0;

static Tcl_ThreadCreateType Add(ClientData cd) {
    for (int i = 0; i < 100000; i++) {
        Tcl_MutexLock(&lock);
        total++;
        Tcl_MutexUnlock(&lock);
    }
    TCL_THREAD_CREATE_RETURN;
}

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_ThreadId ids[4];
    int code;
    for (int i = 0; i < 4; i++) Tcl_CreateThread(&ids[i], Add, NULL, TCL_THREAD_STACK_DEFAULT, TCL_THREAD_JOINABLE);
    for (int i = 0; i < 4; i++) Tcl_JoinThread(ids[i], &code);
    printf("%ld\n", total);
    Tcl_MutexFinalize(&lock);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
400000
```

## `Tcl_ConditionWait`

```c
void Tcl_ConditionWait(Tcl_Condition *condPtr, Tcl_Mutex *mutexPtr, const Tcl_Time *timePtr);
```

Unlocks the mutex, waits until another thread calls `Tcl_ConditionNotify` on the condition or the time TIMEPTR passes (NULL waits with no limit), and locks the mutex again. Check the state in a loop: a wait can end early.

**Memory.** `Tcl_ConditionFinalize` frees a condition.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

static Tcl_Mutex lock;
static Tcl_Condition ready;
static int value = 0;

static Tcl_ThreadCreateType Produce(ClientData cd) {
    Tcl_MutexLock(&lock);
    value = 99;
    Tcl_ConditionNotify(&ready);
    Tcl_MutexUnlock(&lock);
    TCL_THREAD_CREATE_RETURN;
}

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_ThreadId id;
    int code;
    Tcl_MutexLock(&lock);
    Tcl_CreateThread(&id, Produce, NULL, TCL_THREAD_STACK_DEFAULT, TCL_THREAD_JOINABLE);
    while (value == 0) Tcl_ConditionWait(&ready, &lock, NULL);
    Tcl_MutexUnlock(&lock);
    Tcl_JoinThread(id, &code);
    printf("%d\n", value);
    Tcl_ConditionFinalize(&ready);
    Tcl_MutexFinalize(&lock);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
99
```

## `Tcl_ThreadQueueEvent`

```c
void Tcl_ThreadQueueEvent(Tcl_ThreadId threadId, Tcl_Event *evPtr, Tcl_QueuePosition position);
```

Adds an event to the queue of another thread, as `Tcl_QueueEvent` does for this one. Call `Tcl_ThreadAlert` after it, so that a thread that waits in `Tcl_DoOneEvent` wakes up. `Tcl_GetCurrentThread` gives the id of this thread.

**Memory.** The target thread frees the event after its proc gives 1.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

typedef struct {
    Tcl_Event header;
    int n;
} NumEvent;

static int Handle(Tcl_Event *ev, int flags) {
    printf("main thread got %d\n", ((NumEvent *)ev)->n);
    return 1;
}

static Tcl_ThreadCreateType Send(ClientData cd) {
    NumEvent *ev = (NumEvent *)Tcl_Alloc(sizeof(NumEvent));
    ev->header.proc = Handle;
    ev->n = 5;
    Tcl_ThreadQueueEvent((Tcl_ThreadId)cd, &ev->header, TCL_QUEUE_TAIL);
    Tcl_ThreadAlert((Tcl_ThreadId)cd);
    TCL_THREAD_CREATE_RETURN;
}

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_ThreadId id;
    int code;
    Tcl_CreateThread(&id, Send, (ClientData)Tcl_GetCurrentThread(), TCL_THREAD_STACK_DEFAULT, TCL_THREAD_JOINABLE);
    Tcl_DoOneEvent(TCL_ALL_EVENTS);
    Tcl_JoinThread(id, &code);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
main thread got 5
```
