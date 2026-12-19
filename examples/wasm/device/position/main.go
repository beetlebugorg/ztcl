// The position example of docs/modules/wasm-device.md in Go, with the import
// family `location` of ztcl::wasm::host. Build it with
// `GOOS=wasip1 GOARCH=wasm go build -buildmode=c-shared -o go.wasm main.go`,
// then run `ztcl --allow package,file,channels,event,location,clock --fake-device host.tcl go`. The runtime of Go reads the clock of WASI.
// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause

package main

import (
	"strconv"
	"unsafe"
)

//go:wasmimport tk log
func tkLog(ptr unsafe.Pointer, len uint32)

func say(text string) {
	tkLog(unsafe.Pointer(unsafe.StringData(text)), uint32(len(text)))
}

func num(f float64) string {
	return strconv.FormatFloat(f, 'f', -1, 64)
}

// A module of Go needs a main; the host calls _initialize, then the exports.
func main() {}

//go:wasmimport location get
func get(accuracy int32, timeoutMs uint32, cb int32) int32

//go:wasmimport location event_f64
func eventF64(key unsafe.Pointer, len uint32) float64

//go:wasmimport location event_str
func eventStr(key unsafe.Pointer, len uint32, buf unsafe.Pointer, cap uint32) int32

const fix = 1

func number(key string) float64 {
	return eventF64(unsafe.Pointer(unsafe.StringData(key)), uint32(len(key)))
}

func text(key string) string {
	var buf [64]byte
	n := eventStr(unsafe.Pointer(unsafe.StringData(key)), uint32(len(key)), unsafe.Pointer(&buf[0]), uint32(len(buf)))
	if n < 0 {
		return ""
	}
	return string(buf[:min(int(n), len(buf))])
}

//go:wasmexport app_init
func appInit() {
	// accuracy: best = 0; at most 10 s. The OS asks for the permission.
	get(0, 10_000, fix)
}

//go:wasmexport app_event
func appEvent(cb int32) {
	if cb != fix {
		return
	}
	lat := number("latitude")
	if lat != lat {
		say("no position: " + text("error"))
		return
	}
	say("at " + num(lat) + ", " + num(number("longitude")) + ", within " + num(number("accuracy")) + " m")
}
