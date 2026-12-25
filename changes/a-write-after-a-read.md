<!-- area: Fixes -->
- **A write after a read goes to the right place on a channel of `chan create` that can seek, and on a file with a `chan push`.** A read takes more input than the script asks for, and `puts` wrote after that input and not after the last character of the script. So it wrote over the wrong data. The same was true for a channel of a C package. Files with no transform were right.
