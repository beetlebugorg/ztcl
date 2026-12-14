- **Rough partial texts from the CTC head of Cohere Transcribe 2** (#2101): `MODEL stream -ctc 1` makes a partial text from the first 9 encoder blocks and the CTC head, with no decoder. The final text is still the full pass. The option is off by default, because the text of the head is rough.
<!-- area: ztcl::speech -->
