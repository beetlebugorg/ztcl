// The battery example of docs/modules/wasm-device.md in Go, with the import
// family `info` of ztcl::wasm::host. Build it with
// `GOOS=wasip1 GOARCH=wasm go build -buildmode=c-shared -o go.wasm main.go`,
// then run `ztcl --allow package,file,channels,event,device,clock --fake-device host.tcl go`. The runtime of Go reads the clock of WASI.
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

//go:wasmimport info battery_level
func batteryLevel() int32

//go:wasmimport info watch
func watch(what, cb int32) int32

//go:wasmimport info event_f64
func eventF64(key unsafe.Pointer, len uint32) float64

const battery = 1

func number(key string) float64 {
	return eventF64(unsafe.Pointer(unsafe.StringData(key)), uint32(len(key)))
}

//go:wasmexport app_init
func appInit() {
	level := batteryLevel()
	if level < 0 {
		say("no battery level")
		return
	}
	say("now " + strconv.Itoa(int(level)) + " %")
	// watched: battery = 0, network = 1
	watch(0, battery)
}

//go:wasmexport app_event
func appEvent(cb int32) {
	if cb == battery {
		say("changed to " + num(number("level")) + " %")
	}
}
