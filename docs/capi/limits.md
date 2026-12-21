# The Tcl C API: limits

A limit stops an eval of an interpreter after a count of commands or at a time. These functions set the limits, turn them on and off, and add handlers that run at a limit. Each example is a whole program, checked on Tcl and on [libztcl](../libztcl.md) as [the index](README.md) tells.

## `Tcl_LimitSetCommands`

```c
void Tcl_LimitSetCommands(Tcl_Interp *interp, Tcl_Size commandLimit);
```

Sets the count of commands that the interpreter may run. `Tcl_LimitTypeSet` turns the limit on, `Tcl_LimitTypeReset` turns it off, and `Tcl_LimitTypeEnabled` tells whether it is on. At the limit an eval fails with `command count limit exceeded` and the error code `TCL LIMIT COMMANDS`, and each later eval fails with an empty result until the limit is raised or turned off. `Tcl_LimitExceeded` and `Tcl_LimitTypeExceeded` tell whether the interpreter is over a limit. In libztcl the count is in the units of `info cmdcount`, the count that `interp limit` uses.

**Memory.** No memory.

**Errors.** An eval over the limit gives `TCL_ERROR`.

**Versions.** Tcl 8.6, 9.0, and 9.1. The argument is an `int` in Tcl 8.6 and a `Tcl_Size` in Tcl 9.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_LimitSetCommands(it, 1000);
    Tcl_LimitTypeSet(it, TCL_LIMIT_COMMANDS);
    printf("%d %d\n", (int)Tcl_LimitGetCommands(it), Tcl_LimitTypeEnabled(it, TCL_LIMIT_COMMANDS));
    int code = Tcl_Eval(it, "proc p {} {}; while 1 {p}");
    printf("%d %s\n", code, Tcl_GetStringResult(it));
    printf("%d %d\n", Tcl_LimitExceeded(it), Tcl_LimitTypeExceeded(it, TCL_LIMIT_COMMANDS));
    Tcl_LimitTypeReset(it, TCL_LIMIT_COMMANDS);
    printf("%d %d\n", Tcl_LimitTypeEnabled(it, TCL_LIMIT_COMMANDS), Tcl_Eval(it, "set x 1"));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
1000 1
1 command count limit exceeded
1 1
0 0
```

## `Tcl_LimitAddHandler`

```c
void Tcl_LimitAddHandler(Tcl_Interp *interp, int type, Tcl_LimitHandlerProc *handlerProc, void *clientData, Tcl_LimitHandlerDeleteProc *deleteProc);
```

Adds a procedure that runs when the interpreter reaches the limit TYPE. The procedure can raise the limit, and then the eval goes on. `Tcl_LimitRemoveHandler` takes the procedure away.

**Memory.** `deleteProc`, when not NULL, frees `clientData` when the handler goes.

**Errors.** No error.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

static void more(ClientData cd, Tcl_Interp *it) {
    int *n = cd;
    if (++*n <= 2) {
        printf("handler %d\n", *n);
        Tcl_LimitSetCommands(it, Tcl_LimitGetCommands(it) + 500);
    }
}

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    static int n = 0;
    Tcl_LimitSetCommands(it, 500);
    Tcl_LimitTypeSet(it, TCL_LIMIT_COMMANDS);
    Tcl_LimitAddHandler(it, TCL_LIMIT_COMMANDS, more, &n, NULL);
    int code = Tcl_Eval(it, "proc p {} {}; while 1 {p}");
    printf("%d %s\n", code, Tcl_GetStringResult(it));
    Tcl_LimitRemoveHandler(it, TCL_LIMIT_COMMANDS, more, &n);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
handler 1
handler 2
1 command count limit exceeded
```

## `Tcl_LimitSetGranularity`

```c
void Tcl_LimitSetGranularity(Tcl_Interp *interp, int type, int granularity);
```

Sets how often the interpreter checks the limit TYPE: at one check in GRANULARITY. `Tcl_LimitGetGranularity` gives it. The default is 1 for commands and 10 for time.

**Memory.** No memory.

**Errors.** No error.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_LimitSetGranularity(it, TCL_LIMIT_COMMANDS, 10);
    printf("%d %d\n", Tcl_LimitGetGranularity(it, TCL_LIMIT_COMMANDS), Tcl_LimitGetGranularity(it, TCL_LIMIT_TIME));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
10 10
```

## `Tcl_LimitSetTime`

```c
void Tcl_LimitSetTime(Tcl_Interp *interp, Tcl_Time *timeLimitPtr);
```

Sets the time at which an eval of the interpreter stops, with the message `time limit exceeded` and the error code `TCL LIMIT TIME`. `Tcl_LimitGetTime` gives the time.

**Memory.** The interpreter copies the time.

**Errors.** An eval past the time gives `TCL_ERROR`.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Time t;
    Tcl_GetTime(&t);
    t.usec += 50000;
    if (t.usec >= 1000000) { t.sec++; t.usec -= 1000000; }
    Tcl_LimitSetTime(it, &t);
    Tcl_LimitTypeSet(it, TCL_LIMIT_TIME);
    int code = Tcl_Eval(it, "proc p {} {}; while 1 {p}");
    printf("%d %s\n", code, Tcl_GetStringResult(it));
    Tcl_Time back;
    Tcl_LimitGetTime(it, &back);
    printf("%d\n", back.sec == t.sec && back.usec == t.usec);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
1 time limit exceeded
1
```
