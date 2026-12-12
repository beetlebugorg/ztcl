// Package ztcl gives commands of ztcl in Go (ztcl#2379).
//
// `ztcl build` compiles a Go package of a project with GOOS=wasip1
// GOARCH=wasm and -buildmode=c-shared, puts the module in the program,
// and loads it at start with the wasm engine of ztcl, as a C package of
// `ztcl::wasm package`. This package is the side of the module: it
// speaks the ABI of those packages (src/wasmrt/cext.zig) with
// go:wasmexport and go:wasmimport, and exports ztcl_sdk_text, so each
// value crosses as text.
//
//	package main
//
//	import "github.com/beetlebugorg/ztcl/sdk/go"
//
//	func init() {
//		ztcl.Command("greet", func(args []string) (string, error) {
//			return "hello " + strings.Join(args, " "), nil
//		})
//	}
//
//	func main() {}
//
// The commands go in the namespace that loads the module: ::go for
// `ztcl build`, so Tcl calls `go::greet World`. A command gets its
// arguments with no command name.
//
// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause
package ztcl

import (
	"errors"
	"unsafe"
)

// arg is the record of a value that crosses the boundary: the layout of
// Arg of src/cext/host.zig. Kind 0 is text: bits is its address.
type arg struct {
	kind uint32
	len  uint32
	bits uint64
}

// Func is a command: it gets the words after the name of the command.
type Func func(args []string) (string, error)

var (
	pending  []string
	commands []Func
	// The memory that the host reads and writes. The collector of Go
	// moves no object, and these globals keep them alive.
	reply     arg
	result    arg
	replyText []byte
	buf       []byte
	args      []arg
	inited    bool
)

// The handle of the interp of the module.
const interp = 1

//go:wasmimport ztcl cmd_create
func cmdCreate(handle uint32, id uint32, name unsafe.Pointer, n uint32) int32

//go:wasmimport ztcl eval
func hostEval(handle uint32, script unsafe.Pointer, n uint32, flags int32) int32

// Command registers f under name in the namespace that loads the
// module. Call it in init, or in a command.
func Command(name string, f Func) {
	commands = append(commands, f)
	pending = append(pending, name)
	if inited {
		create()
	}
}

// create gives each pending command to the host.
func create() {
	ns, _ := Eval("namespace current")
	for len(pending) > 0 {
		id := len(commands) - len(pending)
		name := pending[0]
		pending = pending[1:]
		full := name
		if len(name) < 2 || name[:2] != "::" {
			if ns == "::" {
				full = "::" + name
			} else {
				full = ns + "::" + name
			}
		}
		t := toTcl(full)
		cmdCreate(interp, uint32(id), ptr(t), uint32(len(t)))
	}
}

// Eval runs a Tcl script in the interpreter and gives its result, or
// its error.
func Eval(script string) (string, error) {
	t := toTcl(script)
	code := hostEval(interp, ptr(t), uint32(len(t)), 0)
	text := textOf(&reply)
	if code == 0 {
		return text, nil
	}
	return "", errors.New(text)
}

func ptr(b []byte) unsafe.Pointer {
	if len(b) == 0 {
		return nil
	}
	return unsafe.Pointer(&b[0])
}

func addr(p unsafe.Pointer) uint32 { return uint32(uintptr(p)) }

// toTcl gives the modified UTF-8 of Tcl: U+0000 is C0 80.
func toTcl(s string) []byte {
	out := make([]byte, 0, len(s))
	for i := 0; i < len(s); i++ {
		if s[i] == 0 {
			out = append(out, 0xc0, 0x80)
		} else {
			out = append(out, s[i])
		}
	}
	return out
}

func fromTcl(b []byte) string {
	out := make([]byte, 0, len(b))
	for i := 0; i < len(b); i++ {
		if b[i] == 0xc0 && i+1 < len(b) && b[i+1] == 0x80 {
			out = append(out, 0)
			i++
		} else {
			out = append(out, b[i])
		}
	}
	return string(out)
}

func textOf(a *arg) string {
	if a.len == 0 {
		return ""
	}
	return fromTcl(unsafe.Slice((*byte)(unsafe.Pointer(uintptr(a.bits))), a.len))
}

// setText points the record r at the text t, which keep holds.
func setText(r *arg, keep *[]byte, t string) {
	*keep = toTcl(t)
	var p uint32
	if len(*keep) > 0 {
		p = addr(unsafe.Pointer(&(*keep)[0]))
	}
	*r = arg{kind: 0, len: uint32(len(*keep)), bits: uint64(p)}
}

//go:wasmexport ztcl_sdk_text
func sdkText() {}

//go:wasmexport ztcl_cext_reply
func cextReply() uint32 { return addr(unsafe.Pointer(&reply)) }

//go:wasmexport ztcl_cext_result
func cextResult(ip uint32) uint32 { return addr(unsafe.Pointer(&result)) }

//go:wasmexport ztcl_cext_interp
func cextInterp(handle uint32) uint32 { return handle }

//go:wasmexport ztcl_cext_buf
func cextBuf(n uint32) uint32 {
	if n == 0 {
		n = 1
	}
	if uint32(len(buf)) < n {
		buf = make([]byte, n)
	}
	return addr(unsafe.Pointer(&buf[0]))
}

//go:wasmexport ztcl_cext_args
func cextArgs(n uint32) uint32 {
	if n == 0 {
		n = 1
	}
	if uint32(len(args)) < n {
		args = make([]arg, n)
	}
	return addr(unsafe.Pointer(&args[0]))
}

//go:wasmexport ztcl_cext_dispatch
func cextDispatch(id uint32, argc uint32) int32 {
	// The words leave the buffer before the command runs: an eval in it
	// writes the buffer again. Word 0 is the name of the command.
	words := make([]string, 0, argc)
	for i := uint32(1); i < argc; i++ {
		words = append(words, textOf(&args[i]))
	}
	text, err := run(commands[id], words)
	if err != nil {
		setText(&reply, &replyText, err.Error())
		return 1
	}
	setText(&reply, &replyText, text)
	return 0
}

// run calls f, and gives a panic as an error.
func run(f Func, words []string) (text string, err error) {
	defer func() {
		if r := recover(); r != nil {
			switch v := r.(type) {
			case error:
				err = v
			case string:
				err = errors.New(v)
			default:
				err = errors.New("panic in a command of Go")
			}
		}
	}()
	return f(words)
}

var resultText []byte

//go:wasmexport Ztcl_Init
func initPkg(ip uint32) int32 {
	inited = true
	create()
	setText(&result, &resultText, "")
	return 0
}
