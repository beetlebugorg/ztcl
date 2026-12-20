# The Tcl C API: commands and errors

A command of C is a function of the type `Tcl_ObjCmdProc`: it gets the interpreter, its client data, and the words of the call, sets the result, and gives a code. These functions make commands, check their words, and report errors. Each example is a whole program, checked on Tcl and on [libztcl](../libztcl.md) as [the index](README.md) tells.

## `Tcl_CreateObjCommand`

```c
Tcl_Command Tcl_CreateObjCommand(Tcl_Interp *interp, const char *cmdName, Tcl_ObjCmdProc *proc, ClientData clientData, Tcl_CmdDeleteProc *deleteProc);
```

Makes the command CMDNAME, or replaces a command of that name. A name with `::` puts it in that namespace, which must exist. Each call of the command calls PROC with CLIENTDATA. DELETEPROC, if not NULL, is called with CLIENTDATA when the command is deleted.

**Memory.** The interpreter owns the command. CLIENTDATA stays the caller's: free it in DELETEPROC.

**Errors.** None: it gives a token of the command.

**Versions.** Tcl 8.6, 9.0, and 9.1. In Tcl 9.0 and 9.1, the type `ClientData` is `void *`, and `Tcl_CreateObjCommand2` takes a `Tcl_ObjCmdProc2` with a `Tcl_Size objc`.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

static int Add(ClientData cd, Tcl_Interp *it, int objc, Tcl_Obj *const objv[]) {
    if (objc != 3) {
        Tcl_WrongNumArgs(it, 1, objv, "a b");
        return TCL_ERROR;
    }
    int a, b;
    if (Tcl_GetIntFromObj(it, objv[1], &a) != TCL_OK || Tcl_GetIntFromObj(it, objv[2], &b) != TCL_OK) return TCL_ERROR;
    Tcl_SetObjResult(it, Tcl_NewIntObj(a + b));
    return TCL_OK;
}

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_CreateObjCommand(it, "add", Add, NULL, NULL);
    Tcl_Eval(it, "add 2 40");
    printf("%s\n", Tcl_GetStringResult(it));
    Tcl_Eval(it, "add 2");
    printf("%s\n", Tcl_GetStringResult(it));
    Tcl_Eval(it, "add 2 x");
    printf("%s\n", Tcl_GetStringResult(it));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
42
wrong # args: should be "add a b"
expected integer but got "x"
```

## `Tcl_DeleteCommand`

```c
int Tcl_DeleteCommand(Tcl_Interp *interp, const char *cmdName);
```

Deletes a command, and calls its delete proc. `rename NAME {}` does the same.

**Memory.** The delete proc frees the client data.

**Errors.** -1 when there is no command of that name, else 0.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

static void Gone(ClientData cd) {
    printf("deleted %s\n", (const char *)cd);
}

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_CreateObjCommand(it, "tmp", NULL, "tmp", Gone);
    printf("%d\n", Tcl_DeleteCommand(it, "tmp"));
    printf("%d\n", Tcl_DeleteCommand(it, "tmp"));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
deleted tmp
0
-1
```

## `Tcl_WrongNumArgs`

```c
void Tcl_WrongNumArgs(Tcl_Interp *interp, int objc, Tcl_Obj *const objv[], const char *message);
```

Sets the result to the message `wrong # args: should be "..."`, with the first OBJC words of OBJV and then MESSAGE.

**Memory.** None.

**Errors.** None: the command gives `TCL_ERROR` after it.

**Versions.** Tcl 8.6, 9.0, and 9.1. OBJC is a `Tcl_Size` in Tcl 9.0 and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

static int Sub(ClientData cd, Tcl_Interp *it, int objc, Tcl_Obj *const objv[]) {
    Tcl_WrongNumArgs(it, 2, objv, "name ?value?");
    return TCL_ERROR;
}

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_CreateObjCommand(it, "store", Sub, NULL, NULL);
    Tcl_Eval(it, "store set");
    printf("%s\n", Tcl_GetStringResult(it));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
wrong # args: should be "store set name ?value?"
```

## `Tcl_GetIndexFromObj`

```c
int Tcl_GetIndexFromObj(Tcl_Interp *interp, Tcl_Obj *objPtr, const char *const *tablePtr, const char *msg, int flags, int *indexPtr);
```

Finds a word in a table of strings that ends with NULL, and gives its index. A unique prefix matches unless FLAGS has `TCL_EXACT`. The value keeps the result, so a second lookup is fast.

**Memory.** TABLEPTR must live as long as the value can keep its index: use a static table.

**Errors.** `TCL_ERROR` with the message `bad MSG "WORD": must be ...`.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

static const char *const subs[] = {"get", "set", "unset", NULL};

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    const char *words[] = {"set", "un", "s"};
    for (int i = 0; i < 3; i++) {
        int idx;
        Tcl_Obj *w = Tcl_NewStringObj(words[i], -1);
        Tcl_IncrRefCount(w);
        if (Tcl_GetIndexFromObj(it, w, subs, "subcommand", 0, &idx) == TCL_OK) printf("%s: %d\n", words[i], idx);
        else printf("%s\n", Tcl_GetStringResult(it));
        Tcl_DecrRefCount(w);
    }
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
set: 1
un: 2
s: 1
```

## `Tcl_GetCommandInfo`

```c
int Tcl_GetCommandInfo(Tcl_Interp *interp, const char *cmdName, Tcl_CmdInfo *infoPtr);
```

