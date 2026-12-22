# The Tcl C API: variable traces and upvar

A variable trace runs a C procedure when a script reads, writes, or unsets a variable. `Tcl_UpVar2` makes a local name for a variable of another frame. Each example is a whole program, checked on Tcl and on [libztcl](../libztcl.md) as [the index](README.md) tells.

## `Tcl_TraceVar2`

```c
int Tcl_TraceVar2(Tcl_Interp *interp, const char *part1, const char *part2, int flags, Tcl_VarTraceProc *proc, ClientData clientData);
```

Adds a trace to the variable PART1, or to the element PART2 of the array PART1. FLAGS has one or more of `TCL_TRACE_READS`, `TCL_TRACE_WRITES`, `TCL_TRACE_UNSETS`, and `TCL_TRACE_ARRAY`, with `TCL_GLOBAL_ONLY` or `TCL_NAMESPACE_ONLY`. PROC gets the names and the flags of the access. It returns NULL to let the access go on, or a message to make the access fail. `Tcl_TraceVar` is the same with no PART2.

**Memory.** The message of PROC must live after it returns: a static string, or a string with `TCL_TRACE_RESULT_DYNAMIC` in the flags. The trace stays until `Tcl_UntraceVar2` or until the variable is unset.

**Errors.** `TCL_ERROR` when PART1 names an element of a variable that is not an array, with a message in the result.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <string.h>
#include <tcl.h>

static char *watch(ClientData cd, Tcl_Interp *it, const char *n1, const char *n2, int flags) {
    const char *what = (flags & TCL_TRACE_READS) ? "read" : (flags & TCL_TRACE_WRITES) ? "write" : "unset";
    printf("%s %s %s\n", what, n1, n2 ? n2 : "-");
    if ((flags & TCL_TRACE_WRITES) && n2 == NULL && strcmp(Tcl_GetVar2(it, n1, NULL, 0), "bad") == 0) {
        return "no bad values";
    }
    return NULL;
}

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_TraceVar2(it, "x", NULL, TCL_TRACE_READS | TCL_TRACE_WRITES | TCL_TRACE_UNSETS, watch, NULL);
    Tcl_TraceVar2(it, "a", "k", TCL_TRACE_WRITES, watch, NULL);
    Tcl_Eval(it, "set x 1; set y $x; set a(k) 2; set a(j) 3");
    int code = Tcl_Eval(it, "set x bad");
    printf("%d %s\n", code, Tcl_GetStringResult(it));
    Tcl_Eval(it, "unset x");
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
write x -
read x -
write a k
write x -
1 can't set "x": no bad values
unset x -
```

## `Tcl_UntraceVar2`

```c
void Tcl_UntraceVar2(Tcl_Interp *interp, const char *part1, const char *part2, int flags, Tcl_VarTraceProc *proc, ClientData clientData);
```

Takes away the trace of the variable that has the same FLAGS, PROC, and CLIENTDATA. `Tcl_VarTraceInfo2` gives the client data of the traces of a variable with PROC, one at a time: with NULL for the previous client data it gives the first, and NULL after the last. `Tcl_UntraceVar` and `Tcl_VarTraceInfo` are the same with no PART2.

**Memory.** No memory. The caller frees CLIENTDATA after the trace goes.

**Errors.** No error. A trace that does not exist is not an error.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

static char *watch(ClientData cd, Tcl_Interp *it, const char *n1, const char *n2, int flags) {
    printf("trace %s\n", (const char *)cd);
    return NULL;
}

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_TraceVar2(it, "v", NULL, TCL_TRACE_WRITES, watch, "one");
    Tcl_TraceVar2(it, "v", NULL, TCL_TRACE_WRITES, watch, "two");
    int n = 0;
    ClientData cd = NULL;
    while ((cd = Tcl_VarTraceInfo2(it, "v", NULL, 0, watch, cd)) != NULL) n++;
    printf("traces %d\n", n);
    Tcl_Eval(it, "set v 1");
    Tcl_UntraceVar2(it, "v", NULL, TCL_TRACE_WRITES, watch, "one");
    Tcl_Eval(it, "set v 2");
    Tcl_UntraceVar2(it, "v", NULL, TCL_TRACE_WRITES, watch, "two");
    Tcl_Eval(it, "set v 3");
    printf("%s\n", Tcl_GetVar(it, "v", 0));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
traces 2
trace two
trace one
trace two
3
```

## `Tcl_UpVar2`

```c
int Tcl_UpVar2(Tcl_Interp *interp, const char *frameName, const char *part1, const char *part2, const char *localName, int flags);
```

Makes LOCALNAME in the current frame a link to the variable PART1, or to the element PART2 of the array PART1, in the frame FRAMENAME, as the `upvar` command does. FRAMENAME is a level such as `1` or `#0`. A C command has no frame of its own, so `0` is the frame of the proc that calls it and `1` is the caller of that proc. FLAGS is 0 or `TCL_GLOBAL_ONLY` or `TCL_NAMESPACE_ONLY` for LOCALNAME. `Tcl_UpVar` takes one name, which may be `a(k)`.

**Memory.** No memory.

**Errors.** `TCL_ERROR` for a bad level, with a message in the result.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

static int Bump(ClientData cd, Tcl_Interp *it, int objc, Tcl_Obj *const objv[]) {
    if (Tcl_UpVar2(it, "0", Tcl_GetString(objv[1]), NULL, "v", 0) != TCL_OK) return TCL_ERROR;
    return Tcl_Eval(it, "incr v");
}

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_CreateObjCommand(it, "bump", Bump, NULL, NULL);
    Tcl_Eval(it, "proc p {} {set n 5; bump n; bump n; return $n}");
    Tcl_Eval(it, "p");
    printf("%s\n", Tcl_GetStringResult(it));
    Tcl_Eval(it, "set g 10; bump g");
    printf("%s\n", Tcl_GetVar(it, "g", 0));
    int code = Tcl_UpVar2(it, "9", "g", NULL, "h", 0);
    printf("%d %s\n", code, Tcl_GetStringResult(it));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
7
11
1 bad level "9"
```
