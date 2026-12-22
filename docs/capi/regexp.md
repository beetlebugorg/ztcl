# The Tcl C API: regular expressions

These functions compile a regular expression of Tcl, match it against a string or a value, and give the ranges of the match and of its groups. Each example is a whole program, checked on Tcl and on [libztcl](../libztcl.md) as [the index](README.md) tells.

## `Tcl_RegExpMatch`

```c
int Tcl_RegExpMatch(Tcl_Interp *interp, const char *text, const char *pattern);
```

Tells whether the string TEXT matches the expression PATTERN: 1 for a match and 0 for none. `Tcl_RegExpMatchObj` takes two values in place of the strings.

**Memory.** No memory. The interpreter keeps a cache of the compiled expressions.

**Errors.** -1 for a bad expression, with a message in the result.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    printf("%d\n", Tcl_RegExpMatch(it, "abc123", "[0-9]+$"));
    printf("%d\n", Tcl_RegExpMatch(it, "abc", "^b"));
    Tcl_Obj *t = Tcl_NewStringObj("hello", -1), *p = Tcl_NewStringObj("l{2}", -1);
    Tcl_IncrRefCount(t);
    Tcl_IncrRefCount(p);
    printf("%d\n", Tcl_RegExpMatchObj(it, t, p));
    Tcl_DecrRefCount(t);
    Tcl_DecrRefCount(p);
    int r = Tcl_RegExpMatch(it, "x", "a(");
    printf("%d %s\n", r, Tcl_GetStringResult(it));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
1
0
1
-1 couldn't compile regular expression pattern: parentheses () not balanced
```

## `Tcl_RegExpCompile`

```c
Tcl_RegExp Tcl_RegExpCompile(Tcl_Interp *interp, const char *pattern);
```

Compiles PATTERN and gives a token for it. `Tcl_RegExpExec` matches the token against TEXT, where START is the start of the whole string, for the meaning of `^`: 1 for a match, 0 for none. `Tcl_RegExpRange` then gives the start and the end of the match (index 0) and of each group (index 1 and up), as pointers into TEXT, or NULL for a group that did not match.

**Memory.** The interpreter owns the token and keeps it in its cache: do not free it. A later compile can free it, so use it before the next compile.

**Errors.** NULL for a bad expression, with a message in the result. `Tcl_RegExpExec` gives -1 on an error.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_RegExp re = Tcl_RegExpCompile(it, "([a-z]+)=([0-9]+)(x)?");
    const char *text = "set width=640 now";
    if (Tcl_RegExpExec(it, re, text, text) == 1) {
        for (int i = 0; i < 4; i++) {
            const char *s, *e;
            Tcl_RegExpRange(re, i, &s, &e);
            if (s) printf("%d: %.*s at %d\n", i, (int)(e - s), s, (int)(s - text));
            else printf("%d: none\n", i);
        }
    }
    printf("%d\n", Tcl_RegExpExec(it, re, "no pairs", "no pairs"));
    printf("%s\n", Tcl_RegExpCompile(it, "*") ? "ok" : Tcl_GetStringResult(it));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
0: width=640 at 4
1: width at 4
2: 640 at 10
3: none
0
couldn't compile regular expression pattern: quantifier operand invalid
```

## `Tcl_GetRegExpFromObj`

```c
Tcl_RegExp Tcl_GetRegExpFromObj(Tcl_Interp *interp, Tcl_Obj *patObj, int flags);
```

Compiles the value PATOBJ with FLAGS, such as `TCL_REG_ADVANCED`, `TCL_REG_NOCASE`, and `TCL_REG_NEWLINE`, and keeps the compiled form in the value. `Tcl_RegExpExecObj` matches it against the value TEXTOBJ from the character OFFSET, and `Tcl_RegExpGetInfo` gives the count of groups and the ranges of the match as character indices from OFFSET, -1 for a group that did not match.

**Memory.** The value PATOBJ owns the token: keep a reference to the value while you use it.

**Errors.** NULL for a bad expression, with a message in the result.

**Versions.** Tcl 8.6, 9.0, and 9.1. The ranges are `long` in Tcl 8.6 and `Tcl_Size` in Tcl 9.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Obj *pat = Tcl_NewStringObj("(b+)(c)", -1), *text = Tcl_NewStringObj("ABBC abbc", -1);
    Tcl_IncrRefCount(pat);
    Tcl_IncrRefCount(text);
    Tcl_RegExp re = Tcl_GetRegExpFromObj(it, pat, TCL_REG_ADVANCED | TCL_REG_NOCASE);
    int offset = 0;
    while (Tcl_RegExpExecObj(it, re, text, offset, 10, 0) == 1) {
        Tcl_RegExpInfo info;
        Tcl_RegExpGetInfo(re, &info);
        printf("groups %d match %d-%d group1 %d-%d\n", (int)info.nsubs,
            offset + (int)info.matches[0].start, offset + (int)info.matches[0].end,
            offset + (int)info.matches[1].start, offset + (int)info.matches[1].end);
        offset += (int)info.matches[0].end;
    }
    Tcl_DecrRefCount(pat);
    Tcl_DecrRefCount(text);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
groups 2 match 1-4 group1 1-3
groups 2 match 6-9 group1 6-8
```
