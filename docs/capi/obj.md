# The Tcl C API: values

A value of Tcl is a `Tcl_Obj`: a string, an internal form such as an integer or a list, and a reference count. A value with a count above 1 is shared, and a function must not change it: change a copy from `Tcl_DuplicateObj`. Each example is a whole program, checked on Tcl and on [libztcl](../libztcl.md) as [the index](README.md) tells.

## `Tcl_NewStringObj`

```c
Tcl_Obj *Tcl_NewStringObj(const char *bytes, Tcl_Size length);
```

Makes a value from LENGTH bytes of UTF-8, or from all the bytes up to the zero byte when LENGTH is -1.

**Memory.** The new value has a reference count of 0. The bytes are copied.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Obj *v = Tcl_NewStringObj("hello, world", 5);
    Tcl_IncrRefCount(v);
    printf("%s\n", Tcl_GetString(v));
    Tcl_DecrRefCount(v);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
hello
```

## `Tcl_GetString`

```c
char *Tcl_GetString(Tcl_Obj *objPtr);
```

Gives the string of a value, and makes it from the internal form first when the value has no string.

**Memory.** The value owns the string. It is valid while the value lives and is not changed. Do not write to it.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Obj *v = Tcl_NewIntObj(-17);
    Tcl_IncrRefCount(v);
    printf("%s\n", Tcl_GetString(v));
    Tcl_DecrRefCount(v);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
-17
```

## `Tcl_GetStringFromObj`

```c
char *Tcl_GetStringFromObj(Tcl_Obj *objPtr, Tcl_Size *lengthPtr);
```

As `Tcl_GetString`, and puts the count of bytes in LENGTHPTR. The string can hold a zero byte, which UTF-8 of Tcl writes as two bytes.

**Memory.** As `Tcl_GetString`.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1. In Tcl 9.0 and 9.1, LENGTHPTR is a `Tcl_Size *`; in 8.6 an `int *`.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

#ifndef TCL_SIZE_MAX
typedef int Tcl_Size; /* Tcl 8.6 */
#endif

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Obj *v = Tcl_NewStringObj("caf\xc3\xa9", -1);
    Tcl_IncrRefCount(v);
    Tcl_Size n;
    Tcl_GetStringFromObj(v, &n);
    printf("%d bytes, %d characters\n", (int)n, (int)Tcl_GetCharLength(v));
    Tcl_DecrRefCount(v);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
5 bytes, 4 characters
```

## `Tcl_IncrRefCount`

```c
void Tcl_IncrRefCount(Tcl_Obj *objPtr);
```

Adds one to the reference count of a value. Hold a reference to each value that the code keeps.

**Memory.** Each `Tcl_IncrRefCount` needs a `Tcl_DecrRefCount`.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1. It is a macro.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Obj *v = Tcl_NewStringObj("x", -1);
    Tcl_IncrRefCount(v);
    printf("shared: %d\n", Tcl_IsShared(v));
    Tcl_IncrRefCount(v);
    printf("shared: %d\n", Tcl_IsShared(v));
    Tcl_DecrRefCount(v);
    Tcl_DecrRefCount(v);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
shared: 0
shared: 1
```

## `Tcl_DecrRefCount`

```c
void Tcl_DecrRefCount(Tcl_Obj *objPtr);
```

Takes one from the reference count of a value, and frees the value at 0.

**Memory.** After the last `Tcl_DecrRefCount`, the value is gone.

**Errors.** A count that goes below 0 is a bug of the caller.

**Versions.** Tcl 8.6, 9.0, and 9.1. It is a macro.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Obj *list = Tcl_NewListObj(0, NULL);
    Tcl_IncrRefCount(list);
    Tcl_Obj *item = Tcl_NewStringObj("kept", -1);
    Tcl_ListObjAppendElement(it, list, item);
    Tcl_DecrRefCount(list);
    printf("the list and its item are freed\n");
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
the list and its item are freed
```

## `Tcl_IsShared`

```c
int Tcl_IsShared(Tcl_Obj *objPtr);
```

Gives 1 when the reference count of a value is above 1. A shared value must not change. In libztcl the count holds only the references of C code: a value that a variable of the script also holds is not shared.

**Memory.** None.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1. It is a macro.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Obj *v = Tcl_NewStringObj("1 2 3", -1);
    Tcl_IncrRefCount(v);
    printf("shared: %d\n", Tcl_IsShared(v));
    Tcl_IncrRefCount(v);
    printf("shared: %d\n", Tcl_IsShared(v));
    Tcl_DecrRefCount(v);
    Tcl_DecrRefCount(v);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
shared: 0
shared: 1
```

