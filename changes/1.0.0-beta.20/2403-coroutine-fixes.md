<!-- area: Language -->
- **An ended coroutine gives back its memory.** It keeps no stack, frame, or word list, so 200 ended coroutines keep 8 MB in place of 216 MB (#2403).
- **`regexp` on a long text with a character outside ASCII works under a memory limit.** The matcher allocates only the size of the text (#2404).
- **`info coroutine` gives the new name after a rename of the coroutine** (#2405).
