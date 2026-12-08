// SPDX-License-Identifier: BSD-2-Clause
// Needs ZTCL_SPEECH_MODEL: a model folder with sample.wav.
use ztcl_speech::{Error, Model, Options};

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
