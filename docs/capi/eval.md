# The Tcl C API: evaluation and expressions

These functions run scripts and compute expressions: a command from its words, a file, and an expression with its value as a `Tcl_Obj`, a number, or a boolean. Each example is a whole program, checked on Tcl and on [libztcl](../libztcl.md) as [the index](README.md) tells.

## `Tcl_EvalObjv`

```c
int Tcl_EvalObjv(Tcl_Interp *interp, int objc, Tcl_Obj *const objv[], int flags);
```

Runs one command whose words are the values of OBJV, with no substitution in them. `TCL_EVAL_GLOBAL` runs it at the global level.

**Memory.** The caller keeps its references to the words. The result is in the interpreter.

**Errors.** `TCL_ERROR` with the message in the result, as for a script.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Obj *words[3] = {Tcl_NewStringObj("string", -1), Tcl_NewStringObj("toupper", -1), Tcl_NewStringObj("a [b] $c", -1)};
    for (int i = 0; i < 3; i++) Tcl_IncrRefCount(words[i]);
    if (Tcl_EvalObjv(it, 3, words, 0) == TCL_OK) printf("%s\n", Tcl_GetStringResult(it));
    for (int i = 0; i < 3; i++) Tcl_DecrRefCount(words[i]);
    Tcl_Obj *bad = Tcl_NewStringObj("nosuch", -1);
    Tcl_IncrRefCount(bad);
    if (Tcl_EvalObjv(it, 1, &bad, 0) == TCL_ERROR) printf("%s\n", Tcl_GetStringResult(it));
    Tcl_DecrRefCount(bad);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
A [B] $C
invalid command name "nosuch"
```

## `Tcl_EvalFile`

```c
int Tcl_EvalFile(Tcl_Interp *interp, const char *fileName);
```

Reads a file and runs it as a script, as `source` does, and gives the result of its last command.

**Memory.** The result is in the interpreter.

**Errors.** `TCL_ERROR` when the file cannot be read, or when the script fails.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    FILE *f = fopen("capi-evalfile.tcl", "w");
    fputs("set x 6\nexpr {$x * 7}\n", f);
    fclose(f);
    if (Tcl_EvalFile(it, "capi-evalfile.tcl") == TCL_OK) printf("%s\n", Tcl_GetStringResult(it));
    remove("capi-evalfile.tcl");
    if (Tcl_EvalFile(it, "capi-none.tcl") == TCL_ERROR) printf("%s\n", Tcl_GetStringResult(it));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
42
couldn't read file "capi-none.tcl": no such file or directory
```

## `Tcl_ExprObj`

```c
int Tcl_ExprObj(Tcl_Interp *interp, Tcl_Obj *objPtr, Tcl_Obj **resultPtrPtr);
```

Computes an expression and puts its value in `*resultPtrPtr`.

**Memory.** The value comes with a reference that the caller owns: call `Tcl_DecrRefCount` on it. The caller keeps its reference to the expression.

**Errors.** `TCL_ERROR` with the message in the result, and no value.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Obj *e = Tcl_NewStringObj("[llength {a b c}] * 2.5", -1), *r;
    Tcl_IncrRefCount(e);
    if (Tcl_ExprObj(it, e, &r) == TCL_OK) {
        printf("%s\n", Tcl_GetString(r));
        Tcl_DecrRefCount(r);
    }
    Tcl_DecrRefCount(e);
    e = Tcl_NewStringObj("1 +", -1);
    Tcl_IncrRefCount(e);
    if (Tcl_ExprObj(it, e, &r) == TCL_ERROR) printf("%s\n", Tcl_GetStringResult(it));
    Tcl_DecrRefCount(e);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
