# The Tcl C API: command tokens and traces

A token, a `Tcl_Command`, names a command and follows it through a rename. These functions find a token, read and delete its command, and trace the commands that run and the commands that are renamed or deleted. Each example is a whole program, checked on Tcl and on [libztcl](../libztcl.md) as [the index](README.md) tells.

## `Tcl_FindCommand`

```c
Tcl_Command Tcl_FindCommand(Tcl_Interp *interp, const char *name, Tcl_Namespace *contextNsPtr, int flags);
```

Gives the token of a command by its name, looked up as a script would in the namespace CONTEXTNSPTR, or in the current one for NULL. `Tcl_GetCommandFullName` appends the full name of a token to a value, and `Tcl_GetCommandName` gives its name with no namespace.

**Memory.** The token belongs to the interpreter, until the command is deleted.

**Errors.** NULL for an unknown command, with the message in the result with `TCL_LEAVE_ERR_MSG`.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Eval(it, "namespace eval ::app {proc run {} {}}");
    Tcl_Command c = Tcl_FindCommand(it, "app::run", NULL, 0);
    Tcl_Obj *name = Tcl_NewObj();
    Tcl_IncrRefCount(name);
    Tcl_GetCommandFullName(it, c, name);
    printf("%s %s\n", Tcl_GetString(name), Tcl_GetCommandName(it, c));
    Tcl_DecrRefCount(name);
    printf("%d\n", Tcl_FindCommand(it, "nosuch", NULL, 0) == NULL);
    if (Tcl_FindCommand(it, "nosuch", NULL, TCL_LEAVE_ERR_MSG) == NULL) printf("%s\n", Tcl_GetStringResult(it));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
::app::run run
1
unknown command "nosuch"
```

## `Tcl_GetCommandFromObj`

```c
Tcl_Command Tcl_GetCommandFromObj(Tcl_Interp *interp, Tcl_Obj *objPtr);
```

Gives the token of the command of the name in a value. `Tcl_GetCommandInfoFromToken` fills a `Tcl_CmdInfo` from a token, with an `objProc` that a C program can call, also for a command of the core.

**Memory.** The token belongs to the interpreter.

**Errors.** NULL for an unknown command. `Tcl_GetCommandInfoFromToken` gives 0 for a deleted command.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Obj *n = Tcl_NewStringObj("string", -1);
    Tcl_IncrRefCount(n);
    Tcl_Command c = Tcl_GetCommandFromObj(it, n);
    Tcl_CmdInfo info;
    Tcl_GetCommandInfoFromToken(c, &info);
    printf("%d %d\n", c != NULL, info.objProc != NULL);
    Tcl_Obj *w[3] = {n, Tcl_NewStringObj("length", -1), Tcl_NewStringObj("abc", -1)};
    Tcl_IncrRefCount(w[1]);
    Tcl_IncrRefCount(w[2]);
    if (info.objProc(info.objClientData, it, 3, w) == TCL_OK) printf("%s\n", Tcl_GetStringResult(it));
    Tcl_DecrRefCount(w[1]);
    Tcl_DecrRefCount(w[2]);
    Tcl_DecrRefCount(n);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
1 1
3
```

## `Tcl_DeleteCommandFromToken`

```c
int Tcl_DeleteCommandFromToken(Tcl_Interp *interp, Tcl_Command cmd);
```

Deletes the command of a token, which then is no longer valid.

**Memory.** The delete function of the command runs.

**Errors.** -1 when the token is not of a command; 0 when the command is deleted.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Eval(it, "proc tmp {} {return 1}");
    Tcl_Command c = Tcl_FindCommand(it, "tmp", NULL, 0);
    printf("%d\n", Tcl_DeleteCommandFromToken(it, c));
    Tcl_Eval(it, "info commands tmp");
    printf("[%s]\n", Tcl_GetStringResult(it));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
0
[]
```

## `Tcl_CreateObjTrace`

```c
Tcl_Trace Tcl_CreateObjTrace(Tcl_Interp *interp, int level, int flags, Tcl_CmdObjTraceProc *objProc, ClientData clientData, Tcl_CmdObjTraceDeleteProc *deleteProc);
```

Calls a function before each command at LEVEL or above it, with the level, the words, and the token of the command. A level of 0 traces each level. A trace that returns an error stops the command. `Tcl_DeleteTrace` removes it. **differs:** a command in brackets of a script that C runs directly is at the level of its command in libztcl, and one level deeper in Tcl; in a procedure the levels are the same.

**Memory.** The data belongs to the caller; the delete function runs at `Tcl_DeleteTrace` and at the deletion of the interpreter.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

static int trace(ClientData cd, Tcl_Interp *it, int level, const char *cmd, Tcl_Command tok, int objc, Tcl_Obj *const objv[]) {
    printf("%d %s (%d words)\n", level, Tcl_GetString(objv[0]), objc);
    return TCL_OK;
}

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Trace t = Tcl_CreateObjTrace(it, 0, 0, trace, NULL, NULL);
    Tcl_Eval(it, "proc f {x} {set ::y [expr {$x + 1}]}; f 2");
    Tcl_DeleteTrace(it, t);
    Tcl_Eval(it, "set z 1");
    printf("%s\n", Tcl_GetVar(it, "y", 0));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
1 proc (4 words)
1 f (2 words)
2 expr (2 words)
2 set (3 words)
3
```

## `Tcl_TraceCommand`

```c
int Tcl_TraceCommand(Tcl_Interp *interp, const char *cmdName, int flags, Tcl_CommandTraceProc *proc, ClientData clientData);
```

Calls a function when a command is renamed (`TCL_TRACE_RENAME`) or deleted (`TCL_TRACE_DELETE`), with its old and its new full name. `Tcl_UntraceCommand` removes it, and `Tcl_CommandTraceInfo` lists the data of the traces of a command.

**Memory.** The data belongs to the caller.

**Errors.** `TCL_ERROR` for an unknown command.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

static void renamed(ClientData cd, Tcl_Interp *it, const char *old, const char *new, int flags) {
    printf("%s -> %s %s\n", old, new && *new ? new : "{}", flags & TCL_TRACE_DELETE ? "delete" : "rename");
}

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Eval(it, "proc p {} {}");
    Tcl_TraceCommand(it, "p", TCL_TRACE_RENAME | TCL_TRACE_DELETE, renamed, NULL);
    Tcl_Eval(it, "rename p q");
    Tcl_Eval(it, "rename q {}");
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
::p -> ::q rename
::q -> {} delete
```