Fills INFOPTR with the procs and the client data of a command. A command of C made with `Tcl_CreateObjCommand` has `isNativeObjectProc` 1.

**Memory.** None.

**Errors.** 0 when there is no command of that name, else 1.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

static int Add(ClientData cd, Tcl_Interp *it, int objc, Tcl_Obj *const objv[]) {
    if (objc != 3) {
        Tcl_WrongNumArgs(it, 1, objv, "a b");
        return TCL_ERROR;
    }
    int a, b;
    if (Tcl_GetIntFromObj(it, objv[1], &a) != TCL_OK || Tcl_GetIntFromObj(it, objv[2], &b) != TCL_OK) return TCL_ERROR;
    Tcl_SetObjResult(it, Tcl_NewIntObj(a + b));
    return TCL_OK;
}

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_CmdInfo info;
    Tcl_CreateObjCommand(it, "add", Add, (ClientData)42, NULL);
    if (Tcl_GetCommandInfo(it, "add", &info)) printf("%d %ld\n", info.isNativeObjectProc, (long)info.objClientData);
    printf("%d\n", Tcl_GetCommandInfo(it, "nothing", &info));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
1 42
0
```

## `Tcl_SetErrorCode`

```c
void Tcl_SetErrorCode(Tcl_Interp *interp, ...);
```

Sets `errorCode`, and the `-errorcode` of the error, to a list of the string arguments up to a `NULL`. Call it before the command gives `TCL_ERROR`.

**Memory.** The strings are copied.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

static int Fail(ClientData cd, Tcl_Interp *it, int objc, Tcl_Obj *const objv[]) {
    Tcl_SetObjResult(it, Tcl_NewStringObj("no such row", -1));
    Tcl_SetErrorCode(it, "MYDB", "ROW", "17", (char *)NULL);
    return TCL_ERROR;
}

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_CreateObjCommand(it, "fail", Fail, NULL, NULL);
    Tcl_Eval(it, "list [catch fail msg opts] $msg [dict get $opts -errorcode]");
    printf("%s\n", Tcl_GetStringResult(it));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
1 {no such row} {MYDB ROW 17}
```

## `Tcl_SetObjErrorCode`

```c
void Tcl_SetObjErrorCode(Tcl_Interp *interp, Tcl_Obj *errorObjPtr);
```

As `Tcl_SetErrorCode`, with a list value.

**Memory.** The interpreter takes a reference to the value.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

static int Fail(ClientData cd, Tcl_Interp *it, int objc, Tcl_Obj *const objv[]) {
    Tcl_Obj *code[] = {Tcl_NewStringObj("ARITH", -1), Tcl_NewStringObj("DIVZERO", -1)};
    Tcl_SetObjResult(it, Tcl_NewStringObj("divide by zero", -1));
    Tcl_SetObjErrorCode(it, Tcl_NewListObj(2, code));
    return TCL_ERROR;
}

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_CreateObjCommand(it, "fail", Fail, NULL, NULL);
    Tcl_Eval(it, "catch fail; set errorCode");
    printf("%s\n", Tcl_GetStringResult(it));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
ARITH DIVZERO
```

## `Tcl_AddErrorInfo`

```c
void Tcl_AddErrorInfo(Tcl_Interp *interp, const char *message);
```

Appends MESSAGE to `errorInfo` of the error that is going on, as a line of context such as the place of the error.

**Memory.** The message is copied.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

static int Fail(ClientData cd, Tcl_Interp *it, int objc, Tcl_Obj *const objv[]) {
    Tcl_SetObjResult(it, Tcl_NewStringObj("bad header", -1));
    Tcl_AddErrorInfo(it, "\n    (reading the file \"data.bin\")");
    return TCL_ERROR;
}

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_CreateObjCommand(it, "fail", Fail, NULL, NULL);
    Tcl_Eval(it, "catch fail; set errorInfo");
    printf("%s\n", Tcl_GetStringResult(it));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
bad header
    (reading the file "data.bin")
    invoked from within
"fail"
```

## `Tcl_GetReturnOptions`

```c
Tcl_Obj *Tcl_GetReturnOptions(Tcl_Interp *interp, int result);
```

Gives the options dict of the last result: `-code`, `-level`, and for an error `-errorcode`, `-errorinfo`, and `-errorline`, as `catch` gives them.

**Memory.** The new value has a reference count of 0.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    int code = Tcl_Eval(it, "error boom {} {MY CODE}");
    Tcl_Obj *opts = Tcl_GetReturnOptions(it, code);
    Tcl_IncrRefCount(opts);
    Tcl_Obj *key = Tcl_NewStringObj("-errorcode", -1), *val;
    Tcl_IncrRefCount(key);
    Tcl_DictObjGet(NULL, opts, key, &val);
    printf("%d %s\n", code, Tcl_GetString(val));
    Tcl_DecrRefCount(key);
    Tcl_DecrRefCount(opts);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
1 MY CODE
```

## `Tcl_ObjPrintf`

```c
Tcl_Obj *Tcl_ObjPrintf(const char *format, ...);
```

Makes a value from a format of C `printf`. Use it for the message of an error.

**Memory.** The new value has a reference count of 0.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1. On arm64 Linux, libztcl has no variadic functions yet.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_SetObjResult(it, Tcl_ObjPrintf("expected %d items but got %s", 3, "two"));
    printf("%s\n", Tcl_GetStringResult(it));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
expected 3 items but got two
```
