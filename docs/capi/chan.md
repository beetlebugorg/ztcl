# The Tcl C API: channels

A channel is a stream of Tcl: a file, a socket, a pipe, or a standard stream. It reads and writes characters in its encoding and with its translation of line ends, or bytes in the mode `binary`. These functions open, read, write, and close channels from C. The examples write a file in the current folder and delete it. Each example is a whole program, checked on Tcl and on [libztcl](../libztcl.md) as [the index](README.md) tells.

## `Tcl_OpenFileChannel`

```c
Tcl_Channel Tcl_OpenFileChannel(Tcl_Interp *interp, const char *fileName, const char *modeString, int permissions);
```

Opens a file, with the modes of `open`: `r`, `w`, `a`, `r+`, or the list of the POSIX flags such as `{WRONLY CREAT TRUNC}`. PERMISSIONS sets the mode bits of a new file.

**Memory.** The caller owns the channel and closes it with `Tcl_Close`. The channel is not in the table of the interpreter: `Tcl_RegisterChannel` puts it there for scripts.

**Errors.** NULL, with the message in INTERP when INTERP is not NULL.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Channel w = Tcl_OpenFileChannel(it, "capi-example.txt", "w", 0644);
    Tcl_WriteChars(w, "one\ntwo\nthree\n", -1);
    Tcl_Close(it, w);
    Tcl_Channel r = Tcl_OpenFileChannel(it, "capi-example.txt", "r", 0);
    printf("%s\n", r != NULL ? "opened" : "failed");
    Tcl_Close(it, r);
    if (Tcl_OpenFileChannel(it, "no/such/dir/x", "r", 0) == NULL) printf("%s\n", Tcl_GetStringResult(it));
    Tcl_Eval(it, "file delete capi-example.txt");
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
opened
couldn't open "no/such/dir/x": no such file or directory
```

## `Tcl_WriteChars`

```c
Tcl_Size Tcl_WriteChars(Tcl_Channel chan, const char *src, Tcl_Size srcLen);
```

Writes SRCLEN bytes of UTF-8, or all of them up to the zero byte with -1, in the encoding of the channel, and gives the count of bytes that it wrote. `Tcl_WriteObj` writes the string of a value.

**Memory.** The bytes are copied into the buffer of the channel.

**Errors.** -1 on an error; `Tcl_GetErrno` gives the code.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Channel w = Tcl_OpenFileChannel(it, "capi-example.txt", "w", 0644);
    Tcl_SetChannelOption(it, w, "-encoding", "utf-8");
    int n = Tcl_WriteChars(w, "caf\xc3\xa9\n", -1);
    Tcl_Close(it, w);
    Tcl_Eval(it, "file size capi-example.txt");
    printf("%d %s\n", (int)n, Tcl_GetStringResult(it));
    Tcl_Eval(it, "file delete capi-example.txt");
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
6 6
```

## `Tcl_WriteObj`

```c
Tcl_Size Tcl_WriteObj(Tcl_Channel chan, Tcl_Obj *objPtr);
```

Writes the string of a value, as `Tcl_WriteChars` does.

**Memory.** The value keeps its count.

