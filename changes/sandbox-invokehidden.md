- **`interp invokehidden` no longer writes to a freed child.** A hidden command that deleted its own child left a write into the freed memory of that child.
<!-- area: Core -->
