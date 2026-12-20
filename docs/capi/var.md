# The Tcl C API: variables

These functions read and write the variables of an interpreter: a scalar, an element of an array (NAME1 and NAME2), or a variable of a namespace with its full name. By default a name is in the current procedure; `TCL_GLOBAL_ONLY` reads it at the global level. `TCL_LEAVE_ERR_MSG` puts the message of a failure in the result. Each example is a whole program, checked on Tcl and on [libztcl](../libztcl.md) as [the index](README.md) tells.

## `Tcl_SetVar2Ex`

```c
Tcl_Obj *Tcl_SetVar2Ex(Tcl_Interp *interp, const char *name1, const char *name2, Tcl_Obj *newValuePtr, int flags);
```

Sets a variable, or the element NAME2 of the array NAME1 when NAME2 is not NULL, and gives the new value. `TCL_APPEND_VALUE` appends, and `TCL_LIST_ELEMENT` appends as a list element.

**Memory.** The variable takes a reference to the value. The result belongs to the variable.

**Errors.** NULL on a failure, such as a write to an element of a scalar.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_SetVar2Ex(it, "n", NULL, Tcl_NewIntObj(1), 0);
    Tcl_SetVar2Ex(it, "cfg", "port", Tcl_NewIntObj(8080), 0);
    Tcl_SetVar2Ex(it, "l", NULL, Tcl_NewStringObj("a b", -1), TCL_APPEND_VALUE | TCL_LIST_ELEMENT);
    Tcl_SetVar2Ex(it, "l", NULL, Tcl_NewStringObj("c", -1), TCL_APPEND_VALUE | TCL_LIST_ELEMENT);
    Tcl_Eval(it, "list $n $cfg(port) [llength $l]");
    printf("%s\n", Tcl_GetStringResult(it));
    if (Tcl_SetVar2Ex(it, "n", "x", Tcl_NewIntObj(2), TCL_LEAVE_ERR_MSG) == NULL) printf("%s\n", Tcl_GetStringResult(it));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
1 8080 2
can't set "n(x)": variable isn't array
```

## `Tcl_GetVar2Ex`

```c
Tcl_Obj *Tcl_GetVar2Ex(Tcl_Interp *interp, const char *name1, const char *name2, int flags);
```

Gives the value of a variable or of an element of an array.

**Memory.** The variable owns the value. Call `Tcl_IncrRefCount` to keep it past the next change of the variable.

**Errors.** NULL when there is no such variable.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Eval(it, "set list {a b c}");
    Tcl_Obj *v = Tcl_GetVar2Ex(it, "list", NULL, 0);
    printf("%s\n", Tcl_GetString(v));
    if (Tcl_GetVar2Ex(it, "none", NULL, TCL_LEAVE_ERR_MSG) == NULL) printf("%s\n", Tcl_GetStringResult(it));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
a b c
can't read "none": no such variable
```

## `Tcl_SetVar`

```c
const char *Tcl_SetVar(Tcl_Interp *interp, const char *varName, const char *newValue, int flags);
```

Sets a variable from a C string, and gives the new value as a string. VARNAME can name an element as `a(key)`.

**Memory.** The string is copied. The result belongs to the variable.

**Errors.** NULL on a failure.

**Versions.** Tcl 8.6, 9.0, and 9.1. In Tcl 9.0 and 9.1 it is a macro of `Tcl_SetVar2`.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_SetVar(it, "greeting", "hi", 0);
    Tcl_SetVar(it, "greeting", " there", TCL_APPEND_VALUE);
    Tcl_SetVar(it, "a(x)", "1", 0);
    printf("%s %s\n", Tcl_GetVar(it, "greeting", 0), Tcl_GetVar(it, "a(x)", 0));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
hi there 1
```

## `Tcl_GetVar`

```c
const char *Tcl_GetVar(Tcl_Interp *interp, const char *varName, int flags);
```

Gives the value of a variable as a string.

**Memory.** The variable owns the string.

**Errors.** NULL when there is no such variable.

**Versions.** Tcl 8.6, 9.0, and 9.1. In Tcl 9.0 and 9.1 it is a macro of `Tcl_GetVar2`.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Eval(it, "namespace eval cfg {variable mode fast}");
    printf("%s\n", Tcl_GetVar(it, "cfg::mode", 0));
    printf("%s\n", Tcl_GetVar(it, "missing", 0) == NULL ? "NULL" : "?");
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
fast
NULL
```

