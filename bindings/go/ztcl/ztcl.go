// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause

// Package ztcl is the Go binding of the C API of ztcl (include/ztcl.h).
// An interpreter of Tcl with one capability, clock: no command reaches the
// files, the network, the processes, or the environment of the host, and
// puts goes to the writer of SetOutput. Deny turns clock off, SetRoot turns
// on the files of one folder, and Allow turns on other capabilities. A
// handle is for one thread at a time.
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
extern int ztclGoCommand(uintptr_t ctx, ztcl *h, size_t argc, char **argv, size_t *lens);

static void ztcl_go_output(void *ctx, const char *bytes, size_t len) {
	ztclGoOutput((uintptr_t)ctx, (char *)bytes, len);
}

static int ztcl_go_command(void *ctx, ztcl *h, size_t argc, const char *const *argv, const size_t *lens) {
	return ztclGoCommand((uintptr_t)ctx, h, argc, (char **)argv, (size_t *)lens);
}

static void ztcl_go_set_output(ztcl *h, uintptr_t ctx) {
	ztcl_set_output(h, ctx ? ztcl_go_output : NULL, (void *)ctx);
}

static void ztcl_go_set_error_output(ztcl *h, uintptr_t ctx) {
	ztcl_set_error_output(h, ctx ? ztcl_go_output : NULL, (void *)ctx);
}

