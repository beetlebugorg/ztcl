<!-- area: Fixes -->
- **Fix the result of a script in the web module that uses more than 4 MB of memory.** The first bytes of a text result could be wrong, as the module freed the text before the host read it.
