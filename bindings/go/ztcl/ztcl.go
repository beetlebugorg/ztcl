// SPDX-License-Identifier: BSD-2-Clause

// Package ztcl is the Go binding of the C API of ztcl (include/ztcl.h).
// An interpreter of Tcl with no capability: no command reaches the files,
// the network, the processes, the clock, or the environment of the host,
// and puts goes to the writer of SetOutput. SetRoot turns on the files of
// one folder, and Allow turns on other capabilities. A handle is for one
// thread at a time.
//
// Build the library with `zig build embed` and give its folders to cgo,
// for example
// CGO_CFLAGS="-I$PWD/zig-out/include" CGO_LDFLAGS="-L$PWD/zig-out/lib".
//
// bindgen writes this file from src/api/ztcl.zig and
// tools/bindgen/templates/go/ztcl.go.hbs: change those, then run
// zig build bindgen.
package ztcl

/*
#cgo LDFLAGS: -lztcl-embed -lm -lpthread
#include <stdint.h>
#include <stdlib.h>
#include "ztcl.h"

extern void ztclGoOutput(uintptr_t ctx, char *bytes, size_t len);

static void ztcl_go_output(void *ctx, const char *bytes, size_t len) {
	ztclGoOutput((uintptr_t)ctx, (char *)bytes, len);
}

static void ztcl_go_set_output(ztcl *h, uintptr_t ctx) {
	ztcl_set_output(h, ctx ? ztcl_go_output : NULL, (void *)ctx);
}

static void ztcl_go_set_error_output(ztcl *h, uintptr_t ctx) {
	ztcl_set_error_output(h, ctx ? ztcl_go_output : NULL, (void *)ctx);
}
*/
import "C"

import (
	"errors"
	"io"
	"runtime/cgo"
	"unsafe"
)

// Error is the message of a Tcl error.
type Error struct{ Message string }

func (e *Error) Error() string { return e.Message }

// ErrClosed is the error of a call on a closed interpreter.
var ErrClosed = errors.New("ztcl: the interpreter is closed")

// Interp is one interpreter. It is for one goroutine at a time.
type Interp struct {
	h *C.ztcl
	// The writer of SetOutput.
	setOutput cgo.Handle
	// The writer of SetErrorOutput.
	setErrorOutput cgo.Handle
}

//export ztclGoOutput
func ztclGoOutput(ctx C.uintptr_t, bytes *C.char, n C.size_t) {
	w := cgo.Handle(ctx).Value().(io.Writer)
	w.Write(C.GoBytes(unsafe.Pointer(bytes), C.int(n)))
}

// New makes an interpreter of Tcl 9.1, with no capability, no compute
// limit, and a memory limit of 2 GiB.
func New() (*Interp, error) {
	h := C.ztcl_new()
	if h == nil {
		return nil, errors.New("ztcl: out of memory")
	}
	return &Interp{h: h}, nil
}

// Close frees the interpreter.
func (in *Interp) Close() {
	if in.h == nil {
		return
	}
	C.ztcl_delete(in.h)
	in.h = nil
	if in.setOutput != 0 {
		in.setOutput.Delete()
		in.setOutput = 0
	}
	if in.setErrorOutput != 0 {
		in.setErrorOutput.Delete()
		in.setErrorOutput = 0
	}
}

// SetOutput sends the text of puts to w. With none, the text is lost.
func (in *Interp) SetOutput(w io.Writer) {
	if in.h == nil {
		return
	}
	var ctx cgo.Handle
	if w != nil {
		ctx = cgo.NewHandle(w)
	}
	C.ztcl_go_set_output(in.h, C.uintptr_t(ctx))
	if in.setOutput != 0 {
		in.setOutput.Delete()
	}
	in.setOutput = ctx
}

