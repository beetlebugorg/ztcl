<!-- area: Speed -->
- **Remove the object system and the time zones from a stripped program that does not use them** (#2620): `ztcl build --strip` left both in each program. `--drop-module encodings` also leaves out the tables of the encodings, 416 KB.
