# The Tcl C API: lists and dicts

A list value keeps its items as an array of values, and a dict value keeps a hash table, so the functions here do not parse the string again. A function that changes a list or a dict needs a value that is not shared. Each example is a whole program, checked on Tcl and on [libztcl](../libztcl.md) as [the index](README.md) tells.

## `Tcl_NewListObj`

```c
Tcl_Obj *Tcl_NewListObj(Tcl_Size objc, Tcl_Obj *const objv[]);
```

Makes a list of OBJC values.

**Memory.** The new list has a reference count of 0 and holds a reference to each item.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Obj *items[] = {Tcl_NewStringObj("a b", -1), Tcl_NewIntObj(2), Tcl_NewObj()};
    Tcl_Obj *l = Tcl_NewListObj(3, items);
    Tcl_IncrRefCount(l);
    printf("%s\n", Tcl_GetString(l));
    Tcl_DecrRefCount(l);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
{a b} 2 {}
```

## `Tcl_ListObjAppendElement`

```c
int Tcl_ListObjAppendElement(Tcl_Interp *interp, Tcl_Obj *listPtr, Tcl_Obj *objPtr);
```

Appends a value to a list that is not shared.

**Memory.** The list takes a reference to the value.

**Errors.** `TCL_ERROR` when LISTPTR is not a list.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Obj *l = Tcl_NewObj();
    Tcl_IncrRefCount(l);
    for (int i = 1; i <= 3; i++) Tcl_ListObjAppendElement(it, l, Tcl_NewIntObj(i * i));
    printf("%s\n", Tcl_GetString(l));
    Tcl_SetStringObj(l, "{a", -1);
    int code = Tcl_ListObjAppendElement(it, l, Tcl_NewIntObj(1));
    printf("%d %s\n", code, Tcl_GetStringResult(it));
    Tcl_DecrRefCount(l);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
1 4 9
1 unmatched open brace in list
```

## `Tcl_ListObjGetElements`

```c
int Tcl_ListObjGetElements(Tcl_Interp *interp, Tcl_Obj *listPtr, Tcl_Size *objcPtr, Tcl_Obj ***objvPtr);
```

Gives the count and the array of the items of a list.

**Memory.** The list owns the array and the items. They are valid until the list changes.

**Errors.** `TCL_ERROR` when LISTPTR is not a list.

**Versions.** Tcl 8.6, 9.0, and 9.1. OBJCPTR is an `int *` in Tcl 8.6.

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
    Tcl_Obj *l = Tcl_NewStringObj("x {y z} w", -1);
    Tcl_IncrRefCount(l);
    Tcl_Size n;
    Tcl_Obj **items;
    Tcl_ListObjGetElements(it, l, &n, &items);
    for (Tcl_Size i = 0; i < n; i++) printf("%d: %s\n", (int)i, Tcl_GetString(items[i]));
    Tcl_DecrRefCount(l);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
0: x
1: y z
2: w
```

## `Tcl_ListObjLength`

```c
int Tcl_ListObjLength(Tcl_Interp *interp, Tcl_Obj *listPtr, Tcl_Size *lengthPtr);
```

Gives the count of the items of a list.

**Memory.** None.

**Errors.** `TCL_ERROR` when LISTPTR is not a list.

**Versions.** Tcl 8.6, 9.0, and 9.1. LENGTHPTR is an `int *` in Tcl 8.6.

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
    Tcl_Obj *l = Tcl_NewStringObj("1 2 {3 4}", -1);
    Tcl_IncrRefCount(l);
    Tcl_Size n;
    Tcl_ListObjLength(it, l, &n);
    printf("%d\n", (int)n);
    Tcl_DecrRefCount(l);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
3
```

## `Tcl_ListObjIndex`

```c
int Tcl_ListObjIndex(Tcl_Interp *interp, Tcl_Obj *listPtr, Tcl_Size index, Tcl_Obj **objPtrPtr);
```

Gives the item at INDEX, or NULL past the end.

**Memory.** The list owns the item.

**Errors.** `TCL_ERROR` when LISTPTR is not a list.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Obj *l = Tcl_NewStringObj("red green blue", -1), *item;
    Tcl_IncrRefCount(l);
    Tcl_ListObjIndex(it, l, 1, &item);
    printf("%s\n", Tcl_GetString(item));
    Tcl_ListObjIndex(it, l, 7, &item);
    printf("%s\n", item == NULL ? "NULL" : "?");
    Tcl_DecrRefCount(l);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
green
NULL
```

## `Tcl_ListObjReplace`

```c
int Tcl_ListObjReplace(Tcl_Interp *interp, Tcl_Obj *listPtr, Tcl_Size first, Tcl_Size count, Tcl_Size objc, Tcl_Obj *const objv[]);
```

Replaces COUNT items from FIRST with OBJC values, in a list that is not shared, as `lreplace` does.

**Memory.** The list takes a reference to each new value.

**Errors.** `TCL_ERROR` when LISTPTR is not a list.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Obj *l = Tcl_NewStringObj("a b c d", -1);
    Tcl_IncrRefCount(l);
    Tcl_Obj *with[] = {Tcl_NewStringObj("X", -1)};
    Tcl_ListObjReplace(it, l, 1, 2, 1, with);
    printf("%s\n", Tcl_GetString(l));
    Tcl_DecrRefCount(l);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
a X d
```

## `Tcl_NewDictObj`

```c
Tcl_Obj *Tcl_NewDictObj(void);
```

Makes an empty dict.

