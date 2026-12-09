// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause
//! The Rust binding of `ztcl::speech`: a speech-to-text model of ztcl,
//! through the C ABI of libztcl-speech (bindings/c/ztcl/speech.h).

use std::ffi::{c_char, c_int, c_void, CStr, CString};
use std::fmt;
use std::path::Path;

#[repr(C)]
struct RawModel {
    _private: [u8; 0],
}

#[repr(C)]
struct RawStream {
    _private: [u8; 0],
}

#[repr(C)]
struct RawStreamConfig {
    rate: u32,
    step_ms: u32,
    silence_ms: u32,
}

#[repr(C)]
struct RawResult {
    fin: c_int,
    start: f64,
    end: f64,
    text: *mut c_char,
    len: usize,
}

#[repr(C)]
struct RawOptions {
    language: *const c_char,
    mode: *const c_char,
    threads: u32,
}

#[repr(C)]
struct RawSegment {
    start: f64,
    end: f64,
    text: *mut c_char,
    len: usize,
}

extern "C" {
    fn ztcl_speech_load_dir(path: *const c_char, out: *mut *mut RawModel) -> c_int;
    fn ztcl_speech_close(m: *mut RawModel);
    fn ztcl_speech_transcribe(m: *mut RawModel, samples: *const f32, n: usize, rate: u32, o: *const RawOptions, text: *mut *mut c_char, len: *mut usize) -> c_int;
    fn ztcl_speech_transcribe_wav(m: *mut RawModel, wav: *const c_void, len: usize, o: *const RawOptions, text: *mut *mut c_char, text_len: *mut usize) -> c_int;
    fn ztcl_speech_segments(m: *mut RawModel, samples: *const f32, n: usize, rate: u32, o: *const RawOptions, out: *mut *mut RawSegment, count: *mut usize) -> c_int;
    fn ztcl_speech_words(m: *mut RawModel, samples: *const f32, n: usize, rate: u32, o: *const RawOptions, out: *mut *mut RawSegment, count: *mut usize) -> c_int;
    fn ztcl_speech_can_time_words(m: *mut RawModel) -> c_int;
    fn ztcl_speech_free_text(text: *mut c_char, len: usize);
    fn ztcl_speech_free_segments(segs: *mut RawSegment, count: usize);
    fn ztcl_speech_family(m: *mut RawModel) -> *const c_char;
    fn ztcl_speech_parameters(m: *mut RawModel) -> u64;
    fn ztcl_speech_status_text(status: c_int) -> *const c_char;
    fn ztcl_speech_stream_open(m: *mut RawModel, cfg: *const RawStreamConfig, o: *const RawOptions, out: *mut *mut RawStream) -> c_int;
    fn ztcl_speech_stream_feed(s: *mut RawStream, samples: *const f32, n: usize) -> c_int;
    fn ztcl_speech_stream_flush(s: *mut RawStream) -> c_int;
    fn ztcl_speech_stream_next(s: *mut RawStream, timeout_ms: u32, out: *mut RawResult, got: *mut c_int) -> c_int;
    fn ztcl_speech_stream_close(s: *mut RawStream);
}

/// A status of the C ABI that is not OK.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Error(pub i32);

impl Error {
    pub const UNKNOWN_LANGUAGE: Error = Error(8);
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let s = unsafe { CStr::from_ptr(ztcl_speech_status_text(self.0)) };
        f.write_str(&s.to_string_lossy())
    }
}

impl std::error::Error for Error {}

fn check(rc: c_int) -> Result<(), Error> {
    if rc == 0 { Ok(()) } else { Err(Error(rc)) }
}

/// The options of a transcript. The default detects the language, keeps
/// the words as spoken, and uses one thread.
#[derive(Debug, Clone, Default)]
pub struct Options {
    /// A language such as "en"; `None` detects the language.
    pub language: Option<String>,
    /// "verbatim" (`None`) or "clean".
    pub mode: Option<String>,
    pub threads: u32,
}

