// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause
// Needs ZTCL_SPEECH_MODEL: a model folder with sample.wav.
use ztcl_speech::{Error, Model, Options, StreamConfig};

#[test]
fn sample() {
    let Ok(dir) = std::env::var("ZTCL_SPEECH_MODEL") else { return };
    let m = Model::load_dir(&dir).unwrap();
    let wav = std::fs::read(format!("{dir}/sample.wav")).unwrap();
    let o = Options { language: Some("en".into()), threads: 8, ..Default::default() };
    let text = m.transcribe_wav(&wav, &o).unwrap();
    println!("{} {}: {text}", m.family(), m.parameters());
    if let Ok(want) = std::env::var("ZTCL_SPEECH_EXPECT") {
        assert!(text.contains(&want), "{text}");
    }
    let bad = Options { language: Some("xx".into()), ..Default::default() };
    assert_eq!(m.transcribe_wav(&wav, &bad), Err(Error::UNKNOWN_LANGUAGE));
}

#[test]
fn bad_folder() {
    assert!(Model::load_dir("/no/such/folder").is_err());
}

#[test]
fn stream() {
    let Ok(dir) = std::env::var("ZTCL_SPEECH_MODEL") else { return };
    let m = Model::load_dir(&dir).unwrap();
    let o = Options { language: Some("en".into()), threads: 8, ..Default::default() };
    let mut s = m.stream(&StreamConfig::default(), &o).unwrap();
    // A tone of 1 s between silences: the stream gives no error.
    let x: Vec<f32> = (0..48000).map(|i| if (16000..32000).contains(&i) { 0.3 * (((i / 20) % 2) as f32 * 2.0 - 1.0) } else { 0.0 }).collect();
    for b in x.chunks(320) {
        s.feed(b).unwrap();
    }
    s.flush().unwrap();
    while let Some(t) = s.next(0).unwrap() {
        println!("{} {}", t.fin, t.text);
    }
}
