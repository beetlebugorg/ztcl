# The Tcl C API: dynamic strings and string utilities

A `Tcl_DString` is a string that grows: it starts in a small buffer of its own and moves to the heap when it gets long. The other functions here split and join lists in strings and match patterns. Each example is a whole program, checked on Tcl and on [libztcl](../libztcl.md) as [the index](README.md) tells.

## `Tcl_DStringInit`

```c
void Tcl_DStringInit(Tcl_DString *dsPtr);
```

Makes a dynamic string empty. Call it before any other function on the string.

**Memory.** `Tcl_DStringFree` frees the memory of a long string.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_DString ds;
    Tcl_DStringInit(&ds);
    printf("[%s] %d\n", Tcl_DStringValue(&ds), (int)Tcl_DStringLength(&ds));
    Tcl_DStringFree(&ds);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
[] 0
```

## `Tcl_DStringAppend`

```c
char *Tcl_DStringAppend(Tcl_DString *dsPtr, const char *bytes, Tcl_Size length);
```

Appends LENGTH bytes, or all of them up to the zero byte with -1, and gives the new value. `Tcl_DStringValue` and `Tcl_DStringLength` read the string.

**Memory.** The bytes are copied.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_DString ds;
    Tcl_DStringInit(&ds);
    for (int i = 0; i < 100; i++) Tcl_DStringAppend(&ds, "ab", -1);
    Tcl_DStringAppend(&ds, "xyz", 1);
    printf("%d %s\n", (int)Tcl_DStringLength(&ds), Tcl_DStringValue(&ds) + 196);
    Tcl_DStringFree(&ds);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
201 ababx
```

## `Tcl_DStringAppendElement`

```c
char *Tcl_DStringAppendElement(Tcl_DString *dsPtr, const char *element);
```

Appends a string as a list element: with a space before it when the string is not empty, and with the braces or backslashes that the element needs.

**Memory.** The bytes are copied.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_DString ds;
    Tcl_DStringInit(&ds);
    Tcl_DStringAppendElement(&ds, "plain");
    Tcl_DStringAppendElement(&ds, "two words");
    Tcl_DStringAppendElement(&ds, "");
    Tcl_DStringAppendElement(&ds, "{");
    printf("%s\n", Tcl_DStringValue(&ds));
    Tcl_DStringFree(&ds);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
plain {two words} {} \{
```

## `Tcl_DStringResult`

```c
void Tcl_DStringResult(Tcl_Interp *interp, Tcl_DString *dsPtr);
```

Moves the string to the result of the interpreter and makes the dynamic string empty.

**Memory.** The interpreter takes the memory.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_DString ds;
    Tcl_DStringInit(&ds);
    Tcl_DStringAppend(&ds, "moved", -1);
    Tcl_DStringResult(it, &ds);
    printf("%s [%s]\n", Tcl_GetStringResult(it), Tcl_DStringValue(&ds));
    Tcl_DStringFree(&ds);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
moved []
```

## `Tcl_DStringSetLength`

```c
void Tcl_DStringSetLength(Tcl_DString *dsPtr, Tcl_Size length);
```

Cuts the string to LENGTH bytes, or makes room for LENGTH bytes. New bytes are not set.

**Memory.** None.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_DString ds;
    Tcl_DStringInit(&ds);
    Tcl_DStringAppend(&ds, "truncate", -1);
    Tcl_DStringSetLength(&ds, 5);
    printf("%s\n", Tcl_DStringValue(&ds));
    Tcl_DStringFree(&ds);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
trunc
```

## `Tcl_SplitList`

```c
int Tcl_SplitList(Tcl_Interp *interp, const char *listStr, Tcl_Size *argcPtr, const char ***argvPtr);
```

Splits a string as a list into an array of C strings.

**Memory.** The array and its strings are one block of memory: free it with one `Tcl_Free`.

**Errors.** `TCL_ERROR` when the string is not a list, with the message in INTERP.

**Versions.** Tcl 8.6, 9.0, and 9.1. ARGCPTR is an `int *` in Tcl 8.6.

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
    Tcl_Size count;
    const char **items;
    Tcl_SplitList(it, "a {b c} \\{d", &count, &items);
    for (Tcl_Size i = 0; i < count; i++) printf("%d: %s\n", (int)i, items[i]);
    Tcl_Free((char *)items);
    int code = Tcl_SplitList(it, "{open", &count, &items);
    printf("%d %s\n", code, Tcl_GetStringResult(it));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
0: a
1: b c
2: {d
1 unmatched open brace in list
```

## `Tcl_Merge`

```c
char *Tcl_Merge(Tcl_Size argc, const char *const *argv);
```

Joins an array of C strings into a list, with the quoting that each element needs.

**Memory.** Free the result with `Tcl_Free`.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    const char *items[] = {"x", "y z", "$v", ""};
    char *list = Tcl_Merge(4, items);
    printf("%s\n", list);
    Tcl_Free(list);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
x {y z} {$v} {}
```

## `Tcl_StringMatch`

```c
int Tcl_StringMatch(const char *str, const char *pattern);
```

Gives 1 when STR matches the glob PATTERN of `string match`: `*`, `?`, `[chars]`, and `\\` before a special character. `Tcl_StringCaseMatch` with the flag `TCL_MATCH_NOCASE` ignores the case.

**Memory.** None.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    printf("%d %d %d\n", Tcl_StringMatch("report.txt", "*.txt"), Tcl_StringMatch("a1", "a[0-9]"), Tcl_StringMatch("ABC", "a*"));
    printf("%d\n", Tcl_StringCaseMatch("ABC", "a*", TCL_MATCH_NOCASE));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
1 1 0
1
```

## `Tcl_UtfToUniChar`

```c
Tcl_Size Tcl_UtfToUniChar(const char *src, Tcl_UniChar *chPtr);
```

Reads one character of UTF-8 at SRC, puts it in CHPTR, and gives the count of bytes that it read. `Tcl_NumUtfChars` counts the characters of a string.

**Memory.** None.

**Errors.** A byte that is not UTF-8 is read as one character of that byte.

**Versions.** Tcl 8.6, 9.0, and 9.1. In Tcl 8.6, `Tcl_UniChar` has 16 bits, and a character past U+FFFF needs two calls. In 9.0 and 9.1, it has 32 bits.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    const char *s = "a\xc3\xa9\xe2\x82\xac";
    while (*s) {
        Tcl_UniChar ch;
        int n = Tcl_UtfToUniChar(s, &ch);
        printf("U+%04X in %d bytes\n", (unsigned)ch, n);
        s += n;
    }
    printf("%d characters\n", (int)Tcl_NumUtfChars("a\xc3\xa9\xe2\x82\xac", -1));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
U+0061 in 1 bytes
U+00E9 in 2 bytes
U+20AC in 3 bytes
3 characters
```
