- **thread::cancel -unwind ends a busy thread again (#2467).** A thread that ran a loop, also in a `catch`, kept running after `thread::cancel -unwind`, and `thread::join` waited forever. The stop, the unwind, and `thread::exit` of a thread now pass through each `catch` again, as before 1.0.0-beta.22 work on the compute limit.
<!-- area: Core -->
