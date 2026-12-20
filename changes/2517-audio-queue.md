- **Queued audio notes keep their voice**: a note of `ztcl::audio play -in` or `-at` waits in a queue sorted by start time, and takes a voice only when it starts, so a long schedule no longer loses its first notes. `configure -voices` and `-queue` set the limits, a full queue is the error `ZTCL AUDIO QUEUE`, and `info engine` gives the counts.
<!-- area: Modules -->
