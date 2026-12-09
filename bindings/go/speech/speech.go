// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause

// Package speech is the Go binding of ztcl::speech: a speech-to-text
// model of ztcl, through the C ABI of libztcl-speech
// (bindings/c/ztcl/speech.h). Build the library with
// `zig build libspeech` and give its folder to cgo, for example
// CGO_LDFLAGS="-L$PWD/zig-out/lib -Wl,-rpath,$PWD/zig-out/lib".
package speech

/*
#cgo CFLAGS: -I${SRCDIR}/../../c
#cgo LDFLAGS: -lztcl-speech
#include <stdlib.h>
#include "ztcl/speech.h"
*/
import "C"

import (
	"errors"
	"runtime"
	"unsafe"
)

// Error is a status of the C ABI.
type Error int

func (e Error) Error() string { return C.GoString(C.ztcl_speech_status_text(C.int(e))) }

// ErrClosed is the error of a call on a closed model.
var ErrClosed = errors.New("speech: the model is closed")

func check(rc C.int) error {
	if rc == 0 {
		return nil
	}
	return Error(rc)
}

// Options of a transcript. The zero value detects the language, keeps
// the words as spoken, and uses one thread.
type Options struct {
	Language string // "en", ...; "" detects the language
	Mode     string // "verbatim" ("") or "clean"
	Threads  int
}

// Segment is the text of one chunk of at most 35 seconds.
type Segment struct {
	Start, End float64 // seconds
	Text       string
}

// Model is a loaded speech model.
type Model struct {
	m *C.ztcl_speech
}

// LoadDir loads the model folder dir: config.json, tokenizer.json, and
// model.safetensors (mapped read-only).
func LoadDir(dir string) (*Model, error) {
	cs := C.CString(dir)
	defer C.free(unsafe.Pointer(cs))
	var m *C.ztcl_speech
	if err := check(C.ztcl_speech_load_dir(cs, &m)); err != nil {
		return nil, err
	}
	model := &Model{m: m}
	runtime.SetFinalizer(model, (*Model).Close)
	return model, nil
}

// Close frees the model. A second Close does nothing.
func (m *Model) Close() error {
	if m.m != nil {
		C.ztcl_speech_close(m.m)
		m.m = nil
	}
	return nil
}

// Family gives the model family, such as "cohere_asr_v2".
func (m *Model) Family() string { return C.GoString(C.ztcl_speech_family(m.m)) }

// Parameters gives the count of parameters of the weights.
func (m *Model) Parameters() uint64 { return uint64(C.ztcl_speech_parameters(m.m)) }

// cOptions holds the C strings of o until free.
type cOptions struct {
	o    C.ztcl_speech_options
	strs []*C.char
}

func newOptions(o *Options) *cOptions {
	c := &cOptions{}
	if o == nil {
		return c
	}
	if o.Language != "" {
		s := C.CString(o.Language)
		c.strs = append(c.strs, s)
		c.o.language = s
	}
	if o.Mode != "" {
		s := C.CString(o.Mode)
		c.strs = append(c.strs, s)
		c.o.mode = s
	}
	c.o.threads = C.uint32_t(o.Threads)
	return c
}

func (c *cOptions) free() {
	for _, s := range c.strs {
		C.free(unsafe.Pointer(s))
	}
}

func takeText(text *C.char, n C.size_t) string {
	s := C.GoStringN(text, C.int(n))
	C.ztcl_speech_free_text(text, n)
	return s
}

// TranscribeWAV gives the text of the bytes of a WAV file.
func (m *Model) TranscribeWAV(wav []byte, o *Options) (string, error) {
	if m.m == nil {
		return "", ErrClosed
	}
	co := newOptions(o)
	defer co.free()
	var text *C.char
	var n C.size_t
	var p unsafe.Pointer
	if len(wav) > 0 {
		p = C.CBytes(wav)
		defer C.free(p)
	}
	err := check(C.ztcl_speech_transcribe_wav(m.m, p, C.size_t(len(wav)), &co.o, &text, &n))
	runtime.KeepAlive(m)
	if err != nil {
		return "", err
	}
	return takeText(text, n), nil
}

// Transcribe gives the text of mono samples from -1 to 1 at rate Hz
// (0 means 16000).
func (m *Model) Transcribe(samples []float32, rate int, o *Options) (string, error) {
	if m.m == nil {
		return "", ErrClosed
	}
	co := newOptions(o)
	defer co.free()
	var text *C.char
	var n C.size_t
	var p *C.float
	if len(samples) > 0 {
		p = (*C.float)(unsafe.Pointer(&samples[0]))
	}
	err := check(C.ztcl_speech_transcribe(m.m, p, C.size_t(len(samples)), C.uint32_t(rate), &co.o, &text, &n))
	runtime.KeepAlive(samples)
	runtime.KeepAlive(m)
	if err != nil {
		return "", err
	}
	return takeText(text, n), nil
}

