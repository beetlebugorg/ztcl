# The Tcl C API: hash tables

A `Tcl_HashTable` maps keys to `ClientData` values. The keys are C strings (`TCL_STRING_KEYS`), words the size of a pointer (`TCL_ONE_WORD_KEYS`), or arrays of N words. The order of a walk of the entries is not defined, and it differs between Tcl and libztcl: sort the keys when the order matters. Each example is a whole program, checked on Tcl and on [libztcl](../libztcl.md) as [the index](README.md) tells.

## `Tcl_InitHashTable`

```c
void Tcl_InitHashTable(Tcl_HashTable *tablePtr, int keyType);
```

Makes an empty table with the type of key KEYTYPE.

**Memory.** `Tcl_DeleteHashTable` frees the entries, not the values.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_HashTable t;
    Tcl_InitHashTable(&t, TCL_STRING_KEYS);
    printf("%d entries\n", (int)t.numEntries);
    Tcl_DeleteHashTable(&t);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
0 entries
```

## `Tcl_CreateHashEntry`

```c
Tcl_HashEntry *Tcl_CreateHashEntry(Tcl_HashTable *tablePtr, const void *key, int *newPtr);
```

Finds the entry of a key, or makes it. NEWPTR gets 1 for a new entry, whose value is NULL until `Tcl_SetHashValue`.

**Memory.** A string key is copied. The value is the caller's.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1. It is a macro over a field of the table.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_HashTable t;
    Tcl_InitHashTable(&t, TCL_STRING_KEYS);
    const char *words[] = {"to", "be", "or", "not", "to", "be"};
    for (int i = 0; i < 6; i++) {
        int isNew;
        Tcl_HashEntry *e = Tcl_CreateHashEntry(&t, words[i], &isNew);
        Tcl_SetHashValue(e, (ClientData)((isNew ? 0 : (long)Tcl_GetHashValue(e)) + 1));
    }
    const char *keys[] = {"be", "not", "or", "to"};
    for (int i = 0; i < 4; i++) printf("%s %ld\n", keys[i], (long)Tcl_GetHashValue(Tcl_FindHashEntry(&t, keys[i])));
    Tcl_DeleteHashTable(&t);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
be 2
not 1
or 1
to 2
```

## `Tcl_FindHashEntry`

```c
Tcl_HashEntry *Tcl_FindHashEntry(Tcl_HashTable *tablePtr, const void *key);
```

Gives the entry of a key, or NULL.

**Memory.** None.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1. It is a macro over a field of the table.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_HashTable t;
    Tcl_InitHashTable(&t, TCL_ONE_WORD_KEYS);
    int isNew;
    Tcl_SetHashValue(Tcl_CreateHashEntry(&t, (void *)7, &isNew), "seven");
    Tcl_HashEntry *e = Tcl_FindHashEntry(&t, (void *)7);
    printf("%s\n", (char *)Tcl_GetHashValue(e));
    printf("%s\n", Tcl_FindHashEntry(&t, (void *)8) == NULL ? "NULL" : "?");
    Tcl_DeleteHashTable(&t);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
seven
NULL
```

## `Tcl_DeleteHashEntry`

```c
void Tcl_DeleteHashEntry(Tcl_HashEntry *entryPtr);
```

Removes an entry from its table.

**Memory.** The value is the caller's: free it first.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_HashTable t;
    Tcl_InitHashTable(&t, TCL_STRING_KEYS);
    int isNew;
    Tcl_CreateHashEntry(&t, "a", &isNew);
    Tcl_CreateHashEntry(&t, "b", &isNew);
    Tcl_DeleteHashEntry(Tcl_FindHashEntry(&t, "a"));
    printf("%d %d\n", (int)t.numEntries, Tcl_FindHashEntry(&t, "a") == NULL);
    Tcl_DeleteHashTable(&t);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
1 1
```

## `Tcl_FirstHashEntry`

```c
Tcl_HashEntry *Tcl_FirstHashEntry(Tcl_HashTable *tablePtr, Tcl_HashSearch *searchPtr);
```

Starts a walk of the entries, and gives the first, or NULL. `Tcl_NextHashEntry` gives the next. The walk may delete the entry that it is on. The order is not defined.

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
    Tcl_HashTable t;
    Tcl_InitHashTable(&t, TCL_STRING_KEYS);
    int isNew;
    const char *keys[] = {"keep1", "drop", "keep2"};
    for (int i = 0; i < 3; i++) Tcl_CreateHashEntry(&t, keys[i], &isNew);
    Tcl_HashSearch s;
    for (Tcl_HashEntry *e = Tcl_FirstHashEntry(&t, &s); e != NULL; e = Tcl_NextHashEntry(&s))
        if (Tcl_StringMatch(Tcl_GetHashKey(&t, e), "drop")) Tcl_DeleteHashEntry(e);
    int n = 0;
    for (Tcl_HashEntry *e = Tcl_FirstHashEntry(&t, &s); e != NULL; e = Tcl_NextHashEntry(&s)) n++;
    printf("%d left, drop: %s\n", n, Tcl_FindHashEntry(&t, "drop") == NULL ? "gone" : "there");
    Tcl_DeleteHashTable(&t);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
2 left, drop: gone
```
