- **Audio schedule sized on demand**: the schedule of `ztcl::audio` takes memory at the first play, with the size of the new `configure -schedule` (256 notes by default, 16,384 at most), and counts in the memory limit, in place of a fixed 16,384 notes in each engine.
<!-- area: Modules -->