**Memory.** The new dict has a reference count of 0.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Obj *d = Tcl_NewDictObj();
    Tcl_IncrRefCount(d);
    Tcl_DictObjPut(it, d, Tcl_NewStringObj("b", -1), Tcl_NewIntObj(2));
    Tcl_DictObjPut(it, d, Tcl_NewStringObj("a", -1), Tcl_NewIntObj(1));
    printf("%s\n", Tcl_GetString(d));
    Tcl_DecrRefCount(d);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
b 2 a 1
```

## `Tcl_DictObjPut`

```c
int Tcl_DictObjPut(Tcl_Interp *interp, Tcl_Obj *dictPtr, Tcl_Obj *keyPtr, Tcl_Obj *valuePtr);
```

Sets a key of a dict that is not shared. A new key goes at the end; a key that is there keeps its place.

**Memory.** The dict takes a reference to the key and the value.

**Errors.** `TCL_ERROR` when DICTPTR is not a dict.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Obj *d = Tcl_NewStringObj("x 1 y 2", -1);
    Tcl_IncrRefCount(d);
    Tcl_DictObjPut(it, d, Tcl_NewStringObj("x", -1), Tcl_NewIntObj(9));
    Tcl_DictObjPut(it, d, Tcl_NewStringObj("z", -1), Tcl_NewIntObj(3));
    printf("%s\n", Tcl_GetString(d));
    Tcl_SetStringObj(d, "odd", -1);
    int code = Tcl_DictObjPut(it, d, Tcl_NewStringObj("k", -1), Tcl_NewObj());
    printf("%d %s\n", code, Tcl_GetStringResult(it));
    Tcl_DecrRefCount(d);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
x 9 y 2 z 3
1 missing value to go with key
```

## `Tcl_DictObjGet`

```c
int Tcl_DictObjGet(Tcl_Interp *interp, Tcl_Obj *dictPtr, Tcl_Obj *keyPtr, Tcl_Obj **valuePtrPtr);
```

Gives the value of a key, or NULL when the key is not there.

**Memory.** The dict owns the value.

**Errors.** `TCL_ERROR` when DICTPTR is not a dict.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Obj *d = Tcl_NewStringObj("name ztcl kind interpreter", -1), *v;
    Tcl_IncrRefCount(d);
    Tcl_Obj *k = Tcl_NewStringObj("kind", -1);
    Tcl_IncrRefCount(k);
    Tcl_DictObjGet(it, d, k, &v);
    printf("%s\n", Tcl_GetString(v));
    Tcl_SetStringObj(k, "size", -1);
    Tcl_DictObjGet(it, d, k, &v);
    printf("%s\n", v == NULL ? "NULL" : "?");
    Tcl_DecrRefCount(k);
    Tcl_DecrRefCount(d);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
interpreter
NULL
```

## `Tcl_DictObjRemove`

```c
int Tcl_DictObjRemove(Tcl_Interp *interp, Tcl_Obj *dictPtr, Tcl_Obj *keyPtr);
```

Removes a key from a dict that is not shared. A key that is not there is no error.

**Memory.** None.

**Errors.** `TCL_ERROR` when DICTPTR is not a dict.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Obj *d = Tcl_NewStringObj("a 1 b 2 c 3", -1);
    Tcl_IncrRefCount(d);
    Tcl_Obj *k = Tcl_NewStringObj("b", -1);
    Tcl_IncrRefCount(k);
    Tcl_DictObjRemove(it, d, k);
    Tcl_DictObjRemove(it, d, k);
    printf("%s\n", Tcl_GetString(d));
    Tcl_DecrRefCount(k);
    Tcl_DecrRefCount(d);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
a 1 c 3
```

## `Tcl_DictObjSize`

```c
int Tcl_DictObjSize(Tcl_Interp *interp, Tcl_Obj *dictPtr, Tcl_Size *sizePtr);
```

Gives the count of the keys of a dict.

**Memory.** None.

**Errors.** `TCL_ERROR` when DICTPTR is not a dict.

**Versions.** Tcl 8.6, 9.0, and 9.1. SIZEPTR is an `int *` in Tcl 8.6.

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
    Tcl_Obj *d = Tcl_NewStringObj("a 1 b 2 a 3", -1);
    Tcl_IncrRefCount(d);
    Tcl_Size n;
    Tcl_DictObjSize(it, d, &n);
    printf("%d\n", (int)n);
    Tcl_DecrRefCount(d);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
2
```

## `Tcl_DictObjFirst`

```c
int Tcl_DictObjFirst(Tcl_Interp *interp, Tcl_Obj *dictPtr, Tcl_DictSearch *searchPtr, Tcl_Obj **keyPtrPtr, Tcl_Obj **valuePtrPtr, int *donePtr);
```

Starts a walk of the keys of a dict, in their order. `Tcl_DictObjNext` gives the next key, and DONEPTR is 1 after the last. `Tcl_DictObjDone` ends a walk that stops early.

**Memory.** The dict owns the keys and the values. The dict must not change during the walk.

**Errors.** `TCL_ERROR` when DICTPTR is not a dict.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Obj *d = Tcl_NewStringObj("one 1 two 2 three 3", -1), *k, *v;
    Tcl_IncrRefCount(d);
    Tcl_DictSearch s;
    int done;
    Tcl_DictObjFirst(it, d, &s, &k, &v, &done);
    for (; !done; Tcl_DictObjNext(&s, &k, &v, &done)) printf("%s=%s\n", Tcl_GetString(k), Tcl_GetString(v));
    Tcl_DictObjDone(&s);
    Tcl_DecrRefCount(d);
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
one=1
two=2
three=3
```
