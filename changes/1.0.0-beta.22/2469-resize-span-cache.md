- **Grow a heap block with no search of the spans.** A resize of a block in the heap found its span with a binary search of all spans, and a formatted string or a growing list asks at each step. A shrink now needs no lookup, and a growth finds the span in a small cache: AWFY Queens runs in 4.09 s in place of 5.18 s, and Towers in 2.54 s in place of 2.87 s on x86 (ztcl#2469).
<!-- area: Core -->
