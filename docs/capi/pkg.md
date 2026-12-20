# The Tcl C API: packages and stubs

An extension is a shared library with an init function `Name_Init` that `load` calls. It calls `Tcl_InitStubs` first, so that it calls Tcl through the stubs table and runs on each later release of the same major version. It then makes its commands and calls `Tcl_PkgProvide`. A program can also give a package of its own to `package require` with `Tcl_StaticPackage`. Each example is a whole program, checked on Tcl and on [libztcl](../libztcl.md) as [the index](README.md) tells.

## `Tcl_InitStubs`

```c
const char *Tcl_InitStubs(Tcl_Interp *interp, const char *version, int exact);
```

Sets up the stubs table of an extension from INTERP, and checks that the Tcl of the interpreter has VERSION, such as `TCL_VERSION` of the headers of the build, or a later release of the same major version (or exactly VERSION when EXACT is 1). It gives the version of the Tcl. An extension compiles with `-DUSE_TCL_STUBS`, links `libtclstub`, and calls it first in its init function. In a program that links libtcl, it checks the version only.

**Memory.** None.

**Errors.** NULL with a message in INTERP when the Tcl is too old.

**Versions.** Tcl 8.6, 9.0, and 9.1. An extension for 8.6 runs on 8.6 only. An extension for 9.0 runs on 9.0 and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    const char *v = Tcl_InitStubs(it, TCL_VERSION, 0);
    printf("%s\n", v != NULL ? "stubs ready" : Tcl_GetStringResult(it));
    v = Tcl_InitStubs(it, "10.0", 0);
    printf("%s\n", v == NULL && Tcl_StringMatch(Tcl_GetStringResult(it), "version conflict for package \"Tcl\": have *, need 10.0") ? "too old for 10.0" : "?");
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
stubs ready
too old for 10.0
```

## `Tcl_PkgProvide`

```c
int Tcl_PkgProvide(Tcl_Interp *interp, const char *name, const char *version);
```

Says that the package NAME of VERSION is in the interpreter, as `package provide` does.

**Memory.** None.

**Errors.** `TCL_ERROR` when another version of NAME is there.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

static int Ping(ClientData cd, Tcl_Interp *it, int objc, Tcl_Obj *const objv[]) {
    Tcl_SetObjResult(it, Tcl_NewStringObj("pong", -1));
    return TCL_OK;
}

static int Demo_Init(Tcl_Interp *it) {
    if (Tcl_InitStubs(it, TCL_VERSION, 0) == NULL) return TCL_ERROR;
    Tcl_CreateObjCommand(it, "demo::ping", Ping, NULL, NULL);
    return Tcl_PkgProvide(it, "demo", "1.2");
}

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Demo_Init(it);
    Tcl_Eval(it, "list [package present demo] [demo::ping]");
    printf("%s\n", Tcl_GetStringResult(it));
    int code = Tcl_PkgProvide(it, "demo", "2.0");
    printf("%d %s\n", code, Tcl_GetStringResult(it));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
1.2 pong
1 conflicting versions provided for package "demo": 1.2, then 2.0
```

## `Tcl_StaticPackage`

```c
void Tcl_StaticPackage(Tcl_Interp *interp, const char *prefix, Tcl_PackageInitProc *initProc, Tcl_PackageInitProc *safeInitProc);
```

Adds a package that is linked into the program, so that `load {} Prefix` runs its init function. With INTERP not NULL, it also runs INITPROC in INTERP now. SAFEINITPROC is for a safe interpreter, or NULL.

**Memory.** None.

**Errors.** None.

**Versions.** Tcl 8.6, 9.0, and 9.1. In Tcl 9.0 and 9.1 its name is `Tcl_StaticLibrary`, and `Tcl_StaticPackage` is a macro of it.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

static int Ping(ClientData cd, Tcl_Interp *it, int objc, Tcl_Obj *const objv[]) {
    Tcl_SetObjResult(it, Tcl_NewStringObj("pong", -1));
    return TCL_OK;
}

static int Demo_Init(Tcl_Interp *it) {
    if (Tcl_InitStubs(it, TCL_VERSION, 0) == NULL) return TCL_ERROR;
    Tcl_CreateObjCommand(it, "demo::ping", Ping, NULL, NULL);
    return Tcl_PkgProvide(it, "demo", "1.2");
}

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_StaticPackage(NULL, "Demo", Demo_Init, NULL);
    Tcl_Eval(it, "load {} Demo; demo::ping");
    printf("%s\n", Tcl_GetStringResult(it));
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
pong
```

## `Tcl_PkgRequire`

```c
const char *Tcl_PkgRequire(Tcl_Interp *interp, const char *name, const char *version, int exact);
```

Loads a package, as `package require` does, and gives its version.

**Memory.** None.

**Errors.** NULL with a message in INTERP when no version can load.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

static int Ping(ClientData cd, Tcl_Interp *it, int objc, Tcl_Obj *const objv[]) {
    Tcl_SetObjResult(it, Tcl_NewStringObj("pong", -1));
    return TCL_OK;
}

static int Demo_Init(Tcl_Interp *it) {
    if (Tcl_InitStubs(it, TCL_VERSION, 0) == NULL) return TCL_ERROR;
    Tcl_CreateObjCommand(it, "demo::ping", Ping, NULL, NULL);
    return Tcl_PkgProvide(it, "demo", "1.2");
}

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Demo_Init(it);
    printf("%s\n", Tcl_PkgRequire(it, "demo", "1.0", 0));
    printf("%s\n", Tcl_PkgRequire(it, "demo", "1.0", 1) == NULL ? Tcl_GetStringResult(it) : "?");
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
1.2
version conflict for package "demo": have 1.2, need exactly 1.0
```

## `Tcl_PkgPresent`

```c
const char *Tcl_PkgPresent(Tcl_Interp *interp, const char *name, const char *version, int exact);
```

Gives the version of a package that is in the interpreter, as `package present` does, with no load.

**Memory.** None.

**Errors.** NULL with a message in INTERP when the package is not there.

**Versions.** Tcl 8.6, 9.0, and 9.1.

<!-- capi example -->
```c
#include <stdio.h>
#include <tcl.h>

int main(int argc, char **argv) {
    Tcl_FindExecutable(argv[0]);
    Tcl_Interp *it = Tcl_CreateInterp();
    Tcl_PkgProvide(it, "here", "3.1");
    printf("%s\n", Tcl_PkgPresent(it, "here", NULL, 0));
    printf("%s\n", Tcl_PkgPresent(it, "absent", NULL, 0) == NULL ? Tcl_GetStringResult(it) : "?");
    Tcl_DeleteInterp(it);
    return 0;
}
```

Output:

```text
3.1
package absent is not present
```