7.5
missing operand at _@_
in expression "1 +_@_"
```

## `Tcl_ExprLongObj`

```c
int Tcl_ExprLongObj(Tcl_Interp *interp, Tcl_Obj *objPtr, long *ptr);
```

Computes an expression and gives its value as a `long`. `Tcl_ExprDoubleObj` gives a `double`, and `Tcl_ExprBooleanObj` gives 0 or 1.

**Memory.** The caller keeps its reference to the expression.

**Errors.** `TCL_ERROR` when the value is not a number, or not a boolean for `Tcl_ExprBooleanObj`.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    long l; double d; int b;
    Tcl_Obj *e = Tcl_NewStringObj("7 / 2", -1);
    Tcl_IncrRefCount(e);
    Tcl_ExprLongObj(it, e, &l);
    Tcl_ExprDoubleObj(it, e, &d);
    Tcl_ExprBooleanObj(it, e, &b);
    printf("%ld %g %d\n", l, d, b);
    Tcl_DecrRefCount(e);
    e = Tcl_NewStringObj("\"abc\"", -1);
    Tcl_IncrRefCount(e);
    if (Tcl_ExprLongObj(it, e, &l) == TCL_ERROR) printf("%s\n", Tcl_GetStringResult(it));
    Tcl_DecrRefCount(e);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
3 3 1
expected number but got "abc"
```

## `Tcl_ExprLong`

```c
int Tcl_ExprLong(Tcl_Interp *interp, const char *expr, long *ptr);
```

Computes an expression of a C string and gives its value as a `long`. `Tcl_ExprDouble` and `Tcl_ExprBoolean` give a `double` and 0 or 1.

**Memory.** The interpreter does not keep the string.

**Errors.** `TCL_ERROR` with the message in the result.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    long l; double d; int b;
    Tcl_ExprLong(it, "1 << 10", &l);
    Tcl_ExprDouble(it, "sqrt(2)", &d);
    Tcl_ExprBoolean(it, "\"yes\"", &b);
    printf("%ld %.4f %d\n", l, d, b);
    if (Tcl_ExprBoolean(it, "\"maybe\"", &b) == TCL_ERROR) printf("%s\n", Tcl_GetStringResult(it));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
1024 1.4142 1
expected boolean value but got "maybe"
```

## `Tcl_ExprString`

```c
int Tcl_ExprString(Tcl_Interp *interp, const char *expr);
```

Computes an expression and puts its value in the result of the interpreter.

**Memory.** The result is in the interpreter.

**Errors.** `TCL_ERROR` with the message in the result.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_ExprString(it, "abs(-9) + 1");
    printf("%s\n", Tcl_GetStringResult(it));
    Tcl_ExprString(it, "\"a\" eq \"a\"");
    printf("%s\n", Tcl_GetStringResult(it));
    if (Tcl_ExprString(it, "1 / 0") == TCL_ERROR) printf("%s\n", Tcl_GetStringResult(it));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
10
1
divide by zero
```

## `Tcl_CommandComplete`

```c
int Tcl_CommandComplete(const char *cmd);
```

Gives 1 when the text is whole commands, with each brace, quote, and bracket closed, and 0 when a command needs more text. A shell uses it to ask for another line.

**Memory.** The function keeps nothing.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    const char *s[] = {"puts hi", "if {1} {", "set a \"b", "set a {x}\\", "list [a"};
    for (int i = 0; i < 5; i++) printf("%d ", Tcl_CommandComplete(s[i]));
    printf("\n");
    return 0;
}
```

Output:

```text
1 0 0 1 0 
```

## `Tcl_AllowExceptions`

```c
void Tcl_AllowExceptions(Tcl_Interp *interp);
```

Lets the next eval at the top level give `TCL_BREAK`, `TCL_CONTINUE`, or `TCL_RETURN` as its code. With no call, a break at the top level is an error. The flag ends after that eval.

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
    int code = Tcl_Eval(it, "break");
    printf("%d %s\n", code, Tcl_GetStringResult(it));
    Tcl_AllowExceptions(it);
    code = Tcl_Eval(it, "break");
    printf("%d %s\n", code, Tcl_GetStringResult(it));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
1 invoked "break" outside of a loop
3 
```
