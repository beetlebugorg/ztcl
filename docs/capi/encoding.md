# The Tcl C API: encodings

The strings of Tcl are UTF-8. These functions convert between UTF-8 and the bytes of another encoding, such as the bytes of a file or of the system, and give the names of the encodings. Each example is a whole program, checked on Tcl and on [libztcl](../libztcl.md) as [the index](README.md) tells.

## `Tcl_GetEncoding`

```c
Tcl_Encoding Tcl_GetEncoding(Tcl_Interp *interp, const char *name);
```

Gives the encoding of a name, such as `utf-8` or `iso8859-1`. `Tcl_GetEncodingName` gives the name of an encoding, and of the system encoding for NULL.

**Memory.** The caller owns a reference to the encoding: call `Tcl_FreeEncoding` on it. The name belongs to the encoding.

**Errors.** NULL for an unknown name, with the message in the result when INTERP is not NULL.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <stdlib.h>
#include <tcl.h>

int main(int argc, char **argv) {
    setenv("LANG", "C.UTF-8", 1);
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Encoding e = Tcl_GetEncoding(it, "iso8859-1");
    printf("%s\n", Tcl_GetEncodingName(e));
    Tcl_FreeEncoding(e);
    if (Tcl_GetEncoding(it, "bogus") == NULL) printf("%s\n", Tcl_GetStringResult(it));
    printf("%s\n", Tcl_GetEncodingName(NULL));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
iso8859-1
unknown encoding "bogus"
utf-8
```

## `Tcl_GetEncodingFromObj`

```c
int Tcl_GetEncodingFromObj(Tcl_Interp *interp, Tcl_Obj *objPtr, Tcl_Encoding *encodingPtr);
```

Gives the encoding of the name in a value, and keeps it in the value for the next call.

**Memory.** The caller owns a reference to the encoding: call `Tcl_FreeEncoding` on it. The caller keeps its reference to the value.

**Errors.** `TCL_ERROR` for an unknown name, with the message in the result.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Obj *name = Tcl_NewStringObj("utf-8", -1);
    Tcl_Encoding e;
    Tcl_IncrRefCount(name);
    if (Tcl_GetEncodingFromObj(it, name, &e) == TCL_OK) {
        printf("%s\n", Tcl_GetEncodingName(e));
        Tcl_FreeEncoding(e);
    }
    Tcl_DecrRefCount(name);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
utf-8
```

## `Tcl_ExternalToUtfDString`

```c
char *Tcl_ExternalToUtfDString(Tcl_Encoding encoding, const char *src, int srcLen, Tcl_DString *dsPtr);
```

Converts bytes of an encoding to UTF-8 in a dynamic string, and gives its text. `Tcl_UtfToExternalDString` converts UTF-8 to the bytes of an encoding. A NULL encoding is the system encoding, and a length of -1 reads to the null byte.

**Memory.** The caller frees the dynamic string with `Tcl_DStringFree`.

**Errors.** None: a character with no form in the encoding gets a fallback.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Encoding e = Tcl_GetEncoding(it, "iso8859-1");
    Tcl_DString ds;
    const char latin1[] = "caf\xe9";
    char *utf = Tcl_ExternalToUtfDString(e, latin1, 4, &ds);
    printf("%d bytes:", (int)Tcl_DStringLength(&ds));
    for (int i = 0; i < Tcl_DStringLength(&ds); i++) printf(" %02x", (unsigned char)utf[i]);
    printf("\n");
    Tcl_DStringFree(&ds);
    char *ext = Tcl_UtfToExternalDString(e, "na\xc3\xafve", -1, &ds);
    printf("%d bytes: %02x\n", (int)Tcl_DStringLength(&ds), (unsigned char)ext[2]);
    Tcl_DStringFree(&ds);
    Tcl_FreeEncoding(e);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
5 bytes: 63 61 66 c3 a9
5 bytes: ef
```

## `Tcl_UtfToExternal`

```c
int Tcl_UtfToExternal(Tcl_Interp *interp, Tcl_Encoding encoding, const char *src, int srcLen, int flags, Tcl_EncodingState *statePtr, char *dst, int dstLen, int *srcReadPtr, int *dstWrotePtr, int *dstCharsPtr);
```

Converts UTF-8 to the bytes of an encoding in a buffer of the caller, and gives the counts of bytes read and written. `Tcl_ExternalToUtf` converts the other way. Each leaves room for a null byte at the end of the buffer.

**Memory.** The caller owns the buffers.

**Errors.** `TCL_CONVERT_NOSPACE` when the buffer is full: call again with the rest. `TCL_CONVERT_UNKNOWN` and `TCL_CONVERT_SYNTAX` with the flag `TCL_ENCODING_STOPONERROR`.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Encoding e = Tcl_GetEncoding(it, "utf-8");
    char out[8];
    int read, wrote;
    int code = Tcl_UtfToExternal(it, e, "abcdefghij", 10, 0, NULL, out, sizeof out, &read, &wrote, NULL);
    printf("%d %d %d\n", code == TCL_CONVERT_NOSPACE, read, wrote);
    code = Tcl_ExternalToUtf(it, e, "xyz", 3, 0, NULL, out, sizeof out, &read, &wrote, NULL);
    printf("%d %d %d %s\n", code, read, wrote, out);
    Tcl_FreeEncoding(e);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
1 4 4
0 3 3 xyz
```

## `Tcl_GetEncodingNames`

```c
void Tcl_GetEncodingNames(Tcl_Interp *interp);
```

Puts the list of the names of the known encodings in the result, as `encoding names` does.

**Memory.** The result is in the interpreter.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <string.h>
#include <tcl.h>

#ifndef TCL_SIZE_MAX
typedef int Tcl_Size; /* Tcl 8.6 */
#endif

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_GetEncodingNames(it);
    Tcl_Obj *names = Tcl_GetObjResult(it);
    const char *want[] = {"utf-8", "iso8859-1", "ascii"};
    Tcl_Size n;
    Tcl_Obj **v;
    Tcl_ListObjGetElements(it, names, &n, &v);
    for (int i = 0; i < 3; i++) {
        int found = 0;
        for (int j = 0; j < n; j++) if (strcmp(Tcl_GetString(v[j]), want[i]) == 0) found = 1;
        printf("%s %d\n", want[i], found);
    }
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
utf-8 1
iso8859-1 1
ascii 1
```

## `Tcl_SetSystemEncoding`

```c
int Tcl_SetSystemEncoding(Tcl_Interp *interp, const char *name);
```

Sets the system encoding, the encoding of file names, of the environment, and of a new channel, as `encoding system NAME` does. NULL or an empty name sets the default.

**Memory.** The function keeps its own reference to the encoding.

**Errors.** `TCL_ERROR` for an unknown name, with the message in the result.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_SetSystemEncoding(it, "iso8859-1");
    printf("%s\n", Tcl_GetEncodingName(NULL));
    Tcl_Eval(it, "encoding system");
    printf("%s\n", Tcl_GetStringResult(it));
    if (Tcl_SetSystemEncoding(it, "bogus") == TCL_ERROR) printf("%s\n", Tcl_GetStringResult(it));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
iso8859-1
iso8859-1
unknown encoding "bogus"
```

## `Tcl_GetEncodingNameFromEnvironment`

```c
const char *Tcl_GetEncodingNameFromEnvironment(Tcl_DString *bufPtr);
```

Gives the name of the encoding of the locale of the process, from `LC_ALL`, `LC_CTYPE`, and `LANG`.

**Memory.** The name is in the dynamic string: call `Tcl_DStringFree` on it.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <stdlib.h>
#include <tcl.h>

int main(int argc, char **argv) {
    setenv("LANG", "C.UTF-8", 1);
    unsetenv("LC_ALL");
    unsetenv("LC_CTYPE");
    Tcl_FindExecutable(argv[0]);
    Tcl_DString ds;
    printf("%s\n", Tcl_GetEncodingNameFromEnvironment(&ds));
    Tcl_DStringFree(&ds);
    return 0;
}
```

Output:

```text
utf-8
```
