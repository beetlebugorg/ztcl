<!-- area: Speed -->
- **`regexp` finds a long run of one set much sooner.** A pattern such as `\m[0-9a-f]{7,40}\M`, a hash in a text, looks at one byte in seven until it meets a run.
