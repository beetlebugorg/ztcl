// The motion example of docs/modules/wasm-device.md in Go, with the import
// family `motion` of ztcl::wasm::host. Build it with
// `GOOS=wasip1 GOARCH=wasm go build -buildmode=c-shared -o go.wasm main.go`,
// then run `ztcl --allow package,file,channels,event,sensors,clock --fake-device host.tcl go`. The runtime of Go reads the clock of WASI.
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

//go:wasmimport motion has
func has(kind int32) int32

//go:wasmimport motion watch
func watch(kind int32, intervalMs uint32, cb int32) int32

//go:wasmimport motion cancel
func cancel(h int32) int32

//go:wasmimport motion event_f64
func eventF64(key unsafe.Pointer, len uint32) float64

// kind: accelerometer = 0, gyroscope = 1, rotation = 2, heading = 3
const heading = 3

var handle, count int32

//go:wasmexport app_init
func appInit() {
	if has(heading) != 1 {
		say("no compass")
		return
	}
	handle = watch(heading, 100, 1)
}

//go:wasmexport app_event
func appEvent(cb int32) {
	key := "magnetic"
	say("heading " + num(eventF64(unsafe.Pointer(unsafe.StringData(key)), uint32(len(key)))) + "\u00b0")
	count++
	if count == 3 {
		cancel(handle)
	}
}
