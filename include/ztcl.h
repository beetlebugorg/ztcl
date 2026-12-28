/* The C API of ztcl for a native app (src/capi.zig, docs/embedding.md).
 * bindgen writes this file from src/api/ztcl.zig and
 * tools/bindgen/templates/c/ztcl.h.hbs: change those, then run
 * zig build bindgen.
 *
 * An interpreter of Tcl with one capability, clock: no command reaches the
 * files, the network, the processes, or the environment of the host, and
 * puts goes to the writer of ztcl_set_output. ztcl_deny turns clock off,
 * ztcl_set_root turns on the files of one folder, and ztcl_allow turns on
 * other capabilities. A handle is for one thread at a time.
 *
 * Copyright (c) 2026 Jeremy Collins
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
/* The function of a command of ztcl_register: the words of one call, each
 * with a zero byte after it, the name of the command first. It gives 0,
 * or 1 for an error, with the text of ztcl_set_result. */
typedef int (*ztcl_command_fn)(void *ctx, ztcl *h, size_t argc, const char *const *argv, const size_t *lens);

/* Makes an interpreter of Tcl 9.1, with the capability clock, no compute
 * limit, and a memory limit of 2 GiB. */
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
int ztcl_set_tcl_version(ztcl *h, const char *v, size_t v_len);

/* Sets the compute units that the scripts can use. */
void ztcl_set_compute_limit(ztcl *h, uint64_t units);

/* Gives the compute units that the scripts can still use. */
uint64_t ztcl_compute_left(ztcl *h);

/* Sets the step of the times of clock and time in microseconds: 1, the
 * default, is the full precision of the host, and 1000 makes clock clicks
 * and time give multiples of 1 ms, for scripts that are not trusted. */
void ztcl_set_clock_precision(ztcl *h, uint64_t microseconds);

/* Sets the most wall time that one vwait, update, or after, one read or
 * write of a pipe or a socket, one lookup of a name, one connect, or one
 * TLS handshake can wait, or 0 for no limit, the default. It holds for each
 * child interpreter too. A wait past it ends with a Tcl error, with the
 * error code TCL LIMIT WAIT, so the host gets its thread back. */
void ztcl_set_wait_limit(ztcl *h, uint64_t microseconds);

/* Gives each child that interp create makes after the call a heap of its
 * own when own is true, and its children get the flag too. The memory count
 * of such a child, and its limit of interp limit memory, then depend only
 * on its own scripts: the garbage of the parent does not move them. Values
 * pass between the heaps as copies. interp share and interp transfer pass a
 * channel between two heaps. The default, false, puts each child on the
 * heap of its parent, where interp limit memory counts pages that the
 * collector of the parent keeps, and the step at which a child stops can
 * change with the garbage of the parent. */
void ztcl_set_child_heap(ztcl *h, int own);

/* Sets the memory limit in bytes. */
void ztcl_set_mem_limit(ztcl *h, size_t bytes);

/* Turns on the file commands and the file channels in the folder dir, the
 * root folder of the scripts. A build with no file layer cannot open it.
 * Gives 0 or an error code: 1, cannot open the folder dir; 2, out of
 * memory. */
int ztcl_set_root(ztcl *h, const char *dir, size_t dir_len);

/* Turns on the capabilities of a list of names with commas, such as
 * "event,package", as the flag --allow of the ztcl program does. clock is
 * on by default, with the clock and the zones of the system (ztcl_deny
 * turns it off). event gets the clock of the host, and channels makes
 * stdin, stdout, and stderr channels on the descriptors 0, 1, and 2 of the
 * process. file and channels give the files of the host when there is no
 * root of ztcl_set_root. exec and env get a copy of the environment of the
 * process. A capability gives a script that power of the host: exec gives
 * it the power of the user. A build with no file layer knows no name of the
 * host. Gives 0 or an error code: 1, unknown capability in names; 2, out of
 * memory. */
int ztcl_allow(ztcl *h, const char *names, size_t names_len);

/* Turns off the capabilities of a list of names with commas, as the flag
 * --deny of the ztcl program does. clock is on in a new interpreter: deny
 * "clock" before the first script makes the output of a script depend only
 * on the script and its inputs. Gives 0 or an error code: 1, unknown
 * capability in names; 2, out of memory. */
int ztcl_deny(ztcl *h, const char *names, size_t names_len);

/* Runs script and gives its result, or the message of its error. Gives 0 or
 * an error code: 1, a Tcl error, with its message in ztcl_result. */
int ztcl_eval(ztcl *h, const char *script, size_t script_len);

/* Gives the text of the last ztcl_eval, ztcl_get_var, or ztcl_set_var: a
 * value or the message of an error. len gets its length when it is not
 * null. */
const char *ztcl_result(ztcl *h, size_t *len);

/* Gives the trace of the last error, the value of errorInfo. len gets its
 * length when it is not null. */
const char *ztcl_error_info(ztcl *h, size_t *len);

/* Sets the variable name to value. A name can have a namespace, or an
 * element of an array, as a(k). Gives 0 or an error code: 1, a Tcl error,
 * with its message in ztcl_result; 2, out of memory. */
int ztcl_set_var(ztcl *h, const char *name, size_t name_len, const char *value, size_t value_len);

/* Gives the value of the variable name, or an error when it does not exist.
 * Gives 0 or an error code: 1, a Tcl error, with its message in
 * ztcl_result. */
int ztcl_get_var(ztcl *h, const char *name, size_t name_len);

/* Makes the command name, which calls f with the words of each call, the
 * name of the command first. f gives the result of the command, or an error
 * with its message. f can call ztcl_eval. A command of the same name goes.
 * Gives 0 or an error code: 2, out of memory. */
int ztcl_register(ztcl *h, const char *name, size_t name_len, ztcl_command_fn f, void *ctx);

/* Sets the result of a command of ztcl_register, in its function. The
 * function then gives 0 for a result, or 1 for an error with this text as
 * its message. */
void ztcl_set_result(ztcl *h, const char *text, size_t text_len);

/* Tells whether the build has the JIT. An iOS build has none. */
int ztcl_has_jit(void);

/* Turns on guard pages for the memories of WebAssembly in the process, and
 * gives whether the system has them (Linux on x86-64 and arm64, and arm64
 * macOS). The JIT code then has no bounds checks, and a handler of SIGSEGV
 * and SIGBUS makes an access past the end of a memory a trap. It sends each
 * other fault to the handler that was there before. They are off by
 * default, so the library installs no signal handler unless the embedder
 * calls this. Call it before the first module. A signal handler that the
 * embedder installs after this call must send the faults that it does not
 * handle to the handler before it. */
int ztcl_wasm_guard_pages(void);

/* Gives the version of ztcl. */
const char *ztcl_version(void);

#ifdef __cplusplus
}
#endif

#endif
