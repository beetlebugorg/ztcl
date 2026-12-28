<!-- area: Fixes -->
- **`regexp` with a repeat in a group is no longer slow on a long text.** With a match variable, `^((?:@[a-z]+)+)` took 0.14 seconds for `@a` repeated 800 times, and 0.3 seconds for 1,600 times. It now takes 13 and 27 microseconds. The same holds for a `*` with groups in it, as in `^(\w+\s?)*$`. The groups are the same as before.
