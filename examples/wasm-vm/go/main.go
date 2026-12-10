// A WebAssembly module in Go (TinyGo) that starts a Linux guest through
// the import family `vm` of ztcl::wasm::host (wit/host/vm.wit), runs a command
// in it, prints the output, and deletes the guest.
//
// Build: tinygo build -target=wasm-unknown -opt=z -no-debug -o vm-go.wasm .
//
// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause
package main

import (
	"encoding/binary"
	"fmt"
	"unsafe"
)

//go:wasmimport vm last_error
func vmLastError(buf unsafe.Pointer, cap int32) int32

//go:wasmimport vm create
func vmCreate(opts unsafe.Pointer, n int32) int32

//go:wasmimport vm start
func vmStart(g int32) int32

//go:wasmimport vm exec
func vmExec(g int32, argv unsafe.Pointer, argvLen int32, stdin unsafe.Pointer, stdinLen int32, timeoutMs int32) int32

//go:wasmimport vm exit_code
func vmExitCode(g int32) int32

//go:wasmimport vm output
func vmOutput(g int32, stream int32, buf unsafe.Pointer, cap int32) int32

//go:wasmimport vm delete
func vmDelete(g int32) int32

//go:wasmimport env print
func hostPrint(ptr unsafe.Pointer, n int32)

// Error is an error of the family: the code and the text of last_error.
type Error struct {
	Code int32
	Text string
}

func (e *Error) Error() string { return fmt.Sprintf("error %d: %s", e.Code, e.Text) }

// check gives the value of a call, or its error.
func check(r int32) (int32, error) {
	if r >= 0 {
		return r, nil
	}
	return 0, &Error{r, string(readBuf(func(p unsafe.Pointer, c int32) int32 { return vmLastError(p, c) }))}
}

// readBuf calls f with a buffer, and again with a larger one when the
// result is longer than the buffer.
func readBuf(f func(unsafe.Pointer, int32) int32) []byte {
	buf := make([]byte, 256)
	for {
		n := f(unsafe.Pointer(unsafe.SliceData(buf)), int32(len(buf)))
		if n < 0 {
			return nil
		}
		if int(n) <= len(buf) {
			return buf[:n]
		}
		buf = make([]byte, n)
	}
}

// words gives a list of words: for each, its length as a 32-bit
// little-endian number, then its bytes.
func words(items ...string) []byte {
	var out []byte
	for _, w := range items {
		out = binary.LittleEndian.AppendUint32(out, uint32(len(w)))
		out = append(out, w...)
	}
	return out
}

// ptr gives the address of the first byte of b, or nil for no bytes.
func ptr(b []byte) unsafe.Pointer {
	if len(b) == 0 {
		return nil
	}
	return unsafe.Pointer(unsafe.SliceData(b))
}

// Guest is a guest of the host.
type Guest int32

// Output is the result of Exec.
type Output struct {
	Exit           int32
	Stdout, Stderr []byte
}

func Create(options ...string) (Guest, error) {
	w := words(options...)
	g, err := check(vmCreate(ptr(w), int32(len(w))))
	return Guest(g), err
}

func (g Guest) Start() error {
	_, err := check(vmStart(int32(g)))
	return err
}

func (g Guest) Exec(stdin []byte, timeoutMs int32, argv ...string) (*Output, error) {
	w := words(argv...)
	if _, err := check(vmExec(int32(g), ptr(w), int32(len(w)), ptr(stdin), int32(len(stdin)), timeoutMs)); err != nil {
		return nil, err
	}
	exit, err := check(vmExitCode(int32(g)))
	if err != nil {
		return nil, err
	}
	out := func(stream int32) []byte {
		return readBuf(func(p unsafe.Pointer, c int32) int32 { return vmOutput(int32(g), stream, p, c) })
	}
	return &Output{exit, out(1), out(2)}, nil
}

func (g Guest) Delete() { vmDelete(int32(g)) }

func say(text string) {
	hostPrint(unsafe.Pointer(unsafe.StringData(text)), int32(len(text)))
}

func main1() error {
	g, err := Create("-memory", "64")
	if err != nil {
		return err
	}
	defer g.Delete()
	if err := g.Start(); err != nil {
		return err
	}
	out, err := g.Exec([]byte("hello from go\n"), 0, "/bin/busybox", "sh", "-c", "/bin/busybox uname -sm; /bin/busybox tr a-z A-Z")
	if err != nil {
		return err
	}
	say(fmt.Sprintf("exit %d\n", out.Exit))
	say(string(out.Stdout))
	say(string(out.Stderr))
	return nil
}

// run is the entry point of the host. It gives 0, or 1 after an error.
//
//export run
func run() int32 {
	if err := main1(); err != nil {
		say(err.Error() + "\n")
		return 1
	}
	return 0
}

func main() {}
