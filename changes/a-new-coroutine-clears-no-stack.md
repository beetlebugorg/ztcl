<!-- area: Core -->
- **A new coroutine starts five times faster.** A program that makes a coroutine for each small job spent most of that time on a clear of the 1 MB stack. The collector now reads only the part of the stack that a suspended coroutine uses, so the clear is gone: 5.4 microseconds for each coroutine in place of 29.