## `Tcl_DuplicateObj`

```c
Tcl_Obj *Tcl_DuplicateObj(Tcl_Obj *objPtr);
```

Makes a copy of a value that is not shared, with the same string and internal form. Change the copy, not a shared value.

**Memory.** The copy has a reference count of 0.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Obj *a = Tcl_NewStringObj("abc", -1);
    Tcl_IncrRefCount(a);
    Tcl_Obj *b = Tcl_DuplicateObj(a);
    Tcl_IncrRefCount(b);
    Tcl_AppendToObj(b, "def", -1);
    printf("%s %s\n", Tcl_GetString(a), Tcl_GetString(b));
    Tcl_DecrRefCount(a);
    Tcl_DecrRefCount(b);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
abc abcdef
```

## `Tcl_NewIntObj`

```c
Tcl_Obj *Tcl_NewIntObj(int intValue);
```

Makes an integer value.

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
    Tcl_SetObjResult(it, Tcl_NewIntObj(1 << 20));
    printf("%s\n", Tcl_GetStringResult(it));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
1048576
```

## `Tcl_GetIntFromObj`

```c
int Tcl_GetIntFromObj(Tcl_Interp *interp, Tcl_Obj *objPtr, int *intPtr);
```

Reads an integer from a value: decimal, `0x` hex, `0o` octal, `0b` binary, with white space around it. A value out of the range of `int` is an error.

**Memory.** None.

**Errors.** `TCL_ERROR` with a message in INTERP, when INTERP is not NULL.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    int n;
    Tcl_Obj *v = Tcl_NewStringObj(" 0x1f ", -1);
    Tcl_IncrRefCount(v);
    int code = Tcl_GetIntFromObj(it, v, &n);
    printf("%d %d\n", code, n);
    Tcl_SetStringObj(v, "12abc", -1);
    code = Tcl_GetIntFromObj(it, v, &n);
    printf("%d %s\n", code, Tcl_GetStringResult(it));
    Tcl_DecrRefCount(v);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
0 31
1 expected integer but got "12abc"
```

## `Tcl_NewWideIntObj`

```c
Tcl_Obj *Tcl_NewWideIntObj(Tcl_WideInt wideValue);
```

Makes an integer value of 64 bits.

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
    Tcl_SetObjResult(it, Tcl_NewWideIntObj((Tcl_WideInt)1 << 40));
    printf("%s\n", Tcl_GetStringResult(it));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
1099511627776
```

## `Tcl_GetWideIntFromObj`

```c
int Tcl_GetWideIntFromObj(Tcl_Interp *interp, Tcl_Obj *objPtr, Tcl_WideInt *widePtr);
```

Reads an integer of 64 bits from a value.

**Memory.** None.

**Errors.** `TCL_ERROR` with a message in INTERP, when INTERP is not NULL.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_WideInt w;
    Tcl_Eval(it, "expr {2**40 + 1}");
    Tcl_GetWideIntFromObj(it, Tcl_GetObjResult(it), &w);
    printf("%lld\n", (long long)w);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
1099511627777
```

## `Tcl_NewDoubleObj`

```c
Tcl_Obj *Tcl_NewDoubleObj(double doubleValue);
```

Makes a value of a double. Its string is the shortest that reads back as the same double.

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
    Tcl_SetObjResult(it, Tcl_NewDoubleObj(0.1 + 0.2));
    printf("%s\n", Tcl_GetStringResult(it));
    Tcl_SetObjResult(it, Tcl_NewDoubleObj(2.0));
    printf("%s\n", Tcl_GetStringResult(it));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
0.30000000000000004
2.0
```

## `Tcl_GetDoubleFromObj`

```c
int Tcl_GetDoubleFromObj(Tcl_Interp *interp, Tcl_Obj *objPtr, double *doublePtr);
```

Reads a double from a value. An integer is a double too.

**Memory.** None.

**Errors.** `TCL_ERROR` with a message in INTERP, when INTERP is not NULL.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    double d;
    Tcl_Obj *v = Tcl_NewStringObj("1e-3", -1);
    Tcl_IncrRefCount(v);
    Tcl_GetDoubleFromObj(it, v, &d);
    printf("%g\n", d);
    Tcl_SetStringObj(v, "pi", -1);
    int code = Tcl_GetDoubleFromObj(it, v, &d);
    printf("%d %s\n", code, Tcl_GetStringResult(it));
    Tcl_DecrRefCount(v);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