// SetErrorOutput sends the text of puts stderr to w. With none, it goes to
// the writer of SetOutput.
func (in *Interp) SetErrorOutput(w io.Writer) {
	if in.h == nil {
		return
	}
	var ctx cgo.Handle
	if w != nil {
		ctx = cgo.NewHandle(w)
	}
	C.ztcl_go_set_error_output(in.h, C.uintptr_t(ctx))
	if in.setErrorOutput != 0 {
		in.setErrorOutput.Delete()
	}
	in.setErrorOutput = ctx
}

// SetTclVersion sets the Tcl level: "8.6", "9.0", or "9.1".
func (in *Interp) SetTclVersion(v string) error {
	if in.h == nil {
		return ErrClosed
	}
	vC := C.CString(v)
	defer C.free(unsafe.Pointer(vC))
	switch C.ztcl_set_tcl_version(in.h, vC, C.size_t(len(v))) {
	case 0:
		return nil
	case 1:
		return errors.New("ztcl: no Tcl level " + v)
	default:
		return errors.New("ztcl: out of memory")
	}
}

// SetComputeLimit sets the compute units that the scripts can use.
func (in *Interp) SetComputeLimit(units uint64) {
	if in.h == nil {
		return
	}
	C.ztcl_set_compute_limit(in.h, C.uint64_t(units))
}

// ComputeLeft gives the compute units that the scripts can still use.
func (in *Interp) ComputeLeft() uint64 {
	if in.h == nil {
		return 0
	}
	return uint64(C.ztcl_compute_left(in.h))
}

// SetMemLimit sets the memory limit in bytes.
func (in *Interp) SetMemLimit(bytes uint) {
	if in.h == nil {
		return
	}
	C.ztcl_set_mem_limit(in.h, C.size_t(bytes))
}

// SetRoot turns on the file commands and the file channels in the folder
// dir, the root folder of the scripts. A build with no file layer cannot
// open it.
func (in *Interp) SetRoot(dir string) error {
	if in.h == nil {
		return ErrClosed
	}
	dirC := C.CString(dir)
	defer C.free(unsafe.Pointer(dirC))
	switch C.ztcl_set_root(in.h, dirC, C.size_t(len(dir))) {
	case 0:
		return nil
	case 1:
		return errors.New("ztcl: cannot open the folder " + dir)
	default:
		return errors.New("ztcl: out of memory")
	}
}

// Allow turns on the capabilities of a list of names with commas, such as
// "event,package", as the flag --allow of the ztcl program does. clock and
// event get the clock of the host, in UTC, and channels makes stdin,
// stdout, and stderr channels on the descriptors 0, 1, and 2 of the
// process. file and channels give the files of the host when there is no
// root of SetRoot. exec and env get a copy of the environment of the
// process. A capability gives a script that power of the host: exec gives
// it the power of the user. A build with no file layer knows no name of the
// host.
func (in *Interp) Allow(names string) error {
	if in.h == nil {
		return ErrClosed
	}
	namesC := C.CString(names)
	defer C.free(unsafe.Pointer(namesC))
	switch C.ztcl_allow(in.h, namesC, C.size_t(len(names))) {
	case 0:
		return nil
	case 1:
		return errors.New("ztcl: unknown capability in " + names)
	default:
		return errors.New("ztcl: out of memory")
	}
}

// Eval runs script and gives its result, or the message of its error.
func (in *Interp) Eval(script string) (string, error) {
	if in.h == nil {
		return "", ErrClosed
	}
	scriptC := C.CString(script)
	defer C.free(unsafe.Pointer(scriptC))
	rc := C.ztcl_eval(in.h, scriptC, C.size_t(len(script)))
	var n C.size_t
	r := C.ztcl_result(in.h, &n)
	text := C.GoStringN(r, C.int(n))
	if rc != 0 {
		return "", &Error{Message: text}
	}
	return text, nil
}

// HasJit tells whether the build has the JIT. An iOS build has none.
func HasJit() bool { return C.ztcl_has_jit() != 0 }

// Version gives the version of ztcl.
func Version() string { return C.GoString(C.ztcl_version()) }