**Errors.** -1 on an error.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Channel w = Tcl_OpenFileChannel(it, "capi-example.txt", "w", 0644);
    Tcl_Obj *v = Tcl_NewListObj(0, NULL);
    Tcl_IncrRefCount(v);
    Tcl_ListObjAppendElement(it, v, Tcl_NewStringObj("a b", -1));
    Tcl_ListObjAppendElement(it, v, Tcl_NewIntObj(7));
    Tcl_WriteObj(w, v);
    Tcl_DecrRefCount(v);
    Tcl_Close(it, w);
    Tcl_Eval(it, "set f [open capi-example.txt]; set s [read $f]; close $f; set s");
    printf("%s\n", Tcl_GetStringResult(it));
    Tcl_Eval(it, "file delete capi-example.txt");
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
{a b} 7
```

## `Tcl_GetsObj`

```c
Tcl_Size Tcl_GetsObj(Tcl_Channel chan, Tcl_Obj *objPtr);
```

Reads one line, with no line end, and appends it to a value that is not shared. It gives the count of characters, or -1 at the end of the channel or on an error.

**Memory.** The value must not be shared.

**Errors.** -1, and `Tcl_Eof` gives 1 at the end.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Channel w = Tcl_OpenFileChannel(it, "capi-example.txt", "w", 0644);
    Tcl_WriteChars(w, "one\ntwo\nthree\n", -1);
    Tcl_Close(it, w);
    Tcl_Channel r = Tcl_OpenFileChannel(it, "capi-example.txt", "r", 0);
    Tcl_Obj *line = Tcl_NewObj();
    Tcl_IncrRefCount(line);
    while (Tcl_GetsObj(r, line) >= 0) {
        printf("[%s]\n", Tcl_GetString(line));
        Tcl_SetObjLength(line, 0);
    }
    printf("eof %d\n", Tcl_Eof(r));
    Tcl_DecrRefCount(line);
    Tcl_Close(it, r);
    Tcl_Eval(it, "file delete capi-example.txt");
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
[one]
[two]
[three]
eof 1
```

## `Tcl_ReadChars`

```c
Tcl_Size Tcl_ReadChars(Tcl_Channel chan, Tcl_Obj *objPtr, Tcl_Size charsToRead, int appendFlag);
```

Reads up to CHARSTOREAD characters, or to the end with -1, into a value that is not shared. With APPENDFLAG 0 it replaces the string of the value; with 1 it appends.

**Memory.** The value must not be shared.

**Errors.** -1 on an error.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Channel w = Tcl_OpenFileChannel(it, "capi-example.txt", "w", 0644);
    Tcl_WriteChars(w, "one\ntwo\nthree\n", -1);
    Tcl_Close(it, w);
    Tcl_Channel r = Tcl_OpenFileChannel(it, "capi-example.txt", "r", 0);
    Tcl_Obj *v = Tcl_NewObj();
    Tcl_IncrRefCount(v);
    Tcl_ReadChars(r, v, 5, 0);
    printf("[%s]\n", Tcl_GetString(v));
    int n = Tcl_ReadChars(r, v, -1, 1);
    printf("%d more, %d in all\n", (int)n, (int)Tcl_GetCharLength(v));
    Tcl_DecrRefCount(v);
    Tcl_Close(it, r);
    Tcl_Eval(it, "file delete capi-example.txt");
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
[one
t]
9 more, 14 in all
```

## `Tcl_Close`

```c
int Tcl_Close(Tcl_Interp *interp, Tcl_Channel chan);
```

Flushes and closes a channel that the caller owns. A channel of `Tcl_RegisterChannel` closes with `Tcl_UnregisterChannel` instead.

**Memory.** The channel is gone after the call.

**Errors.** `TCL_ERROR` when the flush or the close fails, with the message in INTERP.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Channel w = Tcl_OpenFileChannel(it, "capi-example.txt", "w", 0644);
    Tcl_WriteChars(w, "kept\n", -1);
    printf("%d\n", Tcl_Close(it, w));
    Tcl_Eval(it, "file size capi-example.txt");
    printf("%s\n", Tcl_GetStringResult(it));
    Tcl_Eval(it, "file delete capi-example.txt");
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
0
5
```

## `Tcl_RegisterChannel`

```c
void Tcl_RegisterChannel(Tcl_Interp *interp, Tcl_Channel chan);
```

Puts a channel in the table of an interpreter, so a script can use it by name. `Tcl_GetChannelName` gives the name.