/// The text of one chunk of at most 35 seconds.
#[derive(Debug, Clone, PartialEq)]
pub struct Segment {
    pub start: f64,
    pub end: f64,
    pub text: String,
}

struct COptions {
    raw: RawOptions,
    _strs: Vec<CString>,
}

fn c_options(o: &Options) -> Result<COptions, Error> {
    let mut strs = Vec::new();
    let mut ptr = |s: &Option<String>| -> Result<*const c_char, Error> {
        match s {
            None => Ok(std::ptr::null()),
            Some(s) => {
                let c = CString::new(s.as_str()).map_err(|_| Error(1))?;
                let p = c.as_ptr();
                strs.push(c);
                Ok(p)
            }
        }
    };
    let language = ptr(&o.language)?;
    let mode = ptr(&o.mode)?;
    Ok(COptions { raw: RawOptions { language, mode, threads: o.threads }, _strs: strs })
}

unsafe fn take_text(text: *mut c_char, len: usize) -> String {
    let bytes = std::slice::from_raw_parts(text as *const u8, len);
    let s = String::from_utf8_lossy(bytes).into_owned();
    ztcl_speech_free_text(text, len);
    s
}

/// A loaded speech model. Drop frees it.
pub struct Model {
    raw: *mut RawModel,
}

// The model has no state that a call changes, and each call has its own
// buffers.
unsafe impl Send for Model {}
unsafe impl Sync for Model {}

impl Model {
    /// Loads a model folder: config.json, tokenizer.json, and
    /// model.safetensors (mapped read-only).
    pub fn load_dir(dir: impl AsRef<Path>) -> Result<Model, Error> {
        let p = CString::new(dir.as_ref().to_string_lossy().as_bytes()).map_err(|_| Error(1))?;
        let mut raw = std::ptr::null_mut();
        check(unsafe { ztcl_speech_load_dir(p.as_ptr(), &mut raw) })?;
        Ok(Model { raw })
    }

    /// The model family, such as "cohere_asr_v2".
    pub fn family(&self) -> String {
        unsafe { CStr::from_ptr(ztcl_speech_family(self.raw)) }.to_string_lossy().into_owned()
    }

    /// The count of parameters of the weights.
    pub fn parameters(&self) -> u64 {
        unsafe { ztcl_speech_parameters(self.raw) }
    }

    /// The text of the bytes of a WAV file.
    pub fn transcribe_wav(&self, wav: &[u8], o: &Options) -> Result<String, Error> {
        let co = c_options(o)?;
        let mut text = std::ptr::null_mut();
        let mut len = 0;
        check(unsafe { ztcl_speech_transcribe_wav(self.raw, wav.as_ptr() as *const c_void, wav.len(), &co.raw, &mut text, &mut len) })?;
        Ok(unsafe { take_text(text, len) })
    }

    /// The text of mono samples from -1 to 1 at `rate` Hz (0 means 16000).
    pub fn transcribe(&self, samples: &[f32], rate: u32, o: &Options) -> Result<String, Error> {
        let co = c_options(o)?;
        let mut text = std::ptr::null_mut();
        let mut len = 0;
        check(unsafe { ztcl_speech_transcribe(self.raw, samples.as_ptr(), samples.len(), rate, &co.raw, &mut text, &mut len) })?;
        Ok(unsafe { take_text(text, len) })
    }

    /// True when `words` works on the model.
    pub fn can_time_words(&self) -> bool {
        unsafe { ztcl_speech_can_time_words(self.raw) != 0 }
    }

    /// Each word of the samples with its start and end, as a segment.
    pub fn words(&self, samples: &[f32], rate: u32, o: &Options) -> Result<Vec<Segment>, Error> {
        self.segs(samples, rate, o, true)
    }

