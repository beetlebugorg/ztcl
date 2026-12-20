# The Tcl C API: interpreters and results

The functions that make an interpreter, run scripts in it, and read and set its result. Each example is a whole program. `tools/docs/capi-check.tcl` builds it with the headers of Tcl 8.6, runs it on the `libtcl8.6` of Tcl and on [libztcl](../libztcl.md), and checks that each output is the output on this page.

## `Tcl_FindExecutable`

```c
void Tcl_FindExecutable(const char *argv0);
```

Starts the library: the encodings, the notifier, and the name of the program for `info nameofexecutable`. A program calls it once, with `argv[0]`, before any other function of Tcl.

**Memory.** No memory to free. ARGV0 is copied.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Eval(it, "expr {[string length [info nameofexecutable]] > 0}");
    printf("%s\n", Tcl_GetStringResult(it));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
1
```

## `Tcl_CreateInterp`

```c
Tcl_Interp *Tcl_CreateInterp(void);
```

Makes an interpreter with the built-in commands. It does not read `init.tcl`: `Tcl_Init` does that.

**Memory.** The caller owns the interpreter and frees it with `Tcl_DeleteInterp`.

**Errors.** None: it gives an interpreter or stops the program when there is no memory.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Eval(it, "expr {6 * 7}");
    printf("%s\n", Tcl_GetStringResult(it));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
42
```

## `Tcl_DeleteInterp`

```c
void Tcl_DeleteInterp(Tcl_Interp *interp);
```

Deletes an interpreter: its commands, its variables, and its channels. Within a `Tcl_Preserve` and `Tcl_Release` pair the memory stays, and `Tcl_InterpDeleted` gives 1 until the release.

**Memory.** The interpreter is freed at the call, or at the last `Tcl_Release`.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Preserve(it);
    Tcl_DeleteInterp(it);
    printf("deleted: %d\n", Tcl_InterpDeleted(it));
    Tcl_Release(it);
    return 0;
}
```

Output:

```text
deleted: 1
```

## `Tcl_Eval`

```c
int Tcl_Eval(Tcl_Interp *interp, const char *script);
```

Runs a script and gives its code: `TCL_OK` (0), `TCL_ERROR` (1), `TCL_RETURN`, `TCL_BREAK`, or `TCL_CONTINUE`. The result, or the message of an error, is the result of the interpreter.

**Memory.** SCRIPT is read during the call and not kept.

**Errors.** An error gives `TCL_ERROR` with the message as the result, and sets `errorInfo` and `errorCode`.

**Versions.** Tcl 8.6, 9.0, and 9.1. In Tcl 9.0 and 9.1, `Tcl_Eval` is a macro of `Tcl_EvalEx` with the length -1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    int code = Tcl_Eval(it, "set x 5; incr x");
    printf("%d %s\n", code, Tcl_GetStringResult(it));
    code = Tcl_Eval(it, "error oops");
    printf("%d %s\n", code, Tcl_GetStringResult(it));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
0 6
1 oops
```

## `Tcl_EvalEx`

```c
int Tcl_EvalEx(Tcl_Interp *interp, const char *script, Tcl_Size numBytes, int flags);
```

Runs the first NUMBYTES bytes of SCRIPT, or all of it up to the zero byte when NUMBYTES is -1. The flag `TCL_EVAL_GLOBAL` runs it at the global level, and `TCL_EVAL_DIRECT` runs it with no bytecode.

**Memory.** SCRIPT is not kept.

**Errors.** As `Tcl_Eval`.

**Versions.** Tcl 8.6, 9.0, and 9.1. `Tcl_Size` is `int` in Tcl 8.6 and `ptrdiff_t` in 9.0 and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    const char *script = "list a b; this part is not read";
    int code = Tcl_EvalEx(it, script, 8, TCL_EVAL_GLOBAL);
    printf("%d %s\n", code, Tcl_GetStringResult(it));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
