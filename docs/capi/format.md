# The Tcl C API: numbers and formats

These functions read numbers and booleans from C strings and values, give the bytes of a byte array, and build text: appends, the formats of the command `format`, `concat`, and ranges of characters. Each example is a whole program, checked on Tcl and on [libztcl](../libztcl.md) as [the index](README.md) tells.

## `Tcl_GetInt`

```c
int Tcl_GetInt(Tcl_Interp *interp, const char *src, int *intPtr);
```

Reads an integer of a C string, in any form of Tcl such as `0x1F`. `Tcl_GetDouble` reads a floating-point number, and `Tcl_GetBoolean` a boolean such as `yes`, `off`, or `1`.

**Memory.** The function keeps nothing.

**Errors.** `TCL_ERROR` with the message in the result when INTERP is not NULL.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    int i, b;
    double d;
    Tcl_GetInt(it, "0x1F", &i);
    Tcl_GetDouble(it, "2.5e3", &d);
    Tcl_GetBoolean(it, "off", &b);
    printf("%d %g %d\n", i, d, b);
    if (Tcl_GetInt(it, "12abc", &i) == TCL_ERROR) printf("%s\n", Tcl_GetStringResult(it));
    if (Tcl_GetDouble(it, "x", &d) == TCL_ERROR) printf("%s\n", Tcl_GetStringResult(it));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
31 2500 0
expected integer but got "12abc"
expected floating-point number but got "x"
```

## `Tcl_GetLongFromObj`

```c
int Tcl_GetLongFromObj(Tcl_Interp *interp, Tcl_Obj *objPtr, long *longPtr);
```

Reads the value as a `long`, and keeps the integer form in the value. White space around the number is allowed.

**Memory.** The caller keeps its reference to the value.

**Errors.** `TCL_ERROR` when the value is not an integer or does not fit a `long`.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Obj *o = Tcl_NewStringObj("  -42 ", -1);
    long l;
    Tcl_IncrRefCount(o);
    if (Tcl_GetLongFromObj(it, o, &l) == TCL_OK) printf("%ld\n", l);
    Tcl_SetStringObj(o, "99999999999999999999", -1);
    if (Tcl_GetLongFromObj(it, o, &l) == TCL_ERROR) printf("%s\n", Tcl_GetStringResult(it));
    Tcl_DecrRefCount(o);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
-42
integer value too large to represent
```

## `Tcl_GetByteArrayFromObj`

```c
unsigned char *Tcl_GetByteArrayFromObj(Tcl_Obj *objPtr, Tcl_Size *numBytesPtr);
```

Gives the bytes of a value as a byte array, and their count. `Tcl_NewByteArrayObj` makes such a value from bytes. A script reads it with `binary`.

**Memory.** The bytes belong to the value, until it changes.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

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
    unsigned char raw[] = {0x00, 0xff, 0x41};
    Tcl_Obj *o = Tcl_NewByteArrayObj(raw, 3);
    Tcl_Size n;
    Tcl_IncrRefCount(o);
    unsigned char *p = Tcl_GetByteArrayFromObj(o, &n);
    printf("%d %02x %02x %02x\n", (int)n, p[0], p[1], p[2]);
    Tcl_SetVar2Ex(it, "b", NULL, o, 0);
    Tcl_Eval(it, "binary encode hex $b");
    printf("%s\n", Tcl_GetStringResult(it));
    Tcl_DecrRefCount(o);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
3 00 ff 41
00ff41
```

## `Tcl_AppendStringsToObj`

```c
void Tcl_AppendStringsToObj(Tcl_Obj *objPtr, ...);
```

Appends each C string of the arguments, to a NULL, to an unshared value. `Tcl_AppendPrintfToObj` appends the text of a C format and its arguments.

**Memory.** The value must not be shared.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Obj *o = Tcl_NewStringObj("a", -1);
    Tcl_IncrRefCount(o);
    Tcl_AppendStringsToObj(o, "b", "c", "-", (char *)NULL);
    Tcl_AppendPrintfToObj(o, "%d/%s", 7, "x");
    printf("%s\n", Tcl_GetString(o));
    Tcl_DecrRefCount(o);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
abc-7/x
```

