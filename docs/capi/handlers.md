# The Tcl C API: handlers and data of an interpreter

These functions tie the state of an extension to an interpreter and to the process: functions that run at the exit of the process and at the deletion of an interpreter, data under a name, and async handlers for signals and other threads. Each example is a whole program, checked on Tcl and on [libztcl](../libztcl.md) as [the index](README.md) tells.

## `Tcl_CreateExitHandler`

```c
void Tcl_CreateExitHandler(Tcl_ExitProc *proc, ClientData clientData);
```

Adds a function that `Tcl_Finalize` and `Tcl_Exit` call, the last one added first. `Tcl_DeleteExitHandler` takes one away by its function and its data. `Tcl_Finalize` frees the memory of Tcl; a program calls no other function of Tcl after it.

**Memory.** The data belongs to the caller.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

static void bye(ClientData cd) { printf("exit handler: %s\n", (char *)cd); }

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_CreateExitHandler(bye, "first");
    Tcl_CreateExitHandler(bye, "second");
    Tcl_DeleteExitHandler(bye, "first");
    printf("finalize\n");
    Tcl_Finalize();
    printf("done\n");
    return 0;
}
```

Output:

```text
finalize
exit handler: second
done
```

## `Tcl_CallWhenDeleted`

```c
void Tcl_CallWhenDeleted(Tcl_Interp *interp, Tcl_InterpDeleteProc *proc, ClientData clientData);
```

Adds a function that the deletion of the interpreter calls. `Tcl_DontCallWhenDeleted` takes one away by its function and its data.

**Memory.** The data belongs to the caller.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

static void gone(ClientData cd, Tcl_Interp *it) { printf("deleted: %s\n", (char *)cd); }

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_CallWhenDeleted(it, gone, "a");
    Tcl_CallWhenDeleted(it, gone, "b");
    Tcl_DontCallWhenDeleted(it, gone, "a");
    Tcl_DeleteInterp(it);
    printf("end\n");
    return 0;
}
```

Output:

```text
deleted: b
end
```

## `Tcl_SetAssocData`

```c
void Tcl_SetAssocData(Tcl_Interp *interp, const char *name, Tcl_InterpDeleteProc *proc, ClientData clientData);
```

Keeps a pointer in the interpreter under a name, for the state of an extension, with a function that the deletion of the interpreter calls. `Tcl_GetAssocData` gives the pointer, and its function when the last argument is not NULL. `Tcl_DeleteAssocData` takes it away and calls the function.

**Memory.** The data belongs to the caller. The interpreter copies the name.

**Errors.** `Tcl_GetAssocData` gives NULL for an unknown name.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

static void drop(ClientData cd, Tcl_Interp *it) { printf("free %d\n", *(int *)cd); }

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    static int counter = 5;
    Tcl_SetAssocData(it, "myext::counter", drop, &counter);
    Tcl_InterpDeleteProc *proc;
    int *p = Tcl_GetAssocData(it, "myext::counter", &proc);
    printf("%d %d\n", *p, proc == drop);
    printf("%d\n", Tcl_GetAssocData(it, "none", NULL) == NULL);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
5 1
1
free 5
```

## `Tcl_AsyncCreate`

```c
Tcl_AsyncHandler Tcl_AsyncCreate(Tcl_AsyncProc *proc, ClientData clientData);
```

Makes a handler for work that a signal handler or another thread asks for. `Tcl_AsyncMark`, which is safe in a signal handler, marks it, and Tcl calls it at the next safe point, after a command, with the code of that command. `Tcl_AsyncReady` gives 1 while a handler is marked. `Tcl_AsyncDelete` frees the handler.

**Memory.** The data belongs to the caller.

**Errors.** The handler gives the code that goes on in place of the code of the command.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

static int handler(ClientData cd, Tcl_Interp *it, int code) {
    printf("async %s, code %d\n", (char *)cd, code);
    return code;
}

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_AsyncHandler h = Tcl_AsyncCreate(handler, "tick");
    printf("%d\n", Tcl_AsyncReady());
    Tcl_AsyncMark(h);
    printf("%d\n", Tcl_AsyncReady());
    Tcl_Eval(it, "set x 1");
    printf("%d\n", Tcl_AsyncReady());
    Tcl_AsyncDelete(h);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
0
1
async tick, code 0
0
```

## `Tcl_InterpActive`

```c
int Tcl_InterpActive(Tcl_Interp *interp);
```

Gives 1 while the interpreter runs a script, so a C command can tell that it runs from a script, and 0 when no script runs.

**Memory.** None.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

static int depth(ClientData cd, Tcl_Interp *it, int objc, Tcl_Obj *const objv[]) {
    Tcl_SetObjResult(it, Tcl_NewIntObj(Tcl_InterpActive(it)));
    return TCL_OK;
}

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_CreateObjCommand(it, "active", depth, NULL, NULL);
    printf("%d\n", Tcl_InterpActive(it));
    Tcl_Eval(it, "active");
    printf("%s\n", Tcl_GetStringResult(it));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
0
1
```
