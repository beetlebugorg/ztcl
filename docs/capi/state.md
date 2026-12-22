# The Tcl C API: saved state and return options

These functions keep the result and the error state of an interpreter across another eval, set the options of a return, and move a result to another interpreter. Each example is a whole program, checked on Tcl and on [libztcl](../libztcl.md) as [the index](README.md) tells.

## `Tcl_SaveInterpState`

```c
Tcl_InterpState Tcl_SaveInterpState(Tcl_Interp *interp, int status);
```

Saves the result, the return options, and the error info of the interpreter, with STATUS, the code to give back. The interpreter can then run other scripts. `Tcl_RestoreInterpState` puts the saved state back and returns the saved STATUS. `Tcl_DiscardInterpState` frees a state that is not restored.

**Memory.** The caller owns the state. `Tcl_RestoreInterpState` and `Tcl_DiscardInterpState` each free it, and only one of them may run.

**Errors.** No error.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    int code = Tcl_Eval(it, "error boom {} {APP BOOM}");
    Tcl_InterpState st = Tcl_SaveInterpState(it, code);
    Tcl_Eval(it, "set cleanup done");
    printf("between: %s\n", Tcl_GetStringResult(it));
    code = Tcl_RestoreInterpState(it, st);
    printf("%d %s %s\n", code, Tcl_GetStringResult(it), Tcl_GetVar(it, "errorCode", TCL_GLOBAL_ONLY));
    Tcl_Eval(it, "set keep 1");
    st = Tcl_SaveInterpState(it, TCL_OK);
    Tcl_Eval(it, "set other 2");
    Tcl_DiscardInterpState(st);
    printf("%s\n", Tcl_GetStringResult(it));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
between: done
1 boom APP BOOM
2
```

## `Tcl_SetReturnOptions`

```c
int Tcl_SetReturnOptions(Tcl_Interp *interp, Tcl_Obj *options);
```

Sets the return options of the interpreter from the dict OPTIONS, as the options of the `return` command do: `-code`, `-level`, `-errorcode`, `-errorinfo`, and others. It returns the code that a command gives to make the same return: `TCL_RETURN` with the default `-level 1`, and the `-code` with `-level 0`.

**Memory.** The function takes a reference to OPTIONS when its count is 0 and frees it.

**Errors.** `TCL_ERROR` for a bad option value, with a message in the result.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

static int Fail(ClientData cd, Tcl_Interp *it, int objc, Tcl_Obj *const objv[]) {
    Tcl_SetObjResult(it, Tcl_NewStringObj("not found", -1));
    return Tcl_SetReturnOptions(it, Tcl_NewStringObj("-code error -errorcode {APP NOTFOUND}", -1));
}

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_CreateObjCommand(it, "fail", Fail, NULL, NULL);
    Tcl_Eval(it, "proc lookup {} {fail; return found}");
    Tcl_Eval(it, "list [catch lookup msg opts] $msg [dict get $opts -errorcode]");
    printf("%s\n", Tcl_GetStringResult(it));
    int code = Tcl_SetReturnOptions(it, Tcl_NewStringObj("-code bogus", -1));
    printf("%d %s\n", code, Tcl_GetStringResult(it));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
1 {not found} {APP NOTFOUND}
1 bad completion code "bogus": must be ok, error, return, break, continue, or an integer
```

## `Tcl_GetErrorLine`

```c
int Tcl_GetErrorLine(Tcl_Interp *interp);
```

Gives the line of the script where the last error happened, the `-errorline` of the return options. `Tcl_SetErrorLine` sets it.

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
    Tcl_Eval(it, "set a 1\nset b 2\nerror late");
    printf("%d\n", Tcl_GetErrorLine(it));
    Tcl_SetErrorLine(it, 42);
    printf("%d\n", Tcl_GetErrorLine(it));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
3
42
```

## `Tcl_TransferResult`

```c
void Tcl_TransferResult(Tcl_Interp *sourceInterp, int code, Tcl_Interp *targetInterp);
```

Moves the result of SOURCEINTERP to TARGETINTERP and resets the result of SOURCEINTERP. When CODE is `TCL_ERROR`, it moves the error info and the error code as well.

**Memory.** No memory.

**Errors.** No error.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *a = Tcl_CreateInterp();
    Tcl_Interp *b = Tcl_CreateInterp();
    int code = Tcl_Eval(a, "error moved {} {APP MOVED}");
    Tcl_TransferResult(a, code, b);
    printf("[%s]\n", Tcl_GetStringResult(a));
    Tcl_Obj *opts = Tcl_GetReturnOptions(b, code), *ec;
    Tcl_IncrRefCount(opts);
    Tcl_DictObjGet(NULL, opts, Tcl_NewStringObj("-errorcode", -1), &ec);
    printf("%s %s\n", Tcl_GetStringResult(b), Tcl_GetString(ec));
    Tcl_DecrRefCount(opts);
    Tcl_DeleteInterp(a);
    Tcl_DeleteInterp(b);
    return 0;
}
```

Output:

```text
[]
moved APP MOVED
```
