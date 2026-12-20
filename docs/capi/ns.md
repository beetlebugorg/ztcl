# The Tcl C API: namespaces and child interpreters

A namespace holds commands and variables under a name such as `::app`. A child interpreter is an interpreter of its own with a parent, as `interp create` makes; a safe child has no commands that reach the host, and an alias gives it a command of the parent. Each example is a whole program, checked on Tcl and on [libztcl](../libztcl.md) as [the index](README.md) tells.

## `Tcl_CreateNamespace`

```c
Tcl_Namespace *Tcl_CreateNamespace(Tcl_Interp *interp, const char *name, ClientData clientData, Tcl_NamespaceDeleteProc *deleteProc);
```

Makes a namespace, and the namespaces of its path that are not there. DELETEPROC, if not NULL, is called with CLIENTDATA when the namespace is deleted.

**Memory.** The interpreter owns the namespace.

**Errors.** NULL with a message in INTERP when the namespace is there.

**Versions.** Tcl 8.6, 9.0, and 9.1. It is in the public API from Tcl 8.5.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Namespace *ns = Tcl_CreateNamespace(it, "::app::store", NULL, NULL);
    printf("%s\n", ns->fullName);
    Tcl_Eval(it, "namespace exists ::app");
    printf("%s\n", Tcl_GetStringResult(it));
    if (Tcl_CreateNamespace(it, "::app", NULL, NULL) == NULL) printf("%s\n", Tcl_GetStringResult(it));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
::app::store
1
can't create namespace "::app": already exists
```

## `Tcl_FindNamespace`

```c
Tcl_Namespace *Tcl_FindNamespace(Tcl_Interp *interp, const char *name, Tcl_Namespace *contextNsPtr, int flags);
```

Finds a namespace by name, relative to CONTEXTNSPTR or to the current namespace when it is NULL. `TCL_LEAVE_ERR_MSG` puts a message in INTERP when there is none.

**Memory.** None.

**Errors.** NULL when there is no such namespace.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Eval(it, "namespace eval ::a::b {}");
    Tcl_Namespace *a = Tcl_FindNamespace(it, "a", NULL, 0);
    Tcl_Namespace *b = Tcl_FindNamespace(it, "b", a, 0);
    printf("%s %s\n", a->fullName, b->fullName);
    if (Tcl_FindNamespace(it, "::c", NULL, TCL_LEAVE_ERR_MSG) == NULL) printf("%s\n", Tcl_GetStringResult(it));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
::a ::a::b
unknown namespace "::c"
```

## `Tcl_DeleteNamespace`

```c
void Tcl_DeleteNamespace(Tcl_Namespace *nsPtr);
```

Deletes a namespace, its children, its commands, and its variables, and calls its delete proc.

**Memory.** The namespace is gone after the call.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

static void Gone(ClientData cd) {
    printf("deleted %s\n", (const char *)cd);
}

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Namespace *ns = Tcl_CreateNamespace(it, "::tmp", "tmp", Gone);
    Tcl_Eval(it, "proc ::tmp::f {} {}");
    Tcl_DeleteNamespace(ns);
    Tcl_Eval(it, "list [namespace exists ::tmp] [info commands ::tmp::f]");
    printf("%s\n", Tcl_GetStringResult(it));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
deleted tmp
0 {}
```

## `Tcl_Export`

```c
int Tcl_Export(Tcl_Interp *interp, Tcl_Namespace *nsPtr, const char *pattern, int resetListFirst);
```

Adds a glob pattern to the export list of a namespace, as `namespace export` does. With RESETLISTFIRST 1, it clears the list first.

**Memory.** None.

**Errors.** `TCL_ERROR` for a pattern with a namespace qualifier.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Namespace *ns = Tcl_CreateNamespace(it, "::lib", NULL, NULL);
    Tcl_Eval(it, "proc ::lib::hello {} {return hi}; proc ::lib::inner {} {}");
    Tcl_Export(it, ns, "h*", 0);
    Tcl_Eval(it, "namespace import ::lib::*; list [hello] [info commands inner]");
    printf("%s\n", Tcl_GetStringResult(it));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
hi {}
```

## `Tcl_CreateChild`

```c
Tcl_Interp *Tcl_CreateChild(Tcl_Interp *interp, const char *name, int isSafe);
```

Makes a child interpreter of INTERP with the path NAME, as `interp create` does. With ISSAFE 1 it is a safe interpreter.

**Memory.** The parent owns the child: `interp delete` or the delete of the parent frees it.

**Errors.** NULL with a message in INTERP when the name is in use.

**Versions.** Tcl 8.6, 9.0, and 9.1. In Tcl 8.6, `Tcl_CreateChild` is a macro of `Tcl_CreateChild`, the old name.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Interp *child = Tcl_CreateChild(it, "worker", 1);
    Tcl_Eval(child, "expr {2 + 3}");
    printf("%s\n", Tcl_GetStringResult(child));
    Tcl_Eval(child, "open /etc/hostname");
    printf("%s\n", Tcl_GetStringResult(child));
    Tcl_Eval(it, "interp exists worker");
    printf("%s\n", Tcl_GetStringResult(it));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
5
invalid command name "open"
1
```

## `Tcl_CreateAlias`

```c
int Tcl_CreateAlias(Tcl_Interp *childInterp, const char *childCmd, Tcl_Interp *targetInterp, const char *targetCmd, int argc, const char *const *argv);
```

Makes the command CHILDCMD in CHILDINTERP that calls TARGETCMD in TARGETINTERP with ARGV before its own words, as `interp alias` does. `Tcl_CreateAliasObj` takes values.

**Memory.** The words are copied.

**Errors.** `TCL_ERROR` with a message in CHILDINTERP.

**Versions.** Tcl 8.6, 9.0, and 9.1. ARGC is a `Tcl_Size` in Tcl 9.0 and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Interp *child = Tcl_CreateChild(it, "c", 1);
    Tcl_Eval(it, "proc log {level msg} {return \"$level: $msg\"}");
    const char *pre[] = {"INFO"};
    Tcl_CreateAlias(child, "log", it, "log", 1, pre);
    Tcl_Eval(child, "log started");
    printf("%s\n", Tcl_GetStringResult(child));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
INFO: started
```

## `Tcl_IsSafe`

```c
int Tcl_IsSafe(Tcl_Interp *interp);
```

Gives 1 for a safe interpreter: one that `Tcl_CreateChild` made with ISSAFE 1, or that `Tcl_MakeSafe` made safe. A safe interpreter has no commands that reach the host.

**Memory.** None.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1. `Tcl_MakeSafe` is not in the library of Tcl 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_Interp *plain = Tcl_CreateChild(it, "plain", 0);
    Tcl_Interp *safe = Tcl_CreateChild(it, "safe", 1);
    printf("%d %d %d\n", Tcl_IsSafe(it), Tcl_IsSafe(plain), Tcl_IsSafe(safe));
    Tcl_Eval(safe, "llength [info commands exec]");
    printf("%s\n", Tcl_GetStringResult(safe));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
0 0 1
0
```