## `Tcl_UnsetVar`

```c
int Tcl_UnsetVar(Tcl_Interp *interp, const char *varName, int flags);
```

Removes a variable or an element of an array.

**Memory.** None.

**Errors.** `TCL_ERROR` when there is no such variable.

**Versions.** Tcl 8.6, 9.0, and 9.1. In Tcl 9.0 and 9.1 it is a macro of `Tcl_UnsetVar2`.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_SetVar(it, "x", "1", 0);
    printf("%d\n", Tcl_UnsetVar(it, "x", 0));
    printf("%d\n", Tcl_UnsetVar(it, "x", TCL_LEAVE_ERR_MSG));
    printf("%s\n", Tcl_GetStringResult(it));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
0
1
can't unset "x": no such variable
```

## `Tcl_ObjSetVar2`

```c
Tcl_Obj *Tcl_ObjSetVar2(Tcl_Interp *interp, Tcl_Obj *part1Ptr, Tcl_Obj *part2Ptr, Tcl_Obj *newValuePtr, int flags);
```

As `Tcl_SetVar2Ex`, with the names as values.

**Memory.** As `Tcl_SetVar2Ex`. The names keep their counts.

**Errors.** NULL on a failure.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Obj *name = Tcl_NewStringObj("total", -1);
    Tcl_IncrRefCount(name);
    Tcl_ObjSetVar2(it, name, NULL, Tcl_NewIntObj(10), 0);
    Tcl_ObjSetVar2(it, name, NULL, Tcl_NewIntObj(5), TCL_APPEND_VALUE);
    printf("%s\n", Tcl_GetString(Tcl_ObjGetVar2(it, name, NULL, 0)));
    Tcl_DecrRefCount(name);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
105
```

## `Tcl_ObjGetVar2`

```c
Tcl_Obj *Tcl_ObjGetVar2(Tcl_Interp *interp, Tcl_Obj *part1Ptr, Tcl_Obj *part2Ptr, int flags);
```

As `Tcl_GetVar2Ex`, with the names as values.

**Memory.** As `Tcl_GetVar2Ex`.

**Errors.** NULL when there is no such variable.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Eval(it, "array set color {sky blue grass green}");
    Tcl_Obj *a = Tcl_NewStringObj("color", -1), *k = Tcl_NewStringObj("grass", -1);
    Tcl_IncrRefCount(a);
    Tcl_IncrRefCount(k);
    printf("%s\n", Tcl_GetString(Tcl_ObjGetVar2(it, a, k, 0)));
    Tcl_DecrRefCount(a);
    Tcl_DecrRefCount(k);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
green
```

## `Tcl_LinkVar`

```c
int Tcl_LinkVar(Tcl_Interp *interp, const char *varName, char *addr, int type);
```

Ties a Tcl variable to a C variable: a read of the Tcl variable gives the value at ADDR, and a write sets it. TYPE is `TCL_LINK_INT`, `TCL_LINK_DOUBLE`, `TCL_LINK_BOOLEAN`, `TCL_LINK_STRING`, `TCL_LINK_WIDE_INT`, or another type, with `TCL_LINK_READ_ONLY` for a variable that a script cannot write. After C changes the value, `Tcl_UpdateLinkedVar` runs the traces of the variable.

**Memory.** ADDR must live until `Tcl_UnlinkVar`.

**Errors.** `TCL_ERROR` for a bad type. A write of a bad value from a script is an error of the script.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

static int count = 5;

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_LinkVar(it, "count", (char *)&count, TCL_LINK_INT);
    Tcl_Eval(it, "incr count 10");
    printf("%d\n", count);
    count = 99;
    Tcl_Eval(it, "set count");
    printf("%s\n", Tcl_GetStringResult(it));
    Tcl_Eval(it, "set count abc");
    printf("%s\n", Tcl_GetStringResult(it));
    Tcl_UnlinkVar(it, "count");
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
15
99
can't set "count": variable must have integer value
```
