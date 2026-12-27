<!-- area: Speed -->
- **Remove files and channels from a stripped program that does not use them** (#1388): `ztcl build --strip` left the code of `open`, `file`, `glob`, and the other commands of files in each program. A program that only prints is 427 KB smaller.
