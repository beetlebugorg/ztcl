// The sound example of docs/modules/wasm-device.md in Go, with the import
// family `audio` of ztcl::wasm::host. Build it with
// `GOOS=wasip1 GOARCH=wasm go build -buildmode=c-shared -o go.wasm main.go`,
// then run `ztcl --allow package,file,channels,event,audio,clock --fake-device host.tcl go`. The runtime of Go reads the clock of WASI.
// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause

package main

import (
	_ "embed"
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

//go:wasmimport audio set_session
func setSession(session int32) int32

//go:wasmimport audio play
func play(data unsafe.Pointer, len uint32, volume float64, plays uint32, cb int32) int32

//go:wasmimport audio event_str
func eventStr(key unsafe.Pointer, len uint32, buf unsafe.Pointer, cap uint32) int32

// A WAV file next to the source, in the module.
//
//go:embed src/ding.wav
var ding string

//go:wasmexport app_init
func appInit() {
	// session: ambient = 0, playback = 1, solo = 2
	setSession(0)
	if play(unsafe.Pointer(unsafe.StringData(ding)), uint32(len(ding)), 0.8, 1, 1) < 0 {
		say("the sound did not play")
	}
}

//go:wasmexport app_event
func appEvent(cb int32) {
	var buf [16]byte
	key := "status"
	n := eventStr(unsafe.Pointer(unsafe.StringData(key)), uint32(len(key)), unsafe.Pointer(&buf[0]), uint32(len(buf)))
	if n > 0 {
		say("the sound ended: " + string(buf[:min(int(n), len(buf))]))
	}
}
