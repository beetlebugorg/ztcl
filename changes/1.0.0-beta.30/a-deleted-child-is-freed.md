<!-- area: Core -->
- **Fix a crash and lost memory after a script deleted an interpreter and the one above it**, while the lower one ran. The lower one was never freed, and it still used the memory of the one above.
