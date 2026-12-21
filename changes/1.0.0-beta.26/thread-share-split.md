- **Thread values in their own file**: the code that copies values between threads moves from `thread.zig` to `thread_share.zig`, so `thread.zig` stays under 2,000 lines.
<!-- area: Core -->
