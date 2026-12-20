# The Tcl C API: the event loop

The event loop of Tcl runs timer handlers, file handlers, idle handlers, and the events of the queue. `Tcl_DoOneEvent` runs one step of it, and `vwait` and `update` run it from a script. Each example is a whole program, checked on Tcl and on [libztcl](../libztcl.md) as [the index](README.md) tells.

## `Tcl_DoOneEvent`

```c
int Tcl_DoOneEvent(int flags);
```

Runs one event, and waits for one unless FLAGS has `TCL_DONT_WAIT`. FLAGS selects the kinds: `TCL_TIMER_EVENTS`, `TCL_FILE_EVENTS`, `TCL_WINDOW_EVENTS`, `TCL_IDLE_EVENTS`, or `TCL_ALL_EVENTS`. It gives 1 when it ran an event, else 0.

**Memory.** None.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

static void Tick(ClientData cd) {
    printf("tick %ld\n", (long)cd);
}

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_CreateTimerHandler(0, Tick, (ClientData)1);
    Tcl_CreateTimerHandler(0, Tick, (ClientData)2);
    while (Tcl_DoOneEvent(TCL_ALL_EVENTS | TCL_DONT_WAIT)) {}
    printf("%d\n", Tcl_DoOneEvent(TCL_ALL_EVENTS | TCL_DONT_WAIT));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
tick 1
tick 2
0
```

## `Tcl_CreateTimerHandler`

```c
Tcl_TimerToken Tcl_CreateTimerHandler(int milliseconds, Tcl_TimerProc *proc, ClientData clientData);
```

Calls PROC with CLIENTDATA once, after MILLISECONDS, from the event loop. Handlers with the same time run in the order of their creation.

**Memory.** The token is valid until the handler runs or is deleted.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

static int done = 0;

static void Later(ClientData cd) {
    printf("%s\n", (const char *)cd);
    done++;
}

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_CreateTimerHandler(20, Later, "second");
    Tcl_CreateTimerHandler(5, Later, "first");
    while (done < 2) Tcl_DoOneEvent(TCL_ALL_EVENTS);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
first
second
```

## `Tcl_DeleteTimerHandler`

```c
void Tcl_DeleteTimerHandler(Tcl_TimerToken token);
```

Deletes a timer handler that has not run. A token that ran or is NULL is no error.

**Memory.** None.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

static void Never(ClientData cd) {
    printf("not printed\n");
}

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_TimerToken t = Tcl_CreateTimerHandler(0, Never, NULL);
    Tcl_DeleteTimerHandler(t);
    printf("%d\n", Tcl_DoOneEvent(TCL_ALL_EVENTS | TCL_DONT_WAIT));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
0
```

## `Tcl_QueueEvent`

```c
void Tcl_QueueEvent(Tcl_Event *evPtr, Tcl_QueuePosition position);
```

Adds an event to the queue of the thread: at `TCL_QUEUE_TAIL`, `TCL_QUEUE_HEAD`, or `TCL_QUEUE_MARK`. The event is a struct that starts with a `Tcl_Event` and is made with `Tcl_Alloc`. The event loop calls its `proc`; a proc that gives 1 is done, and Tcl frees the event.

**Memory.** Tcl frees the event after its proc gives 1.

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
    printf("event %d\n", ((NumEvent *)ev)->n);
    return 1;
}

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    for (int i = 1; i <= 3; i++) {
        NumEvent *ev = (NumEvent *)Tcl_Alloc(sizeof(NumEvent));
        ev->header.proc = Handle;
        ev->n = i;
        Tcl_QueueEvent(&ev->header, i == 3 ? TCL_QUEUE_HEAD : TCL_QUEUE_TAIL);
    }
    while (Tcl_DoOneEvent(TCL_ALL_EVENTS | TCL_DONT_WAIT)) {}
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
event 3
event 1
event 2
```

## `Tcl_CreateFileHandler`

```c
void Tcl_CreateFileHandler(int fd, int mask, Tcl_FileProc *proc, ClientData clientData);
```

Calls PROC when the file descriptor FD is ready: MASK is `TCL_READABLE`, `TCL_WRITABLE`, or both. `Tcl_DeleteFileHandler` removes it. It is not on Windows.

**Memory.** The caller owns FD.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

#include <unistd.h>

static int fds[2];

static void Ready(ClientData cd, int mask) {
    char buf[16];
    int n = read(fds[0], buf, sizeof buf);
    printf("read %d bytes: %.*s\n", n, n, buf);
    Tcl_DeleteFileHandler(fds[0]);
}

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    pipe(fds);
    Tcl_CreateFileHandler(fds[0], TCL_READABLE, Ready, NULL);
    write(fds[1], "ping", 4);
    Tcl_DoOneEvent(TCL_FILE_EVENTS);
    close(fds[0]);
    close(fds[1]);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
read 4 bytes: ping
```

## `Tcl_DoWhenIdle`

```c
void Tcl_DoWhenIdle(Tcl_IdleProc *proc, ClientData clientData);
```

Calls PROC with CLIENTDATA once, the next time the event loop has nothing else to do. `Tcl_CancelIdleCall` removes it.

**Memory.** None.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

static void Idle(ClientData cd) {
    printf("%s\n", (const char *)cd);
}

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_DoWhenIdle(Idle, "idle");
    Tcl_DoWhenIdle(Idle, "cancelled");
    Tcl_CancelIdleCall(Idle, "cancelled");
    Tcl_DoOneEvent(TCL_IDLE_EVENTS | TCL_DONT_WAIT);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
idle
```
