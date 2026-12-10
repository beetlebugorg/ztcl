// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause

package speech

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// TestSample needs ZTCL_SPEECH_MODEL: a model folder with sample.wav.
func TestSample(t *testing.T) {
	dir := os.Getenv("ZTCL_SPEECH_MODEL")
	if dir == "" {
		t.Skip("ZTCL_SPEECH_MODEL is not set")
	}
	m, err := LoadDir(dir)
	if err != nil {
		t.Fatal(err)
	}
	defer m.Close()
	wav, err := os.ReadFile(filepath.Join(dir, "sample.wav"))
	if err != nil {
		t.Fatal(err)
	}
	text, err := m.TranscribeWAV(wav, &Options{Language: "en", Threads: 8})
	if err != nil {
		t.Fatal(err)
	}
	t.Log(text)
	if want := os.Getenv("ZTCL_SPEECH_EXPECT"); want != "" && !strings.Contains(text, want) {
		t.Fatalf("the text %q has no %q", text, want)
	}
	if _, err := m.TranscribeWAV(wav, &Options{Language: "xx"}); err != Error(8) {
		t.Fatalf("a bad language gave %v", err)
	}
}

func TestBadFolder(t *testing.T) {
	if _, err := LoadDir("/no/such/folder"); err == nil {
		t.Fatal("no error")
	}
}

// TestStream feeds the sample in blocks of 20 ms and needs ZTCL_SPEECH_MODEL.
func TestStream(t *testing.T) {
	dir := os.Getenv("ZTCL_SPEECH_MODEL")
	if dir == "" {
		t.Skip("ZTCL_SPEECH_MODEL is not set")
	}
	m, err := LoadDir(dir)
	if err != nil {
		t.Fatal(err)
	}
	defer m.Close()
	s, err := m.Stream(nil, &Options{Language: "en", Threads: 8})
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	// A tone of 1 s between silences: the stream gives no error.
	x := make([]float32, 48000)
	for i := 16000; i < 32000; i++ {
		x[i] = 0.3 * float32((i/20)%2*2-1)
	}
	for i := 0; i < len(x); i += 320 {
		if err := s.Feed(x[i : i+320]); err != nil {
			t.Fatal(err)
		}
	}
	if err := s.Flush(); err != nil {
		t.Fatal(err)
	}
	for {
		r, ok, err := s.Next(0)
		if err != nil {
			t.Fatal(err)
		}
		if !ok {
			break
		}
		t.Log(r.Final, r.Text)
	}
}