0 a b
```

## `Tcl_EvalObjEx`

```c
int Tcl_EvalObjEx(Tcl_Interp *interp, Tcl_Obj *objPtr, int flags);
```

Runs the script in a value. The value keeps its bytecode, so a script that runs often is compiled once. The flags are those of `Tcl_EvalEx`.

**Memory.** A value with a reference count of 0 is freed at the end of the call. Hold a reference with `Tcl_IncrRefCount` to use it again.

**Errors.** As `Tcl_Eval`.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Obj *script = Tcl_NewStringObj("string toupper hello", -1);
    Tcl_IncrRefCount(script);
    int code = Tcl_EvalObjEx(it, script, 0);
    printf("%d %s\n", code, Tcl_GetStringResult(it));
    Tcl_DecrRefCount(script);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
0 HELLO
```

## `Tcl_GetStringResult`

```c
const char *Tcl_GetStringResult(Tcl_Interp *interp);
```

Gives the result of the interpreter as a string.

**Memory.** The interpreter owns the string. It is valid until the next change of the result.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Eval(it, "format %05.1f 3.14159");
    printf("%s\n", Tcl_GetStringResult(it));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
003.1
```

## `Tcl_GetObjResult`

```c
Tcl_Obj *Tcl_GetObjResult(Tcl_Interp *interp);
```

Gives the result of the interpreter as a value, with its type: a list stays a list.

**Memory.** The interpreter holds the reference. Call `Tcl_IncrRefCount` to keep the value past the next change of the result.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Eval(it, "list 1 2 3");
    Tcl_Obj *r = Tcl_GetObjResult(it);
    int n;
    Tcl_ListObjLength(it, r, &n);
    printf("%d items: %s\n", (int)n, Tcl_GetString(r));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
3 items: 1 2 3
```

## `Tcl_SetObjResult`

```c
void Tcl_SetObjResult(Tcl_Interp *interp, Tcl_Obj *resultObjPtr);
```

Sets the result of the interpreter, as a command does before it returns `TCL_OK`.

**Memory.** The interpreter takes a reference to the value. A new value needs no `Tcl_IncrRefCount`.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_SetObjResult(it, Tcl_NewIntObj(42));
    printf("%s\n", Tcl_GetStringResult(it));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
42
```

## `Tcl_ResetResult`

```c
void Tcl_ResetResult(Tcl_Interp *interp);
```

Sets the result to the empty string and clears the state of an error: `errorCode` and the error flags.

**Memory.** The old result loses its reference.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Eval(it, "error oops");
    Tcl_ResetResult(it);
    printf("[%s]\n", Tcl_GetStringResult(it));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
[]
```

## `Tcl_SetResult`

```c
void Tcl_SetResult(Tcl_Interp *interp, char *result, Tcl_FreeProc *freeProc);
```

Sets the result from a C string. FREEPROC says who owns it: `TCL_STATIC` for a string that lives on, `TCL_VOLATILE` for a string that the interpreter must copy, and `TCL_DYNAMIC` for a string of `Tcl_Alloc` that the interpreter frees.

**Memory.** With `TCL_DYNAMIC`, the interpreter frees the string.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_SetResult(it, "static text", TCL_STATIC);
    printf("%s\n", Tcl_GetStringResult(it));
    char *buf = Tcl_Alloc(6);
    snprintf(buf, 6, "heap!");
    Tcl_SetResult(it, buf, TCL_DYNAMIC);
    printf("%s\n", Tcl_GetStringResult(it));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
static text
heap!
```

## `Tcl_AppendResult`

```c
void Tcl_AppendResult(Tcl_Interp *interp, ...);
```

Appends each string argument to the result, up to a `NULL`.

**Memory.** The strings are copied.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1. On arm64 Linux, libztcl has no variadic functions yet ([libztcl](../libztcl.md#what-is-different)).

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_AppendResult(it, "a", "b", "c", (char *)NULL);
    Tcl_AppendResult(it, "-d", (char *)NULL);
    printf("%s\n", Tcl_GetStringResult(it));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
abc-d
```