**Memory.** The interpreter holds a reference: `close` in the script, or `Tcl_UnregisterChannel`, closes it.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Channel w = Tcl_OpenFileChannel(it, "capi-example.txt", "w", 0644);
    Tcl_WriteChars(w, "one\ntwo\nthree\n", -1);
    Tcl_Close(it, w);
    Tcl_Channel r = Tcl_OpenFileChannel(it, "capi-example.txt", "r", 0);
    Tcl_RegisterChannel(it, r);
    Tcl_SetVar(it, "ch", Tcl_GetChannelName(r), 0);
    Tcl_Eval(it, "gets $ch line; close $ch; set line");
    printf("%s\n", Tcl_GetStringResult(it));
    Tcl_Eval(it, "file delete capi-example.txt");
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
one
```

## `Tcl_GetChannel`

```c
Tcl_Channel Tcl_GetChannel(Tcl_Interp *interp, const char *chanName, int *modePtr);
```

Finds a channel of the interpreter by its name. MODEPTR, if not NULL, gets `TCL_READABLE` and `TCL_WRITABLE`.

**Memory.** The interpreter owns the channel.

**Errors.** NULL with the message in INTERP when there is no channel of that name.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    int mode;
    Tcl_Channel out = Tcl_GetChannel(it, "stdout", &mode);
    printf("writable: %d\n", out != NULL && (mode & TCL_WRITABLE) != 0);
    if (Tcl_GetChannel(it, "file99", NULL) == NULL) printf("%s\n", Tcl_GetStringResult(it));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
writable: 1
can not find channel named "file99"
```

## `Tcl_SetChannelOption`

```c
int Tcl_SetChannelOption(Tcl_Interp *interp, Tcl_Channel chan, const char *optionName, const char *newValue);
```

Sets an option of `fconfigure`, such as `-translation`, `-encoding`, or `-buffering`. `Tcl_GetChannelOption` reads one.

**Memory.** None.

**Errors.** `TCL_ERROR` for a bad option or value.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Channel w = Tcl_OpenFileChannel(it, "capi-example.txt", "w", 0644);
    Tcl_SetChannelOption(it, w, "-translation", "crlf");
    Tcl_WriteChars(w, "a\nb\n", -1);
    Tcl_DString ds;
    Tcl_DStringInit(&ds);
    Tcl_GetChannelOption(it, w, "-translation", &ds);
    printf("%s\n", Tcl_DStringValue(&ds));
    Tcl_DStringFree(&ds);
    Tcl_Close(it, w);
    Tcl_Eval(it, "file size capi-example.txt");
    printf("%s\n", Tcl_GetStringResult(it));
    int code = Tcl_SetChannelOption(it, Tcl_GetStdChannel(TCL_STDOUT), "-buffering", "some");
    printf("%d %s\n", code, Tcl_GetStringResult(it));
    Tcl_Eval(it, "file delete capi-example.txt");
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
crlf
6
1 bad value for -buffering: must be one of full, line, or none
```

## `Tcl_Seek`

```c
Tcl_WideInt Tcl_Seek(Tcl_Channel chan, Tcl_WideInt offset, int seekMode);
```

Moves the place of a channel: SEEKMODE is `SEEK_SET`, `SEEK_CUR`, or `SEEK_END`. It gives the new place in bytes. `Tcl_Tell` gives the place.

**Memory.** None.

**Errors.** -1 for a channel that cannot seek, such as a pipe.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Channel w = Tcl_OpenFileChannel(it, "capi-example.txt", "w", 0644);
    Tcl_WriteChars(w, "one\ntwo\nthree\n", -1);
    Tcl_Close(it, w);
    Tcl_Channel r = Tcl_OpenFileChannel(it, "capi-example.txt", "r", 0);
    printf("%lld\n", (long long)Tcl_Seek(r, -6, SEEK_END));
    Tcl_Obj *line = Tcl_NewObj();
    Tcl_IncrRefCount(line);
    Tcl_GetsObj(r, line);
    printf("%s %lld\n", Tcl_GetString(line), (long long)Tcl_Tell(r));
    Tcl_DecrRefCount(line);
    Tcl_Close(it, r);
    Tcl_Eval(it, "file delete capi-example.txt");
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
8
three 14
```