static int ztcl_go_register(ztcl *h, const char *name, size_t name_len, uintptr_t ctx) {
	return ztcl_register(h, name, name_len, ztcl_go_command, (void *)ctx);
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

// cBool is the C int of a bool parameter.
func cBool(b bool) C.int {
	if b {
		return 1
	}
	return 0
}

// Command is the function of a command of Register. It gets the words of
// one call, the name of the command first, and gives the result of the
// command, or an error whose text is the message of the Tcl error.
type Command func(args []string) (string, error)

// ErrClosed is the error of a call on a closed interpreter.
var ErrClosed = errors.New("ztcl: the interpreter is closed")

// Interp is one interpreter. It is for one goroutine at a time.
type Interp struct {
	h *C.ztcl
	// The writer of SetOutput.
	setOutput cgo.Handle
	// The writer of SetErrorOutput.
	setErrorOutput cgo.Handle
	// The functions of Register, freed by Close.
	register []cgo.Handle
}

//export ztclGoOutput
func ztclGoOutput(ctx C.uintptr_t, bytes *C.char, n C.size_t) {
	w := cgo.Handle(ctx).Value().(io.Writer)
	w.Write(C.GoBytes(unsafe.Pointer(bytes), C.int(n)))
}

//export ztclGoCommand
func ztclGoCommand(ctx C.uintptr_t, h *C.ztcl, argc C.size_t, argv **C.char, lens *C.size_t) C.int {
	f := cgo.Handle(ctx).Value().(Command)
	n := int(argc)
	ps := unsafe.Slice(argv, n)
	ls := unsafe.Slice(lens, n)
	args := make([]string, n)
	for i := range args {
		args[i] = C.GoStringN(ps[i], C.int(ls[i]))
	}
	text, err := f(args)
	rc := C.int(0)
	if err != nil {
		text = err.Error()
		rc = 1
	}
	cs := C.CString(text)
	defer C.free(unsafe.Pointer(cs))
	C.ztcl_set_result(h, cs, C.size_t(len(text)))
	return rc
}

// result gives the text of the last call: a value or the message of an
// error.
func (in *Interp) result() string {
	var n C.size_t
	r := C.ztcl_result(in.h, &n)
	return C.GoStringN(r, C.int(n))
}

// New makes an interpreter of Tcl 9.1, with the capability clock, no
// compute limit, and a memory limit of 2 GiB.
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
	for _, c := range in.register {
		c.Delete()
	}
	in.register = nil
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

// SetClockPrecision sets the step of the times of clock and time in
// microseconds: 1, the default, is the full precision of the host, and 1000
// makes clock clicks and time give multiples of 1 ms, for scripts that are
// not trusted.
func (in *Interp) SetClockPrecision(microseconds uint64) {
	if in.h == nil {
		return
	}
	C.ztcl_set_clock_precision(in.h, C.uint64_t(microseconds))
}

// SetWaitLimit sets the most wall time that one vwait, update, or after,
// one read or write of a pipe or a socket, one lookup of a name, one
// connect, or one TLS handshake can wait, or 0 for no limit, the default.
// It holds for each child interpreter too. A wait past it ends with a Tcl
// error, with the error code TCL LIMIT WAIT, so the host gets its thread
// back.
func (in *Interp) SetWaitLimit(microseconds uint64) {
	if in.h == nil {
		return
	}
	C.ztcl_set_wait_limit(in.h, C.uint64_t(microseconds))
}

// SetChildHeap gives each child that interp create makes after the call a
// heap of its own when own is true, and its children get the flag too. The
// memory count of such a child, and its limit of interp limit memory, then
// depend only on its own scripts: the garbage of the parent does not move
// them. Values pass between the heaps as copies. interp share and interp
// transfer pass a channel between two heaps. The default, false, puts each
// child on the heap of its parent, where interp limit memory counts pages
// that the collector of the parent keeps, and the step at which a child
// stops can change with the garbage of the parent.
func (in *Interp) SetChildHeap(own bool) {
	if in.h == nil {
		return
	}
	C.ztcl_set_child_heap(in.h, cBool(own))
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
// "event,package", as the flag --allow of the ztcl program does. clock is
// on by default, with the clock and the zones of the system (Deny turns it
// off). event gets the clock of the host, and channels makes stdin, stdout,
// and stderr channels on the descriptors 0, 1, and 2 of the process. file
// and channels give the files of the host when there is no root of SetRoot.
// exec and env get a copy of the environment of the process. A capability
// gives a script that power of the host: exec gives it the power of the
// user. A build with no file layer knows no name of the host.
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

// Deny turns off the capabilities of a list of names with commas, as the
// flag --deny of the ztcl program does. clock is on in a new interpreter:
// deny "clock" before the first script makes the output of a script depend
// only on the script and its inputs.
func (in *Interp) Deny(names string) error {
	if in.h == nil {
		return ErrClosed
	}
	namesC := C.CString(names)
	defer C.free(unsafe.Pointer(namesC))
	switch C.ztcl_deny(in.h, namesC, C.size_t(len(names))) {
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
	text := in.result()
	if rc != 0 {
		return "", &Error{Message: text}
	}
	return text, nil
}

// ErrorInfo gives the trace of the last error, the value of errorInfo.
func (in *Interp) ErrorInfo() string {
	if in.h == nil {
		return ""
	}
	var n C.size_t
	r := C.ztcl_error_info(in.h, &n)
	return C.GoStringN(r, C.int(n))
}

// SetVar sets the variable name to value. A name can have a namespace, or
// an element of an array, as a(k).
func (in *Interp) SetVar(name string, value string) error {
	if in.h == nil {
		return ErrClosed
	}
	nameC := C.CString(name)
	defer C.free(unsafe.Pointer(nameC))
	valueC := C.CString(value)
	defer C.free(unsafe.Pointer(valueC))
	switch C.ztcl_set_var(in.h, nameC, C.size_t(len(name)), valueC, C.size_t(len(value))) {
	case 0:
		return nil
	case 1:
		return &Error{Message: in.result()}
	default:
		return errors.New("ztcl: out of memory")
	}
}

// GetVar gives the value of the variable name, or an error when it does not
// exist.
func (in *Interp) GetVar(name string) (string, error) {
	if in.h == nil {
		return "", ErrClosed
	}
	nameC := C.CString(name)
	defer C.free(unsafe.Pointer(nameC))
	rc := C.ztcl_get_var(in.h, nameC, C.size_t(len(name)))
	text := in.result()
	if rc != 0 {
		return "", &Error{Message: text}
	}
	return text, nil
}

// Register makes the command name, which calls f with the words of each
// call, the name of the command first. f gives the result of the command,
// or an error with its message. f can call Eval. A command of the same name
// goes.
func (in *Interp) Register(name string, f Command) error {
	if in.h == nil {
		return ErrClosed
	}
	nameC := C.CString(name)
	defer C.free(unsafe.Pointer(nameC))
	ctx := cgo.NewHandle(f)
	if C.ztcl_go_register(in.h, nameC, C.size_t(len(name)), C.uintptr_t(ctx)) != 0 {
		ctx.Delete()
		return errors.New("ztcl: out of memory")
	}
	in.register = append(in.register, ctx)
	return nil
}

// HasJit tells whether the build has the JIT. An iOS build has none.
func HasJit() bool { return C.ztcl_has_jit() != 0 }

// WasmGuardPages turns on guard pages for the memories of WebAssembly in
// the process, and gives whether the system has them (Linux on x86-64 and
// arm64, and arm64 macOS). The JIT code then has no bounds checks, and a
// handler of SIGSEGV and SIGBUS makes an access past the end of a memory a
// trap. It sends each other fault to the handler that was there before.
// They are off by default, so the library installs no signal handler unless
// the embedder calls this. Call it before the first module. A signal
// handler that the embedder installs after this call must send the faults
// that it does not handle to the handler before it.
func WasmGuardPages() bool { return C.ztcl_wasm_guard_pages() != 0 }

// Version gives the version of ztcl.
func Version() string { return C.GoString(C.ztcl_version()) }
