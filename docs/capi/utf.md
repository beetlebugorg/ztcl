# The Tcl C API: characters

A string of Tcl is UTF-8, and a character takes 1 to 4 bytes. These functions step through the characters of a string, change their case, test their classes, and convert to and from arrays of `Tcl_UniChar`. Each example is a whole program, checked on Tcl and on [libztcl](../libztcl.md) as [the index](README.md) tells.

## `Tcl_UtfToUniChar`

```c
int Tcl_UtfToUniChar(const char *src, Tcl_UniChar *chPtr);
```

Reads one character of UTF-8 and gives its count of bytes. `Tcl_UniCharToUtf` writes a character as UTF-8 into a buffer of `TCL_UTF_MAX` bytes and gives the count.

**Memory.** The caller owns the buffers.

**Errors.** None: a byte that does not start a character reads as itself.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    const char *s = "a\xc3\xa9\xe2\x82\xac";
    const char *p = s;
    while (*p) {
        Tcl_UniChar ch;
        int n = Tcl_UtfToUniChar(p, &ch);
        char buf[TCL_UTF_MAX + 1];
        int m = Tcl_UniCharToUtf(ch, buf);
        buf[m] = 0;
        printf("U+%04X %d %s\n", ch, n, buf);
        p += n;
    }
    return 0;
}
```

Output:

```text
U+0061 1 a
U+00E9 2 é
U+20AC 3 €
```

## `Tcl_NumUtfChars`

```c
int Tcl_NumUtfChars(const char *src, int length);
```

Gives the count of characters of a UTF-8 string, to the null byte with a length of -1. `Tcl_UtfAtIndex` gives the place of a character by its index, `Tcl_UtfNext` the start of the next character, and `Tcl_UtfPrev` the start of the one before, not before START.

**Memory.** The results point into the string of the caller.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <string.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    const char *s = "na\xc3\xafve caf\xc3\xa9";
    printf("%d %d\n", (int)strlen(s), (int)Tcl_NumUtfChars(s, -1));
    const char *e = Tcl_UtfAtIndex(s, 7);
    printf("%s\n", e);
    printf("%d\n", (int)(Tcl_UtfNext(s + 2) - s));
    printf("%d\n", (int)(Tcl_UtfPrev(s + 4, s) - s));
    return 0;
}
```

Output:

```text
12 10
afé
4
2
```

## `Tcl_UtfToUpper`

```c
int Tcl_UtfToUpper(char *src);
```

Changes a UTF-8 string in place to upper case and gives its new length in bytes. `Tcl_UtfToLower` gives lower case, and `Tcl_UtfToTitle` an upper or title case first character and the rest in lower case. A character whose case has more than one character, such as ß, stays.

**Memory.** The caller owns the string.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <string.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    char a[] = "stra\xc3\x9f" "e \xc3\x89t\xc3\xa9";
    char b[sizeof a], c[sizeof a];
    memcpy(b, a, sizeof a);
    memcpy(c, a, sizeof a);
    Tcl_UtfToUpper(a);
    Tcl_UtfToLower(b);
    Tcl_UtfToTitle(c);
    printf("%s\n%s\n%s\n", a, b, c);
    return 0;
}
```

Output:

```text
STRAßE ÉTÉ
straße été
Straße été
```

## `Tcl_UniCharIsAlpha`

```c
int Tcl_UniCharIsAlpha(int ch);
```

Gives 1 when a character is a letter. `Tcl_UniCharIsUpper`, `Tcl_UniCharIsLower`, `Tcl_UniCharIsDigit`, `Tcl_UniCharIsSpace`, `Tcl_UniCharIsWordChar` (a letter, a digit, or a connector such as `_`), `Tcl_UniCharIsPunct`, `Tcl_UniCharIsControl`, `Tcl_UniCharIsAlnum`, `Tcl_UniCharIsGraph`, and `Tcl_UniCharIsPrint` test the other classes, as `string is` does. The columns of the example are alpha, upper, digit, space, wordchar, punct, and control.

**Memory.** None.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    int cs[] = {'a', 'Z', '7', ' ', '_', '!', 0x00e9, 0x0663, 0x2028, 0x0007};
    for (int i = 0; i < 10; i++)
        printf("%04X %d%d%d%d%d%d%d\n", cs[i], Tcl_UniCharIsAlpha(cs[i]), Tcl_UniCharIsUpper(cs[i]), Tcl_UniCharIsDigit(cs[i]), Tcl_UniCharIsSpace(cs[i]), Tcl_UniCharIsWordChar(cs[i]), Tcl_UniCharIsPunct(cs[i]), Tcl_UniCharIsControl(cs[i]));
    return 0;
}
```

Output:

```text
0061 1000100
005A 1100100
0037 0010100
0020 0001000
005F 0000110
0021 0000010
00E9 1000100
0663 0010100
2028 0001000
0007 0000001
```

## `Tcl_UniCharToUpper`

```c
int Tcl_UniCharToUpper(int ch);
```

Gives the upper case of a character. `Tcl_UniCharToLower` and `Tcl_UniCharToTitle` give the lower and the title case. A character with no such case comes back as it is.