// CanTimeWords reports whether Words works on the model.
func (m *Model) CanTimeWords() bool { return m.m != nil && C.ztcl_speech_can_time_words(m.m) != 0 }

// Words gives each word of the samples with its start and end.
func (m *Model) Words(samples []float32, rate int, o *Options) ([]Segment, error) {
	return m.segs(samples, rate, o, true)
}

// Segments gives one segment for each chunk of the samples.
func (m *Model) Segments(samples []float32, rate int, o *Options) ([]Segment, error) {
	return m.segs(samples, rate, o, false)
}

func (m *Model) segs(samples []float32, rate int, o *Options, words bool) ([]Segment, error) {
	if m.m == nil {
		return nil, ErrClosed
	}
	co := newOptions(o)
	defer co.free()
	var list *C.ztcl_speech_segment
	var count C.size_t
	var p *C.float
	if len(samples) > 0 {
		p = (*C.float)(unsafe.Pointer(&samples[0]))
	}
	var rc C.int
	if words {
		rc = C.ztcl_speech_words(m.m, p, C.size_t(len(samples)), C.uint32_t(rate), &co.o, &list, &count)
	} else {
		rc = C.ztcl_speech_segments(m.m, p, C.size_t(len(samples)), C.uint32_t(rate), &co.o, &list, &count)
	}
	err := check(rc)
	runtime.KeepAlive(samples)
	runtime.KeepAlive(m)
	if err != nil {
		return nil, err
	}
	defer C.ztcl_speech_free_segments(list, count)
	segs := unsafe.Slice(list, int(count))
	out := make([]Segment, len(segs))
	for i, s := range segs {
		out[i] = Segment{Start: float64(s.start), End: float64(s.end), Text: C.GoStringN(s.text, C.int(s.len))}
	}
	return out, nil
}

// StreamConfig sets a live stream. A zero field has its default: 16000
// Hz, a pass each 600 ms, and an endpoint after 300 ms of silence.
type StreamConfig struct {
	Rate      int
	StepMs    int
	SilenceMs int
}

// Result is a text of a stream. A partial text can change; a final text
// does not.
type Result struct {
	Final      bool
	Start, End float64 // seconds of the stream
	Text       string
}

// Stream is a live transcript of samples, as from a microphone. A worker
// thread decodes the audio, so Feed does not wait for it.
type Stream struct {
	s *C.ztcl_speech_stream
}

// Stream opens a live stream on the model. Close each stream before the
// model.
func (m *Model) Stream(c *StreamConfig, o *Options) (*Stream, error) {
	if m.m == nil {
		return nil, ErrClosed
	}
	var cc C.ztcl_speech_stream_config
	if c != nil {
		cc.rate = C.uint32_t(c.Rate)
		cc.step_ms = C.uint32_t(c.StepMs)
		cc.silence_ms = C.uint32_t(c.SilenceMs)
	}
	co := newOptions(o)
	defer co.free()
	var s *C.ztcl_speech_stream
	if err := check(C.ztcl_speech_stream_open(m.m, &cc, &co.o, &s)); err != nil {
		return nil, err
	}
	return &Stream{s: s}, nil
}

// Feed adds mono samples at the rate of the config.
func (s *Stream) Feed(samples []float32) error {
	if len(samples) == 0 {
		return nil
	}
	rc := C.ztcl_speech_stream_feed(s.s, (*C.float)(unsafe.Pointer(&samples[0])), C.size_t(len(samples)))
	runtime.KeepAlive(samples)
	return check(rc)
}

// Flush ends the utterance at the end of the samples, and waits for its
// text.
func (s *Stream) Flush() error { return check(C.ztcl_speech_stream_flush(s.s)) }

// Next gives the next result, after a wait of at most timeoutMs. ok is
// false when no result came.
func (s *Stream) Next(timeoutMs int) (r Result, ok bool, err error) {
	var cr C.ztcl_speech_stream_result
	var got C.int
	if err = check(C.ztcl_speech_stream_next(s.s, C.uint32_t(timeoutMs), &cr, &got)); err != nil || got == 0 {
		return
	}
	r = Result{Final: cr.final != 0, Start: float64(cr.start), End: float64(cr.end), Text: takeText(cr.text, cr.len)}
	return r, true, nil
}

// Close stops the worker and frees the stream.
func (s *Stream) Close() {
	if s.s != nil {
		C.ztcl_speech_stream_close(s.s)
		s.s = nil
	}
}
