- **`ztcl::json parse` sizes its work buffers to the text** (#2464, #2465, #2466): a parse made buffers for 64 KB of text at each call, about 284 KB, also for `{}`. A small text now takes a few KB, so the collector runs less often: the parse of a small object is about 10 times faster when the program holds many values, and its pauses no longer grow with the heap.
<!-- area: Modules -->
