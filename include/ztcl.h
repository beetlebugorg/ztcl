/* The C API of ztcl for a native app (src/capi.zig, docs/embedding.md).
 * bindgen writes this file from src/api/ztcl.zig and
 * tools/bindgen/templates/c/ztcl.h.hbs: change those, then run
 * zig build bindgen.
 *
 * An interpreter of Tcl with no capability: no command reaches the files,
 * the network, the processes, the clock, or the environment of the host,
 * and puts goes to the writer of ztcl_set_output. ztcl_set_root turns on
 * the files of one folder, and ztcl_allow turns on other capabilities. A
 * handle is for one thread at a time.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */
#ifndef ZTCL_H
#define ZTCL_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct ztcl ztcl;
/* The function of an output: the bytes of one write of puts. */
typedef void (*ztcl_output_fn)(void *ctx, const char *bytes, size_t len);

/* Makes an interpreter of Tcl 9.1, with no capability, no compute limit,
 * and a memory limit of 2 GiB. */
ztcl *ztcl_new(void);

/* Frees the interpreter. */
void ztcl_delete(ztcl *h);

/* Sends the text of puts to w. With none, the text is lost. */
void ztcl_set_output(ztcl *h, ztcl_output_fn f, void *ctx);

/* Sends the text of puts stderr to w. With none, it goes to the writer of
 * ztcl_set_output. */
void ztcl_set_error_output(ztcl *h, ztcl_output_fn f, void *ctx);

/* Sets the Tcl level: "8.6", "9.0", or "9.1". Gives 0 or an error code: 1,
 * no Tcl level v; 2, out of memory. */
int ztcl_set_tcl_version(ztcl *h, const char *v, size_t len);

/* Sets the compute units that the scripts can use. */
void ztcl_set_compute_limit(ztcl *h, uint64_t units);

/* Gives the compute units that the scripts can still use. */
uint64_t ztcl_compute_left(ztcl *h);

/* Sets the memory limit in bytes. */
void ztcl_set_mem_limit(ztcl *h, size_t bytes);

/* Turns on the file commands and the file channels in the folder dir, the
 * root folder of the scripts. A build with no file layer cannot open it.
 * Gives 0 or an error code: 1, cannot open the folder dir; 2, out of
 * memory. */
int ztcl_set_root(ztcl *h, const char *dir, size_t len);

/* Turns on the capabilities of a list of names with commas, such as
 * "event,package", as the flag --allow of the ztcl program does. clock and
 * event get the clock of the host, in UTC, and channels makes stdin,
 * stdout, and stderr channels on the descriptors 0, 1, and 2 of the
 * process. file and channels give the files of the host when there is no
 * root of ztcl_set_root. exec and env get a copy of the environment of the
 * process. A capability gives a script that power of the host: exec gives
 * it the power of the user. A build with no file layer knows no name of the
 * host. Gives 0 or an error code: 1, unknown capability in names; 2, out of
 * memory. */
int ztcl_allow(ztcl *h, const char *names, size_t len);

/* Runs script and gives its result, or the message of its error. Gives 0 or
 * an error code: 1, a Tcl error, with its message in ztcl_result. */
int ztcl_eval(ztcl *h, const char *script, size_t len);

/* Gives the text of the last ztcl_eval, valid until the next call with the
 * handle. len gets its length when it is not null. */
const char *ztcl_result(ztcl *h, size_t *len);

/* Tells whether the build has the JIT. An iOS build has none. */
int ztcl_has_jit(void);

/* Gives the version of ztcl. */
const char *ztcl_version(void);

#ifdef __cplusplus
}
#endif

#endif