**Memory.** None.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    int cs[] = {'a', 0x00e9, 0x01c6, 0x03c3, 'Z'};
    for (int i = 0; i < 5; i++)
        printf("%04X %04X %04X %04X\n", cs[i], Tcl_UniCharToUpper(cs[i]), Tcl_UniCharToLower(cs[i]), Tcl_UniCharToTitle(cs[i]));
    return 0;
}
```

Output:

```text
0061 0041 0061 0041
00E9 00C9 00E9 00C9
01C6 01C4 01C6 01C5
03C3 03A3 03C3 03A3
005A 005A 007A 005A
```

## `Tcl_UtfNcmp`

```c
int Tcl_UtfNcmp(const char *cs, const char *ct, unsigned long numChars);
```

Compares the first NUMCHARS characters of two UTF-8 strings, and gives less than 0, 0, or more than 0. `Tcl_UtfNcasecmp` ignores the case. `Tcl_StringCaseMatch` matches a pattern of `string match`, with no case when its last argument is 1.

**Memory.** None.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    printf("%d %d\n", Tcl_UtfNcmp("abc", "abd", 2) == 0, Tcl_UtfNcmp("abc", "abd", 3) < 0);
    printf("%d\n", Tcl_UtfNcasecmp("\xc3\x89t\xc3\xa9", "\xc3\xa9T\xc3\x89", 3) == 0);
    printf("%d %d\n", Tcl_StringCaseMatch("Hello.TXT", "*.txt", 1), Tcl_StringCaseMatch("Hello.TXT", "*.txt", 0));
    return 0;
}
```

Output:

```text
1 1
1
1 0
```

## `Tcl_UtfFindFirst`

```c
const char *Tcl_UtfFindFirst(const char *src, int ch);
```

Gives the place of the first character CH in a UTF-8 string, or NULL. `Tcl_UtfFindLast` gives the last one.

**Memory.** The result points into the string of the caller.

**Errors.** NULL when the character is not in the string.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    const char *s = "caf\xc3\xa9 au lait";
    printf("%s\n", Tcl_UtfFindFirst(s, 'a'));
    printf("%s\n", Tcl_UtfFindLast(s, 'a'));
    printf("%s\n", Tcl_UtfFindFirst(s, 0xe9));
    printf("%d\n", Tcl_UtfFindFirst(s, 'z') == NULL);
    return 0;
}
```

Output:

```text
afé au lait
ait
é au lait
1
```

## `Tcl_UtfBackslash`

```c
int Tcl_UtfBackslash(const char *src, int *readPtr, char *dst);
```

Reads one backslash sequence, such as `\n`, `\u00e9`, or `\x41`, writes its character as UTF-8, and gives the count of bytes written. `*readPtr` gets the count of bytes read. An unknown sequence gives its character.

**Memory.** The caller owns the buffer, of `TCL_UTF_MAX` bytes.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    char buf[TCL_UTF_MAX + 1];
    int read;
    const char *src[] = {"\\n", "\\u00e9x", "\\x41", "\\q"};
    for (int i = 0; i < 4; i++) {
        int n = Tcl_UtfBackslash(src[i], &read, buf);
        buf[n] = 0;
        printf("%d %d", n, read);
        for (int j = 0; j < n; j++) printf(" %02x", (unsigned char)buf[j]);
        printf("\n");
    }
    return 0;
}
```

Output:

```text
1 2 0a
2 6 c3 a9
1 4 41
1 2 71
```

## `Tcl_UtfCharComplete`

```c
int Tcl_UtfCharComplete(const char *src, int length);
```

Gives 1 when the first LENGTH bytes hold a whole character, and 0 when its bytes go on past them. A reader of a channel uses it to wait for the rest of a character.

**Memory.** None.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    const char *e = "\xe2\x82\xac";
    printf("%d %d %d\n", Tcl_UtfCharComplete(e, 1), Tcl_UtfCharComplete(e, 2), Tcl_UtfCharComplete(e, 3));
    return 0;
}
```

Output:

```text
0 0 1
```

## `Tcl_UniCharToUtfDString`

```c
char *Tcl_UniCharToUtfDString(const Tcl_UniChar *uniStr, int uniLength, Tcl_DString *dsPtr);
```

Appends an array of `Tcl_UniChar` as UTF-8 to a dynamic string and gives its text. `Tcl_UtfToUniCharDString` converts the other way, and `Tcl_UniCharLen` gives the count of characters of an array that ends with 0.

**Memory.** The caller initializes the dynamic string, and frees it with `Tcl_DStringFree`.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_UniChar u[] = {'h', 0x00e9, 0x20ac, 0};
    Tcl_DString ds;
    Tcl_DStringInit(&ds);
    char *s = Tcl_UniCharToUtfDString(u, 3, &ds);
    printf("%s %d\n", s, (int)Tcl_DStringLength(&ds));
    Tcl_DStringFree(&ds);
    Tcl_UniChar *back = Tcl_UtfToUniCharDString("x\xc3\xa9", -1, &ds);
    printf("%d %04X %04X\n", (int)Tcl_UniCharLen(back), back[0], back[1]);
    Tcl_DStringFree(&ds);
    return 0;
}
```

Output:

```text
hé€ 6
2 0078 00E9
```