    /// One segment for each chunk of the samples.
    pub fn segments(&self, samples: &[f32], rate: u32, o: &Options) -> Result<Vec<Segment>, Error> {
        self.segs(samples, rate, o, false)
    }

    fn segs(&self, samples: &[f32], rate: u32, o: &Options, words: bool) -> Result<Vec<Segment>, Error> {
        let co = c_options(o)?;
        let mut list = std::ptr::null_mut();
        let mut count = 0;
        let rc = unsafe {
            if words {
                ztcl_speech_words(self.raw, samples.as_ptr(), samples.len(), rate, &co.raw, &mut list, &mut count)
            } else {
                ztcl_speech_segments(self.raw, samples.as_ptr(), samples.len(), rate, &co.raw, &mut list, &mut count)
            }
        };
        check(rc)?;
        let out = unsafe {
            let segs = std::slice::from_raw_parts(list, count);
            let v = segs
                .iter()
                .map(|s| Segment {
                    start: s.start,
                    end: s.end,
                    text: String::from_utf8_lossy(std::slice::from_raw_parts(s.text as *const u8, s.len)).into_owned(),
                })
                .collect();
            ztcl_speech_free_segments(list, count);
            v
        };
        Ok(out)
    }
}

impl Drop for Model {
    fn drop(&mut self) {
        unsafe { ztcl_speech_close(self.raw) }
    }
}

/// The settings of a live stream. A zero field has its default: 16000
/// Hz, a pass each 600 ms, and an endpoint after 300 ms of silence.
#[derive(Debug, Clone, Copy, Default)]
pub struct StreamConfig {
    pub rate: u32,
    pub step_ms: u32,
    pub silence_ms: u32,
}

/// A text of a stream. A partial text can change; a final text does not.
#[derive(Debug, Clone, PartialEq)]
pub struct StreamText {
    pub fin: bool,
    pub start: f64,
    pub end: f64,
    pub text: String,
}

/// A live transcript of samples, as from a microphone. A worker thread
/// decodes the audio, so `feed` does not wait for it. Drop stops it.
pub struct Stream<'a> {
    raw: *mut RawStream,
    _model: &'a Model,
}

impl Model {
    /// Opens a live stream on the model.
    pub fn stream(&self, c: &StreamConfig, o: &Options) -> Result<Stream<'_>, Error> {
        let co = c_options(o)?;
        let rc = RawStreamConfig { rate: c.rate, step_ms: c.step_ms, silence_ms: c.silence_ms };
        let mut raw = std::ptr::null_mut();
        check(unsafe { ztcl_speech_stream_open(self.raw, &rc, &co.raw, &mut raw) })?;
        Ok(Stream { raw, _model: self })
    }
}

impl Stream<'_> {
    /// Adds mono samples at the rate of the config.
    pub fn feed(&mut self, samples: &[f32]) -> Result<(), Error> {
        check(unsafe { ztcl_speech_stream_feed(self.raw, samples.as_ptr(), samples.len()) })
    }

    /// Ends the utterance at the end of the samples, and waits for its text.
    pub fn flush(&mut self) -> Result<(), Error> {
        check(unsafe { ztcl_speech_stream_flush(self.raw) })
    }

    /// The next text, after a wait of at most `timeout_ms`.
    pub fn next(&mut self, timeout_ms: u32) -> Result<Option<StreamText>, Error> {
        let mut r = RawResult { fin: 0, start: 0.0, end: 0.0, text: std::ptr::null_mut(), len: 0 };
        let mut got = 0;
        check(unsafe { ztcl_speech_stream_next(self.raw, timeout_ms, &mut r, &mut got) })?;
        if got == 0 {
            return Ok(None);
        }
        let text = unsafe { take_text(r.text, r.len) };
        Ok(Some(StreamText { fin: r.fin != 0, start: r.start, end: r.end, text }))
    }
}

impl Drop for Stream<'_> {
    fn drop(&mut self) {
        unsafe { ztcl_speech_stream_close(self.raw) }
    }
}