## `Tcl_AppendFormatToObj`

```c
int Tcl_AppendFormatToObj(Tcl_Interp *interp, Tcl_Obj *objPtr, const char *format, Tcl_Size objc, Tcl_Obj *const objv[]);
```

Appends the text of a format of the command `format`, with the values of OBJV, to an unshared value.

**Memory.** The value must not be shared. The function does not keep OBJV.

**Errors.** `TCL_ERROR` with the message in the result, as `format` gives.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Obj *o = Tcl_NewStringObj("n=", -1);
    Tcl_Obj *args[2] = {Tcl_NewIntObj(255), Tcl_NewStringObj("hi", -1)};
    Tcl_IncrRefCount(o);
    if (Tcl_AppendFormatToObj(it, o, "%04x %5s|", 2, args) == TCL_OK) printf("%s\n", Tcl_GetString(o));
    if (Tcl_AppendFormatToObj(it, o, "%d", 1, &args[1]) == TCL_ERROR) printf("%s\n", Tcl_GetStringResult(it));
    Tcl_DecrRefCount(o);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
n=00ff    hi|
expected integer but got "hi"
```

## `Tcl_Format`

```c
Tcl_Obj *Tcl_Format(Tcl_Interp *interp, const char *format, Tcl_Size objc, Tcl_Obj *const objv[]);
```

Gives a new value with the text of a format of the command `format` and the values of OBJV.

**Memory.** The new value has no reference: `Tcl_IncrRefCount` it to keep it.

**Errors.** NULL with the message in the result.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Obj *args[2] = {Tcl_NewDoubleObj(3.14159), Tcl_NewIntObj(42)};
    Tcl_Obj *r = Tcl_Format(it, "%.2f and %d", 2, args);
    if (r != NULL) {
        Tcl_IncrRefCount(r);
        printf("%s\n", Tcl_GetString(r));
        Tcl_DecrRefCount(r);
    } else printf("%s\n", Tcl_GetStringResult(it));
    if (Tcl_Format(it, "%s %s", 1, args) == NULL) printf("%s\n", Tcl_GetStringResult(it));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
3.14 and 42
not enough arguments for all format specifiers
```

## `Tcl_ConcatObj`

```c
Tcl_Obj *Tcl_ConcatObj(Tcl_Size objc, Tcl_Obj *const objv[]);
```

Joins values as the command `concat` does: it trims each value and puts one space between the values that are not empty. `Tcl_Concat` does the same with C strings and gives a string that the caller frees with `Tcl_Free`.

**Memory.** The new value has no reference.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Obj *parts[3] = {Tcl_NewStringObj(" a b ", -1), Tcl_NewStringObj("", -1), Tcl_NewStringObj("{c d}", -1)};
    Tcl_Obj *r = Tcl_ConcatObj(3, parts);
    Tcl_IncrRefCount(r);
    printf("[%s]\n", Tcl_GetString(r));
    Tcl_DecrRefCount(r);
    const char *argv2[] = {"x ", " y", "z"};
    char *s = Tcl_Concat(3, argv2);
    printf("[%s]\n", s);
    Tcl_Free(s);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
[a b {c d}]
[x y z]
```

## `Tcl_GetRange`

```c
Tcl_Obj *Tcl_GetRange(Tcl_Obj *objPtr, Tcl_Size first, Tcl_Size last);
```

Gives a new value with the characters FIRST to LAST of a value, by character and not by byte. `Tcl_GetCharLength` gives the count of characters, and `Tcl_GetUniChar` the character at an index.

**Memory.** The new value has no reference.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Obj *o = Tcl_NewStringObj("h\xc3\xa9llo w\xc3\xb6rld", -1);
    Tcl_IncrRefCount(o);
    Tcl_Obj *r = Tcl_GetRange(o, 1, 4);
    Tcl_IncrRefCount(r);
    printf("%s %d\n", Tcl_GetString(r), (int)Tcl_GetCharLength(o));
    printf("%04X\n", Tcl_GetUniChar(o, 7));
    Tcl_DecrRefCount(r);
    Tcl_DecrRefCount(o);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
éllo 11
00F6
```
