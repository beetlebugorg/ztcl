- **Faster partial texts of `MODEL stream`** (#2101): `-fast 1` makes each partial pass cheaper. A Cohere Transcribe 2 model gives a rough text from the first 9 encoder blocks and the CTC head, with no decoder. A Whisper model encodes only the frames of the audio. The final text is still the full pass. The option is off by default, because the partial text is rougher.
<!-- area: ztcl::speech -->