0.001
1 expected floating-point number but got "pi"
```

## `Tcl_NewBooleanObj`

```c
Tcl_Obj *Tcl_NewBooleanObj(int boolValue);
```

Makes the value 0 or 1: 0 for 0, else 1.

**Memory.** The new value has a reference count of 0.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1. In Tcl 9.0 and 9.1 it is a macro.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_SetObjResult(it, Tcl_NewBooleanObj(7));
    printf("%s\n", Tcl_GetStringResult(it));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
1
```

## `Tcl_GetBooleanFromObj`

```c
int Tcl_GetBooleanFromObj(Tcl_Interp *interp, Tcl_Obj *objPtr, int *intPtr);
```

Reads a boolean: a number, where 0 is false, or `true`, `false`, `yes`, `no`, `on`, or `off` in any case, or a prefix of one of them.

**Memory.** None.

**Errors.** `TCL_ERROR` with a message in INTERP, when INTERP is not NULL.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    const char *words[] = {"yes", "Off", "0.0", "maybe"};
    for (int i = 0; i < 4; i++) {
        int b;
        Tcl_Obj *v = Tcl_NewStringObj(words[i], -1);
        Tcl_IncrRefCount(v);
        if (Tcl_GetBooleanFromObj(it, v, &b) == TCL_OK) printf("%s: %d\n", words[i], b);
        else printf("%s: %s\n", words[i], Tcl_GetStringResult(it));
        Tcl_DecrRefCount(v);
    }
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
yes: 1
Off: 0
0.0: 0
maybe: expected boolean value but got "maybe"
```

## `Tcl_SetStringObj`

```c
void Tcl_SetStringObj(Tcl_Obj *objPtr, const char *bytes, Tcl_Size length);
```

Sets the string of a value that is not shared, and drops its internal form.

**Memory.** The bytes are copied.

**Errors.** A shared value is a panic.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Obj *v = Tcl_NewIntObj(5);
    Tcl_IncrRefCount(v);
    Tcl_SetStringObj(v, "five", -1);
    printf("%s\n", Tcl_GetString(v));
    Tcl_DecrRefCount(v);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
five
```

## `Tcl_AppendToObj`

```c
void Tcl_AppendToObj(Tcl_Obj *objPtr, const char *bytes, Tcl_Size length);
```

Appends LENGTH bytes, or all the bytes up to the zero byte with -1, to a value that is not shared.

**Memory.** The bytes are copied.

**Errors.** A shared value is a panic.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Obj *v = Tcl_NewObj();
    Tcl_IncrRefCount(v);
    for (int i = 0; i < 3; i++) Tcl_AppendToObj(v, "ab", 1);
    printf("%s\n", Tcl_GetString(v));
    Tcl_DecrRefCount(v);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
aaa
```

## `Tcl_AppendObjToObj`

```c
void Tcl_AppendObjToObj(Tcl_Obj *objPtr, Tcl_Obj *appendObjPtr);
```

Appends the string of APPENDOBJPTR to a value that is not shared.

**Memory.** APPENDOBJPTR keeps its count.

**Errors.** A shared value is a panic.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Obj *v = Tcl_NewStringObj("n=", -1);
    Tcl_IncrRefCount(v);
    Tcl_Obj *n = Tcl_NewIntObj(3);
    Tcl_IncrRefCount(n);
    Tcl_AppendObjToObj(v, n);
    printf("%s\n", Tcl_GetString(v));
    Tcl_DecrRefCount(n);
    Tcl_DecrRefCount(v);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
n=3
```

## `Tcl_GetCharLength`

```c
Tcl_Size Tcl_GetCharLength(Tcl_Obj *objPtr);
```

Gives the count of characters of a value, not of bytes.

**Memory.** None.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1. It gives an `int` in Tcl 8.6.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Obj *v = Tcl_NewStringObj("\xe2\x82\xac" "10", -1);
    Tcl_IncrRefCount(v);
    printf("%d\n", (int)Tcl_GetCharLength(v));
    Tcl_DecrRefCount(v);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
3
```

## `Tcl_NewObj`

```c
Tcl_Obj *Tcl_NewObj(void);
```

Makes an empty value.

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
    Tcl_Obj *v = Tcl_NewObj();
    Tcl_IncrRefCount(v);
    printf("[%s] %d\n", Tcl_GetString(v), (int)Tcl_GetCharLength(v));
    Tcl_DecrRefCount(v);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
[] 0
```
